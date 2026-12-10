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
import 'package:luna_app/core/services/admin_auth_service.dart';
import 'package:luna_app/core/services/admin_pin_service.dart';
import 'package:luna_app/core/services/cloud_ground_truth_service.dart';
import 'package:luna_app/core/services/google_auth_bridge.dart';
import 'package:luna_app/core/services/google_vault_service.dart';
import 'package:luna_app/core/services/portable_backup_service.dart';
import 'package:luna_app/core/services/storage_service.dart';
import 'package:luna_app/core/services/vault_merge_planner.dart';
import 'package:luna_app/features/settings/admin_pin_ui.dart';
import 'package:luna_app/features/settings/settings_screen.dart';
import 'package:luna_app/features/settings/version_manager_screen.dart';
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
      () => Future<void>.delayed(const Duration(milliseconds: 25)),
    );
    await tester.pump(const Duration(milliseconds: 30));
  }
  await tester.pump(const Duration(milliseconds: 250));
}

Future<void> _seedUser() async {
  await StorageService.setOnboardingComplete();
  final now = DateTime.now();
  final start = DateTime(now.year, now.month, now.day).subtract(const Duration(days: 4));
  await StorageService.saveProfile(
    UserProfile(
      id: 'wave4-u1',
      name: 'lea',
      averageCycleLength: 28,
      averagePeriodLength: 5,
      lastPeriodStart: start,
      createdAt: DateTime(2026, 1, 1),
    ),
  );
  await StorageService.savePeriodEntry(
    PeriodEntry(
      id: 'p1',
      startDate: start,
      source: 'user',
    ),
  );
  await StorageService.saveLogEntry(
    LogEntry(
      id: 'l1',
      date: start,
      mood: MoodLevel.meh,
      flow: FlowLevel.medium,
      symptoms: const ['Cramps'],
    ),
  );
}

Widget _wrapRouter(Widget child, {double textScale = 1.0}) {
  final router = GoRouter(
    initialLocation: '/',
    routes: [
      GoRoute(path: '/', builder: (_, __) => child),
      GoRoute(
        path: '/home',
        builder: (_, __) => const Scaffold(body: Center(child: Text('HOME'))),
      ),
      GoRoute(
        path: '/onboarding',
        builder: (_, __) =>
            const Scaffold(body: Center(child: Text('ONBOARDING'))),
      ),
      GoRoute(
        path: '/memories',
        builder: (_, __) =>
            const Scaffold(body: Center(child: Text('MEMORIES'))),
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
    tempDir = await Directory.systemTemp.createTemp('luna-wave4-ui-');
    await databaseFactory.setDatabasesPath(tempDir.path);
    SharedPreferences.setMockInitialValues({});
    await StorageService.init();
    CloudGroundTruthService.resetQueueForTest();
    GoogleVaultService.resetForTest();
    GoogleAuthBridge.resetForTest();
    VaultFileActions.resetForTest();
    VaultMergePlanner.defaultRecoveryDirOverride = tempDir;
    VaultFileActions.exportDirOverride = tempDir;
    PortableBackupService.pbkdf2IterationsOverride = 1000;
    AdminPinService.resetForTest(_MemoryPinStore());
    AdminPinService.iterationsOverride = 1000;
  });

  tearDown(() async {
    await CloudGroundTruthService.finishPendingUploads();
    GoogleVaultService.resetForTest();
    GoogleAuthBridge.resetForTest();
    VaultFileActions.resetForTest();
    VaultMergePlanner.defaultRecoveryDirOverride = null;
    AdminPinService.resetForTest();
    await StorageService.closeForTest();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  for (final spec in const [
    (size: Size(320, 568), scale: 1.0, label: '320x568 @1.0x'),
    (size: Size(360, 640), scale: 1.5, label: '360x640 @1.5x'),
  ]) {
    testWidgets(
      'SettingsScreen + Data & Privacy + Portability adapt cleanly at ${spec.label}',
      (tester) async {
        await tester.binding.setSurfaceSize(spec.size);
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.runAsync(_seedUser);
        await tester.pumpWidget(
          _wrapRouter(const SettingsScreen(), textScale: spec.scale),
        );
        await _settle(tester);

        expect(tester.takeException(), isNull);
        expect(find.text('Lea'), findsOneWidget);
        expect(find.text('Settings'), findsOneWidget);

        await tester.scrollUntilVisible(
          find.text('Data & Privacy'),
          140,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.ensureVisible(find.text('Data & Privacy'));
        await tester.pump();
        await tester.tap(find.text('Data & Privacy'));
        await _settle(tester);

        expect(tester.takeException(), isNull);
        expect(find.text('Google Cloud Vault'), findsOneWidget);
        expect(find.text('Export .luna'), findsOneWidget);
        expect(find.text('Import .luna'), findsOneWidget);

        final sheetScroll = find.byType(SingleChildScrollView).last;
        await tester.drag(sheetScroll, const Offset(0, -180));
        await _settle(tester, steps: 4);
        await tester.ensureVisible(find.text('Portability'));
        await _settle(tester, steps: 2);
        await tester.tap(find.text('Portability'));
        await _settle(tester);

        expect(tester.takeException(), isNull);
        expect(find.text('Account & Portability'), findsOneWidget);
        expect(find.text('Use another Google account'), findsOneWidget);
      },
    );

    testWidgets(
      'RestoreHistorySheet adapts without overflow at ${spec.label}',
      (tester) async {
        await tester.binding.setSurfaceSize(spec.size);
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          MediaQuery(
            data: MediaQueryData(textScaler: TextScaler.linear(spec.scale)),
            child: MaterialApp(
              home: Builder(
                builder: (context) => Scaffold(
                  body: Center(
                    child: ElevatedButton(
                      onPressed: () {
                        showRestoreHistorySheet(
                          context,
                          colors: PhaseConstants.neutralColors,
                          onRestoredToHome: () {},
                        );
                      },
                      child: const Text('Open Restore'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await _settle(tester, steps: 4);
        await tester.tap(find.text('Open Restore'));
        await _settle(tester, steps: 6);

        expect(tester.takeException(), isNull);
        expect(find.text('Continue with Google'), findsOneWidget);
        expect(find.text('Import .luna backup file'), findsOneWidget);
        expect(find.text('Use a legacy Sync ID'), findsOneWidget);
      },
    );

    testWidgets(
      'VersionManagerScreen public & 5-tap Admin console render without overflow at ${spec.label}',
      (tester) async {
        await tester.binding.setSurfaceSize(spec.size);
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.runAsync(_seedUser);
        final client = MockClient((req) async {
          if (req.url.path.endsWith('/versions')) {
            return http.Response(
              jsonEncode({
                'versions': [
                  {
                    'id': 'v120',
                    'version': 'v1.2.0',
                    'notes':
                        'Responsive polish and stability hardening release for older Android devices.',
                    'url': 'https://example.com/luna.apk',
                    'date': '2026-12-01T12:00:00Z',
                  },
                ],
              }),
              200,
            );
          }
          if (req.url.path.endsWith('/admin/status')) {
            return http.Response(
              jsonEncode({'configured': true, 'passwordVersion': 1}),
              200,
            );
          }
          if (req.url.path.endsWith('/admin/login')) {
            return http.Response(
              jsonEncode({
                'adminToken': 'tok_w4_ui',
                'expiresAt': DateTime.now()
                    .toUtc()
                    .add(const Duration(hours: 1))
                    .toIso8601String(),
                'passwordVersion': 1,
              }),
              200,
            );
          }
          if (req.url.path.endsWith('/admin/telemetry')) {
            return http.Response(
              jsonEncode({
                'events': {
                  'e1': {
                    'tokens': 420,
                    'timestamp': DateTime.now().toIso8601String(),
                  },
                },
              }),
              200,
            );
          }
          if (req.url.path.endsWith('/admin/config/ai')) {
            return http.Response(
              jsonEncode({'hasApiKey': true, 'maskedKey': 'sk-t...key1'}),
              200,
            );
          }
          return http.Response('null', 200);
        });

        AdminAuthService.resetForTest();
        AdminAuthService.gatewayBaseUrlOverride = 'https://admin.example.test';
        AdminAuthService.clientOverride = client;
        addTearDown(AdminAuthService.resetForTest);

        await http.runWithClient(() async {
          await tester.pumpWidget(
            ProviderScope(
              child: MediaQuery(
                data: MediaQueryData(textScaler: TextScaler.linear(spec.scale)),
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
          expect(tester.takeException(), isNull);
          expect(find.text('Luna Updates'), findsOneWidget);
          expect(find.text('v1.2.0'), findsOneWidget);
          expect(find.text('Install APK'), findsOneWidget);

          final titleFinder = find.text('Luna Updates');
          for (var i = 0; i < 5; i++) {
            await tester.tap(titleFinder);
            await tester.pump(const Duration(milliseconds: 40));
          }
          await _settle(tester, steps: 6);
          expect(find.text('Central Admin Access'), findsOneWidget);

          await tester.enterText(
            find.byKey(const ValueKey('central-admin-password-field')),
            'SecretPass!26',
          );
          await tester.pump();
          await tester.tap(find.text('Unlock Admin'));
          await _settle(tester, steps: 8);

          expect(tester.takeException(), isNull);
          expect(find.text('ADMIN'), findsOneWidget);
          await tester.scrollUntilVisible(
            find.text('Change Password'),
            200,
            scrollable: find.byType(Scrollable).first,
          );
          await _settle(tester, steps: 4);
          expect(tester.takeException(), isNull);
          expect(find.text('Change Password'), findsOneWidget);
          await tester.scrollUntilVisible(
            find.text('v1.2.0'),
            220,
            scrollable: find.byType(Scrollable).first,
          );
          await _settle(tester, steps: 4);
          expect(tester.takeException(), isNull);
        }, () => client);
      },
    );

    testWidgets(
      'CentralAdminAuthDialog adapts cleanly at ${spec.label}',
      (tester) async {
        await tester.binding.setSurfaceSize(spec.size);
        addTearDown(() => tester.binding.setSurfaceSize(null));

        AdminAuthService.resetForTest();
        AdminAuthService.gatewayBaseUrlOverride = 'https://admin.example.test';
        AdminAuthService.clientOverride = MockClient((req) async {
          if (req.url.path.endsWith('/admin/status')) {
            return http.Response(jsonEncode({'configured': true, 'passwordVersion': 1}), 200);
          }
          if (req.url.path.endsWith('/admin/login')) {
            final body = jsonDecode(req.body) as Map<String, dynamic>;
            if (body['password'] == 'SecretPass!26') {
              return http.Response(
                jsonEncode({
                  'adminToken': 'tok_w4',
                  'expiresAt': DateTime.now().toUtc().add(const Duration(hours: 1)).toIso8601String(),
                  'passwordVersion': 1,
                }),
                200,
              );
            }
            return http.Response(jsonEncode({'error': 'Invalid'}), 401);
          }
          return http.Response('null', 404);
        });
        addTearDown(AdminAuthService.resetForTest);

        bool? unlocked;

        await tester.pumpWidget(
          MediaQuery(
            data: MediaQueryData(textScaler: TextScaler.linear(spec.scale)),
            child: MaterialApp(
              home: Builder(
                builder: (context) => Scaffold(
                  body: Center(
                    child: ElevatedButton(
                      onPressed: () async {
                        unlocked = await showCentralAdminAuthDialog(
                          context,
                          colors: PhaseConstants.neutralColors,
                        );
                      },
                      child: const Text('Unlock'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await _settle(tester, steps: 4);
        await tester.tap(find.text('Unlock'));
        await _settle(tester, steps: 6);

        expect(tester.takeException(), isNull);
        expect(find.text('Central Admin Access'), findsOneWidget);
        expect(
          tester.getBottomLeft(find.text('Cancel')).dy,
          lessThanOrEqualTo(spec.size.height),
        );

        await tester.enterText(
          find.byKey(const ValueKey('central-admin-password-field')),
          'SecretPass!26',
        );
        await tester.pump();
        await tester.tap(find.text('Unlock Admin'));
        await _settle(tester, steps: 6);

        expect(unlocked, isTrue);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
