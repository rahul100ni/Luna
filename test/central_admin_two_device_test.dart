import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:luna_app/core/constants/phase_constants.dart';
import 'package:luna_app/core/models/user_profile.dart';
import 'package:luna_app/core/services/admin_auth_service.dart';
import 'package:luna_app/core/services/cloud_ground_truth_service.dart';
import 'package:luna_app/core/services/deepseek_service.dart';
import 'package:luna_app/core/services/portable_backup_service.dart';
import 'package:luna_app/core/services/storage_service.dart';
import 'package:luna_app/features/settings/version_manager_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void _installStubFonts() {
  const fonts = [
    'google_fonts/DMSans-Light.ttf',
    'google_fonts/DMSans-Regular.ttf',
    'google_fonts/DMSans-Italic.ttf',
    'google_fonts/DMSans-Medium.ttf',
    'google_fonts/DMSans-SemiBold.ttf',
    'google_fonts/DMSans-Bold.ttf',
    'google_fonts/DMSans-ExtraBold.ttf',
    'google_fonts/CormorantGaramond-Light.ttf',
    'google_fonts/CormorantGaramond-Regular.ttf',
    'google_fonts/CormorantGaramond-Medium.ttf',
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

Future<void> _settle(WidgetTester tester, {int steps = 10}) async {
  for (var i = 0; i < steps; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
    await tester.pump(const Duration(milliseconds: 40));
  }
  await tester.pump(const Duration(milliseconds: 150));
}

Future<void> _tapPinDigits(WidgetTester tester, String pin) async {
  for (final ch in pin.split('')) {
    final keyFinder = find.byKey(ValueKey('admin-pin-key-$ch'));
    await tester.ensureVisible(keyFinder);
    await tester.tap(keyFinder);
    await tester.pump(const Duration(milliseconds: 25));
  }
}

Future<({Process process, int port, Directory dir})> _startStagingGateway({
  String? legacyBetaPassword,
  Directory? reuseDir,
}) async {
  final dir = reuseDir ?? await Directory.systemTemp.createTemp('luna-admin-staging-');
  final stateFile = '${dir.path}${Platform.pathSeparator}state.json';
  final runnerScript = '${dir.path}${Platform.pathSeparator}staging_runner.js';
  final gatewayModule = File('backend/admin_gateway/src/gateway.js').absolute.path.replaceAll(r'\', r'\\');
  final serverModule = File('backend/admin_gateway/src/server.js').absolute.path.replaceAll(r'\', r'\\');
  final stateEscaped = stateFile.replaceAll(r'\', r'\\');
  final legacyInit = legacyBetaPassword == null
      ? ''
      : '''
const { hashSecretScrypt } = require('$gatewayModule');
if (!store.state.admin) {
  const { saltHex, hashHex } = hashSecretScrypt(${jsonEncode(legacyBetaPassword)});
  store.state.admin = {
    passwordHash: hashHex,
    passwordSalt: saltHex,
    passwordVersion: 1,
    updatedAt: '2026-12-10T08:00:00Z'
  };
  store._persist();
}
''';

  File(runnerScript).writeAsStringSync('''
const { AdminGateway, FileStateStore } = require('$gatewayModule');
const { createNodeHttpServer } = require('$serverModule');
const store = new FileStateStore('$stateEscaped');
if (!store.state.versions || Object.keys(store.state.versions).length === 0) {
  store.state.telemetryEvents = { e1: { app: 'luna', version: '1.2.24', tokens: 240, timestamp: '2026-12-10T00:00:00Z' } };
}
$legacyInit
const gw = new AdminGateway({
  store,
  hmacSecret: 'staging-integration-hmac-secret-2026',
  maxFailedAttempts: 3,
  lockoutSeconds: 120,
});
const server = createNodeHttpServer(gw);
server.listen(0, '127.0.0.1', () => {
  console.log('PORT=' + server.address().port);
});
''');

  final proc = await Process.start('node', [runnerScript]);
  int? port;
  final lines = proc.stdout.transform(utf8.decoder).transform(const LineSplitter());
  await for (final line in lines) {
    if (line.startsWith('PORT=')) {
      port = int.parse(line.substring(5).trim());
      break;
    }
  }
  if (port == null) {
    proc.kill();
    throw StateError('Staging gateway failed to bind ephemeral port');
  }
  return (process: proc, port: port, dir: dir);
}

void main() {
  late Directory dbDirA;
  late Directory dbDirB;
  HttpOverrides? savedHttpOverrides;

  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    GoogleFonts.config.allowRuntimeFetching = false;
    savedHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    _installStubFonts();
  });

  tearDownAll(() {
    HttpOverrides.global = savedHttpOverrides;
  });

  setUp(() async {
    PortableBackupService.pbkdf2IterationsOverride = 1000;
    AdminAuthService.resetForTest();
    DeepSeekService.resetForTest();
    CloudGroundTruthService.resetQueueForTest();
    dbDirA = await Directory.systemTemp.createTemp('luna-device-a-');
    dbDirB = await Directory.systemTemp.createTemp('luna-device-b-');
  });

  tearDown(() async {
    AdminAuthService.resetForTest();
    DeepSeekService.resetForTest();
    CloudGroundTruthService.resetQueueForTest();
    await StorageService.closeForTest();
    if (dbDirA.existsSync()) dbDirA.deleteSync(recursive: true);
    if (dbDirB.existsSync()) dbDirB.deleteSync(recursive: true);
  });

  testWidgets(
    'Two independent installs share 6-digit leading-zero PIN, enforce wrong-PIN lockout across server restart, rotate & revoke sessions, and keep public updates open',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(393, 851));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      late ({Process process, int port, Directory dir}) srv;
      await tester.runAsync(() async {
        srv = await _startStagingGateway();
      });
      var currentProc = srv.process;
      addTearDown(() async {
        currentProc.kill();
        if (srv.dir.existsSync()) srv.dir.deleteSync(recursive: true);
      });

      var gatewayUrl = 'http://127.0.0.1:${srv.port}';
      AdminAuthService.gatewayBaseUrlOverride = gatewayUrl;

      // ── 1. Device A creates shared leading-zero PIN '004219' via UI keypad ──
      await tester.runAsync(() async {
        await databaseFactory.setDatabasesPath(dbDirA.path);
        SharedPreferences.setMockInitialValues({'onboarding_complete': true});
        await StorageService.init();
        await StorageService.saveProfile(
          UserProfile(
            id: 'devA',
            name: 'Owner',
            averageCycleLength: 28,
            averagePeriodLength: 5,
            createdAt: DateTime(2026, 1, 1),
          ),
        );
      });

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: VersionManagerScreen(
              colors: PhaseConstants.neutralColors,
              onClose: () {},
            ),
          ),
        ),
      );
      await _settle(tester);

      for (int i = 0; i < 5; i++) {
        await tester.tap(find.text('Luna Updates'));
        await tester.pump(const Duration(milliseconds: 30));
      }
      await _settle(tester, steps: 8);
      expect(find.text('Create Shared Admin PIN'), findsOneWidget);

      await _tapPinDigits(tester, '004219');
      await _settle(tester, steps: 3);
      expect(find.text('Confirm Admin PIN'), findsOneWidget);

      // Mismatch gives feedback and clears confirmation
      await _tapPinDigits(tester, '004218');
      await _settle(tester, steps: 3);
      expect(find.textContaining('did not match'), findsOneWidget);
      expect(AdminAuthService.isUnlocked, isFalse);

      // Matching confirmation unlocks & saves atomically
      await _tapPinDigits(tester, '004219');
      await _settle(tester, steps: 10);
      expect(find.text('ADMIN'), findsOneWidget);
      expect(AdminAuthService.isUnlocked, isTrue);

      await tester.runAsync(() async {
        // Re-setup attempt is blocked (409)
        final duplicateSetup = await AdminAuthService.setupInitialPin('999999');
        expect(duplicateSetup.ok, isFalse);

        // Publish release from Device A
        final pubRes = await AdminAuthService.publishVersion(
          id: 'rc_1225',
          version: 'v1.2.25',
          notes: 'Next candidate build',
          url: 'https://releases.luna.app/Luna-v1.2.25.apk',
        );
        expect(pubRes.statusCode, 201);

        // Export backup does not leak token or PIN
        final backupJson = await PortableBackupService.exportEncryptedJson(
          password: 'backup-user-pass',
        );
        expect(backupJson.contains('004219'), isFalse);
        expect(backupJson.contains(AdminAuthService.activeToken!), isFalse);

        await StorageService.closeForTest();
        AdminAuthService.lock();
      });

      // Unmount Device A tree cleanly
      await tester.pumpWidget(const SizedBox.shrink());
      await _settle(tester, steps: 3);

      // ── 2. Independent Device B sees public update without PIN, then unlocks with same PIN '004219' ──
      await tester.runAsync(() async {
        await databaseFactory.setDatabasesPath(dbDirB.path);
        SharedPreferences.setMockInitialValues({'onboarding_complete': true});
        await StorageService.init();
        await StorageService.saveProfile(
          UserProfile(
            id: 'devB',
            name: 'PartnerDevice',
            averageCycleLength: 28,
            averagePeriodLength: 5,
            createdAt: DateTime(2026, 1, 1),
          ),
        );
      });

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: VersionManagerScreen(
              colors: PhaseConstants.neutralColors,
              onClose: () {},
            ),
          ),
        ),
      );
      await _settle(tester);

      // Ordinary users see & can install updates without Admin access
      expect(find.text('v1.2.25'), findsOneWidget);
      expect(find.text('Install APK'), findsOneWidget);
      expect(find.text('ADMIN'), findsNothing);

      for (int i = 0; i < 5; i++) {
        await tester.tap(find.text('Luna Updates'));
        await tester.pump(const Duration(milliseconds: 30));
      }
      await _settle(tester, steps: 8);
      expect(find.text('Central Admin Access'), findsOneWidget);

      await _tapPinDigits(tester, '004219');
      await _settle(tester, steps: 10);
      expect(find.text('ADMIN'), findsOneWidget);
      final deviceBToken = AdminAuthService.activeToken!;

      // Rotate PIN on Device A -> invalidates Device B's token AND old PIN
      await tester.runAsync(() async {
        final loginA = await AdminAuthService.loginWithPin('004219', deviceId: 'devA');
        expect(loginA.ok, isTrue);

        final rotated = await AdminAuthService.changeSharedPin(
          currentPin: '004219',
          newPin: '091827',
        );
        expect(rotated.ok, isTrue);
        expect(rotated.session?.passwordVersion, 2);

        final staleReq = await http.post(
          Uri.parse('$gatewayUrl/admin/versions'),
          headers: {
            'Content-Type': 'application/json',
            'X-Luna-Admin-Token': deviceBToken,
          },
          body: jsonEncode({'version': '9.9.9', 'url': 'https://bad.example/x.apk'}),
        );
        expect(staleReq.statusCode, 401);

        // Old PIN fails cleanly
        final oldTry = await AdminAuthService.loginWithPin('004219', deviceId: 'devB');
        expect(oldTry.ok, isFalse);

        // 3 wrong attempts trigger lockout, AND lockout persists after server process restart!
        for (int i = 0; i < 3; i++) {
          await AdminAuthService.loginWithPin('111111', deviceId: 'wrong_$i');
        }
        final lockedBeforeRestart = await AdminAuthService.loginWithPin('091827', deviceId: 'devB');
        expect(lockedBeforeRestart.rateLimited, isTrue);
      });

      // Restart staging gateway reusing persistent FileStateStore: lock MUST still hold!
      await tester.runAsync(() async {
        currentProc.kill();
        await currentProc.exitCode;
        final restarted = await _startStagingGateway(reuseDir: srv.dir);
        currentProc = restarted.process;
        gatewayUrl = 'http://127.0.0.1:${restarted.port}';
        AdminAuthService.gatewayBaseUrlOverride = gatewayUrl;

        final lockedAfterRestart = await AdminAuthService.loginWithPin('091827', deviceId: 'devA_restarted');
        expect(lockedAfterRestart.rateLimited, isTrue);
      });
    },
  );

  testWidgets(
    'Existing v1.2.24 beta shared password migrates atomically via UI to 6-digit PIN and revokes legacy sessions',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(393, 851));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      late ({Process process, int port, Directory dir}) srv;
      await tester.runAsync(() async {
        srv = await _startStagingGateway(legacyBetaPassword: 'OldBetaPassword#2026');
      });
      addTearDown(() async {
        srv.process.kill();
        if (srv.dir.existsSync()) srv.dir.deleteSync(recursive: true);
      });

      final gatewayUrl = 'http://127.0.0.1:${srv.port}';
      AdminAuthService.gatewayBaseUrlOverride = gatewayUrl;

      await tester.runAsync(() async {
        await databaseFactory.setDatabasesPath(dbDirA.path);
        SharedPreferences.setMockInitialValues({'onboarding_complete': true});
        await StorageService.init();
      });

      // Grab a legacy password token representing an active old-beta session before upgrade
      late String legacyToken;
      await tester.runAsync(() async {
        final legacyRes = await AdminAuthService.loginWithPassword('OldBetaPassword#2026');
        expect(legacyRes.ok, isTrue);
        expect(legacyRes.requiresPinMigration, isTrue);
        legacyToken = legacyRes.session!.token;
        AdminAuthService.lock();
      });

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: VersionManagerScreen(
              colors: PhaseConstants.neutralColors,
              onClose: () {},
            ),
          ),
        ),
      );
      await _settle(tester);

      for (int i = 0; i < 5; i++) {
        await tester.tap(find.text('Luna Updates'));
        await tester.pump(const Duration(milliseconds: 30));
      }
      await _settle(tester, steps: 8);

      // Must prompt legacy password upgrade, NEVER first-time setup
      expect(find.text('Upgrade Beta to 6-Digit PIN'), findsOneWidget);
      expect(find.text('Create Shared Admin PIN'), findsNothing);

      await tester.enterText(
        find.byKey(const ValueKey('migrate-admin-password-field')),
        'OldBetaPassword#2026',
      );
      await tester.tap(find.byKey(const ValueKey('migrate-admin-verify-btn')));
      await _settle(tester, steps: 6);

      expect(find.text('Choose Your 6-Digit PIN'), findsOneWidget);
      await _tapPinDigits(tester, '074185');
      await _settle(tester, steps: 3);
      expect(find.text('Confirm Your New PIN'), findsOneWidget);
      await _tapPinDigits(tester, '074185');
      await _settle(tester, steps: 10);

      expect(find.text('ADMIN'), findsOneWidget);
      expect(AdminAuthService.activePasswordVersion, 2);

      await tester.runAsync(() async {
        // Legacy password session token from before migration is revoked
        final staleRes = await http.post(
          Uri.parse('$gatewayUrl/admin/versions'),
          headers: {
            'Content-Type': 'application/json',
            'X-Luna-Admin-Token': legacyToken,
          },
          body: jsonEncode({'version': 'v1.2.25', 'url': 'https://example.com/a.apk'}),
        );
        expect(staleRes.statusCode, 401);

        // Status never reopens setup and now requires PIN on any second device
        final st = await AdminAuthService.fetchStatus();
        expect(st.configured, isTrue);
        expect(st.authMode, 'pin');
        expect(st.requiresPinMigration, isFalse);

        final devB = await AdminAuthService.loginWithPin('074185', deviceId: 'devB');
        expect(devB.ok, isTrue);
        expect(devB.session?.passwordVersion, 2);
      });

      // Unlock starts two real local HTTP requests. Let their completions
      // reach the widget tree before tearing down the staging gateway.
      final progress = find.byType(CircularProgressIndicator, skipOffstage: false);
      final checking = find.text('Checking...', skipOffstage: false);
      for (var i = 0; i < 80; i++) {
        await _settle(tester, steps: 1);
        if (progress.evaluate().isEmpty && checking.evaluate().isEmpty) break;
      }
      expect(progress, findsNothing);
      expect(checking, findsNothing);
      expect(find.text('ADMIN'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
