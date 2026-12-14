// Luna v1.2.24.1 audit. Run from the project root with flutter test --no-pub test/luna_stability_audit_test.dart
// Synthetic profiles only. The fixture adapts test/v12241_blockers_regression_test.dart.
import 'dart:ffi' show Abi;
import 'package:luna_app/features/settings/version_manager_screen.dart';
import 'package:luna_app/features/log/log_screen.dart';
import 'package:luna_app/core/models/period_entry.dart';
import 'package:luna_app/core/services/period_action_decision.dart';
import 'package:go_router/go_router.dart';
import 'package:luna_app/core/services/chat_history_service.dart';
import 'package:luna_app/core/models/luna_memory_entry.dart';
import 'package:luna_app/core/services/portable_backup_service.dart';
import 'package:luna_app/features/home/home_screen.dart';
import 'package:luna_app/features/calendar/calendar_screen.dart';
import 'package:luna_app/features/insights/insights_screen.dart';
import 'package:luna_app/features/knowledge/knowledge_screen.dart';
import 'package:luna_app/features/comfort/comfort_screen.dart';
import 'package:luna_app/features/nutrition/cycle_nutrition_sheet.dart';
import 'package:luna_app/features/settings/settings_screen.dart';
import 'package:luna_app/features/settings/luna_memories_screen.dart';
import 'package:luna_app/features/onboarding/onboarding_screen.dart';
import 'package:luna_app/core/constants/phase_constants.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:luna_app/core/models/log_entry.dart';
import 'package:luna_app/core/models/user_profile.dart';
import 'package:luna_app/core/providers/cycle_provider.dart';
import 'package:luna_app/core/services/cloud_ground_truth_service.dart';
import 'package:luna_app/core/services/cycle_engine.dart';
import 'package:luna_app/core/services/deepseek_service.dart';
import 'package:luna_app/core/services/google_auth_bridge.dart';
import 'package:luna_app/core/services/google_vault_service.dart';
import 'package:luna_app/core/services/storage_service.dart';
import 'package:luna_app/core/services/vault_merge_planner.dart';
import 'package:luna_app/features/luna_ai/luna_ai_screen.dart';

class _FakeVaultSession implements VaultAuthSession {
  @override
  final String uid;
  @override
  final String? email;
  @override
  final String? displayName;

  const _FakeVaultSession({
    required this.uid,
    this.email,
    this.displayName,
  });

  @override
  Future<String?> getIdToken({bool forceRefresh = false}) async => 'tok-$uid';
}

void _installOfflineGoogleFontsAssets() {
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

Future<void> _drainUi(WidgetTester tester, {int cycles = 12}) async {
  for (int i = 0; i < cycles; i++) {
    await tester.pump(const Duration(milliseconds: 60));
    await tester
        .runAsync(() => Future.delayed(const Duration(milliseconds: 60)));
  }
  await tester.pump(const Duration(milliseconds: 120));
}

Future<void> _disposeTree(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 600));
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(milliseconds: 600));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDir;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    _installOfflineGoogleFontsAssets();
  });

  Future<void> initFreshDb({
    DateTime? anchor,
    int avgCycleLength = 28,
    int avgPeriodLength = 5,
    bool cycleUnknown = false,
  }) async {
    SharedPreferences.setMockInitialValues({
      'onboarding_complete': true,
      'cycle_length_unknown': cycleUnknown,
    });
    tempDir = await Directory.systemTemp.createTemp('luna_12241_');
    await databaseFactory.setDatabasesPath(tempDir.path);
    CloudGroundTruthService.resetQueueForTest();
    DeepSeekService.resetForTest();
    GoogleAuthBridge.resetForTest();
    GoogleVaultService.resetForTest();
    await StorageService.init();
    await StorageService.saveProfile(
      UserProfile(
        id: 'user-undo',
        name: 'Ananya',
        averageCycleLength: avgCycleLength,
        averagePeriodLength: avgPeriodLength,
        lastPeriodStart: anchor,
        createdAt: DateTime(2025, 1, 1),
      ),
    );
  }

  tearDown(() async {
    DeepSeekService.resetForTest();
    GoogleAuthBridge.resetForTest();
    GoogleVaultService.resetForTest();
    await StorageService.closeForTest();
    try {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    } catch (_) {}
  });

  const session = _FakeVaultSession(
    uid: 'probe',
    email: 'probe@example.test',
    displayName: 'Test profile',
  );
  final date = DateTime(2026, 12, 12);

  Future<void> vaultSetup() async {
    await initFreshDb();
    VaultMergePlanner.defaultRecoveryDirOverride = tempDir;
    await StorageService.setGoogleVaultBinding(uid: session.uid);
    final profile = StorageService.getProfile()!;
    await StorageService.switchAccountScope(
        StorageService.uidScope(session.uid),
        uid: session.uid);
    await StorageService.saveProfile(profile);
    await StorageService.setOnboardingComplete();
  }

  Future<Map<String, dynamic>> snapshot() async =>
      (await VaultSnapshotData.captureLocal())!.toVaultPayload(
          accountKey: session.uid,
          displayId: session.uid,
          timestampUtc: DateTime.now().toUtc());

  Future<ProviderContainer> readyContainer() async {
    final c = ProviderContainer();
    await c.read(periodHistoryProvider.notifier).ready;
    await c.read(logEntriesProvider.notifier).ready;
    return c;
  }

  test('AUDIT Vault merge with field clearance and independent edit', () async {
    await initFreshDb();
    VaultSnapshotData snap(
            {bool clear = false,
            bool energy = false,
            bool unknownPeriod = false,
            bool notify = false}) =>
        VaultSnapshotData(
            profile: StorageService.getProfile()!,
            periods: [],
            logs: [
              LogEntry(
                  id: 'd',
                  date: date,
                  symptoms: clear ? [] : ['Headache'],
                  notes: clear ? null : 'old note',
                  energyLevel: energy ? 4 : null,
                  mood: MoodLevel.decent)
            ],
            memories: [],
            unknownCycle: false,
            unknownPeriod: unknownPeriod,
            dietPreference: 'veg',
            onboardingComplete: true,
            chatSession: [],
            syncMeta: {},
            notifications: {'notif_daily_checkin': notify},
            refinement: {});
    final plan = VaultMergePlanner.plan(
        local: snap(clear: true),
        incoming: snap(energy: true),
        baseline: snap());
    final l = plan
        .buildResolvedSnapshot({}, requireExplicitResolution: true)
        .logs
        .single;
    debugPrint(
        'AUDIT merge conflicts=${plan.conflicts.length} auto=${plan.hasAutoMergedChanges} symptoms=${l.symptoms} notes=${l.notes} energy=${l.energyLevel}');
    expect(l.symptoms, isEmpty);
    expect(l.notes, isNull);
    expect(l.energyLevel, 4);
  });
  test('AUDIT sync without server revision', () async {
    await vaultSetup();
    await StorageService.saveLogEntry(
        LogEntry(id: 'a', date: date, symptoms: ['Headache']));
    var server = await snapshot();
    var sent = false;
    final res = await http.runWithClient(
        () => GoogleVaultService.syncNow(session),
        () => MockClient((req) async {
              if (req.method == 'GET') {
                final body = jsonEncode(server);
                (server['absolute_ground_truth']['log_entries'] as List).add(
                    LogEntry(
                        id: 'b',
                        date: date.addCalendarDays(-2),
                        symptoms: ['Fatigue']).toMap());
                return http.Response(body, 200);
              }
              sent = true;
              debugPrint('AUDIT conditional header=${req.headers['if-match']}');
              server = jsonDecode(req.body);
              return http.Response('{}', 200);
            }));
    debugPrint(
        'AUDIT sync sent=$sent success=${res.success} logs after=${VaultSnapshotData.parseVaultPayload(server).logs.length}');
    expect(VaultSnapshotData.parseVaultPayload(server).logs.length, 2);
  });
  testWidgets('AUDIT existing log left open during another edit',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(410, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    late ProviderContainer c;
    final now = CycleEngine.currentNow().toCalendarDate();
    await tester.runAsync(() async {
      await initFreshDb();
      await StorageService.saveLogEntry(
          LogEntry(id: 'd', date: now, symptoms: ['Headache']));
      c = await readyContainer();
    });
    addTearDown(c.dispose);
    final router = GoRouter(routes: [
      GoRoute(path: '/', builder: (_, __) => const LogScreen()),
      GoRoute(path: '/home', builder: (_, __) => const Scaffold())
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
        container: c, child: MaterialApp.router(routerConfig: router)));
    await _drainUi(tester);
    final symptom = find.text('Bloating').first;
    await tester.ensureVisible(symptom);
    await tester.tap(symptom);
    await _drainUi(tester, cycles: 2);
    await tester.runAsync(() async {
      await c.read(logEntriesProvider.notifier).addEntry(LogEntry(
          id: 'd',
          date: now,
          symptoms: ['Headache'],
          energyLevel: 4,
          notes: 'parallel edit'));
    });
    await _drainUi(tester, cycles: 3);
    await tester.tap(find.textContaining('Save today').last);
    await _drainUi(tester);
    final saved =
        await tester.runAsync(() => StorageService.getLogForDate(now));
    debugPrint('AUDIT stale screen saved=${saved?.toMap()}');
    await _disposeTree(tester);
    expect(saved?.notes, 'parallel edit');
  });
  test('AUDIT remote-only period uncertainty and reminder edits', () async {
    await initFreshDb();
    VaultSnapshotData snap(
            {bool clear = false,
            bool energy = false,
            bool unknownPeriod = false,
            bool notify = false}) =>
        VaultSnapshotData(
            profile: StorageService.getProfile()!,
            periods: [],
            logs: [
              LogEntry(
                  id: 'd',
                  date: date,
                  symptoms: clear ? [] : ['Headache'],
                  notes: clear ? null : 'old note',
                  energyLevel: energy ? 4 : null,
                  mood: MoodLevel.decent)
            ],
            memories: [],
            unknownCycle: false,
            unknownPeriod: unknownPeriod,
            dietPreference: 'veg',
            onboardingComplete: true,
            chatSession: [],
            syncMeta: {},
            notifications: {'notif_daily_checkin': notify},
            refinement: {});
    final p = VaultMergePlanner.plan(
        local: snap(),
        incoming: snap(unknownPeriod: true, notify: true),
        baseline: snap());
    final r = p.buildResolvedSnapshot({}, requireExplicitResolution: true);
    debugPrint(
        'AUDIT pref conflicts=${p.conflicts.length} auto=${p.hasAutoMergedChanges} unknown=${r.unknownPeriod} notification=${r.notifications}');
    expect(r.unknownPeriod, isTrue);
    expect(r.notifications['notif_daily_checkin'], isTrue);
  });
  for (final text in [
    "I'm on day 3 of antibiotics",
    "Today is day 2 of my cold",
    "I don't want to record that I am bloated",
    "No more cramps or headache",
    "My sister started her period yesterday",
    "My period started 3 days ago but today I'm just spotting",
    "I had cramps, no headache or nausea",
    "I'm just spotting today"
  ]) {
    testWidgets('AUDIT Chat: $text', (tester) async {
      await tester.binding.setSurfaceSize(const Size(412, 915));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final c = ProviderContainer();
      addTearDown(c.dispose);
      await tester.runAsync(() async {
        await initFreshDb();
        DeepSeekService.setApiKey('mock-key');
        DeepSeekService.clientOverride = MockClient((_) async => http.Response(
            jsonEncode({
              'choices': [
                {
                  'message': {'content': 'Okay'}
                }
              ]
            }),
            200));
        await c.read(periodHistoryProvider.notifier).ready;
        await c.read(logEntriesProvider.notifier).ready;
      });
      await tester.pumpWidget(UncontrolledProviderScope(
          container: c,
          child: const MaterialApp(home: LunaAiScreen(resume: 'true'))));
      await tester.pump(const Duration(milliseconds: 250));
      await tester.enterText(find.byType(TextField), text);
      await tester.pump();
      await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
      await _drainUi(tester, cycles: 10);
      final rows = await tester.runAsync(() => StorageService.getLogEntries());
      final hist =
          await tester.runAsync(() => StorageService.getPeriodHistory());
      debugPrint(
          'AUDIT Chat "$text": starts=${hist!.map((e) => e.startDate)} saved=${rows!.map((e) => "${e.symptoms}/${e.flow}/${e.sleepQuality}")} undo=${find.text('Undo').evaluate().length}');
      await _disposeTree(tester);
      if (text.startsWith('My period started')) {
        expect(hist.single.startDate.toCalendarDate(),
            CycleEngine.currentNow().toCalendarDate().addCalendarDays(-3));
      } else if (text.startsWith('I had cramps')) {
        expect(rows.single.symptoms, isNot(contains('Nausea')));
      } else if (text.contains("just spotting today")) {
        expect(hist, isEmpty);
      } else {
        expect(hist, isEmpty);
        expect(rows, isEmpty);
      }
    });
  }
  testWidgets('Local receipt and undo survive an interrupted network reply',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(412, 915));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final c = ProviderContainer();
    addTearDown(c.dispose);
    final response = Completer<http.Response>();
    await tester.runAsync(() async {
      await initFreshDb();
      DeepSeekService.setApiKey('mock-key');
      DeepSeekService.clientOverride = MockClient((_) => response.future);
      await c.read(periodHistoryProvider.notifier).ready;
      await c.read(logEntriesProvider.notifier).ready;
    });
    await tester.pumpWidget(UncontrolledProviderScope(
        container: c,
        child: const MaterialApp(home: LunaAiScreen(resume: 'true'))));
    await tester.pump(const Duration(milliseconds: 250));
    await tester.enterText(find.byType(TextField), 'I have a headache today');
    await tester.pump();
    await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
    await _drainUi(tester, cycles: 15);
    final pending = StorageService.getLastChatSession();
    response.complete(http.Response('{}', 503));
    await _drainUi(tester);
    await _disposeTree(tester);
    expect(pending, hasLength(2));
    expect(pending.last['logRollbacks'], isNotEmpty);
    expect(pending.last['turnId'], pending.first['turnId']);
    expect(StorageService.getLastChatSession(), hasLength(2));
  });

  test('Scoped recovery retention keeps other owners and legacy unknown files',
      () async {
    await initFreshDb();
    final folder = Directory('${tempDir.path}/recovery_points')
      ..createSync(recursive: true);
    for (final n in [1, 2, 3, 4, 5, 6]) {
      File('${folder.path}/pre_merge_$n.json').writeAsStringSync(
          jsonEncode({if (n < 6) 'account_key': n == 5 ? 'B' : 'A'}));
    }
    await StorageService.pruneRecoveryPoints('A', directory: folder, keep: 3);
    expect(folder.listSync(), hasLength(5));
    await StorageService.pruneRecoveryPoints('A', directory: folder);
    expect(folder.listSync(), hasLength(2));
    for (final n in [5, 6]) {
      expect(File('${folder.path}/pre_merge_$n.json').existsSync(), isTrue);
    }
  });

  testWidgets('AUDIT cross midnight reply cannot be lost', (tester) async {
    await tester.binding.setSurfaceSize(const Size(412, 915));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final c = ProviderContainer();
    addTearDown(c.dispose);
    var now = DateTime(2026, 12, 13, 23, 59, 57);
    CycleEngine.clockOverride = () => now;
    addTearDown(() => CycleEngine.clockOverride = null);
    final response = Completer<http.Response>();
    await tester.runAsync(() async {
      await initFreshDb();
      DeepSeekService.setApiKey('mock-key');
      DeepSeekService.clientOverride = MockClient((_) => response.future);
      await c.read(periodHistoryProvider.notifier).ready;
      await c.read(logEntriesProvider.notifier).ready;
    });
    await tester.pumpWidget(UncontrolledProviderScope(
        container: c,
        child: const MaterialApp(home: LunaAiScreen(resume: 'true'))));
    await tester.pump(const Duration(milliseconds: 250));
    await tester.enterText(find.byType(TextField), 'Tell me a short story');
    await tester.pump();
    await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
    await _drainUi(tester, cycles: 7);
    final saved = StorageService.getLastChatSession();
    debugPrint(
        'AUDIT mid-flight saved=${saved.map((m) => "${m['isUser']}:${m['deliveryState']}")}');
    now = DateTime(2026, 12, 14, 0, 0, 2);
    response.complete(http.Response(
        jsonEncode({
          'choices': [
            {
              'message': {'content': 'A little star'}
            }
          ]
        }),
        200));
    await _drainUi(tester);
    final raw = StorageService.getLastChatSession();
    final threads = ChatHistoryService.groupByLocalDay(raw);
    final onScreen = find
        .textContaining('A little star', findRichText: true)
        .evaluate()
        .length;
    debugPrint(
        'AUDIT midnight saved=${raw.map((m) => "${m['text']}@${m['time']}")} days=${threads.map((t) => "${t.dayKey}=${t.messages.length}")} shown=$onScreen');
    await _disposeTree(tester);
    expect(threads.first.messages.length, 2);
  });
  testWidgets('AUDIT resume interrupted user-only saved message',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(412, 915));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final c = ProviderContainer();
    addTearDown(c.dispose);
    await tester.runAsync(() async {
      await initFreshDb();
      await StorageService.saveLastChatSession([
        {
          'isUser': true,
          'text': 'Tell me a short story',
          'turnId': 'interrupted',
          'time': DateTime.now().toIso8601String(),
          'deliveryState': 'sending',
          'actionsExecuted': false
        }
      ]);
      await c.read(periodHistoryProvider.notifier).ready;
      await c.read(logEntriesProvider.notifier).ready;
    });
    await tester.pumpWidget(UncontrolledProviderScope(
        container: c,
        child: const MaterialApp(home: LunaAiScreen(resume: 'true'))));
    await _drainUi(tester);
    final retry = find.text('Retry').evaluate().length;
    debugPrint(
        'AUDIT interrupted visible=${find.textContaining('Tell me a short story', findRichText: true).evaluate().length} state=${StorageService.getLastChatSession().first['deliveryState']} Retry=$retry');
    await _disposeTree(tester);
    expect(retry, 1);
  });
  test('AUDIT end a period on day 5 when active flow already logged on day 6',
      () async {
    await initFreshDb();
    final c = ProviderContainer();
    addTearDown(c.dispose);
    final pp = c.read(periodHistoryProvider.notifier);
    await pp.ready;
    final lp = c.read(logEntriesProvider.notifier);
    await lp.ready;
    final start = date.addCalendarDays(-5);
    await pp.addPeriodStart(start);
    final flow =
        LogEntry(id: 'flow', date: date, flow: FlowLevel.light, symptoms: []);
    await lp.addEntry(flow);
    await pp.recordPeriodStop(date.addCalendarDays(-1));
    debugPrint(
        'AUDIT corrected end=${c.read(periodHistoryProvider).first.endDate}');
    await lp.addEntry(flow.copyWith(notes: 'New note only'));
    debugPrint(
        'AUDIT end after note edit=${c.read(periodHistoryProvider).first.endDate}');
    expect(c.read(periodHistoryProvider).first.endDate, isNotNull);
  });
  test('AUDIT unknown duration after recording only start', () async {
    await initFreshDb(anchor: date.addCalendarDays(-3), cycleUnknown: true);
    await StorageService.setPeriodLengthUnknown(true);
    final p = StorageService.getProfile()!;
    final hist = [PeriodEntry(id: 'p', startDate: date.addCalendarDays(-3))];
    final state = CycleEngine.calculate(p,
        asOf: date, periodHistory: hist, isCycleLengthUnknown: true);
    final decision = PeriodActionDecision.evaluate(
        selectedDate: date,
        today: date,
        profile: p,
        periodHistory: hist,
        dayLog: null,
        isCycleLengthUnknown: true);
    debugPrint(
        'AUDIT unknown duration=${StorageService.isPeriodLengthUnknown()} phase=${state.phase} estimate=${state.isEstimate} label=${decision.statusHeadline} directFlow=${decision.hasSavedActiveBleed}');
    expect(state.isEstimate, isTrue);
  });
  for (final pick in [
    VaultConflictChoice.keepLocal,
    VaultConflictChoice.useIncoming
  ]) {
    test('AUDIT chosen start must be the only saved start $pick', () async {
      await initFreshDb();
      VaultSnapshotData snap(DateTime start, String id) => VaultSnapshotData(
          profile: StorageService.getProfile()!,
          periods: [PeriodEntry(id: 'p$id', startDate: start)],
          logs: [
            LogEntry(
                id: 'l$id',
                date: start,
                periodStarted: true,
                symptoms: ['Headache'])
          ],
          memories: [],
          unknownCycle: false,
          unknownPeriod: false,
          dietPreference: 'veg',
          onboardingComplete: true,
          chatSession: [],
          syncMeta: {},
          notifications: {},
          refinement: {});
      final plan = VaultMergePlanner.plan(
          local: snap(date, 'a'),
          incoming: snap(date.addCalendarDays(-2), 'b'));
      expect(plan.conflicts.length, 1);
      final r = plan.buildResolvedSnapshot({plan.conflicts.first.id: pick},
          requireExplicitResolution: true);
      debugPrint(
          'AUDIT choice=$pick, resolved starts=${r.periods.map((p) => p.startDate)}, flags=${r.logs.map((l) => l.periodStarted)}');
      await VaultMergePlanner.commitSnapshotToActiveContainer(r,
          recoveryDirOverride: tempDir);
      final db = await StorageService.getPeriodHistory();
      debugPrint(
          'AUDIT choice=$pick, database=${db.map((p) => p.startDate)}, profile=${StorageService.getProfile()?.lastPeriodStart}');
      expect(db.length, 1);
      expect(db.single.startDate, r.periods.single.startDate);
    });
  }
  test('A reviewed revision cannot overwrite a later SQLite edit', () async {
    await initFreshDb();
    final original = (await VaultSnapshotData.captureLocal())!;
    final generation = StorageService.storageGeneration;
    await StorageService.saveLogEntry(
      LogEntry(id: 'newer', date: date, symptoms: ['Headache']),
    );
    await expectLater(
      VaultMergePlanner.commitSnapshotToActiveContainer(
        original,
        expectedGeneration: generation,
        expectedRevision: original.revision,
        recoveryDirOverride: tempDir,
      ),
      throwsStateError,
    );
    expect((await StorageService.getLogForDate(date))?.symptoms,
        contains('Headache'));
    expect(StorageService.storageGeneration, generation);
  });

  test('AUDIT late local edit during portable merge', () async {
    await initFreshDb();
    await StorageService.saveLogEntry(
        LogEntry(id: '1', date: date, symptoms: ['Bloating']));
    final incoming = await VaultSnapshotData.captureLocal();
    final p = await PortableBackupService.planImport(PortableBackupPreview(
        snapshot: incoming!, exportedAt: date, appId: 'app.vakya.luna'));
    await StorageService.saveLogEntry(LogEntry(
        id: '2', date: date.addCalendarDays(-3), symptoms: ['Headache']));
    await PortableBackupService.applyImportMerge(
        plan: p!,
        requireExplicitResolution: true,
        recoveryDirOverride: tempDir);
    final logs = await StorageService.getLogEntries();
    debugPrint(
        'AUDIT portable merge after late edit ids=${logs.map((x) => x.id)}');
    expect(logs.length, 2);
  });
  for (final f in [
    'memory',
    'diet',
    'period correction',
    'period removed',
    'period unknown',
    'profile name'
  ]) {
    test('AUDIT normal one-phone sync $f', () async {
      await vaultSetup();
      LunaMemoryEntry mem(String txt) => LunaMemoryEntry(
          id: 'm', category: 'preference', content: txt, createdAt: date);
      await StorageService.saveMemory(mem('likes mint'));
      await StorageService.savePeriodEntry(
          PeriodEntry(id: 'p', startDate: date),
          markStart: true);
      final prof = StorageService.getProfile()!;
      await StorageService.saveProfile(UserProfile(
          id: prof.id,
          name: prof.name,
          averageCycleLength: 28,
          averagePeriodLength: 5,
          lastPeriodStart: date,
          createdAt: prof.createdAt));
      String server = 'null';
      int puts = 0;
      MockClient factory() => MockClient((req) async {
            if (req.method == 'GET') {
              return http.Response(server, 200, headers: {'etag': '"v$puts"'});
            }
            puts++;
            server = req.body;
            return http.Response(server, 200, headers: {'etag': '"v$puts"'});
          });
      Future<SyncResult> sync() => http.runWithClient(
          () => GoogleVaultService.syncNow(session), factory);
      final first = await sync();
      expect(first.success, isTrue, reason: first.message);
      if (f == 'memory') await StorageService.saveMemory(mem('dislikes mint'));
      if (f == 'profile name') {
        await StorageService.saveProfile(UserProfile(
            id: prof.id,
            name: 'New Name',
            averageCycleLength: 28,
            averagePeriodLength: 5,
            lastPeriodStart: date,
            createdAt: prof.createdAt));
      }
      if (f == 'diet') await StorageService.setDietPreference('vegan');
      if (f == 'period unknown') {
        await StorageService.setPeriodLengthUnknown(true);
      }
      if (f == 'period removed') await StorageService.deletePeriodEntry('p');
      if (f == 'period correction') {
        await StorageService.savePeriodEntry(
            PeriodEntry(id: 'p', startDate: date.addCalendarDays(-1)),
            markStart: true,
            previousStart: date);
      }
      final second = await sync();
      final local = await StorageService.getPeriodHistory();
      final remote = VaultSnapshotData.parseVaultPayload(jsonDecode(server));
      debugPrint(
          'AUDIT one phone $f ok=${second.success} conflicts=${second.conflictsDetected} details=${second.conflictNotes} puts=$puts localPeriods=${local.length} remotePeriods=${remote.periods.length} unknown=${remote.unknownPeriod}');
      expect(second.success, isTrue, reason: second.message);
    });
  }
  test('AUDIT recovery after local account removal', () async {
    await vaultSetup();
    await StorageService.saveLogEntry(LogEntry(
        id: 'l',
        date: date,
        symptoms: ['Headache'],
        notes: 'audit marker only'));
    final previous = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _LocalDocuments(tempDir.path);
    addTearDown(() => PathProviderPlatform.instance = previous);
    VaultMergePlanner.defaultRecoveryDirOverride = null;
    final checkpoint =
        await VaultMergePlanner.createPreMergeRecoveryCheckpoint();
    expect(checkpoint, isNotNull);
    await GoogleVaultService.removeLocalAccountData(session.uid);
    final retained = await checkpoint!.exists() &&
        (await checkpoint.readAsString()).contains('audit marker only');
    debugPrint(
        'AUDIT test account removed; checkpoint contains marker=$retained active=${StorageService.activeScope}');
    expect(retained, isFalse);
  });
  test('AUDIT late response after account switch', () async {
    await initFreshDb();
    DeepSeekService.setApiKey('mock-key');
    final waiter = Completer<http.Response>();
    final started = Completer<void>();
    int calls = 0;
    DeepSeekService.clientOverride = MockClient((req) async {
      calls++;
      if (calls == 1) {
        started.complete();
        return waiter.future;
      }
      return http.Response(
          jsonEncode({
            'choices': [
              {
                'message': {
                  'content': jsonEncode({'validation': 'For B only'})
                }
              }
            ]
          }),
          200);
    });
    Future<LunaResponse> mood(String person) => DeepSeekService.getMoodResponse(
        userName: person,
        hasCycleAnchor: false,
        phase: CyclePhase.follicular,
        dayOfCycle: 0,
        cycleLength: 28,
        mood: MoodLevel.decent);
    final a = mood('A');
    await started.future.timeout(const Duration(seconds: 4));
    await StorageService.switchAccountScope(StorageService.uidScope('b'),
        uid: 'b');
    await StorageService.saveProfile(UserProfile(
        id: 'b',
        name: 'B',
        averageCycleLength: 28,
        averagePeriodLength: 5,
        createdAt: date));
    waiter.complete(http.Response(
        jsonEncode({
          'choices': [
            {
              'message': {
                'content': jsonEncode({'validation': 'For A only'})
              }
            }
          ]
        }),
        200));
    final old = await a;
    final b = await mood('B');
    debugPrint(
        'AUDIT cross-profile cache A=${old.validation} B=${b.validation} calls=$calls');
    expect(b.validation, isNot('For A only'));
  });
  test('AUDIT Dispatch response after switch', () async {
    await initFreshDb();
    DeepSeekService.setApiKey('mock-key');
    final waiter = Completer<http.Response>();
    final started = Completer<void>();
    int calls = 0;
    http.Response rx(String p) => http.Response(
        jsonEncode({
          'choices': [
            {
              'message': {
                'content': jsonEncode({
                  'headline': 'For $p only',
                  'biologicalBrief': 'For $p only',
                  'focus': 'For $p only',
                  'actionableSteps': ['For $p only']
                })
              }
            }
          ]
        }),
        200);
    DeepSeekService.clientOverride = MockClient((req) async {
      calls++;
      if (calls == 1) {
        started.complete();
        return waiter.future;
      }
      return rx('B');
    });
    Future<DailyPrescription> request(String person) =>
        DeepSeekService.getDailyPrescription(
            userName: person,
            hasCycleAnchor: true,
            phase: CyclePhase.menstrual,
            dayOfCycle: 3,
            cycleLength: 28);
    final a = request('A');
    await started.future.timeout(const Duration(seconds: 4));
    await StorageService.switchAccountScope(StorageService.uidScope('b'),
        uid: 'b');
    await StorageService.saveProfile(UserProfile(
        id: 'b',
        name: 'B',
        averageCycleLength: 28,
        averagePeriodLength: 5,
        createdAt: date));
    waiter.complete(rx('A'));
    final old = await a;
    final b = await request('B');
    debugPrint(
        'AUDIT Dispatch A=${old.biologicalBrief} B=${b.biologicalBrief} calls=$calls');
    expect(b.biologicalBrief, isNot('For A only'));
  });
  for (final version in ['1.2.24.1', '1.2.25']) {
    test('AUDIT update URL for androidX64 v$version', () {
      final base =
          'https://github.com/rahul100ni/Luna/releases/download/v$version/';
      final actual = VersionManagerScreen.apkUrlForAbi(
          '${base}Luna-arm64-v8a.apk', Abi.androidX64);
      debugPrint('AUDIT update $version target=$actual');
      expect(actual, '${base}Luna-x86_64.apk');
    });
  }
  for (final spec in [(320.0, 2.0), (360.0, 1.5), (393.0, 1.0)]) {
    for (final screen in const <Widget>[
      HomeScreen(),
      LogScreen(),
      CalendarScreen(),
      KnowledgeScreen(),
      InsightsScreen(),
      SettingsScreen(),
      LunaMemoriesScreen(),
      ComfortScreen(),
      CycleNutritionSheet(),
      OnboardingScreen(),
      LunaAiScreen()
    ]) {
      testWidgets('AUDIT layout $spec ${screen.runtimeType}', (tester) async {
        await tester.binding.setSurfaceSize(Size(spec.$1, spec.$1 * 2));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final c = ProviderContainer();
        addTearDown(c.dispose);
        final d = CycleEngine.currentNow().toCalendarDate();
        await tester.runAsync(() async {
          await initFreshDb(anchor: d.addCalendarDays(-3));
          DeepSeekService.clientOverride =
              MockClient((_) async => http.Response('{}', 503));
          await StorageService.savePeriodEntry(
              PeriodEntry(id: 'p', startDate: d.addCalendarDays(-3)),
              markStart: true);
          await StorageService.saveLogEntry(LogEntry(
              id: 'day',
              date: d,
              energyLevel: 4,
              symptoms: ['Headache', 'Bloating', 'Tired'],
              notes: 'Testing',
              flow: FlowLevel.light));
          await c.read(periodHistoryProvider.notifier).ready;
          await c.read(logEntriesProvider.notifier).ready;
        });
        final router = GoRouter(routes: [
          GoRoute(path: '/', builder: (context, state) => screen),
          GoRoute(path: '/home', builder: (context, state) => const Scaffold())
        ]);
        addTearDown(router.dispose);
        final errors = <String>{};
        final prev = FlutterError.onError;
        FlutterError.onError = (details) {
          final text = details.toString();
          final key = RegExp(r'lib[/\\].*?dart:\d+').firstMatch(text)?.group(0);
          errors.add('${details.exceptionAsString().split("\n").first} $key');
        };
        try {
          await tester.pumpWidget(UncontrolledProviderScope(
              container: c,
              child: MaterialApp.router(
                  routerConfig: router,
                  builder: (ctx, child) => MediaQuery(
                      data: MediaQuery.of(ctx).copyWith(
                          disableAnimations: true,
                          textScaler: TextScaler.linear(spec.$2)),
                      child: child!))));
          await _drainUi(tester, cycles: 6);
          for (int i = 0; i < 12; i++) {
            await tester.dragFrom(
                const Offset(140, 487), const Offset(0, -340));
            await tester.pump(const Duration(milliseconds: 450));
          }
          await _disposeTree(tester);
        } finally {
          FlutterError.onError = prev;
        }
        debugPrint('AUDIT layout $spec ${screen.runtimeType}: $errors');
        expect(errors, isEmpty);
      });
    }
  }
  test('AUDIT Nutrition dietary consistency', () async {
    await initFreshDb();
    DeepSeekService.setApiKey('mock-key');
    DeepSeekService.clientOverride = MockClient((_) async => http.Response(
        jsonEncode({
          'choices': [
            {
              'message': {
                'content': jsonEncode({
                  'meals': [
                    {
                      'name': 'Grilled chicken',
                      'ingredients': ['Chicken breast']
                    }
                  ]
                })
              }
            }
          ]
        }),
        200));
    final r = await DeepSeekService.getCycleNutritionAdvice(
        userName: 'Demo',
        hasCycleAnchor: true,
        phase: CyclePhase.menstrual,
        dayOfCycle: 3,
        cycleLength: 28,
        dietType: 'vegan',
        cravingVibe: 'fast_food');
    debugPrint('AUDIT vegan accepted ${r.meals.map((x) => x.name)}');
    expect(r.meals.first.name, isNot('Grilled chicken'));
  });
  testWidgets('AUDIT Science delayed reply on account change', (tester) async {
    await tester.binding.setSurfaceSize(const Size(412, 915));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final c = ProviderContainer();
    addTearDown(c.dispose);
    final pending = Completer<http.Response>();
    bool requested = false;
    await tester.runAsync(() async {
      await initFreshDb(anchor: date);
      DeepSeekService.setApiKey('mock-key');
      DeepSeekService.clientOverride = MockClient((req) async {
        requested = true;
        return pending.future;
      });
      await c.read(periodHistoryProvider.notifier).ready;
      await c.read(logEntriesProvider.notifier).ready;
    });
    await tester.pumpWidget(UncontrolledProviderScope(
        container: c, child: const MaterialApp(home: KnowledgeScreen())));
    await _drainUi(tester, cycles: 12);
    await tester.tap(find.text('The Science'));
    await _drainUi(tester, cycles: 12);
    await tester.tap(find.text('Got a question? Ask Luna'));
    await _drainUi(tester, cycles: 8);
    await tester.enterText(
        find.byType(TextField), 'What causes period cramps?');
    await tester.tap(find.text('Ask'));
    await _drainUi(tester, cycles: 8);
    expect(requested, isTrue);
    await _disposeTree(tester);
    await tester.runAsync(() async {
      await StorageService.switchAccountScope(StorageService.uidScope('b'),
          uid: 'b');
      await StorageService.saveProfile(UserProfile(
          id: 'b',
          name: 'B',
          averageCycleLength: 28,
          averagePeriodLength: 5,
          createdAt: date));
    });
    expect(StorageService.getCustomScienceTiles(), isEmpty);
    pending.complete(http.Response('offline', 503));
    await _drainUi(tester);
    final added = StorageService.getCustomScienceTiles();
    debugPrint(
        'AUDIT B science after A ask and switch = ${added.map((e) => e.question)}');
    expect(added, isEmpty);
  });
}

class _LocalDocuments extends PathProviderPlatform {
  final String path;
  _LocalDocuments(this.path);
  @override
  Future<String?> getApplicationDocumentsPath() async => path;
}
