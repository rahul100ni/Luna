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
import 'package:luna_app/core/services/google_auth_bridge.dart';
import 'package:luna_app/core/services/google_vault_service.dart';
import 'package:luna_app/core/services/storage_service.dart';
import 'package:luna_app/features/settings/settings_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _TestVaultSession implements VaultAuthSession {
  @override
  final String uid;
  @override
  final String? email;
  @override
  final String? displayName;

  const _TestVaultSession({
    required this.uid,
    this.email,
    this.displayName,
  });

  @override
  Future<String?> getIdToken({bool forceRefresh = false}) async => 'tok-test';
}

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
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  late Directory dbDir;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    GoogleFonts.config.allowRuntimeFetching = false;
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    _installStubFonts();
    dbDir = await Directory.systemTemp.createTemp('luna-vault-disconnect-db-');
    databaseFactory.setDatabasesPath(dbDir.path);
  });

  tearDownAll(() async {
    try {
      await dbDir.delete(recursive: true);
    } catch (_) {}
  });

  tearDown(() async {
    GoogleAuthBridge.resetForTest();
    await StorageService.closeForTest();
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await StorageService.init();
    GoogleAuthBridge.resetForTest();
    GoogleVaultService.refreshSyncStatusNotifier();
  });

  testWidgets('Disconnecting Google Vault clears Google ID everywhere across Settings, Portability, cold restart & reconnect', (tester) async {
    await tester.binding.setSurfaceSize(const Size(393, 851));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final container = ProviderContainer();
    addTearDown(container.dispose);

    // Seed local profile, period, and log in isolated UID container + connect Google Vault
    await tester.runAsync(() async {
      await StorageService.switchAccountScope(
        StorageService.uidScope('uid-maya'),
        uid: 'uid-maya',
        email: 'maya@gmail.com',
        displayName: 'Maya',
      );
      await StorageService.saveProfile(
        UserProfile(
          id: 'u-maya',
          name: 'Maya',
          averageCycleLength: 28,
          averagePeriodLength: 5,
          lastPeriodStart: DateTime(2026, 12, 1),
          createdAt: DateTime(2026, 1, 1),
        ),
      );
      await StorageService.setOnboardingComplete();
      await container.read(periodHistoryProvider.notifier).addPeriodStart(DateTime(2026, 12, 1));
      await container.read(logEntriesProvider.notifier).addEntry(
            LogEntry(
              id: 'log-1',
              date: DateTime(2026, 12, 3),
              mood: MoodLevel.good,
              energyLevel: 4,
              symptoms: const ['Clarity'],
            ),
          );
      await StorageService.setGoogleVaultBinding(
        uid: 'uid-maya',
        email: 'maya@gmail.com',
        displayName: 'Maya',
      );
      GoogleVaultService.refreshSyncStatusNotifier();
    });

    final router = GoRouter(
      initialLocation: '/settings',
      routes: [
        GoRoute(
          path: '/settings',
          builder: (context, state) => const SettingsScreen(),
        ),
        GoRoute(
          path: '/onboarding',
          builder: (context, state) => const Scaffold(body: Text('Onboarding')),
        ),
      ],
    );

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await _settle(tester, steps: 12);

    // Initially linked: Settings shows maya@gmail.com
    final dataPrivacyTile = find.text('Data & Privacy');
    await tester.scrollUntilVisible(
      dataPrivacyTile,
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await _settle(tester, steps: 6);
    expect(find.textContaining('maya@gmail.com'), findsOneWidget);

    // Open Data & Privacy sheet -> verify Google Vault shows maya@gmail.com
    await tester.tap(dataPrivacyTile);
    await _settle(tester, steps: 10);
    expect(find.text('maya@gmail.com'), findsWidgets);

    // Open Account & Portability sheet -> disconnect
    await tester.ensureVisible(find.text('Account & Portability'));
    await tester.tap(find.text('Account & Portability'));
    await _settle(tester, steps: 10);
    expect(find.text('maya@gmail.com'), findsWidgets);

    await tester.ensureVisible(find.text('Disconnect Google Vault'));
    await tester.tap(find.text('Disconnect Google Vault'));
    await _settle(tester, steps: 12);

    // Clear binding getters & sync state immediately
    expect(StorageService.isGoogleVaultEnabled, isFalse);
    expect(StorageService.googleVaultEmail, isNull);
    expect(StorageService.googleVaultUid, isNull);
    expect(GoogleVaultService.syncState.value.email, isNull);
    for (final c in StorageService.listSavedAccountContainers()) {
      if (c.scope == StorageService.activeScope) {
        expect(c.email, isNull);
        expect(c.uid, isNull);
      }
    }

    // Back on SettingsScreen: maya@gmail.com MUST BE GONE immediately!
    expect(find.textContaining('maya@gmail.com'), findsNothing);
    expect(find.text('Local storage, backup, and reset options'), findsOneWidget);

    // Reopen Data & Privacy and Portability: maya@gmail.com MUST STILL BE GONE!
    await tester.tap(find.text('Data & Privacy'));
    await _settle(tester, steps: 10);
    expect(find.textContaining('maya@gmail.com'), findsNothing);
    expect(find.text('Portability'), findsOneWidget);

    await tester.ensureVisible(find.text('Portability'));
    await tester.tap(find.text('Portability'));
    await _settle(tester, steps: 10);
    expect(find.textContaining('maya@gmail.com'), findsNothing);

    // Pop Accountability sheet cleanly
    await tester.binding.handlePopRoute();
    await _settle(tester, steps: 6);

    // Simulate cold restart offline: local history 100% intact, still disconnected, no stale Google email!
    await tester.runAsync(() async {
      await StorageService.closeForTest();
      await StorageService.init();
      GoogleVaultService.refreshSyncStatusNotifier();
    });
    expect(StorageService.isGoogleVaultEnabled, isFalse);
    expect(StorageService.googleVaultEmail, isNull);
    expect(StorageService.getProfile()?.name, 'Maya');
    final logsAfterRestart = (await tester.runAsync(() => StorageService.getLogEntries()))!;
    expect(logsAfterRestart.length, greaterThanOrEqualTo(2)); // Dec 1 flow + Dec 3 log
    expect(logsAfterRestart.any((e) => e.symptoms.contains('Clarity')), isTrue);

    // Reconnect same account with empty remote vault -> copies local smoothly & restores email
    final server = <String, Map<String, dynamic>>{};
    final mockHttp = MockClient((req) async {
      if (req.method == 'GET') {
        if (server.isEmpty) return http.Response('null', 200);
        return http.Response(jsonEncode(server['uid-maya']), 200);
      }
      if (req.method == 'PUT') {
        server['uid-maya'] = jsonDecode(req.body) as Map<String, dynamic>;
        return http.Response(req.body, 200);
      }
      return http.Response('{}', 405);
    });
    final prep = await tester.runAsync(
      () => http.runWithClient(
        () => GoogleVaultService.connectAndPrepare(
          const _TestVaultSession(
            uid: 'uid-maya',
            email: 'maya@gmail.com',
            displayName: 'Maya',
          ),
        ),
        () => mockHttp,
      ),
    );
    expect(prep?.disposition, GoogleConnectDisposition.backedUpNewVault);
    expect(StorageService.isGoogleVaultEnabled, isTrue);
    expect(StorageService.googleVaultEmail, 'maya@gmail.com');
  }, timeout: const Timeout(Duration(seconds: 30)));

  test('Legacy stale google_vault_email with google_vault_enabled=false never surfaces in getters', () async {
    SharedPreferences.setMockInitialValues({
      'google_vault_enabled': false,
      'google_vault_uid': 'stale-uid',
      'google_vault_email': 'stale.old@gmail.com',
    });
    await StorageService.closeForTest();
    await StorageService.init();
    GoogleVaultService.refreshSyncStatusNotifier();

    expect(StorageService.isGoogleVaultEnabled, isFalse);
    expect(StorageService.googleVaultUid, isNull);
    expect(StorageService.googleVaultEmail, isNull);
    expect(GoogleVaultService.syncState.value.email, isNull);
  });
}
