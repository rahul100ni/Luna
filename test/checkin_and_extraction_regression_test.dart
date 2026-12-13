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
import 'package:luna_app/core/models/log_entry.dart';
import 'package:luna_app/core/models/period_entry.dart';
import 'package:luna_app/core/models/user_profile.dart';
import 'package:luna_app/core/providers/cycle_provider.dart';
import 'package:luna_app/core/services/cloud_ground_truth_service.dart';
import 'package:luna_app/core/services/cycle_engine.dart';
import 'package:luna_app/core/services/deepseek_service.dart';
import 'package:luna_app/core/services/google_auth_bridge.dart';
import 'package:luna_app/core/services/google_vault_service.dart';
import 'package:luna_app/core/services/luna_ai_orchestrator.dart';
import 'package:luna_app/core/services/storage_service.dart';
import 'package:luna_app/features/luna_ai/luna_ai_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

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

Future<void> _drainUi(WidgetTester tester, {int cycles = 6}) async {
  for (int i = 0; i < cycles; i++) {
    await tester.pump(const Duration(milliseconds: 60));
    await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 40)));
  }
  await tester.pump(const Duration(milliseconds: 100));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDir;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    _installOfflineGoogleFontsAssets();
  });

  Future<void> initDb({
    required DateTime today,
    PeriodEntry? closedPeriod,
  }) async {
    SharedPreferences.setMockInitialValues({'onboarding_complete': true});
    tempDir = await Directory.systemTemp.createTemp('luna_d1_d3_');
    await databaseFactory.setDatabasesPath(tempDir.path);
    CloudGroundTruthService.resetQueueForTest();
    DeepSeekService.resetForTest();
    GoogleAuthBridge.resetForTest();
    GoogleVaultService.resetForTest();
    await StorageService.init();
    final start = closedPeriod?.startDate ?? today.addCalendarDays(-10);
    await StorageService.saveProfile(
      UserProfile(
        id: 'user-d',
        name: 'Ananya',
        averageCycleLength: 28,
        averagePeriodLength: 5,
        lastPeriodStart: start,
        createdAt: DateTime(2025, 1, 1),
      ),
    );
    await StorageService.savePeriodEntry(
      closedPeriod ??
          PeriodEntry(
            id: 'p-closed',
            startDate: start,
            endDate: start.addCalendarDays(4),
            bleedDurationDays: 5,
            isUserSpecifiedDuration: true,
          ),
      markStart: true,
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

  test('D1: Orchestrator handles workload, negated spotting, bare/no cramps, qualitative energy, and non-personal statements', () async {
    final today = DateTime(2026, 12, 13);
    final yesterday = today.addCalendarDays(-1);
    final periodStart = today.addCalendarDays(-5);
    await initDb(
      today: today,
      closedPeriod: PeriodEntry(
        id: 'p-5d',
        startDate: periodStart,
        endDate: yesterday,
        bleedDurationDays: 5,
        isUserSpecifiedDuration: true,
      ),
    );

    final container = ProviderContainer();
    addTearDown(container.dispose);
    await container.read(periodHistoryProvider.notifier).ready;
    await container.read(logEntriesProvider.notifier).ready;
    final orch = LunaAiOrchestrator();
    final exec = ProviderContainerLunaActionExecutor(container);

    Future<void> runText(String text) async {
      final plan = await orch.planTurn(
        userText: text,
        referenceDate: today,
        executor: exec,
      );
      await orch.executePlan(plan: plan, executor: exec);
    }

    // 1. Heavy workload / feeling heavy -> NO flow, confirmed end intact
    await runText('I have a very heavy workload');
    await runText('Feeling very heavy today');
    var logToday = await StorageService.getLogForDate(today);
    expect(logToday?.flow, isNull);
    var periods = await StorageService.getPeriodHistory();
    expect(periods.first.endDate?.toCalendarDate(), yesterday);

    // 2. Negated spotting -> NO spotting
    await runText('I am not spotting');
    await runText('I have no spotting');
    await runText('I had no spotting yesterday');
    logToday = await StorageService.getLogForDate(today);
    final logYesterday = await StorageService.getLogForDate(yesterday);
    expect(logToday?.flow, isNull);
    expect(logYesterday?.flow, isNull);

    // 3. Third-person, educational question, hypothetical, general cramp complaint -> NO unwanted mutations
    await runText('My sister has cramps');
    await runText('What can I do for a headache?');
    await runText('I might get my period tomorrow');
    await runText('I hate having cramps');
    logToday = await StorageService.getLogForDate(today);
    expect(logToday?.symptoms ?? const [], isEmpty);
    expect(logToday?.cramps, isNull);

    // 4. Bare cramps -> symptom 'Cramps' with unknown severity (cramps == null)
    await runText('I have cramps');
    logToday = await StorageService.getLogForDate(today);
    expect(logToday?.symptoms, contains('Cramps'));
    expect(logToday?.cramps, isNull);

    // 5. Qualitative energy + mood -> retains both without inventing numeric energy
    await runText('My mood is good but energy is low');
    logToday = await StorageService.getLogForDate(today);
    expect(logToday?.mood, MoodLevel.good);
    expect(logToday?.energyLevel, isNull);
    expect(logToday?.notes?.toLowerCase(), contains('low energy'));

    // 6. Explicit numeric energy -> exact 2
    await runText('My energy is 2 out of 5');
    logToday = await StorageService.getLogForDate(today);
    expect(logToday?.energyLevel, 2);
  });

  testWidgets('D1+D2: Offline Check-in splits yesterday/today & rejects unmentioned LLM mood/energy',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(393, 852));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final container = ProviderContainer();
    addTearDown(container.dispose);

    final today = DateTime.now().toCalendarDate();
    await tester.runAsync(() async {
      await initDb(today: today);
      DeepSeekService.setApiKey('mock-key');
      DeepSeekService.clientOverride = MockClient((_) async => http.Response(
            jsonEncode({
              'choices': [
                {
                  'message': {
                    'content': jsonEncode({
                      'message': 'Here for you.',
                      'auto_log': {
                        'mood': 'good',
                        'energy': 5,
                        'symptoms': ['Headache'],
                      }
                    })
                  }
                }
              ]
            }),
            200,
          ));
      await container.read(periodHistoryProvider.notifier).ready;
      await container.read(logEntriesProvider.notifier).ready;
    });

    final router = GoRouter(
      routes: [GoRoute(path: '/', builder: (_, __) => const LunaAiScreen())],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await _drainUi(tester, cycles: 5);
    expect(find.byType(TextField), findsWidgets);

    // D2: "I have a headache" with mocked response proposing unmentioned mood=good, energy=5
    await tester.enterText(find.byType(TextField).first, 'I have a headache');
    await tester.pump();
    await tester.tap(find.text('Talk to Luna'));
    await _drainUi(tester, cycles: 8);

    final todayLog = await tester.runAsync(() => StorageService.getLogForDate(today));
    expect(todayLog?.symptoms, contains('Headache'));
    expect(todayLog?.mood, isNull);
    expect(todayLog?.energyLevel, isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 200));
  });

  testWidgets('D1b: Offline Check-in splits yesterday/today clauses',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(393, 852));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final container = ProviderContainer();
    addTearDown(container.dispose);

    final today = DateTime.now().toCalendarDate();
    final yesterday = today.addCalendarDays(-1);
    await tester.runAsync(() async {
      await initDb(today: today);
      DeepSeekService.setApiKey('mock-key');
      DeepSeekService.clientOverride = MockClient((_) async => http.Response('{}', 503));
      await container.read(periodHistoryProvider.notifier).ready;
      await container.read(logEntriesProvider.notifier).ready;
    });

    final router = GoRouter(
      routes: [GoRoute(path: '/', builder: (_, __) => const LunaAiScreen())],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await _drainUi(tester, cycles: 5);

    // D1: Multi-date split in Check-in: "I had a headache yesterday and cramps today"
    await tester.enterText(
      find.byType(TextField).first,
      'I had a headache yesterday and cramps today',
    );
    await tester.pump();
    await tester.tap(find.text('Talk to Luna'));
    await _drainUi(tester, cycles: 8);

    final yLog = await tester.runAsync(() => StorageService.getLogForDate(yesterday));
    final tLog = await tester.runAsync(() => StorageService.getLogForDate(today));
    expect(yLog?.symptoms, contains('Headache'));
    expect(tLog?.symptoms, contains('Cramps'));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 200));
  });

  testWidgets('D3: Symptoms-only Check-in enables Talk to Luna without mood and saves without crash',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(393, 852));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final container = ProviderContainer();
    addTearDown(container.dispose);

    final today = DateTime.now().toCalendarDate();
    await tester.runAsync(() async {
      await initDb(
        today: today,
        closedPeriod: PeriodEntry(id: 'p-d3', startDate: today),
      );
      DeepSeekService.setApiKey('mock-key');
      DeepSeekService.clientOverride = MockClient((_) async => http.Response('{}', 503));
      await container.read(periodHistoryProvider.notifier).ready;
      await container.read(logEntriesProvider.notifier).ready;
    });

    final router = GoRouter(
      routes: [GoRoute(path: '/', builder: (_, __) => const LunaAiScreen())],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await _drainUi(tester, cycles: 5);
    expect(find.textContaining('Cramps'), findsWidgets);

    // Select only Cramps symptom chip (no mood selected)
    await tester.tap(find.textContaining('Cramps').first);
    await tester.pump();
    await tester.tap(find.text('Talk to Luna'));
    await _drainUi(tester, cycles: 8);

    expect(tester.takeException(), isNull);
    final todayLog = await tester.runAsync(() => StorageService.getLogForDate(today));
    expect(todayLog?.symptoms, contains('Cramps'));
    expect(todayLog?.mood, isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 200));
  });
}
