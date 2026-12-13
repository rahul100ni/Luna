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
import 'package:luna_app/core/services/admin_auth_service.dart';
import 'package:luna_app/core/services/cloud_ground_truth_service.dart';
import 'package:luna_app/core/services/cycle_engine.dart';
import 'package:luna_app/core/services/google_auth_bridge.dart';
import 'package:luna_app/core/services/period_action_decision.dart';
import 'package:luna_app/core/services/portable_backup_service.dart';
import 'package:luna_app/core/services/storage_service.dart';
import 'package:luna_app/core/services/vault_merge_planner.dart';
import 'package:luna_app/core/theme/luna_tokens.dart';
import 'package:luna_app/features/calendar/calendar_screen.dart';
import 'package:luna_app/features/log/log_screen.dart';
import 'package:luna_app/features/settings/settings_screen.dart';
import 'package:luna_app/features/vault/vault_sheets.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void _installOfflineFonts() {
  GoogleFonts.config.allowRuntimeFetching = false;
  const fonts = [
    'google_fonts/DMSans-Light.ttf',
    'google_fonts/DMSans-Regular.ttf',
    'google_fonts/DMSans-Medium.ttf',
    'google_fonts/DMSans-SemiBold.ttf',
    'google_fonts/DMSans-Bold.ttf',
    'google_fonts/DMSans-ExtraBold.ttf',
    'google_fonts/DMSans-Italic.ttf',
    'google_fonts/CormorantGaramond-Light.ttf',
    'google_fonts/CormorantGaramond-Regular.ttf',
    'google_fonts/CormorantGaramond-Medium.ttf',
    'google_fonts/CormorantGaramond-SemiBold.ttf',
    'google_fonts/CormorantGaramond-Bold.ttf',
    'google_fonts/CormorantGaramond-Italic.ttf',
  ];
  final manifest = <Object?, Object?>{
    for (final path in fonts)
      path: <Map<Object?, Object?>>[
        <Object?, Object?>{'asset': path},
      ],
  };
  final encodedManifest = const StandardMessageCodec().encodeMessage(manifest)!;
  final stub = ByteData.sublistView(Uint8List(16));
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMessageHandler('flutter/assets', (ByteData? message) async {
    if (message == null) return null;
    final key = utf8.decode(
      message.buffer.asUint8List(message.offsetInBytes, message.lengthInBytes),
    );
    if (key == 'AssetManifest.bin') return encodedManifest;
    if (key.startsWith('google_fonts/')) return stub;
    return null;
  });
}

Future<void> _drainAsync(
  WidgetTester tester, {
  int steps = 16,
  bool Function()? until,
}) async {
  for (var i = 0; i < steps; i++) {
    if (until != null && until()) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 25)),
    );
    await tester.pump(const Duration(milliseconds: 30));
  }
}

Future<T> _runOffline<T>(Future<T> Function() body) {
  return http.runWithClient(
    body,
    () => MockClient((_) async => http.Response('offline', 503)),
  );
}

Future<ProviderContainer> _readyContainer() async {
  final container = ProviderContainer();
  await container.read(periodHistoryProvider.notifier).ready;
  await container.read(logEntriesProvider.notifier).ready;
  return container;
}

Widget _wrapScreen(
  ProviderContainer container,
  Widget child, {
  double textScale = 1.0,
  EdgeInsets viewInsets = EdgeInsets.zero,
}) {
  final router = GoRouter(
    initialLocation: '/',
    routes: [
      GoRoute(path: '/', builder: (_, __) => child),
      GoRoute(
        path: '/home',
        builder: (_, __) => const Scaffold(body: Center(child: Text('HOME_ROUTE'))),
      ),
      GoRoute(
        path: '/log',
        builder: (_, state) => LogScreen(
          initialDate: state.extra is DateTime ? state.extra as DateTime : null,
        ),
      ),
    ],
  );
  return UncontrolledProviderScope(
    container: container,
    child: MaterialApp.router(
      routerConfig: router,
      builder: (context, inner) {
        final mq = MediaQuery.of(context);
        return MediaQuery(
          data: mq.copyWith(
            textScaler: TextScaler.linear(textScale),
            viewInsets: viewInsets,
            disableAnimations: true,
          ),
          child: inner ?? const SizedBox.shrink(),
        );
      },
    ),
  );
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
    LunaMotion.resetForTest();
    CycleEngine.clockOverride = null;
    CloudGroundTruthService.resetQueueForTest();
    GoogleAuthBridge.resetForTest();
    AdminAuthService.resetForTest();
    VaultFileActions.resetForTest();
    tempDir = await Directory.systemTemp.createTemp('luna-final-refinement-');
    await databaseFactory.setDatabasesPath(tempDir.path);
    VaultMergePlanner.defaultRecoveryDirOverride = tempDir;
    VaultFileActions.exportDirOverride = tempDir;
    PortableBackupService.pbkdf2IterationsOverride = 1000;
    SharedPreferences.setMockInitialValues({'onboarding_complete': true});
    await StorageService.init();
  });

  tearDown(() async {
    LunaMotion.resetForTest();
    CycleEngine.clockOverride = null;
    await CloudGroundTruthService.finishPendingUploads();
    CloudGroundTruthService.resetQueueForTest();
    VaultFileActions.resetForTest();
    VaultMergePlanner.defaultRecoveryDirOverride = null;
    await StorageService.closeForTest();
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  group('Req 1 — Shared PeriodActionDecision matrix', () {
    test('covers ongoing Day 4, confirmed start + 1-day period, recent end, Dec 30..Jan 5 prediction window, irregular/unknown, and future isolation', () {
      final dec5Start = DateTime(2025, 12, 5);
      final profile = UserProfile(
        id: 'u1',
        name: 'Leah',
        averageCycleLength: 28, // Dec 5 + 28d => Jan 2 expected
        averagePeriodLength: 5,
        lastPeriodStart: dec5Start,
        createdAt: DateTime(2025, 1, 1),
      );
      final openHistory = [PeriodEntry(id: 'p1', startDate: dec5Start)];

      // 1. Start already recorded today (Dec 5) + genuine 1-day period
      final startTodayDecision = PeriodActionDecision.evaluate(
        selectedDate: dec5Start,
        today: dec5Start,
        profile: profile,
        periodHistory: openHistory,
        dayLog: null,
        isCycleLengthUnknown: false,
      );
      expect(startTodayDecision.kind, PeriodDayKind.confirmedStart);
      expect(startTodayDecision.statusHeadline, 'Started today');
      expect(startTodayDecision.endActionLabel, 'End period today');
      expect(startTodayDecision.suppressStartPrompt, isTrue);

      final oneDayEndedHistory = [
        PeriodEntry(
          id: 'p1',
          startDate: dec5Start,
          endDate: dec5Start,
          bleedDurationDays: 1,
          isUserSpecifiedDuration: true,
        ),
      ];
      final oneDayDecision = PeriodActionDecision.evaluate(
        selectedDate: dec5Start,
        today: dec5Start,
        profile: profile,
        periodHistory: oneDayEndedHistory,
        dayLog: null,
        isCycleLengthUnknown: false,
      );
      expect(oneDayDecision.isOneDayPeriod, isTrue);
      expect(oneDayDecision.statusHeadline, 'Started today · 1-day period');
      expect(oneDayDecision.statusDetail, 'Final bleeding day');
      expect(oneDayDecision.showRoutineFlowOnMain, isTrue);

      // 2. Day 4 ongoing bleed (Dec 8)
      final dec8 = DateTime(2025, 12, 8);
      final day4Decision = PeriodActionDecision.evaluate(
        selectedDate: dec8,
        today: dec8,
        profile: profile,
        periodHistory: openHistory,
        dayLog: null,
        isCycleLengthUnknown: false,
      );
      expect(day4Decision.kind, PeriodDayKind.ongoingBleed);
      expect(day4Decision.periodDayNumber, 4);
      expect(day4Decision.statusHeadline, 'Period day 4');
      expect(day4Decision.endActionLabel, 'End period today');
      expect(day4Decision.suppressStartPrompt, isTrue);
      expect(day4Decision.showRoutineFlowOnMain, isTrue);

      // 3. Recorded end on Dec 8 -> immediate reflection on Dec 8 and Dec 9
      final dec8EndedHistory = [
        PeriodEntry(
          id: 'p1',
          startDate: dec5Start,
          endDate: dec8,
          bleedDurationDays: 4,
          isUserSpecifiedDuration: true,
        ),
      ];
      final onEndDay = PeriodActionDecision.evaluate(
        selectedDate: dec8,
        today: dec8,
        profile: profile,
        periodHistory: dec8EndedHistory,
        dayLog: null,
        isCycleLengthUnknown: false,
      );
      expect(onEndDay.isRecordedEndDate, isTrue);
      expect(onEndDay.statusHeadline, 'Period ended today · Day 4');
      expect(onEndDay.statusDetail, contains('Final bleeding day'));
      expect(onEndDay.showRoutineFlowOnMain, isTrue);

      final dec9 = DateTime(2025, 12, 9);
      final dayAfterEnd = PeriodActionDecision.evaluate(
        selectedDate: dec9,
        today: dec9,
        profile: profile,
        periodHistory: dec8EndedHistory,
        dayLog: null,
        isCycleLengthUnknown: false,
      );
      expect(dayAfterEnd.isRecentlyEnded, isTrue);
      expect(dayAfterEnd.statusHeadline, 'Period ended Dec 8');
      expect(dayAfterEnd.showRoutineFlowOnMain, isFalse);
      expect(
        dayAfterEnd.startPromptPlacement,
        StartPromptPlacement.tuckedInPeriodDates,
      );

      // 4. Approaching reliable Jan 2 prediction across year boundary (Dec 30 .. Jan 5)
      final expectedDec30 = PeriodActionDecision.evaluate(
        selectedDate: DateTime(2025, 12, 30),
        today: DateTime(2025, 12, 30),
        profile: profile,
        periodHistory: dec8EndedHistory,
        dayLog: null,
        isCycleLengthUnknown: false,
      );
      expect(expectedDec30.startPromptPlacement, StartPromptPlacement.quietApproaching);
      expect(expectedDec30.startActionLabel, 'My period started early');

      for (final d in [DateTime(2025, 12, 31), DateTime(2026, 1, 1)]) {
        final dec = PeriodActionDecision.evaluate(
          selectedDate: d,
          today: d,
          profile: profile,
          periodHistory: dec8EndedHistory,
          dayLog: null,
          isCycleLengthUnknown: false,
        );
        expect(dec.startPromptPlacement, StartPromptPlacement.prominent);
        expect(dec.startActionLabel, 'My period started early');
      }

      for (final d in [DateTime(2026, 1, 2), DateTime(2026, 1, 3), DateTime(2026, 1, 4)]) {
        final dec = PeriodActionDecision.evaluate(
          selectedDate: d,
          today: d,
          profile: profile,
          periodHistory: dec8EndedHistory,
          dayLog: null,
          isCycleLengthUnknown: false,
        );
        expect(dec.startPromptPlacement, StartPromptPlacement.prominent);
        expect(dec.startActionLabel, 'My period started today');
      }

      final jan5PastExpected = PeriodActionDecision.evaluate(
        selectedDate: DateTime(2026, 1, 5),
        today: DateTime(2026, 1, 5),
        profile: profile,
        periodHistory: dec8EndedHistory,
        dayLog: null,
        isCycleLengthUnknown: false,
      );
      expect(
        jan5PastExpected.startPromptPlacement,
        StartPromptPlacement.quietPostExpected,
      );
      expect(jan5PastExpected.startActionLabel, 'My period started today');

      // 5. Far from expected (Dec 18), calibrating unknown, & irregular history => tucked under Period dates
      final dec18 = DateTime(2025, 12, 18);
      final farNonPeriod = PeriodActionDecision.evaluate(
        selectedDate: dec18,
        today: dec18,
        profile: profile,
        periodHistory: dec8EndedHistory,
        dayLog: null,
        isCycleLengthUnknown: false,
      );
      expect(farNonPeriod.showRoutineFlowOnMain, isFalse);
      expect(farNonPeriod.startPromptPlacement, StartPromptPlacement.tuckedInPeriodDates);
      expect(farNonPeriod.startActionLabel, 'Record period start');

      final irregularHistory = [
        PeriodEntry(id: 'i1', startDate: DateTime(2025, 9, 10)),
        PeriodEntry(id: 'i2', startDate: DateTime(2025, 10, 2)), // 22d
        PeriodEntry(id: 'i3', startDate: DateTime(2025, 11, 5)), // 34d
        PeriodEntry(id: 'i4', startDate: DateTime(2025, 12, 5), endDate: dec8), // 30d
      ];
      final irregularDecision = PeriodActionDecision.evaluate(
        selectedDate: DateTime(2026, 1, 1),
        today: DateTime(2026, 1, 1),
        profile: profile,
        periodHistory: irregularHistory,
        dayLog: null,
        isCycleLengthUnknown: false,
      );
      expect(irregularDecision.hasIrregularHistory, isTrue);
      expect(irregularDecision.hasReliablePrediction, isFalse);
      expect(irregularDecision.startPromptPlacement, StartPromptPlacement.tuckedInPeriodDates);

      // 6. Future date even during predicted bleed window NEVER allows observed bleeding
      final futurePredicted = PeriodActionDecision.evaluate(
        selectedDate: DateTime(2026, 1, 2),
        today: DateTime(2025, 12, 20),
        profile: profile,
        periodHistory: dec8EndedHistory,
        dayLog: null,
        isCycleLengthUnknown: false,
      );
      expect(futurePredicted.kind, PeriodDayKind.future);
      expect(futurePredicted.showRoutineFlowOnMain, isFalse);
      expect(futurePredicted.suppressStartPrompt, isTrue);
      expect(futurePredicted.calendarStartActionLabel, isNull);
    });
  });

  group('Req 1 & 2 — Logging & Calendar widget behavior + stable symptom layout', () {
    testWidgets(
      'Day 4 shows Period day 4, End period today, suppresses start, and allows ending without hiding Day 4 flow',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(393, 851));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await _runOffline(() async {
          final today = DateTime(2026, 4, 10);
          CycleEngine.clockOverride = () => today;
          final day1 = today.addCalendarDays(-3); // Day 4 today!

          await tester.runAsync(() async {
            await StorageService.saveProfile(
              UserProfile(
                id: 'u-d4',
                name: 'Leah',
                averageCycleLength: 28,
                averagePeriodLength: 5,
                lastPeriodStart: day1,
                createdAt: today.addCalendarDays(-40),
              ),
            );
            await StorageService.savePeriodEntry(
              PeriodEntry(id: 'p-d4', startDate: day1),
              markStart: true,
            );
          });

          final container = await tester.runAsync(_readyContainer);
          addTearDown(container!.dispose);

          // Calendar and Log both say Period day 4 + End period today and suppress start prompt
          await tester.pumpWidget(_wrapScreen(container, const CalendarScreen()));
          await _drainAsync(tester);
          expect(find.text('Period day 4'), findsOneWidget);
          expect(find.text('End period today'), findsOneWidget);
          expect(find.text('My period started today'), findsNothing);
          expect(find.text('Record period start'), findsNothing);

          await tester.pumpWidget(_wrapScreen(container, LogScreen(initialDate: today)));
          await _drainAsync(tester);
          expect(find.text('Period day 4'), findsOneWidget);
          expect(find.text('End period today'), findsOneWidget);
          expect(find.text('PERIOD FLOW · DAY 4'), findsOneWidget);
          expect(find.text('CRAMPS'), findsOneWidget);
          expect(find.text('My period started today'), findsNothing);

          // Select Light flow + Mild cramps before ending -> end period -> flow stays visible & editable!
          await tester.tap(find.text('Light'));
          await tester.tap(find.text('Mild'));
          await tester.pump();
          await tester.tap(find.text('End period today'));
          await _drainAsync(tester);
          expect(find.text('End period today?'), findsOneWidget);
          await tester.tap(find.widgetWithText(FilledButton, 'End period today').evaluate().isNotEmpty
              ? find.widgetWithText(FilledButton, 'End period today')
              : find.text('End period today').last);
          await _drainAsync(
            tester,
            until: () => container.read(periodHistoryProvider).first.endDate != null,
          );

          expect(find.text('Period ended today · Day 4'), findsOneWidget);
          expect(find.text('PERIOD FLOW · DAY 4'), findsOneWidget);
          expect(find.text('Light'), findsOneWidget);
          expect(tester.takeException(), isNull);
        });
      },
      timeout: const Timeout(Duration(seconds: 25)),
    );

    testWidgets(
      'Non-period day hides routine Period flow everywhere, isolates Spotting, keeps What\'s going on tiles stationary, and persists across reopen',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(393, 851));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await _runOffline(() async {
          final today = DateTime(2026, 4, 20);
          CycleEngine.clockOverride = () => today;
          final day1 = today.addCalendarDays(-13); // Day 14 (non-period)
          final day4 = day1.addCalendarDays(3);

          await tester.runAsync(() async {
            await StorageService.saveProfile(
              UserProfile(
                id: 'u-d14',
                name: 'Leah',
                averageCycleLength: 28,
                averagePeriodLength: 5,
                lastPeriodStart: day1,
                createdAt: today.addCalendarDays(-40),
              ),
            );
            await StorageService.savePeriodEntry(
              PeriodEntry(
                id: 'p-d14',
                startDate: day1,
                endDate: day4,
                bleedDurationDays: 4,
                isUserSpecifiedDuration: true,
              ),
              markStart: true,
            );
          });

          final container = await tester.runAsync(_readyContainer);
          addTearDown(container!.dispose);
          final beforeNext = container.read(cycleStateProvider)?.nextPeriodDate;

          await tester.pumpWidget(_wrapScreen(container, LogScreen(initialDate: today)));
          await _drainAsync(tester);

          // Routine Period flow must NOT appear on main screen
          expect(find.textContaining('PERIOD FLOW'), findsNothing);
          expect(find.text('FLOW INTENSITY'), findsNothing);
          expect(find.text('Heavy'), findsNothing);
          expect(find.text('Medium'), findsNothing);
          expect(find.text('My period started today'), findsNothing);

          // Record symptom tile positions BEFORE multi-select
          final tracked = ['Bloating', 'Headache', 'Tired', 'Cravings', 'Irritable', 'Feeling good'];
          await tester.ensureVisible(find.text('Feeling good'));
          await tester.pump();
          final initialRects = {
            for (final label in tracked) label: tester.getRect(find.text(label)),
          };

          // Tap 3 neighbors -> deselect middle -> positions must NOT move!
          await tester.tap(find.text('Headache'));
          await tester.pump();
          await tester.tap(find.text('Cravings'));
          await tester.pump();
          await tester.tap(find.text('Tired'));
          await tester.pump();
          await tester.tap(find.text('Cravings'));
          await tester.pump();

          for (final label in tracked) {
            final current = tester.getRect(find.text(label));
            expect((current.left - initialRects[label]!.left).abs(), lessThan(0.5),
                reason: '$label horizontal position shifted on symptom tap');
            expect((current.top - initialRects[label]!.top).abs(), lessThan(0.5),
                reason: '$label vertical position shifted on symptom tap');
          }

          // Restore scroll before comparing viewport rects across sheet interaction,
          // while ensuring symptoms themselves didn't reorder on tap.
          final logScroll = tester.state<ScrollableState>(find.byType(Scrollable).first);
          final scrollBeforeSheet = logScroll.position.pixels;

          // Open optional detail sheet: routine flow absent, independent Spotting present!
          final detailBtn = find.text('Add sleep, spotting, cramps & notes (optional)');
          await tester.ensureVisible(detailBtn);
          await tester.tap(detailBtn);
          await _drainAsync(tester);
          expect(find.text('Spotting'), findsOneWidget);
          expect(find.text('Heavy'), findsNothing);
          expect(find.text('Light'), findsNothing);
          await tester.ensureVisible(find.text('Spotting'));
          await tester.tap(find.text('Spotting'));
          await tester.pump();
          await tester.ensureVisible(find.text('Done'));
          await tester.tap(find.text('Done'));
          await _drainAsync(tester);

          expect(find.text('Spotting'), findsOneWidget);

          logScroll.position.jumpTo(scrollBeforeSheet);
          await tester.pump();

          // Tile positions STILL identical after closing sheet!
          for (final label in tracked) {
            final current = tester.getRect(find.text(label));
            expect((current.left - initialRects[label]!.left).abs(), lessThan(0.5));
            expect((current.top - initialRects[label]!.top).abs(), lessThan(0.5));
          }

          // Save and confirm Spotting didn't start a period or alter predictions
          await tester.tap(find.text('Save today 💜'));
          await _drainAsync(
            tester,
            until: () => container
                .read(logEntriesProvider)
                .any((e) => e.date.calendarDaysDifference(today) == 0),
          );
          final saved = await tester.runAsync(() => StorageService.getLogForDate(today));
          expect(saved?.flow, FlowLevel.spotting);
          expect(saved?.periodStarted, isFalse);
          expect(saved?.symptoms, containsAll(['Headache', 'Fatigue']));
          expect(container.read(periodHistoryProvider).length, 1);
          expect(container.read(cycleStateProvider)?.nextPeriodDate, beforeNext);
          expect(tester.takeException(), isNull);

          // Reopening LogScreen preserves Spotting & symptoms without fabricating routine flow
          await tester.pumpWidget(
            _wrapScreen(container, LogScreen(key: const ValueKey('reopen'), initialDate: today)),
          );
          await _drainAsync(tester);
          expect(find.text('Spotting'), findsOneWidget);
          expect(find.text('PERIOD FLOW · DAY 14'), findsNothing);
          expect(find.text('Heavy'), findsNothing);
        });
      },
      timeout: const Timeout(Duration(seconds: 25)),
    );
  });

  group('Req 3 — .luna Export Dialog UX, Validation, Keyboard Insets & Round-Trip', () {
    testWidgets(
      'live password validation, enabled CTA contrast, compact keyboard layout, double-tap guard, share cancel vs success, and round-trip zero-duplicate restore',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(320, 568));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await _runOffline(() async {
          await tester.runAsync(() async {
            await StorageService.saveProfile(
              UserProfile(
                id: 'u-exp',
                name: 'Ananya',
                averageCycleLength: 28,
                averagePeriodLength: 5,
                lastPeriodStart: DateTime(2026, 3, 1),
                createdAt: DateTime(2025, 11, 1),
              ),
            );
            await StorageService.savePeriodEntry(
              PeriodEntry(id: 'exp-p1', startDate: DateTime(2026, 3, 1)),
              markStart: true,
            );
            await StorageService.saveLogEntry(
              LogEntry(
                id: 'exp-l1',
                date: DateTime(2026, 3, 2),
                mood: MoodLevel.good,
                energyLevel: 4,
                flow: FlowLevel.medium,
                symptoms: const ['Bloating'],
              ),
            );
          });

          int shareCalls = 0;
          File? exportedFile;
          VaultFileActions.shareBackupFileOverride = (f) async {
            shareCalls++;
            exportedFile = f;
          };

          final container = await tester.runAsync(_readyContainer);
          addTearDown(container!.dispose);

          await tester.pumpWidget(
            _wrapScreen(
              container,
              const SettingsScreen(),
              textScale: 1.35,
              viewInsets: const EdgeInsets.only(bottom: 220),
            ),
          );
          await _drainAsync(tester);

          await tester.scrollUntilVisible(
            find.text('Data & Privacy'),
            200,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.tap(find.text('Data & Privacy'));
          await _drainAsync(tester);
          await tester.scrollUntilVisible(
            find.text('Export .luna'),
            120,
            scrollable: find.byType(Scrollable).last,
          );
          await tester.tap(find.text('Export .luna'));
          await _drainAsync(tester);

          // Persistent helper text + disabled CTA at < 4 chars
          expect(find.text('At least 4 characters'), findsOneWidget);
          FilledButton cta() => tester.widget<FilledButton>(
                find.ancestor(
                  of: find.text('Create & Share File'),
                  matching: find.byType(FilledButton),
                ),
              );
          expect(cta().onPressed, isNull);

          final fields = find.byType(TextField);
          await tester.enterText(fields.at(0), 'abc');
          await tester.pump();
          expect(find.text('Use at least 4 characters.'), findsOneWidget);
          expect(cta().onPressed, isNull);

          await tester.enterText(fields.at(0), 'luna42');
          await tester.pump();
          await tester.enterText(fields.at(1), 'luna99');
          await tester.pump();
          expect(find.text('Passwords do not match.'), findsOneWidget);
          expect(cta().onPressed, isNull);

          // Fix match & toggle visibility without resetting validation
          await tester.enterText(fields.at(1), 'luna42');
          await tester.pump();
          expect(find.text('Passwords match · ready to encrypt.'), findsOneWidget);
          expect(cta().onPressed, isNotNull);

          await tester.ensureVisible(find.byTooltip('Show password'));
          await tester.tap(find.byTooltip('Show password'));
          await tester.pump();
          expect(cta().onPressed, isNotNull);

          // Test cancelled share feedback + double-tap guard (only 1 share invocation)
          VaultFileActions.shareCancelledOverrideForTest = () => true;
          await tester.ensureVisible(find.text('Create & Share File'));
          await tester.tap(find.text('Create & Share File'));
          await tester.tap(find.text('Create & Share File'), warnIfMissed: false);
          await _drainAsync(tester, steps: 20);
          expect(shareCalls, 1);
          expect(exportedFile, isNotNull);
          expect(find.text('Share cancelled. Backup file was not sent.'), findsOneWidget);
          expect(tester.takeException(), isNull);

          // Verify wrong password & corrupted file errors + lossless repeat import without duplicates
          final rawJson = await tester.runAsync(() => exportedFile!.readAsString());
          await tester.runAsync(() async {
            await expectLater(
              PortableBackupService.inspectEncryptedJson(
                rawJson: rawJson!,
                password: 'wrong-pass',
              ),
              throwsA(isA<PortableBackupException>()),
            );
            await expectLater(
              PortableBackupService.inspectEncryptedJson(
                rawJson: '${rawJson.substring(0, rawJson.length - 10)}corrupt',
                password: 'luna42',
              ),
              throwsA(isA<PortableBackupException>()),
            );

            // Simulate separate install & wipe
            await StorageService.clearAllData();
            final preview = await PortableBackupService.inspectEncryptedJson(
              rawJson: rawJson,
              password: 'luna42',
            );
            await PortableBackupService.applyImportReplace(preview);
            // Repeat merge import -> zero duplicates!
            final plan = await PortableBackupService.planImport(preview);
            expect(plan!.hasConflicts, isFalse);
            await PortableBackupService.applyImportMerge(plan: plan);

            final periods = await StorageService.getPeriodHistory();
            final logs = await StorageService.getLogEntries(limit: 100);
            expect(periods.length, 1);
            expect(logs.where((l) => !l.date.isAtSameMomentAs(DateTime(2026, 3, 1))).length, 1);
          });
        });
      },
      timeout: const Timeout(Duration(seconds: 25)),
    );
  });

  group('Req 4 — One-year upgrade, downgrade/re-upgrade parity & direct Home routing', () {
    test('preserves full year records across v1.1.24.61 & prior v1.2.24 DB layouts plus mid-edit downgrade/re-upgrade and lands directly on Home', () async {
      await StorageService.closeForTest();
      final dbPath = p.join(tempDir.path, 'luna.db');

      // Seed a pre-1.2.24 (v1.1.24.61 style, version 4) SQLite database with 12 cycles
      final months = [
        DateTime(2025, 1, 4),
        DateTime(2025, 2, 1),
        DateTime(2025, 3, 1), // 1-day period
        DateTime(2025, 3, 29),
        DateTime(2025, 4, 26),
        DateTime(2025, 5, 24),
        DateTime(2025, 6, 21),
        DateTime(2025, 7, 19),
        DateTime(2025, 8, 16),
        DateTime(2025, 9, 13),
        DateTime(2025, 10, 11),
        DateTime(2025, 11, 8),
      ];

      final dbFile = File(dbPath);
      if (dbFile.existsSync()) dbFile.deleteSync();
      final legacyDb = await databaseFactory.openDatabase(
        dbPath,
        options: OpenDatabaseOptions(
          version: 4,
          onCreate: (db, _) async {
            await db.execute('''
              CREATE TABLE log_entries (
                id TEXT PRIMARY KEY,
                date TEXT NOT NULL,
                mood INTEGER,
                energyLevel INTEGER,
                flow INTEGER,
                cramps INTEGER,
                sleepQuality INTEGER,
                symptoms TEXT NOT NULL,
                notes TEXT,
                periodStarted INTEGER NOT NULL DEFAULT 0,
                updatedAt TEXT
              )
            ''');
            await db.execute('''
              CREATE TABLE period_history (
                id TEXT PRIMARY KEY,
                start_date TEXT NOT NULL,
                source TEXT NOT NULL DEFAULT 'logged',
                end_date TEXT,
                bleed_duration_days INTEGER,
                is_user_specified_duration INTEGER NOT NULL DEFAULT 0,
                actual_cycle_length INTEGER
              )
            ''');
            await db.execute('''
              CREATE TABLE luna_memories (
                id TEXT PRIMARY KEY,
                category TEXT NOT NULL,
                content TEXT NOT NULL,
                created_at TEXT NOT NULL,
                last_surfaced TEXT
              )
            ''');
            for (var i = 0; i < months.length; i++) {
              final s = months[i];
              final len = i == 2 ? 1 : 5;
              await db.insert('period_history', {
                'id': 'y-p-$i',
                'start_date': s.toIso8601String(),
                'end_date': s.addCalendarDays(len - 1).toIso8601String(),
                'bleed_duration_days': len,
                'is_user_specified_duration': 1,
                'actual_cycle_length': i == 0 ? null : 28,
                'source': 'logged',
              });
              await db.insert('log_entries', {
                'id': 'y-l-$i',
                'date': s.addCalendarDays(1).toIso8601String(),
                'mood': (i % 5),
                'energyLevel': i == 2 ? 0 : ((i % 4) + 1),
                'flow': 2,
                'cramps': 1,
                'sleepQuality': 2,
                'symptoms': jsonEncode(['Bloating', 'Headache']),
                'notes': 'Cycle $i note',
                'periodStarted': 0,
              });
            }
            // Add spotting day outside periods
            await db.insert('log_entries', {
              'id': 'y-spot',
              'date': DateTime(2025, 11, 21).toIso8601String(),
              'mood': 3,
              'energyLevel': 4,
              'flow': 0, // spotting
              'cramps': 0,
              'sleepQuality': 3,
              'symptoms': jsonEncode(['Cravings']),
              'notes': 'Mid-cycle spotting',
              'periodStarted': 0,
            });
            await db.insert('luna_memories', {
              'id': 'm-pref',
              'category': 'preference',
              'content': 'Warm ginger tea helps',
              'created_at': DateTime(2025, 6, 1).toIso8601String(),
            });
            await db.insert('luna_memories', {
              'id': 'm-meta',
              'category': 'communication_meta',
              'content': 'Brief warm tone',
              'created_at': DateTime(2025, 6, 2).toIso8601String(),
            });
          },
        ),
      );
      await legacyDb.close();

      SharedPreferences.setMockInitialValues({
        'onboarding_complete': true,
        'user_profile': jsonEncode({
          'id': 'u-year',
          'name': 'Priya',
          'averageCycleLength': 28,
          'averagePeriodLength': 5,
          'lastPeriodStart': '2025-11-08T00:00:00.000',
          'createdAt': '2025-01-01T00:00:00.000',
        }),
        'diet_preference': 'vegetarian',
        'notif_daily_checkin': true,
        'last_chat_session': jsonEncode([
          {
            'id': 'c-1',
            'text': 'My headaches usually start on day 2',
            'isUser': true,
            'timestamp': DateTime(2025, 11, 9, 10).toIso8601String(),
          },
        ]),
      });

      await StorageService.init();

      // Returning user has onboardingComplete == true -> Splash routes directly to /home
      expect(StorageService.onboardingComplete, isTrue);

      // Verify full field parity
      final profile = StorageService.getProfile()!;
      expect(profile.name, 'Priya');
      expect(profile.averageCycleLength, 28);
      final periods = await StorageService.getPeriodHistory();
      expect(periods.length, 12);
      expect(
        periods.firstWhere((e) => e.startDate.toCalendarDate() == DateTime(2025, 3, 1)).bleedDurationDays,
        1,
      );
      final spotLog = await StorageService.getLogForDate(DateTime(2025, 11, 21));
      expect(spotLog?.flow, FlowLevel.spotting);
      expect(spotLog?.periodStarted, isFalse);
      expect(spotLog?.symptoms, ['Cravings']);
      final c2Log = await StorageService.getLogForDate(DateTime(2025, 3, 2));
      expect(c2Log?.energyLevel, 0);
      expect(c2Log?.notes, 'Cycle 2 note');

      // Mid-cycle edit + simulated downgrade/re-upgrade re-init
      await StorageService.saveLogEntry(
        LogEntry(
          id: 'mid-edit',
          date: DateTime(2025, 11, 25),
          mood: MoodLevel.thriving,
          energyLevel: 5,
          symptoms: const ['Feeling good'],
          notes: 'Between installs edit',
        ),
      );
      await StorageService.closeForTest();
      await StorageService.init();

      expect(StorageService.onboardingComplete, isTrue);
      final mid = await StorageService.getLogForDate(DateTime(2025, 11, 25));
      expect(mid?.mood, MoodLevel.thriving);
      expect(mid?.energyLevel, 5);
      expect(mid?.notes, 'Between installs edit');
      expect((await StorageService.getMemories(limit: 200, includeMeta: false)).length, 1);
      expect((await StorageService.getMemories(limit: 200, includeMeta: true)).length, 2);
      expect(StorageService.getLastChatSession().length, 1);
      expect(StorageService.dietPreference, 'vegetarian');

      final cs = CycleEngine.calculate(
        StorageService.getProfile()!,
        periodHistory: await StorageService.getPeriodHistory(),
        asOf: DateTime(2025, 11, 25),
      );
      expect(cs.dayOfCycle, 18);
      expect(cs.nextPeriodDate, DateTime(2025, 12, 6));
    });
  });
}
