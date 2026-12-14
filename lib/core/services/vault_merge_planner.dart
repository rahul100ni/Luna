import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart' show Transaction;
import '../models/log_entry.dart';
import '../models/luna_memory_entry.dart';
import '../models/period_entry.dart';
import '../models/user_profile.dart';
import 'cycle_engine.dart';
import 'chat_history_service.dart';
import 'storage_service.dart';

class VaultSnapshotData {
  final UserProfile profile;
  final List<PeriodEntry> periods;
  final List<LogEntry> logs;
  final List<LunaMemoryEntry> memories;
  final bool unknownCycle;
  final bool unknownPeriod;
  final String dietPreference;
  final bool onboardingComplete;
  final List<Map<String, dynamic>> chatSession;
  final List<Map<String, dynamic>> customScienceTiles;
  final Map<String, dynamic> syncMeta;
  final Map<String, dynamic> notifications;
  final Map<String, int> refinement;
  final DateTime? updatedAt;
  final String? digestOverride;

  const VaultSnapshotData({
    required this.profile,
    required this.periods,
    required this.logs,
    required this.memories,
    required this.unknownCycle,
    required this.unknownPeriod,
    required this.dietPreference,
    required this.onboardingComplete,
    required this.chatSession,
    this.customScienceTiles = const [],
    required this.syncMeta,
    required this.notifications,
    required this.refinement,
    this.updatedAt,
    this.digestOverride,
  });

  bool get hasSubstantiveData =>
      periods.isNotEmpty ||
      logs.isNotEmpty ||
      memories.isNotEmpty ||
      ChatHistoryService.hasGenuineUserTurn(chatSession) ||
      customScienceTiles.isNotEmpty;

  static Future<VaultSnapshotData?> captureLocal({Transaction? transaction}) async {
    final owner = StorageService.storageGeneration;
    final tables = await StorageService.readSnapshotRows(transaction: transaction);
    final profile = StorageService.getProfile();
    if (profile == null) return null;
    if (owner != StorageService.storageGeneration) {
      throw StateError('Profile changed.');
    }
    final periods = tables['period_history']!.map(PeriodEntry.fromMap).toList();
    final logs = tables['log_entries']!.map(LogEntry.fromMap).toList();
    final memories =
        tables['luna_memories']!.map(LunaMemoryEntry.fromMap).toList();
    return VaultSnapshotData(
      profile: profile,
      periods: periods,
      logs: logs,
      memories: memories,
      unknownCycle: StorageService.isCycleLengthUnknown(),
      unknownPeriod: StorageService.isPeriodLengthUnknown(),
      dietPreference: StorageService.dietPreference,
      onboardingComplete: StorageService.onboardingComplete,
      chatSession: StorageService.getLastChatSession(),
      customScienceTiles: StorageService.getCustomScienceTiles()
          .map((e) => e.toCustomMap())
          .toList(),
      syncMeta: StorageService.getSyncMeta(),
      notifications: StorageService.getNotificationPreferencesMap(),
      refinement: StorageService.getRefinementPreferencesMap(),
      updatedAt: StorageService.getLastCloudSyncTime()?.toUtc(),
    );
  }

  String get revision => jsonEncode(toVaultPayload(
        accountKey: '',
        displayId: '',
        timestampUtc: DateTime.utc(2000),
      ));
  Map<String, dynamic> toVaultPayload({
    required String accountKey,
    required String displayId,
    required DateTime timestampUtc,
    int schemaVersion = 6,
    List<Map<String, dynamic>> auditTrail = const [],
  }) {
    final periodRows = periods.map((p) => p.toMap()).toList();
    final logRows = logs.map((l) => l.toMap()).toList();
    final memoryRows = memories.map((m) => m.toMap()).toList();
    final effectiveTrail = auditTrail.isNotEmpty
        ? auditTrail
        : [
            {
              'timestamp': timestampUtc.toIso8601String(),
              'event': 'vault_snapshot',
              'periods_count': periodRows.length,
              'logs_count': logRows.length,
              'memories_count': memoryRows.length,
              'chat_count': chatSession.length,
            }
          ];
    return {
      'account_key': accountKey,
      'display_id': displayId,
      'updated_at': timestampUtc.toIso8601String(),
      'schema_version': schemaVersion,
      'sync_meta': syncMeta,
      'absolute_ground_truth': {
        'period_history': periodRows,
        'log_entries': logRows,
        'baseline': {
          'average_cycle_length': profile.averageCycleLength,
          'average_period_length': profile.averagePeriodLength,
          'is_cycle_length_unknown': unknownCycle,
          'is_period_length_unknown': unknownPeriod,
          'diet_preference': dietPreference,
          'refinement': refinement,
        },
        'audit_trail': effectiveTrail,
        'last_synced_at': timestampUtc.toIso8601String(),
      },
      'full_companion_snapshot': {
        'profile': profile.toMap(),
        'memories': memoryRows,
        'settings': {
          'onboarding_complete': onboardingComplete,
          'diet_preference': dietPreference,
          'notifications': notifications,
        },
        'chat_session': chatSession,
        if (customScienceTiles.isNotEmpty)
          'custom_science_tiles': customScienceTiles,
        'snapshot_at': timestampUtc.toIso8601String(),
      },
    };
  }

  static VaultSnapshotData parseVaultPayload(Map<String, dynamic> data) {
    final schemaVersion = data['schema_version'];
    if (schemaVersion != 5 && schemaVersion != 6) {
      throw const FormatException('Unsupported backup schema version.');
    }
    final absolute = Map<String, dynamic>.from(data['absolute_ground_truth'] as Map);
    final snapshot = Map<String, dynamic>.from(data['full_companion_snapshot'] as Map);
    final baseline = Map<String, dynamic>.from(absolute['baseline'] as Map? ?? const {});
    final settings = Map<String, dynamic>.from(snapshot['settings'] as Map? ?? const {});
    final rawProfile = UserProfile.fromMap(
      Map<String, dynamic>.from(snapshot['profile'] as Map),
    );
    if (rawProfile.id.trim().isEmpty ||
        rawProfile.name.trim().isEmpty ||
        rawProfile.averageCycleLength < 1 ||
        rawProfile.averageCycleLength > 180 ||
        rawProfile.averagePeriodLength < 1 ||
        rawProfile.averagePeriodLength > 30) {
      throw const FormatException('Invalid profile metadata in backup.');
    }

    final periods = ((absolute['period_history'] as List?) ?? const [])
        .map((e) => PeriodEntry.fromMap(Map<String, dynamic>.from(e as Map)))
        .toList();
    for (final p in periods) {
      if (p.id.trim().isEmpty) {
        throw const FormatException('Invalid period ID in backup.');
      }
      if (p.endDate != null &&
          p.endDate!.toCalendarDate().isBefore(p.startDate.toCalendarDate())) {
        throw const FormatException('Invalid period date span in backup.');
      }
    }
    periods.sort(
      (a, b) => b.startDate.toCalendarDate().compareTo(a.startDate.toCalendarDate()),
    );
    final alignedProfile = periods.isNotEmpty
        ? rawProfile.copyWith(lastPeriodStart: periods.first.startDate.toCalendarDate())
        : rawProfile;

    final logs = ((absolute['log_entries'] as List?) ?? const [])
        .map((e) => LogEntry.fromMap(Map<String, dynamic>.from(e as Map)))
        .toList();
    for (final l in logs) {
      if (l.id.trim().isEmpty) {
        throw const FormatException('Invalid log ID in backup.');
      }
    }

    final memories = ((snapshot['memories'] as List?) ?? const [])
        .map((e) => LunaMemoryEntry.fromMap(Map<String, dynamic>.from(e as Map)))
        .toList();
    for (final m in memories) {
      if (m.id.trim().isEmpty) {
        throw const FormatException('Invalid memory ID in backup.');
      }
    }

    final chat = ((snapshot['chat_session'] as List?) ?? const [])
        .map((e) => Map<String, dynamic>.from(e as Map))
        .toList();
    final customScience = ((snapshot['custom_science_tiles'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();

    final rawNotif = settings['notifications'];
    final notif = rawNotif is Map
        ? Map<String, dynamic>.from(rawNotif)
        : const <String, dynamic>{};

    final rawRefinement = baseline['refinement'];
    final refinement = <String, int>{};
    if (rawRefinement is Map) {
      rawRefinement.forEach((k, v) {
        if (v is num) refinement[k.toString()] = v.toInt();
      });
    }

    final updatedAtRaw = data['updated_at']?.toString() ??
        snapshot['snapshot_at']?.toString() ??
        absolute['last_synced_at']?.toString();
    final updatedAt =
        updatedAtRaw != null ? DateTime.tryParse(updatedAtRaw)?.toUtc() : null;

    return VaultSnapshotData(
      profile: alignedProfile,
      periods: periods,
      logs: logs,
      memories: memories,
      unknownCycle: baseline['is_cycle_length_unknown'] as bool? ?? false,
      unknownPeriod: baseline['is_period_length_unknown'] as bool? ?? false,
      dietPreference: settings['diet_preference'] as String? ??
          baseline['diet_preference'] as String? ??
          'veg',
      onboardingComplete: settings['onboarding_complete'] as bool? ?? true,
      chatSession: chat,
      customScienceTiles: customScience,
      syncMeta: data['sync_meta'] is Map
          ? Map<String, dynamic>.from(data['sync_meta'] as Map)
          : const <String, dynamic>{},
      notifications: notif,
      refinement: refinement,
      updatedAt: updatedAt,
    );
  }
}

enum VaultConflictKind {
  periodStartOverlap,
  periodEndConflict,
  dailyObservationConflict,
  deleteVsEdit,
  memoryConflict,
  profileConflict,
}

enum VaultConflictChoice {
  keepLocal,
  useIncoming,
  mergeCombine,
}

class VaultConflict {
  final String id;
  final VaultConflictKind kind;
  final String title;
  final String description;
  final String localLabel;
  final String incomingLabel;
  final String? dayKey;
  final bool supportsCombine;

  const VaultConflict({
    required this.id,
    required this.kind,
    required this.title,
    required this.description,
    required this.localLabel,
    required this.incomingLabel,
    this.dayKey,
    this.supportsCombine = false,
  });
}

class VaultMergePlan {
  final VaultSnapshotData? baseline;
  final int generation;
  final VaultSnapshotData local;
  final VaultSnapshotData incoming;
  final List<VaultConflict> conflicts;
  final int autoMergedCycles;
  final int autoMergedLogs;
  final int autoMergedMemories;
  final bool hasAutoMergedOtherChanges;
  final List<PeriodEntry> _basePeriods;
  final List<LogEntry> _baseLogs;
  final List<LunaMemoryEntry> _baseMemories;
  final List<Map<String, dynamic>>? _baseScienceTiles;
  final Map<String, _PeriodPair> _periodConflicts;
  final Map<String, _LogPair> _logConflicts;
  final Map<String, _MemoryPair> _memoryConflicts;
  final _ProfileConflictPair? _profileConflict;

  const VaultMergePlan._({
    required this.baseline,
    required this.generation,
    required this.local,
    required this.incoming,
    required this.conflicts,
    required this.autoMergedCycles,
    required this.autoMergedLogs,
    required this.autoMergedMemories,
    this.hasAutoMergedOtherChanges = false,
    required List<PeriodEntry> basePeriods,
    required List<LogEntry> baseLogs,
    required List<LunaMemoryEntry> baseMemories,
    List<Map<String, dynamic>>? baseScienceTiles,
    required Map<String, _PeriodPair> periodConflicts,
    required Map<String, _LogPair> logConflicts,
    required Map<String, _MemoryPair> memoryConflicts,
    _ProfileConflictPair? profileConflict,
  })  : _basePeriods = basePeriods,
        _baseLogs = baseLogs,
        _baseMemories = baseMemories,
        _baseScienceTiles = baseScienceTiles,
        _periodConflicts = periodConflicts,
        _logConflicts = logConflicts,
        _memoryConflicts = memoryConflicts,
        _profileConflict = profileConflict;

  bool get hasConflicts => conflicts.isNotEmpty;
  Future<VaultMergePlan> revalidated() async {
    final current = await VaultSnapshotData.captureLocal();
    if (current == null || generation != StorageService.storageGeneration) {
      throw StateError('Profile changed. Open the backup again.');
    }
    if (current.revision == local.revision) return this;
    final refreshed = VaultMergePlanner.plan(
        local: current, incoming: incoming, baseline: baseline ?? local);
    if (hasConflicts || refreshed.hasConflicts) {
      throw StateError('History changed. Review the backup again.');
    }
    return refreshed;
  }
  bool get hasAutoMergedChanges =>
      autoMergedCycles > 0 ||
      autoMergedLogs > 0 ||
      autoMergedMemories > 0 ||
      hasAutoMergedOtherChanges;

  VaultSnapshotData buildResolvedSnapshot(
    Map<String, VaultConflictChoice> choices, {
    bool requireExplicitResolution = false,
  }) {
    if (requireExplicitResolution) {
      for (final c in conflicts) {
        if (!choices.containsKey(c.id)) {
          throw StateError('Conflict "${c.title}" requires a user decision.');
        }
      }
    }

    final resolvedPeriods = [..._basePeriods];
    for (final entry in _periodConflicts.entries) {
      final choice = choices[entry.key] ?? VaultConflictChoice.keepLocal;
      final pair = entry.value;
      switch (choice) {
        case VaultConflictChoice.keepLocal:
          if (pair.local != null) resolvedPeriods.add(pair.local!);
        case VaultConflictChoice.useIncoming:
          if (pair.incoming != null) resolvedPeriods.add(pair.incoming!);
        case VaultConflictChoice.mergeCombine:
          if (pair.local != null) resolvedPeriods.add(pair.local!);
          if (pair.incoming != null) {
            final incDk = _dayKey(pair.incoming!.startDate);
            if (!resolvedPeriods.any((p) => _dayKey(p.startDate) == incDk)) {
              resolvedPeriods.add(pair.incoming!);
            }
          }
      }
    }

    resolvedPeriods.sort(
      (a, b) => b.startDate.toCalendarDate().compareTo(a.startDate.toCalendarDate()),
    );

    final periodDayKeys = resolvedPeriods.map((p) => _dayKey(p.startDate)).toSet();

    final logByDay = <String, LogEntry>{
      for (final l in _baseLogs) _dayKey(l.date): l,
    };
    for (final entry in _logConflicts.entries) {
      final choice = choices[entry.key] ?? VaultConflictChoice.keepLocal;
      final pair = entry.value;
      LogEntry? picked;
      if (choice == VaultConflictChoice.useIncoming) {
        picked = pair.incoming;
        if (picked == null) {
          logByDay.remove(
            pair.local != null ? _dayKey(pair.local!.date) : '',
          );
        }
      } else if (choice == VaultConflictChoice.mergeCombine &&
          pair.local != null &&
          pair.incoming != null) {
        picked = _combineLogsExplicit(pair.local!, pair.incoming!, periodDayKeys);
      } else {
        picked = pair.local;
      }
      if (picked != null) {
        logByDay[_dayKey(picked.date)] =
            picked.copyWith(periodStarted: periodDayKeys.contains(_dayKey(picked.date)));
      }
    }

    final memById = <String, LunaMemoryEntry>{
      for (final m in _baseMemories) m.id: m,
    };
    for (final entry in _memoryConflicts.entries) {
      final choice = choices[entry.key] ?? VaultConflictChoice.keepLocal;
      final pair = entry.value;
      final chosen = choice == VaultConflictChoice.useIncoming
          ? pair.incoming
          : pair.local;
      if (chosen != null) {
        memById[chosen.id] = chosen;
      }
    }

    final profChoice = _profileConflict != null
        ? (choices[_profileConflict.id] ?? VaultConflictChoice.keepLocal)
        : VaultConflictChoice.keepLocal;
    final useIncomingProf = profChoice == VaultConflictChoice.useIncoming;

    final base = baseline;
    T resolve<T>(T l, T r, T? b) {
      if (base != null) {
        if (l == b) return r;
        if (r == b) return l;
      }
      return useIncomingProf ? r : l;
    }
    final chosenProfBase = useIncomingProf ? incoming.profile : local.profile;
    final newestAnchor = resolvedPeriods.isNotEmpty
        ? resolvedPeriods.first.startDate.toCalendarDate()
        : null;
    final mergedProfile = UserProfile(
      id: chosenProfBase.id,
      name: resolve(
          local.profile.name, incoming.profile.name, base?.profile.name),
      averageCycleLength: resolve(
          local.profile.averageCycleLength,
          incoming.profile.averageCycleLength,
          base?.profile.averageCycleLength),
      averagePeriodLength: resolve(
          local.profile.averagePeriodLength,
          incoming.profile.averagePeriodLength,
          base?.profile.averagePeriodLength),
      lastPeriodStart: newestAnchor,
      createdAt: chosenProfBase.createdAt,
    );

    final mergedChat = _mergeChats(local.chatSession, incoming.chatSession);
    final mergedScienceTiles = _baseScienceTiles ??
        _mergeCustomScienceTiles(
          local.customScienceTiles,
          incoming.customScienceTiles,
        );
    final mergedLogs = logByDay.values
        .map((l) =>
            l.copyWith(periodStarted: periodDayKeys.contains(_dayKey(l.date))))
        .toList()
      ..sort((a, b) => b.date.compareTo(a.date));
    // Reconcile observations only after resolving the authoritative starts and ends.
    for (int i = 0; i < resolvedPeriods.length; i++) {
      final p = resolvedPeriods[i];
      final next = i == 0 ? null : resolvedPeriods[i - 1].startDate;
      if (p.endDate != null) {
        if (next != null && !p.endDate!.isBefore(next)) {
          throw StateError('Overlapping period dates need review.');
        }
        continue;
      }
      final before = baseline?.periods.where((e) => e.id == p.id).firstOrNull;
      int maxFlow(Iterable<LogEntry> logs) {
        int length = 0;
        for (final l in logs) {
          if (l.flow == null ||
              l.flow == FlowLevel.spotting ||
              next != null && !l.date.isBefore(next)) {
            continue;
          }
          final day = l.date.calendarDaysDifference(p.startDate) + 1;
          if (day > length && day <= 14) length = day;
        }
        return length;
      }

      final observed = maxFlow(mergedLogs);
      final wasDerived = before?.endDate == null &&
          before?.bleedDurationDays != null &&
          maxFlow(baseline!.logs) == before!.bleedDurationDays;
      if (observed > mergedProfile.averagePeriodLength || wasDerived) {
        final keep = observed > mergedProfile.averagePeriodLength;
        resolvedPeriods[i] = p.copyWith(
            bleedDurationDays: observed,
            clearBleedDuration: !keep,
            isUserSpecifiedDuration: keep);
      }
    }
    final mergedMems = memById.values.toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));

    final mergedPeriodTombs = _mergeTombstones(
      local.syncMeta['period_tombstones'] as Map?,
      incoming.syncMeta['period_tombstones'] as Map?,
    );
    for (final p in resolvedPeriods) {
      mergedPeriodTombs.remove(p.id);
      mergedPeriodTombs.remove('day:${_dayKey(p.startDate)}');
    }
    final mergedLogTombs = _mergeTombstones(
      local.syncMeta['log_tombstones'] as Map?,
      incoming.syncMeta['log_tombstones'] as Map?,
    );
    for (final l in mergedLogs) {
      mergedLogTombs.remove(_dayKey(l.date));
    }
    final mergedMemTombs = _mergeTombstones(
      local.syncMeta['memory_tombstones'] as Map?,
      incoming.syncMeta['memory_tombstones'] as Map?,
    );
    for (final m in mergedMems) {
      mergedMemTombs.remove(m.id);
    }

    final mergedRevs = <String, dynamic>{
      'period_revs': {
        for (final p in resolvedPeriods) ...{
          p.id: DateTime.now().toUtc().toIso8601String(),
          'day:${_dayKey(p.startDate)}': DateTime.now().toUtc().toIso8601String(),
        },
      },
      'log_revs': {
        for (final l in mergedLogs)
          _dayKey(l.date): DateTime.now().toUtc().toIso8601String(),
      },
      'memory_revs': {
        for (final m in mergedMems)
          m.id: m.createdAt.toUtc().toIso8601String(),
      },
      'period_tombstones': mergedPeriodTombs,
      'log_tombstones': mergedLogTombs,
      'memory_tombstones': mergedMemTombs,
      'profile_updated_at': DateTime.now().toUtc().toIso8601String(),
    };

    return VaultSnapshotData(
      profile: mergedProfile,
      periods: resolvedPeriods,
      logs: mergedLogs,
      memories: mergedMems,
      unknownCycle: resolve(
          local.unknownCycle, incoming.unknownCycle, base?.unknownCycle),
      unknownPeriod: resolve(
          local.unknownPeriod, incoming.unknownPeriod, base?.unknownPeriod),
      dietPreference: resolve(
          local.dietPreference, incoming.dietPreference, base?.dietPreference),
      onboardingComplete:
          local.onboardingComplete || incoming.onboardingComplete,
      chatSession: mergedChat,
      customScienceTiles: mergedScienceTiles,
      syncMeta: mergedRevs,
      notifications: {
        ...local.notifications,
        for (final e in incoming.notifications.entries)
          if (!local.notifications.containsKey(e.key) ||
              useIncomingProf ||
              (base != null &&
                  base.notifications[e.key] == local.notifications[e.key]))
            e.key: e.value,
      },
      refinement: {
        ...local.refinement,
        for (final e in incoming.refinement.entries)
          if (!local.refinement.containsKey(e.key) ||
              useIncomingProf ||
              (base != null &&
                  base.refinement[e.key] == local.refinement[e.key]))
            e.key: e.value,
      },
      updatedAt: DateTime.now().toUtc(),
    );
  }
}

class VaultMergePlanner {
  static VaultMergePlan plan({
    required VaultSnapshotData local,
    required VaultSnapshotData incoming,
    VaultSnapshotData? baseline,
  }) {
    final basePeriodByDay = <String, PeriodEntry>{
      if (baseline != null)
        for (final p in baseline.periods) _dayKey(p.startDate): p,
    };
    final baseLogByDay = <String, LogEntry>{
      if (baseline != null)
        for (final l in baseline.logs) _dayKey(l.date): l,
    };
    final conflicts = <VaultConflict>[];
    final periodConflicts = <String, _PeriodPair>{};
    final logConflicts = <String, _LogPair>{};
    final memoryConflicts = <String, _MemoryPair>{};

    // 1. Compare period history: distinct (>= 14d) periods auto-merge cleanly;
    // nearby starts (< 14d apart) or contradicting confirmed endDates raise explicit conflicts.
    final basePeriods = <PeriodEntry>[];
    final localSorted = [...local.periods]
      ..sort((a, b) => a.startDate.toCalendarDate().compareTo(b.startDate.toCalendarDate()));
    final incomingSorted = [...incoming.periods]
      ..sort((a, b) => a.startDate.toCalendarDate().compareTo(b.startDate.toCalendarDate()));

    final localTombs = Map<String, String>.from(
      local.syncMeta['period_tombstones'] as Map? ?? const {},
    );
    final incomingTombs = Map<String, String>.from(
      incoming.syncMeta['period_tombstones'] as Map? ?? const {},
    );
    final localPeriodRevs = Map<String, String>.from(
      local.syncMeta['period_revs'] as Map? ?? const {},
    );
    final incomingPeriodRevs = Map<String, String>.from(
      incoming.syncMeta['period_revs'] as Map? ?? const {},
    );
    final localLogTombs = Map<String, String>.from(
      local.syncMeta['log_tombstones'] as Map? ?? const {},
    );
    final incomingLogTombs = Map<String, String>.from(
      incoming.syncMeta['log_tombstones'] as Map? ?? const {},
    );
    final localLogRevs = Map<String, String>.from(
      local.syncMeta['log_revs'] as Map? ?? const {},
    );
    final incomingLogRevs = Map<String, String>.from(
      incoming.syncMeta['log_revs'] as Map? ?? const {},
    );
    final localMemTombs = Map<String, String>.from(
      local.syncMeta['memory_tombstones'] as Map? ?? const {},
    );
    final incomingMemTombs = Map<String, String>.from(
      incoming.syncMeta['memory_tombstones'] as Map? ?? const {},
    );
    final localMemRevs = Map<String, String>.from(
      local.syncMeta['memory_revs'] as Map? ?? const {},
    );
    final incomingMemRevs = Map<String, String>.from(
      incoming.syncMeta['memory_revs'] as Map? ?? const {},
    );

    final matchedIncoming = <String>{};
    int autoMergedCycles = 0;
    bool hasAutoMergedOtherChanges = false;

    for (final lp in localSorted) {
      final lStart = lp.startDate.toCalendarDate();
      final lDk = _dayKey(lStart);
      final original =
          baseline?.periods.where((p) => p.id == lp.id).firstOrNull;
      final sameId = incomingSorted.where((p) => p.id == lp.id).firstOrNull;
      if (original != null &&
          sameId != null &&
          sameId.startDate != lp.startDate) {
        matchedIncoming.add(sameId.id);
        bool unchanged(PeriodEntry p) =>
            p.startDate == original.startDate &&
            p.endDate == original.endDate &&
            p.bleedDurationDays == original.bleedDurationDays;
        if (unchanged(lp) || unchanged(sameId)) {
          basePeriods.add(unchanged(lp) ? sameId : lp);
          hasAutoMergedOtherChanges = true;
        } else {
          final cid = 'moved_${lp.id}';
          periodConflicts[cid] = _PeriodPair(local: lp, incoming: sameId);
          conflicts.add(VaultConflict(
              id: cid,
              kind: VaultConflictKind.periodStartOverlap,
              title: 'Different period dates',
              description: 'Review this period before merging.',
              localLabel: lDk,
              incomingLabel: _dayKey(sameId.startDate),
              dayKey: lDk));
        }
        continue;
      }
      final incTombTs = incomingTombs[lp.id] ?? incomingTombs['day:$lDk'];
      if (incTombTs != null) {
        final localRevTs = localPeriodRevs[lp.id] ?? localPeriodRevs['day:$lDk'];
        if (_isTombstoneNewer(incTombTs, localRevTs, local.updatedAt)) {
          hasAutoMergedOtherChanges = true;
          continue;
        }
        final cid = 'period_del_${lp.id}';
        periodConflicts[cid] = _PeriodPair(local: lp, incoming: null);
        conflicts.add(VaultConflict(
          id: cid,
          kind: VaultConflictKind.deleteVsEdit,
          title: 'Period deleted in incoming copy',
          description: 'Period starting $lDk exists on this phone, but was deleted in the other copy.',
          localLabel: 'Keep $lDk',
          incomingLabel: 'Delete $lDk',
          dayKey: lDk,
        ));
        continue;
      }

      PeriodEntry? sameDay;
      PeriodEntry? nearby;
      for (final rp in incomingSorted) {
        if (matchedIncoming.contains(rp.id)) continue;
        final diff = rp.startDate.toCalendarDate().calendarDaysDifference(lStart).abs();
        if (diff == 0) {
          sameDay = rp;
          break;
        }
        if (diff < 14 && nearby == null) {
          nearby = rp;
        }
      }

      if (sameDay != null) {
        matchedIncoming.add(sameDay.id);
        final lEnd = lp.endDate?.toCalendarDate();
        final rEnd = sameDay.endDate?.toCalendarDate();
        final bp = basePeriodByDay[lDk];
        final bEnd = bp?.endDate?.toCalendarDate();

        if (bp != null &&
            _sameDayOpt(rEnd, bEnd) &&
            !_sameDayOpt(lEnd, bEnd)) {
          // Local modified or cleared endDate since baseline while remote stayed at baseline
          hasAutoMergedOtherChanges = true;
          basePeriods.add(PeriodEntry(
            id: lp.id,
            startDate: lStart,
            source: lp.source,
            endDate: lEnd,
            bleedDurationDays: lEnd != null
                ? lEnd.calendarDaysDifference(lStart) + 1
                : null,
            isUserSpecifiedDuration: lEnd != null ? lp.isUserSpecifiedDuration : false,
          ));
        } else if (bp != null &&
            _sameDayOpt(lEnd, bEnd) &&
            !_sameDayOpt(rEnd, bEnd)) {
          // Remote modified or cleared endDate since baseline while local stayed at baseline
          hasAutoMergedOtherChanges = true;
          basePeriods.add(PeriodEntry(
            id: lp.id,
            startDate: lStart,
            source: lp.source,
            endDate: rEnd,
            bleedDurationDays: rEnd != null
                ? rEnd.calendarDaysDifference(lStart) + 1
                : null,
            isUserSpecifiedDuration: rEnd != null ? sameDay.isUserSpecifiedDuration : false,
          ));
        } else if (!_sameDayOpt(lEnd, rEnd) &&
            ((bp != null &&
                    !_sameDayOpt(lEnd, bEnd) &&
                    !_sameDayOpt(rEnd, bEnd)) ||
                (lEnd != null &&
                    rEnd != null &&
                    (lp.isUserSpecifiedDuration ||
                        sameDay.isUserSpecifiedDuration)))) {
          final cid = 'period_end_$lDk';
          periodConflicts[cid] = _PeriodPair(local: lp, incoming: sameDay);
          conflicts.add(VaultConflict(
            id: cid,
            kind: VaultConflictKind.periodEndConflict,
            title: 'Conflicting period end date',
            description:
                'Both copies recorded different end dates for your cycle starting $lDk.',
            localLabel: lEnd == null
                ? 'End cleared'
                : 'Ended ${_dayKey(lEnd)} (${lEnd.calendarDaysDifference(lStart) + 1}d)',
            incomingLabel: rEnd == null
                ? 'End cleared'
                : 'Ended ${_dayKey(rEnd)} (${rEnd.calendarDaysDifference(lStart) + 1}d)',
            dayKey: lDk,
          ));
        } else {
          final resolvedEnd = lp.endDate ?? sameDay.endDate;
          if (lp.endDate == null && sameDay.endDate != null) {
            hasAutoMergedOtherChanges = true;
          }
          basePeriods.add(PeriodEntry(
            id: lp.id,
            startDate: lStart,
            source: lp.source,
            endDate: resolvedEnd?.toCalendarDate(),
            bleedDurationDays: resolvedEnd != null
                ? resolvedEnd.toCalendarDate().calendarDaysDifference(lStart) + 1
                : (lp.bleedDurationDays ?? sameDay.bleedDurationDays),
            isUserSpecifiedDuration:
                lp.isUserSpecifiedDuration || sameDay.isUserSpecifiedDuration,
          ));
        }
      } else if (nearby != null) {
        matchedIncoming.add(nearby.id);
        final rDk = _dayKey(nearby.startDate);
        final cid = 'period_overlap_${lDk}_$rDk';
        periodConflicts[cid] = _PeriodPair(local: lp, incoming: nearby);
        conflicts.add(VaultConflict(
          id: cid,
          kind: VaultConflictKind.periodStartOverlap,
          title: 'Overlapping period start dates',
          description: 'One copy recorded a period starting $lDk and the other $rDk.',
          localLabel: 'Started $lDk',
          incomingLabel: 'Started $rDk',
          dayKey: lDk,
          supportsCombine: false,
        ));
      } else {
        basePeriods.add(lp);
      }
    }

    for (final rp in incomingSorted) {
      if (matchedIncoming.contains(rp.id)) continue;
      final rDk = _dayKey(rp.startDate);
      final locTombTs = localTombs[rp.id] ?? localTombs['day:$rDk'];
      if (locTombTs != null) {
        final incRevTs = incomingPeriodRevs[rp.id] ?? incomingPeriodRevs['day:$rDk'];
        if (_isTombstoneNewer(locTombTs, incRevTs, incoming.updatedAt)) {
          hasAutoMergedOtherChanges = true;
          continue;
        }
        final cid = 'period_del_in_${rp.id}';
        periodConflicts[cid] = _PeriodPair(local: null, incoming: rp);
        conflicts.add(VaultConflict(
          id: cid,
          kind: VaultConflictKind.deleteVsEdit,
          title: 'Deleted period exists in incoming copy',
          description: 'Period starting $rDk was previously deleted on this phone.',
          localLabel: 'Keep deleted',
          incomingLabel: 'Restore $rDk',
          dayKey: rDk,
        ));
        continue;
      }
      basePeriods.add(rp);
      autoMergedCycles++;
    }

    // 2. Compare daily logs: distinct dates or non-contradictory observations auto-merge;
    // contradictory values on the exact same biomarker field & day require resolution.
    final baseLogs = <LogEntry>[];
    final localLogMap = {for (final l in local.logs) _dayKey(l.date): l};
    final incomingLogMap = {for (final l in incoming.logs) _dayKey(l.date): l};
    final allDays = {...localLogMap.keys, ...incomingLogMap.keys}.toList()..sort();
    int autoMergedLogs = 0;

    final resolvedPeriodDayKeys = <String>{
      for (final p in basePeriods) _dayKey(p.startDate),
      for (final p in periodConflicts.values) ...[
        if (p.local != null) _dayKey(p.local!.startDate),
        if (p.incoming != null) _dayKey(p.incoming!.startDate),
      ],
    };

    for (final dk in allDays) {
      final ll = localLogMap[dk];
      final rl = incomingLogMap[dk];
      if (ll != null && rl == null) {
        final incTombTs = incomingLogTombs[dk];
        if (incTombTs != null) {
          if (_isTombstoneNewer(incTombTs, localLogRevs[dk], local.updatedAt)) {
            hasAutoMergedOtherChanges = true;
            continue;
          }
          final cid = 'log_del_$dk';
          logConflicts[cid] = _LogPair(local: ll, incoming: null);
          conflicts.add(VaultConflict(
            id: cid,
            kind: VaultConflictKind.deleteVsEdit,
            title: 'Check-in deleted in incoming copy',
            description: 'Check-in on $dk exists on this phone, but was deleted in the other copy.',
            localLabel: 'Keep $dk',
            incomingLabel: 'Delete $dk',
            dayKey: dk,
          ));
          continue;
        }
        baseLogs.add(ll);
      } else if (ll == null && rl != null) {
        final locTombTs = localLogTombs[dk];
        if (locTombTs != null) {
          if (_isTombstoneNewer(locTombTs, incomingLogRevs[dk], incoming.updatedAt)) {
            hasAutoMergedOtherChanges = true;
            continue;
          }
          final cid = 'log_del_in_$dk';
          logConflicts[cid] = _LogPair(local: null, incoming: rl);
          conflicts.add(VaultConflict(
            id: cid,
            kind: VaultConflictKind.deleteVsEdit,
            title: 'Deleted check-in exists in incoming copy',
            description: 'Check-in on $dk was previously deleted on this phone.',
            localLabel: 'Keep deleted',
            incomingLabel: 'Restore $dk',
            dayKey: dk,
          ));
          continue;
        }
        baseLogs.add(rl);
        autoMergedLogs++;
      } else if (ll != null && rl != null) {
        final bl = baseLogByDay[dk];
        if (bl != null && !_logsDiffer(rl, bl) && _logsDiffer(ll, bl)) {
          // Local edited/cleared fields since baseline while remote stayed at baseline
          hasAutoMergedOtherChanges = true;
          baseLogs.add(ll);
        } else if (bl != null && !_logsDiffer(ll, bl) && _logsDiffer(rl, bl)) {
          // Remote edited/cleared fields since baseline while local stayed at baseline
          hasAutoMergedOtherChanges = true;
          baseLogs.add(rl);
        } else {
          final mismatches =
              bl == null ? _findLogFieldConflicts(ll, rl) : <String>[];
          final combined = bl == null
              ? _combineLogsExplicit(ll, rl, resolvedPeriodDayKeys)
              : LogEntry.mergeEdits(bl, ll, rl, mismatches);
          if (mismatches.isEmpty) {
            if (_logsDiffer(ll, combined)) {
              hasAutoMergedOtherChanges = true;
            }
            baseLogs.add(combined);
          } else {
            final cid = 'log_conflict_$dk';
            logConflicts[cid] = _LogPair(local: ll, incoming: rl);
            conflicts.add(VaultConflict(
              id: cid,
              kind: VaultConflictKind.dailyObservationConflict,
              title: 'Conflicting check-in on $dk',
              description: 'Different ${mismatches.join(', ')} values logged on $dk.',
              localLabel: _summarizeLog(ll),
              incomingLabel: _summarizeLog(rl),
              dayKey: dk,
              supportsCombine: true,
            ));
          }
        }
      }
    }

    // 3. Memories: dedupe by id or normalized category+content; respect tombstones & edit conflicts
    final baseMemories = <LunaMemoryEntry>[];
    final localMemById = {for (final m in local.memories) m.id: m};
    final seenContent = <String>{};
    int autoMergedMemories = 0;

    for (final lm in local.memories) {
      final incTombTs = incomingMemTombs[lm.id];
      if (incTombTs != null) {
        final localRevTs = localMemRevs[lm.id] ?? lm.createdAt.toUtc().toIso8601String();
        if (_isTombstoneNewer(incTombTs, localRevTs, local.updatedAt)) {
          hasAutoMergedOtherChanges = true;
          continue;
        }
        final cid = 'mem_del_${lm.id}';
        memoryConflicts[cid] = _MemoryPair(local: lm, incoming: null);
        conflicts.add(VaultConflict(
          id: cid,
          kind: VaultConflictKind.deleteVsEdit,
          title: 'Memory deleted in incoming copy',
          description: 'Memory "${lm.content}" exists on this phone, but was forgotten in the other copy.',
          localLabel: lm.content,
          incomingLabel: 'Forget memory',
        ));
        continue;
      }
      baseMemories.add(lm);
      seenContent.add('${lm.category}|${lm.content.trim().toLowerCase()}');
    }

    for (final rm in incoming.memories) {
      final byId = localMemById[rm.id];
      if (byId != null) {
        if (byId.content.trim() != rm.content.trim() ||
            byId.category != rm.category) {
          final prior =
              baseline?.memories.where((m) => m.id == rm.id).firstOrNull;
          if (prior != null) {
            bool same(LunaMemoryEntry m) =>
                m.content == prior.content && m.category == prior.category;
            if (same(byId) || same(rm)) {
              if (same(byId)) {
                baseMemories.removeWhere((m) => m.id == rm.id);
                baseMemories.add(rm);
                hasAutoMergedOtherChanges = true;
              }
              continue;
            }
          }
          baseMemories.removeWhere((m) => m.id == rm.id);
          final cid = 'mem_conflict_${rm.id}';
          memoryConflicts[cid] = _MemoryPair(local: byId, incoming: rm);
          conflicts.add(VaultConflict(
            id: cid,
            kind: VaultConflictKind.memoryConflict,
            title: 'Memory edited in two places',
            description: 'A companion memory was modified differently.',
            localLabel: byId.content,
            incomingLabel: rm.content,
          ));
        }
        continue;
      }
      final locTombTs = localMemTombs[rm.id];
      if (locTombTs != null) {
        final incRevTs = incomingMemRevs[rm.id] ?? rm.createdAt.toUtc().toIso8601String();
        if (_isTombstoneNewer(locTombTs, incRevTs, incoming.updatedAt)) {
          hasAutoMergedOtherChanges = true;
          continue;
        }
        final cid = 'mem_del_in_${rm.id}';
        memoryConflicts[cid] = _MemoryPair(local: null, incoming: rm);
        conflicts.add(VaultConflict(
          id: cid,
          kind: VaultConflictKind.deleteVsEdit,
          title: 'Forgotten memory exists in incoming copy',
          description: 'Memory "${rm.content}" was previously forgotten on this phone.',
          localLabel: 'Keep forgotten',
          incomingLabel: 'Restore memory',
        ));
        continue;
      }
      final sig = '${rm.category}|${rm.content.trim().toLowerCase()}';
      if (seenContent.add(sig)) {
        baseMemories.add(rm);
        autoMergedMemories++;
      }
    }

    // 4. Profile & baseline conflicts when values genuinely differ
    _ProfileConflictPair? profileConflict;
    final lProf = local.profile;
    final rProf = incoming.profile;
    final base = baseline;
    bool divergent(Object? a, Object? b, Object? old) {
      if (a == b) return false;
      if (base != null && (a == old || b == old)) {
        if (a == old) hasAutoMergedOtherChanges = true;
        return false;
      }
      return true;
    }

    if (base != null &&
        incoming.notifications.entries.any((e) =>
            e.value != local.notifications[e.key] &&
            local.notifications[e.key] == base.notifications[e.key])) {
      hasAutoMergedOtherChanges = true;
    }
    if (divergent(
            lProf.name.trim(), rProf.name.trim(), base?.profile.name.trim()) ||
        divergent(lProf.averageCycleLength, rProf.averageCycleLength,
            base?.profile.averageCycleLength) ||
        divergent(lProf.averagePeriodLength, rProf.averagePeriodLength,
            base?.profile.averagePeriodLength) ||
        divergent(
            local.unknownCycle, incoming.unknownCycle, base?.unknownCycle) ||
        divergent(
            local.unknownPeriod, incoming.unknownPeriod, base?.unknownPeriod) ||
        divergent(local.dietPreference, incoming.dietPreference,
            base?.dietPreference)) {
      const cid = 'profile_conflict';
      profileConflict = const _ProfileConflictPair(id: cid);
      conflicts.add(VaultConflict(
        id: cid,
        kind: VaultConflictKind.profileConflict,
        title: 'Different profile preferences',
        description:
            'Both histories contain different name, diet, or baseline cycle lengths.',
        localLabel:
            '${lProf.name} · ${local.unknownCycle ? "Unknown" : "${lProf.averageCycleLength}d"} cycle · ${local.unknownPeriod ? "Unknown" : "${lProf.averagePeriodLength}d"} period · ${local.dietPreference}',
        incomingLabel:
            '${rProf.name} · ${incoming.unknownCycle ? "Unknown" : "${rProf.averageCycleLength}d"} cycle · ${incoming.unknownPeriod ? "Unknown" : "${rProf.averagePeriodLength}d"} period · ${incoming.dietPreference}',
      ));
    }

    final mergedChatPreview = _mergeChats(local.chatSession, incoming.chatSession);
    if (jsonEncode(mergedChatPreview) !=
        jsonEncode(ChatHistoryService.migrateAndNormalize(local.chatSession))) {
      hasAutoMergedOtherChanges = true;
    }
    final mergedSciencePreview = _mergeCustomScienceTilesWithBaseline(
      local.customScienceTiles,
      incoming.customScienceTiles,
      baseline?.customScienceTiles,
    );
    if (jsonEncode(mergedSciencePreview) != jsonEncode(local.customScienceTiles) ||
        jsonEncode(mergedSciencePreview) != jsonEncode(incoming.customScienceTiles)) {
      hasAutoMergedOtherChanges = true;
    }

    return VaultMergePlan._(
      baseline: baseline,
      generation: StorageService.storageGeneration,
      local: local,
      incoming: incoming,
      conflicts: conflicts,
      autoMergedCycles: autoMergedCycles,
      autoMergedLogs: autoMergedLogs,
      autoMergedMemories: autoMergedMemories,
      hasAutoMergedOtherChanges: hasAutoMergedOtherChanges,
      basePeriods: basePeriods,
      baseLogs: baseLogs,
      baseMemories: baseMemories,
      baseScienceTiles: mergedSciencePreview,
      periodConflicts: periodConflicts,
      logConflicts: logConflicts,
      memoryConflicts: memoryConflicts,
      profileConflict: profileConflict,
    );
  }

  @visibleForTesting
  static Directory? defaultRecoveryDirOverride;

  /// Writes a rollback JSON file before applying any destructive restore/merge.
  static Future<File?> createPreMergeRecoveryCheckpoint({
    Directory? directoryOverride,
  }) async {
    final generation = StorageService.storageGeneration;
    final scope = StorageService.activeScope;
    final snapshot = await VaultSnapshotData.captureLocal();
    if (snapshot == null) return null;
    try {
      final baseDir = directoryOverride ??
          defaultRecoveryDirOverride ??
          await getApplicationDocumentsDirectory()
              .timeout(const Duration(seconds: 2));
      final recoveryDir = Directory('${baseDir.path}/recovery_points');
      if (!await recoveryDir.exists()) {
        await recoveryDir.create(recursive: true);
      }
      if (generation != StorageService.storageGeneration) return null;
      final ts = DateTime.now().toUtc().microsecondsSinceEpoch;
      final file = File('${recoveryDir.path}/pre_merge_$ts.json');
      final payload = snapshot.toVaultPayload(
        accountKey: scope,
        displayId: StorageService.googleVaultEmail ??
            StorageService.getCloudSyncId() ??
            'local',
        timestampUtc: DateTime.now().toUtc(),
      );
      await file.writeAsString(jsonEncode(payload), flush: true);
      if (generation != StorageService.storageGeneration) {
        await file.delete();
        return null;
      }
      await StorageService.pruneRecoveryPoints(scope,
          directory: recoveryDir, keep: 3);
      return file;
    } catch (_) {
      return null;
    }
  }

  static Future<void> commitSnapshotToActiveContainer(
    VaultSnapshotData resolved, {
    String? syncId,
    bool markDirty = false,
    bool createRecoveryPoint = true,
    Directory? recoveryDirOverride,
    int? expectedGeneration,
    String? expectedRevision,
    bool requireCheckpoint = false,
  }) async {
    final generation = expectedGeneration ?? StorageService.storageGeneration;
    void checkOwner() {
      if (generation != StorageService.storageGeneration) {
        throw StateError('Profile changed. Review again.');
      }
    }
    checkOwner();
    if (createRecoveryPoint) {
      final checkpoint = await createPreMergeRecoveryCheckpoint(
        directoryOverride: recoveryDirOverride,
      );
      checkOwner();
      if (requireCheckpoint &&
          checkpoint == null &&
          StorageService.getProfile() != null) {
        throw StateError('Could not save recovery copy. No changes applied.');
      }
    }
    checkOwner();
    final now = DateTime.now().toUtc();
    final metadata = <String, Object>{
      'user_profile': jsonEncode(resolved.profile.toMap()),
      'cycle_length_unknown': resolved.unknownCycle,
      'period_length_unknown': resolved.unknownPeriod,
      'onboarding_complete': resolved.onboardingComplete,
      'legacy_starts_migrated': true,
      'diet_preference': resolved.dietPreference,
      'last_chat_session': jsonEncode(resolved.chatSession),
      'custom_science_tiles': jsonEncode(resolved.customScienceTiles),
      if (syncId != null && syncId.trim().isNotEmpty)
        'cloud_sync_id': syncId.trim(),
      'last_cloud_sync_time': now.toIso8601String(),
      'sync_meta_v1': jsonEncode(resolved.syncMeta),
      'cloud_sync_dirty': markDirty,
      ...StorageService.metadataEntriesForNotifications(resolved.notifications),
      ...StorageService.metadataEntriesForRefinement(resolved.refinement),
    };
    await StorageService.replaceSnapshotRows(
      resolved.periods,
      resolved.logs,
      resolved.memories,
      metadata,
      validateBeforeWrite: (txn) async {
        checkOwner();
        if (expectedGeneration == null) return;
        final current = await VaultSnapshotData.captureLocal(transaction: txn);
        if (current?.revision != expectedRevision) {
          throw StateError('History changed. Review the backup again.');
        }
      },
    );
  }
}

class _PeriodPair {
  final PeriodEntry? local;
  final PeriodEntry? incoming;
  const _PeriodPair({this.local, this.incoming});
}

class _LogPair {
  final LogEntry? local;
  final LogEntry? incoming;
  const _LogPair({this.local, this.incoming});
}

class _MemoryPair {
  final LunaMemoryEntry? local;
  final LunaMemoryEntry? incoming;
  const _MemoryPair({this.local, this.incoming});
}

class _ProfileConflictPair {
  final String id;
  const _ProfileConflictPair({required this.id});
}

String _dayKey(DateTime d) {
  final cal = d.toCalendarDate();
  return '${cal.year.toString().padLeft(4, '0')}-${cal.month.toString().padLeft(2, '0')}-${cal.day.toString().padLeft(2, '0')}';
}

List<String> _findLogFieldConflicts(LogEntry a, LogEntry b) {
  final fields = <String>[];
  if (a.mood != null && b.mood != null && a.mood != b.mood) {
    fields.add('mood');
  }
  if (a.energyLevel != null &&
      b.energyLevel != null &&
      a.energyLevel != b.energyLevel) {
    fields.add('energy');
  }
  if (a.sleepQuality != null &&
      b.sleepQuality != null &&
      a.sleepQuality != b.sleepQuality) {
    fields.add('sleep');
  }
  if (a.flow != null && b.flow != null && a.flow != b.flow) {
    fields.add('flow');
  }
  if (a.cramps != null && b.cramps != null && a.cramps != b.cramps) {
    fields.add('cramps');
  }
  final na = a.notes?.trim() ?? '';
  final nb = b.notes?.trim() ?? '';
  if (na.isNotEmpty && nb.isNotEmpty && na != nb) {
    fields.add('notes');
  }
  return fields;
}

LogEntry _combineLogsExplicit(
  LogEntry local,
  LogEntry incoming,
  Set<String> periodDayKeys,
) {
  final notesList = <String>[
    if (local.notes != null && local.notes!.trim().isNotEmpty)
      local.notes!.trim(),
  ];
  final incNote = incoming.notes?.trim();
  if (incNote != null &&
      incNote.isNotEmpty &&
      !notesList.contains(incNote)) {
    notesList.add(incNote);
  }
  final dk = _dayKey(local.date);
  return LogEntry(
    id: local.id,
    date: local.date.toCalendarDate(),
    mood: local.mood ?? incoming.mood,
    energyLevel: local.energyLevel ?? incoming.energyLevel,
    sleepQuality: local.sleepQuality ?? incoming.sleepQuality,
    flow: local.flow ?? incoming.flow,
    cramps: local.cramps ?? incoming.cramps,
    symptoms: LogEntry.canonicalizeSymptoms([...local.symptoms, ...incoming.symptoms]),
    notes: notesList.isEmpty ? null : notesList.join(' · '),
    periodStarted: periodDayKeys.contains(dk) ||
        local.periodStarted ||
        incoming.periodStarted,
  );
}

String _summarizeLog(LogEntry e) {
  final parts = <String>[
    if (e.mood != null) 'Mood: ${e.mood!.label}',
    if (e.flow != null) 'Flow: ${e.flow!.name}',
    if (e.cramps != null) 'Cramps: ${e.cramps!.name}',
    if (e.energyLevel != null) 'Energy: ${e.energyLevel}/5',
    if (e.sleepQuality != null) 'Sleep: ${e.sleepQuality!.name}',
    if (e.symptoms.isNotEmpty) e.symptoms.take(2).join(', '),
  ];
  if (parts.isEmpty) {
    return (e.notes != null && e.notes!.trim().isNotEmpty)
        ? e.notes!.trim()
        : 'Logged entry';
  }
  return parts.join(' · ');
}

List<Map<String, dynamic>> _mergeCustomScienceTiles(
  List<Map<String, dynamic>> localTiles,
  List<Map<String, dynamic>> incomingTiles,
) {
  if (localTiles.isEmpty) return incomingTiles;
  if (incomingTiles.isEmpty) return localTiles;
  final seen = <String>{};
  final merged = <Map<String, dynamic>>[];
  for (final t in [...localTiles, ...incomingTiles]) {
    final id = t['id']?.toString() ?? '';
    final qKey = (t['question']?.toString() ?? '').trim().toLowerCase();
    final key = id.isNotEmpty ? 'id:$id' : 'q:$qKey';
    if (seen.add(key)) {
      if (qKey.isEmpty || seen.add('q:$qKey')) {
        merged.add(t);
      }
    }
  }
  return merged;
}

List<Map<String, dynamic>> _mergeChats(
  List<Map<String, dynamic>> localChat,
  List<Map<String, dynamic>> incomingChat,
) {
  if (localChat.isEmpty) return ChatHistoryService.migrateAndNormalize(incomingChat);
  if (incomingChat.isEmpty) return ChatHistoryService.migrateAndNormalize(localChat);
  final normalized = ChatHistoryService.migrateAndNormalize([...localChat, ...incomingChat]);
  return ChatHistoryService.trimPreservingWholeDays(
    normalized,
    maxMessages: ChatHistoryService.maxPersistedMessages,
  );
}

DateTime? _parseIso(String? raw) {
  if (raw == null || raw.trim().isEmpty) return null;
  return DateTime.tryParse(raw.trim())?.toUtc();
}

bool _isTombstoneNewer(
  String? tombIso,
  String? revIso,
  DateTime? fallbackRevAt,
) {
  final tombTs = _parseIso(tombIso);
  if (tombTs == null) return false;
  final revTs = _parseIso(revIso) ?? fallbackRevAt?.toUtc();
  if (revTs == null) return false;
  return !tombTs.isBefore(revTs);
}

Map<String, String> _mergeTombstones(Map? a, Map? b) {
  final out = <String, String>{};
  void addFrom(Map? src) {
    if (src == null) return;
    src.forEach((k, v) {
      final key = k.toString();
      final val = v.toString();
      final prev = out[key];
      if (prev == null) {
        out[key] = val;
      } else {
        final prevTs = _parseIso(prev);
        final nextTs = _parseIso(val);
        if (nextTs != null && (prevTs == null || nextTs.isAfter(prevTs))) {
          out[key] = val;
        }
      }
    });
  }

  addFrom(a);
  addFrom(b);
  return out;
}

bool _sameDayOpt(DateTime? a, DateTime? b) {
  if (a == null && b == null) return true;
  if (a == null || b == null) return false;
  return a.toCalendarDate().calendarDaysDifference(b.toCalendarDate()) == 0;
}

List<Map<String, dynamic>> _mergeCustomScienceTilesWithBaseline(
  List<Map<String, dynamic>> localTiles,
  List<Map<String, dynamic>> incomingTiles,
  List<Map<String, dynamic>>? baselineTiles,
) {
  if (baselineTiles == null) {
    return _mergeCustomScienceTiles(localTiles, incomingTiles);
  }
  String tileKey(Map<String, dynamic> t) {
    final id = t['id']?.toString() ?? '';
    final qKey = (t['question']?.toString() ?? '').trim().toLowerCase();
    return id.isNotEmpty ? 'id:$id' : 'q:$qKey';
  }

  final baseKeys = baselineTiles.map(tileKey).toSet();
  final localKeys = localTiles.map(tileKey).toSet();
  final incomingKeys = incomingTiles.map(tileKey).toSet();

  final deletedLocally = baseKeys.difference(localKeys);
  final deletedRemotely = baseKeys.difference(incomingKeys);

  final filteredLocal = localTiles
      .where((t) => !deletedRemotely.contains(tileKey(t)))
      .toList();
  final filteredIncoming = incomingTiles
      .where((t) => !deletedLocally.contains(tileKey(t)))
      .toList();
  return _mergeCustomScienceTiles(filteredLocal, filteredIncoming);
}

bool _logsDiffer(LogEntry a, LogEntry b) {
  return a.mood != b.mood ||
      a.energyLevel != b.energyLevel ||
      a.sleepQuality != b.sleepQuality ||
      a.flow != b.flow ||
      a.cramps != b.cramps ||
      (a.notes ?? '') != (b.notes ?? '') ||
      a.periodStarted != b.periodStarted ||
      jsonEncode(a.symptoms) != jsonEncode(b.symptoms);
}
