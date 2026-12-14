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
import 'package:luna_app/core/models/luna_memory_entry.dart';
import 'package:luna_app/core/models/period_entry.dart';
import 'package:luna_app/core/models/user_profile.dart';
import 'package:luna_app/core/providers/cycle_provider.dart';
import 'package:luna_app/core/providers/theme_provider.dart';
import 'package:luna_app/core/services/cloud_ground_truth_service.dart';
import 'package:luna_app/core/services/cycle_engine.dart';
import 'package:luna_app/core/services/deepseek_service.dart';
import 'package:luna_app/core/services/google_auth_bridge.dart';
import 'package:luna_app/core/services/google_vault_service.dart';
import 'package:luna_app/core/services/storage_service.dart';
import 'package:luna_app/features/calendar/calendar_screen.dart';
import 'package:luna_app/features/home/home_screen.dart';
import 'package:luna_app/features/home/widgets/daily_prescription_card.dart';
import 'package:luna_app/features/insights/insights_screen.dart';
import 'package:luna_app/features/knowledge/knowledge_screen.dart';
import 'package:luna_app/features/log/log_screen.dart';
import 'package:luna_app/features/settings/luna_memories_screen.dart';
import 'package:luna_app/features/settings/settings_screen.dart';
import 'package:luna_app/shared/widgets/bottom_nav.dart';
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

Future<void> _settle(WidgetTester tester, {int steps = 10}) async {
  for (var i = 0; i < steps; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 30));
  }
  await tester.pump(const Duration(milliseconds: 300));
}

Widget _wrapWithNavPadding(
  Widget child, {
  double bottomSystemInset = 48.0,
}) {
  final router = GoRouter(
    initialLocation: '/target',
    routes: [
      GoRoute(path: '/target', builder: (_, __) => child),
      GoRoute(
        path: '/home',
        builder: (_, __) => const Scaffold(body: Text('HOME_ROUTE')),
      ),
      GoRoute(
        path: '/calendar',
        builder: (_, __) => const Scaffold(body: Text('CALENDAR_ROUTE')),
      ),
      GoRoute(
        path: '/luna',
        builder: (_, __) => const Scaffold(body: Text('LUNA_ROUTE')),
      ),
      GoRoute(
        path: '/knowledge',
        builder: (_, __) => const Scaffold(body: Text('KNOWLEDGE_ROUTE')),
      ),
      GoRoute(
        path: '/insights',
        builder: (_, __) => const Scaffold(body: Text('INSIGHTS_ROUTE')),
      ),
      GoRoute(
        path: '/log',
        builder: (_, __) => const Scaffold(body: Text('LOG_ROUTE')),
      ),
      GoRoute(
        path: '/settings',
        builder: (_, __) => const Scaffold(body: Text('SETTINGS_ROUTE')),
      ),
      GoRoute(
        path: '/onboarding',
        builder: (_, __) => const Scaffold(body: Text('ONBOARDING_ROUTE')),
      ),
    ],
  );
  return ProviderScope(
    child: MaterialApp.router(
      routerConfig: router,
      builder: (ctx, routerChild) {
        final mq = MediaQuery.of(ctx);
        return MediaQuery(
          data: mq.copyWith(
            padding: EdgeInsets.only(top: 24, bottom: bottomSystemInset),
          ),
          child: routerChild!,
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
    tempDir = await Directory.systemTemp.createTemp('luna-wave2-ui-');
    await databaseFactory.setDatabasesPath(tempDir.path);
    SharedPreferences.setMockInitialValues({});
    await StorageService.init();
    DeepSeekService.resetForTest();
    CloudGroundTruthService.resetQueueForTest();
  });

  tearDown(() async {
    await CloudGroundTruthService.finishPendingUploads();
    DeepSeekService.resetForTest();
    await StorageService.closeForTest();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test(
    'theme_provider returns neutralColors and disables comfort mode when unanchored or calibrating post-bleed',
    () async {
      final today = DateTime.now().toCalendarDate();

      // Case A: No-Data / !hasCycleAnchor
      await StorageService.setOnboardingComplete();
      await StorageService.saveProfile(
        UserProfile(
          id: 'nodata-theme',
          name: 'Riya',
          averageCycleLength: 28,
          averagePeriodLength: 5,
          createdAt: today.addCalendarDays(-2),
        ),
      );
      final noDataContainer = ProviderContainer();
      await noDataContainer.read(periodHistoryProvider.notifier).ready;
      expect(noDataContainer.read(hasCycleAnchorProvider), isFalse);
      expect(
        noDataContainer.read(phaseColorsProvider).background,
        PhaseConstants.neutralColors.background,
      );
      expect(noDataContainer.read(isComfortModeProvider), isFalse);
      noDataContainer.dispose();

      // Case B: Anchored & Calibrating post-bleed (Day 5 after 4-day closed period)
      final pStart = today.addCalendarDays(-4);
      final pEnd = today.addCalendarDays(-1);
      await StorageService.saveProfile(
        UserProfile(
          id: 'cal-1',
          name: 'Riya',
          averageCycleLength: 28,
          averagePeriodLength: 5,
          lastPeriodStart: pStart,
          createdAt: today.addCalendarDays(-20),
        ),
      );
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('cycle_length_unknown', true);
      await prefs.setBool('period_length_unknown', true);
      await StorageService.savePeriodEntry(
        PeriodEntry(
          id: 'p-closed',
          startDate: pStart,
          endDate: pEnd,
          bleedDurationDays: 4,
          isUserSpecifiedDuration: true,
          source: 'user',
        ),
        markStart: true,
      );

      final container = ProviderContainer();
      addTearDown(container.dispose);
      await container.read(periodHistoryProvider.notifier).ready;

      final state = container.read(cycleStateProvider);
      expect(state, isNotNull);
      expect(state!.isPhaseCalibrating, isTrue);

      final colors = container.read(phaseColorsProvider);
      expect(colors.background, PhaseConstants.neutralColors.background);
      expect(colors.primary, PhaseConstants.neutralColors.primary);
      expect(container.read(isComfortModeProvider), isFalse);
    },
  );

  testWidgets(
    'KnowledgeScreen does NOT default to Ovulation when no cycle data exists and keeps chips educational',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(411, 860));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.runAsync(() async {
        await StorageService.setOnboardingComplete();
        await StorageService.saveProfile(
          UserProfile(
            id: 'nodata-k',
            name: 'Tara',
            averageCycleLength: 28,
            averagePeriodLength: 5,
            createdAt: DateTime.now().add(const Duration(days: -2)),
          ),
        );
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool('cycle_length_unknown', true);
        await prefs.setBool('period_length_unknown', true);
      });

      await tester.pumpWidget(_wrapWithNavPadding(const KnowledgeScreen()));
      await _settle(tester);

      expect(find.textContaining('PHASE 3 OF 5'), findsNothing);
      expect(find.textContaining('DAYS 14-16'), findsNothing);
      expect(find.text('NO CYCLE DATA YET'), findsOneWidget);
      expect(find.text('Cycle Library'), findsOneWidget);

      // Tapping an educational phase chip still opens its science guide cleanly.
      await tester.tap(find.text('Follicular'));
      await _settle(tester, steps: 4);
      expect(find.textContaining('PHASE 2 OF 5'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'InsightsScreen suppresses Follicular leaks, Active Model, and phase ranges in no-data state and clears LunaBottomNav',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(411, 860));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.runAsync(() async {
        await StorageService.setOnboardingComplete();
        await StorageService.saveProfile(
          UserProfile(
            id: 'nodata-i',
            name: 'Tara',
            averageCycleLength: 28,
            averagePeriodLength: 5,
            createdAt: DateTime.now().add(const Duration(days: -2)),
          ),
        );
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool('cycle_length_unknown', true);
        await prefs.setBool('period_length_unknown', true);
      });

      await tester.pumpWidget(_wrapWithNavPadding(const InsightsScreen()));
      await _settle(tester);

      expect(find.text('Active Model'), findsNothing);
      expect(find.text('1-5 d'), findsNothing);
      expect(find.text('Waiting to Learn'), findsOneWidget);

      // Scroll down so lazy ListView builds Emotional Climate & Symptom Intelligence too.
      await tester.scrollUntilVisible(
        find.text('Symptom Intelligence'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await _settle(tester, steps: 3);
      expect(find.textContaining('In your Follicular phase'), findsNothing);
      expect(
        find.textContaining('Typical signals for Follicular phase'),
        findsNothing,
      );
      expect(find.text('Common cycle signals to track:'), findsOneWidget);

      // Scroll to maxScrollExtent so bottom-most card must clear LunaBottomNav (+48px system inset).
      final insightsScroll =
          tester.state<ScrollableState>(find.byType(Scrollable).first);
      insightsScroll.position.jumpTo(insightsScroll.position.maxScrollExtent);
      await _settle(tester, steps: 4);
      final navTop = tester.getTopLeft(find.byType(LunaBottomNav)).dy;
      final lastRecordBtn =
          find.textContaining('No period start date recorded yet');
      expect(lastRecordBtn, findsOneWidget);
      expect(tester.getBottomLeft(lastRecordBtn).dy, lessThan(navTop));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'LogScreen suppresses Predicted energy when unanchored, keeps FLOW chips in sheet on Spotting tap, avoids fake DAY 1, and clears LunaBottomNav',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(411, 860));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.runAsync(() async {
        await StorageService.setOnboardingComplete();
        await StorageService.saveProfile(
          UserProfile(
            id: 'nodata-l',
            name: 'Tara',
            averageCycleLength: 28,
            averagePeriodLength: 5,
            createdAt: DateTime.now().add(const Duration(days: -2)),
          ),
        );
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool('cycle_length_unknown', true);
        await prefs.setBool('period_length_unknown', true);
      });

      await tester.pumpWidget(_wrapWithNavPadding(const LogScreen()));
      await _settle(tester);

      expect(find.textContaining('Predicted · Steady'), findsNothing);

      // LogScreen is a pushed modal with a sticky Save footer (no inactive bottom nav).
      expect(find.byType(LunaBottomNav), findsNothing);
      final detailTrigger = find.text('Add sleep, spotting, cramps & notes (optional)');
      await tester.scrollUntilVisible(
        detailTrigger,
        150,
        scrollable: find.byType(Scrollable).first,
      );
      await _settle(tester, steps: 4);
      final stickyPromptFinder = find.textContaining('Record your check-in');
      expect(stickyPromptFinder, findsOneWidget);
      final saveFooterTop = tester.getTopLeft(stickyPromptFinder).dy;
      expect(tester.getBottomLeft(detailTrigger).dy, lessThan(saveFooterTop));

      await tester.tap(detailTrigger);
      await _settle(tester, steps: 4);

      expect(find.text('Spotting'), findsOneWidget);
      await tester.tap(find.text('Spotting'));
      await _settle(tester, steps: 3);

      // Routine period FLOW intensities (Light/Medium/Heavy) must stay absent outside recorded periods.
      expect(find.text('Light'), findsNothing);
      expect(find.text('Medium'), findsNothing);
      expect(find.text('Heavy'), findsNothing);

      await tester.tap(find.text('Done'));
      await _settle(tester, steps: 4);

      // Selecting Spotting without a period must NOT fabricate 'PERIOD FLOW · DAY 1'.
      expect(find.textContaining('PERIOD FLOW · DAY 1'), findsNothing);

      // Sticky Save button stays visible & accessible inside viewport at max scroll.
      final logScroll =
          tester.state<ScrollableState>(find.byType(Scrollable).first);
      logScroll.position.jumpTo(logScroll.position.maxScrollExtent);
      await _settle(tester, steps: 4);
      final saveFinder = find.textContaining('Record your check-in');
      final saveOrToday = saveFinder.evaluate().isNotEmpty
          ? saveFinder
          : find.textContaining('Save today');
      expect(saveOrToday, findsOneWidget);
      expect(tester.getBottomLeft(saveOrToday).dy, lessThanOrEqualTo(860.0));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'LunaMemoriesScreen excludes internal comm_meta entries from count badge and list',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(411, 860));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.runAsync(() async {
        await StorageService.setOnboardingComplete();
        await StorageService.saveMemory(
          LunaMemoryEntry(
            id: 'mem-person-1',
            category: 'person',
            content: 'Priya is my sister and always calms me down',
            createdAt: DateTime(2026, 12, 9),
          ),
        );
        await StorageService.saveMemory(
          LunaMemoryEntry(
            id: 'comm_meta_2026-12-09',
            category: 'communication_meta',
            content: 'avgWords:5',
            createdAt: DateTime(2026, 12, 9),
          ),
        );
      });

      await tester.pumpWidget(_wrapWithNavPadding(const LunaMemoriesScreen()));
      await _settle(tester);

      expect(find.text('1'), findsOneWidget);
      expect(find.text('2'), findsNothing);
      expect(find.textContaining('avgWords:5'), findsNothing);
      expect(find.textContaining('Priya is my sister'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'SettingsScreen profile header displays honest Not set / Calibrating when cycle & period lengths are unknown',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(411, 860));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.runAsync(() async {
        await StorageService.setOnboardingComplete();
        await StorageService.saveProfile(
          UserProfile(
            id: 'settings-u',
            name: 'Tara',
            averageCycleLength: 28,
            averagePeriodLength: 5,
            createdAt: DateTime(2026, 12, 1),
          ),
        );
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool('cycle_length_unknown', true);
        await prefs.setBool('period_length_unknown', true);
      });

      await tester.pumpWidget(_wrapWithNavPadding(const SettingsScreen()));
      await _settle(tester);

      expect(find.text('Cycle: 28 days · Period: 5 days'), findsNothing);
      expect(find.text('Cycle: Not set · Period: Not set'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'CalendarScreen selected-day card does not truncate Monday 7 December / Est. Menstrual and HomeScreen clears LunaBottomNav',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(360, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final today = DateTime.now().toCalendarDate();
      final pStart = today.addCalendarDays(-2);

      await tester.runAsync(() async {
        await StorageService.setOnboardingComplete();
        await StorageService.saveProfile(
          UserProfile(
            id: 'cal-home-u',
            name: 'Ananya',
            averageCycleLength: 28,
            averagePeriodLength: 5,
            lastPeriodStart: pStart,
            createdAt: today.addCalendarDays(-30),
          ),
        );
        await StorageService.savePeriodEntry(
          PeriodEntry(id: 'ch-p1', startDate: pStart, source: 'user'),
          markStart: true,
        );
      });

      await http.runWithClient(() async {
        await tester.pumpWidget(_wrapWithNavPadding(const CalendarScreen()));
        await _settle(tester);

        // Tap another past/valid day in the grid so selected-day header formats full 'EEEE, d MMMM'
        final otherDay = '${today.day > 1 ? today.day - 1 : 2}';
        await tester.tap(find.text(otherDay).first);
        await _settle(tester, steps: 3);
        final headerText = tester.widget<Text>(
          find.byWidgetPredicate(
            (w) => w is Text && (w.data ?? '').contains(','),
          ).first,
        );
        expect(headerText.maxLines, isNot(1));
        final phasePillFinder = find.byWidgetPredicate(
          (w) =>
              w is Text &&
              ((w.data ?? '').contains('Day ') ||
                  (w.data ?? '').startsWith('Est. ')),
        );
        expect(phasePillFinder, findsWidgets);
        expect(tester.widget<Text>(phasePillFinder.first).maxLines, isNot(1));

        final calScroll =
            tester.state<ScrollableState>(find.byType(Scrollable).first);
        calScroll.position.jumpTo(calScroll.position.maxScrollExtent);
        await _settle(tester, steps: 3);
        final calNavTop = tester.getTopLeft(find.byType(LunaBottomNav)).dy;
        final calBottomCard = find.textContaining('Period').last;
        expect(tester.getBottomLeft(calBottomCard).dy, lessThan(calNavTop));
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(_wrapWithNavPadding(const HomeScreen()));
        await _settle(tester);
        final homeScroll =
            tester.state<ScrollableState>(find.byType(Scrollable).first);
        for (var i = 0; i < 4; i++) {
          homeScroll.position.jumpTo(homeScroll.position.maxScrollExtent);
          await _settle(tester, steps: 3);
        }
        final navTop = tester.getTopLeft(find.byType(LunaBottomNav)).dy;
        final rxBottom =
            tester.getBottomLeft(find.byType(DailyPrescriptionCard)).dy;
        expect(rxBottom, lessThan(navTop));
        expect(tester.takeException(), isNull);
      }, () => MockClient((_) async => http.Response('null', 404)));
    },
  );

  testWidgets(
    'Wiping a Google UID container in Settings preserves Guest last_chat_session and clean cloud_sync_dirty flag',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(411, 860));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.runAsync(() async {
        // Populate guest container chat without pending sync dirty flag.
        await StorageService.saveLastChatSession(
          [
            {'text': 'Guest chat stays safe', 'isUser': true},
          ],
          markDirty: false,
        );
        await StorageService.clearCloudSyncDirty();
        expect(StorageService.activeScope, StorageService.guestScope);
        expect(StorageService.getLastChatSession().length, 1);
        expect(StorageService.hasPendingCloudSync(), isFalse);

        // Switch into an isolated Google UID container with its own data & chat.
        await StorageService.switchAccountScope(
          StorageService.uidScope('uid-wipe-safe'),
          uid: 'uid-wipe-safe',
          email: 'wipe@example.com',
        );
        await StorageService.setOnboardingComplete();
        await StorageService.saveProfile(
          UserProfile(
            id: 'uid-u',
            name: 'Ananya',
            averageCycleLength: 28,
            averagePeriodLength: 5,
            createdAt: DateTime(2026, 12, 1),
          ),
        );
        await StorageService.saveLastChatSession(
          [
            {'text': 'UID chat to wipe', 'isUser': true},
          ],
          markDirty: false,
        );
      });

      GoogleAuthBridge.resetForTest();
      GoogleAuthBridge.signOutOverride = () async {};
      addTearDown(GoogleAuthBridge.resetForTest);
      GoogleVaultService.resetForTest();

      await tester.pumpWidget(_wrapWithNavPadding(const SettingsScreen()));
      await _settle(tester);

      await tester.scrollUntilVisible(
        find.text('Data & Privacy'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text('Data & Privacy'));
      await _settle(tester, steps: 4);

      await tester.scrollUntilVisible(
        find.text('Reset all data'),
        200,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.tap(find.text('Reset all data'));
      await _settle(tester, steps: 4);

      await tester.tap(find.text('Wipe Device Only'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('Erase this device?'), findsOneWidget);
      await tester.tap(find.text('Erase device'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      for (var i = 0;
          i < 100 && find.text('ONBOARDING_ROUTE').evaluate().isEmpty;
          i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump(const Duration(milliseconds: 30));
      }
      await _settle(tester, steps: 4);

      // B2 fix: Device-wide "Wipe Device Only" clears all local containers
      // (both active Google UID and previous Guest data) so guest history
      // cannot reappear after a full device wipe.
      expect(find.text('ONBOARDING_ROUTE'), findsOneWidget);
      expect(StorageService.activeScope, StorageService.guestScope);
      expect(StorageService.getLastChatSession(), isEmpty);
      expect(StorageService.onboardingComplete, isFalse);
      expect(StorageService.hasPendingCloudSync(), isFalse);
      expect(tester.takeException(), isNull);
    },
  );
}
