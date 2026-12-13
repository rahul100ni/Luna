import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:luna_app/core/models/log_entry.dart';
import 'package:luna_app/core/models/user_profile.dart';
import 'package:luna_app/core/providers/cycle_provider.dart';
import 'package:luna_app/core/services/cloud_ground_truth_service.dart';
import 'package:luna_app/core/services/cycle_engine.dart';
import 'package:luna_app/core/services/deepseek_service.dart';
import 'package:luna_app/core/services/google_auth_bridge.dart';
import 'package:luna_app/core/services/google_vault_service.dart';
import 'package:luna_app/core/services/storage_service.dart';
import 'package:luna_app/core/services/vault_merge_planner.dart';
import 'package:luna_app/features/luna_ai/luna_ai_screen.dart';

class _FakeVaultSession implements VaultAuthSession {
  @override
  final String uid;
  @override
  final String? email;
  @override
  final String? displayName;

  const _FakeVaultSession({
    required this.uid,
    this.email,
    this.displayName,
  });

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

Future<void> _drainUi(WidgetTester tester, {int cycles = 12}) async {
  for (int i = 0; i < cycles; i++) {
    await tester.pump(const Duration(milliseconds: 60));
    await tester
        .runAsync(() => Future.delayed(const Duration(milliseconds: 60)));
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
    int avgCycleLength = 28,
    int avgPeriodLength = 5,
    bool cycleUnknown = false,
  }) async {
    SharedPreferences.setMockInitialValues({
      'onboarding_complete': true,
      'cycle_length_unknown': cycleUnknown,
    });
    tempDir = await Directory.systemTemp.createTemp('luna_12241_');
    await databaseFactory.setDatabasesPath(tempDir.path);
    CloudGroundTruthService.resetQueueForTest();
    DeepSeekService.resetForTest();
    GoogleAuthBridge.resetForTest();
    GoogleVaultService.resetForTest();
    await StorageService.init();
    await StorageService.saveProfile(
      UserProfile(
        id: 'user-undo',
        name: 'Ananya',
        averageCycleLength: avgCycleLength,
        averagePeriodLength: avgPeriodLength,
        lastPeriodStart: anchor,
        createdAt: DateTime(2025, 1, 1),
      ),
    );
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

  const session = _FakeVaultSession(
    uid: 'probe',
    email: 'probe@example.test',
    displayName: 'Test profile',
  );
  final date = DateTime(2026, 12, 12);

  Future<void> vaultSetup() async {
    await initFreshDb();
    VaultMergePlanner.defaultRecoveryDirOverride = tempDir;
    await StorageService.setGoogleVaultBinding(uid: session.uid);
    final profile = StorageService.getProfile()!;
    await StorageService.switchAccountScope(
        StorageService.uidScope(session.uid),
        uid: session.uid);
    await StorageService.saveProfile(profile);
    await StorageService.setOnboardingComplete();
  }

  Future<Map<String, dynamic>> snapshot() async =>
      (await VaultSnapshotData.captureLocal())!.toVaultPayload(
          accountKey: session.uid,
          displayId: session.uid,
          timestampUtc: DateTime.now().toUtc());

  test(
      'Blocker B: Vault merge must not drop another phone edit during connect merge review',
      () async {
    await vaultSetup();
    await StorageService.saveLogEntry(
        LogEntry(id: 'original', date: date, symptoms: ['Headache']));
    var server = await snapshot();
    var rev = 1;
    MockClient factory() => MockClient((req) async {
          if (req.method == 'GET') {
            return http.Response(jsonEncode(server), 200,
                headers: {'etag': '"rev$rev"'});
          }
          if (req.headers['If-Match'] != '"rev$rev"') {
            return http.Response('precondition failed', 412);
          }
          server = jsonDecode(req.body);
          rev++;
          return http.Response('{}', 200, headers: {'etag': '"rev$rev"'});
        });

    final prep = await http.runWithClient(
        () => GoogleVaultService.connectAndPrepare(session), factory);
    expect(prep.disposition, GoogleConnectDisposition.reconciliationRequired);
    expect(prep.remotePreview?.etag, '"rev1"');
    expect(prep.mergePlan, isNotNull);

    // Another phone adds a record while the review sheet is open
    (server['absolute_ground_truth']['log_entries'] as List).add(LogEntry(
        id: 'otherPhone',
        date: date.addCalendarDays(-1),
        symptoms: ['Fatigue']).toMap());
    rev++;

    final res = await http.runWithClient(
        () => GoogleVaultService.commitReconciliation(
            session: session,
            plan: prep.mergePlan!,
            mode: TransferMode.mergeWithDestination,
            recoveryDirOverride: tempDir),
        factory);

    expect(res.success, isTrue);
    final logs = VaultSnapshotData.parseVaultPayload(server).logs;
    expect(logs.any((e) => e.id == 'otherPhone'), isTrue);
    expect(logs.any((e) => e.id == 'original'), isTrue);
    final localLogs = await StorageService.getLogEntries();
    expect(localLogs.any((e) => e.id == 'otherPhone'), isTrue);
  });

  test(
      'Blocker B2: Keep-phone choice refuses stale overwrite when server ETag advances during review (including missing ETag)',
      () async {
    await vaultSetup();
    await StorageService.saveLogEntry(
        LogEntry(id: 'local1', date: date, symptoms: ['Cramps']));
    var server = await snapshot();
    // Server has no ETag header, testing digest-based revalidation too
    MockClient factory() => MockClient((req) async {
          if (req.method == 'GET') {
            return http.Response(jsonEncode(server), 200);
          }
          server = jsonDecode(req.body);
          return http.Response('{}', 200);
        });

    final prep = await http.runWithClient(
        () => GoogleVaultService.connectAndPrepare(session), factory);
    expect(prep.mergePlan, isNotNull);

    // Another phone adds a record while review is open
    (server['absolute_ground_truth']['log_entries'] as List).add(LogEntry(
        id: 'remoteNew',
        date: date.addCalendarDays(-2),
        symptoms: ['Nausea']).toMap());

    // Keep phone's copy must NOT silently overwrite remoteNew!
    final res = await http.runWithClient(
        () => GoogleVaultService.commitReconciliation(
            session: session,
            plan: prep.mergePlan!,
            mode: TransferMode.replaceDestinationWithSource,
            recoveryDirOverride: tempDir),
        factory);

    expect(res.success, isFalse);
    expect(res.conflictsDetected, greaterThan(0));
    final serverLogs = VaultSnapshotData.parseVaultPayload(server).logs;
    expect(serverLogs.any((e) => e.id == 'remoteNew'), isTrue);
  });

  test('Review revalidates its ETag and picks up local edits during the GET',
      () async {
    await vaultSetup();
    await StorageService.saveLogEntry(
        LogEntry(id: 'local', date: date, symptoms: ['Headache']));
    var server = await snapshot();
    var reviewing = false;
    var injectEdit = true;
    var sawConditionalWrite = false;
    MockClient factory() => MockClient((req) async {
          if (req.method == 'GET') {
            expect(req.headers['X-Firebase-ETag'], 'true');
            if (reviewing && injectEdit) {
              injectEdit = false;
              await StorageService.saveLogEntry(LogEntry(
                id: 'late',
                date: date.addCalendarDays(-1),
                symptoms: ['Fatigue'],
              ));
            }
            return http.Response(jsonEncode(server), 200,
                headers: {'etag': '"original"'});
          }
          expect(req.method, 'PUT');
          expect(req.headers['If-Match'], '"original"');
          sawConditionalWrite = true;
          server = jsonDecode(req.body);
          return http.Response(req.body, 200);
        });
    final prep = await http.runWithClient(
        () => GoogleVaultService.connectAndPrepare(session), factory);
    reviewing = true;
    final result = await http.runWithClient(
        () => GoogleVaultService.commitReconciliation(
            session: session,
            plan: prep.mergePlan!,
            remotePreview: prep.remotePreview,
            mode: TransferMode.mergeWithDestination,
            recoveryDirOverride: tempDir),
        factory);
    expect(result.success, isTrue, reason: result.message);
    expect(sawConditionalWrite, isTrue);
    expect(VaultSnapshotData.parseVaultPayload(server).logs.map((e) => e.id),
        unorderedEquals(['local', 'late']));
    expect((await StorageService.getLogEntries()).map((e) => e.id),
        unorderedEquals(['local', 'late']));
  });

  testWidgets(
      'Blocker A: Chat Undo preserves same-day manual edit made while waiting for AI',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(412, 915));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final c = ProviderContainer();
    addTearDown(c.dispose);
    final response = Completer<http.Response>();
    bool requested = false;
    final today = DateTime.now().toCalendarDate();
    await tester.runAsync(() async {
      await initFreshDb();
      DeepSeekService.setApiKey('mock-key');
      DeepSeekService.clientOverride = MockClient((_) {
        requested = true;
        return response.future;
      });
      await c.read(periodHistoryProvider.notifier).ready;
      await c.read(logEntriesProvider.notifier).ready;
    });
    await tester.pumpWidget(UncontrolledProviderScope(
        container: c,
        child: const MaterialApp(home: LunaAiScreen(resume: 'true'))));
    await tester.pump(const Duration(milliseconds: 250));
    await tester.enterText(find.byType(TextField), 'I have a headache today');
    await tester.pump();
    await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
    await _drainUi(tester);

    await tester.runAsync(() async {
      expect(requested, true);
      final old = (await StorageService.getLogForDate(today))!;
      expect(old.symptoms, contains('Headache'));
      await c.read(logEntriesProvider.notifier).addEntry(old.copyWith(
            energyLevel: 3,
            notes: 'manual note',
            symptoms: [...old.symptoms, 'Bloating'],
          ));
    });
    response.complete(http.Response(
        jsonEncode({
          'choices': [
            {
              'message': {'content': 'Okay'}
            }
          ]
        }),
        200));
    await _drainUi(tester);
    await tester.ensureVisible(find.text('Undo').last);
    await tester.tap(find.text('Undo').last);
    await _drainUi(tester);
    // Duplicate tap after already undone should be a no-op
    await tester.runAsync(() async {
      final row = await StorageService.getLogForDate(today);
      expect(row, isNotNull);
      expect(row!.energyLevel, 3);
      expect(row.notes, 'manual note');
      expect(row.symptoms, isNot(contains('Headache')));
      expect(row.symptoms, contains('Bloating'));
    });
    await _disposeTree(tester);
  });
}
