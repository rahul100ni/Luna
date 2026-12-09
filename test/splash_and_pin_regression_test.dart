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
import 'package:luna_app/core/models/user_profile.dart';
import 'package:luna_app/core/services/admin_pin_service.dart';
import 'package:luna_app/core/services/cloud_ground_truth_service.dart';
import 'package:luna_app/core/services/deepseek_service.dart';
import 'package:luna_app/core/services/google_auth_bridge.dart';
import 'package:luna_app/core/services/google_vault_service.dart';
import 'package:luna_app/core/services/storage_service.dart';
import 'package:luna_app/features/settings/settings_screen.dart';
import 'package:luna_app/features/settings/version_manager_screen.dart';
import 'package:luna_app/features/splash/splash_screen.dart';
import 'package:luna_app/features/vault/vault_sheets.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _MemoryPinStore implements SecureKeyStore {
  final Map<String, String> _map = {};

  @override
  Future<void> delete(String key) async => _map.remove(key);

  @override
  Future<String?> read(String key) async => _map[key];

  @override
  Future<void> write(String key, String value) async => _map[key] = value;
}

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

Future<void> _settle(WidgetTester tester, {int steps = 12}) async {
  for (var i = 0; i < steps; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 30));
  }
  await tester.pump(const Duration(milliseconds: 250));
}

Widget _wrapRouter(Widget initialScreen) {
  final router = GoRouter(
    initialLocation: '/splash',
    routes: [
      GoRoute(path: '/splash', builder: (_, __) => initialScreen),
      GoRoute(
        path: '/home',
        builder: (_, __) =>
            const Scaffold(body: Center(child: Text('HOME_ROUTE'))),
      ),
      GoRoute(
        path: '/onboarding',
        builder: (_, __) => Scaffold(
          appBar: AppBar(title: const Text('ONBOARDING_ROUTE')),
          body: const Center(child: Text('ONBOARDING_BODY')),
        ),
      ),
    ],
  );
  return ProviderScope(child: MaterialApp.router(routerConfig: router));
}

MockClient _versionsMockClient() {
  return MockClient((req) async {
    if (req.url.path.endsWith('/luna/versions.json') && req.method == 'GET') {
      return http.Response(
        jsonEncode({
          'v_latest': {
            'version': 'v1.2.0',
            'description': 'Latest stable build',
            'url': 'https://example.com/Luna-arm64-v8a.apk',
            'date': '2026-04-01T10:00:00Z',
          },
          'v_prev': {
            'version': 'v1.1.28',
            'description': 'Current release',
            'url': 'https://example.com/Luna-1.1.28-arm64-v8a.apk',
            'date': '2026-03-15T10:00:00Z',
          },
        }),
        200,
      );
    }
    if (req.url.path.endsWith('/luna/telemetry/events.json') ||
        req.url.path.endsWith('/luna/config/apiKey.json')) {
      return http.Response('null', 200);
    }
    return http.Response('null', 404);
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late _MemoryPinStore pinStore;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    _installOfflineFonts();
  });

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('luna-splash-pin-reg-');
    await databaseFactory.setDatabasesPath(tempDir.path);
    SharedPreferences.setMockInitialValues({});
    await StorageService.init();
    DeepSeekService.resetForTest();
    CloudGroundTruthService.resetQueueForTest();
    GoogleVaultService.resetForTest();
    GoogleAuthBridge.resetForTest();
    VaultFileActions.resetForTest();
    pinStore = _MemoryPinStore();
    AdminPinService.resetForTest(pinStore);
    AdminPinService.iterationsOverride = 1000;
  });

  tearDown(() async {
    await CloudGroundTruthService.finishPendingUploads();
    DeepSeekService.resetForTest();
    GoogleVaultService.resetForTest();
    GoogleAuthBridge.resetForTest();
    VaultFileActions.resetForTest();
    AdminPinService.resetForTest();
    await StorageService.closeForTest();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('pubspec.yaml preserves +1 build number so arm64 split versionCode stays 2001',
      () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    expect(
      RegExp(r'^version:\s+\d+\.\d+\.\d+\+1\s*$', multiLine: true)
          .hasMatch(pubspec),
      isTrue,
      reason:
          'vision.md:209-231 requires +1 build number so Flutter arm64 split versionCode stays 2001.',
    );
  });

  group('Issue 1 — Persistent First-Launch Welcome & Restore UX', () {
    testWidgets(
      'Fresh launch waits indefinitely without auto-pushing /onboarding, keeps restore & new-user choices prominent, and canceling restore returns cleanly to welcome state',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(360, 640));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(_wrapRouter(const SplashScreen()));
        await tester.pump(const Duration(milliseconds: 1200));
        // Advance far past the legacy 4.2s timer with ZERO user interaction.
        await tester.pump(const Duration(seconds: 6));

        expect(find.text('ONBOARDING_ROUTE'), findsNothing);
        expect(find.text('HOME_ROUTE'), findsNothing);

        // Brand title & icon must stay horizontally centered (guards against SingleChildScrollView left-shift).
        final lunaCenter = tester.getCenter(find.text('Luna')).dx;
        final orbCenter = tester.getCenter(find.text('🌙')).dx;
        expect((lunaCenter - 180.0).abs(), lessThan(2.0));
        expect((orbCenter - 180.0).abs(), lessThan(2.0));

        final newUserCta = find.text("I'm new to Luna");
        final restoreCta =
            find.text('Already using Luna? Restore your history');
        expect(newUserCta, findsOneWidget);
        expect(restoreCta, findsOneWidget);
        final primaryBtn = find.ancestor(
          of: newUserCta,
          matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
        );
        expect(tester.getSize(primaryBtn).height, greaterThanOrEqualTo(48));

        // Open restore modal, then cancel/dismiss without restoring.
        await tester.tap(restoreCta);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(find.text('Continue with Google'), findsOneWidget);
        expect(find.text('Use a legacy Sync ID'), findsOneWidget);

        // Dismiss modal bottom sheet by tapping outside (barrier) or popping.
        final navigator = tester.state<NavigatorState>(find.byType(Navigator).last);
        navigator.pop(false);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pump(const Duration(seconds: 5));

        // Must stay on welcome state rather than forcing user into onboarding.
        expect(find.text('ONBOARDING_ROUTE'), findsNothing);
        expect(find.text("I'm new to Luna"), findsOneWidget);
        expect(
          find.text('Already using Luna? Restore your history'),
          findsOneWidget,
        );

        // Tapping primary new-user CTA opens onboarding, and Back returns cleanly.
        await tester.tap(find.text("I'm new to Luna"));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(find.text('ONBOARDING_ROUTE'), findsOneWidget);

        await tester.tap(find.byTooltip('Back'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(find.text("I'm new to Luna"), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Fresh launch welcome & restore choices render without overflow on 320x568 with 1.35x text scaling',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(320, 568));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(
              size: Size(320, 568),
              textScaler: TextScaler.linear(1.35),
            ),
            child: _wrapRouter(const SplashScreen()),
          ),
        );
        await tester.pump(const Duration(milliseconds: 1200));
        await tester.pump(const Duration(seconds: 5));

        expect(find.text('ONBOARDING_ROUTE'), findsNothing);
        expect(find.text("I'm new to Luna"), findsOneWidget);
        expect(
          find.text('Already using Luna? Restore your history'),
          findsOneWidget,
        );
        expect((tester.getCenter(find.text('Luna')).dx - 160.0).abs(),
            lessThan(2.0));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Returning user (onboardingComplete == true) preserves exact 2800ms splash -> /home startup flow',
      (tester) async {
        await tester.runAsync(() async {
          await StorageService.setOnboardingComplete();
          await StorageService.saveProfile(
            UserProfile(
              id: 'ret-1',
              name: 'Meera',
              averageCycleLength: 28,
              averagePeriodLength: 5,
              createdAt: DateTime(2026, 1, 1),
            ),
          );
        });

        await tester.pumpWidget(_wrapRouter(const SplashScreen()));
        await tester.pump(const Duration(milliseconds: 1200));
        expect(find.text("I'm new to Luna"), findsNothing);
        expect(
          find.text('Already using Luna? Restore your history'),
          findsNothing,
        );
        expect(find.text('HOME_ROUTE'), findsNothing);

        await tester.pump(const Duration(milliseconds: 1800));
        await tester.pump();
        expect(find.text('HOME_ROUTE'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('Issue 2 — Admin PIN Gate Scope & Full PIN Lifecycle', () {
    Future<void> openVersionManagerFromSettings(WidgetTester tester) async {
      await tester.scrollUntilVisible(
        find.text('Luna v1.1.28'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      final footer = find.text('Luna v1.1.28');
      await tester.ensureVisible(footer);
      await tester.pump();
      for (var i = 0; i < 5; i++) {
        await tester.tap(footer);
        await tester.pump(const Duration(milliseconds: 30));
      }
      await _settle(tester, steps: 6);
    }

    Future<void> tapLunaUpdatesFiveTimes(WidgetTester tester) async {
      final title = find.text('Luna Updates');
      expect(title, findsOneWidget);
      for (var i = 0; i < 5; i++) {
        await tester.tap(title);
        await tester.pump(const Duration(milliseconds: 40));
      }
      await _settle(tester, steps: 6);
    }

    Future<void> enterDigits(WidgetTester tester, String digits) async {
      for (final ch in digits.split('')) {
        await tester.tap(
          find.descendant(
            of: find.byType(Dialog),
            matching: find.text(ch),
          ),
        );
        await _settle(tester, steps: 2);
      }
      await _settle(tester, steps: 5);
    }

    testWidgets(
      'Public VersionManagerScreen opens from Settings with NO PIN when Admin PIN is enabled, and public releases remain accessible',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(360, 740));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.runAsync(() async {
          await StorageService.setOnboardingComplete();
          await StorageService.saveProfile(
            UserProfile(
              id: 'pub-user',
              name: 'Asha',
              averageCycleLength: 28,
              averagePeriodLength: 5,
              createdAt: DateTime(2026, 1, 1),
            ),
          );
          await AdminPinService.setPin('1234');
        });

        await http.runWithClient(() async {
          await tester.pumpWidget(_wrapRouter(const SettingsScreen()));
          await _settle(tester);

          await openVersionManagerFromSettings(tester);

          // MUST open VersionManagerScreen immediately without any PIN dialog!
          expect(find.byType(VersionManagerScreen), findsOneWidget);
          expect(find.text('Admin Access'), findsNothing);
          expect(find.text('ADMIN'), findsNothing);

          // Public release list & install/browser controls must be usable & refresh works without PIN.
          expect(find.text('v1.2.0'), findsOneWidget);
          expect(find.text('Latest stable build'), findsOneWidget);
          expect(find.text('LATEST'), findsOneWidget);
          expect(find.text('Install APK'), findsWidgets);
          expect(find.text('Browser'), findsWidgets);
          await tester.tap(find.byIcon(Icons.refresh_rounded));
          await _settle(tester, steps: 6);
          expect(find.text('Admin Access'), findsNothing);
          expect(find.text('v1.2.0'), findsOneWidget);
          expect(tester.takeException(), isNull);
        }, () => _versionsMockClient());
      },
    );

    testWidgets(
      '5-tap Admin unlock inside VersionManagerScreen enforces PIN, rejects wrong/cancel, allows close without PIN, persists across restart, and supports change + disable',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(360, 740));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.runAsync(() async {
          await StorageService.setOnboardingComplete();
          await StorageService.saveProfile(
            UserProfile(
              id: 'adm-user',
              name: 'Admin',
              averageCycleLength: 28,
              averagePeriodLength: 5,
              createdAt: DateTime(2026, 1, 1),
            ),
          );
          await AdminPinService.setPin('2468');
        });

        await http.runWithClient(() async {
          await tester.pumpWidget(_wrapRouter(const SettingsScreen()));
          await _settle(tester);
          await openVersionManagerFromSettings(tester);
          expect(find.byType(VersionManagerScreen), findsOneWidget);
          expect(find.text('Admin Access'), findsNothing);

          // 1. 5-tap title inside VersionManagerScreen -> must prompt PIN
          await tapLunaUpdatesFiveTimes(tester);
          expect(find.text('Admin Access'), findsOneWidget);

          // 2. Wrong PIN keeps dialog open & Admin Mode locked
          await enterDigits(tester, '9999');
          expect(find.textContaining('Incorrect PIN'), findsOneWidget);
          expect(find.text('ADMIN'), findsNothing);

          // 3. Cancel closes dialog without unlocking Admin Mode
          await tester.tap(
            find.descendant(
              of: find.byType(Dialog),
              matching: find.text('Cancel'),
            ),
          );
          await _settle(tester, steps: 4);
          expect(find.text('Admin Access'), findsNothing);
          expect(find.text('ADMIN'), findsNothing);
          expect(find.text('v1.2.0'), findsOneWidget);

          // 4. Correct 4-digit PIN unlocks Admin Mode
          await tapLunaUpdatesFiveTimes(tester);
          expect(find.text('Admin Access'), findsOneWidget);
          await enterDigits(tester, '2468');
          expect(find.text('Admin Access'), findsNothing);
          expect(find.text('ADMIN'), findsOneWidget);

          // 5. Closing Admin Mode via 5-tap does NOT require PIN
          await tapLunaUpdatesFiveTimes(tester);
          expect(find.text('Admin Access'), findsNothing);
          expect(find.text('ADMIN'), findsNothing);

          // 6. Unlock again and change from 4-digit to 6-digit PIN
          await tapLunaUpdatesFiveTimes(tester);
          await enterDigits(tester, '2468');
          expect(find.text('ADMIN'), findsOneWidget);

          ScaffoldMessenger.of(
            tester.element(find.byType(VersionManagerScreen)),
          ).clearSnackBars();
          await tester.pump();
          await tester.scrollUntilVisible(
            find.text('Change PIN'),
            200,
            scrollable: find.byType(Scrollable).first,
          );
          await Scrollable.ensureVisible(
            tester.element(find.text('Change PIN')),
            alignment: 0.4,
          );
          await tester.pump();
          await tester.tap(find.text('Change PIN'));
          await _settle(tester, steps: 4);

          expect(find.text('Current PIN'), findsOneWidget);
          await enterDigits(tester, '2468');

          expect(find.text('New Admin PIN'), findsOneWidget);
          await tester.tap(find.text('6 digits'));
          await _settle(tester, steps: 2);
          await enterDigits(tester, '654321');

          expect(find.text('Confirm PIN'), findsOneWidget);
          await enterDigits(tester, '111111');
          expect(find.text('PINs did not match'), findsOneWidget);
          await enterDigits(tester, '654321');
          expect(find.text('6-DIGIT PIN'), findsOneWidget);

          // 7. Simulate app restart (dispose widget tree, re-init StorageService, keep SecureKeyStore)
          await tester.pumpWidget(const SizedBox.shrink());
          await _settle(tester, steps: 4);
          await tester.runAsync(() async {
            await StorageService.closeForTest();
            await StorageService.init();
          });

          await tester.pumpWidget(_wrapRouter(const SettingsScreen()));
          await _settle(tester);
          await openVersionManagerFromSettings(tester);
          expect(find.byType(VersionManagerScreen), findsOneWidget);
          expect(find.text('Admin Access'), findsNothing);

          await tapLunaUpdatesFiveTimes(tester);
          expect(find.text('Admin Access'), findsOneWidget);
          expect(find.textContaining('6-digit'), findsOneWidget);
          await enterDigits(tester, '654321');
          expect(find.text('ADMIN'), findsOneWidget);

          // 8. Disable PIN inside Admin Mode (wrong PIN reports remaining attempts; right PIN disables)
          ScaffoldMessenger.of(
            tester.element(find.byType(VersionManagerScreen)),
          ).clearSnackBars();
          await tester.pump();
          await tester.scrollUntilVisible(
            find.text('Disable PIN'),
            200,
            scrollable: find.byType(Scrollable).first,
          );
          await Scrollable.ensureVisible(
            tester.element(find.text('Disable PIN')),
            alignment: 0.4,
          );
          await tester.pump();
          await tester.tap(find.text('Disable PIN'));
          await _settle(tester, steps: 4);

          await enterDigits(tester, '000000');
          expect(find.textContaining('Incorrect PIN · 4 left'), findsOneWidget);
          await enterDigits(tester, '654321');
          expect(find.text('OFF'), findsOneWidget);

          // 9. With PIN disabled, closing & 5-tapping unlocks Admin Mode with NO PIN dialog
          await tapLunaUpdatesFiveTimes(tester);
          expect(find.text('ADMIN'), findsNothing);
          await tapLunaUpdatesFiveTimes(tester);
          expect(find.text('Admin Access'), findsNothing);
          expect(find.text('ADMIN'), findsOneWidget);
          expect(tester.takeException(), isNull);
        }, () => _versionsMockClient());
      },
    );

    testWidgets(
      'Repeated wrong PIN attempts lock out after 5 failures and PIN dialog renders cleanly at 320x568 with 1.35x text scaling',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(320, 568));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.runAsync(() async {
          await StorageService.setOnboardingComplete();
          await AdminPinService.setPin('135790');
        });

        await http.runWithClient(() async {
          await tester.pumpWidget(
            MediaQuery(
              data: const MediaQueryData(
                size: Size(320, 568),
                textScaler: TextScaler.linear(1.35),
              ),
              child: ProviderScope(
                child: MaterialApp(
                  home: VersionManagerScreen(
                    colors: PhaseConstants.neutralColors,
                    onClose: () {},
                  ),
                ),
              ),
            ),
          );
          await _settle(tester);

          await tapLunaUpdatesFiveTimes(tester);
          expect(find.text('Admin Access'), findsOneWidget);

          for (var attempt = 0; attempt < 4; attempt++) {
            await enterDigits(tester, '000000');
            expect(
              find.text('Incorrect PIN · ${4 - attempt} left'),
              findsOneWidget,
            );
          }

          // 5th wrong attempt triggers cooldown lockout
          await enterDigits(tester, '000000');
          expect(find.textContaining('Too many attempts'), findsOneWidget);
          expect(find.text('ADMIN'), findsNothing);

          // Even the right PIN is blocked during cooldown
          await enterDigits(tester, '135790');
          expect(find.textContaining('Too many attempts'), findsOneWidget);
          expect(find.text('ADMIN'), findsNothing);

          // Cancel, clear lockout for UI scaling verification, unlock Admin Mode, and verify zero overflow in Admin cards at 320x568 @ 1.35x.
          await tester.tap(
            find.descendant(
              of: find.byType(Dialog),
              matching: find.text('Cancel'),
            ),
          );
          await _settle(tester, steps: 4);
          await tester.runAsync(() => AdminPinService.setPin('135790'));
          await tapLunaUpdatesFiveTimes(tester);
          await enterDigits(tester, '135790');
          expect(find.text('ADMIN'), findsOneWidget);
          expect(tester.takeException(), isNull);
        }, () => _versionsMockClient());
      },
    );
  });
}
