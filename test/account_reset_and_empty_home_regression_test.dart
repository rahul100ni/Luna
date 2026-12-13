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
import 'package:luna_app/core/services/cloud_ground_truth_service.dart';
import 'package:luna_app/core/services/google_auth_bridge.dart';
import 'package:luna_app/core/services/google_vault_service.dart';
import 'package:luna_app/core/services/storage_service.dart';
import 'package:luna_app/core/services/vault_merge_planner.dart';
import 'package:luna_app/features/home/home_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _TestSession implements VaultAuthSession {
  @override
  final String uid;
  @override
  final String? email;
  @override
  final String? displayName;
  const _TestSession({required this.uid, this.email, this.displayName});

  @override
  Future<String?> getIdToken({bool forceRefresh = false}) async => 'tok-$uid';
}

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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDir;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    _installOfflineGoogleFontsAssets();
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({'onboarding_complete': true});
    tempDir = await Directory.systemTemp.createTemp('luna_b1_b2_');
    await databaseFactory.setDatabasesPath(tempDir.path);
    CloudGroundTruthService.resetQueueForTest();
    GoogleAuthBridge.resetForTest();
    GoogleVaultService.resetForTest();
    await StorageService.init();
  });

  tearDown(() async {
    GoogleAuthBridge.resetForTest();
    GoogleVaultService.resetForTest();
    CloudGroundTruthService.resetQueueForTest();
    await StorageService.closeForTest();
    try {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    } catch (_) {}
  });

  testWidgets('B1: Second empty Google account offers recoverable Home and disposes cleanly',
      (tester) async {
    const sessA = _TestSession(uid: 'uid-a', email: 'a@example.com', displayName: 'Alpha');
    const sessB = _TestSession(uid: 'uid-b-empty', email: 'b@example.com', displayName: 'Beta');

    await tester.runAsync(() async {
      await StorageService.saveProfile(
        UserProfile(
          id: 'prof-a',
          name: 'Alpha',
          averageCycleLength: 28,
          averagePeriodLength: 5,
          createdAt: DateTime(2025, 1, 1),
        ),
      );
      await http.runWithClient(() async {
        await GoogleVaultService.connectAndPrepare(sessA);
        final prepB = await GoogleVaultService.connectAndPrepare(sessB);
        expect(prepB.disposition, GoogleConnectDisposition.needsSetup);
        expect(StorageService.getProfile(), isNull);
      }, () => MockClient((req) async {
        if (req.method == 'GET') return http.Response('null', 404);
        if (req.method == 'PUT') return http.Response('{}', 200);
        return http.Response('null', 404);
      }));
    });

    final container = ProviderContainer();
    addTearDown(container.dispose);
    final router = GoRouter(
      routes: [
        GoRoute(path: '/', builder: (_, __) => const HomeScreen()),
        GoRoute(path: '/onboarding', builder: (_, __) => const Scaffold(body: Text('Onboarding'))),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('Set up Luna'), findsOneWidget);
    expect(find.textContaining('Return to'), findsOneWidget);

    // Dispose tree cleanly without ancestor lookup assertion
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 200));
    expect(tester.takeException(), isNull);
  });

  test('B2: Device-wide wipe clears guest copy, linked account, and recovery_points', () async {
    const sess = _TestSession(uid: 'uid-wipe', email: 'wipe@example.com');
    await StorageService.saveProfile(
      UserProfile(
        id: 'guest-prof',
        name: 'GuestUser',
        averageCycleLength: 28,
        averagePeriodLength: 5,
        createdAt: DateTime(2025, 1, 1),
      ),
    );
    await StorageService.saveLogEntry(
      LogEntry(
        id: 'guest-log',
        date: DateTime(2026, 12, 10),
        symptoms: const ['Headache'],
      ),
    );
    await StorageService.copyActiveContainerToScope(
      StorageService.uidScope(sess.uid),
      uid: sess.uid,
      email: sess.email,
      displayName: 'GuestUser',
    );
    final recoveryFile = await VaultMergePlanner.createPreMergeRecoveryCheckpoint(
      directoryOverride: tempDir,
    );
    expect(recoveryFile, isNotNull);
    expect(await recoveryFile!.exists(), isTrue);

    await StorageService.clearAllDeviceData(recoveryDirOverride: tempDir);

    expect(StorageService.activeScope, StorageService.guestScope);
    expect(StorageService.onboardingComplete, isFalse);
    expect(StorageService.getProfile(), isNull);
    expect(await StorageService.getLogEntries(limit: 50), isEmpty);
    expect(StorageService.listSavedAccountContainers(), isEmpty);
    expect(await recoveryFile.exists(), isFalse);
  });
}
