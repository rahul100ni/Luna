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
import 'package:luna_app/core/services/storage_service.dart';
import 'package:luna_app/features/home/home_screen.dart';
import 'package:luna_app/features/knowledge/knowledge_screen.dart';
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
    int avgCycleLength = 30,
    int avgPeriodLength = 5,
    bool cycleUnknown = false,
  }) async {
    SharedPreferences.setMockInitialValues({
      'onboarding_complete': true,
      'cycle_length_unknown': cycleUnknown,
    });
    tempDir = await Directory.systemTemp.createTemp('luna_home_science_');
    await databaseFactory.setDatabasesPath(tempDir.path);
    CloudGroundTruthService.resetQueueForTest();
    DeepSeekService.resetForTest();
    GoogleAuthBridge.resetForTest();
    GoogleVaultService.resetForTest();
    await StorageService.init();
    await StorageService.saveProfile(
      UserProfile(
        id: 'user-home-science',
        name: 'Ananya',
        averageCycleLength: avgCycleLength,
        averagePeriodLength: avgPeriodLength,
        lastPeriodStart: anchor,
        createdAt: DateTime(2025, 1, 1),
      ),
    );
    DeepSeekService.setApiKey('mock-key');
    DeepSeekService.clientOverride =
        MockClient((_) async => http.Response('{}', 503));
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

  GoRouter buildRouter() => GoRouter(
        routes: [
          GoRoute(path: '/', builder: (_, __) => const HomeScreen()),
          GoRoute(path: '/home', builder: (_, __) => const HomeScreen()),
          GoRoute(path: '/knowledge', builder: (_, __) => const KnowledgeScreen()),
        ],
      );

  for (final sleep in <SleepQuality?>[null, ...SleepQuality.values]) {
    testWidgets('Day 36 Home renders Body Science without ErrorWidget for sleep=$sleep',
        (tester) async {
      await tester.binding.setSurfaceSize(const Size(393, 852));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final container = ProviderContainer();
      addTearDown(container.dispose);

      final today = DateTime.now().toCalendarDate();
      final start = today.addCalendarDays(-35);
      await tester.runAsync(() async {
        await initFreshDb(anchor: start, avgCycleLength: 30);
        await StorageService.savePeriodEntry(
          PeriodEntry(id: 'p1', startDate: start),
          markStart: true,
        );
        await StorageService.saveLogEntry(
          LogEntry(
            id: 't1',
            date: today,
            symptoms: const [],
            mood: MoodLevel.decent,
            sleepQuality: sleep,
          ),
        );
        await container.read(periodHistoryProvider.notifier).ready;
        await container.read(logEntriesProvider.notifier).ready;
      });

      final router = buildRouter();
      addTearDown(router.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(routerConfig: router),
        ),
      );
      await _drainUi(tester, cycles: 4);

      final scrollable = find.byType(CustomScrollView).first;
      await tester.drag(scrollable, const Offset(0, -640));
      await _drainUi(tester, cycles: 4);

      expect(tester.takeException(), isNull);
      expect(find.byType(ErrorWidget), findsNothing);
      expect(find.textContaining('Body science'), findsOneWidget);
      if (sleep == SleepQuality.poor) {
        expect(
          find.text('Why body temperature shifts can lighten sleep'),
          findsOneWidget,
        );
      } else {
        expect(
          find.text('Why emotional sensitivity sharpens pre-bleed'),
          findsOneWidget,
        );
      }

      // Scroll back up and verify no layout issues
      await tester.drag(scrollable, const Offset(0, 640));
      await _drainUi(tester, cycles: 2);
      expect(find.byType(ErrorWidget), findsNothing);

      await _disposeTree(tester);
    });
  }

  testWidgets('Home Body Science priority, sleep updates, navigation to Learn and return',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(393, 852));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final container = ProviderContainer();
    addTearDown(container.dispose);

    final today = DateTime.now().toCalendarDate();
    final start = today.addCalendarDays(-10); // Follicular Day 11
    await tester.runAsync(() async {
      await initFreshDb(anchor: start, avgCycleLength: 28);
      await StorageService.savePeriodEntry(
        PeriodEntry(
          id: 'p-1d',
          startDate: start,
          endDate: start,
        ),
        markStart: true,
      );
      // Sleep-only check-in with explicit CrampLevel.none
      await StorageService.saveLogEntry(
        LogEntry(
          id: 't-sleep-only',
          date: today,
          symptoms: const [],
          cramps: CrampLevel.none,
          sleepQuality: SleepQuality.poor,
        ),
      );
      await container.read(periodHistoryProvider.notifier).ready;
      await container.read(logEntriesProvider.notifier).ready;
    });

    final router = buildRouter();
    addTearDown(router.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await _drainUi(tester, cycles: 4);

    final scrollable = find.byType(CustomScrollView).first;
    await tester.drag(scrollable, const Offset(0, -640));
    await _drainUi(tester, cycles: 3);

    expect(find.byType(ErrorWidget), findsNothing);
    expect(
      find.text('Why body temperature shifts can lighten sleep'),
      findsOneWidget,
    );

    // Edit sleep to good -> falls back to follicular reason
    await tester.runAsync(() async {
      await container.read(logEntriesProvider.notifier).addEntry(
            LogEntry(
              id: 't-sleep-only',
              date: today,
              symptoms: const [],
              cramps: CrampLevel.none,
              sleepQuality: SleepQuality.good,
            ),
          );
    });
    await _drainUi(tester, cycles: 3);
    expect(
      find.text('Why mental clarity often lifts after bleeding'),
      findsOneWidget,
    );

    // Add headache -> headache reason
    await tester.runAsync(() async {
      await container.read(logEntriesProvider.notifier).addEntry(
            LogEntry(
              id: 't-sleep-only',
              date: today,
              symptoms: const ['Headache'],
              cramps: CrampLevel.none,
              sleepQuality: SleepQuality.poor,
            ),
          );
    });
    await _drainUi(tester, cycles: 3);
    // Poor sleep takes priority over headache
    expect(
      find.text('Why body temperature shifts can lighten sleep'),
      findsOneWidget,
    );

    // Clear sleep -> headache reason appears
    await tester.runAsync(() async {
      await container.read(logEntriesProvider.notifier).addEntry(
            LogEntry(
              id: 't-sleep-only',
              date: today,
              symptoms: const ['Headache'],
              cramps: CrampLevel.none,
              sleepQuality: null,
            ),
          );
    });
    await _drainUi(tester, cycles: 3);
    expect(
      find.text('How hormone drops affect cycle headaches'),
      findsOneWidget,
    );

    // Cramps take priority over sleep and headache
    await tester.runAsync(() async {
      await container.read(logEntriesProvider.notifier).addEntry(
            LogEntry(
              id: 't-sleep-only',
              date: today,
              symptoms: const ['Headache'],
              cramps: CrampLevel.mild,
              sleepQuality: SleepQuality.poor,
            ),
          );
    });
    await _drainUi(tester, cycles: 3);
    expect(
      find.text('Why cramps peak early and warmth eases them'),
      findsOneWidget,
    );

    // Tap Body science -> opens Learn, pop -> returns to Home
    await tester.tap(find.textContaining('Body science'));
    await _drainUi(tester, cycles: 3);
    expect(find.byType(KnowledgeScreen), findsOneWidget);
    router.pop();
    await _drainUi(tester, cycles: 3);
    expect(find.byType(HomeScreen), findsOneWidget);
    expect(find.byType(ErrorWidget), findsNothing);

    await _disposeTree(tester);
  });

  testWidgets('Home Body Science calibrating and no-anchor layout', (tester) async {
    await tester.binding.setSurfaceSize(const Size(393, 852));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final container = ProviderContainer();
    addTearDown(container.dispose);

    final today = DateTime.now().toCalendarDate();
    final start = today.addCalendarDays(-9);
    await tester.runAsync(() async {
      await initFreshDb(anchor: start, cycleUnknown: true);
      await StorageService.savePeriodEntry(
        PeriodEntry(id: 'p-cal', startDate: start),
        markStart: true,
      );
      await container.read(periodHistoryProvider.notifier).ready;
      await container.read(logEntriesProvider.notifier).ready;
    });

    final router = buildRouter();
    addTearDown(router.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await _drainUi(tester, cycles: 4);

    await tester.drag(find.byType(CustomScrollView).first, const Offset(0, -640));
    await _drainUi(tester, cycles: 3);
    expect(find.byType(ErrorWidget), findsNothing);
    expect(find.text('Today in Learn · Calibrating'), findsOneWidget);
    expect(
      find.text('Why Luna waits before calling later phases'),
      findsOneWidget,
    );

    await _disposeTree(tester);
  });
}
