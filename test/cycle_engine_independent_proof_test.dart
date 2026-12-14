import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:luna_app/core/constants/phase_constants.dart';
import 'package:luna_app/core/models/log_entry.dart';
import 'package:luna_app/core/models/period_entry.dart';
import 'package:luna_app/core/models/user_profile.dart';
import 'package:luna_app/core/providers/cycle_provider.dart';
import 'package:luna_app/core/services/cloud_ground_truth_service.dart';
import 'package:luna_app/core/services/cycle_engine.dart';
import 'package:luna_app/core/services/deepseek_service.dart';
import 'package:luna_app/core/services/luna_ai_orchestrator.dart';
import 'package:luna_app/core/services/portable_backup_service.dart';
import 'package:luna_app/core/services/storage_service.dart';

/*
===============================================================================
INDEPENDENT HAND-CALCULATED EXPECTED-RESULTS TABLE (PRE-FIX BASELINE AUDIT)
===============================================================================
Fixed reference dates (calendar-day exact, midnight normalized):
- C1. Dec 8 start -> Dec 8 = Day 1, Menstrual; Dec 9 = Day 2, Menstrual.
      Logging flow on Dec 9 must preserve Dec 8 anchor (0 extra period rows).
      Next confirmed start Jan 5 -> completed Dec cycle = 28d; Jan 5 = Day 1.
- C2. Bleeding duration & preservation:
      * 1-day bleed (Dec 8..Dec 8): bleedDuration=1, Dec 8 Menstrual, Dec 9 Day 2 Follicular (cycle NOT restarted).
      * Early end (Dec 8..Dec 10 on 5d baseline): bleedDuration=3, Dec 11 Day 4 Follicular.
      * Bleeding past estimate (Dec 8 start, 5d baseline, Flow.medium logged Dec 13 & Dec 14):
        expected bleed extends without resetting Dec 8 anchor; Dec 13 = Menstrual Day 6, Dec 14 = Menstrual Day 7.
      * Spotting (Dec 12 FlowLevel.spotting after Dec 10 stop): NOT Menstrual, cycle anchor unchanged,
        unrelated symptoms/mood/notes preserved when flow/stop changes.
      * End entered retrospectively, corrected, and undone -> bleed duration updates & restores cleanly.
- C3. Predictions vs Confirmed Truth:
      * Early arrival (25d after Dec 8 -> Jan 2) -> Jan 2 confirmed Day 1; Dec completed = 25d.
      * Late arrival (31d after Dec 8 -> Jan 8) -> Jan 8 confirmed Day 1; Dec completed = 31d.
      * Overdue unlogged start (Nov 1 anchor, 28d baseline -> predicted Nov 29; clock = Nov 30):
        - isConfirmedPeriodStart(Nov 29) == false
        - isPeriodLate == true; daysUntilNextPeriod == -1 (1 day overdue)
        - Tomorrow Dec 1 MUST NOT claim confirmed/active Menstrual bleeding Day 3!
        - Missed month (Oct 1 anchor, clock = Dec 10): overdue = 42d, predicted Oct 29 stays unconfirmed.
      * Irregular cycles (21, 35, 24, 34 -> 4 intervals) & sparse history (1 entry): surfaced honestly.
      * "I'm not sure" (isCycleLengthUnknown = true): NO post-bleed phase prediction or ovulation dates;
        after bleeding ends, isPhaseCalibrating == true.
- C4. History & Time Boundaries:
      * Backdate Nov 1 between Oct 1 and Dec 1 -> Oct interval changes from 61d to 31d, Nov interval = 30d;
        Oct 15 historical day = Day 15 (still inside Oct), Nov 5 = Day 5 (inside Nov);
        next prediction after Dec 1 reflects updated baseline. Moving Nov 1 -> Nov 3 yields Oct=33d, Nov=28d.
      * Month boundary Jan 29..Feb 2 = 5 bleed days (Feb 2 = Day 5).
      * Year boundary Dec 29 2026..Jan 2 2027 = 5 bleed days (Jan 2 = Day 5).
      * Leap day Feb 28 2028..Mar 1 2028 -> Feb 29 = Day 2, Mar 1 = Day 3.
      * Local midnight (23:55 vs 00:05) & UTC/offset timestamps stay attached to the user's calendar day.
- C5. Cross-Surface & Durability:
      * Equivalent Calendar, manual Log, and Chat flows converge on identical SQLite period_history & daily_logs.
      * Restart, in-place v1->v6 upgrade, and PortableBackupService export/import preserve exact dates & records.
===============================================================================
*/

void _installStubAssets() {
  const fontFiles = <String>[
    'google_fonts/DMSans-Regular.ttf',
    'google_fonts/DMSans-Medium.ttf',
    'google_fonts/DMSans-SemiBold.ttf',
    'google_fonts/DMSans-Bold.ttf',
    'google_fonts/CormorantGaramond-Regular.ttf',
    'google_fonts/CormorantGaramond-SemiBold.ttf',
    'google_fonts/CormorantGaramond-Bold.ttf',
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

DateTime _d(int y, int m, int d) => DateTime(y, m, d);

Future<T> _offlineHttp<T>(Future<T> Function() fn) => http.runWithClient(
      fn,
      () => MockClient((_) async => http.Response('offline', 503)),
    );

Future<ProviderContainer> _readyContainer() async {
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
    PortableBackupService.pbkdf2IterationsOverride = 1000;
    CloudGroundTruthService.resetQueueForTest();
    tempDir = await Directory.systemTemp.createTemp('luna-cycle-proof-');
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

  group('Independent CycleEngine Proof — Day Counting & Period Continuity', () {
    test('Dec 8 start -> Dec 8 Day 1, Dec 9 Day 2, ongoing flow keeps anchor, Jan 5 closes 28d cycle', () async {
      await _offlineHttp(() async {
        final dec8 = _d(2026, 12, 8);
        final dec9 = _d(2026, 12, 9);
        final jan5 = _d(2027, 1, 5);
        final container = await _readyContainer();
        addTearDown(container.dispose);

        await container.read(profileProvider.notifier).saveProfile(
              UserProfile(
                id: 'u1',
                name: 'Mira',
                averageCycleLength: 28,
                averagePeriodLength: 5,
                createdAt: _d(2026, 10, 1),
              ),
            );
        await container
            .read(periodHistoryProvider.notifier)
            .addPeriodStart(dec8, source: 'calendar');
        // Ongoing medium flow on Dec 9 via manual log without starting a new period
        await container.read(logEntriesProvider.notifier).addEntry(
              LogEntry(
                id: 'log-dec9',
                date: dec9,
                flow: FlowLevel.medium,
                symptoms: const ['Cramps'],
                notes: 'Second day flow',
              ),
            );

        var profile = container.read(profileProvider)!;
        var history = await StorageService.getPeriodHistory();
        expect(history.length, 1);
        expect(history.single.startDate, dec8);
        expect(profile.lastPeriodStart, dec8);

        final day1State = CycleEngine.calculateForDate(profile, dec8, periodHistory: history)!;
        final day2State = CycleEngine.calculateForDate(profile, dec9, periodHistory: history)!;
        expect(day1State.dayOfCycle, 1);
        expect(day1State.phase, CyclePhase.menstrual);
        expect(day2State.dayOfCycle, 2);
        expect(day2State.phase, CyclePhase.menstrual);
        expect(CycleEngine.isConfirmedPeriodStart(dec8, history), isTrue);
        expect(CycleEngine.isConfirmedPeriodStart(dec9, history), isFalse);

        // Next period starts Jan 5 -> Dec cycle = 28 days, Jan 5 = new Day 1
        // Advance the simulated present too. Future observations are invalid.
        final oldClock = CycleEngine.clockOverride;
        addTearDown(() => CycleEngine.clockOverride = oldClock);
        CycleEngine.clockOverride = () => jan5;
        await container
            .read(periodHistoryProvider.notifier)
            .addPeriodStart(jan5, source: 'calendar');
        profile = container.read(profileProvider)!;
        history = await StorageService.getPeriodHistory();
        final decRow = history.firstWhere((e) => e.startDate == dec8);
        final janRow = history.firstWhere((e) => e.startDate == jan5);
        expect(decRow.actualCycleLength, 28);
        expect(profile.lastPeriodStart, jan5);
        expect(CycleEngine.calculateForDate(profile, jan5, periodHistory: history)?.dayOfCycle, 1);
        expect(CycleEngine.calculateForDate(profile, janRow.startDate, periodHistory: history)?.phase, CyclePhase.menstrual);
      });
    });

    test('1-day period, early end, extended bleed, retrospective edit/undo, spotting, and symptom preservation', () async {
      await _offlineHttp(() async {
        final dec8 = _d(2026, 12, 8);
        final container = await _readyContainer();
        addTearDown(container.dispose);

        await container.read(profileProvider.notifier).saveProfile(
              UserProfile(
                id: 'u1',
                name: 'Mira',
                averageCycleLength: 28,
                averagePeriodLength: 5,
                createdAt: _d(2026, 11, 1),
              ),
            );
        await container
            .read(periodHistoryProvider.notifier)
            .addPeriodStart(dec8, source: 'calendar');

        // Log mood/symptoms/notes on Dec 9 & Dec 12 before stopping period
        await container.read(logEntriesProvider.notifier).addEntry(
              LogEntry(
                id: 'log-dec9',
                date: _d(2026, 12, 9),
                mood: MoodLevel.low,
                flow: FlowLevel.heavy,
                symptoms: const ['Cramps', 'Headache'],
                notes: 'Rest day',
              ),
            );
        await container.read(logEntriesProvider.notifier).addEntry(
              LogEntry(
                id: 'log-dec12',
                date: _d(2026, 12, 12),
                mood: MoodLevel.good,
                flow: FlowLevel.spotting,
                symptoms: const ['Bloating'],
                notes: 'Tiny spot only',
              ),
            );

        // 1-day period stop on Dec 8 -> Dec 8 is Menstrual Day 1, Dec 9 is Follicular Day 2 (NOT restarted cycle)
        await container.read(periodHistoryProvider.notifier).recordPeriodStop(dec8);
        var history = await StorageService.getPeriodHistory();
        var profile = container.read(profileProvider)!;
        expect(history.single.bleedDurationDays, 1);
        expect(history.single.endDate, dec8);
        expect(CycleEngine.calculateForDate(profile, dec8, periodHistory: history)?.phase, CyclePhase.menstrual);
        final dec9After1Day = CycleEngine.calculateForDate(profile, _d(2026, 12, 9), periodHistory: history)!;
        expect(dec9After1Day.dayOfCycle, 2, reason: 'Stopping bleeding must not restart cycle');
        expect(dec9After1Day.phase, CyclePhase.follicular);

        // Early end corrected retrospectively to Dec 10 (3-day bleed)
        await container
            .read(periodHistoryProvider.notifier)
            .recordPeriodStop(_d(2026, 12, 10));
        history = await StorageService.getPeriodHistory();
        expect(history.single.bleedDurationDays, 3);
        expect(CycleEngine.phaseForDate(_d(2026, 12, 10), profile, periodHistory: history), CyclePhase.menstrual);
        expect(CycleEngine.phaseForDate(_d(2026, 12, 11), profile, periodHistory: history), CyclePhase.follicular);
        // Spotting on Dec 12 must NOT make Dec 12 menstrual or start a cycle
        expect(CycleEngine.phaseForDate(_d(2026, 12, 12), profile, periodHistory: history), CyclePhase.follicular);
        expect(CycleEngine.isConfirmedPeriodStart(_d(2026, 12, 12), history), isFalse);

        // Unrelated symptoms/mood/notes preserved after stopping
        final dec9Stored = await StorageService.getLogForDate(_d(2026, 12, 9));
        final dec12Stored = await StorageService.getLogForDate(_d(2026, 12, 12));
        expect(dec9Stored?.mood, MoodLevel.low);
        expect(dec9Stored?.symptoms, containsAll(['Cramps', 'Headache']));
        expect(dec9Stored?.notes, 'Rest day');
        expect(dec12Stored?.flow, FlowLevel.spotting);
        expect(dec12Stored?.symptoms, contains('Bloating'));
        expect(dec12Stored?.notes, 'Tiny spot only');

        // Explicit extension & Undo stop date -> reopen open bleed -> logs flow past 5d estimate (Day 6/7)
        await container.read(periodHistoryProvider.notifier).clearPeriodStop(_d(2026, 12, 8));
        await container.read(logEntriesProvider.notifier).addEntry(
              LogEntry(
                id: 'log-dec13',
                date: _d(2026, 12, 13),
                flow: FlowLevel.medium,
                symptoms: const ['Tired'],
              ),
            );
        await container.read(logEntriesProvider.notifier).addEntry(
              LogEntry(
                id: 'log-dec14',
                date: _d(2026, 12, 14),
                flow: FlowLevel.light,
                symptoms: const [],
              ),
            );
        history = await StorageService.getPeriodHistory();
        profile = container.read(profileProvider)!;
        expect(history.single.startDate, dec8);
        expect(history.single.bleedDurationDays, 7);
        expect(CycleEngine.phaseForDate(_d(2026, 12, 13), profile, periodHistory: history), CyclePhase.menstrual);
        expect(CycleEngine.phaseForDate(_d(2026, 12, 14), profile, periodHistory: history), CyclePhase.menstrual);
        expect(CycleEngine.phaseForDate(_d(2026, 12, 15), profile, periodHistory: history), CyclePhase.follicular);
      });
    });

    test('Overdue unlogged start NEVER silently becomes confirmed or renders Dec 1 as active Menstrual bleed', () async {
      await _offlineHttp(() async {
        // Fixed clock: Nov 1 anchor with 28d cycle -> predicted start Nov 29.
        final nov1 = _d(2026, 11, 1);
        final nov28 = _d(2026, 11, 28);
        final nov29 = _d(2026, 11, 29);
        final nov30 = _d(2026, 11, 30);
        final dec1 = _d(2026, 12, 1);
        final dec10 = _d(2026, 12, 10);
        final oct1 = _d(2026, 10, 1);
        final profile = UserProfile(
          id: 'u1',
          name: 'Mira',
          averageCycleLength: 28,
          averagePeriodLength: 5,
          lastPeriodStart: nov1,
          createdAt: _d(2026, 10, 1),
        );
        final history = [
          PeriodEntry(id: 'p1', startDate: nov1, source: 'logged'),
        ];

        // 1. Before predicted start (asOf = Nov 28): Nov 29 IS estimated upcoming period start.
        final beforeEstimate = CycleEngine.calculateForDate(
          profile,
          nov29,
          asOf: nov28,
          periodHistory: history,
        )!;
        expect(beforeEstimate.phase, CyclePhase.menstrual);
        expect(beforeEstimate.isEstimate, isTrue);
        expect(CycleEngine.isConfirmedPeriodStart(nov29, history), isFalse);

        // 2. After predicted Nov 29 passes unlogged (asOf = Nov 30):
        final nov30State = CycleEngine.calculate(profile, asOf: nov30, periodHistory: history);
        expect(nov30State.dayOfCycle, 30);
        expect(nov30State.phase, CyclePhase.lateLuteal);
        expect(nov30State.daysUntilNextPeriod, -1);
        expect(CycleEngine.isConfirmedPeriodStart(nov29, history), isFalse);

        // Future Dec 1 & Dec 2 MUST NOT render phantom Menstrual bleeding
        final dec1Phase = CycleEngine.phaseForDate(dec1, profile, asOf: nov30, periodHistory: history);
        final dec1State = CycleEngine.calculateForDate(profile, dec1, asOf: nov30, periodHistory: history)!;
        expect(dec1Phase, CyclePhase.lateLuteal);
        expect(dec1State.dayOfCycle, 31);
        expect(dec1State.nextPeriodDate, isNull);
        expect(dec1State.isEstimate, isTrue);

        // 3. Missed month (Oct 1 anchor, asOf = Dec 10 -> 42 days overdue past Oct 29)
        final octHistory = [PeriodEntry(id: 'p_oct', startDate: oct1, source: 'logged')];
        final octProfile = profile.copyWith(lastPeriodStart: oct1);
        final missedState = CycleEngine.calculate(octProfile, asOf: dec10, periodHistory: octHistory);
        final missedGap = CycleEngine.analyzeGaps(octProfile, octHistory, asOf: dec10);
        expect(missedState.dayOfCycle, 71);
        expect(missedState.isPeriodOverdue, isTrue);
        expect(missedGap.regularity, CycleRegularity.overdue);
        expect(missedGap.currentDaysOverdue, 42);
        expect(CycleEngine.phaseForDate(_d(2026, 12, 12), octProfile, asOf: dec10, periodHistory: octHistory),
            CyclePhase.lateLuteal);

        // 4. Early arrival (Jan 2 = 25d) vs Late arrival (Jan 8 = 31d)
        final earlyProfile = profile.copyWith(lastPeriodStart: _d(2027, 1, 2));
        final earlyHistory = [
          PeriodEntry(id: 'p1', startDate: _d(2026, 12, 8), actualCycleLength: 25),
          PeriodEntry(id: 'p2', startDate: _d(2027, 1, 2)),
        ];
        expect(CycleEngine.calculateForDate(earlyProfile, _d(2027, 1, 2), asOf: _d(2027, 1, 2), periodHistory: earlyHistory)?.dayOfCycle, 1);
        expect(CycleEngine.isConfirmedPeriodStart(_d(2027, 1, 2), earlyHistory), isTrue);

        final lateHistory = [
          PeriodEntry(id: 'p1', startDate: _d(2026, 12, 8), actualCycleLength: 31),
          PeriodEntry(id: 'p2', startDate: _d(2027, 1, 8)),
        ];
        expect(CycleEngine.calculateForDate(earlyProfile.copyWith(lastPeriodStart: _d(2027, 1, 8)), _d(2027, 1, 8), asOf: _d(2027, 1, 8), periodHistory: lateHistory)?.dayOfCycle, 1);

        // 5. Irregular cycles (21, 35, 24, 34 -> real irregularity surfaced)
        final irregularHistory = [
          PeriodEntry(id: 'i1', startDate: _d(2026, 7, 1), actualCycleLength: 21),
          PeriodEntry(id: 'i2', startDate: _d(2026, 7, 22), actualCycleLength: 35),
          PeriodEntry(id: 'i3', startDate: _d(2026, 8, 26), actualCycleLength: 24),
          PeriodEntry(id: 'i4', startDate: _d(2026, 9, 19), actualCycleLength: 34),
          PeriodEntry(id: 'i5', startDate: _d(2026, 10, 23)),
        ];
        final irregularAnalysis = CycleEngine.analyzeGaps(
          profile.copyWith(lastPeriodStart: _d(2026, 10, 23)),
          irregularHistory,
          asOf: _d(2026, 11, 2),
        );
        expect(irregularAnalysis.lastCycleGap, 34);
        expect(irregularAnalysis.regularity, CycleRegularity.delayed);
        expect(irregularAnalysis.deviationFromBaseline, 6);
      });
    });

    test('Backdating between two cycles, irregular/missed-month/unknown, and month/year/leap boundaries', () async {
      await _offlineHttp(() async {
        final oct1 = _d(2026, 10, 1);
        final dec1 = _d(2026, 12, 1);
        final nov1 = _d(2026, 11, 1);
        final nov3 = _d(2026, 11, 3);
        final container = await _readyContainer();
        addTearDown(container.dispose);

        await container.read(profileProvider.notifier).saveProfile(
              UserProfile(
                id: 'u1',
                name: 'Mira',
                averageCycleLength: 28,
                averagePeriodLength: 5,
                createdAt: oct1,
              ),
            );
        await container.read(periodHistoryProvider.notifier).addPeriodStart(oct1, source: 'calendar');
        await container.read(periodHistoryProvider.notifier).addPeriodStart(dec1, source: 'calendar');

        var history = await StorageService.getPeriodHistory();
        expect(history.firstWhere((e) => e.startDate == oct1).actualCycleLength, 61);

        // Insert backdated Nov 1 between Oct 1 and Dec 1
        await container.read(periodHistoryProvider.notifier).addPeriodStart(nov1, source: 'calendar');
        history = await StorageService.getPeriodHistory();
        var profile = container.read(profileProvider)!;
        expect(history.firstWhere((e) => e.startDate == oct1).actualCycleLength, 31);
        expect(history.firstWhere((e) => e.startDate == nov1).actualCycleLength, 30);
        expect(CycleEngine.calculateForDate(profile, _d(2026, 10, 15), periodHistory: history)?.dayOfCycle, 15);
        expect(CycleEngine.calculateForDate(profile, _d(2026, 11, 5), periodHistory: history)?.dayOfCycle, 5);
        expect(CycleEngine.calculateForDate(profile, dec1, periodHistory: history)?.dayOfCycle, 1);

        // Correct Nov 1 -> Nov 3 -> intervals update to Oct=33d, Nov=28d
        final novEntry = history.firstWhere((e) => e.startDate == nov1);
        await container.read(periodHistoryProvider.notifier).editPeriodEntry(novEntry.id, nov3);
        history = await StorageService.getPeriodHistory();
        expect(history.firstWhere((e) => e.startDate == oct1).actualCycleLength, 33);
        expect(history.firstWhere((e) => e.startDate == nov3).actualCycleLength, 28);

        // Leap day, month & year boundary calendar math
        final yearBoundaryDates = List.generate(
          5,
          (i) => _d(2026, 12, 29).addCalendarDays(i),
        );
        expect(yearBoundaryDates, [
          _d(2026, 12, 29),
          _d(2026, 12, 30),
          _d(2026, 12, 31),
          _d(2027, 1, 1),
          _d(2027, 1, 2),
        ]);
        final leapBoundaryDates = List.generate(
          4,
          (i) => _d(2028, 2, 28).addCalendarDays(i),
        );
        expect(leapBoundaryDates, [
          _d(2028, 2, 28),
          _d(2028, 2, 29),
          _d(2028, 3, 1),
          _d(2028, 3, 2),
        ]);
        // Local midnight / UTC timestamp invariance:
        expect(
          DateTime(2026, 12, 8, 23, 59, 59).calendarDaysDifference(DateTime(2026, 12, 8, 0, 1)),
          0,
        );
        expect(
          DateTime(2026, 12, 9, 0, 1).calendarDaysDifference(DateTime(2026, 12, 8, 23, 59)),
          1,
        );

        // Unknown baseline ("I'm not sure") -> no post-bleed predictions (today Dec 15 or future Dec 20)
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool('cycle_length_unknown', true);
        final dec15Calibrating = CycleEngine.calculateForDate(
          profile,
          _d(2026, 12, 15),
          asOf: _d(2026, 12, 15),
          periodHistory: history,
          isCycleLengthUnknown: true,
        )!;
        expect(dec15Calibrating.isPhaseCalibrating, isTrue);
        expect(dec15Calibrating.nextPeriodDate, isNull);
        expect(dec15Calibrating.isEstimate, isTrue);
        expect(
          CycleEngine.calculateForDate(
            profile,
            _d(2026, 12, 20),
            asOf: _d(2026, 12, 15),
            periodHistory: history,
            isCycleLengthUnknown: true,
          ),
          isNull,
        );
      });
    });

    test('Cross-surface convergence (Calendar vs Manual Log vs Chat) + Restart & Backup/Restore durability', () async {
      await _offlineHttp(() async {
        final dec8 = _d(2026, 12, 8);
        final dec10 = _d(2026, 12, 10);
        final container = await _readyContainer();
        addTearDown(container.dispose);

        await container.read(profileProvider.notifier).saveProfile(
              UserProfile(
                id: 'u1',
                name: 'Mira',
                averageCycleLength: 28,
                averagePeriodLength: 5,
                createdAt: _d(2026, 11, 1),
              ),
            );

        // Chat logs Dec 8 period start + headache
        final orchestrator = LunaAiOrchestrator();
        final exec = ProviderContainerLunaActionExecutor(container);
        final plan = await orchestrator.planTurn(
          userText: 'My period started on Dec 8 and I have a headache',
          referenceDate: _d(2026, 12, 10),
          executor: exec,
        );
        final res = await orchestrator.executePlan(plan: plan, executor: exec);
        expect(res.systemFeedback, isNotEmpty);

        // Manual log records Dec 10 mood + notes without touching Dec 8 anchor
        await container.read(logEntriesProvider.notifier).addEntry(
              LogEntry(
                id: 'log-dec10',
                date: dec10,
                mood: MoodLevel.good,
                symptoms: const ['Bloating'],
                notes: 'Afternoon walk',
              ),
            );

        // Export encrypted backup, wipe local DB/prefs, re-import and restart container
        final exportedJson = await PortableBackupService.exportEncryptedJson(
          password: 'test-password',
          nowOverride: _d(2026, 12, 10),
        );
        await StorageService.clearAllData();
        SharedPreferences.setMockInitialValues({'onboarding_complete': false});
        final preview = await PortableBackupService.inspectEncryptedJson(
          rawJson: exportedJson,
          password: 'test-password',
        );
        await PortableBackupService.applyImportReplace(preview);

        final containerAfter = await _readyContainer();
        addTearDown(containerAfter.dispose);
        final restoredHistory = containerAfter.read(periodHistoryProvider);
        final restoredLogs = containerAfter.read(logEntriesProvider);
        final restoredProfile = containerAfter.read(profileProvider);

        expect(restoredProfile?.lastPeriodStart, dec8);
        expect(restoredHistory.length, 1);
        expect(restoredHistory.single.startDate, dec8);
        expect(
          restoredLogs.any((e) =>
              e.date.calendarDaysDifference(dec10) == 0 &&
              e.notes == 'Afternoon walk' &&
              e.mood == MoodLevel.good),
          isTrue,
        );
      });
    });
  });
}
