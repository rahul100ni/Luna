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

import 'package:luna_app/core/models/period_entry.dart';
import 'package:luna_app/core/models/user_profile.dart';
import 'package:luna_app/core/providers/cycle_provider.dart';
import 'package:luna_app/core/services/cloud_ground_truth_service.dart';
import 'package:luna_app/core/services/cycle_engine.dart';
import 'package:luna_app/core/services/deepseek_service.dart';
import 'package:luna_app/core/services/luna_ai_orchestrator.dart';
import 'package:luna_app/core/services/period_date_extractor.dart';
import 'package:luna_app/core/services/storage_service.dart';
import 'package:luna_app/features/luna_ai/luna_ai_screen.dart';

const String kExactFailedDictationTurn =
    'my energy level is like one out of 5 I will feel very good I have deep I also feel like throwing up I have that I know your and also yesterday I was feeling in the see my heart had a day and I was also feeling also yes for that I was very active and I don\'t want to reply I have like the energy of my life time and it also calculate over the moon and I also had that this dream that I am floating and I really love that floating is one of my favourite feeling in the world';

void _installStubAssets() {
  const fontFiles = <String>[
    'google_fonts/DMSans-Regular.ttf',
    'google_fonts/DMSans-Medium.ttf',
    'google_fonts/DMSans-SemiBold.ttf',
    'google_fonts/DMSans-Bold.ttf',
    'google_fonts/CormorantGaramond-Regular.ttf',
    'google_fonts/CormorantGaramond-SemiBold.ttf',
    'google_fonts/CormorantGaramond-Bold.ttf',
    'google_fonts/CormorantGaramond-Italic.ttf',
  ];
  final manifest = <Object?, Object?>{
    for (final p in fontFiles)
      p: <Map<Object?, Object?>>[
        <Object?, Object?>{'asset': p},
      ],
  };
  final encodedManifest = const StandardMessageCodec().encodeMessage(manifest)!;
  final stubBytes = ByteData.sublistView(Uint8List(16));
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMessageHandler('flutter/assets', (ByteData? message) async {
    if (message == null) return null;
    final key = utf8.decode(
      message.buffer.asUint8List(message.offsetInBytes, message.lengthInBytes),
    );
    if (key == 'AssetManifest.bin') return encodedManifest;
    if (key.startsWith('google_fonts/')) return stubBytes;
    return null;
  });
}

Future<T> _offlineHttp<T>(Future<T> Function() fn) => http.runWithClient(
      fn,
      () => MockClient((_) async => http.Response('offline', 503)),
    );

Future<ProviderContainer> _readyContainer({DateTime? anchor}) async {
  await StorageService.saveProfile(
    UserProfile(
      id: 'u-dictation',
      name: 'Lea',
      averageCycleLength: 28,
      averagePeriodLength: 5,
      lastPeriodStart: anchor,
      createdAt: DateTime(2026, 10, 1),
    ),
  );
  if (anchor != null) {
    await StorageService.savePeriodEntry(
      PeriodEntry(id: 'p-anchor', startDate: anchor, source: 'logged'),
      markStart: true,
    );
  }
  final container = ProviderContainer();
  container.read(profileProvider);
  await container.read(periodHistoryProvider.notifier).ready;
  await container.read(logEntriesProvider.notifier).ready;
  return container;
}

void main() {
  late Directory tempDir;

  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    GoogleFonts.config.allowRuntimeFetching = false;
    _installStubAssets();
  });

  setUp(() async {
    CloudGroundTruthService.resetQueueForTest();
    DeepSeekService.resetForTest();
    tempDir = await Directory.systemTemp.createTemp('luna-dictation-reg-');
    await databaseFactory.setDatabasesPath(tempDir.path);
    SharedPreferences.setMockInitialValues({'onboarding_complete': true});
    await StorageService.init();
  });

  tearDown(() async {
    DeepSeekService.resetForTest();
    CloudGroundTruthService.resetQueueForTest();
    await StorageService.closeForTest();
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('Exact failed multi-clause dictation turn extracts Dec 10 + Dec 9 + preference cleanly without false mood/date bleed', () async {
    await _offlineHttp(() async {
      final refDate = DateTime(2026, 12, 10);
      final dec9 = DateTime(2026, 12, 9);
      final container = await _readyContainer(anchor: DateTime(2026, 12, 8));
      addTearDown(container.dispose);

      final exec = ProviderContainerLunaActionExecutor(container);
      final orchestrator = LunaAiOrchestrator();

      final clauses = PeriodDateExtractor.splitClauses(kExactFailedDictationTurn);
      expect(clauses.length, greaterThanOrEqualTo(5));

      final plan = await orchestrator.planTurn(
        userText: kExactFailedDictationTurn,
        referenceDate: refDate,
        executor: exec,
      );
      final report = await orchestrator.executePlan(plan: plan, executor: exec);

      // 1. Today (Dec 10): 1/5 energy + Nausea ONLY; no Pretty good, no sleep hallucination, no Vomiting
      final dec10Log = await StorageService.getLogForDate(refDate);
      expect(dec10Log, isNotNull);
      expect(dec10Log!.energyLevel, 1);
      expect(dec10Log.symptoms, contains('Nausea'));
      expect(dec10Log.symptoms, isNot(contains('Vomiting')));
      expect(dec10Log.mood, isNull);
      expect(dec10Log.sleepQuality, isNull);
      expect(dec10Log.flow, isNull);

      // 2. Yesterday (Dec 9): activity note ONLY; never Pretty good mood!
      final dec9Log = await StorageService.getLogForDate(dec9);
      expect(dec9Log, isNotNull);
      expect(dec9Log!.notes, contains('Very active'));
      expect(dec9Log.mood, isNull);
      expect(dec9Log.energyLevel, isNull);
      expect(dec9Log.symptoms, isEmpty);

      // 3. Preference memory from dream context
      final memories = await StorageService.getMemories(limit: 50, includeMeta: false);
      expect(
        memories.any(
          (m) => m.category == 'preference' && m.content.toLowerCase().contains('floating'),
        ),
        isTrue,
      );
      expect(
        memories.any((m) => m.content.toLowerCase().contains('will feel very good')),
        isFalse,
      );

      // 4. Period anchor untouched (Dec 8 still Day 1)
      final periods = await StorageService.getPeriodHistory();
      expect(periods.length, 1);
      expect(periods.single.startDate, DateTime(2026, 12, 8));

      // 5. "Noted in log" / effects surface accurate items (never "Pretty good (Dec 9)")
      final effectSummaries = report.appliedEffects.map((e) => e.summary).toList();
      expect(effectSummaries.join(' | '), isNot(contains('Pretty good')));
      expect(effectSummaries.any((s) => s.contains('1/5 energy')), isTrue);
      expect(effectSummaries.any((s) => s.contains('Nausea')), isTrue);
      expect(effectSummaries.any((s) => s.contains('Very active') && s.contains('Dec 9')), isTrue);

      // 6. Retry idempotency: re-executing same plan adds zero duplicate records/memories
      await orchestrator.executePlan(plan: plan, executor: exec);
      expect((await StorageService.getMemories(limit: 50, includeMeta: false)).length, memories.length);

      // 7. Persistence across simulated restart (fresh ProviderContainer)
      final restarted = ProviderContainer();
      addTearDown(restarted.dispose);
      restarted.read(profileProvider);
      await restarted.read(periodHistoryProvider.notifier).ready;
      await restarted.read(logEntriesProvider.notifier).ready;
      final logsAfter = restarted.read(logEntriesProvider);
      expect(
        logsAfter.any((e) =>
            e.date.calendarDaysDifference(refDate) == 0 &&
            e.energyLevel == 1 &&
            e.symptoms.contains('Nausea')),
        isTrue,
      );
      expect(
        logsAfter.any((e) =>
            e.date.calendarDaysDifference(dec9) == 0 &&
            (e.notes ?? '').contains('Very active')),
        isTrue,
      );
    });
  });

  test('Live DeepSeek noisy [ACTIONS] merge cannot re-inject future mood or overwrite extracted Dec 10 energy', () async {
    await _offlineHttp(() async {
      final refDate = DateTime(2026, 12, 10);
      final container = await _readyContainer(anchor: DateTime(2026, 12, 8));
      addTearDown(container.dispose);

      final exec = ProviderContainerLunaActionExecutor(container);
      final orchestrator = LunaAiOrchestrator();

      final noisyLlmActions = <Map<String, dynamic>>[
        {
          'date': '2026-12-09',
          'mood': 'good',
          'energy': 5,
          'symptoms': ['Vomiting'],
        },
        {
          'date': '2026-12-10',
          'mood': 'thriving',
          'energy': 5,
        },
      ];

      final plan = await orchestrator.planTurn(
        userText: kExactFailedDictationTurn,
        referenceDate: refDate,
        executor: exec,
        llmActions: noisyLlmActions,
      );
      await orchestrator.executePlan(plan: plan, executor: exec);

      final dec10Log = await StorageService.getLogForDate(refDate);
      final dec9Log = await StorageService.getLogForDate(DateTime(2026, 12, 9));
      expect(dec10Log?.energyLevel, 1);
      expect(dec10Log?.mood, isNull);
      expect(dec9Log?.mood, isNull);
      expect(dec9Log?.symptoms, isEmpty);
    });
  });

  testWidgets('Chat UI submits exact dictation turn, renders accurate Noted in log, and Undo rolls back logs cleanly', (tester) async {
    await tester.binding.setSurfaceSize(const Size(412, 915));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    late ProviderContainer container;
    await tester.runAsync(() async {
      DeepSeekService.clientOverride = MockClient((_) async => http.Response('offline', 503));
      container = await _readyContainer(anchor: DateTime(2026, 12, 8));
    });
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          home: LunaAiScreen(),
        ),
      ),
    );
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 120)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));

    // Open Chat mode via header Chat chip
    await tester.tap(find.text('Chat'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));

    final input = find.byType(TextField).last;
    await tester.enterText(input, kExactFailedDictationTurn);
    await tester.pump();

    await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
    for (int i = 0; i < 12; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump(const Duration(milliseconds: 80));
    }

    // Badge renders and excludes bogus "Pretty good"
    expect(find.textContaining('Noted in log'), findsOneWidget);
    expect(find.textContaining('Pretty good'), findsNothing);

    await tester.runAsync(() async {
      final todayLog = await StorageService.getLogForDate(DateTime.now().toCalendarDate());
      final yesterdayLog = await StorageService.getLogForDate(
        DateTime.now().toCalendarDate().addCalendarDays(-1),
      );
      expect(todayLog?.energyLevel, 1);
      expect(todayLog?.symptoms, contains('Nausea'));
      expect(yesterdayLog?.notes, contains('Very active'));
    });

    // Allow bottom scroll settle, center Undo in viewport, and confirm rollback
    await tester.pump(const Duration(milliseconds: 300));
    await Scrollable.ensureVisible(
      tester.element(find.text('Undo')),
      alignment: 0.5,
    );
    await tester.pump();
    await tester.tap(find.text('Undo'));
    for (int i = 0; i < 10; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
      await tester.pump(const Duration(milliseconds: 60));
    }
    await tester.runAsync(() async {
      final revertedToday = await StorageService.getLogForDate(DateTime.now().toCalendarDate());
      final revertedYesterday = await StorageService.getLogForDate(
        DateTime.now().toCalendarDate().addCalendarDays(-1),
      );
      expect(revertedToday?.energyLevel, isNull);
      expect(revertedToday?.symptoms ?? const [], isEmpty);
      expect(revertedYesterday?.notes, isNull);
    });

    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 200));
  });
}
