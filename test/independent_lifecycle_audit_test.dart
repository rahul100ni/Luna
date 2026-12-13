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
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:luna_app/core/constants/phase_constants.dart';
import 'package:luna_app/core/models/log_entry.dart';
import 'package:luna_app/core/models/period_entry.dart';
import 'package:luna_app/core/models/user_profile.dart';
import 'package:luna_app/core/providers/cycle_provider.dart';
import 'package:luna_app/core/services/cloud_ground_truth_service.dart';
import 'package:luna_app/core/services/cycle_engine.dart';
import 'package:luna_app/core/services/cycle_refinement_service.dart';
import 'package:luna_app/core/services/deepseek_service.dart';
import 'package:luna_app/core/services/luna_ai_orchestrator.dart';
import 'package:luna_app/core/services/notification_service.dart';
import 'package:luna_app/core/services/storage_service.dart';
import 'package:luna_app/features/calendar/calendar_screen.dart';
import 'package:luna_app/features/insights/insights_screen.dart';
import 'package:luna_app/features/log/log_screen.dart';
import 'package:luna_app/features/settings/settings_screen.dart';

void _installOfflineGoogleFontsAssets() {
  const fontFiles = <String>[
    'google_fonts/CormorantGaramond-Light.ttf',
    'google_fonts/CormorantGaramond-Regular.ttf',
    'google_fonts/CormorantGaramond-Medium.ttf',
    'google_fonts/CormorantGaramond-SemiBold.ttf',
    'google_fonts/CormorantGaramond-Bold.ttf',
    'google_fonts/CormorantGaramond-Italic.ttf',
    'google_fonts/CormorantGaramond-SemiBoldItalic.ttf',
    'google_fonts/CormorantGaramond-BoldItalic.ttf',
    'google_fonts/DMSans-Regular.ttf',
    'google_fonts/DMSans-Medium.ttf',
    'google_fonts/DMSans-SemiBold.ttf',
    'google_fonts/DMSans-Bold.ttf',
    'google_fonts/DMSans-Italic.ttf',
    'google_fonts/DMSans-BoldItalic.ttf',
  ];
  final manifest = <Object?, Object?>{
    for (final p in fontFiles)
      p: <Map<Object?, Object?>>[
        <Object?, Object?>{'asset': p},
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

DateTime _calDay(DateTime date, [int deltaDays = 0]) =>
    DateTime(date.year, date.month, date.day + deltaDays);

UserProfile _profile({
  String id = 'u1',
  String name = 'Aria',
  int averageCycleLength = 28,
  int averagePeriodLength = 5,
  DateTime? lastPeriodStart,
  required DateTime createdAt,
}) =>
    UserProfile(
      id: id,
      name: name,
      averageCycleLength: averageCycleLength,
      averagePeriodLength: averagePeriodLength,
      lastPeriodStart: lastPeriodStart,
      createdAt: createdAt,
    );

LogEntry _log({
  required String id,
  required DateTime date,
  MoodLevel? mood,
  FlowLevel? flow,
  bool periodStarted = false,
}) =>
    LogEntry(
      id: id,
      date: date,
      mood: mood,
      flow: flow,
      symptoms: const [],
      periodStarted: periodStarted,
    );

Future<void> _setUnknownFlags({bool? cycleUnknown, bool? periodUnknown}) async {
  final prefs = await SharedPreferences.getInstance();
  if (cycleUnknown != null) await prefs.setBool('cycle_length_unknown', cycleUnknown);
  if (periodUnknown != null) await prefs.setBool('period_length_unknown', periodUnknown);
}

Future<T> _runOfflineHttp<T>(Future<T> Function() action) => http.runWithClient(
      action,
      () => MockClient((_) async => http.Response('offline', 503)),
    );

Future<ProviderContainer> _createReadyContainer() async {
  final container = ProviderContainer();
  container.read(profileProvider);
  await container.read(periodHistoryProvider.notifier).ready;
  await container.read(logEntriesProvider.notifier).ready;
  return container;
}

GoRouter _buildAuditRouter(Widget home) => GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(path: '/', builder: (_, __) => home),
        GoRoute(path: '/home', builder: (_, __) => const SizedBox.shrink()),
        GoRoute(path: '/calendar', builder: (_, __) => const CalendarScreen()),
        GoRoute(path: '/log', builder: (_, __) => const LogScreen()),
        GoRoute(path: '/insights', builder: (_, __) => const InsightsScreen()),
        GoRoute(path: '/settings', builder: (_, __) => const SettingsScreen()),
        GoRoute(path: '/luna', builder: (_, __) => const SizedBox.shrink()),
        GoRoute(path: '/comfort', builder: (_, __) => const SizedBox.shrink()),
        GoRoute(path: '/knowledge', builder: (_, __) => const SizedBox.shrink()),
      ],
    );

Future<void> _pumpSharedScreen(
  WidgetTester tester,
  ProviderContainer container,
  Widget screen, {
  required String tag,
}) async {
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(
        key: ValueKey('audit-app-$tag'),
        routerConfig: _buildAuditRouter(screen),
      ),
    ),
  );
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 100)),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 120));
}

Future<void> _selectCalendarDay(WidgetTester tester, DateTime target) async {
  final wantedMonth = DateFormat('MMMM yyyy').format(target);
  final now = DateTime.now();
  final targetMonthStart = DateTime(target.year, target.month, 1);

  DateTime? visibleMonth;
  for (var m = -24; m <= 24; m++) {
    final candidate = DateTime(now.year, now.month + m, 1);
    if (find.text(DateFormat('MMMM yyyy').format(candidate)).evaluate().isNotEmpty) {
      visibleMonth = candidate;
      break;
    }
  }
  visibleMonth ??= DateTime(now.year, now.month, 1);
  final goBack = targetMonthStart.isBefore(visibleMonth);

  for (var i = 0; i < 12; i++) {
    if (find.text(wantedMonth).evaluate().isNotEmpty) break;
    final arrow = find.byIcon(
      goBack ? Icons.chevron_left_rounded : Icons.chevron_right_rounded,
    );
    await tester.tap(arrow);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
  }
  expect(find.text(wantedMonth), findsOneWidget);

  final dayCell = find
      .descendant(
        of: find.byType(GridView),
        matching: find.text('${target.day}'),
      )
      .first;
  await tester.ensureVisible(dayCell);
  await tester.pump();
  await tester.tap(dayCell);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 120));
}

Future<void> _tapVisible(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.tap(finder);
  await tester.pump();
}

Future<void> _drainUiAsync(
  WidgetTester tester, {
  bool Function()? until,
  int maxSteps = 20,
}) async {
  for (var i = 0; i < maxSteps; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 40)),
    );
    await tester.pump(const Duration(milliseconds: 80));
    if (until != null && until()) break;
  }
}

void main() {
  late Directory tempDir;

  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    GoogleFonts.config.allowRuntimeFetching = false;
    _installOfflineGoogleFontsAssets();
  });

  setUp(() async {
    CloudGroundTruthService.resetQueueForTest();
    tempDir = await Directory.systemTemp.createTemp('luna-life-audit-');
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

  group('Priority 3 State-Machine Transitions & Vision Integrity', () {
    test('started -> ongoing Days 2..5 never shifts Day 1 start date', () async {
      await _runOfflineHttp(() async {
        final today = _calDay(DateTime.now());
        final day1 = _calDay(today, -4);
        await StorageService.saveProfile(
          _profile(createdAt: _calDay(today, -60)),
        );

        final container = await _createReadyContainer();
        addTearDown(container.dispose);

        await container.read(periodHistoryProvider.notifier).addPeriodStart(day1);
        expect(container.read(periodHistoryProvider).length, 1);
        expect(
          container.read(periodHistoryProvider).first.startDate.toCalendarDate(),
          day1,
        );

        for (var offset = 1; offset <= 4; offset++) {
          final logDate = _calDay(day1, offset);
          await container.read(logEntriesProvider.notifier).addEntry(
                _log(
                  id: 'ongoing-$offset',
                  date: logDate,
                  flow: offset <= 2 ? FlowLevel.heavy : FlowLevel.light,
                ),
              );
        }

        final history = container.read(periodHistoryProvider);
        expect(history.length, 1);
        expect(history.first.startDate.toCalendarDate(), day1);
        expect(container.read(profileProvider)?.lastPeriodStart?.toCalendarDate(), day1);
        expect(container.read(cycleStateProvider)?.dayOfCycle, 5);
        expect(container.read(cycleStateProvider)?.phase, CyclePhase.menstrual);
      });
    });

    test('ended early locks bleedDurationDays=3 against baseline increases', () async {
      await _runOfflineHttp(() async {
        final today = _calDay(DateTime.now());
        final day1 = _calDay(today, -6);
        final day3 = _calDay(day1, 2);
        final day4 = _calDay(day1, 3);
        await StorageService.saveProfile(
          _profile(createdAt: _calDay(today, -60)),
        );

        final container = await _createReadyContainer();
        addTearDown(container.dispose);

        await container.read(periodHistoryProvider.notifier).addPeriodStart(day1);
        await container.read(periodHistoryProvider.notifier).recordPeriodStop(day3);

        var active = container.read(periodHistoryProvider).first;
        expect(active.endDate?.toCalendarDate(), day3);
        expect(active.bleedDurationDays, 3);
        expect(active.isUserSpecifiedDuration, isTrue);

        var profile = container.read(profileProvider)!;
        var history = container.read(periodHistoryProvider);
        expect(
          CycleEngine.calculateForDate(profile, day3, periodHistory: history)?.phase,
          CyclePhase.menstrual,
        );
        expect(
          CycleEngine.calculateForDate(profile, day4, periodHistory: history)?.phase,
          CyclePhase.follicular,
        );

        await container.read(profileProvider.notifier).updateCycleLengths(periodLength: 7);
        profile = container.read(profileProvider)!;
        history = container.read(periodHistoryProvider);
        active = history.first;
        expect(active.bleedDurationDays, 3);
        expect(
          CycleEngine.calculateForDate(profile, day4, periodHistory: history)?.phase,
          CyclePhase.follicular,
        );
      });
    });

    test('ended later supports explicit Day 7 stop and Day 6 active flow auto-extend', () async {
      await _runOfflineHttp(() async {
        final today = _calDay(DateTime.now());
        final prevStart = _calDay(today, -40);
        final day1 = _calDay(today, -6);
        final day6 = _calDay(day1, 5);
        final day7 = _calDay(day1, 6);
        await StorageService.saveProfile(
          _profile(createdAt: _calDay(today, -60)),
        );

        final container = await _createReadyContainer();
        addTearDown(container.dispose);

        await container.read(periodHistoryProvider.notifier).addPeriodStart(prevStart);
        await container.read(periodHistoryProvider.notifier).recordPeriodStop(_calDay(prevStart, 6));
        expect(container.read(periodHistoryProvider).first.bleedDurationDays, 7);

        await container.read(periodHistoryProvider.notifier).addPeriodStart(day1);
        await container.read(logEntriesProvider.notifier).addEntry(
              _log(id: 'd6-flow', date: day6, flow: FlowLevel.light),
            );

        final active = container
            .read(periodHistoryProvider)
            .firstWhere((e) => e.startDate.toCalendarDate() == day1);
        expect(active.bleedDurationDays, 6);
        expect(active.endDate, isNull);

        final profile = container.read(profileProvider)!;
        final history = container.read(periodHistoryProvider);
        expect(
          CycleEngine.calculateForDate(profile, day6, periodHistory: history)?.phase,
          CyclePhase.menstrual,
        );
        expect(
          CycleEngine.calculateForDate(profile, day7, periodHistory: history)?.phase,
          CyclePhase.follicular,
        );
      });
    });

    test(
      'stop corrected earlier (Day 5 -> Day 3 with stale Day 4 flow) survives Day 6 mood log',
      () async {
        await _runOfflineHttp(() async {
          final today = _calDay(DateTime.now());
          final day1 = _calDay(today, -6);
          final day2 = _calDay(day1, 1);
          final day3 = _calDay(day1, 2);
          final day4 = _calDay(day1, 3);
          final day5 = _calDay(day1, 4);
          final day6 = _calDay(day1, 5);
          await StorageService.saveProfile(
            _profile(createdAt: _calDay(today, -60)),
          );

          final container = await _createReadyContainer();
          addTearDown(container.dispose);

          await container.read(periodHistoryProvider.notifier).addPeriodStart(day1);
          await container.read(logEntriesProvider.notifier).addEntry(
                _log(id: 'd4', date: day4, flow: FlowLevel.light),
              );
          await container.read(periodHistoryProvider.notifier).recordPeriodStop(day5);
          expect(container.read(periodHistoryProvider).first.endDate?.toCalendarDate(), day5);

          // User corrects stop earlier to Day 3 while Day 4 flow row remains in history.
          await container.read(periodHistoryProvider.notifier).recordPeriodStop(day3);
          var active = container.read(periodHistoryProvider).first;
          expect(active.endDate?.toCalendarDate(), day3);
          expect(active.bleedDurationDays, 3);
          expect(active.isUserSpecifiedDuration, isTrue);

          // Non-flow mood check-in on Day 6 MUST NOT let stale Day 4 flow wipe endDate=Day 3.
          await container.read(logEntriesProvider.notifier).addEntry(
                _log(id: 'd6-mood', date: day6, mood: MoodLevel.good),
              );
          active = container.read(periodHistoryProvider).first;
          expect(active.endDate?.toCalendarDate(), day3);
          expect(active.bleedDurationDays, 3);
          expect(active.isUserSpecifiedDuration, isTrue);

          // Logging heavy flow on Day 2 (<= endDate) also preserves endDate=Day 3.
          await container.read(logEntriesProvider.notifier).addEntry(
                _log(id: 'd2-flow', date: day2, flow: FlowLevel.heavy),
              );
          active = container.read(periodHistoryProvider).first;
          expect(active.endDate?.toCalendarDate(), day3);
          expect(active.bleedDurationDays, 3);

          // Correct stop later to Day 6, then clearPeriodStop.
          await container.read(periodHistoryProvider.notifier).recordPeriodStop(day6);
          active = container.read(periodHistoryProvider).first;
          expect(active.endDate?.toCalendarDate(), day6);
          expect(active.bleedDurationDays, 6);

          await container.read(periodHistoryProvider.notifier).clearPeriodStop(day6);
          active = container.read(periodHistoryProvider).first;
          expect(active.endDate, isNull);
          expect(active.isUserSpecifiedDuration, isFalse);
        });
      },
    );

    test(
      '4-day reopening: Day 4 active flow reopens to 4d, Day 5 mood preserves 4d, Day 5 flow advances to 5d, Day 5 gap does not reopen',
      () async {
        await _runOfflineHttp(() async {
          final today = _calDay(DateTime.now());
          final day1 = _calDay(today, -8);
          final day3 = _calDay(day1, 2);
          final day4 = _calDay(day1, 3);
          final day5 = _calDay(day1, 4);
          final day6 = _calDay(day1, 5);
          final day8 = _calDay(day1, 7);
          await StorageService.saveProfile(
            _profile(createdAt: _calDay(today, -60)),
          );

          final container = await _createReadyContainer();
          addTearDown(container.dispose);

          await container.read(periodHistoryProvider.notifier).addPeriodStart(day1);
          await container.read(periodHistoryProvider.notifier).recordPeriodStop(day3);

          // Flow resumed 1 day after Day 3 stop -> reopens to 4 days.
          await container.read(logEntriesProvider.notifier).addEntry(
                _log(id: 'resume-d4', date: day4, flow: FlowLevel.light),
              );
          var active = container.read(periodHistoryProvider).first;
          expect(active.endDate, isNull);
          expect(active.bleedDurationDays, 4);
          expect(active.isUserSpecifiedDuration, isTrue);

          // Subsequent non-flow mood check-in on Day 6 MUST preserve 4d (not revert to baseline 5).
          await container.read(logEntriesProvider.notifier).addEntry(
                _log(id: 'mood-d6', date: day6, mood: MoodLevel.meh),
              );
          active = container.read(periodHistoryProvider).first;
          expect(active.bleedDurationDays, 4);
          expect(
            CycleEngine.calculateForDate(
              container.read(profileProvider)!,
              day5,
              periodHistory: container.read(periodHistoryProvider),
            )?.phase,
            CyclePhase.follicular,
          );

          // Active flow on Day 5 advances bleedDurationDays to 5.
          await container.read(logEntriesProvider.notifier).addEntry(
                _log(id: 'resume-d5', date: day5, flow: FlowLevel.medium),
              );
          active = container.read(periodHistoryProvider).first;
          expect(active.bleedDurationDays, 5);

          // Stop on Day 3 again, then log active flow on Day 8 (5 days after stop -> outside 4-day window).
          await container.read(periodHistoryProvider.notifier).recordPeriodStop(day3);
          await container.read(logEntriesProvider.notifier).addEntry(
                _log(id: 'late-d8', date: day8, flow: FlowLevel.medium),
              );
          active = container.read(periodHistoryProvider).first;
          expect(active.endDate?.toCalendarDate(), day3);
          expect(active.bleedDurationDays, 3);
        });
      },
    );

    test('spotting after endDate and on Day 14 NEVER reopens period or extends menstrual phase', () async {
      await _runOfflineHttp(() async {
        final today = _calDay(DateTime.now());
        final oldStart = _calDay(today, -35);
        final oldEnd = _calDay(oldStart, 2);
        final curStart = _calDay(today, -14);
        final day14 = _calDay(curStart, 13);
        await StorageService.saveProfile(
          _profile(createdAt: _calDay(today, -60)),
        );

        final container = await _createReadyContainer();
        addTearDown(container.dispose);

        await container.read(periodHistoryProvider.notifier).addPeriodStart(oldStart);
        await container.read(periodHistoryProvider.notifier).recordPeriodStop(oldEnd);

        // Even flow inside <=4 days of a CLOSED historical cycle never reopens it.
        await container.read(periodHistoryProvider.notifier).addPeriodStart(curStart);
        await container.read(logEntriesProvider.notifier).addEntry(
              _log(id: 'hist-spot', date: _calDay(oldEnd, 1), flow: FlowLevel.light),
            );

        final oldRecord = container
            .read(periodHistoryProvider)
            .firstWhere((e) => e.startDate.toCalendarDate() == oldStart);
        expect(oldRecord.endDate?.toCalendarDate(), oldEnd);
        expect(oldRecord.bleedDurationDays, 3);

        // Active cycle stopped on Day 4, then spotting 1 day after stop does NOT reopen.
        final curEnd = _calDay(curStart, 3);
        await container.read(periodHistoryProvider.notifier).recordPeriodStop(curEnd);
        await container.read(logEntriesProvider.notifier).addEntry(
              _log(id: 'cur-spot-after', date: _calDay(curEnd, 1), flow: FlowLevel.spotting),
            );
        var curRecord = container
            .read(periodHistoryProvider)
            .firstWhere((e) => e.startDate.toCalendarDate() == curStart);
        expect(curRecord.endDate?.toCalendarDate(), curEnd);
        expect(curRecord.bleedDurationDays, 4);

        // Unstopped cycle with spotting on Day 14 stays non-menstrual.
        await container.read(periodHistoryProvider.notifier).clearPeriodStop(curEnd);
        await container.read(logEntriesProvider.notifier).addEntry(
              _log(id: 'ovul-spot', date: day14, flow: FlowLevel.spotting),
            );
        curRecord = container
            .read(periodHistoryProvider)
            .firstWhere((e) => e.startDate.toCalendarDate() == curStart);
        expect(curRecord.bleedDurationDays ?? 5, lessThanOrEqualTo(5));
        expect(
          CycleEngine.calculateForDate(
            container.read(profileProvider)!,
            day14,
            periodHistory: container.read(periodHistoryProvider),
          )?.phase,
          CyclePhase.ovulatory,
        );
      });
    });

    test(
      'CycleEngine.inspectStartCandidate catches overlaps, <14d earlier, and <14d later symmetrically while preserving user-confirmed short cycles',
      () async {
        await _runOfflineHttp(() async {
          final today = _calDay(DateTime.now());
          final p1Start = _calDay(today, -30);
          final p1End = _calDay(p1Start, 5); // 6-day recorded bleed
          final p2Start = _calDay(today, -10);

          final history = [
            PeriodEntry(
              id: 'p1',
              startDate: p1Start,
              endDate: p1End,
              bleedDurationDays: 6,
            ),
            PeriodEntry(id: 'p2', startDate: p2Start),
          ];

          // Overlap with recorded p1 span [p1Start..p1End].
          final overlap = CycleEngine.inspectStartCandidate(_calDay(p1Start, 3), history);
          expect(overlap.hasConflict, isTrue);
          expect(overlap.overlappingPeriod?.id, 'p1');

          // 5 days AFTER p2Start (<14d earlier start).
          final afterP2 = CycleEngine.inspectStartCandidate(_calDay(p2Start, 5), history);
          expect(afterP2.hasConflict, isTrue);
          expect(afterP2.nearbyEarlierPeriod?.id, 'p2');

          // 6 days BEFORE p2Start (<14d later start).
          final beforeP2 = CycleEngine.inspectStartCandidate(_calDay(p2Start, -6), history);
          expect(beforeP2.hasConflict, isTrue);
          expect(beforeP2.nearbyLaterPeriod?.id, 'p2');

          // >= 14 days away cleanly passes conflict check.
          final clearDay = CycleEngine.inspectStartCandidate(_calDay(today, 5), history);
          expect(clearDay.hasConflict, isFalse);

          // Direct short cycle (10d) confirmed by user is preserved & surfaced in analyzeGaps.
          final profile = _profile(
            lastPeriodStart: p2Start,
            createdAt: _calDay(today, -60),
          );
          final shortConfirmedHistory = [
            PeriodEntry(id: 's1', startDate: _calDay(p2Start, -10)),
            PeriodEntry(id: 's2', startDate: p2Start, actualCycleLength: 10),
          ];
          final gaps = CycleEngine.analyzeGaps(profile, shortConfirmedHistory);
          expect(gaps.lastCycleGap, 10);
          expect(gaps.regularity, CycleRegularity.early);
          expect(gaps.biologicalSummary, contains('10 days'));
        });
      },
    );

    test(
      'historical out-of-order insert, DST-safe time normalization, editPeriodEntry, and updatePeriodStart matching non-first cycle',
      () async {
        await _runOfflineHttp(() async {
          final today = _calDay(DateTime.now());
          final c2Noon = DateTime(today.year, today.month, today.day - 29, 23, 15);
          final c1Early = DateTime(today.year, today.month, today.day - 58, 1, 5);
          final c3Anchor = _calDay(today, -1);

          await StorageService.saveProfile(
            _profile(createdAt: _calDay(today, -90)),
          );

          final container = await _createReadyContainer();
          addTearDown(container.dispose);

          final notifier = container.read(periodHistoryProvider.notifier);
          await notifier.addPeriodStart(c2Noon);
          await notifier.addPeriodStart(c3Anchor);
          // Out-of-order historical insert before c2Noon.
          await notifier.addPeriodStart(c1Early);

          var history = container.read(periodHistoryProvider);
          expect(history.length, 3);
          expect(history.map((e) => e.actualCycleLength).toList(), [null, 28, 29]);

          // Update old c1 cycle via updatePeriodStart without passing oldDate (was broken when only checking .first!).
          final c1Shifted = _calDay(c1Early, 3);
          await notifier.updatePeriodStart(c1Shifted);
          history = container.read(periodHistoryProvider);
          expect(history.length, 3);
          expect(history.last.startDate.toCalendarDate(), c1Shifted);
          expect(history.last.actualCycleLength, 26); // c2 - c1Shifted = 26d
          expect(history[1].actualCycleLength, 28); // c3Anchor - c2 still untouched!

          // Explicit editPeriodEntry preserves sibling records and updates SQLite.
          await notifier.editPeriodEntry(history.last.id, _calDay(c1Early, 1));
          final persisted = await StorageService.getPeriodHistory();
          expect(persisted.length, 3);
          expect(persisted[0].startDate.toCalendarDate(), c3Anchor);
        });
      },
    );

    test(
      'missing daily logs: Start+End recordPeriodStop calibrates averagePeriodLength (both non-default and default 5d) and clears isPeriodLengthUnknown without any LogEntry',
      () async {
        await _runOfflineHttp(() async {
          final today = _calDay(DateTime.now());
          await StorageService.saveProfile(
            _profile(createdAt: _calDay(today, -120)),
          );
          await _setUnknownFlags(periodUnknown: true);

          final container = await _createReadyContainer();
          addTearDown(container.dispose);
          expect(container.read(isPeriodLengthUnknownProvider), isTrue);

          final p1Start = _calDay(today, -75);
          final p2Start = _calDay(today, -45);
          final activeStart = _calDay(today, -15);
          await container.read(periodHistoryProvider.notifier).addPeriodStart(p1Start);
          await container.read(periodHistoryProvider.notifier).recordPeriodStop(_calDay(p1Start, 2)); // 3d
          await container.read(periodHistoryProvider.notifier).addPeriodStart(p2Start);
          await container.read(periodHistoryProvider.notifier).recordPeriodStop(_calDay(p2Start, 3)); // 4d

          // No manual mood-check workaround: recordPeriodStop alone triggers calibration & provider update.
          expect(StorageService.isPeriodLengthUnknown(), isFalse);
          expect(container.read(isPeriodLengthUnknownProvider), isFalse);
          expect(container.read(profileProvider)?.averagePeriodLength, 4); // round((3+4)/2)

          // Add active cycle starting today-15 with 6 days of flow logs: should average [3, 4, 6] => 4 without double-counting p1/p2.
          await container.read(periodHistoryProvider.notifier).addPeriodStart(activeStart);
          for (var i = 0; i < 6; i++) {
            await container.read(logEntriesProvider.notifier).addEntry(
                  _log(id: 'f-$i', date: _calDay(activeStart, i), flow: FlowLevel.medium),
                );
          }
          expect(container.read(profileProvider)?.averagePeriodLength, 4);
        });
      },
    );

    test(
      'default 5-day completed cycles calibrate isPeriodLengthUnknownProvider to false even when averagePeriodLength stays 5',
      () async {
        await _runOfflineHttp(() async {
          final today = _calDay(DateTime.now());
          await StorageService.saveProfile(
            _profile(averagePeriodLength: 5, createdAt: _calDay(today, -120)),
          );
          await _setUnknownFlags(periodUnknown: true);

          final container = await _createReadyContainer();
          addTearDown(container.dispose);
          expect(container.read(isPeriodLengthUnknownProvider), isTrue);

          final c1 = _calDay(today, -70);
          final c2 = _calDay(today, -40);
          await container.read(periodHistoryProvider.notifier).addPeriodStart(c1);
          await container.read(periodHistoryProvider.notifier).recordPeriodStop(_calDay(c1, 4)); // 5d
          await container.read(periodHistoryProvider.notifier).addPeriodStart(c2);
          await container.read(periodHistoryProvider.notifier).recordPeriodStop(_calDay(c2, 4)); // 5d

          expect(StorageService.isPeriodLengthUnknown(), isFalse);
          expect(container.read(isPeriodLengthUnknownProvider), isFalse);
          expect(container.read(profileProvider)?.averagePeriodLength, 5);
        });
      },
    );

    test(
      'uncertain baseline (isCycleLengthUnknown=true) suppresses predictions/overdue/notifications and calibrates 21-45d & 28d cycles',
      () async {
        await _runOfflineHttp(() async {
          final today = _calDay(DateTime.now());
          final p1 = _calDay(today, -125);
          final p2 = _calDay(today, -85); // 40d gap
          final p3 = _calDay(today, -45); // 40d gap
          final p4 = _calDay(today, -5); // 40d gap
          final profile = _profile(
            averagePeriodLength: 3,
            lastPeriodStart: p4,
            createdAt: _calDay(today, -130),
          );
          final history = [
            PeriodEntry(id: '1', startDate: p1),
            PeriodEntry(id: '2', startDate: p2, actualCycleLength: 40),
            PeriodEntry(id: '3', startDate: p3, actualCycleLength: 40),
            PeriodEntry(
              id: '4',
              startDate: p4,
              endDate: _calDay(p4, 2),
              bleedDurationDays: 3,
              isUserSpecifiedDuration: true,
              actualCycleLength: 40,
            ),
          ];

          final unknownState = CycleEngine.calculate(
            profile,
            periodHistory: history,
            isCycleLengthUnknown: true,
          );
          expect(unknownState.dayOfCycle, 6);
          expect(unknownState.nextPeriodDate, isNull);
          expect(unknownState.isPeriodOverdue, isFalse);
          expect(unknownState.isPeriodSoon, isFalse);

          final unknownGaps = CycleEngine.analyzeGaps(
            profile,
            history,
            isCycleLengthUnknown: true,
          );
          expect(unknownGaps.regularity, CycleRegularity.normal);
          expect(unknownGaps.hasAbnormality, isFalse);
          expect(unknownGaps.deviationFromBaseline, isNull);
          expect(unknownGaps.biologicalSummary.toLowerCase(), contains('calibrating'));
          expect(unknownGaps.clinicalGuidanceDirective.toLowerCase(), contains('calibrating'));
          expect(unknownGaps.clinicalGuidanceDirective.toLowerCase(), isNot(contains('delayed by')));

          // Notifications suppressed while cycle length unknown.
          expect(
            NotificationService.planCycleNotifications(
              unknownState,
              now: today,
              isCycleLengthUnknown: true,
              periodSoonEnabled: true,
              phaseChangeEnabled: true,
              pmsEnabled: true,
            ),
            isEmpty,
          );

          // Notifications when known MUST resolve real phase windows using actual cycle length & period length.
          final knownState = CycleEngine.calculate(
            profile.copyWith(averageCycleLength: 40, averagePeriodLength: 5),
            periodHistory: history,
            isCycleLengthUnknown: false,
          );
          final plans = NotificationService.planCycleNotifications(
            knownState,
            now: today,
            isCycleLengthUnknown: false,
            periodSoonEnabled: true,
            phaseChangeEnabled: true,
            pmsEnabled: true,
            periodLength: 3,
          );
          final ovuPlan = plans.where((p) => p.title.contains('Peak energy')).firstOrNull;
          final expectedOvuStartDay = PhaseConstants.phaseRanges(40, periodLength: 3)[CyclePhase.ovulatory]!.$1;
          expect(ovuPlan, isNotNull);
          expect(ovuPlan!.scheduledDate.toCalendarDate(), _calDay(p4, expectedOvuStartDay - 1));

          // Verify longer periodLength shifts ovulatory notification on shorter 21d cycle.
          final shortAnchor = _calDay(today, -1);
          final shortProfile = _profile(averageCycleLength: 21, averagePeriodLength: 8, lastPeriodStart: shortAnchor, createdAt: _calDay(today, -60));
          final shortState = CycleEngine.calculate(shortProfile, isCycleLengthUnknown: false);
          final shortPlans3 = NotificationService.planCycleNotifications(
            shortState,
            now: today,
            isCycleLengthUnknown: false,
            periodSoonEnabled: false,
            phaseChangeEnabled: true,
            pmsEnabled: false,
            periodLength: 3,
          );
          final shortPlans8 = NotificationService.planCycleNotifications(
            shortState,
            now: today,
            isCycleLengthUnknown: false,
            periodSoonEnabled: false,
            phaseChangeEnabled: true,
            pmsEnabled: false,
            periodLength: 8,
          );
          expect(
            shortPlans8.first.scheduledDate.isAfter(shortPlans3.first.scheduledDate),
            isTrue,
          );

          // CycleRefinementService calibrates 40-day cycles (in 21..45 range) and marks calibrated even for 28d!
          await StorageService.saveProfile(profile);
          await _setUnknownFlags(cycleUnknown: true);
          int? updatedCycle;
          final note40 = await CycleRefinementService.checkAndRefine(
            profile: profile,
            allEntries: [
              _log(id: 'l1', date: p1, periodStarted: true),
              _log(id: 'l2', date: p2, periodStarted: true),
              _log(id: 'l3', date: p3, periodStarted: true),
              _log(id: 'l4', date: p4, periodStarted: true),
            ],
            onUpdateCycle: (v) async => updatedCycle = v,
            onUpdatePeriod: (_) async {},
          );
          expect(updatedCycle, 40);
          expect(note40, isNull);
          expect(StorageService.isCycleLengthUnknown(), isFalse);
        });
      },
    );

    test(
      'CycleRefinementService clears isCycleLengthUnknown when 3 physiological cycles confirm placeholder 28d baseline',
      () async {
        await _runOfflineHttp(() async {
          final today = _calDay(DateTime.now());
          final profile = _profile(
            lastPeriodStart: _calDay(today, -5),
            createdAt: _calDay(today, -120),
          );
          await StorageService.saveProfile(profile);
          await _setUnknownFlags(cycleUnknown: true);

          final note28 = await CycleRefinementService.checkAndRefine(
            profile: profile,
            allEntries: [
              _log(id: 'd1', date: _calDay(today, -89), periodStarted: true),
              _log(id: 'd2', date: _calDay(today, -61), periodStarted: true),
              _log(id: 'd3', date: _calDay(today, -33), periodStarted: true),
              _log(id: 'd4', date: _calDay(today, -5), periodStarted: true),
            ],
            onUpdateCycle: (_) async {},
            onUpdatePeriod: (_) async {},
          );
          expect(note28, isNull);
          expect(StorageService.isCycleLengthUnknown(), isFalse);
        });
      },
    );

    test('LogEntry.fromMap safely guards out-of-range enum indices and numeric energyLevel', () {
      final entry = LogEntry.fromMap({
        'id': 'corrupt-1',
        'date': DateTime(2026, 5, 10).toIso8601String(),
        'mood': 99,
        'energyLevel': 4.0,
        'flow': -2,
        'cramps': 42,
        'sleepQuality': 18,
        'symptoms': 'Bloating,Tired',
        'periodStarted': 1,
      });

      expect(entry.mood, isNull);
      expect(entry.energyLevel, 4);
      expect(entry.flow, isNull);
      expect(entry.cramps, isNull);
      expect(entry.sleepQuality, isNull);
      expect(entry.symptoms, ['Bloating', 'Fatigue']);
      expect(entry.periodStarted, isTrue);
    });

    test('PeriodHistoryNotifier.refresh syncs stale profile.lastPeriodStart with SQLite history', () async {
      await _runOfflineHttp(() async {
        final today = _calDay(DateTime.now());
        final staleDate = _calDay(today, -20);
        final restoredDate = _calDay(today, -3);
        await StorageService.saveProfile(
          _profile(
            lastPeriodStart: staleDate,
            createdAt: _calDay(today, -60),
          ),
        );

        final container = await _createReadyContainer();
        addTearDown(container.dispose);

        await StorageService.savePeriodEntry(
          PeriodEntry(id: 'restored-1', startDate: restoredDate, source: 'cloud'),
          markStart: true,
        );
        await container.read(periodHistoryProvider.notifier).refresh();

        expect(
          container.read(profileProvider)?.lastPeriodStart?.toCalendarDate(),
          restoredDate,
        );
        expect(container.read(hasCycleAnchorProvider), isTrue);
      });
    });
  });

  group('Cross-Screen Convergence Tests (Shared ProviderContainer)', () {
    testWidgets(
      'CalendarScreen -> LogScreen -> CalendarScreen Stop -> LunaAiOrchestrator 4d Reopen -> SettingsScreen -> Spotting -> InsightsScreen converge',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(430, 932));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await _runOfflineHttp(() async {
          final today = _calDay(DateTime.now());
          final day1 = _calDay(today, -5);
          final day2 = _calDay(day1, 1);
          final day3 = _calDay(day1, 2);
          final day4 = _calDay(day1, 3);
          final day6 = today;

          await tester.runAsync(() async {
            await StorageService.saveProfile(
              _profile(name: 'Maya', createdAt: _calDay(today, -60)),
            );
          });

          final container = await tester.runAsync(_createReadyContainer);
          addTearDown(container!.dispose);

          // 1. CalendarScreen: Mark period start on Day 1.
          await _pumpSharedScreen(tester, container, const CalendarScreen(), tag: 'cal-1');
          await _selectCalendarDay(tester, day1);
          final startBtn = find.text('Record period start').evaluate().isNotEmpty
              ? find.text('Record period start')
              : find.text('My period started today');
          await _tapVisible(tester, startBtn.first);
          await _drainUiAsync(
            tester,
            until: () => container.read(periodHistoryProvider).isNotEmpty,
          );

          expect(container.read(periodHistoryProvider).length, 1);
          expect(container.read(periodHistoryProvider).first.startDate.toCalendarDate(), day1);
          final storedAfterStart = await tester.runAsync(StorageService.getPeriodHistory);
          expect(storedAfterStart!.first.startDate.toCalendarDate(), day1);
          expect(find.textContaining('Started on'), findsOneWidget);

          // 2. LogScreen: Log Medium flow + Good mood on Day 2.
          await _pumpSharedScreen(tester, container, LogScreen(initialDate: day2), tag: 'log-d2');
          await _tapVisible(tester, find.text('Medium'));
          await _tapVisible(tester, find.text(MoodLevel.good.emoji));

          final saveBtn = find.textContaining('Save log');
          await _tapVisible(tester, saveBtn);
          await _drainUiAsync(tester);
          await tester.pump(const Duration(milliseconds: 1500));
          await _drainUiAsync(tester);

          final savedDay2 = await tester.runAsync(() => StorageService.getLogForDate(day2));
          expect(savedDay2?.flow, FlowLevel.medium);
          expect(savedDay2?.mood, MoodLevel.good);
          expect(container.read(periodHistoryProvider).length, 1);

          // 3. CalendarScreen: End period on Day 3.
          await _pumpSharedScreen(tester, container, const CalendarScreen(), tag: 'cal-stop');
          await _selectCalendarDay(tester, day3);
          await _tapVisible(tester, find.text('Ended on this day'));
          await tester.pumpAndSettle();
          await _tapVisible(tester, find.text('Confirm end'));
          await _drainUiAsync(
            tester,
            until: () => container.read(periodHistoryProvider).first.endDate != null,
          );
          await tester.pumpAndSettle();

          var active = container.read(periodHistoryProvider).first;
          expect(active.endDate?.toCalendarDate(), day3);
          expect(active.bleedDurationDays, 3);
          expect(active.isUserSpecifiedDuration, isTrue);

          // 4. LunaAiOrchestrator (same container!): Log light flow on Day 4 -> 4-day reopen.
          await tester.runAsync(() async {
            final orchestrator = LunaAiOrchestrator();
            final executor = ProviderContainerLunaActionExecutor(container);
            final plan = await orchestrator.planTurn(
              userText: 'I had light flow today',
              executor: executor,
              referenceDate: day4,
            );
            final report = await orchestrator.executePlan(plan: plan, executor: executor);
            if (report.items.any((i) => i.executionStatus == AiExecutionStatus.pendingConfirmation)) {
              final pending = report.items
                  .where((i) => i.executionStatus == AiExecutionStatus.pendingConfirmation)
                  .toList();
              await orchestrator.resolvePendingItems(
                pendingItems: pending,
                userReply: 'yes log light flow',
                executor: executor,
              );
            }
          });
          await tester.pump();

          active = container.read(periodHistoryProvider).first;
          final savedDay4 = await tester.runAsync(() => StorageService.getLogForDate(day4));
          expect(savedDay4?.flow, FlowLevel.light);
          expect(active.endDate, isNull);
          expect(active.bleedDurationDays, 4);

          // 5. SettingsScreen: Update cycle length to 32.
          await _pumpSharedScreen(tester, container, const SettingsScreen(), tag: 'settings-len');
          await tester.scrollUntilVisible(
            find.text('Update cycle length'),
            250,
            scrollable: find.byType(Scrollable).first,
          );
          await _tapVisible(tester, find.text('Update cycle length'));
          await tester.pumpAndSettle();
          final plusBtn = find.byIcon(Icons.add).last;
          for (var i = 0; i < 4; i++) {
            await tester.tap(plusBtn);
            await tester.pump(const Duration(milliseconds: 40));
          }
          await tester.tap(find.text('Save').last);
          await tester.pump();
          await _drainUiAsync(
            tester,
            until: () => container.read(profileProvider)?.averageCycleLength == 32,
          );
          await tester.pumpAndSettle();

          expect(container.read(profileProvider)?.averageCycleLength, 32);
          expect(container.read(cycleStateProvider)?.daysUntilNextPeriod, 27);
          expect(StorageService.getProfile()?.averageCycleLength, 32);

          // 6. LogScreen: Log Spotting on Day 6 (outside 4-day window) -> does NOT trigger Extended bleed.
          await _pumpSharedScreen(tester, container, LogScreen(initialDate: day6), tag: 'log-d6');
          await _tapVisible(tester, find.text('Add sleep, spotting, cramps & notes (optional)'));
          await tester.pumpAndSettle();
          await _tapVisible(tester, find.text('Spotting'));
          await _tapVisible(tester, find.text('Done'));
          await tester.pumpAndSettle();
          await _tapVisible(tester, find.textContaining('Save today'));
          await _drainUiAsync(tester);
          await tester.pump(const Duration(milliseconds: 1500));
          await _drainUiAsync(tester);

          active = container.read(periodHistoryProvider).first;
          expect(active.bleedDurationDays, 4);

          // 7. Verify CalendarScreen & InsightsScreen converge cleanly on final state.
          await _pumpSharedScreen(tester, container, const CalendarScreen(), tag: 'cal-final');
          await _selectCalendarDay(tester, day6);
          expect(find.text('32-day rhythm · Predictions synced'), findsOneWidget);
          expect(find.textContaining('Extended bleed'), findsNothing);
          expect(find.textContaining('Spotting'), findsOneWidget);

          await _pumpSharedScreen(tester, container, const InsightsScreen(), tag: 'insights-final');
          expect(find.textContaining('Follicular Phase · Day 6 of 32'), findsOneWidget);
          expect(find.text('Day 6 of 32'), findsOneWidget);
          expect(find.text('32 days'), findsOneWidget);
        });
      },
    );

    testWidgets(
      'CalendarScreen overlap cancel & bidirectional 14-day Move Start converge with LogScreen & InsightsScreen',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(430, 932));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await _runOfflineHttp(() async {
          final today = _calDay(DateTime.now());
          final existingStart = _calDay(today, -3);
          final existingDay2 = _calDay(existingStart, 1);
          final existingEnd = _calDay(existingStart, 2);
          final movedEarlier = _calDay(existingStart, -5);

          await tester.runAsync(() async {
            await StorageService.saveProfile(
              _profile(name: 'Maya', createdAt: _calDay(today, -60)),
            );
          });

          final container = await tester.runAsync(_createReadyContainer);
          addTearDown(container!.dispose);

          await tester.runAsync(() async {
            await container.read(periodHistoryProvider.notifier).addPeriodStart(existingStart);
            await container.read(periodHistoryProvider.notifier).recordPeriodStop(existingEnd);
          });

          // 1. Inside existing [start..end] span: Calendar suppresses routine start; LogScreen Period dates -> overlap dialog; Cancel preserves state.
          await _pumpSharedScreen(tester, container, const CalendarScreen(), tag: 'cal-overlap');
          await _selectCalendarDay(tester, existingDay2);
          expect(find.text('Period day 2'), findsOneWidget);
          expect(find.text('Record period start'), findsNothing);

          await _pumpSharedScreen(tester, container, LogScreen(initialDate: existingDay2), tag: 'log-overlap-cancel');
          await _tapVisible(tester, find.text('Period dates'));
          await tester.pumpAndSettle();
          await _tapVisible(tester, find.text('Record period start'));
          await tester.pumpAndSettle();
          expect(find.text('Overlaps recorded period'), findsOneWidget);
          await tester.tap(find.text('Cancel'));
          await tester.pumpAndSettle();

          expect(container.read(periodHistoryProvider).length, 1);
          expect(container.read(periodHistoryProvider).first.startDate.toCalendarDate(), existingStart);

          // 2. Tapping 5 days BEFORE existingStart triggers bidirectional guard -> "Move start here".
          await _pumpSharedScreen(tester, container, const CalendarScreen(), tag: 'cal-move-earlier');
          await _selectCalendarDay(tester, movedEarlier);
          await _tapVisible(tester, find.text('Record period start'));
          await tester.pumpAndSettle();
          expect(find.text('Move existing start or add new?'), findsOneWidget);
          await tester.tap(find.text('Move start here'));
          await tester.pump();
          await _drainUiAsync(
            tester,
            until: () => container.read(periodHistoryProvider).first.startDate.toCalendarDate() == movedEarlier,
          );
          await tester.pumpAndSettle();

          final history = container.read(periodHistoryProvider);
          expect(history.length, 1);
          expect(history.first.startDate.toCalendarDate(), movedEarlier);
          expect(container.read(profileProvider)?.lastPeriodStart?.toCalendarDate(), movedEarlier);

          // 3. LogScreen & InsightsScreen immediately agree on movedEarlier.
          await _pumpSharedScreen(
            tester,
            container,
            LogScreen(initialDate: movedEarlier),
            tag: 'log-moved',
          );
          expect(find.textContaining('Started on'), findsOneWidget);

          await _pumpSharedScreen(tester, container, const InsightsScreen(), tag: 'insights-moved');
          expect(find.textContaining('Follicular Phase · Day 9 of 28'), findsOneWidget);
          expect(find.text('Day 9 of 28'), findsOneWidget);
        });
      },
    );

    testWidgets(
      'LogScreen unmarks bare CalendarScreen start without LogEntry row across InsightsScreen & CalendarScreen',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(430, 932));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await _runOfflineHttp(() async {
          final today = _calDay(DateTime.now());
          await tester.runAsync(() async {
            await StorageService.saveProfile(
              _profile(name: 'Maya', createdAt: _calDay(today, -30)),
            );
          });

          final container = await tester.runAsync(_createReadyContainer);
          addTearDown(container!.dispose);

          // Add period start (creates only a bare periodStarted=true anchor without biomarkers).
          await tester.runAsync(() async {
            await container.read(periodHistoryProvider.notifier).addPeriodStart(today);
          });
          final initialLog = await tester.runAsync(() => StorageService.getLogForDate(today));
          expect(initialLog?.periodStarted, isTrue);
          expect(initialLog?.hasBiomarkerData, isFalse);

          await _pumpSharedScreen(
            tester,
            container,
            LogScreen(initialDate: today),
            tag: 'log-unmark',
          );
          await _tapVisible(tester, find.text('Undo'));

          final saveBtn = find.text('Save today 💜');
          expect(saveBtn, findsOneWidget);
          await _tapVisible(tester, saveBtn);
          await _drainUiAsync(tester);
          await tester.pump(const Duration(milliseconds: 1500));
          await _drainUiAsync(
            tester,
            until: () => container.read(periodHistoryProvider).isEmpty,
          );

          expect(container.read(periodHistoryProvider), isEmpty);
          final storedAfterUnmark = await tester.runAsync(StorageService.getPeriodHistory);
          expect(storedAfterUnmark, isEmpty);
          expect(container.read(profileProvider)?.lastPeriodStart, isNull);
          expect(container.read(hasCycleAnchorProvider), isFalse);

          await _pumpSharedScreen(tester, container, const CalendarScreen(), tag: 'cal-unmarked');
          expect(find.text('Cycle Blueprint · Tap date to log'), findsOneWidget);

          await _pumpSharedScreen(tester, container, const InsightsScreen(), tag: 'insights-unmarked');
          expect(find.textContaining('of 28'), findsNothing);

          // Also test when PeriodEntry exists WITHOUT any LogEntry row in log_entries (legacy/direct insert).
          await tester.runAsync(() async {
            await StorageService.savePeriodEntry(
              PeriodEntry(id: 'bare-only', startDate: today, source: 'calendar'),
            );
            await container.read(periodHistoryProvider.notifier).refresh();
          });
          expect(await tester.runAsync(() => StorageService.getLogForDate(today)), isNull);

          await _pumpSharedScreen(
            tester,
            container,
            LogScreen(initialDate: today),
            tag: 'log-unmark-no-row',
          );
          await _tapVisible(tester, find.text('Undo'));
          await _tapVisible(tester, find.text('Save today 💜'));
          await _drainUiAsync(tester);
          await tester.pump(const Duration(milliseconds: 1500));
          await _drainUiAsync(
            tester,
            until: () => container.read(periodHistoryProvider).isEmpty,
          );
          expect(container.read(periodHistoryProvider), isEmpty);
          expect(container.read(profileProvider)?.lastPeriodStart, isNull);
        });
      },
    );

    testWidgets(
      'Unknown baseline UI honesty across CalendarScreen Legend/Header and InsightsScreen Blueprint',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(430, 932));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await _runOfflineHttp(() async {
          final today = _calDay(DateTime.now());
          final start = _calDay(today, -3);
          await tester.runAsync(() async {
            await StorageService.saveProfile(
              _profile(
                name: 'Maya',
                lastPeriodStart: start,
                createdAt: _calDay(today, -10),
              ),
            );
            await _setUnknownFlags(cycleUnknown: true, periodUnknown: true);
          });

          final container = await tester.runAsync(_createReadyContainer);
          addTearDown(container!.dispose);

          await tester.runAsync(() async {
            await container.read(periodHistoryProvider.notifier).addPeriodStart(start);
          });

          await _pumpSharedScreen(tester, container, const CalendarScreen(), tag: 'cal-unknown');
          expect(find.text('Calibrating rhythm · Learning from your history'), findsOneWidget);
          expect(find.text('28-day rhythm · Predictions synced'), findsNothing);

          // Open Phase Legend sheet and verify calibrating copy instead of 28-day phase intervals.
          await tester.tap(find.byIcon(Icons.help_outline_rounded));
          await tester.pumpAndSettle();
          expect(find.textContaining('Calibrating rhythm'), findsWidgets);
          expect(find.textContaining('Days 14'), findsNothing);

          await _pumpSharedScreen(tester, container, const InsightsScreen(), tag: 'insights-unknown');
          expect(find.textContaining('of 28'), findsNothing);
          expect(find.text('Calibrating'), findsWidgets);
          expect(find.text('Observing flow'), findsOneWidget);
        });
      },
    );

    testWidgets(
      'LogScreen New cycle start on overlapping period closes prior bleed cleanly on save',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(430, 932));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await _runOfflineHttp(() async {
          final today = _calDay(DateTime.now());
          final p1Start = _calDay(today, -5);
          final p1End = _calDay(today, -1); // 5-day bleed
          final splitDate = _calDay(p1Start, 3); // Day 4 inside [p1Start..p1End]

          await tester.runAsync(() async {
            await StorageService.saveProfile(
              _profile(name: 'Maya', createdAt: _calDay(today, -40)),
            );
          });
          final container = await tester.runAsync(_createReadyContainer);
          addTearDown(container!.dispose);

          await tester.runAsync(() async {
            await container.read(periodHistoryProvider.notifier).addPeriodStart(p1Start);
            await container.read(periodHistoryProvider.notifier).recordPeriodStop(p1End);
          });

          await _pumpSharedScreen(
            tester,
            container,
            LogScreen(initialDate: splitDate),
            tag: 'log-overlap-split',
          );
          await _tapVisible(tester, find.text('Period dates'));
          await tester.pumpAndSettle();
          await _tapVisible(tester, find.text('Record period start'));
          await tester.pumpAndSettle();
          expect(find.text('Overlaps recorded period'), findsOneWidget);
          await tester.tap(find.text('New cycle start'));
          await tester.pumpAndSettle();

          // Toggling alone has NOT yet mutated SQLite prior period.
          expect(container.read(periodHistoryProvider).length, 1);
          expect(container.read(periodHistoryProvider).first.endDate?.toCalendarDate(), p1End);

          await _tapVisible(tester, find.text('Save log 💜'));
          await _drainUiAsync(tester);
          await tester.pump(const Duration(milliseconds: 1500));
          await _drainUiAsync(
            tester,
            until: () => container.read(periodHistoryProvider).length == 2,
          );

          final history = await tester.runAsync(StorageService.getPeriodHistory);
          expect(history!.length, 2);
          final older = history.firstWhere((e) => e.startDate.toCalendarDate() == p1Start);
          final newer = history.firstWhere((e) => e.startDate.toCalendarDate() == splitDate);
          expect(older.endDate?.toCalendarDate(), _calDay(splitDate, -1));
          expect(older.bleedDurationDays, 3);
          expect(newer.startDate.toCalendarDate(), splitDate);
        });
      },
    );

    testWidgets(
      'Day 14+ with isCycleLengthUnknown suppresses Ovulation/Luteal predictions across CycleEngine, Calendar, Log, and Insights',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(430, 932));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await _runOfflineHttp(() async {
          final today = _calDay(DateTime.now());
          final start = _calDay(today, -13); // Day 14 today (would hit Ovulation under fallback 28)

          await tester.runAsync(() async {
            await StorageService.saveProfile(
              _profile(
                name: 'Maya',
                lastPeriodStart: start,
                createdAt: _calDay(today, -30),
              ),
            );
            await _setUnknownFlags(cycleUnknown: true);
          });

          final container = await tester.runAsync(_createReadyContainer);
          addTearDown(container!.dispose);

          await tester.runAsync(() async {
            await container.read(periodHistoryProvider.notifier).addPeriodStart(start);
          });

          // Unit/Provider contract check on Day 14.
          final cycleState = container.read(cycleStateProvider)!;
          expect(cycleState.dayOfCycle, 14);
          expect(cycleState.isCycleLengthUnknown, isTrue);
          expect(cycleState.isPhaseCalibrating, isTrue);
          expect(cycleState.phase, isNot(CyclePhase.ovulatory));
          expect(cycleState.nextPeriodDate, isNull);
          expect(
            CycleEngine.phaseForDate(
              today,
              container.read(profileProvider)!,
              periodHistory: container.read(periodHistoryProvider),
              isCycleLengthUnknown: true,
            ),
            isNull,
          );

          // CalendarScreen Day 14 shows Calibrating (no Ovulation pill or LH guidance).
          await _pumpSharedScreen(tester, container, const CalendarScreen(), tag: 'cal-d14-unknown');
          expect(find.text('Calibrating · Day 14'), findsOneWidget);
          expect(find.textContaining('Ovulation'), findsNothing);

          // LogScreen Day 14 shows Day 14 · Calibrating (no Ovulation pill).
          await _pumpSharedScreen(tester, container, LogScreen(initialDate: today), tag: 'log-d14-unknown');
          expect(find.text('Day 14 · Calibrating'), findsOneWidget);
          expect(find.textContaining('Ovulation'), findsNothing);

          // InsightsScreen Day 14 shows Day 14 · Calibrating (no Ovulation / LH surge).
          await _pumpSharedScreen(tester, container, const InsightsScreen(), tag: 'insights-d14-unknown');
          expect(find.text('Day 14 · Calibrating'), findsOneWidget);
          expect(find.textContaining('Phase Science: Ovulation'), findsNothing);
          expect(find.textContaining('LH surge'), findsNothing);
          expect(
            find.textContaining('Luna is learning your rhythm before mapping phase durations'),
            findsOneWidget,
          );
          await tester.scrollUntilVisible(
            find.text('What Your Check-ins Show'),
            300,
            scrollable: find.byType(Scrollable).first,
          );
          expect(find.text('What Your Check-ins Show'), findsOneWidget);
        });
      },
    );
  });
}
