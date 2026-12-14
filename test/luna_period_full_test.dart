// Synthetic regression checks for Luna v1.2.24.1. Run with flutter test --no-pub test/luna_period_full_test.dart
// Test setup adapted from test/v12241_blockers_regression_test.dart.
import 'package:luna_app/features/insights/insights_screen.dart';
import 'package:luna_app/features/log/log_screen.dart';
import 'package:luna_app/core/models/period_entry.dart';
import 'package:luna_app/core/services/period_action_decision.dart';
import 'package:go_router/go_router.dart';
import 'package:luna_app/features/calendar/calendar_screen.dart';
import 'package:luna_app/features/home/home_screen.dart';
import 'package:luna_app/core/constants/phase_constants.dart';
import 'package:luna_app/core/services/pattern_analysis_service.dart';
import 'package:luna_app/features/knowledge/knowledge_screen.dart';
import 'package:luna_app/core/services/notification_service.dart';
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
    tempDir = await Directory.systemTemp.createTemp('luna_period_audit_');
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

  final now = DateTime.now().toCalendarDate();
  DateTime d(int offset) => now.addCalendarDays(offset);
  Future<ProviderContainer> seed(
      {int? day,
      int? end,
      int cycle = 28,
      int period = 5,
      bool unknown = false,
      bool pu = false,
      bool symptoms = false}) async {
    await initFreshDb(avgCycleLength: cycle, avgPeriodLength: period);
    await StorageService.setCycleLengthUnknown(unknown);
    await StorageService.setPeriodLengthUnknown(pu);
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
    final c = ProviderContainer();
    addTearDown(c.dispose);
    final h = c.read(periodHistoryProvider.notifier);
    await h.ready;
    await c.read(logEntriesProvider.notifier).ready;
    if (day != null) {
      await h.addPeriodStart(d(1 - day));
      if (end != null) await h.recordPeriodStop(d(end - day));
      if (symptoms) {
        await c.read(logEntriesProvider.notifier).addEntry(LogEntry(
            id: 'today',
            date: now,
            symptoms: ['Headache'],
            notes: 'keep me',
            flow: FlowLevel.light,
            energyLevel: 4));
      }
    }
    return c;
  }

  test(
      'Split commits both dates or neither when an end is corrected during review',
      () async {
    final c = await seed(day: 10, end: 8);
    final h = c.read(periodHistoryProvider.notifier);
    final reviewed = c.read(periodHistoryProvider).single;
    await h.recordPeriodStop(d(-3), expected: reviewed);
    await expectLater(
        h.addPeriodStart(d(-5), closePrevious: reviewed), throwsStateError);
    final still = (await StorageService.getPeriodHistory()).single;
    expect(still.endDate, d(-3));
    await h.addPeriodStart(d(-5), closePrevious: still);
    final after = await StorageService.getPeriodHistory();
    expect(after, hasLength(2));
    expect(after.first.startDate, d(-5));
    expect(after.last.endDate, d(-6));
    expect(after.last.bleedDurationDays, 4);
  });

  test(
      'Day 15 fresh flow leaves stage undecided until the episode is confirmed',
      () async {
    final c = await seed(day: 15, symptoms: true);
    expect(c.read(cycleStateProvider)!.isPhaseCalibrating, isTrue);
    expect(c.read(cycleStateProvider)!.nextPeriodDate, isNull);
    expect(c.read(periodHistoryProvider).single.endDate, isNull);
  });

  test('Long recorded bleed has consistent calendar and current state',
      () async {
    final c = await seed(day: 37, end: 37);
    final detail = CycleEngine.calculateForDate(c.read(profileProvider)!, now,
        periodHistory: c.read(periodHistoryProvider))!;
    expect(detail.isPeriodOverdue, isFalse);
    expect(detail.dayOfCycle, 37);
    expect(detail.nextPeriodDate, isNull);
    expect(detail.phase, c.read(cycleStateProvider)!.phase);
  });

  Future<ProviderContainer> opened(WidgetTester t, Widget w,
      {required int day,
      int? end,
      bool symptoms = false,
      int period = 5}) async {
    await t.binding.setSurfaceSize(const Size(412, 915));
    addTearDown(() => t.binding.setSurfaceSize(null));
    final c = (await t.runAsync(
        () => seed(day: day, end: end, symptoms: symptoms, period: period)))!;
    final router = GoRouter(routes: [
      GoRoute(path: '/', builder: (context, state) => w),
      GoRoute(
          path: '/log',
          builder: (context, state) =>
              LogScreen(initialDate: state.extra as DateTime?)),
      GoRoute(path: '/home', builder: (context, state) => const Scaffold())
    ]);
    addTearDown(router.dispose);
    await t.pumpWidget(UncontrolledProviderScope(
        container: c,
        child: MaterialApp.router(
            routerConfig: router,
            builder: (ctx, child) => MediaQuery(
                data: MediaQuery.of(ctx).copyWith(disableAnimations: true),
                child: child!))));
    await _drainUi(t, cycles: 7);
    return c;
  }

  Future<void> hit(WidgetTester t, String label) async {
    final f = find.text(label);
    for (int i = 0; i < 8 && f.evaluate().isEmpty; i++) {
      await t.dragFrom(const Offset(150, 660), const Offset(0, -240));
      await t.pump(const Duration(milliseconds: 260));
    }
    expect(f, findsWidgets, reason: label);
    await t.ensureVisible(f.last);
    await t.pump(const Duration(milliseconds: 300));
    await t.tap(f.last);
    await _drainUi(t, cycles: 7);
  }

  Future<List<PeriodEntry>> history(WidgetTester t) async =>
      (await t.runAsync(StorageService.getPeriodHistory))!;
  String visible(WidgetTester t) => t
      .widgetList<Text>(find.byType(Text))
      .map((e) => e.data ?? '')
      .where((s) => RegExp(
              'bleed|flow|period|extend|ended|day [0-9]|confirm|cycle|start|calibrat|undo',
              caseSensitive: false)
          .hasMatch(s))
      .join(' / ');

  for (final screen in const <Widget>[CalendarScreen(), LogScreen()]) {
    for (final scenario in ['day4', 'cancel', 'single']) {
      testWidgets('AUDIT ${screen.runtimeType} end $scenario', (t) async {
        final day = scenario == 'single' ? 1 : 4;
        final c = await opened(t, screen, day: day, symptoms: true);
        debugPrint(
            'AUDIT ${screen.runtimeType} $scenario before=${visible(t)}');
        await hit(t, 'End period today');
        await hit(t, scenario == 'cancel' ? 'Cancel' : 'End period today');
        final saved = (await history(t)).single;
        final l = await t.runAsync(() => StorageService.getLogForDate(now));
        debugPrint(
            'AUDIT ${screen.runtimeType} $scenario end=${saved.endDate} days=${saved.bleedDurationDays} symptoms=${l?.symptoms} after=${visible(t)}');
        final next = c.read(cycleStateProvider)?.nextPeriodDate;
        await _disposeTree(t);
        expect(saved.endDate, scenario == 'cancel' ? null : now);
        expect(saved.bleedDurationDays, scenario == 'cancel' ? null : day);
        expect(l?.notes, 'keep me');
        expect(l?.energyLevel, 4);
        expect(l?.flow, FlowLevel.light);
        expect(l?.symptoms, contains('Headache'));
        expect(next, d(29 - day));
      });
    }
  }
  for (final scenario in ['extension', 'reopen', 'flow', 'new start']) {
    testWidgets('AUDIT calendar $scenario', (t) async {
      final day = scenario == 'flow' || scenario == 'new start' ? 10 : 6;
      await opened(t, const CalendarScreen(),
          day: day, end: scenario == 'reopen' ? 5 : null);
      debugPrint('AUDIT $scenario before=${visible(t)}');
      if (day == 6) {
        await hit(
            t,
            scenario == 'extension'
                ? 'Still bleeding today · Log flow'
                : 'Still bleeding');
      } else {
        await hit(t, 'Record period start');
        await hit(t, scenario == 'flow' ? 'Ongoing flow' : 'New cycle start');
      }
      final h = await history(t);
      final l = await t.runAsync(() => StorageService.getLogForDate(now));
      final logOpen = find.byType(LogScreen).evaluate().isNotEmpty;
      debugPrint(
          'AUDIT $scenario logOpen=$logOpen after=${visible(t)} stored=${h.map((p) => "${p.startDate} to ${p.endDate} for ${p.bleedDurationDays}")} flow=${l?.flow}');
      await _disposeTree(t);
      if (scenario == 'new start') {
        expect(h.length, 2);
        expect(h.last.endDate, isNull,
            reason:
                'A new start alone does not confirm yesterday was the final bleeding day.');
      } else {
        expect(
            logOpen ||
                l?.flow != null ||
                (h.single.bleedDurationDays ?? 0) >= day,
            isTrue,
            reason: 'Open flow editor or preserve extension.');
      }
    });
  }

  for (final length in [1, 2, 3, 4, 5, 6, 8, 12, 14]) {
    test('AUDIT isolate end + persistence across months length $length',
        () async {
      final c = await seed();
      final h = c.read(periodHistoryProvider.notifier);
      final logs = c.read(logEntriesProvider.notifier);
      final start = DateTime(2024, 2, 28);
      final prev = start.addCalendarDays(-29);
      final next = start.addCalendarDays(30);
      await h.addPeriodStart(prev);
      await h.recordPeriodStop(prev.addCalendarDays(4));
      await h.addPeriodStart(start);
      await h.addPeriodStart(next);
      await h.recordPeriodStop(next.addCalendarDays(3));
      await logs.addEntry(LogEntry(
          id: 'test',
          date: start.addCalendarDays(4),
          symptoms: ['Nausea'],
          energyLevel: 4,
          notes: 'untouched'));
      final before = await StorageService.getPeriodHistory();
      final allBefore = await StorageService.getLogEntries();
      final profile = StorageService.getProfile()!;
      await h.recordPeriodStop(start.addCalendarDays(length - 1));
      await h.refresh();
      final after = await StorageService.getPeriodHistory();
      expect(after.length, 3);
      expect(after.first.toMap(), before.first.toMap());
      expect(after.last.toMap(), before.last.toMap());
      expect(after[1].bleedDurationDays, length);
      expect(after[1].actualCycleLength, 30);
      expect((await StorageService.getLogEntries()).map((e) => e.toMap()),
          allBefore.map((e) => e.toMap()));
      expect(StorageService.getProfile()!.lastPeriodStart, next);
      expect(StorageService.getProfile()!.averagePeriodLength, 5);
      final result = PatternAnalysisService.analyze(
          logs: allBefore, profile: profile, periodHistory: after);
      expect(
          result.dominantPhaseSymptoms[
              length >= 5 ? CyclePhase.menstrual : CyclePhase.follicular],
          contains('Nausea'));
      for (int i = -29; i < 58; i++) {
        final day = start.addCalendarDays(i);
        final s =
            CycleEngine.calculateForDate(profile, day, periodHistory: after)!;
        final old =
            CycleEngine.calculateForDate(profile, day, periodHistory: before)!;
        expect(s.dayOfCycle, old.dayOfCycle);
        expect(s.nextPeriodDate, old.nextPeriodDate);
        if (i < 0 || i >= 30) {
          expect(s.phase, old.phase);
        } else {
          expect(s.phase == CyclePhase.menstrual, i < length);
          expect(s.nextPeriodDate, next);
        }
      }
      debugPrint(
          'AUDIT historical length=$length inclusive, surrounding days, symptoms, start gaps and next dates checked');
    });
  }
  test('AUDIT day and phase consistency across prediction window', () async {
    await initFreshDb();
    int count = 0;
    final failures = <String>[];
    for (final n in [21, 24, 28, 30, 35, 45]) {
      final profile = UserProfile(
          id: 'p',
          name: 'p',
          averageCycleLength: n,
          averagePeriodLength: 5,
          lastPeriodStart: d(-3),
          createdAt: d(-200));
      for (final len in [1, 2, 3, 4, 5, 6, 7, 8, 10, 14]) {
        final start = d(-3);
        final hist = [
          PeriodEntry(
              id: 'p',
              startDate: start,
              endDate: start.addCalendarDays(len - 1))
        ];
        final reference = start.addCalendarDays(len);
        for (int i = 0; i <= n * 3; i++) {
          final x = start.addCalendarDays(i);
          final s = CycleEngine.calculateForDate(profile, x,
              asOf: reference, periodHistory: hist)!;
          final phase = CycleEngine.phaseForDate(x, profile,
              asOf: reference, periodHistory: hist);
          count++;
          if (s.dayOfCycle != i % n + 1 ||
              phase != s.phase ||
              s.nextPeriodDate != start.addCalendarDays((i ~/ n + 1) * n) ||
              (s.phase == CyclePhase.menstrual) !=
                  (i < n ? i < len : i % n < 5)) {
            failures.add('$n/$len/$i');
          }
        }
      }
    }
    debugPrint(
        'AUDIT projection day comparisons=$count differences=${failures.length}');
    expect(failures, isEmpty);
  });
  test(
      'AUDIT correcting a start after extended flow retains actual day of flow',
      () async {
    final c = await seed(day: 7, symptoms: true);
    final h = c.read(periodHistoryProvider.notifier);
    final p = c.read(periodHistoryProvider).single;
    expect(p.bleedDurationDays, 7);
    await h.editPeriodEntry(p.id, d(-7));
    final hist = await StorageService.getPeriodHistory();
    final profile = StorageService.getProfile()!;
    final log = await StorageService.getLogForDate(now);
    final state = c.read(cycleStateProvider)!;
    final decision = PeriodActionDecision.evaluate(
        selectedDate: now,
        today: now,
        profile: profile,
        periodHistory: hist,
        dayLog: log,
        isCycleLengthUnknown: false);
    final analysis = PatternAnalysisService.analyze(
        profile: profile,
        periodHistory: hist,
        logs: await StorageService.getLogEntries());
    debugPrint(
        'AUDIT after start move flow=${log?.flow} duration=${hist.single.bleedDurationDays} phase=${state.phase} decision=${decision.statusHeadline} headache=${analysis.dominantPhaseSymptoms}');
    expect(log?.flow, FlowLevel.light);
    expect(state.phase, CyclePhase.menstrual);
    expect(hist.single.bleedDurationDays, 8);
  });
  test('AUDIT clear final flow after reopened short bleed', () async {
    final c = await seed(day: 4, end: 2);
    final lp = c.read(logEntriesProvider.notifier);
    await lp.addEntry(LogEntry(
        id: 'b', date: now, flow: FlowLevel.light, symptoms: ['Headache']));
    final reopened = c.read(periodHistoryProvider).single;
    await lp.addEntry(LogEntry(id: 'b', date: now, symptoms: ['Headache']));
    final p = c.read(periodHistoryProvider).single;
    debugPrint(
        'AUDIT flow cleared reopened=${reopened.bleedDurationDays} after=${p.bleedDurationDays} userSpecified=${p.isUserSpecifiedDuration} end=${p.endDate} flow=${(await StorageService.getLogForDate(now))?.flow}');
    expect(p.endDate == d(-2) || !p.isUserSpecifiedDuration, isTrue);
  });
  test(
      'AUDIT deleting flow after automatic extension returns to next actual flow',
      () async {
    final c = await seed(day: 9);
    final lp = c.read(logEntriesProvider.notifier);
    for (final i in [-3, 0]) {
      await lp.addEntry(LogEntry(
          id: 'x$i', date: d(i), symptoms: ['Nausea'], flow: FlowLevel.heavy));
    }
    expect(c.read(periodHistoryProvider).first.bleedDurationDays, 9);
    await lp.deleteEntry('x0');
    expect(c.read(periodHistoryProvider).first.bleedDurationDays, 6);
    await lp.deleteEntry('x-3');
    expect(c.read(periodHistoryProvider).first.bleedDurationDays, isNull);
  });
  test('AUDIT unknown cycle retracts after deleting mistaken fourth start',
      () async {
    final c = await seed(unknown: true);
    final h = c.read(periodHistoryProvider.notifier);
    for (final i in [-87, -58, -29, 0]) {
      await h.addPeriodStart(d(i));
    }
    expect(StorageService.isCycleLengthUnknown(), isFalse);
    expect(StorageService.getProfile()!.averageCycleLength, 29);
    await h.removePeriodEntry(c.read(periodHistoryProvider).first.id);
    debugPrint(
        'AUDIT starts after delete=${c.read(periodHistoryProvider).length} unknown=${StorageService.isCycleLengthUnknown()} next=${c.read(cycleStateProvider)?.nextPeriodDate}');
    expect(StorageService.isCycleLengthUnknown(), isTrue);
  });
  test('AUDIT unknown duration retracts after unsetting mistaken end',
      () async {
    final c = await seed(pu: true);
    final h = c.read(periodHistoryProvider.notifier);
    for (final i in [-65, -35]) {
      await h.addPeriodStart(d(i));
      await h.recordPeriodStop(d(i + 3));
    }
    expect(StorageService.isPeriodLengthUnknown(), isFalse);
    expect(StorageService.getProfile()!.averagePeriodLength, 4);
    await h.clearPeriodStop(d(-32));
    debugPrint(
        'AUDIT after clear completed=${c.read(periodHistoryProvider).where((p) => p.endDate != null).length} unknown=${StorageService.isPeriodLengthUnknown()} average=${StorageService.getProfile()?.averagePeriodLength}');
    expect(StorageService.isPeriodLengthUnknown(), isTrue);
  });
  test(
      'AUDIT one cycle with split flow must not count as two completed periods',
      () async {
    final c = await seed(pu: true);
    final h = c.read(periodHistoryProvider.notifier);
    final lp = c.read(logEntriesProvider.notifier);
    await h.addPeriodStart(d(-42));
    await h.addPeriodStart(d(-14));
    for (final i in [0, 1, 2, 6, 7, 8]) {
      await lp.addEntry(LogEntry(
          id: 'r$i', date: d(-42 + i), symptoms: [], flow: FlowLevel.light));
    }
    debugPrint(
        'AUDIT single split bleed unknown=${StorageService.isPeriodLengthUnknown()} learned=${StorageService.getProfile()?.averagePeriodLength}');
    expect(StorageService.isPeriodLengthUnknown(), isTrue);
  });
  test('AUDIT latest gap above 60 stays the latest recorded interval',
      () async {
    final c = await seed();
    final h = c.read(periodHistoryProvider.notifier);
    for (final i in [-104, -76, -4]) {
      await h.addPeriodStart(d(i));
    }
    final g = CycleEngine.analyzeGaps(
        StorageService.getProfile()!, c.read(periodHistoryProvider));
    debugPrint(
        'AUDIT gaps [28,72] actual=${c.read(periodHistoryProvider)[1].actualCycleLength} gap analysis=${g.lastCycleGap} text=${g.biologicalSummary}');
    expect(g.lastCycleGap, anyOf(isNull, 72));
  });
  test('AUDIT start before earliest cannot produce negative cycle day',
      () async {
    final c = await seed(day: 5);
    final s = CycleEngine.calculate(StorageService.getProfile()!,
        asOf: d(-7), periodHistory: c.read(periodHistoryProvider));
    debugPrint(
        'AUDIT before history day=${s.dayOfCycle} anchored=${s.isAnchored}');
    expect(s.isAnchored, isFalse);
  });
  test(
      'AUDIT short interval overlap cannot create two simultaneously confirmed periods',
      () async {
    final c = await seed(day: 8, end: 5);
    try {
      await c.read(periodHistoryProvider.notifier).addPeriodStart(d(-5));
    } on StateError {
      return;
    }
    final hist = await StorageService.getPeriodHistory();
    debugPrint(
        'AUDIT overlapping starts and ends=${hist.map((p) => "${p.startDate} to ${p.endDate}")}');
    expect(
        hist.length == 1 || hist.last.endDate!.isBefore(hist.first.startDate),
        isTrue);
  });
  test('AUDIT corrected start preserves inclusive end and unmoved symptoms',
      () async {
    final c = await seed(day: 6, end: 4);
    final h = c.read(periodHistoryProvider.notifier);
    final lp = c.read(logEntriesProvider.notifier);
    await lp.addEntry(
        LogEntry(id: 'old', date: d(-5), symptoms: ['Headache'], notes: 'old'));
    await lp.addEntry(
        LogEntry(id: 'new', date: d(-6), symptoms: ['Nausea'], notes: 'new'));
    await h.editPeriodEntry(c.read(periodHistoryProvider).single.id, d(-6));
    final p = (await StorageService.getPeriodHistory()).single;
    expect(p.endDate, d(-2));
    expect(p.bleedDurationDays, 5);
    expect((await StorageService.getLogForDate(d(-5)))!.notes, 'old');
    expect((await StorageService.getLogForDate(d(-5)))!.periodStarted, isFalse);
    expect((await StorageService.getLogForDate(d(-6)))!.notes, 'new');
    expect((await StorageService.getLogForDate(d(-6)))!.periodStarted, isTrue);
  });

  testWidgets(
      'AUDIT changing history while Calendar end is open cannot target another cycle',
      (t) async {
    final c = await opened(t, const CalendarScreen(), day: 4);
    await t.runAsync(() async {
      final h = c.read(periodHistoryProvider.notifier);
      await h.addPeriodStart(d(-31));
      await h.recordPeriodStop(d(-27));
    });
    await _drainUi(t, cycles: 4);
    await hit(t, 'End period today');
    await t.runAsync(() async {
      await c
          .read(periodHistoryProvider.notifier)
          .removePeriodEntry(c.read(periodHistoryProvider).first.id);
    });
    await _drainUi(t, cycles: 3);
    await hit(t, 'End period today');
    final saved = (await history(t)).single;
    debugPrint(
        'AUDIT stale end prior duration=5 result=${saved.bleedDurationDays} UI=${visible(t)}');
    await _disposeTree(t);
    expect(saved.endDate, d(-27));
  });
  testWidgets('AUDIT early end day 2 Learn current phase must include day 3',
      (t) async {
    final c = await opened(t, const KnowledgeScreen(), day: 3, end: 2);
    final label = t
        .widgetList<Text>(find.byType(Text))
        .map((e) => e.data ?? '')
        .where((s) => s.contains('CURRENT PHASE'))
        .join();
    debugPrint(
        'AUDIT Learn today=${c.read(cycleStateProvider)?.dayOfCycle} phase=${c.read(cycleStateProvider)?.phase} label=$label');
    await _disposeTree(t);
    expect(label, isNot(contains('DAYS 6-')));
  });
  testWidgets('AUDIT explicit heavy flow vs Calendar day 4 lightening claim',
      (t) async {
    final c = await opened(t, const CalendarScreen(), day: 4);
    await t.runAsync(() async {
      await c.read(logEntriesProvider.notifier).addEntry(LogEntry(
          id: 's', date: now, symptoms: ['Headache'], flow: FlowLevel.heavy));
    });
    await _drainUi(t);
    final text = visible(t);
    debugPrint('AUDIT day 4 heavy flow $text');
    await _disposeTree(t);
    expect(text, isNot(contains('Lightening Flow')));
  });
  testWidgets(
      'Insights remains usable when variable intervals suppress the prediction',
      (t) async {
    final c = await opened(t, const InsightsScreen(), day: 28);
    await t.runAsync(() async {
      final h = c.read(periodHistoryProvider.notifier);
      await h.addPeriodStart(d(-68));
      await h.addPeriodStart(d(-90));
    });
    await _drainUi(t, cycles: 8);
    expect(c.read(cycleStateProvider)!.nextPeriodDate, isNull);
    expect(t.takeException(), isNull);
    expect(find.text('Learning'), findsWidgets);
    await _disposeTree(t);
  });
  testWidgets(
      'AUDIT irregular rhythm confidence across prompts, Home and reminders',
      (t) async {
    final c = await opened(t, const HomeScreen(), day: 28);
    await t.runAsync(() async {
      final h = c.read(periodHistoryProvider.notifier);
      await h.addPeriodStart(d(-68));
      await h.addPeriodStart(d(-90));
    });
    await _drainUi(t, cycles: 8);
    final state = c.read(cycleStateProvider)!;
    final decision = PeriodActionDecision.evaluate(
        selectedDate: now,
        today: now,
        profile: StorageService.getProfile(),
        periodHistory: c.read(periodHistoryProvider),
        dayLog: null,
        isCycleLengthUnknown: false);
    final list = NotificationService.planCycleNotifications(state,
        now: now,
        isCycleLengthUnknown: false,
        periodSoonEnabled: true,
        phaseChangeEnabled: true,
        pmsEnabled: true);
    expect(list, isEmpty);
    expect(decision.hasReliablePrediction, isFalse);
    final screen = visible(t);
    debugPrint(
        'AUDIT irregular inputs=22,41 reliable=${decision.hasReliablePrediction} Home=$screen proposed=${list.map((p) => p.id)}');
    await _disposeTree(t);
    expect(
        decision.hasReliablePrediction ||
            !screen.contains('days until next period'),
        isTrue);
  });
  test('AUDIT Cravings days 22 and 23 must not become 25 through 27', () async {
    final c = await seed(day: 2);
    final h = c.read(periodHistoryProvider.notifier);
    await h.addPeriodStart(d(-29));
    await h.addPeriodStart(d(-57));
    final rows = <LogEntry>[
      for (final i in [-29, -57])
        for (final j in [1, 4, 9, 22, 23])
          LogEntry(
              id: 'x$i-$j',
              date: d(i + j - 1),
              symptoms: j >= 22 ? ['Cravings'] : ['Headache'])
    ];
    final analysis = PatternAnalysisService.analyze(
        profile: StorageService.getProfile()!,
        logs: rows,
        periodHistory: c.read(periodHistoryProvider));
    final pattern = analysis.patterns
        .where((p) => p.id == 'magnesium_sugar_craving')
        .firstOrNull;
    debugPrint(
        'AUDIT only days 22+23 cravings got=${pattern?.cycleDays} confidence=${pattern?.confidence} text=${pattern?.description}');
    if (pattern != null) {
      expect(pattern.cycleDays.every((v) => v == 22 || v == 23), isTrue);
    }
  });
  test('AUDIT late-only cramps cannot be called early bleed', () async {
    final c = await seed(day: 2);
    final h = c.read(periodHistoryProvider.notifier);
    for (final i in [-57, -29]) {
      await h.addPeriodStart(d(i));
      await h.recordPeriodStop(d(i + 7));
    }
    final rows = <LogEntry>[
      for (final i in [-29, -57])
        for (final j in [1, 4, 7, 8, 12])
          LogEntry(
              id: 'x$i-$j',
              date: d(i + j - 1),
              symptoms: ['Headache'],
              cramps: j == 8 ? CrampLevel.severe : null)
    ];
    final analysis = PatternAnalysisService.analyze(
        profile: StorageService.getProfile()!,
        logs: rows,
        periodHistory: c.read(periodHistoryProvider));
    final p =
        analysis.patterns.where((p) => p.id == 'cramp_velocity').firstOrNull;
    debugPrint(
        'AUDIT only day 8 cramps label=${p?.title} description=${p?.description} confidence=${p?.confidence}');
    if (p != null) expect(p.title, isNot(contains('Early-Bleed')));
  });
  test('AUDIT day 15 ongoing flow can still be ended', () async {
    final c = await seed(day: 15, symptoms: true);
    final decision = PeriodActionDecision.evaluate(
        selectedDate: now,
        today: now,
        profile: StorageService.getProfile(),
        periodHistory: c.read(periodHistoryProvider),
        dayLog: await StorageService.getLogForDate(now),
        isCycleLengthUnknown: false);
    debugPrint(
        'AUDIT day15 flow=${decision.hasSavedActiveBleed} status=${decision.kind} end=${decision.endActionLabel} phase=${c.read(cycleStateProvider)?.phase}');
    expect(decision.endActionLabel, isNotNull);
  });
  test('AUDIT future-dated end at write boundary', () async {
    final c = await seed(day: 4);
    try {
      await c.read(periodHistoryProvider.notifier).recordPeriodStop(d(2));
    } on StateError {
      return;
    }
    final p = (await StorageService.getPeriodHistory()).first;
    debugPrint('AUDIT future end write=${p.endDate}');
    expect(p.endDate, isNull);
  });
  test('AUDIT long confirmed bleed duration stays consistent in UI', () async {
    final c = await seed(day: 37, end: 37);
    final p = c.read(periodHistoryProvider).first;
    final decision = PeriodActionDecision.evaluate(
        selectedDate: now,
        today: now,
        profile: StorageService.getProfile(),
        periodHistory: c.read(periodHistoryProvider),
        dayLog: null,
        isCycleLengthUnknown: false);
    final s = c.read(cycleStateProvider)!;
    debugPrint(
        'AUDIT long bleed saved=${p.bleedDurationDays} decision=${decision.recordedBleedLength} headline=${decision.statusHeadline} phase=${s.phase} overdue=${s.isPeriodOverdue}');
    expect(decision.recordedBleedLength, p.bleedDurationDays);
  });
  test(
      'AUDIT unknown cycle with explicit two-day bleed remains uncertain after day 2',
      () async {
    final c = await seed(day: 3, end: 2, unknown: true, pu: true);
    final state = c.read(cycleStateProvider)!;
    expect(state.dayOfCycle, 3);
    expect(state.isPhaseCalibrating, isTrue);
    expect(state.nextPeriodDate, isNull);
    expect(
        CycleEngine.phaseForDate(d(3), StorageService.getProfile()!,
            periodHistory: c.read(periodHistoryProvider),
            isCycleLengthUnknown: true),
        isNull);
    expect(
        NotificationService.planCycleNotifications(state,
            now: now,
            isCycleLengthUnknown: true,
            periodSoonEnabled: true,
            phaseChangeEnabled: true,
            pmsEnabled: true),
        isEmpty);
  });
  test(
      'AUDIT spotting after an early stop preserves end and next predicted period',
      () async {
    final c = await seed(day: 5, end: 2);
    await c.read(logEntriesProvider.notifier).addEntry(LogEntry(
        id: 'spot',
        date: now,
        symptoms: ['Bloating'],
        flow: FlowLevel.spotting));
    expect((await StorageService.getPeriodHistory()).single.endDate, d(-3));
    expect(c.read(cycleStateProvider)?.nextPeriodDate, d(24));
    expect(c.read(cycleStateProvider)?.phase, CyclePhase.follicular);
    expect((await StorageService.getLogForDate(now))?.flow, FlowLevel.spotting);
  });
  test('AUDIT early end does not shorten next estimate or next notification',
      () async {
    final c = await seed(day: 4, end: 2);
    final state = c.read(cycleStateProvider)!;
    final list = NotificationService.planCycleNotifications(state,
        now: now,
        isCycleLengthUnknown: false,
        periodSoonEnabled: true,
        phaseChangeEnabled: true,
        pmsEnabled: true,
        periodLength: 2);
    expect(list.firstWhere((e) => e.id == 21).scheduledDate.toCalendarDate(),
        d(25));
    expect(state.nextPeriodDate, d(25));
    expect(state.dayOfCycle, 4);
    expect(state.phase, CyclePhase.follicular);
    expect(
        CycleEngine.phaseForDate(d(29), StorageService.getProfile()!,
            periodHistory: c.read(periodHistoryProvider)),
        CyclePhase.menstrual);
    expect(
        CycleEngine.phaseForDate(d(30), StorageService.getProfile()!,
            periodHistory: c.read(periodHistoryProvider)),
        CyclePhase.follicular);
  });

  for (final scenario in [
    ('My period ended today', 4, 0),
    ('My period ended yesterday', 5, -1),
    ("My period hasn't ended yet", 5, 99),
    ("My period did not end yesterday", 5, 99),
    ("My period ended yesterday, today I have a headache", 5, -1),
    ("My period ended today", 1, 0),
    ("I think my period might end today", 4, 99),
    ("My period ended today", 37, 99),
    ("My period ended yesterday", 1, 99),
    ("My period is still going and I have heavy flow today", 6, 99),
    ("My period ended today. I don't want to log it.", 4, 99),
    ("No bleeding today. My last day of bleeding was yesterday.", 5, -1),
    ("My period ended today and I had cramps yesterday", 4, 0)
  ]) {
    testWidgets('AUDIT Chat day ${scenario.$2} ${scenario.$1}', (t) async {
      await opened(t, const LunaAiScreen(resume: 'true'), day: scenario.$2);
      final text = scenario.$1;
      await t.enterText(find.byType(TextField), text);
      await t.pump();
      await t.tap(find.byIcon(Icons.arrow_upward_rounded));
      await _drainUi(t, cycles: 12);
      final h = await history(t);
      final logs = (await t.runAsync(() => StorageService.getLogEntries()))!;
      final last = StorageService.getLastChatSession().lastOrNull?['text'];
      debugPrint(
          'AUDIT chat day=${scenario.$2} $text | periods=${h.map((p) => "${p.startDate.day}/${p.endDate?.day}=${p.bleedDurationDays}")} logs=${logs.map((l) => "${l.date.day}:${l.symptoms}:${l.flow}")} last=$last');
      await _disposeTree(t);
      expect(h.single.startDate, d(1 - scenario.$2));
      expect(h.single.endDate, scenario.$3 == 99 ? null : d(scenario.$3));
      if (text.contains('headache')) {
        expect(
            logs.any((e) => e.date == now && e.symptoms.contains('Headache')),
            isTrue);
      }
      if (text.contains('cramps')) {
        expect(
            logs.any((e) => e.date == d(-1) && e.symptoms.contains('Cramps')),
            isTrue);
      }
      if (text.contains('heavy flow')) {
        expect(logs.any((e) => e.date == now && e.flow == FlowLevel.heavy),
            isTrue);
      }
    });
  }

  for (final gap in [22, 28, 37]) {
    test('AUDIT day 36 lateness remains visible after a $gap day cycle',
        () async {
      final c = await seed(day: 36);
      await c.read(periodHistoryProvider.notifier).addPeriodStart(d(-35 - gap));
      final s = c.read(cycleStateProvider)!;
      final a = c.read(cycleGapAnalysisProvider);
      debugPrint(
          'AUDIT previous=$gap current=${s.dayOfCycle} home delay=${-s.daysUntilNextPeriod} analysis delay=${a.currentDaysOverdue} summary=${a.biologicalSummary}');
      expect(s.isPeriodOverdue, isTrue);
      expect(a.currentDaysOverdue, 7);
      expect(
          CycleEngine.phaseForDate(d(1), StorageService.getProfile()!,
              periodHistory: c.read(periodHistoryProvider)),
          isNot(CyclePhase.menstrual));
    });
  }
  test(
      'AUDIT remove second start preserves first recorded end and independent symptoms',
      () async {
    final c = await seed(day: 3);
    final h = c.read(periodHistoryProvider.notifier);
    await h.addPeriodStart(d(-30));
    await h.recordPeriodStop(d(-28));
    await c.read(logEntriesProvider.notifier).addEntry(LogEntry(
        id: 'ex',
        date: d(-2),
        symptoms: ['Nausea'],
        notes: 'independent',
        energyLevel: 3));
    await h.removePeriodEntry(c.read(periodHistoryProvider).first.id);
    final hist = (await StorageService.getPeriodHistory()).single;
    expect(hist.startDate, d(-30));
    expect(hist.endDate, d(-28));
    expect(hist.bleedDurationDays, 3);
    expect(hist.actualCycleLength, isNull);
    final row = (await StorageService.getLogForDate(d(-2)))!;
    expect(row.periodStarted, isFalse);
    expect(row.symptoms, ['Nausea']);
    expect(row.notes, 'independent');
    expect(row.energyLevel, 3);
  });
  test('AUDIT repeat start and end stays idempotent across year change',
      () async {
    final c = await seed();
    final h = c.read(periodHistoryProvider.notifier);
    for (int i = 0; i < 2; i++) {
      await h.addPeriodStart(DateTime(2025, 12, 30));
      await h.recordPeriodStop(DateTime(2026, 1, 2));
    }
    final hist = (await StorageService.getPeriodHistory()).single;
    expect(hist.bleedDurationDays, 4);
    expect(
        (await StorageService.getLogEntries())
            .where((e) => e.periodStarted)
            .length,
        1);
  });
  test('AUDIT start and end controls before, on and after expected date',
      () async {
    final c = await seed(day: 29);
    final hist = c.read(periodHistoryProvider);
    final p = StorageService.getProfile()!;
    for (final day in [-4, -3, -2, -1, 0, 1, 2, 3, 6]) {
      final q = PeriodActionDecision.evaluate(
          selectedDate: d(day),
          today: d(day),
          profile: p,
          periodHistory: hist,
          dayLog: null,
          isCycleLengthUnknown: false);
      expect(q.isOngoingBleed, isFalse);
      expect(q.endActionLabel, isNull);
      expect(q.calendarStartActionLabel, isNotNull);
      if (day >= -2 && day <= 2) {
        expect(q.startPromptPlacement, StartPromptPlacement.prominent);
      }
    }
    final future = PeriodActionDecision.evaluate(
        selectedDate: d(1),
        today: now,
        profile: p,
        periodHistory: hist,
        dayLog: null,
        isCycleLengthUnknown: false);
    expect(future.calendarStartActionLabel, isNull);
    expect(future.endActionLabel, isNull);
    expect(future.showRoutineFlowOnMain, isFalse);
  });
  test('AUDIT isolated symptoms no start and no phase before first anchor',
      () async {
    final c = await seed();
    final lp = c.read(logEntriesProvider.notifier);
    await lp.addEntry(LogEntry(
        id: 'one',
        date: d(-7),
        symptoms: ['Headache'],
        cramps: CrampLevel.severe,
        flow: FlowLevel.spotting));
    expect(c.read(periodHistoryProvider), isEmpty);
    await c.read(periodHistoryProvider.notifier).addPeriodStart(d(-2));
    final a = PatternAnalysisService.analyze(
        logs: await StorageService.getLogEntries(),
        profile: StorageService.getProfile()!,
        periodHistory: await StorageService.getPeriodHistory());
    expect(a.totalLogsAnalyzed, 1);
    expect(a.dominantPhaseSymptoms.values.expand((e) => e), isEmpty);
    expect(
        CycleEngine.calculateForDate(StorageService.getProfile()!, d(-7),
            periodHistory: c.read(periodHistoryProvider)),
        isNull);
  });
  testWidgets('AUDIT Log historical end is inclusive and preserves later start',
      (t) async {
    final c = await opened(t, LogScreen(initialDate: d(-29)), day: 2);
    await t.runAsync(() async {
      await c.read(periodHistoryProvider.notifier).addPeriodStart(d(-31));
    });
    await _drainUi(t, cycles: 5);
    await hit(t, 'Ended on this day');
    await hit(t, 'Confirm end');
    final hist = await history(t);
    debugPrint(
        'AUDIT historical Log day3 prior=${hist.last.bleedDurationDays} latest=${hist.first.endDate}');
    await _disposeTree(t);
    expect(hist.last.endDate, d(-29));
    expect(hist.last.bleedDurationDays, 3);
    expect(hist.first.endDate, isNull);
    expect(hist.first.startDate, d(-1));
  });

  // Cloud and portable merges must preserve the chosen duration and its evidence.
  for (final mode in [
    'one side ended',
    'one side cleared',
    'both end dates changed',
    'cleared vs moved',
    'extension',
    'extension removed'
  ]) {
    test('AUDIT period merge $mode', () async {
      await initFreshDb(anchor: d(-9));
      VaultSnapshotData snap({int? end, int? extended}) => VaultSnapshotData(
          profile: StorageService.getProfile()!,
          periods: [
            PeriodEntry(
                id: 'p',
                startDate: d(-9),
                endDate: end == null ? null : d(end - 10),
                bleedDurationDays: end ?? extended,
                isUserSpecifiedDuration: end != null || extended != null)
          ],
          logs: [
            LogEntry(
                id: 's',
                date: d(-9),
                periodStarted: true,
                symptoms: ['Headache']),
            if (mode.startsWith('extension')) ...[
              LogEntry(
                  id: 'six',
                  date: d(-4),
                  symptoms: ['Headache'],
                  flow: extended != null && mode == 'extension'
                      ? FlowLevel.light
                      : null),
              LogEntry(
                  id: 'eight',
                  date: d(-2),
                  symptoms: ['Nausea'],
                  flow: extended == 8 ? FlowLevel.light : null)
            ]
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
      final base = switch (mode) {
        'one side ended' => snap(),
        'extension' => snap(extended: 6),
        'extension removed' => snap(extended: 8),
        _ => snap(end: 4)
      };
      final a = switch (mode) {
        'both end dates changed' => snap(end: 3),
        'one side cleared' || 'cleared vs moved' => snap(),
        _ => base
      };
      final b = switch (mode) {
        'one side cleared' => base,
        'extension' => snap(extended: 8),
        'extension removed' => snap(),
        _ => snap(end: 5)
      };
      final plan =
          VaultMergePlanner.plan(local: a, incoming: b, baseline: base);
      debugPrint(
          'AUDIT merge $mode conflicts=${plan.conflicts.map((e) => e.title)}');
      if (mode == 'cleared vs moved' || mode == 'both end dates changed') {
        expect(plan.conflicts, isNotEmpty);
        return;
      }
      expect(plan.conflicts, isEmpty);
      final result =
          plan.buildResolvedSnapshot({}, requireExplicitResolution: true);
      final p = result.periods.single;
      debugPrint(
          'AUDIT merge $mode duration=${p.bleedDurationDays} end=${p.endDate} flows=${result.logs.where((e) => e.flow != null).map((e) => e.date.day)}');
      if (mode == 'extension') expect(p.bleedDurationDays, 8);
      if (mode == 'extension removed') expect(p.bleedDurationDays, isNull);
      if (mode == 'one side cleared') expect(p.endDate, isNull);
      if (mode == 'one side ended') expect(p.bleedDurationDays, 5);
    });
  }
}
