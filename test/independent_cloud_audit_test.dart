import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:luna_app/core/constants/phase_constants.dart';
import 'package:luna_app/core/models/log_entry.dart';
import 'package:luna_app/core/models/luna_memory_entry.dart';
import 'package:luna_app/core/models/period_entry.dart';
import 'package:luna_app/core/models/user_profile.dart';
import 'package:luna_app/core/services/admin_auth_service.dart';
import 'package:luna_app/core/services/cloud_ground_truth_service.dart';
import 'package:luna_app/core/services/cycle_engine.dart';
import 'package:luna_app/core/services/storage_service.dart';
import 'package:luna_app/features/settings/version_manager_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void _installOfflineFontsStub() {
  const fontFiles = <String>[
    'google_fonts/CormorantGaramond-Light.ttf',
    'google_fonts/CormorantGaramond-Regular.ttf',
    'google_fonts/CormorantGaramond-Medium.ttf',
    'google_fonts/CormorantGaramond-SemiBold.ttf',
    'google_fonts/CormorantGaramond-Bold.ttf',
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
    final key = utf8.decode(message.buffer.asUint8List(
      message.offsetInBytes,
      message.lengthInBytes,
    ));
    if (key == 'AssetManifest.bin') return encodedManifest;
    if (key.startsWith('google_fonts/')) return stubFontBytes;
    return null;
  });
}

String _httpDateUtc(DateTime dt) {
  final u = dt.toUtc();
  const weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  const months = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];
  final wd = weekdays[u.weekday - 1];
  final d = u.day.toString().padLeft(2, '0');
  final mo = months[u.month - 1];
  final h = u.hour.toString().padLeft(2, '0');
  final mi = u.minute.toString().padLeft(2, '0');
  final s = u.second.toString().padLeft(2, '0');
  return '$wd, $d $mo ${u.year} $h:$mi:$s GMT';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDir;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    GoogleFonts.config.allowRuntimeFetching = false;
    _installOfflineFontsStub();
  });

  Future<void> resetLocalDb({
    String syncId = 'audit@luna.app',
    String name = 'Tara',
    int cycleLen = 28,
    int periodLen = 5,
    bool createProfile = true,
  }) async {
    await StorageService.closeForTest();
    try {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    } catch (_) {}
    tempDir = await Directory.systemTemp.createTemp('luna-cloud-audit-');
    await databaseFactory.setDatabasesPath(tempDir.path);
    SharedPreferences.setMockInitialValues({
      'onboarding_complete': true,
      'cycle_length_unknown': false,
      'period_length_unknown': false,
      'cloud_sync_id': syncId,
    });
    CloudGroundTruthService.resetQueueForTest();
    await StorageService.init();
    if (createProfile) {
      await StorageService.saveProfile(
        UserProfile(
          id: 'u-audit',
          name: name,
          averageCycleLength: cycleLen,
          averagePeriodLength: periodLen,
          createdAt: DateTime(2025, 1, 1),
        ),
      );
    }
  }

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('luna-cloud-audit-init-');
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

  group('Independent Cloud Data Safety & Concurrency Audit', () {
    test(
        '1. Simultaneous two-device PUT race: ETag / If-Match 412 CAS prevents Device B from clobbering Device A edits & tombstones',
        () async {
      final serverStore = <String, dynamic>{};
      int etagCounter = 1;
      String currentEtag = 'null_etag';
      final requestTrace = <String>[];
      Map<String, dynamic>? deviceAPayloadToInjectOnRace;
      bool raceTriggered = false;

      MockClient createRtdbEtagServer() => MockClient((req) async {
            final key = req.url.pathSegments.last.replaceAll('.json', '');
            if (req.method == 'GET') {
              expect(req.headers['X-Firebase-ETag'], 'true');
              final v = serverStore[key];
              requestTrace.add('GET:$currentEtag');
              return http.Response(
                v == null ? 'null' : jsonEncode(v),
                200,
                headers: {'etag': currentEtag},
              );
            }
            if (req.method == 'PUT') {
              final ifMatch = req.headers['If-Match'];
              // Simulate Device A's concurrent PUT landing between Device B's GET(E1) and PUT(If-Match: E1)
              if (!raceTriggered && deviceAPayloadToInjectOnRace != null) {
                raceTriggered = true;
                serverStore[key] = deviceAPayloadToInjectOnRace;
                currentEtag = 'etag_${++etagCounter}';
              }
              requestTrace.add('PUT:$ifMatch->server=$currentEtag');
              if (ifMatch != currentEtag) {
                return http.Response(
                  '{"error":"ETag mismatch"}',
                  412,
                  headers: {'etag': currentEtag},
                );
              }
              serverStore[key] = jsonDecode(req.body);
              currentEtag = 'etag_${++etagCounter}';
              return http.Response(
                req.body,
                200,
                headers: {'etag': currentEtag},
              );
            }
            return http.Response('unsupported', 400);
          });

      await http.runWithClient(() async {
        // Seed shared baseline (p_oct + log_to_del) -> server ETag becomes etag_2
        await StorageService.savePeriodEntry(
          PeriodEntry(id: 'p_oct', startDate: DateTime(2025, 10, 8)),
          markStart: true,
        );
        await StorageService.saveLogEntry(
          LogEntry(
            id: 'log_to_del',
            date: DateTime(2025, 10, 12),
            mood: MoodLevel.meh,
            symptoms: const ['Bloating'],
          ),
        );
        final seedRes = await CloudGroundTruthService.syncAll();
        expect(seedRes.success, isTrue);
        final sharedE1Snapshot =
            jsonDecode(jsonEncode(serverStore['audit_at_luna_app']))
                as Map<String, dynamic>;
        final sharedE1Etag = currentEtag;

        // Prepare Device A's concurrent write from E1 (adds p_nov + mem_a + deletes log_to_del)
        await StorageService.savePeriodEntry(
          PeriodEntry(id: 'p_nov', startDate: DateTime(2025, 11, 5)),
          markStart: true,
        );
        await StorageService.saveMemory(
          LunaMemoryEntry(
            id: 'mem_a',
            category: 'preference',
            content: 'Device A chamomile tea',
            createdAt: DateTime(2025, 11, 5, 10),
          ),
        );
        await StorageService.deleteLogEntry('log_to_del');
        final syncA = await CloudGroundTruthService.syncAll();
        expect(syncA.success, isTrue);
        deviceAPayloadToInjectOnRace =
            jsonDecode(jsonEncode(serverStore['audit_at_luna_app']))
                as Map<String, dynamic>;

        // Roll server back to E1 so Device B starts by fetching the exact same E1 revision
        serverStore['audit_at_luna_app'] = sharedE1Snapshot;
        currentEtag = sharedE1Etag;
        requestTrace.clear();

        // Device B restores E1 locally, makes offline edits (log_b + mem_b), then races with Device A's PUT
        await resetLocalDb();
        await CloudGroundTruthService.restoreSnapshot(
            sharedE1Snapshot, 'audit@luna.app');
        await StorageService.saveLogEntry(
          LogEntry(
            id: 'log_b',
            date: DateTime(2025, 11, 6),
            mood: MoodLevel.good,
            symptoms: const ['Headache'],
          ),
        );
        await StorageService.saveMemory(
          LunaMemoryEntry(
            id: 'mem_b',
            category: 'life_context',
            content: 'Device B morning walk',
            createdAt: DateTime(2025, 11, 6, 8),
          ),
        );

        final syncB = await CloudGroundTruthService.syncAll();
        expect(syncB.success, isTrue);
        expect(syncB.mergedRemoteChanges, isTrue);

        // Verify wire-level CAS sequence: GET(E1) -> PUT(If-Match E1, 412!) -> GET(E2) -> PUT(If-Match E2, 200!)
        expect(requestTrace.length, 4);
        expect(requestTrace[0], startsWith('GET:$sharedE1Etag'));
        expect(requestTrace[1], startsWith('PUT:$sharedE1Etag->server='));
        expect(requestTrace[2], startsWith('GET:'));
        expect(requestTrace[3], endsWith('->server=${requestTrace[2].split(':')[1]}'));

        // Both Device A and Device B data survived, and Device A's deletion of log_to_del stayed deleted!
        final periods = await StorageService.getPeriodHistory();
        expect(periods.map((p) => p.id), containsAll(['p_oct', 'p_nov']));
        expect(await StorageService.getLogForDate(DateTime(2025, 10, 12)), isNull);
        final nov6 = await StorageService.getLogForDate(DateTime(2025, 11, 6));
        expect(nov6?.mood, MoodLevel.good);
        expect(nov6?.symptoms, contains('Headache'));
        final mems = await StorageService.getMemories(includeMeta: false);
        expect(mems.map((m) => m.id), containsAll(['mem_a', 'mem_b']));
      }, createRtdbEtagServer);
    });

    test(
        '2. Persistent 412 ETag contention exhausts bounded retries cleanly without data loss or false clean state',
        () async {
      await StorageService.savePeriodEntry(
        PeriodEntry(id: 'p_local', startDate: DateTime(2025, 11, 1)),
        markStart: true,
      );
      int putCalls = 0;

      await http.runWithClient(() async {
        final res = await CloudGroundTruthService.syncAll();
        expect(res.success, isFalse);
        expect(putCalls, 4);
        expect(StorageService.hasPendingCloudSync(), isTrue);
        expect((await StorageService.getPeriodHistory()).single.id, 'p_local');
      }, () => MockClient((req) async {
            if (req.method == 'GET') {
              return http.Response('null', 200, headers: {'etag': 'etag_live'});
            }
            if (req.method == 'PUT') {
              putCalls++;
              return http.Response('{"error":"conflict"}', 412,
                  headers: {'etag': 'etag_newer_$putCalls'});
            }
            return http.Response('bad', 400);
          }));
    });

    test(
        '3. In-flight local edit during async PUT is never overwritten by stale replaceSnapshotRows',
        () async {
      final serverStore = <String, dynamic>{};
      int putCount = 0;
      bool injectedDuringPut = false;

      await http.runWithClient(() async {
        // Seed remote vault with Device B's period so mergedRemoteChanges will be true for Device A
        await StorageService.savePeriodEntry(
          PeriodEntry(id: 'p_remote', startDate: DateTime(2025, 10, 1)),
          markStart: true,
        );
        final seedB = await CloudGroundTruthService.syncAll();
        expect(seedB.success, isTrue);

        // Reset local Device A with its own log_a
        await resetLocalDb();
        await StorageService.saveLogEntry(
          LogEntry(
            id: 'log_a',
            date: DateTime(2025, 11, 2),
            mood: MoodLevel.decent,
            symptoms: const ['Fatigue'],
          ),
        );

        final res = await CloudGroundTruthService.syncAll();
        expect(res.success, isTrue);
        // 1 PUT from seedB + 1 PUT from Device A's initial upload + 1 re-sync PUT after detecting in-flight local edit
        expect(putCount, 3);
        // Both remote period, initial local log_a, AND in-flight local log_inflight must exist!
        expect((await StorageService.getPeriodHistory()).single.id, 'p_remote');
        expect((await StorageService.getLogForDate(DateTime(2025, 11, 2)))?.mood,
            MoodLevel.decent);
        expect((await StorageService.getLogForDate(DateTime(2025, 11, 3)))?.cramps,
            CrampLevel.severe);
        final cloudLogs = ((serverStore['audit_at_luna_app']
                ['absolute_ground_truth'] as Map)['log_entries'] as List)
            .map((e) => LogEntry.fromMap(Map<String, dynamic>.from(e as Map)))
            .toList();
        expect(cloudLogs.any((l) => l.cramps == CrampLevel.severe), isTrue);
        expect(StorageService.hasPendingCloudSync(), isFalse);
      }, () => MockClient((req) async {
            final key = req.url.pathSegments.last.replaceAll('.json', '');
            if (req.method == 'GET') {
              final v = serverStore[key];
              return http.Response(v == null ? 'null' : jsonEncode(v), 200);
            }
            if (req.method == 'PUT') {
              putCount++;
              serverStore[key] = jsonDecode(req.body);
              // On Device A's first PUT, simulate user editing locally while PUT is awaiting network
              if (putCount == 2 && !injectedDuringPut) {
                injectedDuringPut = true;
                await StorageService.saveLogEntry(
                  LogEntry(
                    id: 'log_inflight',
                    date: DateTime(2025, 11, 3),
                    cramps: CrampLevel.severe,
                    symptoms: const ['Cramps'],
                  ),
                );
              }
              return http.Response(req.body, 200);
            }
            return http.Response('bad', 400);
          }));
    });

    test(
        '4. Clock skew: accurate/slow device editing & deleting items synced from a +3h fast clock wins causally',
        () async {
      final serverStore = <String, dynamic>{};

      await http.runWithClient(() async {
        // Device A has clock +3 hours ahead of UTC and uploads p1, log1, mem1
        final futureClock = DateTime.now().toUtc().add(const Duration(hours: 3));
        await StorageService.savePeriodEntry(
          PeriodEntry(id: 'p_skew', startDate: DateTime(2025, 11, 1)),
          markStart: true,
        );
        await StorageService.saveLogEntry(
          LogEntry(
            id: 'log_skew',
            date: DateTime(2025, 11, 2),
            mood: MoodLevel.low,
            symptoms: const ['Nausea'],
          ),
        );
        await StorageService.saveMemory(
          LunaMemoryEntry(
            id: 'mem_skew_del',
            category: 'person',
            content: 'Old acquaintance',
            createdAt: DateTime(2025, 11, 1),
          ),
        );
        final skewedIso = futureClock.toIso8601String();
        final metaA = StorageService.getSyncMeta();
        (metaA['period_revs'] as Map)['p_skew'] = skewedIso;
        (metaA['period_revs'] as Map)['day:2025-11-01'] = skewedIso;
        (metaA['log_revs'] as Map)['2025-11-02'] = skewedIso;
        (metaA['memory_revs'] as Map)['mem_skew_del'] = skewedIso;
        metaA['profile_updated_at'] = skewedIso;
        await StorageService.saveSyncMeta(metaA);
        await CloudGroundTruthService.syncAll();

        // Device B restores from cloud (so Base reflects Device A's +3h watermark),
        // then edits p_skew endDate, corrects Nov 2 mood -> thriving, and deletes mem_skew_del
        // using wall-clock timestamps 3 hours EARLIER than Device A's skewed timestamps!
        await resetLocalDb();
        await CloudGroundTruthService.restoreFromCloud('audit@luna.app');
        await StorageService.savePeriodEntry(
          PeriodEntry(
            id: 'p_skew',
            startDate: DateTime(2025, 11, 1),
            endDate: DateTime(2025, 11, 5),
            isUserSpecifiedDuration: true,
          ),
        );
        await StorageService.saveLogEntry(
          LogEntry(
            id: 'log_skew',
            date: DateTime(2025, 11, 2),
            mood: MoodLevel.thriving,
            symptoms: const ['Nausea'],
          ),
        );
        await StorageService.deleteMemory('mem_skew_del');

        final syncB = await CloudGroundTruthService.syncAll();
        expect(syncB.success, isTrue);

        // Device B's post-sync edits and deletion MUST win despite Device A's +3h clock skew!
        final p = (await StorageService.getPeriodHistory()).single;
        expect(p.endDate?.toCalendarDate(), DateTime(2025, 11, 5));
        expect(p.bleedDurationDays, 5);
        expect((await StorageService.getLogForDate(DateTime(2025, 11, 2)))?.mood,
            MoodLevel.thriving);
        expect(await StorageService.getMemories(includeMeta: false), isEmpty);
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

    test(
        '5. HTTP Date header normalizes un-synced +4h fast device clock so accurate device edit wins',
        () async {
      final serverStore = <String, dynamic>{};
      final realServerUtc = DateTime.now().toUtc();

      await http.runWithClient(() async {
        // Device A has never synced before and its clock is +4h ahead of server Date
        final fastDeviceUtc = realServerUtc.add(const Duration(hours: 4));
        CloudGroundTruthService.nowOverride = () => fastDeviceUtc;
        await StorageService.saveLogEntry(
          LogEntry(
            id: 'log_fast',
            date: DateTime(2025, 11, 7),
            mood: MoodLevel.low,
            symptoms: const ['Bloating'],
          ),
        );
        final fastMeta = StorageService.getSyncMeta();
        (fastMeta['log_revs'] as Map)['2025-11-07'] =
            fastDeviceUtc.toIso8601String();
        fastMeta['profile_updated_at'] = fastDeviceUtc.toIso8601String();
        await StorageService.saveSyncMeta(fastMeta);
        expect((await CloudGroundTruthService.syncAll()).success, isTrue);

        // Accurate Device B (1 minute later in real time, NO prior sync with A) edits Nov 7 mood=good
        await resetLocalDb();
        CloudGroundTruthService.nowOverride =
            () => realServerUtc.add(const Duration(minutes: 1));
        await StorageService.saveLogEntry(
          LogEntry(
            id: 'log_acc',
            date: DateTime(2025, 11, 7),
            mood: MoodLevel.good,
            symptoms: const [],
          ),
        );
        final accMeta = StorageService.getSyncMeta();
        (accMeta['log_revs'] as Map)['2025-11-07'] =
            realServerUtc.add(const Duration(minutes: 1)).toIso8601String();
        await StorageService.saveSyncMeta(accMeta);

        final resB = await CloudGroundTruthService.syncAll();
        expect(resB.success, isTrue);
        final merged = await StorageService.getLogForDate(DateTime(2025, 11, 7));
        expect(merged?.mood, MoodLevel.good);
        expect(merged?.symptoms, contains('Bloating'));
      }, () => MockClient((req) async {
            final key = req.url.pathSegments.last.replaceAll('.json', '');
            if (req.method == 'GET') {
              final v = serverStore[key];
              return http.Response(
                v == null ? 'null' : jsonEncode(v),
                200,
                headers: {'date': _httpDateUtc(realServerUtc)},
              );
            }
            if (req.method == 'PUT') {
              serverStore[key] = jsonDecode(req.body);
              return http.Response(req.body, 200);
            }
            return http.Response('bad', 400);
          }));
    });

    test(
        '6. Tombstone vs re-add on same date, bleedDurationDays merge, same-day stop preservation, & field-level log sync',
        () async {
      final serverStore = <String, dynamic>{};

      await http.runWithClient(() async {
        // Part A: Delete Nov 5 -> sync -> Re-add new period on Nov 5 -> sync twice (must never resurrect deletion!)
        await StorageService.savePeriodEntry(
          PeriodEntry(id: 'p_old', startDate: DateTime(2025, 11, 5)),
          markStart: true,
        );
        await CloudGroundTruthService.syncAll();
        await StorageService.deletePeriodEntry('p_old');
        await CloudGroundTruthService.syncAll();

        await StorageService.savePeriodEntry(
          PeriodEntry(id: 'p_readd', startDate: DateTime(2025, 11, 5)),
          markStart: true,
        );
        await CloudGroundTruthService.syncAll();
        // Second sync with synthesized/existing logs and pruned tombstones
        await CloudGroundTruthService.syncAll();
        final periods = await StorageService.getPeriodHistory();
        expect(periods.single.id, 'p_readd');

        // Part B: Remote updates bleedDurationDays (endDate: null) + fills log flow while local has newer log mood
        final remoteVault = jsonDecode(
            jsonEncode(serverStore['audit_at_luna_app'])) as Map<String, dynamic>;
        final remotePeriods = (remoteVault['absolute_ground_truth']
            as Map)['period_history'] as List;
        (remotePeriods.first as Map)['bleed_duration_days'] = 4;
        final futureRev = DateTime.now()
            .toUtc()
            .add(const Duration(minutes: 2))
            .toIso8601String();
        ((remoteVault['sync_meta'] as Map)['period_revs'] as Map)['p_readd'] =
            futureRev;
        ((remoteVault['sync_meta'] as Map)['period_revs']
            as Map)['day:2025-11-05'] = futureRev;
        ((remoteVault['absolute_ground_truth'] as Map)['log_entries'] as List)
            .add(LogEntry(
          id: 'r_flow',
          date: DateTime(2025, 11, 8),
          flow: FlowLevel.medium,
          symptoms: const ['Cramps'],
        ).toMap());
        serverStore['audit_at_luna_app'] = remoteVault;

        // Local has newer Nov 8 log with mood=good & same symptom 'Cramps' (same symptom length!), no flow
        await StorageService.saveLogEntry(
          LogEntry(
            id: 'l_mood',
            date: DateTime(2025, 11, 8),
            mood: MoodLevel.good,
            symptoms: const ['Cramps'],
          ),
        );
        final localMeta = StorageService.getSyncMeta();
        (localMeta['log_revs'] as Map)['2025-11-08'] = DateTime.now()
            .toUtc()
            .add(const Duration(minutes: 3))
            .toIso8601String();
        await StorageService.saveSyncMeta(localMeta);

        final mergeRes = await CloudGroundTruthService.syncAll();
        expect(mergeRes.success, isTrue);
        expect(mergeRes.mergedRemoteChanges, isTrue);
        expect((await StorageService.getPeriodHistory()).single.bleedDurationDays, 4);
        final nov8 = await StorageService.getLogForDate(DateTime(2025, 11, 8));
        expect(nov8?.mood, MoodLevel.good);
        expect(nov8?.flow, FlowLevel.medium);

        // Part C: Two devices independently create different UUIDs on same start date (Nov 20);
        // newer remote has endDate: null while older local has endDate: Nov 24 -> endDate preserved!
        await StorageService.savePeriodEntry(
          PeriodEntry(
            id: 'local_p20',
            startDate: DateTime(2025, 11, 20),
            endDate: DateTime(2025, 11, 24),
            isUserSpecifiedDuration: true,
          ),
          markStart: true,
        );
        final remoteVault2 = jsonDecode(
            jsonEncode(serverStore['audit_at_luna_app'])) as Map<String, dynamic>;
        ((remoteVault2['absolute_ground_truth'] as Map)['period_history']
                as List)
            .add(PeriodEntry(
          id: 'remote_p20',
          startDate: DateTime(2025, 11, 20),
        ).toMap());
        final futureP20 = DateTime.now()
            .toUtc()
            .add(const Duration(minutes: 4))
            .toIso8601String();
        ((remoteVault2['sync_meta'] as Map)['period_revs']
            as Map)['remote_p20'] = futureP20;
        ((remoteVault2['sync_meta'] as Map)['period_revs']
            as Map)['day:2025-11-20'] = futureP20;
        serverStore['audit_at_luna_app'] = remoteVault2;

        final sameDayRes = await CloudGroundTruthService.syncAll();
        expect(sameDayRes.success, isTrue);
        final nov20 = (await StorageService.getPeriodHistory())
            .firstWhere((p) => p.startDate.toCalendarDate() == DateTime(2025, 11, 20));
        expect(nov20.endDate?.toCalendarDate(), DateTime(2025, 11, 24));
        expect(nov20.bleedDurationDays, 5);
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

    test(
        '6b. Partial upload failure (HTTP 500 on PUT) & queued multi-vault syncAll calls preserve dirty state and do not drop userA',
        () async {
      await StorageService.savePeriodEntry(
        PeriodEntry(id: 'p_part', startDate: DateTime(2025, 11, 1)),
        markStart: true,
      );

      await http.runWithClient(() async {
        final failPut = await CloudGroundTruthService.syncAll();
        expect(failPut.success, isFalse);
        expect(StorageService.hasPendingCloudSync(), isTrue);
        expect((await StorageService.getPeriodHistory()).single.id, 'p_part');
      }, () => MockClient((req) async {
            if (req.method == 'GET') return http.Response('null', 200);
            if (req.method == 'PUT') return http.Response('server error', 500);
            return http.Response('bad', 400);
          }));

      final serverStore = <String, dynamic>{};
      await http.runWithClient(() async {
        final results = await Future.wait([
          CloudGroundTruthService.syncAll(), // targets audit@luna.app
          CloudGroundTruthService.syncAll(explicitSyncId: 'backup2@luna.app'),
        ]);
        expect(results[0].success, isTrue);
        expect(results[1].success, isTrue);
        expect(serverStore.containsKey('audit_at_luna_app'), isTrue);
        expect(serverStore.containsKey('backup2_at_luna_app'), isTrue);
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

    test(
        '7. Stale undated restore & 60-message chat cap merge do not overwrite newer cloud edits',
        () async {
      final serverStore = <String, dynamic>{};

      await http.runWithClient(() async {
        // Device A creates 60 chat messages and newer period start Nov 10
        await StorageService.savePeriodEntry(
          PeriodEntry(id: 'p_nov', startDate: DateTime(2025, 11, 10)),
          markStart: true,
        );
        final chatA = List.generate(
          60,
          (i) => {
            'text': 'Msg $i',
            'isUser': i.isEven,
            'time': DateTime.utc(2025, 11, 10, 8, i).toIso8601String(),
          },
        );
        await StorageService.saveLastChatSession(chatA);
        await CloudGroundTruthService.syncAll();

        // Capture a stale snapshot from BEFORE Device A's updates, strip its updated_at!
        final staleNoUpdatedAt =
            jsonDecode(jsonEncode(serverStore['audit_at_luna_app']))
                as Map<String, dynamic>;
        staleNoUpdatedAt.remove('updated_at');
        staleNoUpdatedAt.remove('sync_meta');
        (staleNoUpdatedAt['full_companion_snapshot'] as Map)['snapshot_at'] =
            '2025-10-01T00:00:00.000Z';
        ((staleNoUpdatedAt['absolute_ground_truth'] as Map)['period_history']
            as List)[0]['start_date'] = '2025-11-01T00:00:00.000';

        // Advance cloud on Device A with 2 newer chat messages (length still 60!) and Nov 10
        final chatA2 = [
          ...chatA.sublist(2),
          {
            'text': 'Newest A1',
            'isUser': true,
            'time': DateTime.utc(2025, 11, 10, 10, 1).toIso8601String(),
          },
          {
            'text': 'Newest A2',
            'isUser': false,
            'time': DateTime.utc(2025, 11, 10, 10, 2).toIso8601String(),
          },
        ];
        await StorageService.saveLastChatSession(chatA2);
        await CloudGroundTruthService.syncAll();

        // Device B restores the stale undated snapshot (has 60 older msgs & stale Nov 1), then syncs
        await resetLocalDb();
        final rr = await CloudGroundTruthService.restoreSnapshot(
            staleNoUpdatedAt, 'audit@luna.app');
        expect(rr.success, isTrue);

        final resB = await CloudGroundTruthService.syncAll();
        expect(resB.success, isTrue);
        // Cloud's Nov 10 MUST beat stale undated snapshot's Nov 1!
        expect(
          (await StorageService.getPeriodHistory())
              .single
              .startDate
              .toCalendarDate(),
          DateTime(2025, 11, 10),
        );
        // Cloud's 2 newest chat messages + restored history survive under the 300-msg day-preserving cap!
        final finalChat = StorageService.getLastChatSession();
        expect(finalChat.length, 62);
        expect(finalChat.last['text'], 'Newest A2');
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

    test(
        '8. Interrupted merge during local SQLite write preserves pre-merge local rows & dirty flag and recovers cleanly',
        () async {
      final serverStore = <String, dynamic>{};

      await http.runWithClient(() async {
        // Seed remote with p_remote
        await StorageService.savePeriodEntry(
          PeriodEntry(id: 'p_remote', startDate: DateTime(2025, 10, 1)),
          markStart: true,
        );
        await CloudGroundTruthService.syncAll();

        // Local device has p_local
        await resetLocalDb();
        await StorageService.savePeriodEntry(
          PeriodEntry(id: 'p_local', startDate: DateTime(2025, 11, 1)),
          markStart: true,
        );

        // Inject SQLite failure trigger that aborts replaceSnapshotRows during merge commit
        final dbPath = '${tempDir.path}/luna.db';
        final rawDb = await databaseFactory.openDatabase(dbPath);
        await rawDb.execute(
          "CREATE TRIGGER abort_merge_insert BEFORE INSERT ON log_entries BEGIN SELECT RAISE(ABORT, 'disk_full'); END",
        );

        final failedSync = await CloudGroundTruthService.syncAll();
        expect(failedSync.success, isFalse);
        expect(failedSync.message, contains('local data preserved'));
        expect(StorageService.hasPendingCloudSync(), isTrue);
        expect((await StorageService.getPeriodHistory()).single.id, 'p_local');

        // Clear fault (keep StorageService's shared sqflite connection open) and retry via syncIfPending -> both periods converge!
        await rawDb.execute('DROP TRIGGER abort_merge_insert');

        final recovered = await CloudGroundTruthService.syncIfPending();
        expect(recovered?.success, isTrue);
        expect(StorageService.hasPendingCloudSync(), isFalse);
        expect((await StorageService.getPeriodHistory()).map((p) => p.id),
            containsAll(['p_remote', 'p_local']));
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

    test(
        '9. Legacy v1 DB upgrade & v1.1.24.61 RTDB backup (missing sync_meta, memories_count, chat_count, null arrays) do not vanish',
        () async {
      // Part A: Upgrade a real v1 SQLite database (no period_history, no luna_memories, no sync_meta_v1)
      await StorageService.closeForTest();
      final dbPath = '${tempDir.path}/luna.db';
      await databaseFactory.deleteDatabase(dbPath);
      final v1Db = await databaseFactory.openDatabase(
        dbPath,
        options: OpenDatabaseOptions(
          version: 1,
          onCreate: (db, _) async {
            await db.execute(
              'CREATE TABLE log_entries (id TEXT PRIMARY KEY, date TEXT NOT NULL, mood INTEGER, energyLevel INTEGER, flow INTEGER, cramps INTEGER, symptoms TEXT, notes TEXT, periodStarted INTEGER DEFAULT 0)',
            );
          },
        ),
      );
      await v1Db.insert('log_entries', {
        'id': 'v1_start',
        'date': DateTime(2026, 5, 1).toIso8601String(),
        'symptoms': '🧠 Brain Fog,Cramps',
        'periodStarted': 1,
      });
      await v1Db.close();

      SharedPreferences.setMockInitialValues({
        'onboarding_complete': true,
        'cloud_sync_id': 'legacy@luna.app',
        'last_cloud_sync_time': DateTime.utc(2026, 4, 15).toIso8601String(),
        'user_profile': jsonEncode(
          UserProfile(
            id: 'legacy_u1',
            name: 'Meera',
            averageCycleLength: 31,
            averagePeriodLength: 6,
            createdAt: DateTime(2025, 1, 1),
          ).toMap(),
        ),
      });
      await StorageService.init();

      final migratedPeriods = await StorageService.getPeriodHistory();
      expect(migratedPeriods.length, 1);
      expect(migratedPeriods.single.startDate.toCalendarDate(),
          DateTime(2026, 5, 1));

      // Now sync against an OLDER 2025 remote backup (cycleLen=28, period in 2025).
      // Upgraded user's 2026 period & 31-day baseline MUST NOT be overwritten by 1970 epoch fallback!
      final olderRemote2025 = {
        'account_key': 'legacy_at_luna_app',
        'display_id': 'legacy@luna.app',
        'updated_at': '2025-12-01T10:00:00.000Z',
        'schema_version': 5,
        'absolute_ground_truth': {
          'period_history': [
            PeriodEntry(id: 'p_2025', startDate: DateTime(2025, 11, 20)).toMap()
          ],
          'log_entries': [],
          'baseline': {
            'average_cycle_length': 28,
            'average_period_length': 5,
            'is_cycle_length_unknown': false,
            'is_period_length_unknown': false,
            'diet_preference': 'veg',
          },
          'audit_trail': [
            {'timestamp': '2025-12-01T10:00:00.000Z', 'periods_count': 1, 'logs_count': 0}
          ],
        },
        'full_companion_snapshot': {
          'profile': UserProfile(
            id: 'legacy_u1',
            name: 'Meera',
            averageCycleLength: 28,
            averagePeriodLength: 5,
            createdAt: DateTime(2025, 1, 1),
          ).toMap(),
          'settings': {'onboarding_complete': true, 'diet_preference': 'veg'},
        },
      };

      final serverStore = <String, dynamic>{'legacy_at_luna_app': olderRemote2025};
      await http.runWithClient(() async {
        final syncRes = await CloudGroundTruthService.syncAll();
        expect(syncRes.success, isTrue);
        expect(StorageService.getProfile()?.averageCycleLength, 31);
        final allPeriods = await StorageService.getPeriodHistory();
        expect(allPeriods.map((p) => p.startDate.toCalendarDate()),
            containsAll([DateTime(2026, 5, 1), DateTime(2025, 11, 20)]));
      }, () => MockClient((req) async {
            final key = req.url.pathSegments.last.replaceAll('.json', '');
            if (req.method == 'GET') {
              return http.Response(jsonEncode(serverStore[key]), 200);
            }
            if (req.method == 'PUT') {
              serverStore[key] = jsonDecode(req.body);
              return http.Response(req.body, 200);
            }
            return http.Response('bad', 400);
          }));

      // Part B: Restore a real v1.1.24.61 RTDB payload where memories & chat_session were stripped to null
      // and audit_trail has no memories_count/chat_count, EVEN when local already has a memory & chat!
      await StorageService.saveMemory(LunaMemoryEntry(
        id: 'local_mem',
        category: 'preference',
        content: 'Local existing memory',
        createdAt: DateTime(2026, 5, 2),
      ));
      await StorageService.saveLastChatSession([
        {'text': 'Hi', 'isUser': true, 'time': DateTime(2026, 5, 2).toIso8601String()}
      ]);

      final v112461RtdbBackup = {
        'account_key': 'legacy_at_luna_app',
        'display_id': 'legacy@luna.app',
        'updated_at': '2026-03-01T12:00:00.000', // Note: no Z suffix in HEAD!
        'schema_version': 5,
        'absolute_ground_truth': {
          'period_history': [
            PeriodEntry(id: 'p_head', startDate: DateTime(2026, 2, 18)).toMap(),
          ],
          'log_entries': [
            LogEntry(
              id: 'l_head',
              date: DateTime(2026, 2, 18),
              flow: FlowLevel.heavy,
              symptoms: const ['Cramps'],
              periodStarted: true,
            ).toMap(),
          ],
          'baseline': {
            'average_cycle_length': 29,
            'average_period_length': 5,
            'is_cycle_length_unknown': false,
            'is_period_length_unknown': false,
          },
          'audit_trail': [
            {
              'timestamp': '2026-03-01T12:00:00.000',
              'event': 'cloud_sync',
              'periods_count': 1,
              'logs_count': 1,
            }
          ],
        },
        'full_companion_snapshot': {
          'profile': UserProfile(
            id: 'legacy_u1',
            name: 'Meera',
            averageCycleLength: 29,
            averagePeriodLength: 5,
            lastPeriodStart: null, // Verify anchor aligns to restored period!
            createdAt: DateTime(2025, 1, 1),
          ).toMap(),
          'settings': {'onboarding_complete': true},
        },
      };

      final restoreRes = await CloudGroundTruthService.restoreSnapshot(
          v112461RtdbBackup, 'legacy@luna.app');
      expect(restoreRes.success, isTrue, reason: restoreRes.message);
      expect(restoreRes.cyclesRestored, 1);
      expect(restoreRes.logsRestored, 1);
      expect(restoreRes.memoriesRestored, 0);
      expect(StorageService.getProfile()?.lastPeriodStart?.toCalendarDate(),
          DateTime(2026, 2, 18));
      expect((await StorageService.getPeriodHistory()).single.id, 'p_head');
      expect(
        (await CloudGroundTruthService.restoreFromCloud('   ')).success,
        isFalse,
      );
    });
  });

  group('VersionManagerScreen Safety, Parsing & Admin Operations Audit', () {
    testWidgets(
        'VersionManagerScreen tolerates malformed Firebase nodes, sorts semver (v1.2 > v1.1.28), renders without overflow at 360x740, and validates admin edits',
        (tester) async {
      await tester.binding.setSurfaceSize(const Size(360, 740));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final versionsDb = <String, dynamic>{
        'v1': {
          'version': 'v1.1.24',
          'description': 'Older build',
          'url': 'https://example.com/luna-1.1.24.apk',
          'date': '2026-01-10T10:00:00Z',
        },
        'corrupt_null': null,
        'corrupt_str': 'stray-string',
        'v2': {
          'version': 'v1.2',
          'description': 'Latest minor release',
          'url': 'https://example.com/luna-1.2.apk',
          'date': '2026-03-01T10:00:00Z',
        },
        'v3': {
          'version': 'v1.1.28-long-release-tag-arm64-v8a-build',
          'description': 'Long tag build',
          'url': 'https://example.com/luna-1.1.28.apk',
          'date': '2026-02-01T10:00:00Z',
        },
      };

      final mockClient = MockClient((req) async {
        final path = req.url.path;
        if (path == '/versions' && req.method == 'GET') {
          final list = <Map<String, dynamic>>[
            for (final entry in versionsDb.entries)
              if (entry.value is Map)
                {
                  ...(entry.value as Map<String, dynamic>),
                  'id': entry.key,
                },
          ];
          return http.Response(jsonEncode({'versions': list}), 200);
        }
        if (path == '/admin/status' && req.method == 'GET') {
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
        if (path == '/admin/login' && req.method == 'POST') {
          final body = jsonDecode(req.body) as Map<String, dynamic>;
          if (body['pin'] == '092837') {
            return http.Response(
              jsonEncode({
                'adminToken': 'central-session-token',
                'expiresAt': DateTime.now()
                    .toUtc()
                    .add(const Duration(minutes: 15))
                    .toIso8601String(),
                'passwordVersion': 1,
                'authMode': 'pin',
              }),
              200,
            );
          }
          return http.Response(jsonEncode({'error': 'Incorrect PIN.'}), 401);
        }
        if (path == '/admin/versions' && req.method == 'POST') {
          final body = jsonDecode(req.body) as Map<String, dynamic>;
          final requestedId = body['id']?.toString();
          final id = (requestedId != null && requestedId.isNotEmpty)
              ? requestedId
              : 'v_${DateTime.now().millisecondsSinceEpoch}';
          final record = {
            ...body,
            'id': id,
            'description': body['notes'] ?? body['description'] ?? '',
            'date': DateTime.now().toIso8601String(),
          };
          versionsDb[id] = record;
          return http.Response(jsonEncode({'id': id, 'record': record}), 201);
        }
        if (path.startsWith('/admin/versions/') &&
            (req.method == 'PATCH' || req.method == 'PUT')) {
          final id = req.url.pathSegments.last;
          final cur = Map<String, dynamic>.from(versionsDb[id] as Map);
          final body = Map<String, dynamic>.from(jsonDecode(req.body) as Map);
          cur.addAll(body);
          if (body.containsKey('notes')) {
            cur['description'] = body['notes'];
          }
          versionsDb[id] = cur;
          return http.Response(jsonEncode({'id': id, 'record': cur}), 200);
        }
        if (path.startsWith('/admin/versions/') && req.method == 'DELETE') {
          final id = req.url.pathSegments.last;
          versionsDb.remove(id);
          return http.Response(jsonEncode({'deleted': id}), 200);
        }
        if (path.endsWith('/luna/versions.json') && req.method == 'GET') {
          return http.Response(jsonEncode(versionsDb), 200);
        }
        if (path.startsWith('/luna/versions/') && req.method == 'PUT') {
          final id = req.url.pathSegments.last.replaceAll('.json', '');
          versionsDb[id] = jsonDecode(req.body);
          return http.Response(req.body, 200);
        }
        if (path.startsWith('/luna/versions/') && req.method == 'PATCH') {
          final id = req.url.pathSegments.last.replaceAll('.json', '');
          final cur = Map<String, dynamic>.from(versionsDb[id] as Map);
          cur.addAll(Map<String, dynamic>.from(jsonDecode(req.body) as Map));
          versionsDb[id] = cur;
          return http.Response(jsonEncode(cur), 200);
        }
        if (path.startsWith('/luna/versions/') && req.method == 'DELETE') {
          final id = req.url.pathSegments.last.replaceAll('.json', '');
          versionsDb.remove(id);
          return http.Response('null', 200);
        }
        if (path.endsWith('/luna/telemetry/events.json') ||
            path.endsWith('/luna/config/apiKey.json')) {
          return http.Response('null', 200);
        }
        return http.Response('not found', 404);
      });

      AdminAuthService.resetForTest();
      AdminAuthService.gatewayBaseUrlOverride = 'https://admin.example.test';
      AdminAuthService.clientOverride = mockClient;
      addTearDown(AdminAuthService.resetForTest);

      await http.runWithClient(() async {
        await tester.pumpWidget(
          MaterialApp(
            home: VersionManagerScreen(
              colors: PhaseConstants.neutralColors,
              onClose: () {},
            ),
          ),
        );
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump(const Duration(milliseconds: 200));

        expect(tester.takeException(), isNull);
        expect(find.text('v1.2'), findsOneWidget);
        expect(find.text('v1.1.24'), findsOneWidget);
        expect(find.text('LATEST'), findsOneWidget);

        // Verify v1.2 sorts above v1.1.28 and v1.1.24 vertically
        final y12 = tester.getTopLeft(find.text('v1.2')).dy;
        final y128 = tester.getTopLeft(
            find.text('v1.1.28-long-release-tag-arm64-v8a-build')).dy;
        final y124 = tester.getTopLeft(find.text('v1.1.24')).dy;
        expect(y12, lessThan(y128));
        expect(y128, lessThan(y124));

        // 5-tap title to open central Admin Verification dialog and authenticate
        final title = find.text('Luna Updates');
        for (int i = 0; i < 5; i++) {
          await tester.tap(title);
          await tester.pump(const Duration(milliseconds: 50));
        }
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.text('Central Admin Access'), findsOneWidget);
        for (final ch in '092837'.split('')) {
          final k = find.byKey(ValueKey('admin-pin-key-$ch'));
          await tester.ensureVisible(k);
          await tester.tap(k);
          await tester.pump(const Duration(milliseconds: 20));
        }
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.text('ADMIN'), findsOneWidget);

        // Clear the 'Admin Mode Unlocked' SnackBar and center widgets in ListView before tapping
        ScaffoldMessenger.of(tester.element(find.byType(Scaffold))).clearSnackBars();
        await tester.pump();
        await tester.scrollUntilVisible(
          find.text('+ Add New Release Build'),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await Scrollable.ensureVisible(
          tester.element(find.text('+ Add New Release Build')),
          alignment: 0.5,
        );
        await tester.pump();
        await tester.tap(find.text('+ Add New Release Build'));
        await tester.pump(const Duration(milliseconds: 100));

        await tester.scrollUntilVisible(
          find.text('Publish Version to Firebase'),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await Scrollable.ensureVisible(
          tester.element(find.widgetWithText(TextField, 'Version tag (e.g. v1.0.1)')),
          alignment: 0.4,
        );
        await tester.pump();
        await tester.enterText(
            find.widgetWithText(TextField, 'Version tag (e.g. v1.0.1)'), 'v1.3.0');
        await Scrollable.ensureVisible(
          tester.element(find.widgetWithText(TextField, 'Direct APK download URL')),
          alignment: 0.4,
        );
        await tester.pump();
        await tester.enterText(
            find.widgetWithText(TextField, 'Direct APK download URL'), 'ftp://bad-url');
        await Scrollable.ensureVisible(
          tester.element(find.text('Publish Version to Firebase')),
          alignment: 0.5,
        );
        await tester.pump();
        await tester.tap(find.text('Publish Version to Firebase'));
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('Download URL must be a valid http/https URL'), findsOneWidget);
        expect(versionsDb.keys.any((k) => k.startsWith('v_')), isFalse);
        ScaffoldMessenger.of(tester.element(find.byType(Scaffold))).clearSnackBars();
        await tester.pump();

        // Publish valid HTTPS version
        await Scrollable.ensureVisible(
          tester.element(find.widgetWithText(TextField, 'Direct APK download URL')),
          alignment: 0.4,
        );
        await tester.pump();
        await tester.enterText(
            find.widgetWithText(TextField, 'Direct APK download URL'),
            'https://github.com/vakya/luna/releases/download/v1.3.0/Luna-arm64-v8a.apk');
        await Scrollable.ensureVisible(
          tester.element(find.text('Publish Version to Firebase')),
          alignment: 0.5,
        );
        await tester.pump();
        await tester.tap(find.text('Publish Version to Firebase'));
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump(const Duration(milliseconds: 200));
        ScaffoldMessenger.of(tester.element(find.byType(Scaffold))).clearSnackBars();
        await tester.pump();
        await tester.scrollUntilVisible(
          find.text('v1.3.0'),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await Scrollable.ensureVisible(
          tester.element(find.text('v1.3.0')),
          alignment: 0.5,
        );
        await tester.pump();
        expect(find.text('v1.3.0'), findsOneWidget);

        // Admin Edit first card (v1.3.0 -> v1.3.1) and verify list & controller sync
        await Scrollable.ensureVisible(
          tester.element(find.byIcon(Icons.edit_outlined).first),
          alignment: 0.5,
        );
        await tester.pump();
        await tester.tap(find.byIcon(Icons.edit_outlined).first);
        await tester.pump(const Duration(milliseconds: 100));
        await Scrollable.ensureVisible(
          tester.element(find.widgetWithText(TextField, 'Version tag')),
          alignment: 0.4,
        );
        await tester.pump();
        await tester.enterText(
            find.widgetWithText(TextField, 'Version tag'), 'v1.3.1');
        await Scrollable.ensureVisible(
          tester.element(find.text('Save Changes')),
          alignment: 0.5,
        );
        await tester.pump();
        await tester.tap(find.text('Save Changes'));
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump(const Duration(milliseconds: 200));
        expect(tester.takeException(), isNull);
        expect(
          versionsDb.values.any((v) => v is Map && v['version'] == 'v1.3.1'),
          isTrue,
        );
        ScaffoldMessenger.of(tester.element(find.byType(Scaffold))).clearSnackBars();
        await tester.pump();
        if (find.text('v1.3.1').evaluate().isEmpty) {
          await tester.drag(find.byType(ListView).first, const Offset(0, 300));
          await tester.pump();
        }
        expect(find.text('v1.3.1'), findsOneWidget);
        expect(find.text('v1.3.0'), findsNothing);

        // Admin Delete v1.3.1 via confirmation dialog
        await Scrollable.ensureVisible(
          tester.element(find.byIcon(Icons.delete_outline_rounded).first),
          alignment: 0.5,
        );
        await tester.pump();
        await tester.tap(find.byIcon(Icons.delete_outline_rounded).first);
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.text('Delete v1.3.1?'), findsOneWidget);
        await tester.tap(find.text('Delete'));
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.text('v1.3.1'), findsNothing);
        expect(tester.takeException(), isNull);
      }, () => mockClient);
    });
  });
}
