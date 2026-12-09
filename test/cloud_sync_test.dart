import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:luna_app/core/models/log_entry.dart';
import 'package:luna_app/core/models/luna_memory_entry.dart';
import 'package:luna_app/core/models/period_entry.dart';
import 'package:luna_app/core/models/user_profile.dart';
import 'package:luna_app/core/services/cloud_ground_truth_service.dart';
import 'package:luna_app/core/services/cycle_engine.dart';
import 'package:luna_app/core/services/storage_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDir;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  Future<void> resetLocalDb({
    String syncId = 'user@luna.app',
    String name = 'Aanya',
    int cycleLen = 28,
    int periodLen = 5,
  }) async {
    await StorageService.closeForTest();
    try {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    } catch (_) {}
    tempDir = await Directory.systemTemp.createTemp('luna-sync-');
    await databaseFactory.setDatabasesPath(tempDir.path);
    SharedPreferences.setMockInitialValues({
      'onboarding_complete': true,
      'cycle_length_unknown': false,
      'period_length_unknown': false,
      'cloud_sync_id': syncId,
    });
    CloudGroundTruthService.resetQueueForTest();
    await StorageService.init();
    await StorageService.saveProfile(
      UserProfile(
        id: 'u1',
        name: name,
        averageCycleLength: cycleLen,
        averagePeriodLength: periodLen,
        createdAt: DateTime(2025, 1, 1),
      ),
    );
  }

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('luna-sync-init-');
    await resetLocalDb();
  });

  tearDown(() async {
    CloudGroundTruthService.resetQueueForTest();
    await StorageService.closeForTest();
    try {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    } catch (_) {}
  });

  group('Pass 4 Multi-Device Sync, Conflict Resolution & Recovery', () {
    test('Scenario A: Two devices make offline disjoint & overlapping log/memory edits and merge losslessly', () async {
      final serverStore = <String, dynamic>{};

      MockClient createMockCloud() => MockClient((req) async {
            final key = req.url.pathSegments.last.replaceAll('.json', '');
            if (req.method == 'GET') {
              final v = serverStore[key];
              return http.Response(v == null ? 'null' : jsonEncode(v), 200);
            }
            if (req.method == 'PUT') {
              serverStore[key] = jsonDecode(req.body);
              return http.Response(req.body, 200);
            }
            if (req.method == 'DELETE') {
              serverStore.remove(key);
              return http.Response('null', 200);
            }
            return http.Response('unsupported', 400);
          });

      await http.runWithClient(() async {
        // 1. Seed shared baseline on Device A and upload
        await StorageService.savePeriodEntry(
          PeriodEntry(id: 'p_oct', startDate: DateTime(2025, 10, 8)),
          markStart: true,
        );
        final initSync = await CloudGroundTruthService.syncAll();
        expect(initSync.success, isTrue);

        // 2. Capture Device A's synced DB snapshot, switch to Device B
        final deviceASnapshot = jsonDecode(jsonEncode(serverStore['user_at_luna_app'])) as Map<String, dynamic>;

        // Device B adds Nov 11 mood=good + Bloating + memory B, then syncs to cloud
        await StorageService.saveLogEntry(
          LogEntry(
            id: 'log-b-11',
            date: DateTime(2025, 11, 11),
            mood: MoodLevel.good,
            symptoms: const ['Bloating'],
          ),
        );
        await StorageService.saveMemory(
          LunaMemoryEntry(
            id: 'mem_b',
            category: 'preference',
            content: 'Device B loves ginger tea',
            createdAt: DateTime(2025, 11, 11, 9),
          ),
        );
        final syncB = await CloudGroundTruthService.syncAll();
        expect(syncB.success, isTrue);

        // 3. Roll back local DB to Device A's offline snapshot (before Device B's push)
        await resetLocalDb();
        await CloudGroundTruthService.restoreSnapshot(deviceASnapshot, 'user@luna.app');

        // Wait slightly on monotonic clock via nextSyncTimestamp: Device A offline adds Nov 10 + additive Fatigue/energy on Nov 11 + memory A
        await StorageService.saveLogEntry(
          LogEntry(
            id: 'log-a-10',
            date: DateTime(2025, 11, 10),
            cramps: CrampLevel.moderate,
            symptoms: const ['Headache'],
          ),
        );
        await StorageService.saveLogEntry(
          LogEntry(
            id: 'log-a-11',
            date: DateTime(2025, 11, 11),
            energyLevel: 3,
            symptoms: const ['Fatigue'],
          ),
        );
        await StorageService.saveMemory(
          LunaMemoryEntry(
            id: 'mem_a',
            category: 'life_context',
            content: 'Device A started yoga',
            createdAt: DateTime(2025, 11, 10, 8),
          ),
        );

        // 4. Device A syncs online -> MUST merge Device B + Device A without losing either
        final mergeSyncA = await CloudGroundTruthService.syncAll();
        expect(mergeSyncA.success, isTrue);
        expect(mergeSyncA.mergedRemoteChanges, isTrue);

        final nov10 = await StorageService.getLogForDate(DateTime(2025, 11, 10));
        expect(nov10?.cramps, CrampLevel.moderate);
        expect(nov10?.symptoms, contains('Headache'));

        final nov11 = await StorageService.getLogForDate(DateTime(2025, 11, 11));
        expect(nov11?.mood, MoodLevel.good);
        expect(nov11?.energyLevel, 3);
        expect(nov11?.symptoms, containsAll(['Bloating', 'Fatigue']));

        final mems = await StorageService.getMemories(includeMeta: false);
        expect(mems.map((m) => m.id), containsAll(['mem_a', 'mem_b']));
      }, createMockCloud);
    });

    test('Scenario B: Stale offline device cannot overwrite newer period start correction on cloud', () async {
      final serverStore = <String, dynamic>{};

      MockClient createMockCloud() => MockClient((req) async {
            final key = req.url.pathSegments.last.replaceAll('.json', '');
            if (req.method == 'GET') {
              final v = serverStore[key];
              return http.Response(v == null ? 'null' : jsonEncode(v), 200);
            }
            if (req.method == 'PUT') {
              serverStore[key] = jsonDecode(req.body);
              return http.Response(req.body, 200);
            }
            return http.Response('unsupported', 400);
          });

      await http.runWithClient(() async {
        // Both devices start with period p_nov5 on Nov 5
        await StorageService.savePeriodEntry(
          PeriodEntry(id: 'p_nov5', startDate: DateTime(2025, 11, 5)),
          markStart: true,
        );
        await CloudGroundTruthService.syncAll();
        final staleSnapshotB = jsonDecode(jsonEncode(serverStore['user_at_luna_app'])) as Map<String, dynamic>;

        // Device A corrects Nov 5 -> Nov 6 at newer timestamp and syncs
        await StorageService.savePeriodEntry(
          PeriodEntry(id: 'p_nov5', startDate: DateTime(2025, 11, 6)),
          markStart: true,
          previousStart: DateTime(2025, 11, 5),
        );
        // Ensure A's revision timestamp is explicitly newer than B's upcoming Wed mood
        final metaA = StorageService.getSyncMeta();
        final futureIso = DateTime.now().toUtc().add(const Duration(minutes: 5)).toIso8601String();
        (metaA['period_revs'] as Map)['p_nov5'] = futureIso;
        (metaA['period_revs'] as Map)['day:2025-11-06'] = futureIso;
        (metaA['period_tombstones'] as Map)['day:2025-11-05'] = futureIso;
        await StorageService.saveSyncMeta(metaA);
        await CloudGroundTruthService.syncAll();

        // Device B restores stale DB (still holding Nov 5 at T_old), adds Wed mood, and syncs
        await resetLocalDb();
        await CloudGroundTruthService.restoreSnapshot(staleSnapshotB, 'user@luna.app');
        await StorageService.saveLogEntry(
          LogEntry(
            id: 'log-b-wed',
            date: DateTime(2025, 11, 12),
            mood: MoodLevel.decent,
            symptoms: const [],
          ),
        );
        final resB = await CloudGroundTruthService.syncAll();
        expect(resB.success, isTrue);
        expect(resB.conflictsDetected, greaterThanOrEqualTo(1));

        // Both cloud & Device B converge on Nov 6 (never reverted to Nov 5!) AND keep Wed mood
        final periodsB = await StorageService.getPeriodHistory();
        expect(periodsB.length, 1);
        expect(periodsB.first.startDate.calendarDaysDifference(DateTime(2025, 11, 6)), 0);
        expect((await StorageService.getLogForDate(DateTime(2025, 11, 12)))?.mood, MoodLevel.decent);
      }, createMockCloud);
    });

    test('Scenario C: Intentional delete tombstone prevents offline device from resurrecting deleted items', () async {
      final serverStore = <String, dynamic>{};

      MockClient createMockCloud() => MockClient((req) async {
            final key = req.url.pathSegments.last.replaceAll('.json', '');
            if (req.method == 'GET') {
              final v = serverStore[key];
              return http.Response(v == null ? 'null' : jsonEncode(v), 200);
            }
            if (req.method == 'PUT') {
              serverStore[key] = jsonDecode(req.body);
              return http.Response(req.body, 200);
            }
            return http.Response('unsupported', 400);
          });

      await http.runWithClient(() async {
        await StorageService.savePeriodEntry(
          PeriodEntry(id: 'p_keep', startDate: DateTime(2025, 10, 8)),
          markStart: true,
        );
        await StorageService.savePeriodEntry(
          PeriodEntry(id: 'p_del', startDate: DateTime(2025, 9, 10)),
          markStart: true,
        );
        await StorageService.saveLogEntry(
          LogEntry(
            id: 'log_del',
            date: DateTime(2025, 9, 12),
            mood: MoodLevel.low,
            symptoms: const [],
          ),
        );
        await StorageService.saveMemory(
          LunaMemoryEntry(
            id: 'mem_del',
            category: 'person',
            content: 'Ex Rahul',
            createdAt: DateTime(2025, 9, 12),
          ),
        );
        await CloudGroundTruthService.syncAll();
        final staleB = jsonDecode(jsonEncode(serverStore['user_at_luna_app'])) as Map<String, dynamic>;

        // Device A intentionally deletes p_del, log_del, mem_del
        await StorageService.deletePeriodEntry('p_del');
        await StorageService.deleteLogEntry('log_del');
        await StorageService.deleteMemory('mem_del');
        await CloudGroundTruthService.syncAll();

        // Offline Device B (still holding deleted items) logs unrelated today symptom & syncs
        await resetLocalDb();
        await CloudGroundTruthService.restoreSnapshot(staleB, 'user@luna.app');
        await StorageService.saveLogEntry(
          LogEntry(
            id: 'log_new',
            date: DateTime(2025, 11, 14),
            mood: MoodLevel.good,
            symptoms: const [],
          ),
        );
        final resB = await CloudGroundTruthService.syncAll();
        expect(resB.success, isTrue);

        // Deleted items stay deleted; p_keep & log_new stay intact
        final h = await StorageService.getPeriodHistory();
        expect(h.length, 1);
        expect(h.first.id, 'p_keep');
        expect(await StorageService.getLogForDate(DateTime(2025, 9, 12)), isNull);
        expect(await StorageService.getLogForDate(DateTime(2025, 11, 14)), isNotNull);
        final mems = await StorageService.getMemories(includeMeta: false);
        expect(mems.any((m) => m.id == 'mem_del'), isFalse);
      }, createMockCloud);
    });

    test('Scenario D & E: Malformed, expired-rule (401/403), 500, and incomplete restores preserve local state', () async {
      await StorageService.savePeriodEntry(
        PeriodEntry(id: 'local-1', startDate: DateTime(2025, 11, 5)),
        markStart: true,
      );
      await StorageService.saveLogEntry(
        LogEntry(
          id: 'local-log',
          date: DateTime(2025, 11, 6),
          cramps: CrampLevel.mild,
          symptoms: const ['Headache'],
        ),
      );
      await StorageService.saveMemory(
        LunaMemoryEntry(
          id: 'local-mem',
          category: 'preference',
          content: 'Prefers warm ginger tea',
          createdAt: DateTime(2025, 11, 6),
        ),
      );

      // Test corrupt restoreSnapshot inputs directly
      final invalidPayloads = <Map<String, dynamic>>[
        {'schema_version': 4, 'account_key': 'user_at_luna_app'},
        {'schema_version': 5, 'account_key': 'other_user'},
        {
          'schema_version': 5,
          'account_key': 'user_at_luna_app',
          'absolute_ground_truth': {'audit_trail': []},
          'full_companion_snapshot': {},
        },
        {
          'schema_version': 5,
          'account_key': 'user_at_luna_app',
          'absolute_ground_truth': {
            'period_history': [],
            'log_entries': [],
            'baseline': {'is_cycle_length_unknown': false, 'is_period_length_unknown': false},
            'audit_trail': [
              {'periods_count': 2, 'logs_count': 0, 'memories_count': 0, 'chat_count': 0}
            ],
          },
          'full_companion_snapshot': {
            'profile': {'id': 'u1', 'name': 'Test', 'averageCycleLength': 28, 'averagePeriodLength': 5},
            'settings': {'diet_preference': 'none', 'onboarding_complete': true},
            'memories': [],
            'chat_session': [],
          },
        },
        {
          'schema_version': 5,
          'account_key': 'user_at_luna_app',
          'absolute_ground_truth': {
            'period_history': [
              {'id': 'bad', 'startDate': '2025-11-10', 'endDate': '2025-11-05'}
            ],
            'log_entries': [],
            'baseline': {'is_cycle_length_unknown': false, 'is_period_length_unknown': false},
            'audit_trail': [
              {'periods_count': 1, 'logs_count': 0, 'memories_count': 0, 'chat_count': 0}
            ],
          },
          'full_companion_snapshot': {
            'profile': {'id': 'u1', 'name': 'Test', 'averageCycleLength': 28, 'averagePeriodLength': 5},
            'settings': {'diet_preference': 'none', 'onboarding_complete': true},
            'memories': [],
            'chat_session': [],
          },
        },
      ];

      for (final p in invalidPayloads) {
        final r = await CloudGroundTruthService.restoreSnapshot(p, 'user@luna.app');
        expect(r.success, isFalse);
      }

      // Test expired Firebase RTDB rules (401) & malformed JSON over HTTP on restore & sync
      for (final res in [
        http.Response('{"error":"Permission denied"}', 401),
        http.Response('Permission denied', 403),
        http.Response('{broken-json', 200),
        http.Response('null', 200),
      ]) {
        await http.runWithClient(() async {
          final rr = await CloudGroundTruthService.restoreFromCloud('user@luna.app');
          expect(rr.success, isFalse);
        }, () => MockClient((_) async => res));
      }

      await http.runWithClient(() async {
        final sr = await CloudGroundTruthService.syncAll();
        expect(sr.success, isFalse);
        expect(StorageService.hasPendingCloudSync(), isTrue);
      }, () => MockClient((_) async => http.Response('{"error":"Permission denied"}', 401)));

      // Verify 100% of local data stayed untouched
      expect((await StorageService.getPeriodHistory()).single.id, 'local-1');
      expect((await StorageService.getLogForDate(DateTime(2025, 11, 6)))?.cramps, CrampLevel.mild);
      expect((await StorageService.getMemories(includeMeta: false)).single.id, 'local-mem');
    });

    test('Scenario F: Offline dirty queue flushes automatically on reconnect & respects legacy snapshots', () async {
      final serverStore = <String, dynamic>{};

      await StorageService.savePeriodEntry(
        PeriodEntry(id: 'offline-p', startDate: DateTime(2025, 11, 2)),
        markStart: true,
      );
      expect(StorageService.hasPendingCloudSync(), isTrue);

      // While offline (503), syncIfPending keeps dirty flag intact
      await http.runWithClient(() async {
        final res = await CloudGroundTruthService.syncIfPending();
        expect(res?.success, isFalse);
        expect(StorageService.hasPendingCloudSync(), isTrue);
      }, () => MockClient((_) async => http.Response('offline', 503)));

      // Once connectivity resumes, syncIfPending uploads & clears dirty flag
      await http.runWithClient(() async {
        final res = await CloudGroundTruthService.syncIfPending();
        expect(res?.success, isTrue);
        expect(StorageService.hasPendingCloudSync(), isFalse);

        // Second check without mutations is a no-op returning null
        final idle = await CloudGroundTruthService.syncIfPending();
        expect(idle, isNull);
      }, () => MockClient((req) async {
            final key = req.url.pathSegments.last.replaceAll('.json', '');
            if (req.method == 'GET') {
              final v = serverStore[key];
              return http.Response(v == null ? 'null' : jsonEncode(v), 200);
            }
            if (req.method == 'PUT') {
              serverStore[key] = jsonDecode(req.body);
              return http.Response(req.body, 200);
            }
            return http.Response('bad', 400);
          }));

      // Verify a legacy pre-Pass-4 cloud vault (without `sync_meta`) still merges safely
      final legacyRemote = jsonDecode(jsonEncode(serverStore['user_at_luna_app'])) as Map<String, dynamic>;
      legacyRemote.remove('sync_meta');
      serverStore['user_at_luna_app'] = legacyRemote;

      await StorageService.saveLogEntry(
        LogEntry(
          id: 'post-leg-log',
          date: DateTime(2025, 11, 14),
          mood: MoodLevel.good,
          symptoms: const [],
        ),
      );
      await http.runWithClient(() async {
        final legRes = await CloudGroundTruthService.syncAll();
        expect(legRes.success, isTrue);
        expect((await StorageService.getPeriodHistory()).any((p) => p.id == 'offline-p'), isTrue);
      }, () => MockClient((req) async {
            final key = req.url.pathSegments.last.replaceAll('.json', '');
            if (req.method == 'GET') {
              final v = serverStore[key];
              return http.Response(v == null ? 'null' : jsonEncode(v), 200);
            }
            if (req.method == 'PUT') {
              serverStore[key] = jsonDecode(req.body);
              return http.Response(req.body, 200);
            }
            return http.Response('bad', 400);
          }));
    });
  });
}
