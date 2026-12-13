import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:luna_app/core/models/log_entry.dart';
import 'package:luna_app/core/models/luna_memory_entry.dart';
import 'package:luna_app/core/models/user_profile.dart';
import 'package:luna_app/core/services/cloud_ground_truth_service.dart';
import 'package:luna_app/core/services/google_vault_service.dart';
import 'package:luna_app/core/services/storage_service.dart';
import 'package:luna_app/core/services/vault_merge_planner.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _TestVaultSession implements VaultAuthSession {
  @override
  final String uid;
  @override
  final String? email;
  @override
  final String? displayName = null;

  const _TestVaultSession({
    required this.uid,
    this.email,
  });

  @override
  Future<String?> getIdToken({bool forceRefresh = false}) async => 'tok-$uid';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDir;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({'onboarding_complete': true});
    tempDir = await Directory.systemTemp.createTemp('luna_vault_reg_');
    await databaseFactory.setDatabasesPath(tempDir.path);
    CloudGroundTruthService.resetQueueForTest();
    GoogleVaultService.resetForTest();
    await StorageService.init();
  });

  tearDown(() async {
    GoogleVaultService.resetForTest();
    CloudGroundTruthService.resetQueueForTest();
    await StorageService.closeForTest();
    try {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    } catch (_) {}
  });

  test('A1: Account A in-flight sync cannot overwrite Account B after switch', () async {
    const sessA = _TestVaultSession(uid: 'uid-a', email: 'a@example.com');
    const sessB = _TestVaultSession(uid: 'uid-b', email: 'b@example.com');

    // Seed A
    await StorageService.switchAccountScope(
      StorageService.uidScope(sessA.uid),
      uid: sessA.uid,
      email: sessA.email,
      displayName: 'Alpha',
    );
    await StorageService.setGoogleVaultBinding(
      uid: sessA.uid,
      email: sessA.email,
      displayName: 'Alpha',
    );
    await StorageService.saveProfile(
      UserProfile(
        id: 'prof-a',
        name: 'Alpha',
        averageCycleLength: 28,
        averagePeriodLength: 5,
        createdAt: DateTime(2025, 1, 1),
      ),
    );
    await StorageService.saveLogEntry(
      LogEntry(
        id: 'log-a1',
        date: DateTime(2026, 12, 10),
        symptoms: const ['Fatigue'],
      ),
    );

    // Seed B
    await StorageService.switchAccountScope(
      StorageService.uidScope(sessB.uid),
      uid: sessB.uid,
      email: sessB.email,
      displayName: 'Beta',
    );
    await StorageService.setGoogleVaultBinding(
      uid: sessB.uid,
      email: sessB.email,
      displayName: 'Beta',
    );
    await StorageService.saveProfile(
      UserProfile(
        id: 'prof-b',
        name: 'Beta',
        averageCycleLength: 31,
        averagePeriodLength: 4,
        createdAt: DateTime(2025, 2, 1),
      ),
    );
    await StorageService.saveLogEntry(
      LogEntry(
        id: 'log-b1',
        date: DateTime(2026, 12, 11),
        symptoms: const ['Bloating'],
      ),
    );

    // Switch back to A and start sync with paused GET
    await GoogleVaultService.switchAccountScope(
      targetScope: StorageService.uidScope(sessA.uid),
      uid: sessA.uid,
      email: sessA.email,
      displayName: 'Alpha',
    );
    await StorageService.setGoogleVaultBinding(
      uid: sessA.uid,
      email: sessA.email,
      displayName: 'Alpha',
    );

    final remoteA = VaultSnapshotData(
      profile: UserProfile(
        id: 'prof-a',
        name: 'Alpha',
        averageCycleLength: 28,
        averagePeriodLength: 5,
        createdAt: DateTime(2025, 1, 1),
      ),
      periods: const [],
      logs: [
        LogEntry(
          id: 'log-a-remote',
          date: DateTime(2026, 12, 9),
          symptoms: const ['Headache'],
        ),
      ],
      memories: const [],
      unknownCycle: false,
      unknownPeriod: false,
      dietPreference: 'veg',
      onboardingComplete: true,
      chatSession: const [],
      syncMeta: const {},
      notifications: const {},
      refinement: const {},
    ).toVaultPayload(
      accountKey: sessA.uid,
      displayId: sessA.email!,
      timestampUtc: DateTime.utc(2026, 12, 10),
    );

    final getStarted = Completer<void>();
    final releaseGet = Completer<void>();

    await http.runWithClient(() async {
      final syncFuture = GoogleVaultService.syncNow(sessA);
      await getStarted.future;

      // Switch to B while A's GET is in flight
      final switchFuture = GoogleVaultService.switchAccountScope(
        targetScope: StorageService.uidScope(sessB.uid),
        uid: sessB.uid,
        email: sessB.email,
        displayName: 'Beta',
      );
      releaseGet.complete();

      final syncRes = await syncFuture;
      await switchFuture;

      expect(syncRes.success, isFalse);
      expect(StorageService.activeScope, StorageService.uidScope(sessB.uid));
      expect(StorageService.getProfile()?.name, 'Beta');
      final bLogs = await StorageService.getLogEntries(limit: 50);
      expect(bLogs.map((l) => l.id), ['log-b1']);
    }, () => MockClient((req) async {
      if (req.method == 'GET') {
        if (!getStarted.isCompleted) getStarted.complete();
        await releaseGet.future;
        return http.Response(jsonEncode(remoteA), 200, headers: {'etag': 'e1'});
      }
      return http.Response('{"ok":true}', 200);
    }));
  });

  test('A2: Local edit during sync GET is never lost or silently marked backed up', () async {
    const sess = _TestVaultSession(uid: 'uid-a2', email: 'a2@example.com');
    await StorageService.switchAccountScope(
      StorageService.uidScope(sess.uid),
      uid: sess.uid,
      email: sess.email,
      displayName: 'A2',
    );
    await StorageService.setGoogleVaultBinding(
      uid: sess.uid,
      email: sess.email,
      displayName: 'A2',
    );
    await StorageService.saveProfile(
      UserProfile(
        id: 'prof-a2',
        name: 'A2',
        averageCycleLength: 28,
        averagePeriodLength: 5,
        createdAt: DateTime(2025, 1, 1),
      ),
    );
    await StorageService.saveLogEntry(
      LogEntry(
        id: 'log-1',
        date: DateTime(2026, 12, 10),
        symptoms: const ['Fatigue'],
      ),
    );

    final olderRemote = VaultSnapshotData(
      profile: StorageService.getProfile()!,
      periods: const [],
      logs: [
        LogEntry(
          id: 'log-remote-old',
          date: DateTime(2026, 12, 8),
          symptoms: const ['Cramps'],
        ),
      ],
      memories: const [],
      unknownCycle: false,
      unknownPeriod: false,
      dietPreference: 'veg',
      onboardingComplete: true,
      chatSession: const [],
      syncMeta: const {},
      notifications: const {},
      refinement: const {},
    ).toVaultPayload(
      accountKey: sess.uid,
      displayId: sess.email!,
      timestampUtc: DateTime.utc(2026, 12, 9),
    );

    final firstGet = Completer<void>();
    final releaseGet = Completer<void>();
    var getCount = 0;
    Map<String, dynamic>? lastUploaded;

    await http.runWithClient(() async {
      final syncFuture = GoogleVaultService.syncNow(sess);
      await firstGet.future;

      // Save a new headache log while GET is paused
      await StorageService.saveLogEntry(
        LogEntry(
          id: 'log-new-headache',
          date: DateTime(2026, 12, 12),
          symptoms: const ['Headache'],
        ),
      );
      releaseGet.complete();

      final res = await syncFuture;
      expect(res.success, isTrue);
      final localLogs = await StorageService.getLogEntries(limit: 50);
      expect(localLogs.any((l) => l.id == 'log-new-headache'), isTrue);
      expect(localLogs.any((l) => l.id == 'log-remote-old'), isTrue);
      final uploadedLogs = ((lastUploaded!['absolute_ground_truth'] as Map)['log_entries'] as List);
      expect(uploadedLogs.any((e) => (e as Map)['id'] == 'log-new-headache'), isTrue);
    }, () => MockClient((req) async {
      if (req.method == 'GET') {
        getCount++;
        if (getCount == 1) {
          firstGet.complete();
          await releaseGet.future;
        }
        return http.Response(jsonEncode(olderRemote), 200, headers: {'etag': 'e1'});
      }
      if (req.method == 'PUT') {
        lastUploaded = jsonDecode(req.body) as Map<String, dynamic>;
        return http.Response(jsonEncode(lastUploaded), 200);
      }
      return http.Response('null', 404);
    }));
  });

  test('A3: Deleted log and memory stay deleted after syncing against older backup', () async {
    const sess = _TestVaultSession(uid: 'uid-a3', email: 'a3@example.com');
    await StorageService.switchAccountScope(
      StorageService.uidScope(sess.uid),
      uid: sess.uid,
      email: sess.email,
      displayName: 'A3',
    );
    await StorageService.setGoogleVaultBinding(
      uid: sess.uid,
      email: sess.email,
      displayName: 'A3',
    );
    await StorageService.saveProfile(
      UserProfile(
        id: 'prof-a3',
        name: 'A3',
        averageCycleLength: 28,
        averagePeriodLength: 5,
        createdAt: DateTime(2025, 1, 1),
      ),
    );
    final log = LogEntry(
      id: 'log-del',
      date: DateTime(2026, 12, 10),
      symptoms: const ['Headache'],
    );
    final mem = LunaMemoryEntry(
      id: 'mem-del',
      category: 'preference',
      content: 'Likes ginger tea',
      createdAt: DateTime.utc(2026, 12, 10),
    );
    await StorageService.saveLogEntry(log);
    await StorageService.saveMemory(mem);

    Map<String, dynamic>? remoteDoc;
    await http.runWithClient(() async {
      final initial = await GoogleVaultService.syncNow(sess);
      expect(initial.success, isTrue);

      // Delete both locally after backup
      await StorageService.deleteLogEntry(log.id);
      await StorageService.deleteMemory(mem.id);

      final afterDel = await GoogleVaultService.syncNow(sess);
      expect(afterDel.success, isTrue);

      final localLogs = await StorageService.getLogEntries(limit: 50);
      final localMems = await StorageService.getMemories();
      expect(localLogs, isEmpty);
      expect(localMems, isEmpty);

      final remoteLogs = ((remoteDoc!['absolute_ground_truth'] as Map)['log_entries'] as List);
      final remoteMems = ((remoteDoc!['full_companion_snapshot'] as Map)['memories'] as List);
      expect(remoteLogs, isEmpty);
      expect(remoteMems, isEmpty);
    }, () => MockClient((req) async {
      if (req.method == 'GET') {
        if (remoteDoc == null) return http.Response('null', 404);
        return http.Response(jsonEncode(remoteDoc), 200, headers: {'etag': 'e1'});
      }
      if (req.method == 'PUT') {
        remoteDoc = jsonDecode(req.body) as Map<String, dynamic>;
        return http.Response(jsonEncode(remoteDoc), 200);
      }
      return http.Response('null', 404);
    }));
  });

  test('A4: Conflict in syncNow does not overwrite remote multi-day history', () async {
    const sess = _TestVaultSession(uid: 'uid-a4', email: 'a4@example.com');
    await StorageService.switchAccountScope(
      StorageService.uidScope(sess.uid),
      uid: sess.uid,
      email: sess.email,
      displayName: 'A4',
    );
    await StorageService.setGoogleVaultBinding(
      uid: sess.uid,
      email: sess.email,
      displayName: 'A4',
    );
    await StorageService.saveProfile(
      UserProfile(
        id: 'prof-a4',
        name: 'A4',
        averageCycleLength: 28,
        averagePeriodLength: 5,
        createdAt: DateTime(2025, 1, 1),
      ),
    );
    await StorageService.saveLogEntry(
      LogEntry(
        id: 'l-day1',
        date: DateTime(2026, 12, 10),
        energyLevel: 2,
        symptoms: const [],
      ),
    );

    final remoteTwoRow = VaultSnapshotData(
      profile: StorageService.getProfile()!,
      periods: const [],
      logs: [
        LogEntry(
          id: 'r-day1',
          date: DateTime(2026, 12, 10),
          energyLevel: 5,
          symptoms: const [],
        ),
        LogEntry(
          id: 'r-day2',
          date: DateTime(2026, 12, 11),
          energyLevel: 4,
          symptoms: const ['Bloating'],
        ),
      ],
      memories: const [],
      unknownCycle: false,
      unknownPeriod: false,
      dietPreference: 'veg',
      onboardingComplete: true,
      chatSession: const [],
      syncMeta: const {},
      notifications: const {},
      refinement: const {},
    ).toVaultPayload(
      accountKey: sess.uid,
      displayId: sess.email!,
      timestampUtc: DateTime.utc(2026, 12, 11),
    );

    var putCalls = 0;
    await http.runWithClient(() async {
      final res = await GoogleVaultService.syncNow(sess);
      expect(res.success, isFalse);
      expect(res.conflictsDetected, greaterThan(0));
      expect(putCalls, 0);
      expect(GoogleVaultService.syncState.value.status, VaultSyncStatus.needsAttention);
      expect(GoogleVaultService.pendingConflictPlan, isNotNull);
    }, () => MockClient((req) async {
      if (req.method == 'GET') {
        return http.Response(jsonEncode(remoteTwoRow), 200, headers: {'etag': 'e1'});
      }
      if (req.method == 'PUT') {
        putCalls++;
        return http.Response('{}', 200);
      }
      return http.Response('null', 404);
    }));
  });

  test('A5: Remote-only chat turn and Science tile are preserved on sync and detected as substantive', () async {
    const sess = _TestVaultSession(uid: 'uid-a5', email: 'a5@example.com');
    await StorageService.switchAccountScope(
      StorageService.uidScope(sess.uid),
      uid: sess.uid,
      email: sess.email,
      displayName: 'A5',
    );
    await StorageService.setGoogleVaultBinding(
      uid: sess.uid,
      email: sess.email,
      displayName: 'A5',
    );
    await StorageService.saveProfile(
      UserProfile(
        id: 'prof-a5',
        name: 'A5',
        averageCycleLength: 28,
        averagePeriodLength: 5,
        createdAt: DateTime(2025, 1, 1),
      ),
    );

    final remoteChatOnly = VaultSnapshotData(
      profile: StorageService.getProfile()!,
      periods: const [],
      logs: const [],
      memories: const [],
      unknownCycle: false,
      unknownPeriod: false,
      dietPreference: 'veg',
      onboardingComplete: true,
      chatSession: [
        {
          'id': 'u1',
          'text': 'Why am I tired today?',
          'isUser': true,
          'timestamp': '2026-12-10T10:00:00.000Z',
          'dayKey': '2026-12-10',
        },
        {
          'id': 'a1',
          'text': 'Rest helps during late luteal days.',
          'isUser': false,
          'timestamp': '2026-12-10T10:00:02.000Z',
          'dayKey': '2026-12-10',
        },
      ],
      customScienceTiles: const [
        {
          'id': 'sci-1',
          'question': 'Progesterone and sleep',
          'summary': 'Progesterone can raise core temp.',
        }
      ],
      syncMeta: const {},
      notifications: const {},
      refinement: const {},
    );
    expect(remoteChatOnly.hasSubstantiveData, isTrue);

    final remotePayload = remoteChatOnly.toVaultPayload(
      accountKey: sess.uid,
      displayId: sess.email!,
      timestampUtc: DateTime.utc(2026, 12, 10),
    );
    Map<String, dynamic>? uploaded;

    await http.runWithClient(() async {
      final res = await GoogleVaultService.syncNow(sess);
      expect(res.success, isTrue);
      expect(res.mergedRemoteChanges, isTrue);
      expect(StorageService.getLastChatSession().length, 2);
      expect(StorageService.getCustomScienceTiles().length, 1);
      final uploadedChat = ((uploaded!['full_companion_snapshot'] as Map)['chat_session'] as List);
      expect(uploadedChat.length, 2);
    }, () => MockClient((req) async {
      if (req.method == 'GET') {
        return http.Response(jsonEncode(remotePayload), 200, headers: {'etag': 'e1'});
      }
      if (req.method == 'PUT') {
        uploaded = jsonDecode(req.body) as Map<String, dynamic>;
        return http.Response(jsonEncode(uploaded), 200);
      }
      return http.Response('null', 404);
    }));
  });
}
