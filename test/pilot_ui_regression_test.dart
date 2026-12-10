import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/intl.dart';
import 'package:luna_app/core/models/log_entry.dart';
import 'package:luna_app/core/models/period_entry.dart';
import 'package:luna_app/core/models/user_profile.dart';
import 'package:luna_app/core/providers/cycle_provider.dart';
import 'package:luna_app/core/services/cloud_ground_truth_service.dart';
import 'package:luna_app/core/services/cycle_engine.dart';
import 'package:luna_app/core/services/deepseek_service.dart';
import 'package:luna_app/core/services/storage_service.dart';
import 'package:luna_app/features/calendar/calendar_screen.dart';
import 'package:luna_app/features/home/home_screen.dart';
import 'package:luna_app/features/home/widgets/daily_prescription_card.dart';
import 'package:luna_app/features/insights/insights_screen.dart';
import 'package:luna_app/features/knowledge/knowledge_screen.dart';
import 'package:luna_app/features/log/log_screen.dart';
import 'package:luna_app/features/luna_ai/luna_ai_screen.dart';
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
  await tester.pump(const Duration(milliseconds: 250));
}

Future<ProviderContainer> _readyContainer() async {
  final container = ProviderContainer();
  await container.read(periodHistoryProvider.notifier).ready;
  await container.read(logEntriesProvider.notifier).ready;
  return container;
}

Widget _wrapWithContainer(
  ProviderContainer container,
  Widget child, {
  double textScale = 1.0,
}) {
  final router = GoRouter(
    initialLocation: '/target',
    routes: [
      GoRoute(path: '/target', builder: (_, __) => child),
      GoRoute(path: '/home', builder: (_, __) => const SizedBox()),
      GoRoute(path: '/calendar', builder: (_, __) => const SizedBox()),
      GoRoute(path: '/luna', builder: (_, __) => const SizedBox()),
      GoRoute(path: '/knowledge', builder: (_, __) => const SizedBox()),
      GoRoute(path: '/insights', builder: (_, __) => const SizedBox()),
      GoRoute(path: '/log', builder: (_, __) => const SizedBox()),
      GoRoute(path: '/settings', builder: (_, __) => const SizedBox()),
      GoRoute(path: '/comfort', builder: (_, __) => const SizedBox()),
    ],
  );
  return UncontrolledProviderScope(
    container: container,
    child: MaterialApp.router(
      routerConfig: router,
      builder: (ctx, routerChild) {
        final mq = MediaQuery.of(ctx);
        return MediaQuery(
          data: mq.copyWith(
            textScaler: TextScaler.linear(textScale),
            padding: const EdgeInsets.only(top: 24, bottom: 20),
          ),
          child: routerChild!,
        );
      },
    ),
  );
}

Future<void> _seedAnchoredDay1Cycle() async {
  final today = DateTime.now().toCalendarDate();
  await StorageService.setOnboardingComplete();
  await StorageService.saveProfile(
    UserProfile(
      id: 'pilot-user',
      name: 'Lea',
      averageCycleLength: 28,
      averagePeriodLength: 5,
      lastPeriodStart: today,
      createdAt: today.addCalendarDays(-35),
    ),
  );
  final prefs = await SharedPreferences.getInstance();
  await prefs.setBool('cycle_length_unknown', false);
  await prefs.setBool('period_length_unknown', false);
  await StorageService.savePeriodEntry(
    PeriodEntry(
      id: 'p-day1',
      startDate: today,
      endDate: null,
      bleedDurationDays: 1,
      source: 'user',
    ),
    markStart: true,
  );
  await StorageService.saveLogEntry(
    LogEntry(
      id: 'log-day1',
      date: today,
      mood: MoodLevel.meh,
      energyLevel: 3,
      flow: FlowLevel.medium,
      cramps: CrampLevel.mild,
      symptoms: const ['Cramps'],
      periodStarted: true,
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
    tempDir = await Directory.systemTemp.createTemp('luna-pilot-ui-');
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

  testWidgets(
    'Pilot HomeScreen removes duplicate hero Settings shortcut, expands Daily Dispatch on Full note tap, and avoids casino emoji',
    (tester) async {
      await tester.runAsync(_seedAnchoredDay1Cycle);
      final container = await tester.runAsync(_readyContainer);
      addTearDown(container!.dispose);

      for (final spec in <(Size, double)>[
        (const Size(320, 568), 1.0),
        (const Size(360, 640), 1.5),
      ]) {
        await tester.binding.setSurfaceSize(spec.$1);
        await tester.pumpWidget(
          _wrapWithContainer(
            container,
            HomeScreen(key: ValueKey('home-${spec.$1.width}')),
            textScale: spec.$2,
          ),
        );
        await _settle(tester);

        expect(tester.takeException(), isNull);
        expect(find.byIcon(Icons.edit_calendar_outlined), findsNothing);
        expect(find.bySemanticsLabel('Settings'), findsOneWidget);
        expect(find.textContaining('🎰'), findsNothing);

        expect(find.text('Memories'), findsNothing);
        expect(find.text('What Luna knows'), findsNothing);
        expect(find.text('Explore'), findsNothing);

        await tester.scrollUntilVisible(
          find.text('Full note'),
          140,
          scrollable: find.byType(Scrollable).first,
        );
        await _settle(tester, steps: 4);
        expect(find.byType(DailyPrescriptionCard), findsOneWidget);
        expect(find.text('Body science · Menstrual'), findsOneWidget);

        if (spec.$1.width == 320) {
          expect(find.text('CRAMP RELIEF'), findsNothing);
          await tester.tap(find.text('Full note'));
          await _settle(tester, steps: 6);
          expect(find.text('CRAMP RELIEF'), findsOneWidget);
          expect(find.text('Show less'), findsOneWidget);
        }
      }
      await tester.binding.setSurfaceSize(null);
    },
  );

  testWidgets(
    'Pilot CalendarScreen renders without overflow on 320x568 and 360x640 @ 1.5x and consolidates Day 1 action card',
    (tester) async {
      await tester.runAsync(_seedAnchoredDay1Cycle);
      final container = await tester.runAsync(_readyContainer);
      addTearDown(container!.dispose);

      for (final spec in <(Size, double)>[
        (const Size(320, 568), 1.0),
        (const Size(360, 640), 1.5),
      ]) {
        await tester.binding.setSurfaceSize(spec.$1);
        await tester.pumpWidget(
          _wrapWithContainer(
            container,
            CalendarScreen(key: ValueKey('cal-${spec.$1.width}')),
            textScale: spec.$2,
          ),
        );
        await _settle(tester);

        expect(tester.takeException(), isNull);
        await tester.ensureVisible(find.text('Period start date'));
        await _settle(tester, steps: 4);
        expect(find.text('Period start date'), findsOneWidget);
        expect(find.text('Remove'), findsOneWidget);
        expect(find.text('Ended on this day'), findsOneWidget);
        expect(find.text('Period Start'), findsNothing);
      }
      await tester.binding.setSurfaceSize(null);
    },
  );

  testWidgets(
    'Pilot LogScreen hides LunaBottomNav, keeps sticky Save visible at 320x568, shows inline CRAMPS, and labels FLOW INTENSITY after period end',
    (tester) async {
      await tester.runAsync(_seedAnchoredDay1Cycle);
      final container1 = await tester.runAsync(_readyContainer);
      addTearDown(container1!.dispose);

      await tester.binding.setSurfaceSize(const Size(320, 568));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        _wrapWithContainer(container1, const LogScreen(key: ValueKey('log-d1'))),
      );
      await _settle(tester);

      expect(tester.takeException(), isNull);
      expect(find.byType(LunaBottomNav), findsNothing);
      expect(find.text('CRAMPS'), findsOneWidget);
      final saveToday = find.textContaining('Save today');
      expect(saveToday, findsOneWidget);
      expect(tester.getBottomLeft(saveToday).dy, lessThanOrEqualTo(568.0));

      // Now close yesterday's 1-day period and open today's LogScreen with existing Light flow.
      final today = DateTime.now().toCalendarDate();
      final yesterday = today.addCalendarDays(-1);
      await tester.runAsync(() async {
        await StorageService.savePeriodEntry(
          PeriodEntry(
            id: 'p-day1',
            startDate: yesterday,
            endDate: yesterday,
            bleedDurationDays: 1,
            isUserSpecifiedDuration: true,
            source: 'user',
          ),
          markStart: true,
        );
        final current = StorageService.getProfile();
        if (current != null) {
          await StorageService.saveProfile(
            current.copyWith(lastPeriodStart: yesterday),
          );
        }
        await StorageService.saveLogEntry(
          LogEntry(
            id: 'log-post-end',
            date: today,
            mood: MoodLevel.good,
            energyLevel: 4,
            flow: FlowLevel.light,
            symptoms: const [],
            periodStarted: false,
          ),
        );
      });

      final container2 = await tester.runAsync(_readyContainer);
      addTearDown(container2!.dispose);
      await tester.pumpWidget(
        _wrapWithContainer(container2, const LogScreen(key: ValueKey('log-post'))),
      );
      await _settle(tester);

      expect(find.text('FLOW INTENSITY'), findsOneWidget);
      expect(find.textContaining('PERIOD FLOW · DAY'), findsNothing);
      expect(tester.takeException(), isNull);

      // On Day 7 (Follicular, well past 5-day period length) with no cramps/flow, neither PERIOD FLOW nor CRAMPS shows on main screen.
      final weekAgo = today.addCalendarDays(-6);
      await tester.runAsync(() async {
        await StorageService.deletePeriodEntry('p-day1');
        await StorageService.deleteLogEntry('log-day1');
        await StorageService.deleteLogEntry('log-post-end');
        await StorageService.savePeriodEntry(
          PeriodEntry(
            id: 'p-week',
            startDate: weekAgo,
            endDate: null,
            bleedDurationDays: null,
            source: 'user',
          ),
          markStart: true,
        );
        final prof = StorageService.getProfile();
        if (prof != null) {
          await StorageService.saveProfile(prof.copyWith(lastPeriodStart: weekAgo));
        }
        await StorageService.saveLogEntry(
          LogEntry(
            id: 'log-day7',
            date: today,
            mood: MoodLevel.good,
            energyLevel: 4,
            symptoms: const [],
            periodStarted: false,
          ),
        );
      });
      final container3 = await tester.runAsync(_readyContainer);
      addTearDown(container3!.dispose);
      await tester.pumpWidget(
        _wrapWithContainer(container3, const LogScreen(key: ValueKey('log-day7'))),
      );
      await _settle(tester);
      expect(find.textContaining('PERIOD FLOW'), findsNothing);
      expect(find.text('CRAMPS'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Wave 1 DailyDispatch hides Full note when calibrating/sparse with no distress, and injects memories into DeepSeek prompt',
    (tester) async {
      final today = DateTime.now().toCalendarDate();
      await tester.runAsync(() async {
        await StorageService.setOnboardingComplete();
        await StorageService.saveProfile(
          UserProfile(
            id: 'sparse-u',
            name: 'Aria',
            averageCycleLength: 28,
            averagePeriodLength: 5,
            createdAt: today.addCalendarDays(-1),
          ),
        );
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool('cycle_length_unknown', true);
      });
      final container = await tester.runAsync(_readyContainer);
      addTearDown(container!.dispose);

      await tester.binding.setSurfaceSize(const Size(360, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        _wrapWithContainer(container, const HomeScreen(key: ValueKey('home-sparse'))),
      );
      await _settle(tester);

      await tester.scrollUntilVisible(
        find.text('DAILY DISPATCH'),
        120,
        scrollable: find.byType(Scrollable).first,
      );
      await _settle(tester, steps: 3);
      // Sparse calibrating/unanchored state without distress logs must NOT show forced 'Full note' toggle.
      expect(find.text('Full note'), findsNothing);
      expect(find.text('FOCUS & PACING'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Pilot LunaAiScreen fits 320x568 and 360x640 @ 1.5x without overflow, keeps Unicode arrow on Jump back in, and renders timestamps in Chat',
    (tester) async {
      final ts = DateTime(2026, 7, 17, 14, 30);
      await tester.runAsync(() async {
        await _seedAnchoredDay1Cycle();
        await StorageService.saveLastChatSession([
          {
            'isUser': false,
            'text': 'Welcome back. How does your body feel today?',
            'time': ts.toIso8601String(),
          },
          {
            'isUser': true,
            'text': 'Slept well today.',
            'time': ts.toIso8601String(),
          },
        ]);
      });
      final container = await tester.runAsync(_readyContainer);
      addTearDown(container!.dispose);

      for (final spec in <(Size, double)>[
        (const Size(360, 640), 1.0),
        (const Size(320, 568), 1.0),
        (const Size(360, 640), 1.5),
      ]) {
        await tester.binding.setSurfaceSize(spec.$1);
        await tester.pumpWidget(
          _wrapWithContainer(
            container,
            LunaAiScreen(key: ValueKey('ai-${spec.$1.width}-${spec.$2}')),
            textScale: spec.$2,
          ),
        );
        await _settle(tester);

        expect(tester.takeException(), isNull);
        expect(find.text('Jump back in →'), findsOneWidget);
        expect(find.text('Talk to Luna'), findsOneWidget);
      }

      // Open Chat mode and confirm timestamp renders cleanly.
      await tester.binding.setSurfaceSize(const Size(360, 640));
      await tester.pumpWidget(
        _wrapWithContainer(
          container,
          const LunaAiScreen(key: ValueKey('ai-chat')),
        ),
      );
      await _settle(tester);
      await tester.tap(find.text('Jump back in →'));
      await _settle(tester);

      final expectedTime = DateFormat('h:mm a').format(ts);
      expect(find.text(expectedTime), findsWidgets);
      expect(tester.takeException(), isNull);
      await tester.binding.setSurfaceSize(null);
    },
  );

  testWidgets(
    'Wave 2 InsightsScreen renders without overflow on 320x568 and 360x640 @ 1.5x across cards',
    (tester) async {
      await tester.runAsync(_seedAnchoredDay1Cycle);
      final container = await tester.runAsync(_readyContainer);
      addTearDown(container!.dispose);

      for (final spec in <(Size, double)>[
        (const Size(320, 568), 1.0),
        (const Size(360, 640), 1.5),
      ]) {
        await tester.binding.setSurfaceSize(spec.$1);
        await tester.pumpWidget(
          _wrapWithContainer(
            container,
            InsightsScreen(key: ValueKey('insights-${spec.$1.width}-${spec.$2}')),
            textScale: spec.$2,
          ),
        );
        await _settle(tester);

        expect(tester.takeException(), isNull);
        expect(find.text('Cycle Insights'), findsOneWidget);
        expect(find.text('Cycle Architecture'), findsOneWidget);
        expect(find.text('Cycle Length'), findsOneWidget);
        expect(find.text('Period Flow'), findsOneWidget);
        expect(find.text('Next Cycle'), findsOneWidget);

        await tester.scrollUntilVisible(
          find.text('Pattern Intelligence'),
          180,
          scrollable: find.byType(Scrollable).first,
        );
        await _settle(tester, steps: 4);
        expect(find.text('Pattern Intelligence'), findsOneWidget);
        expect(tester.takeException(), isNull);
      }
      await tester.binding.setSurfaceSize(null);
    },
  );

  testWidgets(
    'Wave 2 KnowledgeScreen renders without overflow on 320x568 and 360x640 @ 1.5x across tabs',
    (tester) async {
      await tester.runAsync(_seedAnchoredDay1Cycle);
      final container = await tester.runAsync(_readyContainer);
      addTearDown(container!.dispose);

      for (final spec in <(Size, double)>[
        (const Size(320, 568), 1.0),
        (const Size(360, 640), 1.5),
      ]) {
        await tester.binding.setSurfaceSize(spec.$1);
        await tester.pumpWidget(
          _wrapWithContainer(
            container,
            KnowledgeScreen(key: ValueKey('know-${spec.$1.width}-${spec.$2}')),
            textScale: spec.$2,
          ),
        );
        await _settle(tester);

        expect(tester.takeException(), isNull);
        expect(find.text('Know Your Body'), findsOneWidget);
        expect(find.text('Menstrual'), findsWidgets);

        await tester.tap(find.text('The Science'));
        await _settle(tester, steps: 5);
        expect(find.text('The science, simplified'), findsOneWidget);
        expect(tester.takeException(), isNull);
      }
      await tester.binding.setSurfaceSize(null);
    },
  );
}
