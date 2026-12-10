import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:luna_app/core/constants/phase_constants.dart';
import 'package:luna_app/core/models/period_entry.dart';
import 'package:luna_app/core/models/user_profile.dart';
import 'package:luna_app/core/providers/cycle_provider.dart';
import 'package:luna_app/core/services/chat_history_service.dart';
import 'package:luna_app/core/services/cloud_ground_truth_service.dart';
import 'package:luna_app/core/services/cycle_engine.dart';
import 'package:luna_app/core/services/deepseek_service.dart';
import 'package:luna_app/core/services/portable_backup_service.dart';
import 'package:luna_app/core/services/science_library_service.dart';
import 'package:luna_app/core/services/storage_service.dart';
import 'package:luna_app/features/home/home_screen.dart';
import 'package:luna_app/features/insights/insights_screen.dart';
import 'package:luna_app/features/knowledge/knowledge_screen.dart';
import 'package:luna_app/features/log/log_screen.dart';
import 'package:luna_app/features/luna_ai/luna_ai_screen.dart';
import 'package:luna_app/features/nutrition/cycle_nutrition_sheet.dart';
import 'package:luna_app/features/splash/welcome_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void _installOfflineFonts() {
  GoogleFonts.config.allowRuntimeFetching = false;
  const fontFiles = <String>[
    'google_fonts/CormorantGaramond-Light.ttf',
    'google_fonts/CormorantGaramond-Regular.ttf',
    'google_fonts/CormorantGaramond-Medium.ttf',
    'google_fonts/CormorantGaramond-SemiBold.ttf',
    'google_fonts/CormorantGaramond-Bold.ttf',
    'google_fonts/CormorantGaramond-ExtraBold.ttf',
    'google_fonts/CormorantGaramond-Italic.ttf',
    'google_fonts/CormorantGaramond-BoldItalic.ttf',
    'google_fonts/CormorantGaramond-SemiBoldItalic.ttf',
    'google_fonts/DMSans-Regular.ttf',
    'google_fonts/DMSans-Medium.ttf',
    'google_fonts/DMSans-SemiBold.ttf',
    'google_fonts/DMSans-Bold.ttf',
    'google_fonts/DMSans-ExtraBold.ttf',
    'google_fonts/DMSans-Italic.ttf',
    'google_fonts/DMSans-BoldItalic.ttf',
  ];
  final manifest = <Object?, Object?>{
    for (final path in fontFiles)
      path: <Map<Object?, Object?>>[
        <Object?, Object?>{'asset': path},
      ],
  };
  final encodedManifest = const StandardMessageCodec().encodeMessage(manifest)!;
  final stubFontBytes = ByteData.sublistView(Uint8List(16));

  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMessageHandler('flutter/assets', (ByteData? message) async {
    if (message == null) return null;
    final key = utf8.decode(
      message.buffer.asUint8List(message.offsetInBytes, message.lengthInBytes),
    );
    if (key == 'AssetManifest.bin') return encodedManifest;
    if (key.startsWith('google_fonts/')) return stubFontBytes;
    return null;
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  PortableBackupService.pbkdf2IterationsOverride = 1200;

  late Directory dbDir;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    _installOfflineFonts();
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    dbDir = await Directory.systemTemp.createTemp('luna_p3_test_');
    await databaseFactory.setDatabasesPath(dbDir.path);
    await StorageService.init();
    DeepSeekService.resetForTest();
    CloudGroundTruthService.resetQueueForTest();
  });

  tearDown(() async {
    await CloudGroundTruthService.finishPendingUploads();
    DeepSeekService.resetForTest();
    await StorageService.closeForTest();
    if (await dbDir.exists()) {
      await dbDir.delete(recursive: true);
    }
  });

  Future<void> seedUser({
    String name = 'Lea',
    bool anchored = true,
    bool unknownCycle = false,
  }) async {
    final now = DateTime.now().toCalendarDate();
    await StorageService.setOnboardingComplete();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('cycle_length_unknown', unknownCycle);
    await prefs.setBool('period_length_unknown', unknownCycle);
    await StorageService.saveProfile(
      UserProfile(
        id: 'u-p3',
        name: name,
        averageCycleLength: 28,
        averagePeriodLength: 5,
        lastPeriodStart: anchored ? now : null,
        createdAt: now.addCalendarDays(-30),
      ),
    );
    if (anchored) {
      await StorageService.savePeriodEntry(
        PeriodEntry(
          id: 'p-1',
          startDate: now,
          source: 'logged',
        ),
        markStart: true,
      );
    }
  }

  Future<ProviderContainer> readyContainer() async {
    final container = ProviderContainer();
    await container.read(periodHistoryProvider.notifier).ready;
    await container.read(logEntriesProvider.notifier).ready;
    container.read(profileProvider);
    container.read(cycleStateProvider);
    return container;
  }

  Widget wrapScreen(
    ProviderContainer container,
    Widget child, {
    Size size = const Size(393, 851),
    double textScale = 1.0,
  }) {
    final router = GoRouter(
      initialLocation: '/target',
      routes: [
        GoRoute(path: '/target', builder: (_, __) => child),
        GoRoute(path: '/home', builder: (_, __) => const SizedBox()),
        GoRoute(path: '/calendar', builder: (_, __) => const SizedBox()),
        GoRoute(path: '/luna', builder: (_, __) => const SizedBox()),
        GoRoute(path: '/knowledge', builder: (_, __) => const SizedBox()),
        GoRoute(path: '/insights', builder: (_, __) => const SizedBox()),
        GoRoute(path: '/log', builder: (_, __) => const SizedBox()),
        GoRoute(path: '/settings', builder: (_, __) => const SizedBox()),
        GoRoute(path: '/comfort', builder: (_, __) => const SizedBox()),
      ],
    );
    return UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(
        routerConfig: router,
        builder: (ctx, routerChild) {
          final mq = MediaQuery.of(ctx);
          return MediaQuery(
            data: mq.copyWith(
              size: size,
              textScaler: TextScaler.linear(textScale),
            ),
            child: routerChild!,
          );
        },
      ),
    );
  }

  Future<void> settleFrames(WidgetTester tester, {int count = 6}) async {
    for (int i = 0; i < count; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 70));
    }
    await tester.pump(const Duration(milliseconds: 200));
  }

  group('Section 1 & 2 — Day-Wise Chat History, Midnight Split & Resume Gating', () {
    test('groups multiple same-day visits into one day entry and splits across local midnight', () {
      final day1Morning = DateTime(2026, 12, 8, 9, 15);
      final day1Evening = DateTime(2026, 12, 8, 23, 55);
      final day2AfterMidnight = DateTime(2026, 12, 9, 0, 5);

      final raw = [
        {
          'isUser': true,
          'text': 'My sleep was broken last night.',
          'time': day1Morning.toIso8601String(),
        },
        {
          'isUser': false,
          'text': 'Restorative recovery helps after light sleep.',
          'time': day1Morning.add(const Duration(minutes: 1)).toIso8601String(),
        },
        {
          'isUser': true,
          'text': 'Still low energy late tonight.',
          'time': day1Evening.toIso8601String(),
        },
        {
          'isUser': true,
          'text': 'My period cramps just started.',
          'time': day2AfterMidnight.toIso8601String(),
        },
      ];

      final threads = ChatHistoryService.groupByLocalDay(
        raw,
        nowOverride: DateTime(2026, 12, 10, 12, 0),
      );

      expect(threads.length, 2);
      expect(threads[0].dayKey, '2026-12-09');
      expect(threads[0].messages.length, 1);
      expect(threads[0].displayTitle, contains('Cramps'));
      expect(threads[1].dayKey, '2026-12-08');
      expect(threads[1].messages.length, 3);
      expect(threads[1].displayTitle, 'Sleep & energy');
    });

    test('sensitive or trivial turns fall back to neutral calendar date label without speculation', () {
      final day = DateTime(2026, 12, 6);
      final sensitive = ChatHistoryService.buildTopicTitle([
        {
          'isUser': true,
          'text': 'We had unprotected sex yesterday and I am worried.',
          'time': day.toIso8601String(),
        },
      ], day, nowOverride: DateTime(2026, 12, 10));
      expect(sensitive.isSpecific, isFalse);
      expect(sensitive.title, 'Sunday, Dec 6');

      final greeting = ChatHistoryService.buildTopicTitle([
        {
          'isUser': true,
          'text': 'Hi Luna',
          'time': day.toIso8601String(),
        },
      ], day, nowOverride: DateTime(2026, 12, 10));
      expect(greeting.isSpecific, isFalse);
    });

    test('migration idempotently normalizes legacy flat chat and recovers sending state as failed', () async {
      final raw = [
        {
          'isUser': true,
          'text': 'Headache since noon',
          'time': DateTime(2026, 12, 9, 13, 0).toIso8601String(),
          'deliveryState': 'sending',
          'turnId': 't-1',
        },
      ];

      await StorageService.saveLastChatSession(raw, markDirty: true);
      final firstRead = StorageService.getLastChatSession();
      final secondRead = StorageService.getLastChatSession();

      expect(firstRead.length, 1);
      expect(firstRead.single['deliveryState'], 'failed');
      expect(secondRead.single['turnId'], 't-1');
    });

    test('resume preview ignores empty or greeting-only sessions', () {
      expect(ChatHistoryService.getResumablePreview(const []), isNull);
      expect(
        ChatHistoryService.getResumablePreview([
          {
            'isUser': false,
            'text': 'Hey -- how are you feeling today?',
            'time': DateTime(2026, 12, 10, 9, 0).toIso8601String(),
          },
        ]),
        isNull,
      );
      expect(
        ChatHistoryService.getResumablePreview([
          {
            'isUser': true,
            'text': 'Feeling tired today',
            'time': DateTime(2026, 12, 10, 9, 5).toIso8601String(),
          },
        ])?.snippet,
        'Feeling tired today',
      );
    });

    testWidgets(
      'HomeScreen hides Continue conversation when only bot greeting exists, and shows it after genuine turn',
      (tester) async {
        await tester.runAsync(() async {
          await seedUser();
          await StorageService.saveLastChatSession([
            {
              'isUser': false,
              'text': 'Hey Lea, checking in softly today.',
              'time': DateTime.now().toIso8601String(),
            },
          ]);
        });
        final container = await tester.runAsync(readyContainer);
        addTearDown(container!.dispose);

        await tester.pumpWidget(wrapScreen(container, const HomeScreen()));
        await settleFrames(tester);
        expect(find.text('Continue conversation'), findsNothing);

        await tester.runAsync(() async {
          await StorageService.saveLastChatSession([
            {
              'isUser': true,
              'text': 'Slept poorly last night.',
              'time': DateTime.now().toIso8601String(),
            },
          ]);
        });
        await tester.pump();
        await settleFrames(tester);
        expect(find.text('Continue conversation'), findsOneWidget);
      },
    );

    testWidgets(
      'LunaAiScreen chat Retry recovers failed reply without duplicating user message',
      (tester) async {
        await tester.runAsync(() async {
          await seedUser();
          DeepSeekService.setApiKey('test-key-retry');
        });
        var callCount = 0;
        DeepSeekService.clientOverride = MockClient((_) async {
          callCount++;
          if (callCount == 1) {
            return http.Response('offline', 503);
          }
          return http.Response(
            jsonEncode({
              'choices': [
                {
                  'message': {
                    'content': 'Recovered response after retry.\n\nEverything is safe.',
                  }
                }
              ]
            }),
            200,
          );
        });
        final container = await tester.runAsync(readyContainer);
        addTearDown(container!.dispose);

        await tester.pumpWidget(
          wrapScreen(container, const LunaAiScreen(resume: 'true')),
        );
        await settleFrames(tester);

        await tester.enterText(
          find.byType(TextField),
          'Tell me something reassuring right now',
        );
        await tester.pump();
        await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 120)));
        await settleFrames(tester);

        expect(find.text('Retry'), findsOneWidget);
        expect(find.text('Tell me something reassuring right now'), findsOneWidget);

        await tester.tap(find.text('Retry'));
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 120)));
        await settleFrames(tester);

        expect(find.text('Retry'), findsNothing);
        expect(find.text('Tell me something reassuring right now'), findsOneWidget);
        expect(find.textContaining('Recovered response after retry.'), findsOneWidget);
        expect(callCount, 2);
      },
    );

    testWidgets(
      'Day-wise History menu switches to older day and follow-up saves under Today',
      (tester) async {
        final older = DateTime.now().addCalendarDays(-3);
        await tester.runAsync(() async {
          await seedUser();
          DeepSeekService.setApiKey('test-key-days');
          await StorageService.saveLastChatSession([
            {
              'isUser': true,
              'text': 'My stomach felt bloated around noon.',
              'time': older.toIso8601String(),
              'turnId': 'old-1',
            },
            {
              'isUser': false,
              'text': 'Warm water and gentle movement help ease bloating.',
              'time': older.add(const Duration(minutes: 1)).toIso8601String(),
              'turnId': 'old-1',
            },
          ]);
        });
        DeepSeekService.clientOverride = MockClient((req) async {
          final body = jsonDecode(req.body) as Map<String, dynamic>;
          final msgs = (body['messages'] as List).cast<Map>();
          final sawOldContext = msgs.any(
            (m) => m['content'].toString().contains('bloated'),
          );
          return http.Response(
            jsonEncode({
              'choices': [
                {
                  'message': {
                    'content': sawOldContext
                        ? 'Continuing from our bloating note: today looks much steadier.'
                        : 'Missing prior context.'
                  }
                }
              ]
            }),
            200,
          );
        });
        final container = await tester.runAsync(readyContainer);
        addTearDown(container!.dispose);

        await tester.pumpWidget(
          wrapScreen(container, const LunaAiScreen(resume: 'true')),
        );
        await settleFrames(tester);

        await tester.tap(find.byIcon(Icons.history_rounded));
        await settleFrames(tester);
        expect(find.text('Chat History'), findsOneWidget);
        expect(find.text('Body symptoms'), findsWidgets);
        await tester.tap(find.byIcon(Icons.close_rounded));
        await settleFrames(tester);

        await tester.enterText(find.byType(TextField), 'How does it relate today?');
        await tester.pump();
        await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 120)));
        await settleFrames(tester);

        expect(
          find.textContaining('Continuing from our bloating note'),
          findsOneWidget,
        );
        final todayKey = ChatHistoryService.localDayKey(DateTime.now());
        final threads = ChatHistoryService.groupByLocalDay(
          StorageService.getLastChatSession(),
        );
        expect(threads.first.dayKey, todayKey);
        expect(threads.length, 2);
      },
    );
  });

  group('Section 3 — Quiet Home & Corrected Welcome Hierarchy', () {
    testWidgets(
      'Home excludes Memories shortcuts and renders Welcome CTA taller than Restore secondary link on 320x568 and 360x640 @1.5x',
      (tester) async {
        await tester.runAsync(() => seedUser(unknownCycle: true, anchored: false));
        final container = await tester.runAsync(readyContainer);
        addTearDown(container!.dispose);

        await tester.binding.setSurfaceSize(const Size(360, 640));
        await tester.pumpWidget(
          wrapScreen(container, const HomeScreen(), size: const Size(360, 640)),
        );
        await settleFrames(tester);
        expect(find.text('Memories'), findsNothing);
        expect(find.text('What Luna knows'), findsNothing);

        for (final spec in [(const Size(320, 568), 1.0), (const Size(360, 640), 1.5)]) {
          await tester.binding.setSurfaceSize(spec.$1);
          await tester.pumpWidget(
            MaterialApp(
              home: MediaQuery(
                data: MediaQueryData(
                  size: spec.$1,
                  textScaler: TextScaler.linear(spec.$2),
                ),
                child: Scaffold(
                  body: Center(
                    child: Padding(
                      padding: const EdgeInsets.all(20),
                      child: FirstLaunchWelcomeActions(
                        onStartNew: () {},
                        onRestoreHistory: () {},
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          await settleFrames(tester);

          final newBtn = find.ancestor(
            of: find.text("I'm new to Luna"),
            matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
          );
          final restoreInk = find.ancestor(
            of: find.text('Already using Luna? Restore your history'),
            matching: find.byType(InkWell),
          );
          final newHeight = tester.getSize(newBtn).height;
          final restoreHeight = tester.getSize(restoreInk).height;
          expect(newHeight, greaterThan(restoreHeight));
          expect(tester.takeException(), isNull);
        }
        await tester.binding.setSurfaceSize(null);
      },
    );
  });

  group('Section 4 & 5 — Selection Geometry Invariance & Redesigned Nutrition', () {
    testWidgets(
      'Fast Food -> Warm & Soupy -> Fast Food keeps craving card and Diet Preference Rect identical within 0.0px',
      (tester) async {
        await tester.runAsync(() => seedUser());
        DeepSeekService.clientOverride = MockClient(
          (_) async => http.Response('offline', 503),
        );
        final container = await tester.runAsync(readyContainer);
        addTearDown(container!.dispose);

        await tester.binding.setSurfaceSize(const Size(360, 640));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          wrapScreen(
            container,
            const Scaffold(body: CycleNutritionSheet()),
            size: const Size(360, 640),
          ),
        );
        await settleFrames(tester);

        await tester.scrollUntilVisible(
          find.text('Warm & Soupy'),
          80,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.ensureVisible(find.text('Fresh & Crisp'));
        await settleFrames(tester, count: 2);

        Rect fastRect() => tester.getRect(find.text('Fast Food'));
        Rect warmRect() => tester.getRect(find.text('Warm & Soupy'));
        Rect belowRowRect() => tester.getRect(find.text('Fresh & Crisp'));

        final baseFast = fastRect();
        final baseWarm = warmRect();
        final baseBelow = belowRowRect();

        await tester.tap(find.text('Warm & Soupy'));
        await settleFrames(tester, count: 4);

        expect((fastRect().top - baseFast.top).abs(), lessThan(0.05));
        expect((warmRect().top - baseWarm.top).abs(), lessThan(0.05));
        expect((belowRowRect().top - baseBelow.top).abs(), lessThan(0.05));
        expect((belowRowRect().height - baseBelow.height).abs(), lessThan(0.05));

        await tester.tap(find.text('Fast Food'));
        await settleFrames(tester, count: 4);

        expect((fastRect().top - baseFast.top).abs(), lessThan(0.05));
        expect((warmRect().top - baseWarm.top).abs(), lessThan(0.05));
        expect((belowRowRect().top - baseBelow.top).abs(), lessThan(0.05));
      },
    );

    testWidgets(
      'LogScreen mood, flow & symptom selections keep layout geometry unchanged without vertical shift',
      (tester) async {
        await tester.runAsync(() => seedUser());
        DeepSeekService.clientOverride = MockClient(
          (_) async => http.Response('offline', 503),
        );
        final container = await tester.runAsync(readyContainer);
        addTearDown(container!.dispose);

        await tester.binding.setSurfaceSize(const Size(360, 640));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          wrapScreen(container, const LogScreen(), size: const Size(360, 640)),
        );
        await settleFrames(tester);

        final flowBefore = tester.getRect(find.text('Medium'));
        final energyBefore = tester.getRect(find.text('ENERGY'));

        await tester.tap(find.text('😊'));
        await settleFrames(tester, count: 3);
        expect((tester.getRect(find.text('ENERGY')).top - energyBefore.top).abs(), lessThan(0.05));

        await tester.scrollUntilVisible(
          find.text('Medium'),
          100,
          scrollable: find.byType(Scrollable).first,
        );
        final mediumTop = tester.getRect(find.text('Medium')).top;
        await tester.tap(find.text('Medium'));
        await settleFrames(tester, count: 3);
        expect((tester.getRect(find.text('Medium')).top - mediumTop).abs(), lessThan(0.05));
        expect((tester.getRect(find.text('Medium')).height - flowBefore.height).abs(), lessThan(0.05));
      },
    );

    test('Nutrition fallback differs across all cravings & diets and forbids animal items for veg/vegan', () async {
      await seedUser();
      final warmVegan = await DeepSeekService.getCycleNutritionAdvice(
        userName: 'Lea',
        hasCycleAnchor: true,
        phase: CyclePhase.menstrual,
        dayOfCycle: 2,
        cycleLength: 28,
        dietType: 'vegan',
        cravingVibe: 'warm_soupy',
      );
      final fastVegan = await DeepSeekService.getCycleNutritionAdvice(
        userName: 'Lea',
        hasCycleAnchor: true,
        phase: CyclePhase.menstrual,
        dayOfCycle: 2,
        cycleLength: 28,
        dietType: 'vegan',
        cravingVibe: 'fast_food',
      );
      final retryWarmVegan = await DeepSeekService.getCycleNutritionAdvice(
        userName: 'Lea',
        hasCycleAnchor: true,
        phase: CyclePhase.menstrual,
        dayOfCycle: 2,
        cycleLength: 28,
        dietType: 'vegan',
        cravingVibe: 'warm_soupy',
        variation: 1,
      );

      expect(warmVegan.mustAvoid, isEmpty);
      expect(warmVegan.meals.length, greaterThanOrEqualTo(2));
      expect(warmVegan.primaryMeal!.name, isNot(equals(fastVegan.primaryMeal!.name)));
      expect(retryWarmVegan.primaryMeal!.name, isNot(equals(warmVegan.primaryMeal!.name)));

      for (final d in ['vegan', 'veg']) {
        for (final c in ['fast_food', 'warm_soupy', 'fresh_salad', 'sweet_treat', 'home_cooked', 'quick_snack']) {
          final rx = NutritionPrescription.smartFallback(
            dietType: d,
            cravingVibe: c,
            phase: CyclePhase.menstrual,
            hasCycleAnchor: true,
          );
          final fullText = rx.meals
              .map((m) => '${m.name} ${m.ingredients.join(" ")}')
              .join(' ')
              .toLowerCase();
          expect(fullText.contains('bone broth'), isFalse, reason: '$d/$c leaked bone broth');
          expect(fullText.contains('chicken'), isFalse, reason: '$d/$c leaked chicken');
          expect(fullText.contains('salmon'), isFalse, reason: '$d/$c leaked salmon');
          expect(fullText.contains('tuna'), isFalse, reason: '$d/$c leaked tuna');
          if (d == 'vegan') {
            expect(fullText.contains('paneer'), isFalse, reason: 'vegan/$c leaked paneer');
            expect(fullText.contains('egg'), isFalse, reason: 'vegan/$c leaked egg');
            expect(fullText.contains('honey'), isFalse, reason: 'vegan/$c leaked honey');
          }
        }
      }
    });

    testWidgets(
      'CycleNutritionSheet preserves Vegan preference across Try another idea and hides WORTH SKIPPING',
      (tester) async {
        await tester.runAsync(() => seedUser());
        DeepSeekService.clientOverride = MockClient(
          (_) async => http.Response('offline', 503),
        );
        final container = await tester.runAsync(readyContainer);
        addTearDown(container!.dispose);

        await tester.binding.setSurfaceSize(const Size(393, 851));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          wrapScreen(container, const Scaffold(body: CycleNutritionSheet())),
        );
        await settleFrames(tester);

        await tester.tap(find.text('Vegan'));
        await settleFrames(tester);
        await tester.tap(find.text('Warm & Soupy'));
        await settleFrames(tester);

        final askBtn = find.text('Ask Luna What To Eat ✨');
        await tester.scrollUntilVisible(
          askBtn,
          140,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(askBtn);
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
        await settleFrames(tester);

        expect(find.text('VEGAN'), findsOneWidget);
        expect(find.textContaining('WORTH SKIPPING'), findsNothing);
        expect(find.text('Golden Coconut Red Lentil Dal with Fresh Ginger & Spinach'), findsOneWidget);

        await tester.tap(find.text('Golden Coconut Red Lentil Dal with Fresh Ginger & Spinach'));
        await settleFrames(tester);
        expect(find.text('Red lentils'), findsOneWidget);

        await tester.scrollUntilVisible(
          find.text('Try another idea'),
          140,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(find.text('Try another idea'));
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
        await settleFrames(tester);

        expect(find.text('VEGAN'), findsOneWidget);
        expect(StorageService.dietPreference, 'vegan');
        expect(find.text('Miso Mushroom Noodle Broth with Buckwheat Soba & Bok Choy'), findsOneWidget);
      },
    );
  });

  group('Section 6 — Insights Summary, Learn Mechanics & Science Auto-Tile / Dedup / Delete', () {
    test('Science classifier distinguishes general science from personal queries and deduplicates synonyms', () {
      final general = ScienceLibraryService.classifyQuestion('What causes period cramps?');
      expect(general.shouldSaveAsTile, isTrue);
      expect(general.neutralTitle, 'What causes period cramps?');

      final personal = ScienceLibraryService.classifyQuestion('Why were my cramps worse last night?');
      expect(personal.isGeneralEducational, isFalse);
      expect(personal.shouldSaveAsTile, isFalse);

      final clinical = ScienceLibraryService.classifyQuestion('Should I take 800mg ibuprofen right now?');
      expect(clinical.isGeneralEducational, isFalse);

      const custom = ScienceTopicCardData(
        id: 'c-1',
        question: 'What causes period cramps?',
        tag: 'Biology',
        summary: 'Prostaglandins cause uterine contractions.',
      );
      final dup = ScienceLibraryService.classifyQuestion(
        'Why do people get menstrual cramps?',
        existingCustom: const [custom],
      );
      expect(dup.duplicateOfTitle, 'What causes period cramps?');
      expect(dup.shouldSaveAsTile, isFalse);
    });

    test('Custom Science tiles persist per-account, isolate across scopes, and round-trip in .luna backup', () async {
      await seedUser();
      await StorageService.addCustomScienceTile(
        const ScienceTopicCardData(
          id: 'c-cramp',
          question: 'What causes period cramps?',
          tag: 'Biology',
          summary: 'Prostaglandins trigger temporary uterine contractions.',
          sourceNote: 'ACOG FAQ',
        ),
      );
      expect(StorageService.getCustomScienceTiles().length, 1);

      final exported = await PortableBackupService.exportEncryptedJson(password: 'luna-1234');
      final preview = await PortableBackupService.inspectEncryptedJson(
        rawJson: exported,
        password: 'luna-1234',
      );
      expect(preview.snapshot.customScienceTiles.length, 1);
      expect(
        preview.snapshot.customScienceTiles.single['question'],
        'What causes period cramps?',
      );

      await StorageService.switchAccountScope('uid_other', uid: 'other-uid');
      expect(StorageService.getCustomScienceTiles(), isEmpty);

      await StorageService.switchAccountScope(StorageService.guestScope);
      expect(StorageService.getCustomScienceTiles().length, 1);
    });

    testWidgets(
      'KnowledgeScreen Science tab adds general question as tile, keeps personal private, deduplicates, and supports discreet delete',
      (tester) async {
        await tester.runAsync(() => seedUser());
        DeepSeekService.clientOverride = MockClient(
          (_) async => http.Response('offline', 503),
        );
        final container = await tester.runAsync(readyContainer);
        addTearDown(container!.dispose);

        await tester.pumpWidget(wrapScreen(container, const KnowledgeScreen()));
        await settleFrames(tester);

        expect(
          find.text('Why can Day 1 exhaustion feel completely physical?'),
          findsOneWidget,
        );

        await tester.tap(find.text('The Science'));
        await settleFrames(tester);

        await tester.tap(find.text('Got a question? Ask Luna'));
        await settleFrames(tester);

        await tester.enterText(
          find.byType(TextField),
          'Why were my cramps worse last night?',
        );
        await tester.tap(find.text('Ask'));
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
        await settleFrames(tester);
        expect(find.textContaining('Kept private'), findsOneWidget);
        expect(StorageService.getCustomScienceTiles(), isEmpty);

        await tester.enterText(
          find.byType(TextField),
          'What causes period cramps?',
        );
        await tester.tap(find.text('Ask'));
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
        await settleFrames(tester);
        expect(find.text('Added to your Science topics below.'), findsOneWidget);
        expect(StorageService.getCustomScienceTiles().length, 1);
        expect(find.text('What causes period cramps?'), findsOneWidget);

        await tester.tap(find.byIcon(Icons.more_horiz_rounded).first);
        await settleFrames(tester);
        await tester.tap(find.text('Remove topic'));
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
        await settleFrames(tester);
        expect(StorageService.getCustomScienceTiles(), isEmpty);
        expect(find.text('What causes period cramps?'), findsNothing);
      },
    );

    testWidgets(
      'LunaAiScreen mood tiles (360@1.5x) & KnowledgeScreen chips maintain 0.0px geometry, LogScreen hides Flow/Cramps on Follicular day, and InsightsScreen shows check-in summary',
      (tester) async {
        final follicularStart = DateTime.now().toCalendarDate().addCalendarDays(-8);
        await tester.runAsync(() async {
          await seedUser(anchored: false);
          await StorageService.saveProfile(
            UserProfile(
              id: 'u-p3-fol',
              name: 'Lea',
              averageCycleLength: 28,
              averagePeriodLength: 5,
              lastPeriodStart: follicularStart,
              createdAt: follicularStart.addCalendarDays(-40),
            ),
          );
          await StorageService.savePeriodEntry(
            PeriodEntry(
              id: 'p-fol-1',
              startDate: follicularStart,
              endDate: follicularStart.addCalendarDays(4),
              source: 'logged',
            ),
            markStart: true,
          );
        });
        final container = await tester.runAsync(readyContainer);
        addTearDown(container!.dispose);

        // 1. LogScreen on Follicular Day 9 (outside bleed window) hides Flow & Cramps.
        await tester.binding.setSurfaceSize(const Size(393, 851));
        await tester.pumpWidget(wrapScreen(container, const LogScreen()));
        await settleFrames(tester);
        expect(find.textContaining('PERIOD FLOW'), findsNothing);
        expect(find.text('CRAMPS'), findsNothing);

        // 2. LunaAiScreen 360x640 @ 1.5x mood grid keeps constant height & position.
        await tester.binding.setSurfaceSize(const Size(360, 640));
        await tester.pumpWidget(
          wrapScreen(
            container,
            const LunaAiScreen(),
            size: const Size(360, 640),
            textScale: 1.5,
          ),
        );
        await settleFrames(tester);
        final mehBefore = tester.getRect(find.text('Meh, okay'));
        final decentBefore = tester.getRect(find.text('Decent actually'));
        await tester.tap(find.text('Meh, okay'));
        await settleFrames(tester, count: 3);
        expect((tester.getRect(find.text('Meh, okay')).top - mehBefore.top).abs(), lessThan(0.05));
        expect((tester.getRect(find.text('Decent actually')).top - decentBefore.top).abs(), lessThan(0.05));
        await tester.tap(find.text('Decent actually'));
        await settleFrames(tester, count: 3);
        expect((tester.getRect(find.text('Meh, okay')).top - mehBefore.top).abs(), lessThan(0.05));

        // 3. KnowledgeScreen phase chips keep constant geometry on tap.
        await tester.binding.setSurfaceSize(const Size(393, 851));
        await tester.pumpWidget(wrapScreen(container, const KnowledgeScreen()));
        await settleFrames(tester);
        final phaseChipsScroll = find.byType(SingleChildScrollView).first;
        final folChip = find.descendant(
          of: phaseChipsScroll,
          matching: find.text('Follicular'),
        );
        final ovChip = find.descendant(
          of: phaseChipsScroll,
          matching: find.text('Ovulation'),
        );
        await tester.ensureVisible(ovChip);
        await settleFrames(tester, count: 2);
        final folBefore = tester.getRect(folChip);
        final ovBefore = tester.getRect(ovChip);
        await tester.tap(ovChip);
        await settleFrames(tester, count: 3);
        expect((tester.getRect(folChip).top - folBefore.top).abs(), lessThan(0.05));
        expect((tester.getRect(ovChip).top - ovBefore.top).abs(), lessThan(0.05));

        // 4. InsightsScreen displays factual check-in summary rather than Phase Science lectures.
        await tester.pumpWidget(wrapScreen(container, const InsightsScreen()));
        await settleFrames(tester);
        expect(find.text('What Your Check-ins Show'), findsOneWidget);
        expect(find.textContaining('Phase Science:'), findsNothing);

        await tester.binding.setSurfaceSize(null);
      },
    );
  });
}
