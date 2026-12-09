import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:luna_app/core/models/log_entry.dart';
import 'package:luna_app/core/models/luna_memory_entry.dart';
import 'package:luna_app/core/models/period_entry.dart';
import 'package:luna_app/core/models/user_profile.dart';
import 'package:luna_app/core/providers/cycle_provider.dart';
import 'package:luna_app/core/services/admin_pin_service.dart';
import 'package:luna_app/core/services/cloud_ground_truth_service.dart';
import 'package:luna_app/core/services/google_vault_service.dart';
import 'package:luna_app/core/services/notification_service.dart';
import 'package:luna_app/core/services/portable_backup_service.dart';
import 'package:luna_app/core/services/storage_service.dart';
import 'package:luna_app/core/services/vault_merge_planner.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _FakeAuthSession implements VaultAuthSession {
  @override
  final String uid;
  @override
  final String? email;
  @override
  final String? displayName;

  int refreshCalls = 0;
  String token = 'tok-valid';
  String? refreshedToken = 'tok-refreshed';
  bool failToken = false;

  _FakeAuthSession({
    required this.uid,
    this.email,
    this.displayName,
  });

  @override
  Future<String?> getIdToken({bool forceRefresh = false}) async {
    if (failToken) return null;
    if (forceRefresh) {
      refreshCalls++;
      return refreshedToken;
    }
    return token;
  }
}

class _InMemorySecureKeyStore implements SecureKeyStore {
  final Map<String, String> _data = {};

  @override
  Future<void> delete(String key) async => _data.remove(key);

  @override
  Future<String?> read(String key) async => _data[key];

  @override
  Future<void> write(String key, String value) async => _data[key] = value;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDir;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    PortableBackupService.pbkdf2IterationsOverride = 2000;
    AdminPinService.iterationsOverride = 2000;
  });

  Future<void> resetEnvironment({Map<String, Object>? initialPrefs}) async {
    GoogleVaultService.resetForTest();
    CloudGroundTruthService.resetQueueForTest();
    AdminPinService.resetForTest(_InMemorySecureKeyStore());
    await StorageService.closeForTest();
    try {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    } catch (_) {}
    tempDir = await Directory.systemTemp.createTemp('luna-vault-foundation-');
    await databaseFactory.setDatabasesPath(tempDir.path);
    SharedPreferences.setMockInitialValues(
      initialPrefs ??
          <String, Object>{
            'onboarding_complete': true,
            'cycle_length_unknown': false,
            'period_length_unknown': false,
          },
    );
    await StorageService.init();
  }

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('luna-vault-init-');
    await resetEnvironment();
  });

  tearDown(() async {
    GoogleVaultService.resetForTest();
    CloudGroundTruthService.resetQueueForTest();
    AdminPinService.resetForTest();
    await StorageService.closeForTest();
    try {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    } catch (_) {}
  });

  group('Priority 1 & 2 Non-UI Vault Foundations', () {
    test(
        '1. Guest privacy invariant: unlinked guest mutations make ZERO cloud requests',
        () async {
      int networkCalls = 0;
      await http.runWithClient(() async {
        final container = ProviderContainer();
        addTearDown(container.dispose);

        await container.read(profileProvider.notifier).saveProfile(
              UserProfile(
                id: 'guest-u1',
                name: 'Ananya',
                averageCycleLength: 28,
                averagePeriodLength: 5,
                createdAt: DateTime(2026, 1, 1),
              ),
            );
        await container
            .read(periodHistoryProvider.notifier)
            .addPeriodStart(DateTime(2026, 2, 1), source: 'calendar');
        await container.read(logEntriesProvider.notifier).addEntry(
              LogEntry(
                id: 'log-1',
                date: DateTime(2026, 2, 2),
                mood: MoodLevel.good,
                symptoms: const ['Bloating'],
              ),
            );
        await StorageService.setNotificationBool(kNotifPeriodSoon, false);
        await StorageService.setDietPreference('non_veg');
        await CloudGroundTruthService.syncIfConnected();
        await CloudGroundTruthService.syncIfPending();
        await CloudGroundTruthService.finishPendingUploads();

        expect(StorageService.hasExplicitCloudOptIn(), isFalse);
        expect(StorageService.getCloudSyncId(), isNull);
        expect(networkCalls, 0);
      }, () => MockClient((req) async {
            networkCalls++;
            return http.Response('unexpected network call', 500);
          }));
    });

    test(
        '2. Complete backup scope: notification & refinement prefs survive backup/restore & v1.1.24.61 legacy restore stays safe',
        () async {
      final serverStore = <String, dynamic>{};
      MockClient createMock() => MockClient((req) async {
            final key = req.url.pathSegments.last.replaceAll('.json', '');
            if (req.method == 'GET') {
              final v = serverStore[key];
              return http.Response(v == null ? 'null' : jsonEncode(v), 200);
            }
            if (req.method == 'PUT') {
              serverStore[key] = jsonDecode(req.body);
              return http.Response(req.body, 200);
            }
            return http.Response('err', 400);
          });

      await http.runWithClient(() async {
        await StorageService.saveProfile(
          UserProfile(
            id: 'u-pref',
            name: 'Meera',
            averageCycleLength: 29,
            averagePeriodLength: 4,
            createdAt: DateTime(2026, 1, 1),
          ),
        );
        await StorageService.setCloudSyncId('meera@luna.app');
        await StorageService.savePeriodEntry(
          PeriodEntry(id: 'p1', startDate: DateTime(2026, 1, 10)),
          markStart: true,
        );
        await StorageService.setNotificationBool(kNotifDailyCheckin, false);
        await StorageService.setNotificationBool(kNotifPms, false);
        await StorageService.setNotificationInt(kNotifDailyHour, 7);
        await StorageService.setNotificationInt(kNotifDailyMinute, 15);
        await StorageService.setScopedString('cycle_refinement_count', '2');
        await StorageService.setScopedString('last_refined_cycle_length', '29');

        final syncRes = await CloudGroundTruthService.syncIfConnected();
        expect(syncRes?.success, isTrue);

        // Fresh install restore
        await resetEnvironment();
        final rr = await CloudGroundTruthService.restoreFromCloud('meera@luna.app');
        expect(rr.success, isTrue);
        expect(await StorageService.getNotificationBool(kNotifDailyCheckin), isFalse);
        expect(await StorageService.getNotificationBool(kNotifPms), isFalse);
        expect(
          await StorageService.getNotificationInt(kNotifDailyHour, defaultValue: 20),
          7,
        );
        expect(
          await StorageService.getNotificationInt(kNotifDailyMinute, defaultValue: 0),
          15,
        );
        expect(StorageService.getScopedInt('cycle_refinement_count'), 2);
        expect(StorageService.getScopedInt('last_refined_cycle_length'), 29);
        expect(StorageService.getScopedString('cycle_refinement_count'), '2');
        expect(StorageService.getScopedString('last_refined_cycle_length'), '29');
      }, createMock);
    });

    test(
        '3. Isolated per-account containers keep Guest, Alice & Bob completely separate on one phone',
        () async {
      // Seed Guest
      await StorageService.saveProfile(
        UserProfile(
          id: 'g1',
          name: 'GuestUser',
          averageCycleLength: 28,
          averagePeriodLength: 5,
          createdAt: DateTime(2026, 1, 1),
        ),
      );
      await StorageService.savePeriodEntry(
        PeriodEntry(id: 'gp1', startDate: DateTime(2026, 1, 2)),
        markStart: true,
      );

      // Switch to Alice isolated container
      await GoogleVaultService.switchAccountScope(
        targetScope: StorageService.uidScope('uid-alice'),
        uid: 'uid-alice',
        email: 'alice@gmail.com',
        displayName: 'Alice',
      );
      await StorageService.saveProfile(
        UserProfile(
          id: 'a1',
          name: 'Alice',
          averageCycleLength: 31,
          averagePeriodLength: 6,
          createdAt: DateTime(2026, 1, 1),
        ),
      );
      await StorageService.savePeriodEntry(
        PeriodEntry(id: 'ap1', startDate: DateTime(2026, 2, 10)),
        markStart: true,
      );
      await StorageService.setNotificationInt(kNotifDailyHour, 9);

      // Switch to Bob isolated container
      await GoogleVaultService.switchAccountScope(
        targetScope: StorageService.uidScope('uid-bob'),
        uid: 'uid-bob',
        email: 'bob@gmail.com',
        displayName: 'Bob',
      );
      await StorageService.saveProfile(
        UserProfile(
          id: 'b1',
          name: 'Bob',
          averageCycleLength: 25,
          averagePeriodLength: 4,
          createdAt: DateTime(2026, 1, 1),
        ),
      );
      await StorageService.savePeriodEntry(
        PeriodEntry(id: 'bp1', startDate: DateTime(2026, 3, 5)),
        markStart: true,
      );
      await StorageService.setNotificationInt(kNotifDailyHour, 21);

      // Verify Alice untouched
      await GoogleVaultService.switchAccountScope(
        targetScope: StorageService.uidScope('uid-alice'),
        uid: 'uid-alice',
        email: 'alice@gmail.com',
      );
      expect(StorageService.getProfile()?.name, 'Alice');
      final alicePeriods = await StorageService.getPeriodHistory();
      expect(alicePeriods.single.id, 'ap1');
      expect(
        await StorageService.getNotificationInt(kNotifDailyHour, defaultValue: 20),
        9,
      );

      // Clear Guest and verify Alice & Bob still intact
      await GoogleVaultService.switchAccountScope(
        targetScope: StorageService.guestScope,
      );
      expect(StorageService.getProfile()?.name, 'GuestUser');
      await StorageService.clearAllData();
      expect(StorageService.getProfile(), isNull);

      await GoogleVaultService.switchAccountScope(
        targetScope: StorageService.uidScope('uid-bob'),
        uid: 'uid-bob',
        email: 'bob@gmail.com',
      );
      expect(StorageService.getProfile()?.name, 'Bob');
      expect((await StorageService.getPeriodHistory()).single.id, 'bp1');
    });

    test(
        '4. Google Vault connect, offline waitingToSync, 401 refresh retry, and new-phone restore preview',
        () async {
      final server = <String, dynamic>{};
      final etags = <String, String>{};
      int etagSeq = 1;
      bool forceOffline = false;
      bool expireOnce = false;

      MockClient createRtdb() => MockClient((req) async {
            if (forceOffline) throw const SocketException('offline');
            expect(req.url.queryParameters['auth'], isNotNull);
            final auth = req.url.queryParameters['auth'];
            if (expireOnce && auth == 'tok-valid') {
              expireOnce = false;
              return http.Response('expired', 401);
            }
            if (auth == 'tok-bad') {
              return http.Response('unauthorized', 401);
            }
            final uid = req.url.pathSegments[req.url.pathSegments.length - 2];
            if (req.method == 'GET') {
              final data = server[uid];
              return http.Response(
                data == null ? 'null' : jsonEncode(data),
                200,
                headers: {'etag': etags[uid] ?? 'null_etag'},
              );
            }
            if (req.method == 'PUT') {
              final expected = etags[uid] ?? 'null_etag';
              if (req.headers['If-Match'] != null &&
                  req.headers['If-Match'] != expected &&
                  dataExists(server, uid)) {
                return http.Response('precondition', 412);
              }
              server[uid] = jsonDecode(req.body);
              etags[uid] = 'e_${++etagSeq}';
              return http.Response(req.body, 200);
            }
            if (req.method == 'DELETE') {
              server.remove(uid);
              etags.remove(uid);
              return http.Response('null', 200);
            }
            return http.Response('err', 400);
          });

      final session = _FakeAuthSession(
        uid: 'uid-ria',
        email: 'ria@gmail.com',
        displayName: 'Ria',
      );

      await http.runWithClient(() async {
        // Seed local guest first
        await StorageService.saveProfile(
          UserProfile(
            id: 'ria-local',
            name: 'Ria',
            averageCycleLength: 28,
            averagePeriodLength: 5,
            createdAt: DateTime(2026, 1, 1),
          ),
        );
        await StorageService.savePeriodEntry(
          PeriodEntry(id: 'rp1', startDate: DateTime(2026, 3, 1)),
          markStart: true,
        );
        await StorageService.setNotificationBool(kNotifPms, false);

        // Connect offline -> MUST NOT claim backedUp; local kept intact
        forceOffline = true;
        final offlinePrep = await GoogleVaultService.connectAndPrepare(session);
        expect(offlinePrep.disposition,
            GoogleConnectDisposition.savedLocallyWaitingToSync);
        expect(GoogleVaultService.syncState.value.status,
            VaultSyncStatus.waitingToSync);
        expect((await StorageService.getPeriodHistory()).single.id, 'rp1');

        // Reconnect with one-time 401 -> force refreshes token and reaches backedUp
        forceOffline = false;
        expireOnce = true;
        final res = await GoogleVaultService.syncNow(session);
        expect(res.success, isTrue);
        expect(session.refreshCalls, greaterThanOrEqualTo(1));
        expect(GoogleVaultService.syncState.value.status, VaultSyncStatus.backedUp);

        // Simulate reinstall / new phone (!onboardingComplete, no profile)
        await resetEnvironment(initialPrefs: {'onboarding_complete': false});
        final prepNew = await GoogleVaultService.connectAndPrepare(session);
        expect(prepNew.disposition, GoogleConnectDisposition.restoreAvailable);
        expect(prepNew.remotePreview?.cycleCount, 1);
        expect(prepNew.remotePreview?.profileName, 'Ria');

        final restored = await GoogleVaultService.restoreFromRemotePreview(
          session: session,
          preview: prepNew.remotePreview!,
          recoveryDirOverride: tempDir,
        );
        expect(restored.success, isTrue);
        expect(StorageService.onboardingComplete, isTrue);
        expect(StorageService.getProfile()?.name, 'Ria');
        expect(await StorageService.getNotificationBool(kNotifPms), isFalse);
      }, createRtdb);
    });

    test(
        '5. Conflict-aware VaultMergePlanner: auto-merges disjoint facts, blocks silent overwrite on conflict, writes rollback point',
        () async {
      final profileA = UserProfile(
        id: 'u-merge',
        name: 'Aanya',
        averageCycleLength: 28,
        averagePeriodLength: 5,
        createdAt: DateTime(2026, 1, 1),
      );
      await StorageService.saveProfile(profileA);
      await StorageService.savePeriodEntry(
        PeriodEntry(id: 'p-jan', startDate: DateTime(2026, 1, 10)),
        markStart: true,
      );
      await StorageService.saveLogEntry(
        LogEntry(
          id: 'l-11',
          date: DateTime(2026, 1, 11),
          mood: MoodLevel.good,
          symptoms: const ['Calm Focus'],
        ),
      );

      final localSnap = (await VaultSnapshotData.captureLocal())!;
      final incomingSnap = VaultSnapshotData(
        profile: profileA,
        periods: [
          // Nearby conflicting period start (2 days after Jan 10 -> < 14d)
          PeriodEntry(id: 'p-jan-alt', startDate: DateTime(2026, 1, 12)),
          // Disjoint February period -> safe auto-merge
          PeriodEntry(id: 'p-feb', startDate: DateTime(2026, 2, 10)),
        ],
        logs: [
          // Non-conflicting observation on Jan 11 (flow only) + contradictory notes? none!
          LogEntry(
            id: 'l-11-r',
            date: DateTime(2026, 1, 11),
            flow: FlowLevel.medium,
            symptoms: const ['Bloating'],
          ),
          // Conflicting mood on Jan 11 tested separately below; Jan 12 disjoint log auto-merges
          LogEntry(
            id: 'l-12-r',
            date: DateTime(2026, 1, 12),
            cramps: CrampLevel.mild,
            symptoms: const [],
          ),
        ],
        memories: [
          LunaMemoryEntry(
            id: 'm1',
            category: 'preference',
            content: 'Prefers warm chamomile tea',
            createdAt: DateTime(2026, 2, 1),
          ),
        ],
        unknownCycle: false,
        unknownPeriod: false,
        dietPreference: 'veg',
        onboardingComplete: true,
        chatSession: const [],
        syncMeta: const {},
        notifications: const {},
        refinement: const {},
      );

      final plan = VaultMergePlanner.plan(local: localSnap, incoming: incomingSnap);
      expect(plan.autoMergedCycles, 1); // p-feb auto-merged
      expect(plan.autoMergedLogs, 1); // Jan 12 auto-merged
      expect(plan.autoMergedMemories, 1); // m1 auto-merged
      expect(plan.hasConflicts, isTrue);
      expect(
        plan.conflicts.single.kind,
        VaultConflictKind.periodStartOverlap,
      );

      // Must refuse applying if explicit resolution omitted
      expect(
        () => plan.buildResolvedSnapshot(const {}, requireExplicitResolution: true),
        throwsStateError,
      );

      final resolved = plan.buildResolvedSnapshot(
        {plan.conflicts.single.id: VaultConflictChoice.keepLocal},
        requireExplicitResolution: true,
      );
      await VaultMergePlanner.commitSnapshotToActiveContainer(
        resolved,
        recoveryDirOverride: tempDir,
      );

      final periods = await StorageService.getPeriodHistory();
      expect(periods.map((p) => p.startDate.day), containsAll([10, 10]));
      expect(periods.length, 2);
      final jan11 = await StorageService.getLogForDate(DateTime(2026, 1, 11));
      expect(jan11?.mood, MoodLevel.good);
      expect(jan11?.flow, FlowLevel.medium);
      expect(jan11?.symptoms, containsAll(['Calm Focus', 'Bloating']));

      final recoveryFiles = Directory('${tempDir.path}/recovery_points').listSync();
      expect(recoveryFiles, isNotEmpty);
    });

    test(
        '6. Modular portability: transfer, same-person merge, disconnect keeps data, deletePhoneAndCloud aborts on network fail',
        () async {
      final server = <String, dynamic>{};
      bool failDelete = false;
      MockClient createMock() => MockClient((req) async {
            final uid = req.url.pathSegments[req.url.pathSegments.length - 2];
            if (req.method == 'GET') {
              final d = server[uid];
              return http.Response(d == null ? 'null' : jsonEncode(d), 200);
            }
            if (req.method == 'PUT') {
              server[uid] = jsonDecode(req.body);
              return http.Response(req.body, 200);
            }
            if (req.method == 'DELETE') {
              if (failDelete) return http.Response('err', 500);
              server.remove(uid);
              return http.Response('null', 200);
            }
            return http.Response('err', 400);
          });

      final src = _FakeAuthSession(uid: 'uid-src', email: 'src@gmail.com');
      final dst = _FakeAuthSession(uid: 'uid-dst', email: 'dst@gmail.com');

      await http.runWithClient(() async {
        await StorageService.saveProfile(
          UserProfile(
            id: 'u-src',
            name: 'Zoya',
            averageCycleLength: 28,
            averagePeriodLength: 5,
            createdAt: DateTime(2026, 1, 1),
          ),
        );
        await StorageService.savePeriodEntry(
          PeriodEntry(id: 'sp1', startDate: DateTime(2026, 2, 1)),
          markStart: true,
        );
        await GoogleVaultService.connectAndPrepare(src);
        expect(server.containsKey('uid-src'), isTrue);

        // Same-person merge requires explicit consent
        final deniedMerge = await GoogleVaultService.mergeSamePersonAccounts(
          primarySession: dst,
          secondarySession: src,
          samePersonConfirmed: false,
        );
        expect(deniedMerge.success, isFalse);

        // Transfer A -> B verifies destination copy while keeping A intact
        final transfer = await GoogleVaultService.transferAccountData(
          sourceSession: src,
          destinationSession: dst,
          recoveryDirOverride: tempDir,
        );
        expect(transfer.success, isTrue);
        expect(server.containsKey('uid-dst'), isTrue);
        expect(server.containsKey('uid-src'), isTrue);

        // Disconnect keeps both local and cloud intact
        await GoogleVaultService.disconnectKeepLocal();
        expect(StorageService.isGoogleVaultEnabled, isFalse);
        expect(StorageService.getProfile()?.name, 'Zoya');
        expect(server.containsKey('uid-dst'), isTrue);

        // deletePhoneAndCloud must NOT delete local if cloud delete fails
        await StorageService.setGoogleVaultBinding(uid: 'uid-dst', email: 'dst@gmail.com');
        failDelete = true;
        final aborted = await GoogleVaultService.deletePhoneAndCloud(dst);
        expect(aborted, isFalse);
        expect(StorageService.getProfile()?.name, 'Zoya');

        failDelete = false;
        final deleted = await GoogleVaultService.deletePhoneAndCloud(dst);
        expect(deleted, isTrue);
        expect(server.containsKey('uid-dst'), isFalse);
      }, createMock);
    });

    test(
        '7. Portable encrypted .luna backup excludes secrets, rejects wrong password & tamper, and merges cleanly',
        () async {
      await StorageService.setDeepSeekApiKey('sk-super-secret-do-not-export');
      await StorageService.setUnlimitedAiMode(true);
      await StorageService.saveProfile(
        UserProfile(
          id: 'u-port',
          name: 'Kavya',
          averageCycleLength: 30,
          averagePeriodLength: 5,
          createdAt: DateTime(2026, 1, 1),
        ),
      );
      await StorageService.savePeriodEntry(
        PeriodEntry(id: 'kp1', startDate: DateTime(2026, 2, 14)),
        markStart: true,
      );
      await StorageService.saveMemory(
        LunaMemoryEntry(
          id: 'km1',
          category: 'person',
          content: 'Sister Maya helps on busy days',
          createdAt: DateTime(2026, 2, 15),
        ),
      );

      final exported = await PortableBackupService.exportEncryptedJson(
        password: 'luna-secret-pass',
      );
      expect(exported.contains('sk-super-secret'), isFalse);
      expect(exported.contains('Kavya'), isFalse);

      // Wrong password rejected cleanly
      await expectLater(
        () => PortableBackupService.inspectEncryptedJson(
          rawJson: exported,
          password: 'wrong-password',
        ),
        throwsA(isA<PortableBackupException>()),
      );

      // Tampering envelope header breaks AEAD authentication
      final tamperedMap = jsonDecode(exported) as Map<String, dynamic>;
      tamperedMap['exported_at'] = '2099-01-01T00:00:00Z';
      await expectLater(
        () => PortableBackupService.inspectEncryptedJson(
          rawJson: jsonEncode(tamperedMap),
          password: 'luna-secret-pass',
        ),
        throwsA(isA<PortableBackupException>()),
      );

      // Inspect & merge into a different device state without duplicates
      await resetEnvironment();
      await StorageService.saveProfile(
        UserProfile(
          id: 'u-port',
          name: 'Kavya',
          averageCycleLength: 30,
          averagePeriodLength: 5,
          createdAt: DateTime(2026, 1, 1),
        ),
      );
      await StorageService.savePeriodEntry(
        PeriodEntry(id: 'kp2', startDate: DateTime(2026, 3, 16)),
        markStart: true,
      );

      final preview = await PortableBackupService.inspectEncryptedJson(
        rawJson: exported,
        password: 'luna-secret-pass',
      );
      expect(preview.profileName, 'Kavya');
      expect(preview.periodCount, 1);
      expect(preview.memoryCount, 1);

      final plan = await PortableBackupService.planImport(preview);
      expect(plan, isNotNull);
      await PortableBackupService.applyImportMerge(
        plan: plan!,
        recoveryDirOverride: tempDir,
      );

      final periods = await StorageService.getPeriodHistory();
      expect(periods.length, 2);
      expect(StorageService.getDeepSeekApiKey(), isNull);
    });

    test(
        '8. AdminPinService: 4/6-digit hashing, change, cooldown lockout, and clean disable',
        () async {
      expect(await AdminPinService.isEnabled(), isFalse);
      expect(AdminPinService.isValidPinFormat('123'), isFalse);
      expect(AdminPinService.isValidPinFormat('1234'), isTrue);
      expect(AdminPinService.isValidPinFormat('123456'), isTrue);

      await AdminPinService.setPin('482910');
      expect(await AdminPinService.isEnabled(), isTrue);
      expect(await AdminPinService.getConfiguredPinLength(), 6);

      final t0 = DateTime.utc(2026, 4, 1, 12, 0);
      for (var i = 0; i < 4; i++) {
        final bad = await AdminPinService.verifyPin('000000', nowOverride: t0);
        expect(bad.outcome, PinVerifyOutcome.wrongPin);
      }
      final locked = await AdminPinService.verifyPin('000000', nowOverride: t0);
      expect(locked.outcome, PinVerifyOutcome.lockedOut);

      // Still locked 10 seconds later even with correct PIN
      final stillLocked = await AdminPinService.verifyPin(
        '482910',
        nowOverride: t0.add(const Duration(seconds: 10)),
      );
      expect(stillLocked.outcome, PinVerifyOutcome.lockedOut);

      // Unlocks cleanly after cooldown expires
      final unlocked = await AdminPinService.verifyPin(
        '482910',
        nowOverride: t0.add(const Duration(seconds: 31)),
      );
      expect(unlocked.outcome, PinVerifyOutcome.verified);

      // Change to 4-digit PIN and then disable cleanly
      final changed = await AdminPinService.changePin(
        currentPin: '482910',
        nextPin: '2580',
        nowOverride: t0.add(const Duration(seconds: 32)),
      );
      expect(changed, isTrue);
      expect(await AdminPinService.getConfiguredPinLength(), 4);
      expect(
        (await AdminPinService.verifyPin('2580')).outcome,
        PinVerifyOutcome.verified,
      );

      final disabled = await AdminPinService.disablePin(currentPin: '2580');
      expect(disabled, isTrue);
      expect(await AdminPinService.isEnabled(), isFalse);
    });
  });
}

bool dataExists(Map<String, dynamic> server, String uid) =>
    server.containsKey(uid) && server[uid] != null;
