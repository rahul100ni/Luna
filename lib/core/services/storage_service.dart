import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite/sqflite.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/user_profile.dart';
import 'cycle_engine.dart';
import '../models/log_entry.dart';
import '../models/period_entry.dart';
import '../models/luna_memory_entry.dart';

class StorageService {
  static Database? _db;
  static SharedPreferences? _prefs;
  static final ValueNotifier<int> chatSessionVersion = ValueNotifier<int>(0);
  static Database get _database =>
      _db ?? (throw StateError('Local storage is unavailable.'));

  @visibleForTesting
  static Future<void> closeForTest() async {
    _lastSyncMicros = 0;
    final db = _db;
    _db = null;
    if (db != null && db.isOpen) {
      await db.close();
    }
  }

  static Future<void> init() async {
    _prefs = await SharedPreferences.getInstance();
    try {
      final dbPath = path.join(await getDatabasesPath(), 'luna.db');
      _db = await openDatabase(
        dbPath,
        version: 5,
        onCreate: (db, version) async {
          await db.execute('''
            CREATE TABLE log_entries (
              id TEXT PRIMARY KEY,
              date TEXT NOT NULL,
              mood INTEGER,
              energyLevel INTEGER,
              sleepQuality INTEGER,
              flow INTEGER,
              cramps INTEGER,
              symptoms TEXT,
              notes TEXT,
              periodStarted INTEGER DEFAULT 0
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
        },
        onUpgrade: (db, oldVersion, newVersion) async {
          if (oldVersion < 2) {
            final logCols = await db.rawQuery('PRAGMA table_info(log_entries)');
            final logNames = logCols.map((row) => row['name']).toSet();
            if (!logNames.contains('sleepQuality')) {
              await db.execute(
                'ALTER TABLE log_entries ADD COLUMN sleepQuality INTEGER',
              );
            }
          }
          if (oldVersion < 3) {
            await db.execute('''
              CREATE TABLE IF NOT EXISTS period_history (
                id TEXT PRIMARY KEY,
                start_date TEXT NOT NULL,
                source TEXT NOT NULL DEFAULT 'logged'
              )
            ''');
          }
          if (oldVersion < 4) {
            await db.execute('''
              CREATE TABLE IF NOT EXISTS luna_memories (
                id TEXT PRIMARY KEY,
                category TEXT NOT NULL,
                content TEXT NOT NULL,
                created_at TEXT NOT NULL,
                last_surfaced TEXT
              )
            ''');
          }
          if (oldVersion < 5) {
            final columns = await db.rawQuery('PRAGMA table_info(period_history)');
            final names = columns.map((row) => row['name']).toSet();
            for (final column in ['end_date TEXT', 'bleed_duration_days INTEGER',
                'is_user_specified_duration INTEGER DEFAULT 0', 'actual_cycle_length INTEGER']) {
              if (!names.contains(column.split(' ').first)) {
                await db.execute('ALTER TABLE period_history ADD COLUMN $column');
              }
            }
          }
        },
      );
      await _ensureNullableLogColumns(_database);
      await _finishPendingRestore();
      await migrateLegacyPeriodStarts();
      await _consolidateDuplicatePeriodStarts(_database);
      await _consolidateDuplicateDailyLogs(_database);
    } catch (e) {
      _db = null;
      rethrow;
    }
  }

  /// Rebuilds legacy v1/v2 `log_entries` tables that enforced `NOT NULL` on
  /// `mood` or `energyLevel`, while keeping SQLite `user_version` at 5 so
  /// downgrades remain non-destructive per VISION Pillar Six.
  static Future<void> _ensureNullableLogColumns(Database db) async {
    final cols = await db.rawQuery('PRAGMA table_info(log_entries)');
    if (cols.isEmpty) return;
    final existingNames = <String>{};
    var needsRebuild = false;
    for (final row in cols) {
      final name = row['name'] as String?;
      if (name == null) continue;
      existingNames.add(name);
      if ((name == 'mood' || name == 'energyLevel') &&
          (row['notnull'] as int? ?? 0) == 1) {
        needsRebuild = true;
      }
    }
    if (!existingNames.contains('sleepQuality')) {
      needsRebuild = true;
    }
    if (!needsRebuild) return;

    await db.transaction((txn) async {
      await txn.execute('''
        CREATE TABLE log_entries_v5_migrated (
          id TEXT PRIMARY KEY,
          date TEXT NOT NULL,
          mood INTEGER,
          energyLevel INTEGER,
          sleepQuality INTEGER,
          flow INTEGER,
          cramps INTEGER,
          symptoms TEXT,
          notes TEXT,
          periodStarted INTEGER DEFAULT 0
        )
      ''');
      const targetCols = [
        'id',
        'date',
        'mood',
        'energyLevel',
        'sleepQuality',
        'flow',
        'cramps',
        'symptoms',
        'notes',
        'periodStarted',
      ];
      final selectExprs = targetCols
          .map((c) => existingNames.contains(c)
              ? c
              : (c == 'periodStarted' ? '0 AS $c' : 'NULL AS $c'))
          .join(', ');
      await txn.execute('''
        INSERT INTO log_entries_v5_migrated (${targetCols.join(', ')})
        SELECT $selectExprs FROM log_entries
      ''');
      await txn.execute('DROP TABLE log_entries');
      await txn.execute('ALTER TABLE log_entries_v5_migrated RENAME TO log_entries');
    });
  }

  // â”€â”€ User Profile â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€
  static Future<void> saveProfile(UserProfile profile) async {
    await _prefs?.setString('user_profile', jsonEncode(profile.toMap()));
    await _recordProfileMutation();
  }

  static UserProfile? getProfile() {
    final json = _prefs?.getString('user_profile');
    if (json == null) return null;
    try {
      return UserProfile.fromMap(jsonDecode(json) as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }

  static Future<void> clearProfile() async {
    await _prefs?.remove('user_profile');
  }

  // ── Log Entries ───────────────────────────────────────────────────────────
  static String _dayKey(DateTime date) {
    final d = date.toCalendarDate();
    return '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  }

  static List<String> _adjacentDayKeys(DateTime date) {
    final cal = date.toCalendarDate();
    return [
      _dayKey(cal.addCalendarDays(-1)),
      _dayKey(cal),
      _dayKey(cal.addCalendarDays(1)),
    ];
  }

  static String _rowDayKey(String? rawDate) {
    if (rawDate == null || rawDate.isEmpty) return '';
    final parsed = DateTime.tryParse(rawDate);
    if (parsed != null) return _dayKey(parsed);
    return rawDate.length >= 10 ? rawDate.substring(0, 10) : rawDate;
  }

  static Future<List<Map<String, Object?>>> _queryLogsForDay(
    DatabaseExecutor db,
    DateTime date, {
    String? excludeId,
  }) async {
    final targetKey = _dayKey(date);
    final keys = _adjacentDayKeys(date);
    final rows = await db.query(
      'log_entries',
      where: excludeId != null
          ? 'substr(date,1,10) IN (?, ?, ?) AND id != ?'
          : 'substr(date,1,10) IN (?, ?, ?)',
      whereArgs: excludeId != null ? [...keys, excludeId] : keys,
      orderBy: 'rowid ASC',
    );
    return rows.where((r) => _rowDayKey(r['date'] as String?) == targetKey).toList();
  }

  static Future<List<Map<String, Object?>>> _queryPeriodsForDay(
    DatabaseExecutor db,
    DateTime date, {
    String? excludeId,
  }) async {
    final targetKey = _dayKey(date);
    final keys = _adjacentDayKeys(date);
    final rows = await db.query(
      'period_history',
      where: excludeId != null
          ? 'substr(start_date,1,10) IN (?, ?, ?) AND id != ?'
          : 'substr(start_date,1,10) IN (?, ?, ?)',
      whereArgs: excludeId != null ? [...keys, excludeId] : keys,
      orderBy: 'rowid ASC',
    );
    return rows
        .where((r) => _rowDayKey(r['start_date'] as String?) == targetKey)
        .toList();
  }

  static LogEntry _mergeSameDayLogs(List<LogEntry> entries) {
    var acc = entries.first;
    final notesList = <String>[
      if (acc.notes != null && acc.notes!.trim().isNotEmpty) acc.notes!.trim(),
    ];
    for (var i = 1; i < entries.length; i++) {
      final next = entries[i];
      final nextNote = next.notes?.trim();
      if (nextNote != null &&
          nextNote.isNotEmpty &&
          !notesList.contains(nextNote)) {
        notesList.add(nextNote);
      }
      acc = LogEntry(
        id: next.id,
        date: next.date,
        mood: next.mood ?? acc.mood,
        energyLevel: next.energyLevel ?? acc.energyLevel,
        sleepQuality: next.sleepQuality ?? acc.sleepQuality,
        flow: next.flow ?? acc.flow,
        cramps: next.cramps ?? acc.cramps,
        symptoms: [...acc.symptoms, ...next.symptoms],
        notes: notesList.isEmpty ? null : notesList.join(' · '),
        periodStarted: acc.periodStarted || next.periodStarted,
      );
    }
    return acc;
  }

  static LogEntry _mergeLogUpdate({
    required LogEntry base,
    required LogEntry incoming,
    bool removeStart = false,
  }) {
    final notesList = <String>[
      if (base.notes != null && base.notes!.trim().isNotEmpty) base.notes!.trim(),
    ];
    final incomingNote = incoming.notes?.trim();
    if (incomingNote != null &&
        incomingNote.isNotEmpty &&
        !notesList.contains(incomingNote)) {
      notesList.add(incomingNote);
    }
    return LogEntry(
      id: incoming.id,
      date: incoming.date,
      mood: incoming.mood ?? base.mood,
      energyLevel: incoming.energyLevel ?? base.energyLevel,
      sleepQuality: incoming.sleepQuality ?? base.sleepQuality,
      flow: incoming.flow ?? base.flow,
      cramps: incoming.cramps ?? base.cramps,
      symptoms: [...base.symptoms, ...incoming.symptoms],
      notes: notesList.isEmpty ? null : notesList.join(' · '),
      periodStarted:
          removeStart ? false : (incoming.periodStarted || base.periodStarted),
    );
  }

  static Future<void> _consolidateDuplicateDailyLogs(DatabaseExecutor db) async {
    final rows =
        await db.rawQuery('SELECT rowid, * FROM log_entries ORDER BY rowid ASC');
    if (rows.length < 2) return;
    final groups = <String, List<Map<String, Object?>>>{};
    for (final row in rows) {
      final rawDate = row['date'] as String?;
      if (rawDate == null) continue;
      final parsed = DateTime.tryParse(rawDate);
      final day = parsed != null
          ? _dayKey(parsed)
          : (rawDate.length >= 10 ? rawDate.substring(0, 10) : rawDate);
      groups.putIfAbsent(day, () => []).add(row);
    }
    for (final group in groups.values) {
      if (group.length <= 1) continue;
      final parsedEntries = <LogEntry>[];
      for (final row in group) {
        try {
          parsedEntries.add(LogEntry.fromMap(Map<String, dynamic>.from(row)));
        } catch (_) {}
      }
      if (parsedEntries.isEmpty) continue;
      final merged = _mergeSameDayLogs(parsedEntries);
      final deleteIds = group
          .map((r) => r['id'] as String?)
          .whereType<String>()
          .where((id) => id != merged.id)
          .toList();
      for (final id in deleteIds) {
        await db.delete('log_entries', where: 'id = ?', whereArgs: [id]);
      }
      await db.insert(
        'log_entries',
        merged.toMap(),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
  }

  static Future<void> saveLogEntry(LogEntry entry, {bool reconcileStart = false,
      bool removeStart = false}) async {
    final normalizedEntry = LogEntry(
      id: entry.id,
      date: entry.date.toCalendarDate(),
      mood: entry.mood,
      energyLevel: entry.energyLevel,
      sleepQuality: entry.sleepQuality,
      flow: entry.flow,
      cramps: entry.cramps,
      symptoms: entry.symptoms,
      notes: entry.notes,
      periodStarted: entry.periodStarted,
    );
    String? removedPeriodId;
    DateTime? removedPeriodDate;
    PeriodEntry? addedPeriod;
    late LogEntry finalSaved;
    await _database.transaction((txn) async {
      final sameIdRows = await txn.query('log_entries', columns: ['id'],
          where: 'id = ?', whereArgs: [normalizedEntry.id]);
      final conflicts =
          await _queryLogsForDay(txn, normalizedEntry.date, excludeId: normalizedEntry.id);
      var saved = normalizedEntry;
      if (conflicts.isNotEmpty) {
        final existingConflicts = conflicts.map(LogEntry.fromMap).toList();
        final base = _mergeSameDayLogs(existingConflicts);
        if (sameIdRows.isEmpty) {
          saved = _mergeLogUpdate(
              base: base, incoming: normalizedEntry, removeStart: removeStart);
        } else if (!removeStart &&
            existingConflicts.any((e) => e.periodStarted)) {
          saved = normalizedEntry.copyWith(periodStarted: true);
        }
        for (final c in conflicts) {
          final cid = c['id'] as String?;
          if (cid != null) {
            await txn.delete('log_entries', where: 'id = ?', whereArgs: [cid]);
          }
        }
      }
      if (reconcileStart) {
        final starts = await _queryPeriodsForDay(txn, saved.date);
        if (removeStart && starts.isNotEmpty) {
          if (starts.length != 1) {
            throw StateError('Multiple periods share this date. Review your history.');
          }
          removedPeriodId = starts.single['id'] as String?;
          removedPeriodDate = saved.date;
          await txn.delete('period_history', where: 'id = ?', whereArgs: [removedPeriodId]);
          await _updateCycleGaps(txn);
          saved = saved.copyWith(periodStarted: false);
        } else if (starts.isEmpty && saved.periodStarted) {
          final period = PeriodEntry(
              id: PeriodEntry.newId(), startDate: saved.date, source: 'log_entry');
          addedPeriod = period;
          await txn.insert('period_history', period.toMap());
          await _updateCycleGaps(txn);
        } else if (starts.isNotEmpty) {
          saved = saved.copyWith(periodStarted: true);
        }
      }
      await txn.insert('log_entries', saved.toMap(),
          conflictAlgorithm: ConflictAlgorithm.replace);
      finalSaved = saved;
    });
    await _recordLogMutation(finalSaved.date);
    if (removedPeriodId != null && removedPeriodDate != null) {
      await _recordPeriodTombstone(removedPeriodId!, _dayKey(removedPeriodDate!));
    } else if (addedPeriod != null) {
      await _recordPeriodMutation(addedPeriod!);
    }
  }

  static Future<List<LogEntry>> getLogEntries({int limit = 1825}) async {
    if (_db == null) return []; // graceful degradation
    try {
      final maps = await _db!.query(
        'log_entries',
        orderBy: 'date DESC',
        limit: limit,
      );
      final results = <LogEntry>[];
      for (final row in maps) {
        try {
          results.add(LogEntry.fromMap(row));
        } catch (_) {}
      }
      return results;
    } catch (_) {
      return [];
    }
  }

  static Future<LogEntry?> getLogForDate(DateTime date) async {
    final maps = await _queryLogsForDay(_database, date);
    if (maps.isEmpty) return null;
    if (maps.length == 1) return LogEntry.fromMap(maps.first);
    return _mergeSameDayLogs(maps.map(LogEntry.fromMap).toList());
  }

  static Future<LogEntry?> getLogById(String id) async {
    final maps = await _database.query(
      'log_entries',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    return maps.isEmpty ? null : LogEntry.fromMap(maps.first);
  }

  static Future<void> deleteLogEntry(String id) async {
    final rows = await _database.query('log_entries', where: 'id = ?', whereArgs: [id]);
    await _database.delete('log_entries', where: 'id = ?', whereArgs: [id]);
    for (final row in rows) {
      final dk = _rowDayKey(row['date'] as String?);
      if (dk.isNotEmpty) {
        await _recordLogTombstone(dk);
      }
    }
  }

  // â”€â”€ Clear All Data (full reset to factory) â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€
  static Future<void> clearAllData() async {
    await _database.transaction((txn) async {
      await txn.execute('DROP TABLE IF EXISTS pending_restore');
      for (final table in ['log_entries', 'period_history', 'luna_memories']) {
        await txn.delete(table);
      }
    });
    await _prefs!.clear();
    chatSessionVersion.value++;
  }

  static Future<void> replaceSnapshotRows(List<PeriodEntry> periods,
      List<LogEntry> logs, List<LunaMemoryEntry> memories, Map<String, Object> metadata) async {
    await _database.transaction((txn) async {
      final batch = txn.batch();
      for (final table in ['period_history', 'log_entries', 'luna_memories']) {
        batch.delete(table);
      }
      for (final period in periods) {
        batch.insert('period_history', period.toMap());
      }
      for (final log in logs) {
        batch.insert('log_entries', log.toMap());
      }
      for (final memory in memories) {
        batch.insert('luna_memories', memory.toMap());
      }
      batch.execute('CREATE TABLE IF NOT EXISTS pending_restore (id INTEGER PRIMARY KEY, metadata TEXT NOT NULL)');
      batch.insert('pending_restore', {'id': 1, 'metadata': jsonEncode(metadata)},
          conflictAlgorithm: ConflictAlgorithm.replace);
      await batch.commit(noResult: true);
      await _consolidateDuplicatePeriodStarts(txn);
      await _consolidateDuplicateDailyLogs(txn);
      await _reconcilePeriodStartsInTxn(txn);
      await _alignPendingProfileAnchor(txn);
    });
    await _finishPendingRestore();
    await invalidateDailyAiCaches();
    chatSessionVersion.value++;
  }

  static Future<void> _alignPendingProfileAnchor(DatabaseExecutor db) async {
    final pending = await db.query('pending_restore', where: 'id = 1');
    if (pending.isEmpty) return;
    final values = jsonDecode(pending.single['metadata'] as String) as Map<String, dynamic>;
    final rawProfile = values['user_profile'];
    if (rawProfile is! String || rawProfile.isEmpty) return;
    try {
      final profile = UserProfile.fromMap(jsonDecode(rawProfile) as Map<String, dynamic>);
      final periodRows = await db.query('period_history', orderBy: 'start_date DESC');
      DateTime? newest;
      for (final row in periodRows) {
        try {
          final start = PeriodEntry.fromMap(row).startDate.toCalendarDate();
          if (newest == null || start.isAfter(newest)) newest = start;
        } catch (_) {}
      }
      final currentAnchor = profile.lastPeriodStart?.toCalendarDate();
      final needsSync = newest == null
          ? currentAnchor != null
          : (currentAnchor == null || currentAnchor.calendarDaysDifference(newest) != 0);
      if (needsSync) {
        final aligned = newest == null
            ? profile.copyWith(clearLastPeriod: true)
            : profile.copyWith(lastPeriodStart: newest);
        values['user_profile'] = jsonEncode(aligned.toMap());
        await db.update(
          'pending_restore',
          {'metadata': jsonEncode(values)},
          where: 'id = 1',
        );
      }
    } catch (_) {}
  }

  static Future<void> _reconcilePeriodStartsInTxn(Transaction txn) async {
    final periodRows = await txn.query('period_history', orderBy: 'start_date ASC');
    final periodDayKeys = <String>{};
    for (final r in periodRows) {
      final p = PeriodEntry.fromMap(r);
      periodDayKeys.add(_dayKey(p.startDate));
      await _setStartFlag(txn, p.startDate.toCalendarDate(), true);
    }
    final logStartRows = await txn.query(
      'log_entries',
      where: 'periodStarted = 1',
    );
    for (final row in logStartRows) {
      final entry = LogEntry.fromMap(row);
      if (!periodDayKeys.contains(_dayKey(entry.date))) {
        final period = PeriodEntry(
          id: PeriodEntry.newId(),
          startDate: entry.date.toCalendarDate(),
          source: 'restored_log',
        );
        await txn.insert('period_history', period.toMap());
        periodDayKeys.add(_dayKey(entry.date));
      }
    }
    await _updateCycleGaps(txn);
  }

  // Preferences and SQLite cannot share a transaction. Replay the committed
  // metadata on startup if the process stops between the two stores.
  static Future<void> _finishPendingRestore() async {
    final table = await _database.rawQuery(
        "SELECT name FROM sqlite_master WHERE type='table' AND name='pending_restore'");
    if (table.isEmpty) return;
    await _alignPendingProfileAnchor(_database);
    final pending = await _database.query('pending_restore', where: 'id = 1');
    if (pending.isEmpty) return;
    final values = jsonDecode(pending.single['metadata'] as String) as Map<String, dynamic>;
    for (final entry in values.entries) {
      final value = entry.value;
      final ok = value is bool ? await _prefs!.setBool(entry.key, value) :
          await _prefs!.setString(entry.key, value as String);
      if (!ok) throw StateError('Could not restore local settings.');
    }
    await _database.delete('pending_restore', where: 'id = 1');
  }

  static Future<Map<String, List<Map<String, Object?>>>> readSnapshotRows() =>
      _database.transaction((txn) async => {
        for (final table in ['period_history', 'log_entries', 'luna_memories'])
          table: await txn.query(table),
      });

  static bool get onboardingComplete =>
      _prefs?.getBool('onboarding_complete') ?? false;

  static Future<void> setOnboardingComplete() async {
    await _prefs?.setBool('onboarding_complete', true);
  }

  static int get slotMachineSpinsToday =>
      _prefs?.getInt('slot_spins_$_todayKey') ?? 0;

  static Future<void> incrementSlotSpins() async {
    final key = 'slot_spins_$_todayKey';
    await _prefs?.setInt(key, (_prefs?.getInt(key) ?? 0) + 1);
  }

  static String get _todayKey {
    final now = DateTime.now();
    return '${now.year}_${now.month}_${now.day}';
  }

  // â”€â”€ Diet Preference â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€
  static String get dietPreference =>
      _prefs?.getString('diet_preference') ?? 'veg';

  static Future<void> setDietPreference(String preference) async {
    await _prefs?.setString('diet_preference', preference);
  }

  // â”€â”€ Daily Prescription Cache â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€
  static String? getCachedDailyPrescription(String key) {
    return _prefs?.getString('prescription_$key');
  }

  static Future<void> cacheDailyPrescription(String key, String jsonStr) async {
    await _prefs?.setString('prescription_$key', jsonStr);
  }

  // â”€â”€ AI API Key & Budget Protection â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€
  static const int maxDailyAiRequests = 100;
  static const String kUnlimitedAiMode = 'unlimited_ai_mode';

  static String? getDeepSeekApiKey() {
    return _prefs?.getString('deepseek_api_key');
  }

  static Future<void> setDeepSeekApiKey(String apiKey) async {
    final trimmed = apiKey.trim();
    if (trimmed.isEmpty) {
      await _prefs?.remove('deepseek_api_key');
    } else {
      await _prefs?.setString('deepseek_api_key', trimmed);
    }
  }

  static bool get isUnlimitedAiMode =>
      _prefs?.getBool(kUnlimitedAiMode) ?? false;

  static Future<void> setUnlimitedAiMode(bool enabled) async {
    await _prefs?.setBool(kUnlimitedAiMode, enabled);
  }

  static int get dailyAiRequestCount {
    final key = 'ai_req_count_$_todayKey';
    return _prefs?.getInt(key) ?? 0;
  }

  static bool get canMakeAiRequest {
    if (isUnlimitedAiMode) return true;
    return dailyAiRequestCount < maxDailyAiRequests;
  }

  static Future<void> incrementAiRequestCount() async {
    final key = 'ai_req_count_$_todayKey';
    final current = _prefs?.getInt(key) ?? 0;
    await _prefs?.setInt(key, current + 1);
  }

  // â”€â”€ Generic AI Response Cache â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€
  static String? getCachedAiResponse(String cacheKey) {
    return _prefs?.getString('ai_cache_${_todayKey}_$cacheKey');
  }

  static Future<void> cacheAiResponse(String cacheKey, String response) async {
    await _prefs?.setString('ai_cache_${_todayKey}_$cacheKey', response);
  }

  // â”€â”€ Chat Session Persistence (Bug 10) â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€
  /// Saves the last Luna AI chat session (up to last 60 messages) so
  /// the conversation survives navigation away and app restarts.
  static Future<void> saveLastChatSession(
    List<Map<String, dynamic>> messages, {
    bool markDirty = true,
  }) async {
    // Keep last 60 messages so users can scroll back through meaningful history
    final trimmed = messages.length > 60
        ? messages.sublist(messages.length - 60)
        : messages;
    await _prefs?.setString('last_chat_session', jsonEncode(trimmed));
    if (markDirty && trimmed.isNotEmpty) {
      await markCloudSyncDirty();
    }
    chatSessionVersion.value++;
  }

  static List<Map<String, dynamic>> getLastChatSession() {
    final json = _prefs?.getString('last_chat_session');
    if (json == null) return [];
    try {
      final list = jsonDecode(json) as List<dynamic>;
      return list
          .map((e) => Map<String, dynamic>.from(e as Map))
          .toList();
    } catch (_) {
      return [];
    }
  }

  static Future<void> clearLastChatSession({bool markDirty = true}) async {
    final hadChat = _prefs?.getString('last_chat_session')?.isNotEmpty ?? false;
    await _prefs?.remove('last_chat_session');
    if (markDirty && hadChat) {
      await markCloudSyncDirty();
    }
    chatSessionVersion.value++;
  }

  static Future<void> invalidateDailyAiCaches() async {
    final prefs = _prefs;
    if (prefs == null) return;
    final keys = prefs.getKeys().where(
          (k) => k.startsWith('ai_cache_') || k.startsWith('prescription_'),
        );
    for (final k in keys.toList()) {
      await prefs.remove(k);
    }
  }

  // ── Period History ────────────────────────────────────────────────────────
  /// Explicit corrections may move one record. A conflicting date never replaces another record.
  static Future<void> savePeriodEntry(PeriodEntry entry, {
    bool markStart = false, DateTime? previousStart, bool addOnly = false,
  }) async {
    final normStart = entry.startDate.toCalendarDate();
    final normEnd = entry.endDate?.toCalendarDate();
    if (normEnd != null && normEnd.isBefore(normStart)) {
      throw StateError('The end date cannot be before the period start date.');
    }
    final normalized = PeriodEntry(
      id: entry.id,
      startDate: normStart,
      source: entry.source,
      endDate: normEnd,
      bleedDurationDays: normEnd != null
          ? normEnd.calendarDaysDifference(normStart) + 1
          : entry.bleedDurationDays,
      isUserSpecifiedDuration: entry.isUserSpecifiedDuration,
      actualCycleLength: entry.actualCycleLength,
    );
    var saved = false;
    await _database.transaction((txn) async {
      final sameDay =
          await _queryPeriodsForDay(txn, normalized.startDate, excludeId: normalized.id);
      if (sameDay.isNotEmpty) {
        if (addOnly) return;
        throw StateError('A period already starts on this date.');
      }
      await txn.insert('period_history', normalized.toMap(),
          conflictAlgorithm: ConflictAlgorithm.replace);
      saved = true;
      if (markStart) {
        if (previousStart != null) {
          await _setStartFlag(txn, previousStart.toCalendarDate(), false);
        }
        await _setStartFlag(txn, normalized.startDate, true);
        await _updateCycleGaps(txn);
      }
    });
    if (saved) {
      await _recordPeriodMutation(normalized, previousStart: previousStart);
    }
  }

  static Future<void> _setStartFlag(Transaction txn, DateTime date, bool started) async {
    final normDate = date.toCalendarDate();
    final rows = await _queryLogsForDay(txn, normDate);
    for (final r in rows) {
      await txn.update(
        'log_entries',
        {'periodStarted': started ? 1 : 0},
        where: 'id = ?',
        whereArgs: [r['id']],
      );
    }
    if (started && rows.isEmpty) {
      await txn.insert(
        'log_entries',
        LogEntry(
          id: PeriodEntry.newId(),
          date: normDate,
          symptoms: const [],
          periodStarted: true,
        ).toMap(),
      );
    }
  }

  static Future<void> _updateCycleGaps(DatabaseExecutor db) async {
    final rows = await db.query('period_history', orderBy: 'start_date');
    final parsed = <PeriodEntry>[];
    for (final row in rows) {
      try {
        parsed.add(PeriodEntry.fromMap(row));
      } catch (_) {}
    }
    parsed.sort((a, b) => a.startDate.toCalendarDate().compareTo(b.startDate.toCalendarDate()));
    for (int i = 0; i < parsed.length; i++) {
      final current = parsed[i];
      final gap = i + 1 < parsed.length
          ? parsed[i + 1].startDate.calendarDaysDifference(current.startDate)
          : null;
      if (current.actualCycleLength != gap) {
        await db.update('period_history', {'actual_cycle_length': gap},
            where: 'id = ?', whereArgs: [current.id]);
      }
    }
  }

  static Future<void> _consolidateDuplicatePeriodStarts(DatabaseExecutor db) async {
    final rows =
        await db.rawQuery('SELECT rowid, * FROM period_history ORDER BY rowid ASC');
    if (rows.length < 2) return;
    final groups = <String, List<Map<String, Object?>>>{};
    for (final row in rows) {
      final dk = _rowDayKey(row['start_date'] as String?);
      if (dk.isEmpty) continue;
      groups.putIfAbsent(dk, () => []).add(row);
    }
    var changed = false;
    for (final group in groups.values) {
      if (group.length <= 1) continue;
      final parsed = <PeriodEntry>[];
      for (final row in group) {
        try {
          parsed.add(PeriodEntry.fromMap(Map<String, dynamic>.from(row)));
        } catch (_) {}
      }
      if (parsed.isEmpty) continue;
      PeriodEntry best = parsed.first;
      for (final candidate in parsed.skip(1)) {
        final bestScore = (best.isUserSpecifiedDuration ? 4 : 0) +
            (best.endDate != null ? 2 : 0) +
            (best.bleedDurationDays != null ? 1 : 0);
        final candScore = (candidate.isUserSpecifiedDuration ? 4 : 0) +
            (candidate.endDate != null ? 2 : 0) +
            (candidate.bleedDurationDays != null ? 1 : 0);
        if (candScore > bestScore) {
          best = candidate;
        }
      }
      final kept = best.copyWith(startDate: best.startDate.toCalendarDate());
      for (final row in group) {
        final id = row['id'] as String?;
        if (id != null && id != kept.id) {
          await db.delete('period_history', where: 'id = ?', whereArgs: [id]);
          changed = true;
        }
      }
      await db.insert(
        'period_history',
        kept.toMap(),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
    if (changed) {
      await _updateCycleGaps(db);
    }
  }

  /// Returns all period history entries sorted newest first, deduplicated by calendar day.
  static Future<List<PeriodEntry>> getPeriodHistory() async {
    if (_db == null) return [];
    try {
      final maps = await _db!.query('period_history', orderBy: 'start_date DESC');
      final seenDates = <String>{};
      final uniqueEntries = <PeriodEntry>[];
      for (final map in maps) {
        try {
          final entry = PeriodEntry.fromMap(map);
          final dateKey = _dayKey(entry.startDate);
          if (seenDates.add(dateKey)) {
            uniqueEntries.add(entry);
          }
        } catch (_) {}
      }
      uniqueEntries.sort((a, b) =>
          b.startDate.toCalendarDate().compareTo(a.startDate.toCalendarDate()));
      return uniqueEntries;
    } catch (_) {
      return [];
    }
  }

  static Future<void> deletePeriodEntry(String id) async {
    PeriodEntry? deleted;
    await _database.transaction((txn) async {
      final rows = await txn.query('period_history', where: 'id = ?', whereArgs: [id]);
      if (rows.isEmpty) return;
      deleted = PeriodEntry.fromMap(rows.single);
      await txn.delete('period_history', where: 'id = ?', whereArgs: [id]);
      await _setStartFlag(txn, deleted!.startDate, false);
      await _updateCycleGaps(txn);
    });
    if (deleted != null) {
      await _recordPeriodTombstone(deleted!.id, _dayKey(deleted!.startDate));
    }
  }

  /// Lossless migration of historical cycle starts from legacy log_entries into period_history.
  /// Enforces VISION.md Pillar Nine: Her history is sacred and must never be lost across app updates.
  static Future<void> migrateLegacyPeriodStarts() async {
    if (_db == null || _prefs!.getBool('legacy_starts_migrated') == true) return;
    {
      // Find all log entries that have periodStarted = 1, '1', or 'true'
      final legacyRows = await _db!.rawQuery('''
        SELECT date FROM log_entries 
        WHERE periodStarted = 1 OR periodStarted = '1' OR periodStarted = 'true'
        ORDER BY date ASC
      ''');

      // Fetch existing period_history start dates normalized to local calendar dates
      final existingRows = await _db!.rawQuery('SELECT start_date FROM period_history');
      final hadPreExistingHistory = existingRows.isNotEmpty;
      final existingDateStrs = <String>{};
      final existingDates = <DateTime>[];
      for (final r in existingRows) {
        final s = r['start_date'] as String?;
        if (s != null && s.isNotEmpty) {
          final parsed = DateTime.tryParse(s);
          if (parsed != null) {
            final cal = parsed.toCalendarDate();
            existingDateStrs.add(_dayKey(cal));
            existingDates.add(cal);
          } else if (s.length >= 10) {
            existingDateStrs.add(s.substring(0, 10));
          }
        }
      }

      // Sort parsed legacy start dates chronologically in calendar time
      final parsedLegacyDates = <DateTime>[];
      for (final row in legacyRows) {
        final dStr = row['date'] as String?;
        if (dStr == null) continue;
        final d = DateTime.tryParse(dStr);
        if (d == null) continue;
        parsedLegacyDates.add(d.toCalendarDate());
      }
      parsedLegacyDates.sort((a, b) => a.compareTo(b));

      // Group consecutive bleeding days within 14 days so we only insert the TRUE Day 1 of each cycle
      DateTime? lastCycleStart;
      var insertedLegacy = false;
      for (final normDate in parsedLegacyDates) {
        final dateKey = _dayKey(normDate);

        // Strict 14-day cycle guard: skip if this date is within 14 days of ANY existing cycle start
        final isAdjacentToExisting =
            existingDates.any((ed) => normDate.calendarDaysDifference(ed).abs() < 14);
        if (isAdjacentToExisting) {
          continue;
        }

        if (lastCycleStart != null &&
            normDate.calendarDaysDifference(lastCycleStart).abs() < 14) {
          continue;
        }

        lastCycleStart = normDate;
        if (!existingDateStrs.contains(dateKey)) {
          final id = 'legacy_${normDate.millisecondsSinceEpoch}';
          await _db!.insert(
            'period_history',
            {
              'id': id,
              'start_date': normDate.toIso8601String(),
              'source': 'legacy_log',
            },
            conflictAlgorithm: ConflictAlgorithm.ignore,
          );
          existingDateStrs.add(dateKey);
          existingDates.add(normDate);
          insertedLegacy = true;
        }
      }
      final legacyAnchorRaw = getProfile()?.lastPeriodStart;
      if (legacyAnchorRaw != null) {
        final legacyAnchor = legacyAnchorRaw.toCalendarDate();
        final anchorKey = _dayKey(legacyAnchor);
        final hasNearby =
            existingDates.any((ed) => legacyAnchor.calendarDaysDifference(ed).abs() < 14);
        if (!hadPreExistingHistory && !existingDateStrs.contains(anchorKey) && !hasNearby) {
          await savePeriodEntry(
            PeriodEntry(id: PeriodEntry.newId(), startDate: legacyAnchor, source: 'profile'),
            markStart: true,
          );
        }
      }
      if (insertedLegacy) {
        await _updateCycleGaps(_database);
      }
      await _prefs!.setBool('legacy_starts_migrated', true);
    }
  }

  static bool isCycleLengthUnknown() {
    return _prefs?.getBool('cycle_length_unknown') ?? false;
  }

  static Future<void> setCycleLengthCalibrated() async {
    await _prefs?.setBool('cycle_length_unknown', false);
  }

  static bool isPeriodLengthUnknown() {
    return _prefs?.getBool('period_length_unknown') ?? false;
  }

  static Future<void> setPeriodLengthCalibrated() async {
    await _prefs?.setBool('period_length_unknown', false);
  }

  // ── Luna Intimate Memory (VISION Pillar One) ─────────────────────────────
  static Future<void> saveMemory(LunaMemoryEntry memory) async {
    await _database.insert(
      'luna_memories',
      memory.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    await _recordMemoryMutation(memory.id);
  }

  /// Saves a user memory while preventing duplicate entries and replacing
  /// directly contradictory communication style preferences in-place.
  static Future<String> saveOrUpdateMemory(LunaMemoryEntry memory) async {
    final normalizedContent = memory.content.trim();
    if (normalizedContent.isEmpty) return memory.id;
    final lowerContent = normalizedContent.toLowerCase();

    final existing = await getMemories(limit: 200, includeMeta: false);

    // 1. Idempotent exact/near-duplicate match
    for (final m in existing) {
      if (m.category == memory.category &&
          m.content.trim().toLowerCase() == lowerContent) {
        return m.id;
      }
    }

    // 2. Replace mutually exclusive communication answer-length preferences
    if (memory.category == 'preference') {
      final wantsShort = lowerContent.contains('shorter') ||
          lowerContent.contains('brief') ||
          lowerContent.contains('concise');
      final wantsDetailed = lowerContent.contains('detailed') ||
          lowerContent.contains('longer') ||
          lowerContent.contains('thorough');
      if (wantsShort || wantsDetailed) {
        for (final m in existing) {
          final ml = m.content.toLowerCase();
          final isStylePref = m.category == 'preference' &&
              (ml.contains('shorter answer') ||
                  ml.contains('brief') ||
                  ml.contains('concise') ||
                  ml.contains('detailed answer') ||
                  ml.contains('longer answer'));
          if (isStylePref) {
            final updated = LunaMemoryEntry(
              id: m.id,
              category: memory.category,
              content: normalizedContent,
              createdAt: memory.createdAt,
              lastSurfaced: m.lastSurfaced,
            );
            await saveMemory(updated);
            return updated.id;
          }
        }
      }
    }

    await saveMemory(LunaMemoryEntry(
      id: memory.id,
      category: memory.category,
      content: normalizedContent,
      createdAt: memory.createdAt,
      lastSurfaced: memory.lastSurfaced,
    ));
    return memory.id;
  }

  /// Stores passive daily communication metadata without evicting genuine memories.
  static Future<void> saveCommunicationMeta({
    required String dayLabel,
    required String bucket,
    required int length,
    required DateTime at,
  }) async {
    final dayKey = _dayKey(at);
    final rows = await _database.query(
      'luna_memories',
      where: 'category = ? AND substr(created_at,1,10) = ?',
      whereArgs: ['communication_meta', dayKey],
      limit: 1,
    );
    final id = rows.isNotEmpty
        ? rows.first['id'] as String
        : 'comm_meta_$dayKey';
    await saveMemory(LunaMemoryEntry(
      id: id,
      category: 'communication_meta',
      content: '$dayLabel: $bucket message ($length chars)',
      createdAt: at,
    ));
  }

  static Future<List<LunaMemoryEntry>> findMatchingMemories(String query) async {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return [];
    final all = await getMemories(limit: 200, includeMeta: false);
    final tokens = q
        .split(RegExp(r'[^a-z0-9]+'))
        .where((t) => t.length >= 3)
        .toList();
    return all.where((m) {
      final ml = m.content.toLowerCase();
      if (ml.contains(q)) return true;
      if (tokens.isEmpty) return false;
      return tokens.every(ml.contains);
    }).toList();
  }

  static Future<List<LunaMemoryEntry>> getMemories({
    int limit = 40,
    bool includeMeta = true,
  }) async {
    if (_db == null) return [];
    try {
      final maps = await _db!.query(
        'luna_memories',
        where: includeMeta ? null : "category != 'communication_meta'",
        orderBy: 'created_at DESC',
        limit: limit,
      );
      final results = <LunaMemoryEntry>[];
      for (final row in maps) {
        try {
          results.add(LunaMemoryEntry.fromMap(row));
        } catch (_) {}
      }
      return results;
    } catch (_) {
      return [];
    }
  }

  static Future<void> deleteMemory(String id) async {
    await _database.delete('luna_memories', where: 'id = ?', whereArgs: [id]);
    await _recordMemoryTombstone(id);
  }

  static Future<void> clearMemories() async {
    await _database.delete('luna_memories');
  }

  // ── Cloud Ground-Truth, Revision & Tombstone Sync Metadata ──────────────
  static const String _syncMetaPrefsKey = 'sync_meta_v1';
  static const String _syncDirtyPrefsKey = 'cloud_sync_dirty';
  static int _lastSyncMicros = 0;

  static DateTime nextSyncTimestamp() {
    final nowMicros = DateTime.now().toUtc().microsecondsSinceEpoch;
    final next = nowMicros > _lastSyncMicros ? nowMicros : _lastSyncMicros + 1;
    _lastSyncMicros = next;
    return DateTime.fromMicrosecondsSinceEpoch(next, isUtc: true);
  }

  static Map<String, dynamic> getSyncMeta() {
    final raw = _prefs?.getString(_syncMetaPrefsKey);
    Map<String, dynamic> decoded = {};
    if (raw != null && raw.isNotEmpty) {
      try {
        decoded = Map<String, dynamic>.from(jsonDecode(raw) as Map);
      } catch (_) {}
    }
    return {
      'period_revs': Map<String, String>.from(decoded['period_revs'] as Map? ?? const {}),
      'log_revs': Map<String, String>.from(decoded['log_revs'] as Map? ?? const {}),
      'memory_revs': Map<String, String>.from(decoded['memory_revs'] as Map? ?? const {}),
      'period_tombstones':
          Map<String, String>.from(decoded['period_tombstones'] as Map? ?? const {}),
      'log_tombstones':
          Map<String, String>.from(decoded['log_tombstones'] as Map? ?? const {}),
      'memory_tombstones':
          Map<String, String>.from(decoded['memory_tombstones'] as Map? ?? const {}),
      'profile_updated_at': decoded['profile_updated_at'] as String?,
    };
  }

  static Future<void> saveSyncMeta(Map<String, dynamic> meta) async {
    await _prefs?.setString(_syncMetaPrefsKey, jsonEncode(meta));
  }

  static bool hasPendingCloudSync() => _prefs?.getBool(_syncDirtyPrefsKey) ?? false;

  static Future<void> markCloudSyncDirty() async {
    await _prefs?.setBool(_syncDirtyPrefsKey, true);
  }

  static Future<void> clearCloudSyncDirty() async {
    await _prefs?.setBool(_syncDirtyPrefsKey, false);
  }

  static Future<void> _recordProfileMutation() async {
    final meta = getSyncMeta();
    meta['profile_updated_at'] = nextSyncTimestamp().toIso8601String();
    await saveSyncMeta(meta);
    await markCloudSyncDirty();
  }

  static Future<void> _recordPeriodMutation(
    PeriodEntry entry, {
    DateTime? previousStart,
  }) async {
    final ts = nextSyncTimestamp().toIso8601String();
    final dk = _dayKey(entry.startDate);
    final meta = getSyncMeta();
    final revs = Map<String, String>.from(meta['period_revs'] as Map);
    final tombs = Map<String, String>.from(meta['period_tombstones'] as Map);
    revs[entry.id] = ts;
    revs['day:$dk'] = ts;
    tombs.remove(entry.id);
    tombs.remove('day:$dk');
    if (previousStart != null) {
      final prevDk = _dayKey(previousStart);
      if (prevDk != dk) {
        tombs['day:$prevDk'] = ts;
        revs.remove('day:$prevDk');
      }
    }
    meta['period_revs'] = revs;
    meta['period_tombstones'] = tombs;
    await saveSyncMeta(meta);
    await markCloudSyncDirty();
  }

  static Future<void> _recordPeriodTombstone(String id, String dayKey) async {
    final ts = nextSyncTimestamp().toIso8601String();
    final meta = getSyncMeta();
    final revs = Map<String, String>.from(meta['period_revs'] as Map);
    final tombs = Map<String, String>.from(meta['period_tombstones'] as Map);
    revs.remove(id);
    revs.remove('day:$dayKey');
    tombs[id] = ts;
    tombs['day:$dayKey'] = ts;
    meta['period_revs'] = revs;
    meta['period_tombstones'] = tombs;
    await saveSyncMeta(meta);
    await markCloudSyncDirty();
  }

  static Future<void> _recordLogMutation(DateTime date) async {
    final ts = nextSyncTimestamp().toIso8601String();
    final dk = _dayKey(date);
    final meta = getSyncMeta();
    final revs = Map<String, String>.from(meta['log_revs'] as Map);
    final tombs = Map<String, String>.from(meta['log_tombstones'] as Map);
    revs[dk] = ts;
    tombs.remove(dk);
    meta['log_revs'] = revs;
    meta['log_tombstones'] = tombs;
    await saveSyncMeta(meta);
    await markCloudSyncDirty();
  }

  static Future<void> _recordLogTombstone(String dayKey) async {
    final ts = nextSyncTimestamp().toIso8601String();
    final meta = getSyncMeta();
    final revs = Map<String, String>.from(meta['log_revs'] as Map);
    final tombs = Map<String, String>.from(meta['log_tombstones'] as Map);
    revs.remove(dayKey);
    tombs[dayKey] = ts;
    meta['log_revs'] = revs;
    meta['log_tombstones'] = tombs;
    await saveSyncMeta(meta);
    await markCloudSyncDirty();
  }

  static Future<void> _recordMemoryMutation(String id) async {
    final ts = nextSyncTimestamp().toIso8601String();
    final meta = getSyncMeta();
    final revs = Map<String, String>.from(meta['memory_revs'] as Map);
    final tombs = Map<String, String>.from(meta['memory_tombstones'] as Map);
    revs[id] = ts;
    tombs.remove(id);
    meta['memory_revs'] = revs;
    meta['memory_tombstones'] = tombs;
    await saveSyncMeta(meta);
    await markCloudSyncDirty();
  }

  static Future<void> _recordMemoryTombstone(String id) async {
    final ts = nextSyncTimestamp().toIso8601String();
    final meta = getSyncMeta();
    final revs = Map<String, String>.from(meta['memory_revs'] as Map);
    final tombs = Map<String, String>.from(meta['memory_tombstones'] as Map);
    revs.remove(id);
    tombs[id] = ts;
    meta['memory_revs'] = revs;
    meta['memory_tombstones'] = tombs;
    await saveSyncMeta(meta);
    await markCloudSyncDirty();
  }

  static String? getCloudSyncId() {
    return _prefs?.getString('cloud_sync_id');
  }

  static Future<void> setCloudSyncId(String id) async {
    final trimmed = id.trim();
    if (trimmed.isEmpty) {
      await _prefs?.remove('cloud_sync_id');
    } else {
      await _prefs?.setString('cloud_sync_id', trimmed);
    }
  }

  static Future<void> clearCloudSyncId() async {
    await _prefs?.remove('cloud_sync_id');
  }

  static DateTime? getLastCloudSyncTime() {
    final str = _prefs?.getString('last_cloud_sync_time');
    if (str == null) return null;
    return DateTime.tryParse(str);
  }

  static Future<void> setLastCloudSyncTime(DateTime time) async {
    await _prefs?.setString('last_cloud_sync_time', time.toIso8601String());
  }

  static Future<void> clearLastCloudSyncTime() async {
    await _prefs?.remove('last_cloud_sync_time');
  }
}
