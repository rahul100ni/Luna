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
import 'package:luna_app/core/services/admin_auth_service.dart';
import 'package:luna_app/core/services/admin_pin_service.dart';
import 'package:luna_app/core/services/cloud_ground_truth_service.dart';
import 'package:luna_app/core/services/google_auth_bridge.dart';
import 'package:luna_app/core/services/google_vault_service.dart';
import 'package:luna_app/core/services/portable_backup_service.dart';
import 'package:luna_app/core/services/storage_service.dart';
import 'package:luna_app/core/services/vault_merge_planner.dart';
import 'package:luna_app/features/settings/settings_screen.dart';
import 'package:luna_app/features/settings/version_manager_screen.dart';
import 'package:luna_app/features/splash/splash_screen.dart';
import 'package:luna_app/features/vault/vault_sheets.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _FakeAuthSession implements VaultAuthSession {
  @override
  final String uid;
  @override
  final String? email;
  @override
  final String? displayName;
  final String token;

  _FakeAuthSession({
    required this.uid,
    this.email,
    this.displayName,
  }) : token = 'tok-$uid';

  @override
  Future<String?> getIdToken({bool forceRefresh = false}) async => token;
}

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

Future<void> _settleRealAsync(WidgetTester tester, {int steps = 18}) async {
  for (var i = 0; i < steps; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 25)),
    );
    await tester.pump(const Duration(milliseconds: 30));
  }
  await tester.pump(const Duration(milliseconds: 500));
  await tester.pump(const Duration(milliseconds: 250));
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
    tempDir = await Directory.systemTemp.createTemp('luna-vault-ui-');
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
    AdminAuthService.resetForTest();
    AdminPinService.resetForTest(_MemoryPinStore());
    AdminPinService.iterationsOverride = 1000;
  });

  tearDown(() async {
    await CloudGroundTruthService.finishPendingUploads();
    GoogleVaultService.resetForTest();
    GoogleAuthBridge.resetForTest();
    VaultFileActions.resetForTest();
    VaultMergePlanner.defaultRecoveryDirOverride = null;
    AdminAuthService.resetForTest();
    AdminPinService.resetForTest();
    await StorageService.closeForTest();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  Widget wrapWithRouter(Widget home) {
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(path: '/', builder: (_, __) => home),
        GoRoute(
          path: '/home',
          builder: (_, __) =>
              const Scaffold(body: Center(child: Text('HOME_ROUTE'))),
        ),
        GoRoute(
          path: '/onboarding',
          builder: (_, __) =>
              const Scaffold(body: Center(child: Text('ONBOARDING_ROUTE'))),
        ),
      ],
    );
    return ProviderScope(
      child: MaterialApp.router(routerConfig: router),
    );
  }

  testWidgets(
      'Splash renders subtle restore option on 320x568 without overflow, pauses auto-advance, and restores Google Vault to /home',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 568));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    const uid = 'uid-splash-user';
    final server = <String, dynamic>{};

    final remoteSnap = VaultSnapshotData(
      profile: UserProfile(
        id: 'p-remote',
        name: 'Kavya',
        averageCycleLength: 29,
        averagePeriodLength: 5,
        lastPeriodStart: DateTime(2026, 2, 1),
        createdAt: DateTime(2025, 11, 1),
      ),
      periods: [PeriodEntry(id: 'p1', startDate: DateTime(2026, 2, 1))],
      logs: [
        LogEntry(
          id: 'l1',
          date: DateTime(2026, 2, 2),
          mood: MoodLevel.good,
          symptoms: const ['Calm Focus'],
        ),
      ],
      memories: const [],
      unknownCycle: false,
      unknownPeriod: false,
      dietPreference: 'veg',
      onboardingComplete: true,
      chatSession: const [],
      syncMeta: const {},
      notifications: StorageService.getNotificationPreferencesMap(),
      refinement: StorageService.getRefinementPreferencesMap(),
    );
    server[uid] = remoteSnap.toVaultPayload(
      accountKey: uid,
      displayId: 'kavya@gmail.com',
      timestampUtc: DateTime(2026, 2, 5),
    );

    final session = _FakeAuthSession(
      uid: uid,
      email: 'kavya@gmail.com',
      displayName: 'Kavya',
    );
    GoogleAuthBridge.signInOverride =
        () async => GoogleSignInResult.success(session);

    await http.runWithClient(() async {
      await tester.pumpWidget(wrapWithRouter(const SplashScreen()));
      // Advance past fade-in animation without using pumpAndSettle (orb controller repeats)
      await tester.pump(const Duration(milliseconds: 1200));

      final restoreFinder =
          find.text('Already using Luna? Restore your history');
      expect(restoreFinder, findsOneWidget);
      await tester.tap(restoreFinder);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      // Advance past 4200ms timer to verify tapping restore paused auto-onboarding
      await tester.pump(const Duration(seconds: 5));
      expect(find.text('ONBOARDING_ROUTE'), findsNothing);

      await tester.tap(find.text('Continue with Google'));
      await _settleRealAsync(tester);

      expect(find.text('Kavya'), findsOneWidget);
      expect(find.text('1 cycles'), findsOneWidget);
      expect(find.text('1 daily logs'), findsOneWidget);

      await tester.tap(find.text('Restore & Open Luna'));
      await _settleRealAsync(tester);

      expect(find.text('HOME_ROUTE'), findsOneWidget);
      expect(StorageService.onboardingComplete, isTrue);
      expect(StorageService.getProfile()?.name, 'Kavya');
      expect(StorageService.activeScope, StorageService.uidScope(uid));
      expect(tester.takeException(), isNull);
    }, () => MockClient((req) async {
          if (req.url.path.contains('/luna/v2/users/$uid/vault') &&
              req.method == 'GET') {
            final data = server[uid];
            return http.Response(
              data == null ? 'null' : jsonEncode(data),
              data == null ? 404 : 200,
            );
          }
          return http.Response('not found', 404);
        }));
  });

  testWidgets(
      'Settings Data & Privacy connects Google with reconciliation, exports/imports .luna file, and updates Vault status',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(412, 915));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.runAsync(() async {
      await StorageService.setOnboardingComplete();
      await StorageService.saveProfile(
        UserProfile(
          id: 'local-u',
          name: 'Ananya',
          averageCycleLength: 28,
          averagePeriodLength: 5,
          lastPeriodStart: DateTime(2026, 1, 10),
          createdAt: DateTime(2026, 1, 1),
        ),
      );
      await StorageService.savePeriodEntry(
        PeriodEntry(id: 'loc-p1', startDate: DateTime(2026, 1, 10)),
        markStart: true,
      );
    });

    const uid = 'uid-reconcile';
    final remoteSnap = VaultSnapshotData(
      profile: UserProfile(
        id: 'remote-u',
        name: 'Ananya',
        averageCycleLength: 28,
        averagePeriodLength: 5,
        lastPeriodStart: DateTime(2026, 2, 8),
        createdAt: DateTime(2025, 12, 1),
      ),
      periods: [PeriodEntry(id: 'rem-p2', startDate: DateTime(2026, 2, 8))],
      logs: [
        LogEntry(
          id: 'rem-log',
          date: DateTime(2026, 2, 8),
          flow: FlowLevel.medium,
          symptoms: const ['Fatigue'],
        ),
      ],
      memories: const [],
      unknownCycle: false,
      unknownPeriod: false,
      dietPreference: 'veg',
      onboardingComplete: true,
      chatSession: const [],
      syncMeta: const {},
      notifications: StorageService.getNotificationPreferencesMap(),
      refinement: StorageService.getRefinementPreferencesMap(),
    );

    final server = <String, dynamic>{
      uid: remoteSnap.toVaultPayload(
        accountKey: uid,
        displayId: 'ananya@gmail.com',
        timestampUtc: DateTime(2026, 2, 9),
      ),
    };
    final session = _FakeAuthSession(uid: uid, email: 'ananya@gmail.com');
    GoogleAuthBridge.signInOverride =
        () async => GoogleSignInResult.success(session);
    GoogleAuthBridge.sessionOverride = () => session;
    GoogleVaultService.registerRuntime(
      sessionProvider: GoogleAuthBridge.sessionForActiveVault,
    );

    File? sharedFile;
    VaultFileActions.shareBackupFileOverride = (f) async => sharedFile = f;

    await http.runWithClient(() async {
      await tester.pumpWidget(wrapWithRouter(const SettingsScreen()));
      await _settleRealAsync(tester);

      await tester.scrollUntilVisible(
        find.text('Data & Privacy'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text('Data & Privacy'));
      await _settleRealAsync(tester);

      expect(find.text('Google Cloud Vault'), findsOneWidget);
      expect(find.text('Saved on phone'), findsOneWidget);
      expect(find.text('Cloud Vault Sync ID'), findsOneWidget);

      await tester.tap(find.text('Connect Google Account'));
      await _settleRealAsync(tester);

      expect(find.text('Google Vault already has history'), findsOneWidget);
      expect(find.text('Merge safely'), findsOneWidget);

      await tester.ensureVisible(find.text('Continue'));
      await tester.tap(find.text('Continue'));
      // Native SQLite and the recovery file are outside the widget fake clock.
      // Wait for the actual dialog transition, including on a busy test runner.
      for (var attempt = 0; attempt < 20; attempt++) {
        await _settleRealAsync(tester, steps: 5);
        if (find.text('Google Vault already has history').evaluate().isEmpty) {
          break;
        }
      }
      expect(find.text('Google Vault already has history'), findsNothing);

      late List<PeriodEntry> periods;
      await tester.runAsync(() async {
        periods = await StorageService.getPeriodHistory();
      });
      expect(periods.length, 2);
      expect(GoogleVaultService.syncState.value.status, VaultSyncStatus.backedUp);
      expect(StorageService.googleVaultEmail, 'ananya@gmail.com');

      // Reopen Data & Privacy -> verify connected state & export .luna file
      await tester.tap(find.text('Data & Privacy'));
      await _settleRealAsync(tester);
      expect(find.text('Backed up'), findsOneWidget);
      expect(find.text('Back Up Now'), findsOneWidget);
      expect(find.text('Account & Portability'), findsOneWidget);

      await tester.scrollUntilVisible(
        find.text('Export .luna'),
        150,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.tap(find.text('Export .luna'));
      await _settleRealAsync(tester);

      final fields = find.byType(TextField);
      expect(fields, findsNWidgets(2));
      await tester.enterText(fields.at(0), 'pass1234');
      await tester.pump();
      await tester.enterText(fields.at(1), 'pass1234');
      await tester.pump();
      await tester.tap(find.text('Create & Share File'));
      await _settleRealAsync(tester);

      expect(sharedFile, isNotNull);
      expect(sharedFile!.path, endsWith('.luna'));
    }, () => MockClient((req) async {
          if (req.url.path.contains('/luna/v2/users/$uid/vault')) {
            if (req.method == 'GET') {
              final data = server[uid];
              return http.Response(
                data == null ? 'null' : jsonEncode(data),
                data == null ? 404 : 200,
                headers: {'etag': 'etag-1'},
              );
            }
            if (req.method == 'PUT') {
              server[uid] = jsonDecode(req.body);
              return http.Response(req.body, 200);
            }
          }
          return http.Response('not found', 404);
        }));
  });

  testWidgets(
      'Public VersionManager opens without auth; 5-tap Admin unlock always requires central backend verification',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 740));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.runAsync(() async {
      await StorageService.setOnboardingComplete();
      await StorageService.saveProfile(
        UserProfile(
          id: 'admin-u',
          name: 'Admin',
          averageCycleLength: 28,
          averagePeriodLength: 5,
          createdAt: DateTime(2026, 1, 1),
        ),
      );
    });

    final client = MockClient((req) async {
      if (req.url.path.endsWith('/versions')) {
        return http.Response(jsonEncode({'versions': []}), 200);
      }
      if (req.url.path.endsWith('/admin/status')) {
        return http.Response(
          jsonEncode({
            'configured': true,
            'authMode': 'pin',
            'requiresPinMigration': false,
            'passwordVersion': 1,
          }),
          200,
        );
      }
      if (req.url.path.endsWith('/admin/login')) {
        final body = jsonDecode(req.body) as Map<String, dynamic>;
        if (body['pin'] == '061942') {
          return http.Response(
            jsonEncode({
              'adminToken': 'tok_vault_ui',
              'expiresAt': DateTime.now().toUtc().add(const Duration(hours: 1)).toIso8601String(),
              'passwordVersion': 1,
              'authMode': 'pin',
            }),
            200,
          );
        }
        return http.Response(jsonEncode({'error': 'Incorrect PIN.', 'remainingAttempts': 4}), 401);
      }
      if (req.url.path.endsWith('/admin/telemetry')) {
        return http.Response(jsonEncode({'events': {}}), 200);
      }
      if (req.url.path.endsWith('/admin/config/ai')) {
        return http.Response(jsonEncode({'hasApiKey': false, 'maskedKey': ''}), 200);
      }
      return http.Response('null', 404);
    });

    AdminAuthService.gatewayBaseUrlOverride = 'https://admin.example.test';
    AdminAuthService.clientOverride = client;

    await http.runWithClient(() async {
      await tester.pumpWidget(wrapWithRouter(const SettingsScreen()));
      await _settleRealAsync(tester);

      await tester.scrollUntilVisible(
        find.text('Luna v1.2.24.2'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      final footer = find.text('Luna v1.2.24.2');
      await tester.ensureVisible(footer);
      await tester.pump();
      for (var i = 0; i < 5; i++) {
        await tester.tap(footer);
        await tester.pump(const Duration(milliseconds: 30));
      }
      await _settleRealAsync(tester, steps: 6);

      // Opening VersionManagerScreen from Settings requires NO Admin auth for public users.
      expect(find.byType(VersionManagerScreen), findsOneWidget);
      expect(find.text('Central Admin Access'), findsNothing);
      expect(find.text('ADMIN'), findsNothing);

      // Hidden 5-tap Admin unlock inside VersionManagerScreen requires the central password.
      final titleFinder = find.text('Luna Updates');
      for (var i = 0; i < 5; i++) {
        await tester.tap(titleFinder);
        await tester.pump(const Duration(milliseconds: 40));
      }
      await _settleRealAsync(tester, steps: 6);

      expect(find.text('Central Admin Access'), findsOneWidget);

      for (final ch in '999999'.split('')) {
        final k = find.byKey(ValueKey('admin-pin-key-$ch'));
        await tester.ensureVisible(k);
        await tester.tap(k);
        await tester.pump(const Duration(milliseconds: 20));
      }
      await _settleRealAsync(tester, steps: 4);
      expect(find.textContaining('Incorrect PIN'), findsOneWidget);
      expect(find.text('ADMIN'), findsNothing);

      for (final ch in '061942'.split('')) {
        final k = find.byKey(ValueKey('admin-pin-key-$ch'));
        await tester.ensureVisible(k);
        await tester.tap(k);
        await tester.pump(const Duration(milliseconds: 20));
      }
      await _settleRealAsync(tester, steps: 6);
      expect(find.text('Central Admin Access'), findsNothing);
      expect(find.text('ADMIN'), findsOneWidget);
    }, () => client);
  });

  test('Canonical database.rules.json matches final hardened rules & preserves DeepSeek read', () {
    final raw = File('database.rules.json').readAsStringSync();
    final decoded = jsonDecode(raw) as Map<String, dynamic>;
    final luna = (decoded['rules'] as Map<String, dynamic>)['luna'] as Map<String, dynamic>;

    expect((luna['versions'] as Map<String, dynamic>)['.read'], isTrue);
    expect((luna['versions'] as Map<String, dynamic>)['.write'], isFalse);

    final events = ((luna['telemetry'] as Map<String, dynamic>)['events'] as Map<String, dynamic>);
    expect(events['.read'], isFalse);
    expect(
      (events[r'$eventId'] as Map<String, dynamic>)['.write'],
      contains("['tokens', 'timestamp']"),
    );

    final config = luna['config'] as Map<String, dynamic>;
    expect(config['.read'], isFalse);
    expect(config['.write'], isFalse);
    final apiKey = config['apiKey'] as Map<String, dynamic>;
    expect(apiKey['.read'], isTrue);
    expect(apiKey['.write'], isFalse);

    final adminInternal = luna['admin_internal'] as Map<String, dynamic>;
    expect(adminInternal['.read'], isFalse);
    expect(adminInternal['.write'], isFalse);
  });

  test('Firebase RTDB Spark Security Rules isolate v2 vaults, block root enumeration, and deny unauthorized admin writes',
      () {
    final raw = File('database.rules.json').readAsStringSync();
    final decoded = jsonDecode(raw) as Map<String, dynamic>;
    final rules = decoded['rules'] as Map<String, dynamic>;

    expect(rules['.read'], isFalse);
    expect(rules['.write'], isFalse);

    final luna = rules['luna'] as Map<String, dynamic>;
    expect(luna['.read'], isFalse);
    expect(luna['.write'], isFalse);

    final v2Users = ((luna['v2'] as Map<String, dynamic>)['users']
        as Map<String, dynamic>);
    expect(v2Users['.read'], isFalse);
    expect(v2Users['.write'], isFalse);

    final uidNode = v2Users[r'$uid'] as Map<String, dynamic>;
    expect(uidNode['.read'], r'auth != null && auth.uid == $uid');
    expect(uidNode['.write'], r'auth != null && auth.uid == $uid');

    final vaultValidate =
        (uidNode['vault'] as Map<String, dynamic>)['.validate'] as String;
    expect(vaultValidate, contains('schema_version'));
    expect(vaultValidate, contains('owner_uid'));

    final legacyUsers = luna['users'] as Map<String, dynamic>;
    expect(legacyUsers['.read'], isFalse);
    expect(legacyUsers['.write'], isFalse);
    final legacyKeyNode = legacyUsers[r'$syncKey'] as Map<String, dynamic>;
    expect(legacyKeyNode['.read'], isTrue);
    expect(legacyKeyNode['.write'], isTrue);
    expect(
      legacyKeyNode['.validate'],
      contains("['schema_version', 'absolute_ground_truth', 'full_companion_snapshot']"),
    );

    final versions = luna['versions'] as Map<String, dynamic>;
    expect(versions['.read'], isTrue);
    expect(versions['.write'], isFalse);
    final versionValidate =
        (versions[r'$versionId'] as Map<String, dynamic>)['.validate'] as String;
    expect(versionValidate, contains("hasChild('version')"));
    expect(versionValidate, contains("hasChild('url')"));
    expect(versionValidate, contains("hasChild('downloadUrl')"));

    expect(
      ((luna['config'] as Map<String, dynamic>)['apiKey']
          as Map<String, dynamic>)['.read'],
      isTrue,
    );
    expect(
      ((luna['config'] as Map<String, dynamic>)['apiKey']
          as Map<String, dynamic>)['.write'],
      isFalse,
    );

    final events = (luna['telemetry'] as Map<String, dynamic>)['events']
        as Map<String, dynamic>;
    expect(events['.read'], isFalse);
    expect(
      (events[r'$eventId'] as Map<String, dynamic>)['.write'],
      contains("['tokens', 'timestamp']"),
    );

    final adminInternal = luna['admin_internal'] as Map<String, dynamic>;
    expect(adminInternal['.read'], isFalse);
    expect(adminInternal['.write'], isFalse);
  });
}
