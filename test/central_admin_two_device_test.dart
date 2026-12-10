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

Future<({Process process, int port, Directory dir})> _startStagingGateway() async {
  final dir = await Directory.systemTemp.createTemp('luna-admin-staging-');
  final stateFile = '${dir.path}${Platform.pathSeparator}state.json';
  final runnerScript = '${dir.path}${Platform.pathSeparator}staging_runner.js';
  final gatewayModule = File('backend/admin_gateway/src/gateway.js').absolute.path.replaceAll(r'\', r'\\');
  final serverModule = File('backend/admin_gateway/src/server.js').absolute.path.replaceAll(r'\', r'\\');
  final stateEscaped = stateFile.replaceAll(r'\', r'\\');

  File(runnerScript).writeAsStringSync('''
const { AdminGateway, FileStateStore } = require('$gatewayModule');
const { createNodeHttpServer } = require('$serverModule');
const store = new FileStateStore('$stateEscaped');
store.state.telemetryEvents = { e1: { app: 'luna', version: '1.2.24', tokens: 240, timestamp: '2026-12-10T00:00:00Z' } };
const gw = new AdminGateway({
  store,
  hmacSecret: 'staging-integration-hmac-secret-2026',
  maxFailedAttempts: 4,
  lockoutSeconds: 60,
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
    'Two independent installations prove owner-bootstrapped central admin auth, cross-device publish, secret isolation, and rotation revocation',
    (tester) async {
      late ({Process process, int port, Directory dir}) srv;
      await tester.runAsync(() async {
        srv = await _startStagingGateway();
      });
      addTearDown(() async {
        srv.process.kill();
        if (srv.dir.existsSync()) srv.dir.deleteSync(recursive: true);
      });

      final gatewayUrl = 'http://127.0.0.1:${srv.port}';
      AdminAuthService.gatewayBaseUrlOverride = gatewayUrl;

      // ── 1. Fresh install on Device A starts locked & stranger cannot claim ownership ──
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

        expect(AdminAuthService.isUnlocked, isFalse);

        // First phone sets shared password once (no owner account / Google login needed)
        final bootA = await AdminAuthService.setupInitialPassword('SharedPass#2026');
        expect(bootA.ok, isTrue);
        expect(AdminAuthService.isUnlocked, isTrue);

        // Second setup attempt is blocked (one-time atomic setup)
        final duplicateSetup = await AdminAuthService.setupInitialPassword('HijackPassword!99');
        expect(duplicateSetup.ok, isFalse);

        // Device A publishes release v1.2.24 via central backend
        final pubRes = await AdminAuthService.publishVersion(
          id: 'rc_1224',
          version: 'v1.2.24',
          notes: 'Verified cross-device build',
          url: 'https://releases.luna.app/Luna-1.2.24-arm64-v8a.apk',
        );
        expect(pubRes.statusCode, 201);

        // Verify portable backup never contains admin password or session token
        final backupJson = await PortableBackupService.exportEncryptedJson(
          password: 'backup-user-pass',
        );
        expect(backupJson.contains('SharedPass#2026'), isFalse);
        expect(backupJson.contains(AdminAuthService.activeToken!), isFalse);

        // Close Device A completely (also requires password on Device A upon reopen!)
        await StorageService.closeForTest();
        AdminAuthService.lock();
        expect(AdminAuthService.isUnlocked, isFalse);
      });

      // ── 2. Independent fresh Device B UI stays locked until central password enters ──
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

      // Public releases load on Device B cleanly with NO admin password
      expect(find.text('v1.2.24'), findsOneWidget);
      expect(find.text('ADMIN'), findsNothing);

      // Device B 5-taps title -> prompts Shared Central Admin password
      for (int i = 0; i < 5; i++) {
        await tester.tap(find.text('Luna Updates'));
        await tester.pump(const Duration(milliseconds: 30));
      }
      await _settle(tester, steps: 8);
      expect(find.text('Central Admin Access'), findsOneWidget);

      await tester.enterText(
        find.byKey(const ValueKey('central-admin-password-field')),
        'SharedPass#2026',
      );
      await tester.pump();
      await tester.tap(find.text('Unlock Admin'));
      await _settle(tester, steps: 10);
      expect(find.text('ADMIN'), findsOneWidget);

      final deviceBToken = AdminAuthService.activeToken!;

      // ── 3. Changing shared password requires current password & invalidates Device B session ──
      await tester.runAsync(() async {
        // Re-login as Device A (same shared password) and test wrong current password fails
        final loginA = await AdminAuthService.loginWithPassword('SharedPass#2026', deviceId: 'devA');
        expect(loginA.ok, isTrue);

        final badChange = await AdminAuthService.changeSharedPassword(
          currentPassword: 'WrongCurrentPassword',
          newPassword: 'UpdatedPass#2027',
        );
        expect(badChange.ok, isFalse);

        final goodChange = await AdminAuthService.changeSharedPassword(
          currentPassword: 'SharedPass#2026',
          newPassword: 'UpdatedPass#2027',
        );
        expect(goodChange.ok, isTrue);
        expect(goodChange.session?.passwordVersion, 2);

        // Device B's old active session token is now IMMEDIATELY rejected!
        final staleReq = await http.post(
          Uri.parse('$gatewayUrl/admin/versions'),
          headers: {
            'Content-Type': 'application/json',
            'X-Luna-Admin-Token': deviceBToken,
          },
          body: jsonEncode({'version': '9.9.9', 'url': 'https://bad.example/x.apk'}),
        );
        expect(staleReq.statusCode, 401);

        // Old password fails on Device B; updated password unlocks cleanly
        final oldLogin = await AdminAuthService.loginWithPassword('SharedPass#2026', deviceId: 'devB');
        expect(oldLogin.ok, isFalse);

        final newLogin = await AdminAuthService.loginWithPassword('UpdatedPass#2027', deviceId: 'devB');
        expect(newLogin.ok, isTrue);
        expect(newLogin.session?.passwordVersion, 2);
      });
    },
  );
}
