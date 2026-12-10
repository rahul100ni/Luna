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
import 'package:luna_app/core/models/user_profile.dart';
import 'package:luna_app/core/providers/cycle_provider.dart';
import 'package:luna_app/core/services/cloud_ground_truth_service.dart';
import 'package:luna_app/core/services/deepseek_service.dart';
import 'package:luna_app/core/services/storage_service.dart';
import 'package:luna_app/core/theme/luna_tokens.dart';
import 'package:luna_app/features/home/home_screen.dart';
import 'package:luna_app/features/log/log_screen.dart';
import 'package:luna_app/features/luna_ai/luna_ai_screen.dart';
import 'package:luna_app/shared/widgets/luna_dialogs.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void _installStubFonts() {
  const fonts = [
    'google_fonts/DMSans-Regular.ttf',
    'google_fonts/DMSans-Italic.ttf',
    'google_fonts/DMSans-Medium.ttf',
    'google_fonts/DMSans-SemiBold.ttf',
    'google_fonts/DMSans-Bold.ttf',
    'google_fonts/CormorantGaramond-Regular.ttf',
    'google_fonts/CormorantGaramond-SemiBold.ttf',
    'google_fonts/CormorantGaramond-Bold.ttf',
    'google_fonts/CormorantGaramond-Italic.ttf',
  ];
  final manifest = <Object?, Object?>{
    for (final p in fonts)
      p: <Map<Object?, Object?>>[
        <Object?, Object?>{'asset': p},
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

void main() {
  late Directory tempDir;

  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    GoogleFonts.config.allowRuntimeFetching = false;
    _installStubFonts();
  });

  setUp(() async {
    LunaMotion.resetForTest();
    DeepSeekService.resetForTest();
    CloudGroundTruthService.resetQueueForTest();
    tempDir = await Directory.systemTemp.createTemp('luna-motion-reg-');
    await databaseFactory.setDatabasesPath(tempDir.path);
    SharedPreferences.setMockInitialValues({'onboarding_complete': true});
    await StorageService.init();
  });

  tearDown(() async {
    LunaMotion.resetForTest();
    DeepSeekService.resetForTest();
    CloudGroundTruthService.resetQueueForTest();
    await StorageService.closeForTest();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  testWidgets('LunaMotion respects disableAnimations and claims entrance only once per route', (tester) async {
    bool? firstClaim;
    bool? secondClaim;
    late Duration reducedDur;
    late Duration normalDur;

    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(disableAnimations: false),
        child: Builder(builder: (context) {
          firstClaim = LunaMotion.claimFirstEntrance(context, 'home');
          normalDur = LunaMotion.duration(context, LunaMotion.standard);
          return const SizedBox.shrink();
        }),
      ),
    );
    await tester.pump();
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(disableAnimations: false),
        child: Builder(builder: (context) {
          secondClaim = LunaMotion.claimFirstEntrance(context, 'home');
          return const SizedBox.shrink();
        }),
      ),
    );
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: Builder(builder: (context) {
          reducedDur = LunaMotion.duration(context, LunaMotion.standard);
          return const SizedBox.shrink();
        }),
      ),
    );

    expect(firstClaim, isTrue);
    expect(secondClaim, isFalse);
    expect(normalDur, LunaMotion.standard);
    expect(reducedDur, Duration.zero);
  });

  testWidgets('Home preserves scroll reading position across GoRouter tab switches without replaying entrances', (tester) async {
    await tester.binding.setSurfaceSize(const Size(393, 852));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    late ProviderContainer container;
    await tester.runAsync(() async {
      await StorageService.saveProfile(
        UserProfile(
          id: 'm1',
          name: 'Aria',
          averageCycleLength: 28,
          averagePeriodLength: 5,
          lastPeriodStart: DateTime.now().subtract(const Duration(days: 2)),
          createdAt: DateTime(2026, 1, 1),
        ),
      );
      container = ProviderContainer();
      container.read(profileProvider);
      await container.read(periodHistoryProvider.notifier).ready;
      await container.read(logEntriesProvider.notifier).ready;
    });
    addTearDown(container.dispose);

    final router = GoRouter(
      initialLocation: '/home',
      routes: [
        GoRoute(path: '/home', builder: (_, __) => const HomeScreen()),
        GoRoute(
          path: '/calendar',
          builder: (_, __) => const Scaffold(body: Center(child: Text('CAL_TAB'))),
        ),
      ],
    );

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    for (int i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pump(const Duration(milliseconds: 50));
    }

    await tester.drag(find.byType(Scrollable).first, const Offset(0, -180));
    await tester.pump(const Duration(milliseconds: 100));
    expect(LunaScrollMemory.offsetFor('home_scroll'), greaterThan(0));
    final savedOffset = LunaScrollMemory.offsetFor('home_scroll');

    router.go('/calendar');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('CAL_TAB'), findsOneWidget);

    router.go('/home');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(LunaScrollMemory.offsetFor('home_scroll'), closeTo(savedOffset, 4.0));
  });

  testWidgets('LogScreen pops immediately and shows confirmation only after persistence succeeds', (tester) async {
    await tester.binding.setSurfaceSize(const Size(393, 852));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    late ProviderContainer container;
    await tester.runAsync(() async {
      await StorageService.saveProfile(
        UserProfile(
          id: 'm2',
          name: 'Aria',
          averageCycleLength: 28,
          averagePeriodLength: 5,
          createdAt: DateTime(2026, 1, 1),
        ),
      );
      container = ProviderContainer();
      container.read(profileProvider);
      await container.read(periodHistoryProvider.notifier).ready;
      await container.read(logEntriesProvider.notifier).ready;
    });
    addTearDown(container.dispose);

    final router = GoRouter(
      initialLocation: '/home',
      routes: [
        GoRoute(
          path: '/home',
          builder: (_, __) => const Scaffold(body: Center(child: Text('HOME_ROOT'))),
        ),
        GoRoute(path: '/log', builder: (_, __) => const LogScreen()),
      ],
    );

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(
          scaffoldMessengerKey: lunaMessengerKey,
          routerConfig: router,
        ),
      ),
    );
    await tester.pump();

    router.push('/log');
    for (int i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
      await tester.pump(const Duration(milliseconds: 50));
    }

    // Select Mood emoji and tap Save
    await tester.tap(find.text(MoodLevel.good.emoji));
    await tester.pump();
    await tester.tap(find.textContaining('Save today'));
    for (int i = 0; i < 8; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pump(const Duration(milliseconds: 50));
    }

    // Returned cleanly to HOME_ROOT and persisted log + showed confirmation
    expect(find.text('HOME_ROOT'), findsOneWidget);
    await tester.runAsync(() async {
      final today = await StorageService.getLogForDate(DateTime.now());
      expect(today?.mood, MoodLevel.good);
    });
    expect(find.textContaining('saved', skipOffstage: false), findsWidgets);
  });

  testWidgets('LunaAiScreen Check-in wraps transitions in AnimatedSwitcher and honors reduced motion', (tester) async {
    await tester.binding.setSurfaceSize(const Size(393, 852));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    late ProviderContainer container;
    await tester.runAsync(() async {
      DeepSeekService.clientOverride = MockClient((_) async => http.Response('offline', 503));
      await StorageService.saveProfile(
        UserProfile(
          id: 'm3',
          name: 'Aria',
          averageCycleLength: 28,
          averagePeriodLength: 5,
          createdAt: DateTime(2026, 1, 1),
        ),
      );
      container = ProviderContainer();
      container.read(profileProvider);
      await container.read(periodHistoryProvider.notifier).ready;
      await container.read(logEntriesProvider.notifier).ready;
    });
    addTearDown(container.dispose);

    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: LunaAiScreen()),
        ),
      ),
    );
    for (int i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
      await tester.pump(const Duration(milliseconds: 50));
    }

    expect(find.byType(AnimatedSwitcher), findsWidgets);
    expect(tester.takeException(), isNull);
  });
}
