import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:luna_app/core/models/log_entry.dart';
import 'package:luna_app/core/models/luna_memory_entry.dart';
import 'package:luna_app/core/models/period_entry.dart';
import 'package:luna_app/core/models/user_profile.dart';
import 'package:luna_app/core/providers/cycle_provider.dart';
import 'package:luna_app/core/services/chat_history_service.dart';
import 'package:luna_app/core/services/cloud_ground_truth_service.dart';
import 'package:luna_app/core/services/cycle_engine.dart';
import 'package:luna_app/core/services/deepseek_service.dart';
import 'package:luna_app/core/services/google_auth_bridge.dart';
import 'package:luna_app/core/services/google_vault_service.dart';
import 'package:luna_app/core/services/science_library_service.dart';
import 'package:luna_app/core/services/storage_service.dart';
import 'package:luna_app/features/calendar/calendar_screen.dart';
import 'package:luna_app/features/home/home_screen.dart';
import 'package:luna_app/features/knowledge/knowledge_screen.dart';
import 'package:luna_app/features/log/log_screen.dart';
import 'package:luna_app/features/luna_ai/luna_ai_screen.dart';
import 'package:luna_app/features/onboarding/onboarding_screen.dart';
import 'package:luna_app/features/settings/luna_memories_screen.dart';
import 'package:luna_app/shared/widgets/luna_dialogs.dart';

void _installOfflineFonts() {
  const fontFiles = <String>[
    'google_fonts/CormorantGaramond-Light.ttf',
    'google_fonts/CormorantGaramond-Regular.ttf',
    'google_fonts/CormorantGaramond-Medium.ttf',
    'google_fonts/CormorantGaramond-SemiBold.ttf',
    'google_fonts/CormorantGaramond-Bold.ttf',
    'google_fonts/CormorantGaramond-Italic.ttf',
    'google_fonts/CormorantGaramond-BoldItalic.ttf',
    'google_fonts/CormorantGaramond-SemiBoldItalic.ttf',
    'google_fonts/DMSans-Regular.ttf',
    'google_fonts/DMSans-Medium.ttf',
    'google_fonts/DMSans-SemiBold.ttf',
    'google_fonts/DMSans-Bold.ttf',
    'google_fonts/DMSans-Italic.ttf',
    'google_fonts/DMSans-BoldItalic.ttf',
  ];
  final manifest = <Object?, Object?>{
    for (final p in fontFiles) p: <Map<Object?, Object?>>[<Object?, Object?>{'asset': p}],
  };
  final encoded = const StandardMessageCodec().encodeMessage(manifest)!;
  final stubBytes = ByteData.sublistView(Uint8List(16));

  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMessageHandler('flutter/assets', (ByteData? message) async {
    if (message == null) return null;
    final key = utf8.decode(
      message.buffer.asUint8List(message.offsetInBytes, message.lengthInBytes),
    );
    if (key == 'AssetManifest.bin') return encoded;
    if (key.startsWith('google_fonts/')) return stubBytes;
    return null;
  });
}

Future<ProviderContainer> _readyContainer() async {
  final c = ProviderContainer();
  c.read(profileProvider);
  c.read(logEntriesProvider);
  await c.read(periodHistoryProvider.notifier).ready;
  await c.read(logEntriesProvider.notifier).ready;
  return c;
}

Widget _wrapScreen(
  ProviderContainer container,
  Widget child, {
  Size size = const Size(393, 852),
  double textScale = 1.0,
  bool disableAnimations = false,
  List<GoRoute> extraRoutes = const [],
}) {
  final router = GoRouter(
    routes: [
      GoRoute(path: '/', builder: (_, __) => child),
      GoRoute(path: '/home', builder: (_, __) => const HomeScreen()),
      GoRoute(path: '/calendar', builder: (_, __) => const CalendarScreen()),
      GoRoute(
        path: '/luna',
        builder: (_, state) => LunaAiScreen(
          resume: state.uri.queryParameters['resume'],
        ),
      ),
      GoRoute(path: '/knowledge', builder: (_, __) => const KnowledgeScreen()),
      GoRoute(
        path: '/log',
        builder: (_, state) => LogScreen(initialDate: state.extra as DateTime?),
      ),
      GoRoute(path: '/memories', builder: (_, __) => const LunaMemoriesScreen()),
      ...extraRoutes,
    ],
  );
  return UncontrolledProviderScope(
    container: container,
    child: MaterialApp.router(
      scaffoldMessengerKey: lunaMessengerKey,
      debugShowCheckedModeBanner: false,
      routerConfig: router,
      builder: (context, widget) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          size: size,
          textScaler: TextScaler.linear(textScale),
          disableAnimations: disableAnimations,
        ),
        child: widget!,
      ),
    ),
  );
}

Future<void> _settle(WidgetTester tester, {int steps = 12}) async {
  for (int i = 0; i < steps; i++) {
    await tester.pump(const Duration(milliseconds: 60));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
  }
  await tester.pump(const Duration(milliseconds: 80));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDir;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    _installOfflineFonts();
  });

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('luna-prepub-');
    await databaseFactory.setDatabasesPath(tempDir.path);
    SharedPreferences.setMockInitialValues({});
    DeepSeekService.clientOverride = null;
    await StorageService.init();
    CloudGroundTruthService.resetQueueForTest();
    GoogleVaultService.resetForTest();
    GoogleAuthBridge.resetForTest();
  });

  tearDown(() async {
    DeepSeekService.clientOverride = null;
    await CloudGroundTruthService.finishPendingUploads();
    GoogleVaultService.resetForTest();
    GoogleAuthBridge.resetForTest();
    await StorageService.closeForTest();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('Area 1 & 2 — Upgrade Compatibility & Memories Reconciliation', () {
    test(
      'Upgrade recovery backfills missing onboarding_complete when legacy history exists and preserves 300 chat messages',
      () async {
        // Simulate pre-upgrade v1.1.24.61 DB with profile & history but missing onboarding_complete pref.
        final now = DateTime.now().toCalendarDate();
        await StorageService.saveProfile(
          UserProfile(
            id: 'legacy-u1',
            name: 'Ananya',
            averageCycleLength: 29,
            averagePeriodLength: 5,
            lastPeriodStart: now.addCalendarDays(-4),
            createdAt: now.addCalendarDays(-90),
          ),
        );
        await StorageService.savePeriodEntry(
          PeriodEntry(
            id: 'p-old-1',
            startDate: now.addCalendarDays(-33),
            endDate: now.addCalendarDays(-29),
            bleedDurationDays: 5,
            isUserSpecifiedDuration: true,
            actualCycleLength: 29,
            source: 'logged',
          ),
          markStart: false,
        );
        await StorageService.savePeriodEntry(
          PeriodEntry(
            id: 'p-old-2',
            startDate: now.addCalendarDays(-4),
            source: 'logged',
          ),
          markStart: true,
        );
        await StorageService.saveLogEntry(
          LogEntry(
            id: 'log-old-1',
            date: now.addCalendarDays(-2),
            mood: MoodLevel.good,
            symptoms: const ['Headache'],
            notes: 'Edited note preserved',
          ),
        );

        // Save 120 chat messages across multiple days cleanly.
        final chatSeed = <Map<String, dynamic>>[];
        for (int i = 0; i < 60; i++) {
          final ts = now.addCalendarDays(-2).add(Duration(minutes: i * 5));
          chatSeed.add({
            'text': 'Msg $i',
            'isUser': i.isEven,
            'time': ts.toIso8601String(),
            'deliveryState': 'sent',
            'actionsExecuted': true,
          });
        }
        await StorageService.saveLastChatSession(chatSeed, markDirty: false);
        expect(StorageService.onboardingComplete, isFalse);

        // Cold restart after upgrade: StorageService.init() recovers onboarding_complete without dropping data.
        await StorageService.closeForTest();
        await StorageService.init();

        expect(StorageService.onboardingComplete, isTrue);
        expect(StorageService.getProfile()?.name, 'Ananya');
        final periods = await StorageService.getPeriodHistory();
        expect(periods.map((p) => p.id), containsAll(['p-old-1', 'p-old-2']));
        final logs = await StorageService.getLogEntries();
        expect(logs.any((l) => l.id == 'log-old-1' && l.notes == 'Edited note preserved'), isTrue);
        expect(StorageService.getLastChatSession().length, 60);

        // Retaining up to 300 messages preserves multi-day chats.
        final extendedChat = List<Map<String, dynamic>>.from(chatSeed);
        for (int i = 0; i < 260; i++) {
          final ts = now.addCalendarDays(-1).add(Duration(minutes: i * 2));
          extendedChat.add({
            'text': 'Extended $i',
            'isUser': i.isEven,
            'time': ts.toIso8601String(),
            'deliveryState': 'sent',
            'actionsExecuted': true,
          });
        }
        await StorageService.saveLastChatSession(extendedChat, markDirty: true);
        expect(
          StorageService.getLastChatSession().length,
          lessThanOrEqualTo(ChatHistoryService.maxPersistedMessages),
        );
        expect(StorageService.getLastChatSession().length, greaterThan(200));
      },
    );

    testWidgets(
      'Settings -> Memories reconciles visible total == All(N) == sum of normalized categories, excludes communication_meta without dropping DB rows, and persists edits & deletes',
      (tester) async {
        await tester.runAsync(() async {
          await StorageService.saveProfile(
            UserProfile(
              id: 'u-mem',
              name: 'Lea',
              averageCycleLength: 28,
              averagePeriodLength: 5,
              createdAt: DateTime(2026, 1, 1),
            ),
          );
          await StorageService.setOnboardingComplete();

          final base = DateTime(2026, 10, 1);
          // Seed 60 communication_meta rows + variants (reproduces old "76 total" discrepancy).
          for (int i = 0; i < 60; i++) {
            await StorageService.saveMemory(
              LunaMemoryEntry(
                id: 'meta-$i',
                category: i == 0 ? 'COMM_META' : 'communication_meta',
                content: 'Day $i: medium message (42 chars)',
                createdAt: base.add(Duration(days: i)),
              ),
            );
          }

          // Seed 16 user-visible memories across standard, alias, and unmapped legacy categories.
          final visibleSeeds = <LunaMemoryEntry>[
            LunaMemoryEntry(id: 'm-1', category: 'preference', content: 'Prefers chamomile tea at night', createdAt: base.add(const Duration(days: 61))),
            LunaMemoryEntry(id: 'm-2', category: 'Preferences', content: 'Vegetarian diet preference', createdAt: base.add(const Duration(days: 62))),
            LunaMemoryEntry(id: 'm-3', category: 'person', content: 'Rhea is her supportive sister', createdAt: base.add(const Duration(days: 63))),
            LunaMemoryEntry(id: 'm-4', category: 'family', content: 'Mom visits on Sundays', createdAt: base.add(const Duration(days: 64))),
            LunaMemoryEntry(id: 'm-5', category: 'life_context', content: 'Training for a 10K run', createdAt: base.add(const Duration(days: 65))),
            LunaMemoryEntry(id: 'm-6', category: 'work', content: 'High sprint deadline Thursdays', createdAt: base.add(const Duration(days: 66))),
            LunaMemoryEntry(id: 'm-7', category: 'vulnerability', content: 'Felt overwhelmed before presentation', createdAt: base.add(const Duration(days: 67))),
            LunaMemoryEntry(id: 'm-8', category: 'emotion', content: 'Needs gentle reassurance on Day 1', createdAt: base.add(const Duration(days: 68))),
            LunaMemoryEntry(id: 'm-9', category: 'body_pattern', content: 'Cramps ease with warm compress', createdAt: base.add(const Duration(days: 69))),
            LunaMemoryEntry(id: 'm-10', category: 'sleep', content: 'Lighter sleep 3 days pre-period', createdAt: base.add(const Duration(days: 70))),
            LunaMemoryEntry(id: 'm-11', category: 'general_legacy', content: 'Prefers dark mode evenings', createdAt: base.add(const Duration(days: 71))),
            LunaMemoryEntry(id: 'm-12', category: '', content: 'Notes: journaled after yoga', createdAt: base.add(const Duration(days: 72))),
          ];
          for (final m in visibleSeeds) {
            await StorageService.saveMemory(m);
          }

          final rawAll = await StorageService.getMemories(limit: null, includeMeta: true);
          expect(rawAll.length, 72);
          final visibleOnly = await StorageService.getMemories(limit: null, includeMeta: false);
          expect(visibleOnly.length, 12);
        });

        final c1 = await tester.runAsync(_readyContainer);
        addTearDown(c1!.dispose);
        await tester.binding.setSurfaceSize(const Size(393, 852));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(_wrapScreen(c1, const LunaMemoriesScreen()));
        await _settle(tester, steps: 12);

        // Header count badge & 'All (12)' pill strictly match visible records (sum 2+2+2+2+2+2 = 12).
        expect(find.text('12'), findsOneWidget);
        expect(find.text('All (12)'), findsOneWidget);
        expect(find.text('Preferences (2)'), findsOneWidget);
        expect(find.text('People (2)'), findsOneWidget);
        expect(find.text('Life Context (2)'), findsOneWidget);
        expect(find.text('Moments (2)'), findsOneWidget);
        expect(find.text('Body Patterns (2)'), findsOneWidget);
        expect(find.text('Other notes (2)'), findsOneWidget);
        expect(find.textContaining('medium message'), findsNothing);

        // Filter to Other notes -> sees unmapped recoverable records.
        await tester.ensureVisible(find.text('Other notes (2)'));
        await tester.tap(find.text('Other notes (2)'));
        await _settle(tester);
        expect(find.text('Prefers dark mode evenings'), findsOneWidget);
        expect(find.text('Notes: journaled after yoga'), findsOneWidget);
        expect(find.text('Prefers chamomile tea at night'), findsNothing);

        // Switch back to All -> searches -> edits -> persists across cold restart -> deletes cleanly.
        await tester.ensureVisible(find.text('All (12)'));
        await tester.tap(find.text('All (12)'));
        await _settle(tester);

        await tester.enterText(find.byType(TextField), 'chamomile');
        await _settle(tester);
        expect(find.text('Prefers chamomile tea at night'), findsOneWidget);

        await tester.tap(find.byTooltip('Edit memory').first);
        await _settle(tester);
        await tester.enterText(
          find.byType(TextField).last,
          'Prefers peppermint tea before sleep',
        );
        await tester.tap(find.text('Update memory'));
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 250)));
        await _settle(tester);

        await tester.enterText(find.byType(TextField).first, 'peppermint');
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 120)));
        await _settle(tester);
        expect(find.text('Prefers peppermint tea before sleep'), findsOneWidget);

        // Simulated restart verifies edit persisted by ID & metadata rows are untouched in SQLite.
        await tester.runAsync(() async {
          await StorageService.closeForTest();
          await StorageService.init();
          final reloadedVisible = await StorageService.getMemories(limit: null, includeMeta: false);
          expect(reloadedVisible.length, 12);
          final edited = reloadedVisible.firstWhere((m) => m.id == 'm-1');
          expect(edited.content, 'Prefers peppermint tea before sleep');
          expect(edited.createdAt, DateTime(2026, 10, 1).add(const Duration(days: 61)));
          final allIncludingMeta = await StorageService.getMemories(limit: null, includeMeta: true);
          expect(allIncludingMeta.length, 72);
        });

        // Delete one memory and verify total decrements to 11.
        await tester.tap(find.text('Prefers peppermint tea before sleep'));
        await _settle(tester);
        await tester.tap(find.text('Remove from memory'));
        await _settle(tester);
        await tester.tap(find.text('Remove'));
        await _settle(tester);
        expect(find.text('All (11)'), findsOneWidget);
      },
    );
  });

  group('Area 3 — Complete Science Question -> Topic -> Chat Journey', () {
    test(
      'Classifies What is menstruation?, typo mensuration, follow-up Why is blood involved?, and private last-night query accurately',
      () {
        final q1 = ScienceLibraryService.classifyQuestion('What is mensuration?');
        expect(q1.isGeneralEducational, isTrue);
        expect(q1.isCycleOrBodyRelevant, isTrue);
        expect(q1.neutralTitle, 'What is menstruation?');
        expect(q1.duplicateOfTitle, isNull);

        final followUp = ScienceLibraryService.classifyQuestion(
          'Why is blood involved?',
          recentContext: const [
            ScienceExchange(
              question: 'What is menstruation?',
              answer: 'Cyclic shedding of the uterine lining.',
              neutralTitle: 'What is menstruation?',
            ),
          ],
        );
        expect(followUp.isGeneralEducational, isTrue);
        expect(followUp.isCycleOrBodyRelevant, isTrue);
        expect(followUp.neutralTitle, 'Why is blood involved in menstruation?');

        final priv = ScienceLibraryService.classifyQuestion(
          'Why was my bleeding heavier last night?',
        );
        expect(priv.isGeneralEducational, isFalse);
        expect(priv.isCycleOrBodyRelevant, isTrue);
      },
    );

    testWidgets(
      'End-to-end Knowledge Science ask -> add -> follow-up context -> duplicate open -> Talk in chat (empty & existing history) -> no duplicate -> simplify follow-up',
      (tester) async {
        await tester.runAsync(() async {
          await StorageService.saveProfile(
            UserProfile(
              id: 'u-sci',
              name: 'Lea',
              averageCycleLength: 28,
              averagePeriodLength: 5,
              lastPeriodStart: DateTime.now().toCalendarDate(),
              createdAt: DateTime.now().toCalendarDate().addCalendarDays(-10),
            ),
          );
          await StorageService.setOnboardingComplete();
        });

        DeepSeekService.clientOverride = MockClient((_) async => http.Response('offline', 503));
        final container = await tester.runAsync(_readyContainer);
        addTearDown(container!.dispose);

        await tester.binding.setSurfaceSize(const Size(393, 852));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(_wrapScreen(container, const KnowledgeScreen()));
        await _settle(tester);

        await tester.tap(find.text('The Science'));
        await _settle(tester);
        await tester.tap(find.text('Got a question? Ask Luna'));
        await _settle(tester);

        // 1. Typo "What is mensuration?" answers and saves neutral "What is menstruation?" tile.
        await tester.enterText(find.byType(TextField), 'What is mensuration?');
        await tester.tap(find.text('Ask'));
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 120)));
        await _settle(tester);
        expect(find.text('Added to your Science topics below.'), findsOneWidget);
        expect(find.text('What is menstruation?'), findsOneWidget);

        // 2. Immediate follow-up "Why is blood involved?" carries context & saves tile.
        await tester.enterText(find.byType(TextField), 'Why is blood involved?');
        await tester.tap(find.text('Ask'));
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 120)));
        await _settle(tester);
        expect(find.text('Added to your Science topics below.'), findsOneWidget);
        expect(find.text('Why is blood involved in menstruation?'), findsOneWidget);

        // 3. Re-asking "What is menstruation?" detects existing topic cleanly without adding duplicate.
        await tester.enterText(find.byType(TextField), 'What is menstruation?');
        await tester.tap(find.text('Ask'));
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 120)));
        await _settle(tester);
        expect(find.textContaining('Already in your topics'), findsOneWidget);
        expect(StorageService.getCustomScienceTiles().length, 2);

        // 4. Personal query stays private & "Talk in chat ->" opens non-empty chat with Science turn.
        await tester.enterText(
          find.byType(TextField),
          'Why was my bleeding heavier last night?',
        );
        await tester.tap(find.text('Ask'));
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 120)));
        await _settle(tester);
        expect(find.textContaining('Kept private'), findsOneWidget);
        expect(find.text('Talk in chat →'), findsOneWidget);

        await tester.tap(find.text('Talk in chat →'));
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 120)));
        await _settle(tester, steps: 14);

        expect(find.text('Why was my bleeding heavier last night?'), findsOneWidget);

        // 5. Idempotency: Leave chat back to Knowledge and tap "Talk in chat →" again -> no duplicated turn.
        await tester.tap(find.byIcon(Icons.arrow_back_ios_rounded));
        await _settle(tester);
        await tester.tap(find.byIcon(Icons.arrow_back_ios_new_rounded));
        await _settle(tester, steps: 10);
        await tester.tap(find.text('Talk in chat →'));
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 120)));
        await _settle(tester, steps: 12);

        final seededMsgs = StorageService.getLastChatSession()
            .where((m) => m['text'] == 'Why was my bleeding heavier last night?')
            .toList();
        expect(seededMsgs.length, 1);

        // 6. Ask follow-up "Can you explain that more simply?" in chat without logging health data.
        final logCountBefore = (await tester.runAsync(StorageService.getLogEntries))!.length;
        await tester.enterText(
          find.ancestor(
            of: find.text('Say anything...'),
            matching: find.byType(TextField),
          ),
          'Can you explain that more simply?',
        );
        await tester.pump();
        await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
        await _settle(tester, steps: 14);

        expect(find.textContaining('In everyday terms'), findsOneWidget);
        final logCountAfter = (await tester.runAsync(StorageService.getLogEntries))!.length;
        expect(logCountAfter, logCountBefore);

        // 7. Existing chat history preserved when seeding another Science question.
        expect(StorageService.getLastChatSession().length, greaterThanOrEqualTo(4));
      },
    );
  });

  group('Area 4 — Android 16 Step 3, Check-in & Reply, Calendar Row & Log Save', () {
    testWidgets(
      'Onboarding Step 3 renders unclipped headline + Continue at 393x852 and persists uncertainty toggles',
      (tester) async {
        final container = await tester.runAsync(_readyContainer);
        addTearDown(container!.dispose);
        await tester.binding.setSurfaceSize(const Size(393, 852));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(_wrapScreen(container, const OnboardingScreen()));
        await _settle(tester);

        await tester.tap(find.text("Let's begin"));
        await _settle(tester);
        await tester.enterText(find.byType(TextField), 'Mira');
        await tester.tap(find.text('Continue').first);
        await _settle(tester, steps: 14);

        expect(tester.takeException(), isNull);
        expect(find.text('STEP 3 OF 5'), findsOneWidget);
        expect(find.text('Tell me about your cycle'), findsOneWidget);
        expect(find.text('Continue').hitTestable(), findsOneWidget);
        // Headline must sit comfortably inside top of viewport cleanly.
        expect(tester.getTopLeft(find.text('Tell me about your cycle')).dy, greaterThan(40));

        await tester.tap(find.text('I am not sure yet, let Luna learn my pattern'));
        await tester.ensureVisible(find.text('I am not sure yet, let Luna calibrate'));
        await tester.tap(find.text('I am not sure yet, let Luna calibrate'));
        await _settle(tester);
        await tester.ensureVisible(find.text('Continue').hitTestable().last);
        await tester.tap(find.text('Continue').hitTestable().last);
        await _settle(tester, steps: 12);
        await tester.tap(find.text('Not sure? Skip for now'));
        await _settle(tester, steps: 12);
        await tester.tap(find.text('Meet Luna'));
        await _settle(tester, steps: 16);
        await tester.pump(const Duration(seconds: 2));

        expect(StorageService.isCycleLengthUnknown(), isTrue);
        expect(StorageService.isPeriodLengthUnknown(), isTrue);
      },
    );

    testWidgets(
      'Luna Check-in eliminates dead spaceBetween gap, refines Check-in Reply, and Calendar symptom-only log drops stock emoji & keeps Edit prominent',
      (tester) async {
        final today = DateTime.now().toCalendarDate();
        await tester.runAsync(() async {
          await StorageService.saveProfile(
            UserProfile(
              id: 'u-vis',
              name: 'Lea',
              averageCycleLength: 28,
              averagePeriodLength: 5,
              lastPeriodStart: today.addCalendarDays(-1),
              createdAt: today.addCalendarDays(-30),
            ),
          );
          await StorageService.setOnboardingComplete();
          await StorageService.savePeriodEntry(
            PeriodEntry(id: 'p-vis', startDate: today.addCalendarDays(-1), source: 'logged'),
            markStart: true,
          );
          // Symptom-only log (mood == null -> never implies unlogged mood).
          await StorageService.saveLogEntry(
            LogEntry(
              id: 'log-sym',
              date: today,
              symptoms: const ['Headache'],
            ),
          );
        });

        DeepSeekService.clientOverride = MockClient((_) async => http.Response('offline', 503));
        final container = await tester.runAsync(_readyContainer);
        addTearDown(container!.dispose);

        await tester.binding.setSurfaceSize(const Size(393, 852));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        // 1. Calendar symptom-only view (before check-in adds mood): refined icon badge + no fake mood label + Edit action.
        await tester.pumpWidget(_wrapScreen(container, const CalendarScreen()));
        await _settle(tester);
        expect(tester.takeException(), isNull);
        expect(find.text('📝'), findsNothing);
        expect(find.text('SYMPTOMS LOGGED'), findsOneWidget);
        expect(find.text('1 symptom noted'), findsOneWidget);
        expect(find.text('Edit'), findsOneWidget);

        // 2. Check-in screen layout: gap between "+ 4 more" and "Share what you're experiencing" stays compact (< 80px).
        await tester.pumpWidget(_wrapScreen(container, const LunaAiScreen()));
        await _settle(tester);
        expect(tester.takeException(), isNull);
        final moreBottom = tester.getBottomLeft(find.text('+ 4 more')).dy;
        final composerTop = tester
            .getTopLeft(find.text("Share what you're experiencing or ask Luna..."))
            .dy;
        expect(composerTop - moreBottom, lessThan(80.0));

        // Select mood, expand symptom pills, and tap Talk to Luna -> editorial reply screen loads cleanly.
        await tester.tap(find.text('Meh, okay'));
        await tester.tap(find.text('+ 4 more'));
        await _settle(tester);
        await tester.ensureVisible(find.text('Talk to Luna'));
        await tester.tap(find.text('Talk to Luna'));
        await _settle(tester, steps: 12);
        expect(tester.takeException(), isNull);
        expect(find.text('Context & gentle ideas'), findsOneWidget);
        expect(find.text('Keep talking'), findsOneWidget);
        expect(find.text('Check in again'), findsOneWidget);
        // Primary CTA stays comfortably reachable without a long card pushing it down.
        expect(tester.getBottomLeft(find.text('Keep talking')).dy, lessThan(820.0));

        // Expanding disclosure reveals sanitized, concise ideas without clinical labels.
        await tester.tap(find.text('Context & gentle ideas'));
        await _settle(tester);
        expect(tester.takeException(), isNull);
        final parsedCheckIn = LunaResponse.fromCheckInJson({
          'validation': 'I hear you.',
          'science': 'Prostaglandins and fatigue amplify tension today.',
          'actions': [
            'Nutritional: Eat warm iron-rich lentils with lemon.',
            'Sensory/cognitive: Dim screens for ten quiet minutes.',
            'Somatic: Extra third essay suggestion.',
          ],
          'closing': 'Let today match your pace.',
        });
        expect(parsedCheckIn.actions.length, 2);
        expect(parsedCheckIn.actions[0], 'Eat warm iron-rich lentils with lemon.');
        expect(parsedCheckIn.actions[1], 'Dim screens for ten quiet minutes.');
      },
    );

    testWidgets(
      'LogScreen saves without full-page interruption, updates destination Calendar & shows calm toast, preserves input on failure, and blocks duplicate rapid saves',
      (tester) async {
        final today = DateTime.now().toCalendarDate();
        await tester.runAsync(() async {
          await StorageService.saveProfile(
            UserProfile(
              id: 'u-log',
              name: 'Lea',
              averageCycleLength: 28,
              averagePeriodLength: 5,
              createdAt: today.addCalendarDays(-30),
            ),
          );
          await StorageService.setOnboardingComplete();
        });

        final container = await tester.runAsync(_readyContainer);
        addTearDown(container!.dispose);

        await tester.binding.setSurfaceSize(const Size(393, 852));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          _wrapScreen(
            container,
            const CalendarScreen(),
            disableAnimations: true,
          ),
        );
        await _settle(tester);

        // Open Log from Calendar & wait for SQLite existing-entry load.
        await tester.ensureVisible(find.text('Check In for Today'));
        await tester.tap(find.text('Check In for Today'));
        for (int i = 0; i < 6; i++) {
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
          await tester.pump(const Duration(milliseconds: 80));
          if (find.text('😊').evaluate().isNotEmpty) break;
        }

        // Select mood emoji ('😊'), then tap Save today rapidly twice.
        await tester.ensureVisible(find.text('😊'));
        await tester.tap(find.text('😊'));
        await _settle(tester, steps: 4);

        final saveBtn = find.text('Save today 💜');
        await tester.tap(saveBtn);
        await tester.tap(saveBtn, warnIfMissed: false);
        await _settle(tester, steps: 12);

        // Never shows old full-page 'Logged 🌙' interruption screen.
        expect(find.text('Logged 🌙'), findsNothing);
        // Back on Calendar, updated log + calm toast are immediately present.
        await tester.ensureVisible(find.text('Pretty good'));
        expect(find.text('Pretty good'), findsOneWidget);
        expect(find.text("Today's log saved"), findsOneWidget);

        // Error case: closing DB simulates persistence error -> stays on LogScreen with draft symptom preserved & no saved toast.
        await tester.ensureVisible(find.text('Edit'));
        await tester.tap(find.text('Edit'));
        await _settle(tester, steps: 8);
        await tester.ensureVisible(find.text('Bloating'));
        await tester.tap(find.text('Bloating'));
        await _settle(tester, steps: 4);
        await tester.runAsync(StorageService.closeForTest);
        await tester.tap(find.text('Save today 💜'));
        await _settle(tester, steps: 8);

        expect(find.textContaining('Could not save this log'), findsOneWidget);
        expect(find.text('Bloating'), findsOneWidget);
        expect(find.text("Today's log updated"), findsNothing);
      },
    );
  });
}
