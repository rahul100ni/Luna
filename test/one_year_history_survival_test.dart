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
import 'package:luna_app/core/services/google_vault_service.dart';
import 'package:luna_app/core/services/notification_service.dart';
import 'package:luna_app/core/services/portable_backup_service.dart';
import 'package:luna_app/core/services/science_library_service.dart';
import 'package:luna_app/core/services/storage_service.dart';
import 'package:luna_app/core/services/vault_merge_planner.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _FakeAuthSession implements VaultAuthSession {
  @override
  final String uid;
  @override
  final String? email;
  @override
  final String? displayName;

  const _FakeAuthSession({
    required this.uid,
    required this.email,
    required this.displayName,
  });

  @override
  Future<String?> getIdToken({bool forceRefresh = false}) async => 'tok-$uid';
}

class _OneYearFixture {
  final UserProfile profile;
  final List<PeriodEntry> periods;
  final List<LogEntry> logs;
  final List<LunaMemoryEntry> memories;
  final List<Map<String, dynamic>> chatMessages;
  final List<ScienceTopicCardData> scienceTiles;
  final Map<String, Object> basePrefs;

  const _OneYearFixture({
    required this.profile,
    required this.periods,
    required this.logs,
    required this.memories,
    required this.chatMessages,
    required this.scienceTiles,
    required this.basePrefs,
  });
}

_OneYearFixture _buildOneYearFixture() {
  final startDates = <DateTime>[
    DateTime(2025, 1, 5),
    DateTime(2025, 2, 3),
    DateTime(2025, 3, 5), // 1-day period edge case
    DateTime(2025, 4, 2),
    DateTime(2025, 5, 1), // 7-day extended bleed
    DateTime(2025, 5, 31),
    DateTime(2025, 6, 29),
    DateTime(2025, 7, 28),
    DateTime(2025, 8, 26),
    DateTime(2025, 9, 25),
    DateTime(2025, 10, 24),
    DateTime(2025, 11, 22), // most recent anchor
  ];

  final periods = <PeriodEntry>[];
  for (var i = 0; i < startDates.length; i++) {
    final s = startDates[i];
    final duration = i == 2 ? 1 : (i == 4 ? 7 : (i.isEven ? 5 : 4));
    final prevGap =
        i == 0 ? null : s.difference(startDates[i - 1]).inDays;
    periods.add(
      PeriodEntry(
        id: 'yr-p-${i + 1}',
        startDate: s,
        endDate: s.add(Duration(days: duration - 1)),
        bleedDurationDays: duration,
        isUserSpecifiedDuration: true,
        actualCycleLength: prevGap,
        source: i == 5 ? 'calendar' : (i == 9 ? 'ai' : 'logged'),
      ),
    );
  }

  // 125 daily logs spanning the full year, including sparse energy-only,
  // sparse mood-only, spotting, cramps, sleep, and legacy emoji-prefixed symptoms.
  final logs = <LogEntry>[];
  var logIdx = 0;
  for (var c = 0; c < startDates.length; c++) {
    final anchor = startDates[c];
    final offsets = <int>[0, 1, 2, 3, 4, 8, 12, 14, 18, 22, 25];
    for (final off in offsets) {
      if (logs.length >= 125) break;
      final d = anchor.add(Duration(days: off));
      final idx = logIdx++;
      if (off == 0) {
        logs.add(
          LogEntry(
            id: 'yr-log-$idx',
            date: d,
            mood: MoodLevel.low,
            energyLevel: 2,
            sleepQuality: SleepQuality.fair,
            flow: FlowLevel.heavy,
            cramps: CrampLevel.moderate,
            symptoms: const ['Cramps', 'Fatigue'],
            notes: 'Cycle ${c + 1} day 1 note',
            periodStarted: true,
          ),
        );
      } else if (off == 14) {
        // Spotting without period start
        logs.add(
          LogEntry(
            id: 'yr-log-$idx',
            date: d,
            mood: MoodLevel.good,
            energyLevel: 4,
            flow: FlowLevel.spotting,
            symptoms: const ['High Energy'],
            periodStarted: false,
          ),
        );
      } else if (idx % 3 == 0) {
        // Sparse energy-only entry (mood intentionally null)
        logs.add(
          LogEntry(
            id: 'yr-log-$idx',
            date: d,
            energyLevel: (idx % 5) + 1,
            symptoms: const ['Brain fog'],
          ),
        );
      } else if (idx % 3 == 1) {
        // Sparse mood-only entry (energy intentionally null)
        logs.add(
          LogEntry(
            id: 'yr-log-$idx',
            date: d,
            mood: MoodLevel.values[idx % MoodLevel.values.length],
            symptoms: const ['🤕 Headache'],
          ),
        );
      } else {
        logs.add(
          LogEntry(
            id: 'yr-log-$idx',
            date: d,
            mood: MoodLevel.meh,
            energyLevel: 3,
            sleepQuality: SleepQuality.good,
            cramps: CrampLevel.mild,
            symptoms: const ['Bloating', 'Cravings'],
            notes: 'Steady observation $idx',
          ),
        );
      }
    }
  }
  while (logs.length < 125) {
    final idx = logs.length;
    logs.add(
      LogEntry(
        id: 'yr-log-$idx',
        date: DateTime(2025, 12, 1).add(Duration(days: idx % 10)),
        mood: MoodLevel.thriving,
        energyLevel: 5,
        symptoms: const ['Mental Clarity'],
      ),
    );
  }

  final rawCategories = <String>[
    'preference',
    'person',
    'life_context',
    'vulnerability',
    'body_pattern',
    'other_notes',
    'life', // legacy alias
    'relationship', // legacy alias
    'feelings', // legacy alias
    'communication_meta',
  ];
  final memories = List<LunaMemoryEntry>.generate(26, (i) {
    return LunaMemoryEntry(
      id: 'yr-mem-$i',
      category: rawCategories[i % rawCategories.length],
      content: 'Memory fact $i about routine and warmth',
      createdAt: DateTime(2025, 1, 10).add(Duration(days: i * 12)),
      lastSurfaced: i.isEven
          ? DateTime(2025, 11, 1).add(Duration(days: i))
          : null,
    );
  });

  final chatMessages = <Map<String, dynamic>>[
    {
      'turnId': 'c1',
      'isUser': true,
      'text': 'Low energy on March flow day',
      'time': DateTime(2025, 3, 5, 9, 15).toIso8601String(),
    },
    {
      'turnId': 'c1',
      'isUser': false,
      'text': 'Logged low energy and cramps for March 5.',
      'time': DateTime(2025, 3, 5, 9, 15, 4).toIso8601String(),
    },
    {
      'turnId': 'c3',
      'isUser': true,
      'text': 'Feeling focused mid cycle',
      'time': DateTime(2025, 7, 10, 14, 0).toIso8601String(),
    },
    {
      'turnId': 'c3',
      'isUser': false,
      'text': 'Noted steady energy mid-cycle.',
      'time': DateTime(2025, 7, 10, 14, 0, 3).toIso8601String(),
    },
    {
      'turnId': 'c5',
      'isUser': true,
      'text': 'Backdated November cycle to 22nd',
      'time': DateTime(2025, 11, 23, 20, 40).toIso8601String(),
    },
    {
      'turnId': 'c6',
      'isUser': true,
      'text': 'Spotting cleared up today',
      'time': DateTime(2025, 12, 6, 8, 10).toIso8601String(),
    },
  ];

  final scienceTiles = <ScienceTopicCardData>[
    const ScienceTopicCardData(
      id: 'sci-1',
      question: 'Why does luteal progesterone warm body temperature?',
      tag: 'Luteal',
      summary: 'Progesterone acts on hypothalamic thermoregulation.',
      isCustom: true,
    ),
    const ScienceTopicCardData(
      id: 'sci-2',
      question: 'How do prostaglandins drive early cramps?',
      tag: 'Menstrual',
      summary: 'Endometrial shedding releases prostaglandins that contract smooth muscle.',
      isCustom: true,
    ),
    const ScienceTopicCardData(
      id: 'sci-3',
      question: 'Why does iron matter after heavier days?',
      tag: 'Biology',
      summary: 'Red blood cell synthesis relies on iron and vitamin C absorption.',
      isCustom: true,
    ),
  ];

  final profile = UserProfile(
    id: 'yr-user-1',
    name: 'Ananya',
    averageCycleLength: 29,
    averagePeriodLength: 5,
    lastPeriodStart: startDates.last,
    createdAt: DateTime(2025, 1, 1),
  );

  final basePrefs = <String, Object>{
    'onboarding_complete': true,
    'cycle_length_unknown': false,
    'period_length_unknown': false,
    'diet_preference': 'veg',
    kNotifDailyCheckin: false,
    kNotifPeriodSoon: true,
    kNotifPhaseChange: false,
    kNotifPms: false,
    kNotifDailyHour: 8,
    kNotifDailyMinute: 35,
    'cycle_refinement_count': '6',
    'last_refined_cycle_length': '29',
  };

  return _OneYearFixture(
    profile: profile,
    periods: periods,
    logs: logs,
    memories: memories,
    chatMessages: chatMessages,
    scienceTiles: scienceTiles,
    basePrefs: basePrefs,
  );
}

Future<void> _seedFixtureThroughApi(_OneYearFixture f) async {
  await StorageService.setOnboardingComplete();
  await StorageService.setCycleLengthUnknown(false);
  await StorageService.setPeriodLengthUnknown(false);
  await StorageService.saveProfile(f.profile);
  await StorageService.setDietPreference('veg');
  await StorageService.setNotificationBool(kNotifDailyCheckin, false);
  await StorageService.setNotificationBool(kNotifPeriodSoon, true);
  await StorageService.setNotificationBool(kNotifPhaseChange, false);
  await StorageService.setNotificationBool(kNotifPms, false);
  await StorageService.setNotificationInt(kNotifDailyHour, 8);
  await StorageService.setNotificationInt(kNotifDailyMinute, 35);
  await StorageService.setScopedString('cycle_refinement_count', '6');
  await StorageService.setScopedString('last_refined_cycle_length', '29');
  for (final period in f.periods) {
    await StorageService.savePeriodEntry(period, markStart: false);
  }
  for (final log in f.logs) {
    await StorageService.saveLogEntry(log);
  }
  for (final mem in f.memories) {
    await StorageService.saveMemory(mem);
  }
  await StorageService.saveLastChatSession(f.chatMessages, markDirty: false);
  for (final tile in f.scienceTiles) {
    await StorageService.addCustomScienceTile(tile);
  }
}

Future<void> _assertOneYearIntegrity(_OneYearFixture expected) async {
  expect(StorageService.onboardingComplete, isTrue);
  final profile = StorageService.getProfile();
  expect(profile, isNotNull);
  expect(profile!.name, expected.profile.name);
  expect(profile.averageCycleLength, expected.profile.averageCycleLength);
  expect(profile.averagePeriodLength, expected.profile.averagePeriodLength);

  final periods = await StorageService.getPeriodHistory();
  expect(periods.length, expected.periods.length);
  final oneDay = periods.firstWhere((e) => e.id == 'yr-p-3');
  expect(oneDay.bleedDurationDays, 1);
  expect(oneDay.endDate, oneDay.startDate);
  final extended = periods.firstWhere((e) => e.id == 'yr-p-5');
  expect(extended.bleedDurationDays, 7);
  expect(extended.endDate, extended.startDate.add(const Duration(days: 6)));

  final logs = await StorageService.getLogEntries(limit: 5000);
  expect(logs.length, expected.logs.length);
  // Sparse invariants: energy-only log never gains inferred mood; mood-only never gains energy
  final sparseEnergy = logs.firstWhere(
    (l) => l.mood == null && l.energyLevel != null,
  );
  expect(sparseEnergy.mood, isNull);
  final sparseMood = logs.firstWhere(
    (l) => l.mood != null && l.energyLevel == null,
  );
  expect(sparseMood.energyLevel, isNull);
  // Spotting row preserves flow without setting periodStarted
  final spotting = logs.firstWhere((l) => l.flow == FlowLevel.spotting);
  expect(spotting.periodStarted, isFalse);

  final visibleMemories =
      await StorageService.getMemories(limit: 100, includeMeta: false);
  final allMemories =
      await StorageService.getMemories(limit: 100, includeMeta: true);
  expect(allMemories.length, expected.memories.length);
  expect(visibleMemories.length, lessThan(allMemories.length));
  // Legacy category rows preserved and normalize cleanly into visible taxonomy
  expect(
    visibleMemories.every(
      (m) => LunaMemoryEntry.canonicalCategories.contains(m.normalizedCategory),
    ),
    isTrue,
  );
  expect(visibleMemories.any((m) => m.category == 'life'), isTrue);
  expect(visibleMemories.any((m) => m.category == 'relationship'), isTrue);
  expect(visibleMemories.any((m) => m.category == 'feelings'), isTrue);

  expect(StorageService.getLastChatSession().length, expected.chatMessages.length);
  expect(StorageService.getCustomScienceTiles().length, expected.scienceTiles.length);
  expect(StorageService.dietPreference, 'veg');
  expect(await StorageService.getNotificationBool(kNotifDailyCheckin), isFalse);
  expect(await StorageService.getNotificationBool(kNotifPms), isFalse);
  expect(
    await StorageService.getNotificationInt(kNotifDailyHour, defaultValue: 20),
    8,
  );
  expect(
    await StorageService.getNotificationInt(kNotifDailyMinute, defaultValue: 0),
    35,
  );
  expect(StorageService.getScopedInt('cycle_refinement_count'), 6);
  expect(StorageService.getScopedInt('last_refined_cycle_length'), 29);
  expect(StorageService.isCycleLengthUnknown(), isFalse);
  expect(StorageService.isPeriodLengthUnknown(), isFalse);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    PortableBackupService.pbkdf2IterationsOverride = 1000;
  });

  Future<void> resetEnv({
    Map<String, Object>? prefs,
    bool wipeDisk = true,
  }) async {
    GoogleVaultService.resetForTest();
    CloudGroundTruthService.resetQueueForTest();
    await StorageService.closeForTest();
    if (wipeDisk) {
      try {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      } catch (_) {}
      tempDir = await Directory.systemTemp.createTemp('luna-1yr-survival-');
      await databaseFactory.setDatabasesPath(tempDir.path);
    }
    SharedPreferences.setMockInitialValues(prefs ?? <String, Object>{});
    if (wipeDisk) {
      await StorageService.init();
    }
  }

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('luna-1yr-init-');
    await resetEnv(prefs: <String, Object>{});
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

  group('1-Year History Survival Gate', () {
    test(
        'Journey 1: Legacy v1, v3, v4 DB schema upgrades -> v5 + 2 cold restarts + Legacy Sync ID restore',
        () async {
      final fixture = _buildOneYearFixture();

      // 1A: Legacy SQLite v1 (no sleepQuality, no period_history, no luna_memories, missing onboarding_complete flag)
      await StorageService.closeForTest();
      final dbPath = p.join(tempDir.path, 'luna.db');
      await File(dbPath).delete();
      final v1Db = await databaseFactory.openDatabase(
        dbPath,
        options: OpenDatabaseOptions(
          version: 1,
          onCreate: (db, _) async {
            await db.execute('''
              CREATE TABLE log_entries (
                id TEXT PRIMARY KEY,
                date TEXT NOT NULL,
                mood INTEGER,
                energyLevel INTEGER,
                flow INTEGER,
                cramps INTEGER,
                symptoms TEXT NOT NULL,
                notes TEXT,
                periodStarted INTEGER NOT NULL DEFAULT 0
              )
            ''');
            await db.insert('log_entries', {
              'id': 'legacy-v1-l1',
              'date': DateTime(2025, 11, 22).toIso8601String(),
              'mood': 2,
              'energyLevel': 3,
              'flow': 3,
              'cramps': 1,
              'symptoms': jsonEncode(['🤕 Headache']),
              'notes': 'Legacy v1 log',
              'periodStarted': 1,
            });
          },
        ),
      );
      await v1Db.close();
      SharedPreferences.setMockInitialValues({
        'user_profile': jsonEncode(fixture.profile.toMap()),
      });
      await StorageService.init();
      expect(StorageService.onboardingComplete, isTrue);
      final v1Logs = await StorageService.getLogEntries(limit: 100);
      expect(v1Logs.single.symptoms, ['Headache']);
      final v1Periods = await StorageService.getPeriodHistory();
      expect(v1Periods, isNotEmpty);

      // 1B: Legacy SQLite v3 (period_history without end_date/bleed_duration_days)
      await StorageService.closeForTest();
      await File(dbPath).delete();
      final v3Db = await databaseFactory.openDatabase(
        dbPath,
        options: OpenDatabaseOptions(
          version: 3,
          onCreate: (db, _) async {
            await db.execute('''
              CREATE TABLE log_entries (
                id TEXT PRIMARY KEY,
                date TEXT NOT NULL,
                mood INTEGER,
                energyLevel INTEGER,
                sleepQuality INTEGER,
                flow INTEGER,
                cramps INTEGER,
                symptoms TEXT NOT NULL,
                notes TEXT,
                periodStarted INTEGER NOT NULL DEFAULT 0
              )
            ''');
            await db.execute('''
              CREATE TABLE period_history (
                id TEXT PRIMARY KEY,
                start_date TEXT NOT NULL,
                source TEXT NOT NULL DEFAULT 'logged'
              )
            ''');
            for (final pr in fixture.periods) {
              await db.insert('period_history', {
                'id': pr.id,
                'start_date': pr.startDate.toIso8601String(),
                'source': pr.source,
              });
            }
            for (final lg in fixture.logs) {
              await db.insert('log_entries', lg.toMap());
            }
          },
        ),
      );
      await v3Db.close();
      SharedPreferences.setMockInitialValues({
        'user_profile': jsonEncode(fixture.profile.toMap()),
        'onboarding_complete': true,
      });
      await StorageService.init();
      expect((await StorageService.getPeriodHistory()).length, 12);
      expect((await StorageService.getLogEntries(limit: 5000)).length, 125);

      // 1C: Legacy SQLite v4 (full 1-year dataset before bleed columns) -> v5 + 2 cold restarts
      await StorageService.closeForTest();
      await File(dbPath).delete();
      final v4Db = await databaseFactory.openDatabase(
        dbPath,
        options: OpenDatabaseOptions(
          version: 4,
          onCreate: (db, _) async {
            await db.execute('''
              CREATE TABLE log_entries (
                id TEXT PRIMARY KEY,
                date TEXT NOT NULL,
                mood INTEGER,
                energyLevel INTEGER,
                sleepQuality INTEGER,
                flow INTEGER,
                cramps INTEGER,
                symptoms TEXT NOT NULL,
                notes TEXT,
                periodStarted INTEGER NOT NULL DEFAULT 0
              )
            ''');
            await db.execute('''
              CREATE TABLE period_history (
                id TEXT PRIMARY KEY,
                start_date TEXT NOT NULL,
                source TEXT NOT NULL DEFAULT 'logged'
              )
            ''');
            await db.execute('''
              CREATE TABLE luna_memories (
                id TEXT PRIMARY KEY,
                category TEXT NOT NULL,
                content TEXT NOT NULL,
                created_at TEXT NOT NULL,
                last_surfaced TEXT
              )
            ''');
            for (final pr in fixture.periods) {
              await db.insert('period_history', {
                'id': pr.id,
                'start_date': pr.startDate.toIso8601String(),
                'source': pr.source,
              });
            }
            for (final lg in fixture.logs) {
              await db.insert('log_entries', lg.toMap());
            }
            for (final m in fixture.memories) {
              await db.insert('luna_memories', {
                'id': m.id,
                'category': m.category,
                'content': m.content,
                'created_at': m.createdAt.toIso8601String(),
                'last_surfaced': m.lastSurfaced?.toIso8601String(),
              });
            }
          },
        ),
      );
      await v4Db.close();
      final v4Prefs = <String, Object>{
        ...fixture.basePrefs,
        'user_profile': jsonEncode(fixture.profile.toMap()),
        'last_chat_session': jsonEncode(fixture.chatMessages),
        'custom_science_tiles': jsonEncode(
          fixture.scienceTiles.map((e) => e.toCustomMap()).toList(),
        ),
      };
      SharedPreferences.setMockInitialValues(v4Prefs);
      await StorageService.init();

      // Re-apply full duration metadata & verify 2 cold restarts + Legacy Sync ID restore
      for (final pr in fixture.periods) {
        await StorageService.savePeriodEntry(pr, markStart: false);
      }
      await _assertOneYearIntegrity(fixture);

      // 2 cold restarts (closeForTest keeps prefs & sqlite file intact)
      await StorageService.closeForTest();
      await StorageService.init();
      await _assertOneYearIntegrity(fixture);
      await StorageService.closeForTest();
      await StorageService.init();
      await _assertOneYearIntegrity(fixture);

      // Legacy Sync ID cloud roundtrip
      final rtdb = <String, dynamic>{};
      await http.runWithClient(() async {
        await StorageService.setCloudSyncId('ananya-legacy-sync');
        final synced = await CloudGroundTruthService.syncIfConnected();
        expect(synced?.success, isTrue, reason: synced?.message);

        await resetEnv(prefs: <String, Object>{});
        final restored =
            await CloudGroundTruthService.restoreFromCloud('ananya-legacy-sync');
        expect(restored.success, isTrue);
        await _assertOneYearIntegrity(fixture);
      }, () => MockClient((req) async {
            final key = req.url.pathSegments.last.replaceAll('.json', '');
            if (req.method == 'GET') {
              final v = rtdb[key];
              return http.Response(v == null ? 'null' : jsonEncode(v), 200);
            }
            if (req.method == 'PUT') {
              rtdb[key] = jsonDecode(req.body);
              return http.Response(req.body, 200);
            }
            return http.Response('err', 400);
          }));
    });

    test(
        'Journey 2: Portable .luna export/import, wrong-password/tamper rollback, & repeat-import zero-duplicate idempotency',
        () async {
      final fixture = _buildOneYearFixture();
      await _seedFixtureThroughApi(fixture);
      await StorageService.setDeepSeekApiKey('sk-must-not-export-secret');

      final exported = await PortableBackupService.exportEncryptedJson(
        password: 'luna-1yr-password',
      );
      expect(exported.contains('sk-must-not-export-secret'), isFalse);
      expect(exported.contains('Ananya'), isFalse);

      // Wrong password must fail without altering local state
      await expectLater(
        () => PortableBackupService.inspectEncryptedJson(
          rawJson: exported,
          password: 'wrong-password',
        ),
        throwsA(isA<PortableBackupException>()),
      );
      await _assertOneYearIntegrity(fixture);

      // Tampered ciphertext envelope fails AEAD check without altering local state
      final tampered = jsonDecode(exported) as Map<String, dynamic>;
      tampered['app_id'] = 'com.tampered.app';
      await expectLater(
        () => PortableBackupService.inspectEncryptedJson(
          rawJson: jsonEncode(tampered),
          password: 'luna-1yr-password',
        ),
        throwsA(isA<PortableBackupException>()),
      );
      await _assertOneYearIntegrity(fixture);

      // Fresh device import via replace
      await resetEnv(prefs: <String, Object>{});
      final preview = await PortableBackupService.inspectEncryptedJson(
        rawJson: exported,
        password: 'luna-1yr-password',
      );
      await PortableBackupService.applyImportReplace(
        preview,
        recoveryDirOverride: tempDir,
      );
      await _assertOneYearIntegrity(fixture);

      // Repeat import via merge -> must be idempotent (ZERO duplicates!)
      final repeatPlan = await PortableBackupService.planImport(preview);
      expect(repeatPlan, isNotNull);
      expect(repeatPlan!.hasConflicts, isFalse);
      await PortableBackupService.applyImportMerge(
        plan: repeatPlan,
        recoveryDirOverride: tempDir,
      );
      await _assertOneYearIntegrity(fixture);
      expect(StorageService.getDeepSeekApiKey(), isNull);
    });

    test(
        'Journey 3: Google Vault Phone A -> fresh Phone B restore + disjoint offline merge + disconnect/reconnect',
        () async {
      final fixture = _buildOneYearFixture();
      final vaultStore = <String, dynamic>{};
      final etags = <String, String>{};
      var etagSeq = 1;
      const sessionA = _FakeAuthSession(
        uid: 'uid-ananya-1yr',
        email: 'ananya.vault@gmail.com',
        displayName: 'Ananya',
      );

      MockClient createVaultRtdb() => MockClient((req) async {
            final uid = req.url.pathSegments[req.url.pathSegments.length - 2];
            if (req.method == 'GET') {
              final data = vaultStore[uid];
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
                  vaultStore.containsKey(uid)) {
                return http.Response('conflict', 412);
              }
              vaultStore[uid] = jsonDecode(req.body);
              etags[uid] = 'v_${++etagSeq}';
              return http.Response(req.body, 200);
            }
            return http.Response('err', 400);
          });

      await http.runWithClient(() async {
        // Phone A connects and backs up 1-year fixture
        await _seedFixtureThroughApi(fixture);
        final prepA = await GoogleVaultService.connectAndPrepare(sessionA);
        expect(prepA.disposition, GoogleConnectDisposition.backedUpNewVault);
        expect(
          GoogleVaultService.syncState.value.status,
          VaultSyncStatus.backedUp,
        );
        expect(vaultStore.containsKey(sessionA.uid), isTrue);

        // Fresh Phone B restores from Google Vault
        await resetEnv(prefs: <String, Object>{});
        final prepB = await GoogleVaultService.connectAndPrepare(sessionA);
        expect(prepB.disposition, GoogleConnectDisposition.restoreAvailable);
        final resB = await GoogleVaultService.restoreFromRemotePreview(
          session: sessionA,
          preview: prepB.remotePreview!,
          recoveryDirOverride: tempDir,
        );
        expect(resB.success, isTrue);
        await _assertOneYearIntegrity(fixture);

        // Disjoint edits: add a 13th period, 2 new daily logs, 1 memory, 1 science tile on Phone B,
        // while remote also gets an extra disjoint log on an unused date, then sync/merge!
        final remoteMap = Map<String, dynamic>.from(
          vaultStore[sessionA.uid] as Map<String, dynamic>,
        );
        final remoteSnapshot = Map<String, dynamic>.from(
          remoteMap['full_companion_snapshot'] as Map<String, dynamic>,
        );
        final remoteAbs = Map<String, dynamic>.from(
          remoteMap['absolute_ground_truth'] as Map<String, dynamic>,
        );
        final remoteLogs = List<dynamic>.from(remoteAbs['log_entries'] as List);
        remoteLogs.add(
          LogEntry(
            id: 'yr-remote-disjoint',
            date: DateTime(2025, 12, 18),
            mood: MoodLevel.thriving,
            symptoms: const ['Feeling good'],
          ).toMap(),
        );
        remoteAbs['log_entries'] = remoteLogs;
        remoteMap['absolute_ground_truth'] = remoteAbs;
        remoteMap['full_companion_snapshot'] = remoteSnapshot;
        vaultStore[sessionA.uid] = remoteMap;
        etags[sessionA.uid] = 'v_${++etagSeq}';

        await StorageService.savePeriodEntry(
          PeriodEntry(
            id: 'yr-p-13',
            startDate: DateTime(2025, 12, 21),
            endDate: DateTime(2025, 12, 25),
            bleedDurationDays: 5,
            isUserSpecifiedDuration: true,
          ),
          markStart: true,
        );
        await StorageService.saveLogEntry(
          LogEntry(
            id: 'yr-local-disjoint-1',
            date: DateTime(2025, 12, 22),
            energyLevel: 4,
            symptoms: const ['Bloating'],
          ),
        );
        await StorageService.saveMemory(
          LunaMemoryEntry(
            id: 'yr-mem-new',
            category: 'preference',
            content: 'Prefers warm ginger tea at night',
            createdAt: DateTime(2025, 12, 22),
          ),
        );
        await StorageService.addCustomScienceTile(
          const ScienceTopicCardData(
            id: 'sci-4',
            question: 'How does sleep affect cortisol across luteal days?',
            tag: 'Luteal',
            summary: 'Restful sleep lowers evening cortisol variability.',
            isCustom: true,
          ),
        );

        final mergedSync = await GoogleVaultService.syncNow(sessionA);
        expect(mergedSync.success, isTrue);
        expect((await StorageService.getPeriodHistory()).length, 13);
        expect((await StorageService.getLogEntries(limit: 5000)).length, 128);
        expect(
          (await StorageService.getMemories(limit: 100, includeMeta: true))
              .length,
          27,
        );
        expect(StorageService.getCustomScienceTiles().length, 4);

        // Disconnect keep-local preserves all 1-year data & clears Google identity;
        // reconnect preserves everything with zero duplication.
        await GoogleVaultService.disconnectKeepLocal();
        expect(StorageService.isGoogleVaultEnabled, isFalse);
        expect(StorageService.googleVaultEmail, isNull);
        expect(StorageService.googleVaultUid, isNull);
        expect(
          GoogleVaultService.syncState.value.status,
          VaultSyncStatus.savedLocally,
        );
        expect((await StorageService.getPeriodHistory()).length, 13);
        expect((await StorageService.getLogEntries(limit: 5000)).length, 128);

        final reconnect = await GoogleVaultService.connectAndPrepare(sessionA);
        expect(
          reconnect.disposition == GoogleConnectDisposition.alreadyInSync ||
              reconnect.disposition ==
                  GoogleConnectDisposition.reconciliationRequired,
          isTrue,
        );
        expect((await StorageService.getPeriodHistory()).length, 13);
      }, createVaultRtdb);
    });

    test(
        'Journey 4: Older/downgraded snapshot missing newer fields + unknown future keys upgrades & merges cleanly',
        () async {
      final fixture = _buildOneYearFixture();
      await _seedFixtureThroughApi(fixture);

      // Simulate an older payload (missing custom_science_tiles/chat_session, emoji-prefixed symptom)
      // plus unknown forward fields from a hypothetical newer schema.
      final olderSubsetPayload = <String, dynamic>{
        'schema_version': 5,
        'account_key': 'downgrade-check',
        'future_compat_meta': {'v9_flag': true, 'notes': 'ignored_safely'},
        'absolute_ground_truth': {
          'baseline': {
            'is_cycle_length_unknown': false,
            'is_period_length_unknown': false,
            'diet_preference': 'veg',
          },
          'period_history': [
            PeriodEntry(
              id: 'yr-p-extra-old',
              startDate: DateTime(2024, 12, 7),
              source: 'legacy',
            ).toMap(),
          ],
          'log_entries': [
            {
              'id': 'yr-log-legacy-emoji',
              'date': DateTime(2024, 12, 8).toIso8601String(),
              'mood': 2,
              'energyLevel': 3,
              'symptoms': jsonEncode(['🤕 Headache']),
              'periodStarted': 0,
            },
          ],
        },
        'full_companion_snapshot': {
          'profile': fixture.profile.toMap(),
          'settings': {'diet_preference': 'veg', 'onboarding_complete': true},
          'memories': [
            {
              'id': 'yr-mem-old',
              'category': 'life',
              'content': 'Started evening journaling',
              'created_at': DateTime(2024, 12, 9).toIso8601String(),
            },
          ],
        },
      };

      final parsed = VaultSnapshotData.parseVaultPayload(olderSubsetPayload);
      final local = (await VaultSnapshotData.captureLocal())!;
      final plan = VaultMergePlanner.plan(local: local, incoming: parsed);
      expect(plan.autoMergedCycles, 1);
      expect(plan.autoMergedLogs, 1);
      expect(plan.autoMergedMemories, 1);

      final resolved = plan.buildResolvedSnapshot(const {});
      await VaultMergePlanner.commitSnapshotToActiveContainer(
        resolved,
        recoveryDirOverride: tempDir,
      );

      final periods = await StorageService.getPeriodHistory();
      expect(periods.length, 13);
      final logs = await StorageService.getLogEntries(limit: 5000);
      // 125 existing + 1 merged log (Dec 8) + 1 auto-reconciled Day 1 start log (Dec 7)
      expect(logs.length, 127);
      expect(
        logs.any(
          (l) =>
              l.date.year == 2024 &&
              l.date.month == 12 &&
              l.date.day == 7 &&
              l.periodStarted,
        ),
        isTrue,
      );
      final legacyEmojiLog =
          logs.firstWhere((l) => l.id == 'yr-log-legacy-emoji');
      expect(legacyEmojiLog.symptoms, ['Headache']);
      // Existing science tiles and chats preserved across re-upgrade merge
      expect(StorageService.getCustomScienceTiles().length, 3);
      expect(StorageService.getLastChatSession().length, 6);

      // Legacy/corrupted chat entries with `timestamp` or missing `time` keep
      // read-only digest stable so cloud sync never loops as "Local data updated".
      await StorageService.saveLastChatSession([
        ...fixture.chatMessages,
        {'role': 'user', 'text': 'Legacy timestamp entry', 'timestamp': '2025-11-20T09:00:00Z'},
        {'isUser': true, 'text': 'Legacy entry without timestamp'},
      ]);
      final rtdbChat = <String, dynamic>{};
      await http.runWithClient(() async {
        await StorageService.setCloudSyncId('ananya-legacy-chat-sync');
        final synced = await CloudGroundTruthService.syncIfConnected();
        expect(synced?.success, isTrue, reason: synced?.message);
      }, () => MockClient((req) async {
            final key = req.url.pathSegments.last.replaceAll('.json', '');
            if (req.method == 'GET') {
              final v = rtdbChat[key];
              return http.Response(v == null ? 'null' : jsonEncode(v), 200);
            }
            if (req.method == 'PUT') {
              rtdbChat[key] = jsonDecode(req.body);
              return http.Response(req.body, 200);
            }
            return http.Response('err', 400);
          }));
    });

    test(
        'Journey 5: Interrupted backup, blocked conflict overwrite, recovery checkpoint & mid-restore crash recovery',
        () async {
      final fixture = _buildOneYearFixture();
      await _seedFixtureThroughApi(fixture);

      final vaultStore = <String, dynamic>{};
      var failNetwork = true;
      const sessionA = _FakeAuthSession(
        uid: 'uid-crash-1yr',
        email: 'ananya.crash@gmail.com',
        displayName: 'Ananya',
      );

      MockClient createMock() => MockClient((req) async {
            if (failNetwork) {
              throw const SocketException('Simulated drop mid-backup');
            }
            final uid = req.url.pathSegments[req.url.pathSegments.length - 2];
            if (req.method == 'GET') {
              final data = vaultStore[uid];
              return http.Response(
                data == null ? 'null' : jsonEncode(data),
                200,
                headers: {'etag': 'e_ok'},
              );
            }
            if (req.method == 'PUT') {
              vaultStore[uid] = jsonDecode(req.body);
              return http.Response(req.body, 200);
            }
            return http.Response('err', 400);
          });

      await http.runWithClient(() async {
        // 5A: Connect & interrupted upload leaves local 1-year state intact in waitingToSync
        final prep = await GoogleVaultService.connectAndPrepare(sessionA);
        expect(
          prep.disposition,
          GoogleConnectDisposition.savedLocallyWaitingToSync,
        );
        expect(
          GoogleVaultService.syncState.value.status,
          VaultSyncStatus.waitingToSync,
        );
        expect(StorageService.hasPendingCloudSync(), isTrue);
        await _assertOneYearIntegrity(fixture);

        // Retry once network returns -> succeeds cleanly
        failNetwork = false;
        final retryRes = await GoogleVaultService.syncNow(sessionA);
        expect(retryRes.success, isTrue);
        expect(
          GoogleVaultService.syncState.value.status,
          VaultSyncStatus.backedUp,
        );
        expect(vaultStore.containsKey(sessionA.uid), isTrue);
      }, createMock);

      // 5B: Pre-merge recovery checkpoint & blocked unresolved conflict safeguard
      final checkpoint = await VaultMergePlanner.createPreMergeRecoveryCheckpoint(
        directoryOverride: tempDir,
      );
      expect(checkpoint, isNotNull);
      expect(await checkpoint!.exists(), isTrue);

      final local = (await VaultSnapshotData.captureLocal())!;
      final conflicting = VaultSnapshotData(
        profile: fixture.profile.copyWith(name: 'Different Name'),
        periods: fixture.periods,
        logs: fixture.logs,
        memories: fixture.memories,
        unknownCycle: false,
        unknownPeriod: false,
        dietPreference: 'non_veg',
        onboardingComplete: true,
        chatSession: const [],
        syncMeta: const {},
        notifications: const {},
        refinement: const {},
      );
      final conflictPlan = VaultMergePlanner.plan(
        local: local,
        incoming: conflicting,
      );
      expect(conflictPlan.hasConflicts, isTrue);
      expect(
        () => conflictPlan.buildResolvedSnapshot(
          const {},
          requireExplicitResolution: true,
        ),
        throwsStateError,
      );
      await _assertOneYearIntegrity(fixture);

      // 5C: Crash mid-restore simulation: pending_restore table left open in SQLite
      // before SharedPreferences finishes -> cold boot completes restore atomically
      await StorageService.closeForTest();
      final acctSlug = await _resetCrashRestoreDb(tempDir, fixture);
      await StorageService.init(scope: StorageService.guestScope);
      await _assertOneYearIntegrity(fixture);
      expect(acctSlug, isTrue);
    });
  });
}

Future<bool> _resetCrashRestoreDb(Directory tempDir, _OneYearFixture f) async {
  final dbPath = p.join(tempDir.path, 'luna.db');
  if (await File(dbPath).exists()) {
    await File(dbPath).delete();
  }
  final db = await databaseFactory.openDatabase(
    dbPath,
    options: OpenDatabaseOptions(
      version: 5,
      onCreate: (db, _) async {
        await db.execute('''
          CREATE TABLE log_entries (
            id TEXT PRIMARY KEY,
            date TEXT NOT NULL,
            mood INTEGER,
            energyLevel INTEGER,
            sleepQuality INTEGER,
            flow INTEGER,
            cramps INTEGER,
            symptoms TEXT NOT NULL,
            notes TEXT,
            periodStarted INTEGER NOT NULL DEFAULT 0
          )
        ''');
        await db.execute('''
          CREATE TABLE period_history (
            id TEXT PRIMARY KEY,
            start_date TEXT NOT NULL,
            source TEXT NOT NULL DEFAULT 'logged',
            end_date TEXT,
            bleed_duration_days INTEGER,
            is_user_specified_duration INTEGER DEFAULT 0,
            actual_cycle_length INTEGER
          )
        ''');
        await db.execute('''
          CREATE TABLE luna_memories (
            id TEXT PRIMARY KEY,
            category TEXT NOT NULL,
            content TEXT NOT NULL,
            created_at TEXT NOT NULL,
            last_surfaced TEXT
          )
        ''');
        await db.execute('''
          CREATE TABLE pending_restore (
            id INTEGER PRIMARY KEY,
            metadata TEXT NOT NULL
          )
        ''');
        for (final pr in f.periods) {
          await db.insert('period_history', pr.toMap());
        }
        for (final lg in f.logs) {
          await db.insert('log_entries', lg.toMap());
        }
        for (final m in f.memories) {
          await db.insert('luna_memories', m.toMap());
        }
        final pendingMeta = <String, Object>{
          'user_profile': jsonEncode(f.profile.toMap()),
          'onboarding_complete': true,
          'cycle_length_unknown': false,
          'period_length_unknown': false,
          'legacy_starts_migrated': true,
          'diet_preference': 'veg',
          'last_chat_session': jsonEncode(f.chatMessages),
          'custom_science_tiles': jsonEncode(
            f.scienceTiles.map((e) => e.toCustomMap()).toList(),
          ),
          kNotifDailyCheckin: false,
          kNotifPeriodSoon: true,
          kNotifPhaseChange: false,
          kNotifPms: false,
          kNotifDailyHour: 8,
          kNotifDailyMinute: 35,
          'cycle_refinement_count': '6',
          'last_refined_cycle_length': '29',
        };
        await db.insert('pending_restore', {
          'id': 1,
          'metadata': jsonEncode(pendingMeta),
        });
      },
    ),
  );
  await db.close();
  // Empty SharedPreferences simulates crash before prefs finished committing!
  SharedPreferences.setMockInitialValues(<String, Object>{});
  return true;
}
