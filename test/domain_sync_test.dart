import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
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
import 'package:luna_app/core/services/notification_service.dart';
import 'package:luna_app/core/services/storage_service.dart';
import 'package:luna_app/features/calendar/calendar_screen.dart';
import 'package:luna_app/features/comfort/comfort_screen.dart';
import 'package:luna_app/features/home/home_screen.dart';
import 'package:luna_app/features/insights/insights_screen.dart';
import 'package:luna_app/features/knowledge/knowledge_screen.dart';
import 'package:luna_app/features/log/log_screen.dart';
import 'package:luna_app/features/luna_ai/luna_ai_screen.dart';
import 'package:luna_app/features/onboarding/onboarding_screen.dart';
import 'package:luna_app/features/settings/luna_memories_screen.dart';
import 'package:luna_app/features/settings/settings_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'hardening_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    GoogleFonts.config.allowRuntimeFetching = false;
    installOfflineGoogleFontsAssets();
  });

  setUp(() async {
    CloudGroundTruthService.resetQueueForTest();
    directory = await Directory.systemTemp.createTemp('luna-domain-');
    await databaseFactory.setDatabasesPath(directory.path);
    SharedPreferences.setMockInitialValues({});
    await StorageService.init();
  });

  tearDown(() async {
    CloudGroundTruthService.resetQueueForTest();
    await StorageService.closeForTest();
    await directory.delete(recursive: true);
  });

  group('Pass 2 Core Domain, Calibration & Bleed Invariants', () {
    test('explicit user cycle length in Settings is never silently overwritten; drift surfaces separately', () async {
      await http.runWithClient(() async {
        final now = DateTime.now().toCalendarDate();
        await StorageService.saveProfile(UserProfile(
          id: 'u1',
          name: 'Aria',
          averageCycleLength: 32,
          averagePeriodLength: 5,
          createdAt: now.addCalendarDays(-180),
        ));
        await StorageService.setCycleLengthCalibrated();
        await StorageService.setPeriodLengthCalibrated();

        final container = ProviderContainer();
        addTearDown(container.dispose);
        await container.read(periodHistoryProvider.notifier).ready;

        // Log 4 starts producing three 28-day gaps (differs by 4 days from explicit 32)
        await container.read(periodHistoryProvider.notifier).addPeriodStart(now.addCalendarDays(-90));
        await container.read(periodHistoryProvider.notifier).addPeriodStart(now.addCalendarDays(-62));
        await container.read(periodHistoryProvider.notifier).addPeriodStart(now.addCalendarDays(-34));
        await container.read(periodHistoryProvider.notifier).addPeriodStart(now.addCalendarDays(-6));
        await CloudGroundTruthService.finishPendingUploads();

        // Explicit setting remains untouched
        expect(container.read(profileProvider)?.averageCycleLength, 32);

        // Non-destructive drift provider surfaces the sustained shift
        final drift = container.read(cycleBaselineDriftProvider);
        expect(drift, isNotNull);
        expect(drift!.currentBaseline, 32);
        expect(drift.suggestedBaseline, 28);
        expect(drift.cyclesAnalyzed, 3);
      }, () => MockClient((_) async => http.Response('offline', 503)));
    });

    test('unknown cycle length calibrates cleanly once 3 physiological gaps exist', () async {
      await http.runWithClient(() async {
        final now = DateTime.now().toCalendarDate();
        await StorageService.saveProfile(UserProfile(
          id: 'u1',
          name: 'Aria',
          averageCycleLength: 28,
          averagePeriodLength: 5,
          createdAt: now.addCalendarDays(-180),
        ));
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool('cycle_length_unknown', true);

        final container = ProviderContainer();
        addTearDown(container.dispose);
        await container.read(periodHistoryProvider.notifier).ready;

        await container.read(periodHistoryProvider.notifier).addPeriodStart(now.addCalendarDays(-96));
        await container.read(periodHistoryProvider.notifier).addPeriodStart(now.addCalendarDays(-66)); // +30
        await container.read(periodHistoryProvider.notifier).addPeriodStart(now.addCalendarDays(-36)); // +30
        expect(container.read(isCycleLengthUnknownProvider), isTrue);

        await container.read(periodHistoryProvider.notifier).addPeriodStart(now.addCalendarDays(-6)); // +30
        await CloudGroundTruthService.finishPendingUploads();

        expect(container.read(isCycleLengthUnknownProvider), isFalse);
        expect(container.read(profileProvider)?.averageCycleLength, 30);
      }, () => MockClient((_) async => http.Response('offline', 503)));
    });

    test('restoreSnapshot never destroys confirmed Day 1 period anchor on undo', () async {
      await http.runWithClient(() async {
        final today = DateTime.now().toCalendarDate();
        await StorageService.saveProfile(UserProfile(
          id: 'u1',
          name: 'Aria',
          averageCycleLength: 28,
          averagePeriodLength: 5,
          createdAt: today.addCalendarDays(-30),
        ));
        final container = ProviderContainer();
        addTearDown(container.dispose);
        await container.read(periodHistoryProvider.notifier).ready;

        await container.read(periodHistoryProvider.notifier).addPeriodStart(today);
        await container.read(logEntriesProvider.notifier).addEntry(LogEntry(
          id: 'today-ai',
          date: today,
          symptoms: const ['Headache'],
          periodStarted: true,
        ));

        // Undo back to null snapshot MUST retain period_history & Day 1 anchor flag
        await container.read(logEntriesProvider.notifier).restoreSnapshot(today, null);
        expect(container.read(periodHistoryProvider).length, 1);
        final saved = await StorageService.getLogForDate(today);
        expect(saved, isNotNull);
        expect(saved!.periodStarted, isTrue);
        expect(saved.hasBiomarkerData, isFalse);

        // Undo back to stale snapshot missing periodStarted MUST still keep periodStarted = true
        final stale = LogEntry(
          id: 'stale-id',
          date: today,
          mood: MoodLevel.good,
          symptoms: const [],
          periodStarted: false,
        );
        await container.read(logEntriesProvider.notifier).restoreSnapshot(today, stale);
        await CloudGroundTruthService.finishPendingUploads();
        final postRestore = await StorageService.getLogForDate(today);
        expect(postRestore!.periodStarted, isTrue);
        expect(postRestore.mood, MoodLevel.good);
      }, () => MockClient((_) async => http.Response('offline', 503)));
    });

    test('pause-resume flow on Day 4 after Day 3 stop sets 4-day bleed (never expands to baseline 5); Day 14 spotting does not reopen', () async {
      await http.runWithClient(() async {
        final today = DateTime.now().toCalendarDate();
        final day1 = today.addCalendarDays(-14);
        final day3 = day1.addCalendarDays(2);
        final day4 = day1.addCalendarDays(3);
        final day5 = day1.addCalendarDays(4);
        final day14 = day1.addCalendarDays(13);

        await StorageService.saveProfile(UserProfile(
          id: 'u1',
          name: 'Aria',
          averageCycleLength: 28,
          averagePeriodLength: 5,
          createdAt: day1.addCalendarDays(-30),
        ));
        final container = ProviderContainer();
        addTearDown(container.dispose);
        await container.read(periodHistoryProvider.notifier).ready;

        await container.read(periodHistoryProvider.notifier).addPeriodStart(day1);
        await container.read(periodHistoryProvider.notifier).recordPeriodStop(day3);
        expect(container.read(periodHistoryProvider).single.bleedDurationDays, 3);

        // Flow returns briefly on Day 4 -> extends to 4 days (Day 5 stays Follicular)
        await container.read(logEntriesProvider.notifier).addEntry(
          LogEntry(id: 'd4', date: day4, flow: FlowLevel.light, symptoms: const []),
        );
        final reopened = container.read(periodHistoryProvider).single;
        expect(reopened.endDate, isNull);
        expect(reopened.bleedDurationDays, 4);
        expect(
          CycleEngine.phaseForDate(
            day5,
            container.read(profileProvider)!,
            periodHistory: container.read(periodHistoryProvider),
          ),
          CyclePhase.follicular,
        );

        // User stops again on Day 4, then logs mid-cycle spotting on Day 14
        await container.read(periodHistoryProvider.notifier).recordPeriodStop(day4);
        await container.read(logEntriesProvider.notifier).addEntry(
          LogEntry(id: 'd14', date: day14, flow: FlowLevel.spotting, symptoms: const []),
        );
        await CloudGroundTruthService.finishPendingUploads();

        final afterMidCycleSpotting = container.read(periodHistoryProvider).single;
        expect(afterMidCycleSpotting.endDate, day4);
        expect(afterMidCycleSpotting.bleedDurationDays, 4);
      }, () => MockClient((_) async => http.Response('offline', 503)));
    });

    test('editing period start validates endDate and adjacent period overlap', () async {
      await http.runWithClient(() async {
        final c1Start = DateTime(2026, 8, 1);
        final c1End = DateTime(2026, 8, 5);
        final c2Start = DateTime(2026, 8, 29);

        await StorageService.saveProfile(UserProfile(
          id: 'u1',
          name: 'Aria',
          averageCycleLength: 28,
          averagePeriodLength: 5,
          createdAt: c1Start,
        ));
        await StorageService.savePeriodEntry(
          PeriodEntry(id: 'c1', startDate: c1Start, endDate: c1End, bleedDurationDays: 5),
          markStart: true,
        );
        await StorageService.savePeriodEntry(
          PeriodEntry(id: 'c2', startDate: c2Start),
          markStart: true,
        );

        final container = ProviderContainer();
        addTearDown(container.dispose);
        await container.read(periodHistoryProvider.notifier).ready;

        // Moving c2 inside c1's confirmed [Aug 1..Aug 5] bleed must reject cleanly
        expect(
          () => container.read(periodHistoryProvider.notifier).editPeriodEntry('c2', DateTime(2026, 8, 4)),
          throwsStateError,
        );

        // Moving c1 onto existing c2 start date must reject cleanly
        expect(
          () => container.read(periodHistoryProvider.notifier).editPeriodEntry('c1', c2Start),
          throwsStateError,
        );

        // Moving c1 after its own c1End must reject cleanly
        expect(
          () => container.read(periodHistoryProvider.notifier).editPeriodEntry('c1', DateTime(2026, 8, 6)),
          throwsStateError,
        );
      }, () => MockClient((_) async => http.Response('offline', 503)));
    });

    test('invalidateDailyAiCaches clears stale cached advice after cycle mutation', () async {
      await http.runWithClient(() async {
        final today = DateTime.now().toCalendarDate();
        await StorageService.saveProfile(UserProfile(
          id: 'u1',
          name: 'Aria',
          averageCycleLength: 28,
          averagePeriodLength: 5,
          createdAt: today.addCalendarDays(-30),
        ));
        await StorageService.cacheDailyPrescription('sample_rx', '{"headline":"old"}');
        await StorageService.cacheAiResponse('sample_ai', '{"validation":"old"}');
        expect(StorageService.getCachedDailyPrescription('sample_rx'), isNotNull);
        expect(StorageService.getCachedAiResponse('sample_ai'), isNotNull);

        final container = ProviderContainer();
        addTearDown(container.dispose);
        await container.read(periodHistoryProvider.notifier).ready;
        await container.read(periodHistoryProvider.notifier).addPeriodStart(today);
        await CloudGroundTruthService.finishPendingUploads();

        expect(StorageService.getCachedDailyPrescription('sample_rx'), isNull);
        expect(StorageService.getCachedAiResponse('sample_ai'), isNull);
      }, () => MockClient((_) async => http.Response('offline', 503)));
    });

    test('planCycleNotifications produces no future predictions when unanchored or cycle length unknown', () {
      final profile = UserProfile(
        id: 'u1',
        name: 'Aria',
        averageCycleLength: 28,
        averagePeriodLength: 5,
        createdAt: DateTime(2026, 9, 1),
      );
      final unanchoredState = CycleEngine.calculate(profile);
      expect(
        NotificationService.planCycleNotifications(
          unanchoredState,
          now: DateTime(2026, 9, 10, 8),
          isCycleLengthUnknown: false,
          periodSoonEnabled: true,
          phaseChangeEnabled: true,
          pmsEnabled: true,
        ),
        isEmpty,
      );

      final anchored = profile.copyWith(lastPeriodStart: DateTime(2026, 9, 1));
      final anchoredState = CycleEngine.calculate(anchored);
      expect(
        NotificationService.planCycleNotifications(
          anchoredState,
          now: DateTime(2026, 9, 10, 8),
          isCycleLengthUnknown: true,
          periodSoonEnabled: true,
          phaseChangeEnabled: true,
          pmsEnabled: true,
        ),
        isEmpty,
      );
    });

    testWidgets('InsightsScreen + Log Period prevents duplicate period on same date', (tester) async {
      await tester.binding.setSurfaceSize(const Size(412, 915));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await http.runWithClient(() async {
        final today = DateTime.now().toCalendarDate();
        await tester.runAsync(() async {
          await StorageService.saveProfile(UserProfile(
            id: 'u1',
            name: 'Aria',
            averageCycleLength: 28,
            averagePeriodLength: 5,
            lastPeriodStart: today,
            createdAt: today.addCalendarDays(-30),
          ));
          await StorageService.savePeriodEntry(PeriodEntry(id: 'p1', startDate: today), markStart: true);
        });

        await tester.pumpWidget(wrapWithRouter(const InsightsScreen()));
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 120)));
        await tester.pump(const Duration(milliseconds: 500));

        final logPeriodFinder = find.text('+ Log Period');
        await tester.scrollUntilVisible(
          logPeriodFinder,
          300,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.drag(find.byType(Scrollable).first, const Offset(0, -180));
        await tester.pump(const Duration(milliseconds: 200));
        await tester.tap(logPeriodFinder);
        for (int i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }

        // Today is preselected in DatePicker; confirm OK
        final okFinder = find.text('OK');
        expect(okFinder, findsOneWidget);
        await tester.tap(okFinder);
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 120)));
        await tester.pump(const Duration(milliseconds: 200));

        expect(find.textContaining('already recorded'), findsOneWidget);
        await tester.pump(const Duration(seconds: 2));
      }, () => MockClient((_) async => http.Response('offline', 503)));
    });
  });

  group('Pass 6 Whole-Product UI Cohesion & Viewport Sweat Tests', () {
    testWidgets('All key screens render at 360x740 & 412x915 with keyboard insets and zero overflow', (tester) async {
      await runIgnoringMissingFontErrors(() async {
        final today = DateTime.now().toCalendarDate();
        await tester.runAsync(() async {
          await StorageService.saveProfile(UserProfile(
            id: 'u1',
            name: 'Aria',
            averageCycleLength: 28,
            averagePeriodLength: 5,
            lastPeriodStart: today.addCalendarDays(-4),
            createdAt: today.addCalendarDays(-90),
          ));
          await StorageService.savePeriodEntry(
            PeriodEntry(id: 'p1', startDate: today.addCalendarDays(-4)),
            markStart: true,
          );
          await StorageService.saveLogEntry(
            LogEntry(
              id: 'l1',
              date: today,
              mood: MoodLevel.low,
              energyLevel: 3,
              cramps: CrampLevel.mild,
              symptoms: const ['Headache', 'Fatigue'],
            ),
          );
        });

        final screens = <Widget>[
          const HomeScreen(),
          const CalendarScreen(),
          LogScreen(initialDate: today),
          const InsightsScreen(),
          const LunaAiScreen(),
          const MediaQuery(
            data: MediaQueryData(
              size: Size(360, 740),
              viewInsets: EdgeInsets.only(bottom: 260),
            ),
            child: LunaAiScreen(resume: 'true'),
          ),
          const SettingsScreen(),
          const OnboardingScreen(),
          const ComfortScreen(),
          const KnowledgeScreen(),
          const LunaMemoriesScreen(),
        ];

        await http.runWithClient(() async {
          for (final size in [const Size(360, 740), const Size(412, 915)]) {
            await tester.binding.setSurfaceSize(size);
            for (final screen in screens) {
              await tester.pumpWidget(wrapWithRouter(screen));
              await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
              await tester.pump(const Duration(milliseconds: 300));
            }
          }
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(milliseconds: 200));
        }, () => MockClient((_) async => http.Response('offline', 503)));
        await tester.binding.setSurfaceSize(null);
      });
    });

    testWidgets('InsightsScreen surfaces cycleBaselineDriftProvider non-destructively and applies only on explicit tap', (tester) async {
      await runIgnoringMissingFontErrors(() async {
        await tester.binding.setSurfaceSize(const Size(360, 740));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final today = DateTime.now().toCalendarDate();
        await tester.runAsync(() async {
          await StorageService.saveProfile(UserProfile(
            id: 'u1',
            name: 'Aria',
            averageCycleLength: 28,
            averagePeriodLength: 5,
            lastPeriodStart: today.addCalendarDays(-5),
            createdAt: today.addCalendarDays(-180),
          ));
          await StorageService.setCycleLengthCalibrated();
          // 4 starts producing 3 empirical 34-day gaps -> drift suggests 34d vs explicit 28d
          for (int i = 3; i >= 0; i--) {
            final start = today.addCalendarDays(-5 - (i * 34));
            await StorageService.savePeriodEntry(
              PeriodEntry(id: 'drift_$i', startDate: start),
              markStart: true,
            );
          }
        });

        await http.runWithClient(() async {
          await tester.pumpWidget(wrapWithRouter(const InsightsScreen()));
          for (int i = 0; i < 6; i++) {
            await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
            await tester.pump(const Duration(milliseconds: 120));
          }

          // Explicit 28d setting stays intact while drift pill "Use 34d" offers one-tap sync
          expect(StorageService.getProfile()?.averageCycleLength, 28);
          final use34Finder = find.text('Use 34d');
          expect(use34Finder, findsOneWidget);

          await tester.ensureVisible(use34Finder);
          await tester.tap(use34Finder);
          for (int i = 0; i < 4; i++) {
            await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
            await tester.pump(const Duration(milliseconds: 100));
          }

          expect(StorageService.getProfile()?.averageCycleLength, 34);
          expect(find.text('Use 34d'), findsNothing);
        }, () => MockClient((_) async => http.Response('offline', 503)));
      });
    });
  });
}
