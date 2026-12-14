import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:luna_app/core/constants/phase_constants.dart';
import 'package:luna_app/core/services/cloud_ground_truth_service.dart';
import 'package:luna_app/core/services/google_auth_bridge.dart';
import 'package:luna_app/core/services/google_vault_service.dart';
import 'package:luna_app/core/services/storage_service.dart';
import 'package:luna_app/features/onboarding/onboarding_screen.dart';
import 'package:luna_app/features/splash/splash_screen.dart';
import 'package:luna_app/shared/widgets/luna_dialogs.dart';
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

Future<void> _settle(WidgetTester tester, {int steps = 8}) async {
  for (var i = 0; i < steps; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 25)),
    );
    await tester.pump(const Duration(milliseconds: 40));
  }
  await tester.pump(const Duration(milliseconds: 350));
}

Widget _wrapRouter(Widget child, {double textScale = 1.0, double viewBottom = 0}) {
  final router = GoRouter(
    initialLocation: '/',
    routes: [
      GoRoute(path: '/', builder: (_, __) => child),
      GoRoute(
        path: '/onboarding',
        builder: (_, __) => const OnboardingScreen(),
      ),
      GoRoute(
        path: '/home',
        builder: (_, __) => const Scaffold(body: Center(child: Text('HOME'))),
      ),
    ],
  );
  return ProviderScope(
    child: MaterialApp.router(
      debugShowCheckedModeBanner: false,
      routerConfig: router,
      builder: (context, widget) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: TextScaler.linear(textScale),
          viewInsets: EdgeInsets.only(bottom: viewBottom),
        ),
        child: widget!,
      ),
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
    tempDir = await Directory.systemTemp.createTemp('luna-wave5-ui-');
    await databaseFactory.setDatabasesPath(tempDir.path);
    SharedPreferences.setMockInitialValues({});
    await StorageService.init();
    CloudGroundTruthService.resetQueueForTest();
    GoogleVaultService.resetForTest();
    GoogleAuthBridge.resetForTest();
  });

  tearDown(() async {
    await CloudGroundTruthService.finishPendingUploads();
    GoogleVaultService.resetForTest();
    GoogleAuthBridge.resetForTest();
    await StorageService.closeForTest();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  for (final spec in const [
    (size: Size(320, 568), scale: 1.5, label: '320x568 @1.5x'),
    (size: Size(360, 640), scale: 1.5, label: '360x640 @1.5x'),
  ]) {
    testWidgets(
      'Splash fresh launch & welcome actions stay centered with zero overflow at ${spec.label}',
      (tester) async {
        await tester.binding.setSurfaceSize(spec.size);
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(_wrapRouter(const SplashScreen(), textScale: spec.scale));
        await tester.pump(const Duration(milliseconds: 900));
        await tester.pump(const Duration(milliseconds: 450));

        expect(tester.takeException(), isNull);
        expect(find.text('Luna'), findsOneWidget);
        expect(find.text("I'm new to Luna"), findsOneWidget);
        expect(
          find.text('Already using Luna? Restore your history'),
          findsOneWidget,
        );
        expect(
          (tester.getCenter(find.text('Luna')).dx - (spec.size.width / 2)).abs(),
          lessThan(2.0),
        );
      },
    );

    testWidgets(
      'Onboarding 5-step flow (incl. keyboard viewInsets & back step) completes cleanly at ${spec.label}',
      (tester) async {
        await tester.binding.setSurfaceSize(spec.size);
        addTearDown(() => tester.binding.setSurfaceSize(null));

        // Simulate open soft keyboard inset to verify Name step scrolling & CTA reachability.
        await tester.pumpWidget(
          _wrapRouter(
            const OnboardingScreen(),
            textScale: spec.scale,
            viewBottom: spec.size.height * 0.35,
          ),
        );
        await _settle(tester);
        expect(tester.takeException(), isNull);
        expect(find.text('STEP 1 OF 5'), findsOneWidget);
        expect(find.text("Hi, I'm Luna"), findsOneWidget);

        await tester.ensureVisible(find.text("Let's begin"));
        await tester.tap(find.text("Let's begin"));
        await _settle(tester);

        expect(tester.takeException(), isNull);
        expect(find.text('STEP 2 OF 5'), findsOneWidget);
        await tester.enterText(find.byType(TextField), 'Aria');
        await tester.ensureVisible(find.text('Continue'));
        await tester.tap(find.text('Continue'));
        await _settle(tester);

        expect(tester.takeException(), isNull);
        expect(find.text('STEP 3 OF 5'), findsOneWidget);
        await tester.ensureVisible(find.text('30 days'));
        await tester.tap(find.text('30 days'));
        await tester.pump(const Duration(milliseconds: 200));

        // Android system Back should match the in-page Previous action.
        await tester.binding.handlePopRoute();
        await _settle(tester);
        expect(find.text('STEP 2 OF 5'), findsOneWidget);
        expect(find.text('Aria'), findsOneWidget);
        await tester.ensureVisible(find.text('Continue'));
        await tester.tap(find.text('Continue'));
        await _settle(tester);
        expect(find.text('STEP 3 OF 5'), findsOneWidget);

        // Verify back button works between onboarding steps.
        await tester.tap(find.byTooltip('Previous step'));
        await _settle(tester);
        expect(find.text('STEP 2 OF 5'), findsOneWidget);
        await tester.ensureVisible(find.text('Continue'));
        await tester.tap(find.text('Continue'));
        await _settle(tester);

        await tester.scrollUntilVisible(
          find.text('Continue'),
          180,
          scrollable: find.byType(Scrollable).last,
        );
        await tester.ensureVisible(find.text('Continue'));
        await tester.tap(find.text('Continue'));
        await _settle(tester);

        expect(tester.takeException(), isNull);
        expect(find.text('STEP 4 OF 5'), findsOneWidget);
        await tester.ensureVisible(find.text('Not sure? Skip for now'));
        await tester.tap(find.text('Not sure? Skip for now'));
        await _settle(tester);

        expect(tester.takeException(), isNull);
        expect(find.text('STEP 5 OF 5'), findsOneWidget);
        await tester.ensureVisible(find.text('Meet Luna'));
        await tester.tap(find.text('Meet Luna'));
        await _settle(tester, steps: 14);

        expect(tester.takeException(), isNull);
        expect(find.text('HOME'), findsOneWidget);
        final profile = StorageService.getProfile();
        expect(profile?.name, 'Aria');
        expect(profile?.averageCycleLength, 30);
        expect(StorageService.onboardingComplete, isTrue);
      },
    );
  }

  testWidgets('Shared showLunaChoiceDialog and showLunaSnackBar render cleanly at 320x568 @1.5x',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 568));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    String? picked;
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: const TextScaler.linear(1.5),
          ),
          child: child!,
        ),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () async {
                  picked = await showLunaChoiceDialog<String>(
                    context,
                    colors: PhaseConstants.neutralColors,
                    title: 'Overlaps recorded period',
                    message:
                        'Did bleeding continue from your current period, or did a new cycle begin?',
                    actions: const [
                      LunaDialogAction(label: 'Cancel', value: null),
                      LunaDialogAction(
                        label: 'Ongoing flow',
                        value: 'flow',
                        isSecondaryAccent: true,
                      ),
                      LunaDialogAction(
                        label: 'New cycle start',
                        value: 'start',
                        isPrimary: true,
                      ),
                    ],
                  );
                  if (context.mounted && picked != null) {
                    showLunaSnackBar(
                      context,
                      colors: PhaseConstants.neutralColors,
                      message: 'Saved choice: $picked',
                    );
                  }
                },
                child: const Text('Prompt'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Prompt'));
    await _settle(tester, steps: 4);

    expect(tester.takeException(), isNull);
    expect(find.text('Overlaps recorded period'), findsOneWidget);

    await tester.tap(find.text('New cycle start'));
    await _settle(tester, steps: 4);
    expect(picked, 'start');
    expect(find.text('Saved choice: start'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
