import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/user_profile.dart';
import 'cycle_engine.dart';
import '../models/log_entry.dart';
import '../models/period_entry.dart';
import '../models/luna_memory_entry.dart';
import 'chat_history_service.dart';
import 'science_library_service.dart';

class AccountContainerInfo {
  final String scope;
  final String? uid;
  final String? email;
  final String? displayName;
  final DateTime? lastActiveAt;
  final DateTime? lastBackedUpAt;

  const AccountContainerInfo({
    required this.scope,
    this.uid,
    this.email,
    this.displayName,
    this.lastActiveAt,
    this.lastBackedUpAt,
  });

  bool get isGuest => scope == StorageService.guestScope;

  Map<String, dynamic> toMap() => {
        'scope': scope,
        'uid': uid,
        'email': email,
        'displayName': displayName,
        'lastActiveAt': lastActiveAt?.toIso8601String(),
        'lastBackedUpAt': lastBackedUpAt?.toIso8601String(),
      };

  factory AccountContainerInfo.fromMap(Map<String, dynamic> map) =>
      AccountContainerInfo(
        scope: map['scope'] as String? ?? StorageService.guestScope,
        uid: map['uid'] as String?,
        email: map['email'] as String?,
        displayName: map['displayName'] as String?,
        lastActiveAt: map['lastActiveAt'] != null
            ? DateTime.tryParse(map['lastActiveAt'] as String)
            : null,
        lastBackedUpAt: map['lastBackedUpAt'] != null
            ? DateTime.tryParse(map['lastBackedUpAt'] as String)
            : null,
      );
}

class StorageService {
  static const String guestScope = 'guest';
  static const String _activeScopePrefsKey = 'luna_active_account_scope';
  static const String _accountRegistryPrefsKey = 'luna_account_registry_v1';
  static const String _storageGenPrefsKey = 'luna_storage_generation_v1';
  static int _storageGeneration = 0;

  /// Monotonic generation incremented on wipe, restore, and scope switches so
  /// delayed callbacks cannot resurrect wiped or replaced data even in guest scope.
  static int get storageGeneration => _storageGeneration;

  static Future<void> _bumpStorageGeneration() async {
    _storageGeneration++;
    await _prefs?.setInt(_storageGenPrefsKey, _storageGeneration);
  }
  static const Set<String> _accountScopedKeys = {
    'user_profile',
    'onboarding_complete',
    'diet_preference',
    'cycle_length_unknown',
    'period_length_unknown',
    'cycle_learned',
    'period_learned',
    'last_chat_session',
    'chat_fresh_after_v1',
    'custom_science_tiles',
    'legacy_starts_migrated',
    'sync_meta_v1',
    'last_synced_baseline_v1',
    'cloud_sync_dirty',
    'cloud_sync_id',
    'last_cloud_sync_time',
    'notif_daily_checkin',
    'notif_period_soon',
    'notif_phase_change',
    'notif_pms',
    'notif_daily_hour',
    'notif_daily_minute',
    'cycle_refinement_count',
    'last_refined_cycle_length',
    'google_vault_enabled',
    'google_vault_uid',
    'google_vault_email',
    'google_vault_sync_status',
    'google_vault_last_error',
    'google_vault_last_verified_at',
  };

  static Database? _db;
  static SharedPreferences? _prefs;
  static String _activeScope = guestScope;
  static List<LunaMemoryEntry> _cachedMemories = const [];
  static List<LunaMemoryEntry> get cachedMemoriesSync => _cachedMemories;
  static final ValueNotifier<int> chatSessionVersion = ValueNotifier<int>(0);
  static final ValueNotifier<int> customScienceVersion = ValueNotifier<int>(0);
  static final ValueNotifier<int> dispatchContextVersion = ValueNotifier<int>(0);
  static final ValueNotifier<String> activeScopeNotifier =
      ValueNotifier<String>(guestScope);
  static bool get isInitialized => _prefs != null && _db != null;
  static String get activeScope => _activeScope;
  static Database get _database =>
      _db ?? (throw StateError('Local storage is unavailable.'));

  static String uidScope(String uid) => 'uid:${uid.trim()}';

  static String _scopeSlug(String scope) {
    if (scope == guestScope || scope.trim().isEmpty) return guestScope;
    return sha256.convert(utf8.encode(scope)).toString().substring(0, 16);
  }

  static String _dbFilenameForScope(String scope) {
    if (scope == guestScope) return 'luna.db';
    return 'luna_acct_${_scopeSlug(scope)}.db';
  }

  static String _prefPrefixForScope(String scope) {
    if (scope == guestScope) return '';
    return 'acct_${_scopeSlug(scope)}__';
  }

  static bool _isScopedKey(String key) =>
      _accountScopedKeys.contains(key) ||
      key.startsWith('cloud_sync_base_v1_') ||
      key.startsWith('cloud_sync_base_v2_');

  static String _k(String baseKey, [String? scopeOverride]) {
    final scope = scopeOverride ?? _activeScope;
    if (scope == guestScope || !_isScopedKey(baseKey)) return baseKey;
    return '${_prefPrefixForScope(scope)}$baseKey';
  }

  @visibleForTesting
  static Future<void> closeForTest() async {
    _lastSyncMicros = 0;
    _activeScope = guestScope;
    _cachedMemories = const [];
    activeScopeNotifier.value = guestScope;
    final db = _db;
    _db = null;
    if (db != null && db.isOpen) {
      await db.close();
    }
  }

  static Future<Database> _openDatabaseForScope(String scope) async {
    final dbPath = path.join(await getDatabasesPath(), _dbFilenameForScope(scope));
    return openDatabase(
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
          for (final column in [
            'end_date TEXT',
            'bleed_duration_days INTEGER',
            'is_user_specified_duration INTEGER DEFAULT 0',
            'actual_cycle_length INTEGER',
          ]) {
            if (!names.contains(column.split(' ').first)) {
              await db.execute('ALTER TABLE period_history ADD COLUMN $column');
            }
          }
        }
      },
    );
  }

  static Future<void> _activateScope(String scope) async {
    _activeScope = scope.trim().isEmpty ? guestScope : scope.trim();
    activeScopeNotifier.value = _activeScope;
    await _prefs?.setString(_activeScopePrefsKey, _activeScope);
    final prevDb = _db;
    final targetPath = path.join(
      await getDatabasesPath(),
      _dbFilenameForScope(_activeScope),
    );
    if (prevDb != null && prevDb.isOpen && path.equals(prevDb.path, targetPath)) {
      // Reuse the open database instance for this exact path rather than closing it
      // under callers (or tests) holding the same Database reference.
      _db = prevDb;
    } else {
      _db = null;
      if (prevDb != null && prevDb.isOpen) {
        await prevDb.close();
      }
      _db = await _openDatabaseForScope(_activeScope);
    }
    await _ensureNullableLogColumns(_database);
    await _finishPendingRestore();
    await migrateLegacyPeriodStarts();
    await _consolidateDuplicatePeriodStarts(_database);
    await _consolidateDuplicateDailyLogs(_database);
    await _updateCycleGaps(_database);
    await _recoverLegacyOnboardingCompletion();
    _cachedMemories = await getMemories(limit: 20, includeMeta: false);
  }

  /// Ensures existing users upgrading from older versions never get bounced back
  /// to landing/onboarding if local history or profile already exists.
  static Future<void> _recoverLegacyOnboardingCompletion() async {
    if (_prefs?.getBool(_k('onboarding_complete')) == true) return;
    final profile = getProfile();
    final periodCount = Sqflite.firstIntValue(
          await _database.rawQuery('SELECT COUNT(*) FROM period_history'),
        ) ??
        0;
    final logCount = Sqflite.firstIntValue(
          await _database.rawQuery('SELECT COUNT(*) FROM log_entries'),
        ) ??
        0;
    final memoryCount = Sqflite.firstIntValue(
          await _database.rawQuery('SELECT COUNT(*) FROM luna_memories'),
        ) ??
        0;
    final hasAnyLocalData =
        profile != null || periodCount > 0 || logCount > 0 || memoryCount > 0;
    if (!hasAnyLocalData) return;

    if (profile == null) {
      DateTime? anchor;
      if (periodCount > 0) {
        final rows = await _database.query(
          'period_history',
          orderBy: 'start_date DESC',
          limit: 1,
        );
        if (rows.isNotEmpty) {
          anchor = PeriodEntry.fromMap(rows.first).startDate.toCalendarDate();
        }
      }
      await saveProfile(
        UserProfile(
          id: LunaMemoryEntry.newId(),
          name: 'gorgeous',
          averageCycleLength: 28,
          averagePeriodLength: 5,
          lastPeriodStart: anchor,
          createdAt: DateTime.now(),
        ),
      );
    }
    await _prefs?.setBool(_k('onboarding_complete'), true);
  }

  static Future<void> init({String? scope}) async {
    _prefs = await SharedPreferences.getInstance();
    _storageGeneration = _prefs?.getInt(_storageGenPrefsKey) ?? _storageGeneration;
    try {
      final resolvedScope = scope ?? (_prefs?.getString(_activeScopePrefsKey) ?? guestScope);
      await _activateScope(resolvedScope);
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
    await _prefs?.setString(_k('user_profile'), jsonEncode(profile.toMap()));
    await _recordProfileMutation();
  }

  static UserProfile? getProfile() {
    final json = _prefs?.getString(_k('user_profile'));
    if (json == null) return null;
    try {
      return UserProfile.fromMap(jsonDecode(json) as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }

  static Future<void> clearProfile() async {
    await _prefs?.remove(_k('user_profile'));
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

  static Future<void> saveLogEntry(LogEntry entry,
      {bool reconcileStart = false,
      LogEntry? expectedLog,
      PeriodEntry? closePrevious,
      PeriodEntry? movePrevious,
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
    PeriodEntry? shortened;
    late LogEntry finalSaved;
    await _database.transaction((txn) async {
      if (expectedLog != null) {
        final rows = await _queryLogsForDay(txn, expectedLog.date);
        if (rows.length != 1 ||
            !mapEquals(
                LogEntry.fromMap(rows.single).toMap(), expectedLog.toMap())) {
          throw StateError('The log changed while saving. Please review it.');
        }
      }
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
          shortened = await _splitAt(txn, closePrevious, saved.date);
          final move = movePrevious;
          if (move != null) {
            await _checkPeriod(txn, move);
            if (move.endDate?.isBefore(saved.date) == true) {
              throw StateError('Start is after the recorded end.');
            }
            await _setStartFlag(txn, move.startDate, false);
          }
          final period = move == null
              ? PeriodEntry(
                  id: PeriodEntry.newId(),
                  startDate: saved.date,
                  source: 'log_entry')
              : move.copyWith(
                  startDate: saved.date,
                  clearActualCycleLength: true,
                  clearBleedDuration: move.endDate == null,
                  bleedDurationDays:
                      move.endDate?.calendarDaysDifference(saved.date) == null
                          ? null
                          : move.endDate!.calendarDaysDifference(saved.date) +
                              1);
          await _validatePeriod(txn, period);
          addedPeriod = period;
          await txn.insert('period_history', period.toMap(),
              conflictAlgorithm: ConflictAlgorithm.replace);
          await _updateCycleGaps(txn);
        } else if (starts.isNotEmpty) {
          if (movePrevious != null || closePrevious != null) {
            throw StateError('Dates changed. Review your history.');
          }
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
      if (shortened != null) await _recordPeriodMutation(shortened!);
      await _recordPeriodMutation(addedPeriod!,
          previousStart: movePrevious?.startDate);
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

  static Future<void> deleteLogEntry(String id, {LogEntry? expected}) async {
    final rows = await _database.transaction((txn) async {
      final found =
          await txn.query('log_entries', where: 'id = ?', whereArgs: [id]);
      if (expected != null &&
          (found.length != 1 ||
              !mapEquals(
                  LogEntry.fromMap(found.single).toMap(), expected.toMap()))) {
        throw StateError('This log has changed. Review it before deleting.');
      }
      await txn.delete('log_entries', where: 'id = ?', whereArgs: [id]);
      return found;
    });
    for (final row in rows) {
      final dk = _rowDayKey(row['date'] as String?);
      if (dk.isNotEmpty) {
        await _recordLogTombstone(dk);
      }
    }
  }

  // â”€â”€ Clear All Data (full reset of ACTIVE account container only) â”€â”€â”€â”€â”€
  static Future<void> clearAllData() async {
    await _bumpStorageGeneration();
    final wipedScope = _activeScope;
    await pruneRecoveryPoints(wipedScope);
    if (wipedScope != _activeScope) throw StateError('Profile changed.');
    await _database.transaction((txn) async {
      await txn.execute('DROP TABLE IF EXISTS pending_restore');
      for (final table in ['log_entries', 'period_history', 'luna_memories']) {
        await txn.delete(table);
      }
    });
    await _clearScopedPreferencesOnly(wipedScope);
    if (wipedScope != guestScope) {
      await _removeRegistryEntry(wipedScope);
      final oldDb = _db;
      _db = null;
      if (oldDb != null && oldDb.isOpen) {
        await oldDb.close();
      }
      await _deleteDatabaseFile(wipedScope);
      await _activateScope(guestScope);
    } else {
      await _prefs?.remove('slot_spins_$_todayKey');
      _cachedMemories = const [];
      await invalidateDailyAiCaches();
    }
    chatSessionVersion.value++;
    customScienceVersion.value++;
  }

  /// Device-wide wipe: clears the active scope, all saved account containers,
  /// the guest container, registry entries, and local recovery_points JSON files.
  static Future<void> clearAllDeviceData({
    Directory? recoveryDirOverride,
  }) async {
    await _bumpStorageGeneration();
    final scopes = <String>{
      guestScope,
      _activeScope,
      ...listSavedAccountContainers().map((c) => c.scope),
    };
    for (final scope in scopes) {
      if (scope != _activeScope) {
        await removeLocalAccountContainer(scope);
      }
    }
    await clearAllData();
    await _prefs?.remove(_accountRegistryPrefsKey);
    await _prefs?.remove(_activeScopePrefsKey);
    try {
      final baseDir = recoveryDirOverride ??
          await getApplicationDocumentsDirectory()
              .timeout(const Duration(seconds: 2));
      final recoveryDir = Directory('${baseDir.path}/recovery_points');
      if (await recoveryDir.exists()) {
        await recoveryDir.delete(recursive: true);
      }
    } catch (_) {}
    chatSessionVersion.value++;
    customScienceVersion.value++;
  }

  static Future<void> _clearScopedPreferencesOnly(String scope) async {
    final prefs = _prefs;
    if (prefs == null) return;
    if (scope == guestScope) {
      for (final baseKey in _accountScopedKeys) {
        await prefs.remove(baseKey);
      }
      for (final k in prefs.getKeys().toList()) {
        if (k.startsWith('cloud_sync_base_v1_') ||
            k.startsWith('cloud_sync_base_v2_') ||
            k.startsWith('ai_cache_') ||
            k.startsWith('prescription_') ||
            k.startsWith('ai_req_count_') ||
            k.startsWith('slot_spins_') ||
            k == 'deepseek_api_key' ||
            k == kUnlimitedAiMode) {
          await prefs.remove(k);
        }
      }
      return;
    }
    final prefix = _prefPrefixForScope(scope);
    for (final k in prefs.getKeys().toList()) {
      if (k.startsWith(prefix)) {
        await prefs.remove(k);
      }
    }
  }

  static Future<void> _deleteDatabaseFile(String scope) async {
    if (scope == guestScope) return;
    try {
      final dbPath = path.join(await getDatabasesPath(), _dbFilenameForScope(scope));
      final f = File(dbPath);
      if (await f.exists()) {
        await f.delete();
      }
      final wal = File('$dbPath-wal');
      if (await wal.exists()) await wal.delete();
      final shm = File('$dbPath-shm');
      if (await shm.exists()) await shm.delete();
    } catch (_) {}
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
    dispatchContextVersion.value++;
  }

  static Future<void> replaceSnapshotRows(List<PeriodEntry> periods,
      List<LogEntry> logs, List<LunaMemoryEntry> memories, Map<String, Object> metadata,
      {Future<void> Function(Transaction)? validateBeforeWrite}) async {
    final generation = storageGeneration;
    void checkOwner() {
      if (generation != storageGeneration) {
        throw StateError('Active profile changed during restore.');
      }
    }
    await _database.transaction((txn) async {
      await validateBeforeWrite?.call(txn);
      checkOwner();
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
      checkOwner();
    });
    checkOwner();
    await _bumpStorageGeneration();
    await _finishPendingRestore();
    _cachedMemories = await getMemories(limit: 20, includeMeta: false);
    await invalidateDailyAiCaches();
    chatSessionVersion.value++;
    customScienceVersion.value++;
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
    final owner = activeScope;
    final db = _database;
    final table = await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type='table' AND name='pending_restore'");
    if (table.isEmpty) return;
    await _alignPendingProfileAnchor(db);
    final pending = await db.query('pending_restore', where: 'id = 1');
    if (pending.isEmpty) return;
    final values = jsonDecode(pending.single['metadata'] as String) as Map<String, dynamic>;
    for (final entry in values.entries) {
      final targetKey = _k(entry.key, owner);
      final value = entry.value;
      final bool ok;
      if (value is bool) {
        ok = await _prefs!.setBool(targetKey, value);
      } else if (value is int) {
        ok = await _prefs!.setInt(targetKey, value);
      } else if (value is num) {
        ok = await _prefs!.setInt(targetKey, value.toInt());
      } else {
        ok = await _prefs!.setString(targetKey, value.toString());
      }
      if (!ok) throw StateError('Could not restore local settings.');
    }
    await db.delete('pending_restore', where: 'id = 1');
  }

  // One database request for both halves of the undo snapshot. Separately
  // awaited reads can see different edits and double the platform round trips.
  static Future<({List<PeriodEntry> periods, List<LogEntry> logs})>
      readTurnRows() async {
    final batch = _database.batch()
      ..query('period_history', orderBy: 'start_date DESC')
      ..query('log_entries', orderBy: 'date DESC');
    final rows = await batch.apply();
    return (
      periods: (rows[0] as List)
          .cast<Map<String, Object?>>()
          .map(PeriodEntry.fromMap)
          .toList(),
      logs: (rows[1] as List)
          .cast<Map<String, Object?>>()
          .map(LogEntry.fromMap)
          .toList()
    );
  }

  static Future<Map<String, List<Map<String, Object?>>>> readSnapshotRows(
      {Transaction? transaction}) {
    Future<Map<String, List<Map<String, Object?>>>> read(Transaction txn) async =>
        {
          for (final table in ['period_history', 'log_entries', 'luna_memories'])
            table: await txn.query(table),
        };
    return transaction == null ? _database.transaction(read) : read(transaction);
  }

  static bool get onboardingComplete =>
      _prefs?.getBool(_k('onboarding_complete')) ?? false;

  static Future<void> setOnboardingComplete() async {
    await _prefs?.setBool(_k('onboarding_complete'), true);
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
      _prefs?.getString(_k('diet_preference')) ?? 'veg';

  static Future<void> setDietPreference(String preference) async {
    await _prefs?.setString(_k('diet_preference'), preference);
    await invalidateDailyAiCaches();
    dispatchContextVersion.value++;
    await recordSettingsMutation();
  }

  // â”€â”€ Daily Prescription Cache â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€
  static String? getCachedDailyPrescription(String key) {
    return _prefs
        ?.getString('prescription_${activeScope}_${storageGeneration}_$key');
  }

  static Future<void> cacheDailyPrescription(String key, String jsonStr) async {
    await _prefs?.setString(
        'prescription_${activeScope}_${storageGeneration}_$key', jsonStr);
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
    return _prefs?.getString(
        'ai_cache_${activeScope}_${storageGeneration}_${_todayKey}_$cacheKey');
  }

  static Future<void> cacheAiResponse(String cacheKey, String response) async {
    await _prefs?.setString(
        'ai_cache_${activeScope}_${storageGeneration}_${_todayKey}_$cacheKey',
        response);
  }

  // â”€â”€ Chat Session Persistence (Bug 10) â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€
  /// Saves the last Luna AI chat session (up to last 60 messages) so
  /// the conversation survives navigation away and app restarts.
  static Future<void> saveLastChatSession(
    List<Map<String, dynamic>> messages, {
    bool markDirty = true,
  }) async {
    final normalized = ChatHistoryService.migrateAndNormalize(messages);
    final trimmed = ChatHistoryService.trimPreservingWholeDays(
      normalized,
      maxMessages: ChatHistoryService.maxPersistedMessages,
    );
    await _prefs?.setString(_k('last_chat_session'), jsonEncode(trimmed));
    if (markDirty && trimmed.isNotEmpty) {
      await markCloudSyncDirty();
    }
    chatSessionVersion.value++;
  }

  static List<Map<String, dynamic>> getLastChatSession() {
    final json = _prefs?.getString(_k('last_chat_session'));
    if (json == null) return [];
    try {
      final list = jsonDecode(json) as List<dynamic>;
      final raw = list
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
      return ChatHistoryService.migrateAndNormalize(raw);
    } catch (_) {
      return [];
    }
  }

  static DateTime? getChatFreshAfter() {
    final raw = _prefs?.getString(_k('chat_fresh_after_v1'));
    if (raw == null || raw.isEmpty) return null;
    return DateTime.tryParse(raw);
  }

  static Future<void> setChatFreshAfter(DateTime? dt) async {
    if (dt == null) {
      await _prefs?.remove(_k('chat_fresh_after_v1'));
    } else {
      await _prefs?.setString(_k('chat_fresh_after_v1'), dt.toIso8601String());
    }
  }

  static Future<void> clearLastChatSession({bool markDirty = true}) async {
    final hadChat =
        _prefs?.getString(_k('last_chat_session'))?.isNotEmpty ?? false;
    await _prefs?.remove(_k('last_chat_session'));
    if (markDirty && hadChat) {
      await markCloudSyncDirty();
    }
    chatSessionVersion.value++;
  }

  // ── User-Curated Science Tiles (per-account) ────────────────────────────
  static List<ScienceTopicCardData> getCustomScienceTiles() {
    final rawJson = _prefs?.getString(_k('custom_science_tiles'));
    if (rawJson == null || rawJson.trim().isEmpty) return const [];
    try {
      final list = jsonDecode(rawJson) as List<dynamic>;
      return list
          .whereType<Map>()
          .map((e) => ScienceTopicCardData.fromCustomMap(Map<String, dynamic>.from(e)))
          .where((t) => t.question.trim().isNotEmpty && t.summary.trim().isNotEmpty)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  static Future<void> saveCustomScienceTiles(
    List<ScienceTopicCardData> tiles, {
    bool markDirty = true,
  }) async {
    final encoded = jsonEncode(tiles.map((t) => t.toCustomMap()).toList());
    await _prefs?.setString(_k('custom_science_tiles'), encoded);
    if (markDirty) {
      await markCloudSyncDirty();
    }
    customScienceVersion.value++;
  }

  static Future<bool> addCustomScienceTile(ScienceTopicCardData tile) async {
    final current = [...getCustomScienceTiles()];
    final dup = ScienceLibraryService.findDuplicateTopicTitle(
      tile.question,
      existingCustom: current,
    );
    if (dup != null) return false;
    current.insert(0, tile);
    await saveCustomScienceTiles(current);
    final verified = getCustomScienceTiles().any((t) => t.id == tile.id);
    if (!verified) {
      throw StateError('Failed to persist custom Science topic.');
    }
    return true;
  }

  /// Idempotently seeds a Science tab Q&A exchange into persisted chat history
  /// under today's local thread without duplicating on repeated taps.
  static Future<bool> seedScienceExchangeInChat({
    required String turnId,
    required String question,
    required String answer,
    DateTime? at,
  }) async {
    final q = question.trim();
    final a = answer.trim();
    if (q.isEmpty || a.isEmpty) return false;
    final current = [...getLastChatSession()];
    final alreadySeeded = current.any(
      (m) => m['scienceSeed'] == true && m['turnId']?.toString() == turnId,
    );
    if (alreadySeeded) return false;

    final now = at ?? DateTime.now();
    current.addAll([
      {
        'text': q,
        'isUser': true,
        'time': now.toIso8601String(),
        'turnId': turnId,
        'deliveryState': 'sent',
        'actionsExecuted': true,
        'scienceSeed': true,
      },
      {
        'text': a,
        'isUser': false,
        'time': now.add(const Duration(milliseconds: 1)).toIso8601String(),
        'turnId': turnId,
        'deliveryState': 'sent',
        'actionsExecuted': true,
        'scienceSeed': true,
      },
    ]);
    await saveLastChatSession(current, markDirty: true);
    return true;
  }

  static Future<void> deleteCustomScienceTile(String id) async {
    final current = getCustomScienceTiles();
    final updated = current.where((t) => t.id != id).toList();
    if (updated.length == current.length) return;
    await saveCustomScienceTiles(updated);
  }

  // ── Period History ────────────────────────────────────────────────────────
  static Future<void> _checkPeriod(
      Transaction txn, PeriodEntry expected) async {
    final rows = await txn
        .query('period_history', where: 'id = ?', whereArgs: [expected.id]);
    if (rows.length != 1 ||
        !mapEquals(
            PeriodEntry.fromMap(rows.single).toMap(), expected.toMap())) {
      throw StateError('Period dates changed. Please review them again.');
    }
  }

  static Future<PeriodEntry?> _splitAt(
      Transaction txn, PeriodEntry? previous, DateTime start) async {
    if (previous == null) return null;
    await _checkPeriod(txn, previous);
    if (!start.isAfter(previous.startDate) ||
        previous.endDate == null ||
        start.isAfter(previous.endDate!)) {
      throw StateError('The recorded overlap changed. Review the dates again.');
    }
    final shortened = previous.copyWith(
        endDate: start.addCalendarDays(-1),
        bleedDurationDays: start.calendarDaysDifference(previous.startDate),
        isUserSpecifiedDuration: true);
    await txn.update('period_history', shortened.toMap(),
        where: 'id = ?', whereArgs: [previous.id]);
    return shortened;
  }

  /// Explicit corrections may move one record. A conflicting date never replaces another record.
  static Future<void> _validatePeriod(
      Transaction txn, PeriodEntry candidate) async {
    final today = CycleEngine.currentNow().toCalendarDate();
    final start = candidate.startDate.toCalendarDate();
    final end = candidate.endDate?.toCalendarDate() ?? start;
    if (start.isAfter(today) || end.isAfter(today)) {
      throw StateError('Future dates are for estimates only.');
    }
    final rows = await txn
        .query('period_history', where: 'id <> ?', whereArgs: [candidate.id]);
    for (final row in rows) {
      final other = PeriodEntry.fromMap(row);
      if (!other.startDate.isAfter(end) &&
          !(other.endDate ?? other.startDate).isBefore(start)) {
        throw StateError(
            'This overlaps a recorded period. Review the dates first.');
      }
    }
  }

  static Future<void> savePeriodEntry(PeriodEntry entry, {
    PeriodEntry? closePrevious,
    bool markStart = false, DateTime? previousStart, bool addOnly = false,
    PeriodEntry? expected,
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
    PeriodEntry? shortened;
    var saved = false;
    await _database.transaction((txn) async {
      if (expected != null) await _checkPeriod(txn, expected);
      final sameDay = await _queryPeriodsForDay(txn, normalized.startDate,
          excludeId: normalized.id);
      if (sameDay.isNotEmpty) {
        if (addOnly) return;
        throw StateError('A period already starts on this date.');
      }
      shortened = await _splitAt(txn, closePrevious, normStart);
      if (markStart || expected != null) {
        await _validatePeriod(txn, normalized);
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
      if (shortened != null) await _recordPeriodMutation(shortened!);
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
    if (_db == null || _prefs!.getBool(_k('legacy_starts_migrated')) == true) {
      return;
    }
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
      await _prefs!.setBool(_k('legacy_starts_migrated'), true);
    }
  }

  static bool isCycleLengthUnknown() {
    return _prefs?.getBool(_k('cycle_length_unknown')) ?? false;
  }

  static Future<void> setCycleLengthUnknown(bool unknown) async {
    final prefs = _prefs ?? await SharedPreferences.getInstance();
    await prefs.setBool(_k('cycle_length_unknown'), unknown);
    await recordSettingsMutation();
  }

  static bool get learnedCycle => _prefs?.getBool(_k('cycle_learned')) ?? false;
  static bool get learnedPeriod =>
      _prefs?.getBool(_k('period_learned')) ?? false;

  static Future<void> setCycleLengthCalibrated({bool learned = false}) async {
    await _prefs?.setBool(_k('cycle_learned'), learned);
    await _prefs?.setBool(_k('cycle_length_unknown'), false);
    await recordSettingsMutation();
  }

  static bool isPeriodLengthUnknown() {
    return _prefs?.getBool(_k('period_length_unknown')) ?? false;
  }

  static Future<void> setPeriodLengthUnknown(bool unknown) async {
    final prefs = _prefs ?? await SharedPreferences.getInstance();
    await prefs.setBool(_k('period_length_unknown'), unknown);
    await recordSettingsMutation();
  }

  static Future<void> setPeriodLengthCalibrated({bool learned = false}) async {
    await _prefs?.setBool(_k('period_learned'), learned);
    await _prefs?.setBool(_k('period_length_unknown'), false);
    await recordSettingsMutation();
  }

  // ── Persistent Notification & Refinement Preferences ─────────────────────
  static const List<String> notificationBoolKeys = [
    'notif_daily_checkin',
    'notif_period_soon',
    'notif_phase_change',
    'notif_pms',
  ];

  static Future<bool> getNotificationBool(
    String key, {
    bool defaultValue = true,
  }) async {
    final prefs = _prefs ?? await SharedPreferences.getInstance();
    return prefs.getBool(_k(key)) ?? defaultValue;
  }

  static Future<int> getNotificationInt(
    String key, {
    required int defaultValue,
  }) async {
    final prefs = _prefs ?? await SharedPreferences.getInstance();
    return prefs.getInt(_k(key)) ?? defaultValue;
  }

  static Future<void> setNotificationBool(String key, bool value) async {
    final prefs = _prefs ?? await SharedPreferences.getInstance();
    await prefs.setBool(_k(key), value);
    await recordSettingsMutation();
  }

  static Future<void> setNotificationInt(String key, int value) async {
    final prefs = _prefs ?? await SharedPreferences.getInstance();
    await prefs.setInt(_k(key), value);
    await recordSettingsMutation();
  }

  static Map<String, dynamic> getNotificationPreferencesMap() => {
        'notif_daily_checkin':
            _prefs?.getBool(_k('notif_daily_checkin')) ?? true,
        'notif_period_soon': _prefs?.getBool(_k('notif_period_soon')) ?? true,
        'notif_phase_change': _prefs?.getBool(_k('notif_phase_change')) ?? true,
        'notif_pms': _prefs?.getBool(_k('notif_pms')) ?? true,
        'notif_daily_hour': _prefs?.getInt(_k('notif_daily_hour')) ?? 20,
        'notif_daily_minute': _prefs?.getInt(_k('notif_daily_minute')) ?? 0,
      };

  static int? _parsePrefInt(Object? raw) {
    if (raw is int) return raw;
    if (raw is num) return raw.toInt();
    if (raw is String) return int.tryParse(raw.trim());
    return null;
  }

  static Map<String, int> getRefinementPreferencesMap() {
    final count = _parsePrefInt(_prefs?.get(_k('cycle_refinement_count'))) ?? 0;
    final lastLen = _parsePrefInt(_prefs?.get(_k('last_refined_cycle_length')));
    return {
      'cycle_learned': learnedCycle ? 1 : 0,
      'period_learned': learnedPeriod ? 1 : 0,
      'cycle_refinement_count': count,
      if (lastLen != null) 'last_refined_cycle_length': lastLen,
    };
  }

  static Map<String, Object> metadataEntriesForNotifications(
    Map<String, dynamic>? raw,
  ) {
    if (raw == null) return const {};
    final out = <String, Object>{};
    for (final key in notificationBoolKeys) {
      if (raw[key] is bool) out[key] = raw[key] as bool;
    }
    if (raw['notif_daily_hour'] is num) {
      out['notif_daily_hour'] = (raw['notif_daily_hour'] as num).toInt().clamp(0, 23);
    }
    if (raw['notif_daily_minute'] is num) {
      out['notif_daily_minute'] =
          (raw['notif_daily_minute'] as num).toInt().clamp(0, 59);
    }
    return out;
  }

  static Map<String, Object> metadataEntriesForRefinement(
    Map<String, dynamic>? raw,
  ) {
    if (raw == null) return const {};
    final out = <String, Object>{};
    for (final key in ['cycle_learned', 'period_learned']) {
      out[key] = raw[key] == 1;
    }
    if (raw['cycle_refinement_count'] is num) {
      out['cycle_refinement_count'] =
          (raw['cycle_refinement_count'] as num).toInt();
    }
    if (raw['last_refined_cycle_length'] is num) {
      out['last_refined_cycle_length'] =
          (raw['last_refined_cycle_length'] as num).toInt();
    }
    return out;
  }

  // ── Luna Intimate Memory (VISION Pillar One) ─────────────────────────────
  static Future<void> saveMemory(LunaMemoryEntry memory) async {
    await _database.insert(
      'luna_memories',
      memory.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    await _recordMemoryMutation(memory.id);
    if (memory.category != 'communication_meta') {
      _cachedMemories = [
        memory,
        ..._cachedMemories.where((m) => m.id != memory.id),
      ].take(20).toList();
      await invalidateDailyAiCaches();
      dispatchContextVersion.value++;
    }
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
    int? limit = 40,
    bool includeMeta = true,
  }) async {
    if (_db == null) return [];
    try {
      final maps = await _db!.query(
        'luna_memories',
        where: includeMeta
            ? null
            : "LOWER(TRIM(COALESCE(category, ''))) NOT IN ('communication_meta', 'comm_meta') "
                "AND LOWER(TRIM(COALESCE(category, ''))) NOT LIKE 'communication_meta%' "
                "AND TRIM(COALESCE(content, '')) != ''",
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
    _cachedMemories = _cachedMemories.where((m) => m.id != id).toList();
    await invalidateDailyAiCaches();
    dispatchContextVersion.value++;
  }

  static Future<void> clearMemories() async {
    await _database.delete('luna_memories');
    _cachedMemories = const [];
    await invalidateDailyAiCaches();
    dispatchContextVersion.value++;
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
    final raw = _prefs?.getString(_k(_syncMetaPrefsKey));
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

  static String? getLastSyncedBaselineJson() =>
      _prefs?.getString(_k('last_synced_baseline_v1'));

  static Future<void> saveLastSyncedBaselineJson(String raw) async {
    await _prefs?.setString(_k('last_synced_baseline_v1'), raw);
  }

  static Future<void> saveSyncMeta(Map<String, dynamic> meta) async {
    await _prefs?.setString(_k(_syncMetaPrefsKey), jsonEncode(meta));
  }

  static bool hasPendingCloudSync() =>
      _prefs?.getBool(_k(_syncDirtyPrefsKey)) ?? false;

  static Future<void> markCloudSyncDirty() async {
    await _prefs?.setBool(_k(_syncDirtyPrefsKey), true);
  }

  static Future<void> clearCloudSyncDirty() async {
    await _prefs?.setBool(_k(_syncDirtyPrefsKey), false);
  }

  static Future<void> recordSettingsMutation() async {
    if (_prefs == null) return;
    await _recordProfileMutation();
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
    return _prefs?.getString(_k('cloud_sync_id'));
  }

  static Future<void> setCloudSyncId(String id) async {
    final trimmed = id.trim();
    if (trimmed.isEmpty) {
      await _prefs?.remove(_k('cloud_sync_id'));
    } else {
      await _prefs?.setString(_k('cloud_sync_id'), trimmed);
    }
  }

  static Future<void> clearCloudSyncId() async {
    await _prefs?.remove(_k('cloud_sync_id'));
  }

  static DateTime? get lastVerifiedBackup => isGoogleVaultEnabled
      ? DateTime.tryParse(
          _prefs?.getString(_k('google_vault_last_verified_at')) ?? '')
      : (getCloudSyncId()?.isNotEmpty == true ? getLastCloudSyncTime() : null);
  static DateTime? getLastCloudSyncTime() {
    final str = _prefs?.getString(_k('last_cloud_sync_time'));
    if (str == null) return null;
    return DateTime.tryParse(str);
  }

  static Future<void> setLastCloudSyncTime(DateTime time) async {
    await _prefs?.setString(_k('last_cloud_sync_time'), time.toIso8601String());
  }

  static Future<void> clearLastCloudSyncTime() async {
    await _prefs?.remove(_k('last_cloud_sync_time'));
  }

  // ── Scoped Vault & Multi-Account Container Helpers ───────────────────────
  static String? getScopedString(String key, [String? scope]) =>
      _prefs?.get(_k(key, scope))?.toString();

  static Future<void> setScopedString(
    String key,
    String value, [
    String? scope,
  ]) async {
    await _prefs?.setString(_k(key, scope), value);
  }

  static int? getScopedInt(String key, [String? scope]) =>
      _parsePrefInt(_prefs?.get(_k(key, scope)));

  static Future<void> setScopedInt(
    String key,
    int value, [
    String? scope,
  ]) async {
    await _prefs?.setInt(_k(key, scope), value);
  }

  static Future<void> removeScopedKey(String key, [String? scope]) async {
    await _prefs?.remove(_k(key, scope));
  }

  static bool get isGoogleVaultEnabled =>
      _prefs?.getBool(_k('google_vault_enabled')) ?? false;

  static String? get googleVaultUid =>
      isGoogleVaultEnabled ? _prefs?.getString(_k('google_vault_uid')) : null;

  static String? get googleVaultEmail =>
      isGoogleVaultEnabled ? _prefs?.getString(_k('google_vault_email')) : null;

  static bool hasExplicitCloudOptIn() {
    if (isGoogleVaultEnabled && (googleVaultUid?.isNotEmpty ?? false)) {
      return true;
    }
    return getCloudSyncId()?.trim().isNotEmpty ?? false;
  }

  static Future<void> setGoogleVaultBinding({
    required String uid,
    String? email,
    String? displayName,
  }) async {
    final cleanUid = uid.trim();
    final scope = uidScope(cleanUid);
    await _prefs?.setBool(_k('google_vault_enabled', scope), true);
    await _prefs?.setString(_k('google_vault_uid', scope), cleanUid);
    if (email != null && email.trim().isNotEmpty) {
      await _prefs?.setString(_k('google_vault_email', scope), email.trim());
    }
    await upsertSavedAccountContainer(
      AccountContainerInfo(
        scope: scope,
        uid: cleanUid,
        email: email?.trim(),
        displayName: displayName?.trim(),
        lastActiveAt: DateTime.now().toUtc(),
        lastBackedUpAt: getLastCloudSyncTime(),
      ),
    );
  }

  static Future<void> clearGoogleVaultBinding({String? scope}) async {
    final target = scope ?? _activeScope;
    await _prefs?.setBool(_k('google_vault_enabled', target), false);
    await _prefs?.remove(_k('google_vault_uid', target));
    await _prefs?.remove(_k('google_vault_email', target));
    await _prefs?.setString(_k('google_vault_sync_status', target), 'savedLocally');
    await _prefs?.remove(_k('google_vault_last_error', target));

    final existing = listSavedAccountContainers();
    final updated = <AccountContainerInfo>[];
    bool changed = false;
    for (final c in existing) {
      if (c.scope == target && (c.uid != null || c.email != null)) {
        updated.add(
          AccountContainerInfo(
            scope: c.scope,
            uid: null,
            email: null,
            displayName: c.displayName,
            lastActiveAt: DateTime.now().toUtc(),
            lastBackedUpAt: c.lastBackedUpAt,
          ),
        );
        changed = true;
      } else {
        updated.add(c);
      }
    }
    if (changed) {
      await _saveAccountRegistry(updated);
    }
    dispatchContextVersion.value++;
  }

  static String getVaultSyncStateName() =>
      _prefs?.getString(_k('google_vault_sync_status')) ??
      (isGoogleVaultEnabled
          ? (hasPendingCloudSync() ? 'waitingToSync' : 'backedUp')
          : 'savedLocally');

  static String? getVaultLastError() =>
      _prefs?.getString(_k('google_vault_last_error'));

  static Future<void> setVaultSyncStatus({
    required String statusName,
    String? errorMessage,
    DateTime? verifiedAt,
  }) async {
    await _prefs?.setString(_k('google_vault_sync_status'), statusName);
    if (errorMessage != null && errorMessage.isNotEmpty) {
      await _prefs?.setString(_k('google_vault_last_error'), errorMessage);
    } else {
      await _prefs?.remove(_k('google_vault_last_error'));
    }
    if (verifiedAt != null) {
      await _prefs?.setString(
        _k('google_vault_last_verified_at'),
        verifiedAt.toUtc().toIso8601String(),
      );
      await upsertSavedAccountContainer(
        AccountContainerInfo(
          scope: _activeScope,
          uid: googleVaultUid,
          email: googleVaultEmail,
          displayName: getProfile()?.name,
          lastActiveAt: DateTime.now().toUtc(),
          lastBackedUpAt: verifiedAt.toUtc(),
        ),
      );
    }
  }

  static List<AccountContainerInfo> listSavedAccountContainers() {
    final raw = _prefs?.getString(_accountRegistryPrefsKey);
    final entries = <AccountContainerInfo>[];
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw) as List<dynamic>;
        for (final item in decoded) {
          if (item is Map) {
            entries.add(
              AccountContainerInfo.fromMap(Map<String, dynamic>.from(item)),
            );
          }
        }
      } catch (_) {}
    }
    if (!entries.any((e) => e.scope == guestScope) &&
        (_prefs?.containsKey('user_profile') ?? false)) {
      entries.insert(
        0,
        AccountContainerInfo(
          scope: guestScope,
          displayName: getProfile()?.name,
        ),
      );
    }
    return entries;
  }

  static Future<void> _saveAccountRegistry(
      List<AccountContainerInfo> list) async {
    await _prefs?.setString(
      _accountRegistryPrefsKey,
      jsonEncode(list.map((e) => e.toMap()).toList()),
    );
  }

  static Future<void> upsertSavedAccountContainer(
      AccountContainerInfo info) async {
    final list = listSavedAccountContainers();
    final idx = list.indexWhere((e) => e.scope == info.scope);
    if (idx >= 0) {
      final existing = list[idx];
      list[idx] = AccountContainerInfo(
        scope: info.scope,
        uid: info.uid ?? existing.uid,
        email: info.email ?? existing.email,
        displayName: info.displayName ?? existing.displayName,
        lastActiveAt: info.lastActiveAt ?? existing.lastActiveAt,
        lastBackedUpAt: info.lastBackedUpAt ?? existing.lastBackedUpAt,
      );
    } else {
      list.add(info);
    }
    await _saveAccountRegistry(list);
  }

  static Future<void> _removeRegistryEntry(String scope) async {
    final list = listSavedAccountContainers()
        .where((e) => e.scope != scope)
        .toList();
    await _saveAccountRegistry(list);
  }

  /// Switches the active isolated SQLite + SharedPreferences container without
  /// overwriting or deleting any other account's saved local history.
  static Future<void> switchAccountScope(
    String targetScope, {
    String? uid,
    String? email,
    String? displayName,
  }) async {
    if (_activeScope == targetScope) return;
    await _bumpStorageGeneration();
    _lastSyncMicros = 0;
    await invalidateDailyAiCaches();
    await _activateScope(targetScope);
    await upsertSavedAccountContainer(
      AccountContainerInfo(
        scope: _activeScope,
        uid: uid ?? googleVaultUid,
        email: email ?? googleVaultEmail,
        displayName: displayName ?? getProfile()?.name,
        lastActiveAt: DateTime.now().toUtc(),
      ),
    );
    chatSessionVersion.value++;
    customScienceVersion.value++;
  }

  /// Non-destructively copies the active container's full dataset into [targetScope]
  /// (e.g., when a guest connects Google for the first time without losing source history).
  static Future<void> copyActiveContainerToScope(
    String targetScope, {
    String? uid,
    String? email,
    String? displayName,
  }) async {
    final sourceScope = _activeScope;
    if (sourceScope == targetScope) return;
    final rows = await readSnapshotRows();
    final periods = rows['period_history']!.map(PeriodEntry.fromMap).toList();
    final logs = rows['log_entries']!.map(LogEntry.fromMap).toList();
    final memories = rows['luna_memories']!.map(LunaMemoryEntry.fromMap).toList();
    final profile = getProfile();
    final chat = getLastChatSession();
    final customScience = getCustomScienceTiles().map((e) => e.toCustomMap()).toList();
    final syncMeta = getSyncMeta();
    final notif = getNotificationPreferencesMap();
    final refinement = getRefinementPreferencesMap();
    final metadata = <String, Object>{
      if (profile != null) 'user_profile': jsonEncode(profile.toMap()),
      'cycle_length_unknown': isCycleLengthUnknown(),
      'period_length_unknown': isPeriodLengthUnknown(),
      'onboarding_complete': onboardingComplete,
      'legacy_starts_migrated': true,
      'diet_preference': dietPreference,
      'last_chat_session': jsonEncode(chat),
      'custom_science_tiles': jsonEncode(customScience),
      'sync_meta_v1': jsonEncode(syncMeta),
      'cloud_sync_dirty': hasPendingCloudSync(),
      ...metadataEntriesForNotifications(notif),
      ...metadataEntriesForRefinement(refinement),
    };
    await switchAccountScope(
      targetScope,
      uid: uid,
      email: email,
      displayName: displayName ?? profile?.name,
    );
    await replaceSnapshotRows(periods, logs, memories, metadata);
    if (uid != null && uid.trim().isNotEmpty) {
      await setGoogleVaultBinding(
        uid: uid,
        email: email,
        displayName: displayName ?? profile?.name,
      );
    }
  }

  /// Removes only the specified local account container while leaving other local
  /// accounts and Cloud Vault intact. If deleting the active non-guest container,
  /// cleanly switches back to [guestScope].
  // Only attribute a legacy recovery file when the payload identifies its
  // owner. Unattributed files are included in a full device reset only.
  static Future<void> pruneRecoveryPoints(String scope,
      {Directory? directory, int keep = 0}) async {
    if (directory == null) {
      try {
        final base = await getApplicationDocumentsDirectory()
            .timeout(const Duration(seconds: 2));
        directory = Directory('${base.path}/recovery_points');
      } catch (_) {
        if (Platform.isAndroid) rethrow;
        return;
      }
    }
    if (!await directory.exists()) return;
    final owned = <File>[];
    await for (final file in directory.list(followLinks: false)) {
      if (file is! File ||
          !RegExp(r'^pre_merge_\d+\.json$').hasMatch(path.basename(file.path))) {
        continue;
      }
      try {
        final data = jsonDecode(await file.readAsString());
        if (data is Map && data['account_key'] == scope) owned.add(file);
      } on FormatException {
        continue;
      }
    }
    owned.sort((a, b) => b.path.compareTo(a.path));
    for (final file in owned.skip(keep)) {
      if (await file.exists()) await file.delete();
    }
  }

  static Future<void> removeLocalAccountContainer(String targetScope) async {
    if (targetScope != _activeScope) await pruneRecoveryPoints(targetScope);
    if (targetScope == guestScope) {
      if (_activeScope != guestScope) {
        await _clearScopedPreferencesOnly(guestScope);
        final guestDb = await _openDatabaseForScope(guestScope);
        try {
          await guestDb.transaction((txn) async {
            await txn.execute('DROP TABLE IF EXISTS pending_restore');
            for (final t in ['log_entries', 'period_history', 'luna_memories']) {
              await txn.delete(t);
            }
          });
        } finally {
          await guestDb.close();
        }
        await _removeRegistryEntry(guestScope);
      } else {
        await clearAllData();
      }
      return;
    }

    if (_activeScope == targetScope) {
      await clearAllData();
      return;
    }
    await _clearScopedPreferencesOnly(targetScope);
    await _deleteDatabaseFile(targetScope);
    await _removeRegistryEntry(targetScope);
  }
}
