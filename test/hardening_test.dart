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
import 'package:luna_app/core/models/log_entry.dart';
import 'package:luna_app/core/models/period_entry.dart';
import 'package:luna_app/core/models/user_profile.dart';
import 'package:luna_app/core/providers/cycle_provider.dart';
import 'package:luna_app/core/services/cloud_ground_truth_service.dart';
import 'package:luna_app/core/services/cycle_engine.dart';
import 'package:luna_app/core/services/deepseek_service.dart';
import 'package:luna_app/core/services/notification_service.dart';
import 'package:luna_app/core/services/period_date_extractor.dart';
import 'package:luna_app/core/services/storage_service.dart';
import 'package:luna_app/features/calendar/calendar_screen.dart';
import 'package:luna_app/features/comfort/comfort_screen.dart';
import 'package:luna_app/features/home/home_screen.dart';
import 'package:luna_app/features/insights/insights_screen.dart';
import 'package:luna_app/features/log/log_screen.dart';
import 'package:luna_app/features/nutrition/cycle_nutrition_sheet.dart';
import 'package:luna_app/features/settings/settings_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Future<T> runIgnoringMissingFontErrors<T>(Future<T> Function() body) async {
  return await body();
}

void installOfflineGoogleFontsAssets() {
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
    final key = utf8.decode(message.buffer.asUint8List(
      message.offsetInBytes,
      message.lengthInBytes,
    ));
    if (key == 'AssetManifest.bin') {
      return encodedManifest;
    }
    if (key.startsWith('google_fonts/')) {
      return stubFontBytes;
    }
    return null;
  });
}

Widget wrapWithRouter(Widget home) {
  final router = GoRouter(
    routes: [
      GoRoute(path: '/', builder: (_, __) => home),
      GoRoute(path: '/home', builder: (_, __) => const Scaffold()),
      GoRoute(path: '/log', builder: (_, __) => const Scaffold()),
      GoRoute(path: '/insights', builder: (_, __) => const Scaffold()),
      GoRoute(path: '/knowledge', builder: (_, __) => const Scaffold()),
      GoRoute(path: '/luna', builder: (_, __) => const Scaffold()),
      GoRoute(path: '/calendar', builder: (_, __) => const Scaffold()),
      GoRoute(path: '/comfort', builder: (_, __) => const Scaffold()),
      GoRoute(path: '/settings', builder: (_, __) => const Scaffold()),
    ],
  );
  return ProviderScope(
    child: MaterialApp.router(routerConfig: router),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late Database db;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    GoogleFonts.config.allowRuntimeFetching = false;
    installOfflineGoogleFontsAssets();
  });

  setUp(() async {
    CloudGroundTruthService.resetQueueForTest();
    directory = await Directory.systemTemp.createTemp('luna-hardening-');
    await databaseFactory.setDatabasesPath(directory.path);
    SharedPreferences.setMockInitialValues({});
    await StorageService.init();
    db = await databaseFactory.openDatabase('${directory.path}/luna.db');
  });

  tearDown(() async {
    await db.close();
    await directory.delete(recursive: true);
  });

  group('Step 1: Log persistence, deduplication & deletion integrity', () {
    test('legacy duplicate same-day log_entries consolidate losslessly on init', () async {
      final date = DateTime(2026, 3, 1);
      await db.insert('log_entries', {
        'id': 'legacy-1',
        'date': date.toIso8601String(),
        'mood': MoodLevel.good.index,
        'energyLevel': null,
        'sleepQuality': SleepQuality.good.index,
        'flow': FlowLevel.medium.index,
        'cramps': null,
        'symptoms': 'Headache',
        'notes': 'Morning headache',
        'periodStarted': 1,
      });
      await db.insert('log_entries', {
        'id': 'legacy-2',
        'date': DateTime(2026, 3, 1, 21, 30).toIso8601String(),
        'mood': null,
        'energyLevel': 4,
        'sleepQuality': null,
        'flow': null,
        'cramps': CrampLevel.mild.index,
        'symptoms': 'Bloating,Headache',
        'notes': 'Feeling better by evening',
        'periodStarted': 0,
      });
      await db.close();

      await StorageService.init();
      db = await databaseFactory.openDatabase('${directory.path}/luna.db');

      final rows = await db.query('log_entries');
      expect(rows.length, 1);
      final log = await StorageService.getLogForDate(date);
      expect(log, isNotNull);
      expect(log!.mood, MoodLevel.good);
      expect(log.energyLevel, 4);
      expect(log.sleepQuality, SleepQuality.good);
      expect(log.flow, FlowLevel.medium);
      expect(log.cramps, CrampLevel.mild);
      expect(log.symptoms, containsAll(['Headache', 'Bloating']));
      expect(log.symptoms.length, 2);
      expect(log.notes, 'Morning headache · Feeling better by evening');
      expect(log.periodStarted, isTrue);
    });

    test('saveLogEntry never throws lockout when another row exists for same calendar date', () async {
      final date = DateTime(2026, 3, 5);
      await db.insert('log_entries', {
        'id': 'first-id',
        'date': date.toIso8601String(),
        'mood': MoodLevel.decent.index,
        'symptoms': 'Bloating',
        'periodStarted': 0,
      });
      await db.insert('log_entries', {
        'id': 'second-id',
        'date': date.add(const Duration(hours: 4)).toIso8601String(),
        'energyLevel': 3,
        'symptoms': 'Tired',
        'periodStarted': 0,
      });

      final loaded = await StorageService.getLogForDate(date);
      expect(loaded, isNotNull);

      await StorageService.saveLogEntry(
        loaded!.copyWith(cramps: CrampLevel.mild, notes: 'Edited fine'),
        reconcileStart: true,
      );

      final allLogs = await StorageService.getLogEntries();
      expect(allLogs.length, 1);
      expect(allLogs.single.cramps, CrampLevel.mild);
      expect(allLogs.single.notes, 'Edited fine');
      expect(allLogs.single.mood, MoodLevel.decent);
      expect(allLogs.single.energyLevel, 3);
    });

    test('deleteEntry removes period anchor even when entry had recorded flow', () async {
      await http.runWithClient(() async {
        final today = DateTime.now();
        final normToday = DateTime(today.year, today.month, today.day);
        await StorageService.saveProfile(UserProfile(
          id: 'u1',
          name: 'Tester',
          averageCycleLength: 28,
          averagePeriodLength: 5,
          createdAt: normToday.addCalendarDays(-30),
        ));
        final container = ProviderContainer();
        addTearDown(container.dispose);
        await container.read(periodHistoryProvider.notifier).ready;

        final entry = LogEntry(
          id: 'day1-with-flow',
          date: normToday,
          flow: FlowLevel.heavy,
          cramps: CrampLevel.moderate,
          symptoms: const ['Cramps'],
          periodStarted: true,
        );
        await container.read(logEntriesProvider.notifier).addEntry(entry);
        expect(container.read(periodHistoryProvider).length, 1);

        await container.read(logEntriesProvider.notifier).deleteEntry('day1-with-flow');
        await CloudGroundTruthService.finishPendingUploads();

        expect(container.read(logEntriesProvider), isEmpty);
        expect(container.read(periodHistoryProvider), isEmpty);
        expect(container.read(profileProvider)?.lastPeriodStart, isNull);
      }, () => MockClient((_) async => http.Response('offline', 503)));
    });

    test('deleteTodayEntry preserves confirmed period anchor while clearing biomarkers', () async {
      await http.runWithClient(() async {
        final now = DateTime.now();
        final normToday = DateTime(now.year, now.month, now.day);
        await StorageService.saveProfile(UserProfile(
          id: 'u1',
          name: 'Tester',
          averageCycleLength: 28,
          averagePeriodLength: 5,
          createdAt: normToday.addCalendarDays(-30),
        ));
        final container = ProviderContainer();
        addTearDown(container.dispose);
        await container.read(periodHistoryProvider.notifier).ready;

        await container.read(periodHistoryProvider.notifier).addPeriodStart(normToday);
        final todayInitial = container.read(logEntriesProvider).first;
        await container.read(logEntriesProvider.notifier).addEntry(
          todayInitial.copyWith(mood: MoodLevel.good, symptoms: const ['Headache']),
        );

        await container.read(logEntriesProvider.notifier).deleteTodayEntry();
        await CloudGroundTruthService.finishPendingUploads();

        expect(container.read(periodHistoryProvider).length, 1);
        final postUnlog = await StorageService.getLogForDate(normToday);
        expect(postUnlog, isNotNull);
        expect(postUnlog!.periodStarted, isTrue);
        expect(postUnlog.hasBiomarkerData, isFalse);
      }, () => MockClient((_) async => http.Response('offline', 503)));
    });
  });

  group('Step 2: Date normalization, calendar validation & CycleEngine', () {
    test('findCycleContext handles unnormalized PeriodEntry startDate/endDate with time-of-day on Day 1', () {
      final startWithTime = DateTime(2026, 3, 1, 16, 45);
      final endWithTime = DateTime(2026, 3, 4, 21, 10);
      final profile = UserProfile(
        id: 'u1',
        name: 'Tester',
        averageCycleLength: 28,
        averagePeriodLength: 5,
        lastPeriodStart: startWithTime,
        createdAt: startWithTime,
      );
      final history = [
        PeriodEntry(
          id: 'p1',
          startDate: startWithTime,
          endDate: endWithTime,
          bleedDurationDays: 4,
          isUserSpecifiedDuration: true,
        ),
      ];

      final day1State = CycleEngine.calculateForDate(
        profile,
        DateTime(2026, 3, 1),
        periodHistory: history,
      );
      expect(day1State, isNotNull);
      expect(day1State!.dayOfCycle, 1);

      final ctx = CycleEngine.findCycleContext(
        DateTime(2026, 3, 1),
        profile,
        history,
      );
      expect(ctx, isNotNull);
      expect(ctx!.cycleStart, DateTime(2026, 3, 1));
      expect(ctx.periodLength, 4);
    });

    test('getPeriodDatesForMonth derives menstrual dates from periodHistory even when profile.lastPeriodStart is null', () {
      final profile = UserProfile(
        id: 'u1',
        name: 'Tester',
        averageCycleLength: 28,
        averagePeriodLength: 4,
        lastPeriodStart: null,
        createdAt: DateTime(2026, 3, 1),
      );
      final history = [
        PeriodEntry(id: 'p1', startDate: DateTime(2026, 3, 10)),
      ];

      final dates = CycleEngine.getPeriodDatesForMonth(
        DateTime(2026, 3, 1),
        profile,
        periodHistory: history,
      );
      expect(dates, [
        DateTime(2026, 3, 10),
        DateTime(2026, 3, 11),
        DateTime(2026, 3, 12),
        DateTime(2026, 3, 13),
      ]);
    });

    test('PeriodDateExtractor rejects invalid calendar dates like Feb 30 instead of rolling into March', () {
      final ref = DateTime(2026, 3, 15);
      final feb30 = PeriodDateExtractor.extractTargetDate(
        'My period started February 30',
        referenceDate: ref,
      );
      expect(feb30.isExplicit, isFalse);

      final apr31 = PeriodDateExtractor.extractTargetDate(
        'Started on April 31',
        referenceDate: ref,
      );
      expect(apr31.isExplicit, isFalse);

      final numericFeb30 = PeriodDateExtractor.extractTargetDate(
        'Started on 30/02/2026',
        referenceDate: ref,
      );
      expect(numericFeb30.isExplicit, isFalse);
    });

    test('hasCycleAnchorProvider reflects periodHistory even if profile.lastPeriodStart is null', () async {
      await StorageService.saveProfile(UserProfile(
        id: 'u1',
        name: 'Tester',
        averageCycleLength: 28,
        averagePeriodLength: 5,
        lastPeriodStart: null,
        createdAt: DateTime(2026, 3, 1),
      ));
      await StorageService.savePeriodEntry(
        PeriodEntry(id: 'p1', startDate: DateTime(2026, 3, 1)),
      );
      final container = ProviderContainer();
      addTearDown(container.dispose);
      await container.read(periodHistoryProvider.notifier).ready;
      expect(container.read(hasCycleAnchorProvider), isTrue);
    });
  });

  group('Step 3: Period stop + bleed extension & calibration lifecycles', () {
    test('logging active flow after an explicit stop date reopens/extends bleeding phase cleanly', () async {
      await http.runWithClient(() async {
        final now = DateTime.now();
        final day1 = DateTime(now.year, now.month, now.day).addCalendarDays(-5);
        final day4 = day1.addCalendarDays(3);
        final day5 = day1.addCalendarDays(4);
        final day6 = day1.addCalendarDays(5);

        await StorageService.saveProfile(UserProfile(
          id: 'u1',
          name: 'Tester',
          averageCycleLength: 28,
          averagePeriodLength: 5,
          createdAt: day1.addCalendarDays(-30),
        ));

        final container = ProviderContainer();
        addTearDown(container.dispose);
        await container.read(periodHistoryProvider.notifier).ready;
        await container.read(periodHistoryProvider.notifier).addPeriodStart(day1);
        await container.read(periodHistoryProvider.notifier).recordPeriodStop(day4);

        final stopped = container.read(periodHistoryProvider).single;
        expect(stopped.endDate, day4);
        expect(
          CycleEngine.phaseForDate(
            day5,
            container.read(profileProvider)!,
            periodHistory: container.read(periodHistoryProvider),
          ),
          CyclePhase.follicular,
        );

        // Flow logged on Day 3 (before Day 4 stop) keeps Day 4 stop intact
        await container.read(logEntriesProvider.notifier).addEntry(
              LogEntry(
                id: 'flow-day3',
                date: day1.addCalendarDays(2),
                flow: FlowLevel.medium,
                symptoms: const [],
              ),
            );
        expect(container.read(periodHistoryProvider).single.endDate, day4);

        // Flow logged on Day 6 (after Day 4 stop) must extend bleeding through Day 6
        await container.read(logEntriesProvider.notifier).addEntry(
              LogEntry(
                id: 'flow-day6',
                date: day6,
                flow: FlowLevel.medium,
                symptoms: const [],
              ),
            );
        await CloudGroundTruthService.finishPendingUploads();

        final extended = container.read(periodHistoryProvider).single;
        expect(extended.endDate, isNull);
        expect(extended.bleedDurationDays, 6);
        expect(
          CycleEngine.phaseForDate(
            day6,
            container.read(profileProvider)!,
            periodHistory: container.read(periodHistoryProvider),
          ),
          CyclePhase.menstrual,
        );
      }, () => MockClient((_) async => http.Response('offline', 503)));
    });

    test('_recomputePeriodLength does not overwrite explicit user Settings value on startup', () async {
      await http.runWithClient(() async {
        final now = DateTime.now();
        final today = DateTime(now.year, now.month, now.day);
        final c1 = today.addCalendarDays(-70);
        final c2 = today.addCalendarDays(-42);
        final active = today.addCalendarDays(-14);

        await StorageService.saveProfile(UserProfile(
          id: 'u1',
          name: 'Tester',
          averageCycleLength: 28,
          averagePeriodLength: 6, // Explicit user setting
          lastPeriodStart: active,
          createdAt: c1.addCalendarDays(-10),
        ));
        await StorageService.setPeriodLengthCalibrated();
        await StorageService.savePeriodEntry(PeriodEntry(id: 'c1', startDate: c1), markStart: true);
        await StorageService.savePeriodEntry(PeriodEntry(id: 'c2', startDate: c2), markStart: true);
        await StorageService.savePeriodEntry(PeriodEntry(id: 'c3', startDate: active), markStart: true);

        // Two historical 3-day bleed runs (>14 days old)
        for (int i = 0; i < 3; i++) {
          await StorageService.saveLogEntry(LogEntry(
            id: 'h1-$i',
            date: c1.addCalendarDays(i),
            flow: FlowLevel.medium,
            symptoms: const [],
          ), reconcileStart: true);
          await StorageService.saveLogEntry(LogEntry(
            id: 'h2-$i',
            date: c2.addCalendarDays(i),
            flow: FlowLevel.medium,
            symptoms: const [],
          ), reconcileStart: true);
        }

        final container = ProviderContainer();
        addTearDown(container.dispose);
        await container.read(periodHistoryProvider.notifier).ready;
        container.read(logEntriesProvider);
        await Future<void>.delayed(const Duration(milliseconds: 100));

        expect(container.read(profileProvider)?.averagePeriodLength, 6);
      }, () => MockClient((_) async => http.Response('offline', 503)));
    });
  });

  group('Step 4: Calendar, AI Attribution, Nutrition & Comfort UI hardening', () {
    test('PeriodDateExtractor.hasExplicitSymptomAttributionForDate preserves relative past symptoms while guarding pure anchor mentions', () {
      expect(
        PeriodDateExtractor.hasExplicitSymptomAttributionForDate(
          'My last period started on August 20',
        ),
        isFalse,
      );
      expect(
        PeriodDateExtractor.hasExplicitSymptomAttributionForDate(
          'My period started yesterday',
        ),
        isFalse,
      );
      expect(
        PeriodDateExtractor.hasExplicitSymptomAttributionForDate(
          'Yesterday I had a terrible migraine and nausea',
        ),
        isTrue,
      );
      expect(
        PeriodDateExtractor.hasExplicitSymptomAttributionForDate(
          '2 days ago I felt exhausted and anxious',
        ),
        isTrue,
      );
    });

    test('DeepSeekService daily prescription & nutrition enforce daily AI budget', () async {
      DeepSeekService.setApiKey('test-key-for-budget');
      for (int i = 0; i < StorageService.maxDailyAiRequests; i++) {
        await StorageService.incrementAiRequestCount();
      }
      expect(StorageService.canMakeAiRequest, isFalse);

      var httpCalled = false;
      await http.runWithClient(() async {
        final rx = await DeepSeekService.getDailyPrescription(
          userName: 'Tester',
          hasCycleAnchor: true,
          phase: CyclePhase.follicular,
          dayOfCycle: 8,
          cycleLength: 28,
        );
        final nutri = await DeepSeekService.getCycleNutritionAdvice(
          userName: 'Tester',
          hasCycleAnchor: true,
          phase: CyclePhase.follicular,
          dayOfCycle: 8,
          cycleLength: 28,
          dietType: 'veg',
          cravingVibe: 'fast_food',
        );
        expect(rx.isFallback, isTrue);
        expect(nutri.isFallback, isTrue);
        expect(httpCalled, isFalse);
      }, () => MockClient((_) async {
        httpCalled = true;
        return http.Response('unexpected call', 500);
      }));
    });

    testWidgets('CycleNutritionSheet interpolates cycle day and craving label cleanly', (tester) async {
      await runIgnoringMissingFontErrors(() async {
        await tester.binding.setSurfaceSize(const Size(412, 915));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final now = DateTime.now();
        final day1 = DateTime(now.year, now.month, now.day).addCalendarDays(-4);
        await tester.runAsync(() async {
          await StorageService.saveProfile(UserProfile(
            id: 'u1',
            name: 'Tester',
            averageCycleLength: 28,
            averagePeriodLength: 5,
            lastPeriodStart: day1,
            createdAt: day1,
          ));
          await StorageService.savePeriodEntry(PeriodEntry(id: 'p1', startDate: day1), markStart: true);
          for (int i = 0; i < StorageService.maxDailyAiRequests; i++) {
            await StorageService.incrementAiRequestCount();
          }
        });

        await http.runWithClient(() async {
          await tester.pumpWidget(
            ProviderScope(
              child: MaterialApp(
                home: Scaffold(
                  body: Builder(
                    builder: (ctx) => Center(
                      child: TextButton(
                        onPressed: () => CycleNutritionSheet.show(ctx),
                        child: const Text('Open Nutrition'),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.tap(find.text('Open Nutrition'));
          await tester.pump();
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));
          await tester.pump(const Duration(milliseconds: 500));

          expect(find.text('Day 5 · Metabolic Sync'), findsOneWidget);

          final askBtn = find.text('Ask Luna What To Eat ✨');
          final outerScrollable = find.descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          ).first;
          await tester.scrollUntilVisible(
            askBtn,
            200,
            scrollable: outerScrollable,
          );
          await tester.pump();
          await tester.tap(askBtn);
          for (int i = 0; i < 8 && find.text('Fast Food').evaluate().isEmpty; i++) {
            await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
            await tester.pump(const Duration(milliseconds: 150));
          }
          await tester.pumpAndSettle();

          expect(find.text('PURE VEG'), findsOneWidget);
          expect(find.text('Fast Food'), findsOneWidget);
        }, () => MockClient((_) async => http.Response('offline', 503)));
      });
    });

    testWidgets('CalendarScreen does not show extended cycle delay card on closed historical cycles', (tester) async {
      await runIgnoringMissingFontErrors(() async {
        await tester.binding.setSurfaceSize(const Size(412, 915));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final now = DateTime.now();
        final today = DateTime(now.year, now.month, now.day);
        final oldStart = today.addCalendarDays(-36);
        final newStart = today.addCalendarDays(-2);
        final day32OfOldClosedCycle = oldStart.addCalendarDays(31);

        await tester.runAsync(() async {
          await StorageService.saveProfile(UserProfile(
            id: 'u1',
            name: 'Tester',
            averageCycleLength: 28,
            averagePeriodLength: 5,
            lastPeriodStart: newStart,
            createdAt: oldStart,
          ));
          await StorageService.savePeriodEntry(PeriodEntry(id: 'old', startDate: oldStart), markStart: true);
          await StorageService.savePeriodEntry(PeriodEntry(id: 'new', startDate: newStart), markStart: true);
        });

        await tester.pumpWidget(
          const ProviderScope(
            child: MaterialApp(home: CalendarScreen()),
          ),
        );
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));
        await tester.pump(const Duration(milliseconds: 300));

        if (day32OfOldClosedCycle.month != today.month || day32OfOldClosedCycle.year != today.year) {
          await tester.tap(find.byIcon(Icons.chevron_left_rounded));
          await tester.pump(const Duration(milliseconds: 300));
        }
        await tester.tap(find.text('${day32OfOldClosedCycle.day}').last);
        await tester.pump(const Duration(milliseconds: 300));

        expect(
          find.textContaining('Your cycle will recalibrate once your period arrives'),
          findsNothing,
        );
      });
    });

    test('PhaseConstants.phaseRanges aligns 100% with PhaseConstants.phaseFromDay across cycle lengths', () {
      for (final (cycleLen, periodLen) in [(28, 5), (24, 3), (35, 6), (21, 7)]) {
        final ranges = PhaseConstants.phaseRanges(cycleLen, periodLength: periodLen);
        for (int d = 1; d <= cycleLen; d++) {
          final phase = PhaseConstants.phaseFromDay(d, cycleLen, periodLength: periodLen);
          final range = ranges[phase]!;
          expect(d >= range.$1 && d <= range.$2, isTrue,
              reason: 'Day $d ($phase) out of range $range for $cycleLen/$periodLen');
        }
      }
    });
  });

  group('Step 5: Notifications & Settings validation', () {
    test('planCycleNotifications schedules future cycle milestones without shifting missed same-day alerts to tomorrow', () {
      final nowEveningDay6 = DateTime(2026, 3, 6, 21, 0);
      final day6State = CycleState(
        dayOfCycle: 6,
        phase: CyclePhase.follicular,
        phaseInfo: PhaseConstants.getPhaseInfo(CyclePhase.follicular),
        nextPeriodDate: DateTime(2026, 3, 29),
        daysUntilNextPeriod: 23,
        daysUntilPhaseChange: 8,
      );

      final futurePlanned = NotificationService.planCycleNotifications(
        day6State,
        now: nowEveningDay6,
        isCycleLengthUnknown: false,
        periodSoonEnabled: true,
        phaseChangeEnabled: true,
        pmsEnabled: true,
      );

      expect(futurePlanned.map((e) => e.id), containsAll([20, 21, 22, 30, 40]));
      final soon = futurePlanned.singleWhere((e) => e.id == 20);
      expect(soon.scheduledDate, DateTime(2026, 3, 26, 10, 0));
      final expected = futurePlanned.singleWhere((e) => e.id == 21);
      expect(expected.scheduledDate, DateTime(2026, 3, 29, 11, 0));

      // On 3-days-before evening (past 10:00 AM cutoff), id=20 must NOT shift to tomorrow with stale '~3 days' text
      final nowAfternoonDay26 = DateTime(2026, 3, 26, 15, 0);
      final day26State = CycleState(
        dayOfCycle: 26,
        phase: CyclePhase.lateLuteal,
        phaseInfo: PhaseConstants.getPhaseInfo(CyclePhase.lateLuteal),
        nextPeriodDate: DateTime(2026, 3, 29),
        daysUntilNextPeriod: 3,
        daysUntilPhaseChange: 3,
        isPeriodSoon: true,
      );
      final afterCutoff = NotificationService.planCycleNotifications(
        day26State,
        now: nowAfternoonDay26,
        isCycleLengthUnknown: false,
        periodSoonEnabled: true,
        phaseChangeEnabled: true,
        pmsEnabled: true,
      );
      expect(afterCutoff.where((e) => e.id == 20), isEmpty);
      expect(afterCutoff.singleWhere((e) => e.id == 30).scheduledDate, DateTime(2026, 3, 26, 19, 30));
    });

    testWidgets('SettingsScreen displays updated version and validates empty Cloud Vault Sync ID', (tester) async {
      await runIgnoringMissingFontErrors(() async {
        await tester.binding.setSurfaceSize(const Size(412, 915));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.runAsync(() async {
          await StorageService.saveProfile(UserProfile(
            id: 'u1',
            name: 'Tester',
            averageCycleLength: 28,
            averagePeriodLength: 5,
            createdAt: DateTime(2026, 3, 1),
          ));
        });

        await tester.pumpWidget(
          const ProviderScope(
            child: MaterialApp(home: SettingsScreen()),
          ),
        );
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
        await tester.pump(const Duration(milliseconds: 300));

        expect(find.text('v1.1.24.61'), findsNothing);
        final versionFinder = find.textContaining('v1.2.24');
        await tester.scrollUntilVisible(versionFinder.first, 300);
        expect(versionFinder, findsWidgets);

        final dataTile = find.text('Data & Privacy');
        await tester.scrollUntilVisible(dataTile.last, -300);
        await tester.tap(dataTile.last);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));

        final syncIdTile = find.text('Cloud Vault Sync ID');
        await tester.ensureVisible(syncIdTile);
        await tester.tap(syncIdTile);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));

        await tester.tap(find.text('Save & Backup'));
        await tester.pump();
        expect(find.text('Please enter your email or Sync ID'), findsOneWidget);
      });
    });
  });

  group('Step 6: Cross-screen UI consistency & End-to-End lifecycle regression tests', () {
    testWidgets('HomeScreen renders without overflow on 360px & 412px viewports and ignores bare anchor for Logged badge', (tester) async {
      await runIgnoringMissingFontErrors(() async {
        final now = DateTime.now();
        final today = DateTime(now.year, now.month, now.day);
        await tester.runAsync(() async {
          await StorageService.saveProfile(UserProfile(
            id: 'u1',
            name: 'Maya',
            averageCycleLength: 28,
            averagePeriodLength: 5,
            lastPeriodStart: today,
            createdAt: today,
          ));
          await StorageService.savePeriodEntry(PeriodEntry(id: 'p1', startDate: today), markStart: true);
          for (int i = 0; i < StorageService.maxDailyAiRequests; i++) {
            await StorageService.incrementAiRequestCount();
          }
        });

        for (final size in [const Size(360, 740), const Size(412, 915)]) {
          await tester.binding.setSurfaceSize(size);
          await tester.pumpWidget(
            const ProviderScope(
              child: MaterialApp(home: HomeScreen()),
            ),
          );
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));
          await tester.pump(const Duration(milliseconds: 500));

          expect(find.text('Log Today'), findsOneWidget);
          expect(find.text('Logged'), findsNothing);
        }
        await tester.binding.setSurfaceSize(null);
      });
    });

    testWidgets('InsightsScreen hides Logged pill when today only has a bare period anchor', (tester) async {
      await runIgnoringMissingFontErrors(() async {
        await tester.binding.setSurfaceSize(const Size(412, 915));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final now = DateTime.now();
        final today = DateTime(now.year, now.month, now.day);
        await tester.runAsync(() async {
          await StorageService.saveProfile(UserProfile(
            id: 'u1',
            name: 'Maya',
            averageCycleLength: 28,
            averagePeriodLength: 5,
            lastPeriodStart: today,
            createdAt: today,
          ));
          await StorageService.savePeriodEntry(PeriodEntry(id: 'p1', startDate: today), markStart: true);
        });

        await tester.pumpWidget(wrapWithRouter(const InsightsScreen()));
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
        await tester.pump(const Duration(milliseconds: 500));

        expect(find.text('Logged'), findsNothing);
        expect(find.text('Daily Check-in'), findsOneWidget);
      });
    });

    testWidgets('LogScreen deletes existing entry when all fields and period start are cleared before saving', (tester) async {
      await runIgnoringMissingFontErrors(() async {
        await tester.binding.setSurfaceSize(const Size(412, 915));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final targetDate = DateTime(2026, 3, 10);
        await tester.runAsync(() async {
          await StorageService.saveProfile(UserProfile(
            id: 'u1',
            name: 'Maya',
            averageCycleLength: 28,
            averagePeriodLength: 5,
            createdAt: targetDate.addCalendarDays(-10),
          ));
          await StorageService.savePeriodEntry(PeriodEntry(id: 'p1', startDate: targetDate), markStart: true);
        });

        await http.runWithClient(() async {
          await tester.pumpWidget(wrapWithRouter(LogScreen(initialDate: targetDate)));
          for (int i = 0; i < 6; i++) {
            await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
            await tester.pump(const Duration(milliseconds: 100));
            if (find.text('Period started on this day').evaluate().isNotEmpty) break;
          }

          // Initially _periodStarted is pre-populated true from anchor
          final toggle = find.text('Period started on this day');
          await tester.scrollUntilVisible(toggle, 200);
          await tester.tap(toggle);
          await tester.pump(const Duration(milliseconds: 250));

          final saveBtn = find.text('Save log 💜');
          await tester.scrollUntilVisible(saveBtn, 200);
          await tester.tap(saveBtn);
          for (int i = 0; i < 16; i++) {
            await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
            await tester.pump(const Duration(milliseconds: 120));
          }

          await tester.runAsync(() async {
            expect(await StorageService.getLogForDate(targetDate), isNull);
            expect(await StorageService.getPeriodHistory(), isEmpty);
          });
        }, () => MockClient((_) async => http.Response('offline', 503)));
      });
    });

    testWidgets('ComfortScreen keeps displayed affirmation stable across widget rebuilds', (tester) async {
      await runIgnoringMissingFontErrors(() async {
        await tester.binding.setSurfaceSize(const Size(412, 915));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        var tick = 0;
        late StateSetter rebuildHost;
        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              home: StatefulBuilder(
                builder: (ctx, setState) {
                  rebuildHost = setState;
                  return KeyedSubtree(
                    key: ValueKey('host-${tick >= 0}'),
                    child: const ComfortScreen(),
                  );
                },
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 500));

        String? firstMatch;
        for (final msg in PhaseConstants.comfortMessages) {
          if (find.text(msg).evaluate().isNotEmpty) {
            firstMatch = msg;
            break;
          }
        }
        expect(firstMatch, isNotNull);

        for (int i = 0; i < 5; i++) {
          rebuildHost(() => tick++);
          await tester.pump();
          expect(find.text(firstMatch!), findsOneWidget);
        }
      });
    });

    test('End-to-End lifecycle: Onboarding -> Period Start -> Stop -> Extend -> Correction -> Restart -> Offline sync safety', () async {
      await http.runWithClient(() async {
        final now = DateTime.now();
        final today = DateTime(now.year, now.month, now.day);
        final cycle1 = today.addCalendarDays(-40);
        final cycle2Start = today.addCalendarDays(-5); // Day 6 is today
        final cycle2Stop = cycle2Start.addCalendarDays(3); // Day 4
        final cycle2Extend = today; // Day 6

        await StorageService.setOnboardingComplete();
        await StorageService.setCloudSyncId('e2e-user@example.com');
        final c1 = ProviderContainer();
        await c1.read(periodHistoryProvider.notifier).ready;

        await c1.read(profileProvider.notifier).saveProfile(UserProfile(
          id: 'u1',
          name: 'Elena',
          averageCycleLength: 28,
          averagePeriodLength: 5,
          createdAt: cycle1,
        ));
        await c1.read(periodHistoryProvider.notifier).addPeriodStart(cycle1, source: 'onboarding');
        await c1.read(periodHistoryProvider.notifier).addPeriodStart(cycle2Start, source: 'logged');

        // Log check-in on Day 1 of cycle 2, then stop on Day 4, then bleed extends on Day 6
        final day1Log = (await StorageService.getLogForDate(cycle2Start))!;
        await c1.read(logEntriesProvider.notifier).addEntry(
          day1Log.copyWith(mood: MoodLevel.low, flow: FlowLevel.heavy, symptoms: const ['Cramps']),
        );
        await c1.read(periodHistoryProvider.notifier).recordPeriodStop(cycle2Stop);
        expect(c1.read(periodHistoryProvider).first.endDate, cycle2Stop);

        await c1.read(logEntriesProvider.notifier).addEntry(
          LogEntry(id: 'day6-flow', date: cycle2Extend, flow: FlowLevel.light, symptoms: const []),
        );
        expect(c1.read(periodHistoryProvider).first.endDate, isNull);
        expect(c1.read(cycleStateProvider)?.phase, CyclePhase.menstrual);

        // Move cycle1 anchor 1 day earlier without losing cycle2 or logs
        final oldEntry = c1.read(periodHistoryProvider).last;
        await c1.read(periodHistoryProvider.notifier).editPeriodEntry(oldEntry.id, cycle1.addCalendarDays(-1));
        await CloudGroundTruthService.finishPendingUploads();
        c1.dispose();

        // Offline sync attempt must return failed SyncResult gracefully without deleting local state
        final syncRes = await CloudGroundTruthService.syncAll();
        expect(syncRes.success, isFalse);

        // Cold restart verification
        await StorageService.init();
        final c2 = ProviderContainer();
        addTearDown(c2.dispose);
        await c2.read(periodHistoryProvider.notifier).ready;
        c2.read(logEntriesProvider);
        await Future<void>.delayed(const Duration(milliseconds: 50));

        expect(c2.read(profileProvider)?.lastPeriodStart, cycle2Start);
        expect(c2.read(periodHistoryProvider).length, 2);
        expect(c2.read(periodHistoryProvider).first.bleedDurationDays, 6);
        expect((await StorageService.getLogForDate(cycle2Start))!.mood, MoodLevel.low);
      }, () => MockClient((_) async => http.Response('offline', 503)));
    });
  });
}
