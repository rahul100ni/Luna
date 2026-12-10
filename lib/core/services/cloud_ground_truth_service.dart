import 'dart:convert';
import 'package:flutter/foundation.dart'
    show VoidCallback, listEquals, visibleForTesting;
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';
import '../models/log_entry.dart';
import '../models/luna_memory_entry.dart';
import '../models/period_entry.dart';
import '../models/user_profile.dart';
import 'chat_history_service.dart';
import 'cycle_engine.dart';
import 'storage_service.dart';

class SyncResult {
  final bool success;
  final String message;
  final DateTime? timestamp;
  final bool mergedRemoteChanges;
  final int conflictsDetected;
  final List<String> conflictNotes;

  const SyncResult({
    required this.success,
    required this.message,
    this.timestamp,
    this.mergedRemoteChanges = false,
    this.conflictsDetected = 0,
    this.conflictNotes = const [],
  });
}

class RestoreResult {
  final bool success;
  final String message;
  final int cyclesRestored;
  final int logsRestored;
  final int memoriesRestored;
  final UserProfile? restoredProfile;

  const RestoreResult({
    required this.success,
    required this.message,
    this.cyclesRestored = 0,
    this.logsRestored = 0,
    this.memoriesRestored = 0,
    this.restoredProfile,
  });
}

class _LocalSnapshotState {
  final UserProfile profile;
  final List<PeriodEntry> periods;
  final List<LogEntry> logs;
  final List<LunaMemoryEntry> memories;
  final Map<String, dynamic> syncMeta;
  final List<Map<String, dynamic>> chatSession;
  final List<Map<String, dynamic>> customScienceTiles;
  final bool unknownCycle;
  final bool unknownPeriod;
  final String diet;
  final bool onboardingComplete;
  final Map<String, dynamic> notifications;
  final Map<String, int> refinement;
  final String digest;

  const _LocalSnapshotState({
    required this.profile,
    required this.periods,
    required this.logs,
    required this.memories,
    required this.syncMeta,
    required this.chatSession,
    this.customScienceTiles = const [],
    required this.unknownCycle,
    required this.unknownPeriod,
    required this.diet,
    required this.onboardingComplete,
    required this.notifications,
    required this.refinement,
    required this.digest,
  });
}

class _MergedVaultState {
  final List<PeriodEntry> periods;
  final List<LogEntry> logs;
  final List<LunaMemoryEntry> memories;
  final UserProfile profile;
  final bool unknownCycle;
  final bool unknownPeriod;
  final String dietPreference;
  final bool onboardingComplete;
  final List<Map<String, dynamic>> chatSession;
  final List<Map<String, dynamic>> customScienceTiles;
  final Map<String, dynamic> syncMeta;
  final Map<String, dynamic> notifications;
  final Map<String, int> refinement;
  final bool mergedRemoteChanges;
  final List<String> conflictNotes;

  const _MergedVaultState({
    required this.periods,
    required this.logs,
    required this.memories,
    required this.profile,
    required this.unknownCycle,
    required this.unknownPeriod,
    required this.dietPreference,
    required this.onboardingComplete,
    required this.chatSession,
    this.customScienceTiles = const [],
    required this.syncMeta,
    required this.notifications,
    required this.refinement,
    required this.mergedRemoteChanges,
    required this.conflictNotes,
  });
}

/// Two-Tier Cloud Ground-Truth and Multi-Device Conflict-Safe Synchronization.
///
/// Tier 1 (`absolute_ground_truth`): user-verified period dates, bleed durations,
/// manual baseline inputs, daily logs, and audit trail.
/// Tier 2 (`full_companion_snapshot`): companion profile, settings, memories,
/// and chat continuity across devices.
class CloudGroundTruthService {
  static const String _firebaseBaseUrl =
      'https://luna-8ce40-default-rtdb.asia-southeast1.firebasedatabase.app';
  static const int _maxCasAttempts = 4;
  static const String _syncBasePrefsPrefix = 'cloud_sync_base_v1_';

  static VoidCallback? onLocalDataMerged;
  static Future<SyncResult?> Function()? onGoogleVaultSync;
  static Future<SyncResult?> Function()? onGoogleVaultPendingSync;

  @visibleForTesting
  static DateTime Function()? nowOverride;

  static DateTime _nowUtc() => (nowOverride?.call() ?? DateTime.now()).toUtc();

  /// Sanitizes user ID, email, or sync key for safe Firebase RTDB path usage.
  static String sanitizeAccountKey(String rawInput) {
    final trimmed = rawInput.trim().toLowerCase();
    if (trimmed.isEmpty) return 'anonymous_vault';
    return trimmed
        .replaceAll('@', '_at_')
        .replaceAll('.', '_')
        .replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
  }

  /// Gets or generates the active sync ID for this device.
  static String getOrCreateSyncId() {
    final stored = StorageService.getCloudSyncId();
    if (stored != null && stored.isNotEmpty) {
      return stored;
    }
    final profile = StorageService.getProfile();
    final generated = profile != null && profile.id.isNotEmpty
        ? 'luna_${profile.id}'
        : 'luna_${const Uuid().v4().substring(0, 8)}';
    StorageService.setCloudSyncId(generated);
    return generated;
  }

  static Future<void> _pending = Future.value();
  static int _globalCancelEpoch = 0;
  static final Map<String, int> _syncGenerationByKey = {};

  static Future<T> _inOrder<T>(Future<T> Function() action) {
    final result = _pending.then((_) => action());
    _pending = result.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return result;
  }

  static Future<void> finishPendingUploads() {
    _globalCancelEpoch++;
    return _pending;
  }

  @visibleForTesting
  static void resetQueueForTest() {
    _globalCancelEpoch++;
    _syncGenerationByKey.clear();
    _pending = Future.value();
    onLocalDataMerged = null;
    onGoogleVaultSync = null;
    onGoogleVaultPendingSync = null;
    nowOverride = null;
  }

  /// Syncs automatically after local mutations ONLY when user explicitly opted in
  /// (Google Vault linked OR legacy Sync ID configured). Pure local guests make zero network calls.
  static Future<SyncResult?> syncIfConnected() async {
    if (!StorageService.hasExplicitCloudOptIn()) return null;
    if (StorageService.getProfile() == null) return null;
    if (StorageService.isGoogleVaultEnabled && onGoogleVaultSync != null) {
      return onGoogleVaultSync!();
    }
    final legacyId = StorageService.getCloudSyncId()?.trim();
    if (legacyId == null || legacyId.isEmpty) return null;
    return syncAll(explicitSyncId: legacyId);
  }

  /// Flushes queued offline mutations on reconnect or resume when dirty.
  static Future<SyncResult?> syncIfPending({String? explicitSyncId}) async {
    if (!StorageService.hasPendingCloudSync()) return null;
    if (StorageService.getProfile() == null) return null;
    if (explicitSyncId == null) {
      if (!StorageService.hasExplicitCloudOptIn()) return null;
      if (StorageService.isGoogleVaultEnabled &&
          onGoogleVaultPendingSync != null) {
        return onGoogleVaultPendingSync!();
      }
      if (StorageService.isGoogleVaultEnabled && onGoogleVaultSync != null) {
        return onGoogleVaultSync!();
      }
      final legacyId = StorageService.getCloudSyncId()?.trim();
      if (legacyId == null || legacyId.isEmpty) return null;
      return syncAll(explicitSyncId: legacyId);
    }
    return syncAll(explicitSyncId: explicitSyncId);
  }

  /// Performs Fetch-Merge-Put sync so concurrent or offline edits on multiple devices
  /// converge deterministically without overwriting newer edits or resurrecting deletions.
  static Future<SyncResult> syncAll({String? explicitSyncId}) {
    final cancelEpoch = _globalCancelEpoch;
    final targetKey = sanitizeAccountKey(explicitSyncId ?? getOrCreateSyncId());
    final keyGen = (_syncGenerationByKey[targetKey] ?? 0) + 1;
    _syncGenerationByKey[targetKey] = keyGen;
    return _inOrder(() async {
      final latestForKey = _syncGenerationByKey[targetKey] ?? keyGen;
      if (cancelEpoch != _globalCancelEpoch ||
          (explicitSyncId == null && keyGen != latestForKey)) {
        return const SyncResult(success: false, message: 'Superseded by a later operation.');
      }
      return _upload(explicitSyncId);
    });
  }

  static Future<SyncResult> _upload(String? explicitSyncId) async {
    try {
      final initialProfile = StorageService.getProfile();
      if (initialProfile == null) {
        return const SyncResult(success: false, message: 'Create a profile before backing up.');
      }
      if (explicitSyncId != null && explicitSyncId.trim().isEmpty) {
        return const SyncResult(success: false, message: 'Please provide a valid Sync ID.');
      }
      final syncId = (explicitSyncId ?? getOrCreateSyncId()).trim();
      final sanitizedKey = sanitizeAccountKey(syncId);
      final url = Uri.parse('$_firebaseBaseUrl/luna/users/$sanitizedKey.json');
      final prefs = await SharedPreferences.getInstance();

      for (var attempt = 0; attempt < _maxCasAttempts; attempt++) {
        // 1. Fetch remote state + ETag before writing so concurrent devices are merged, never blindly clobbered.
        final getResponse = await http
            .get(url, headers: const {'X-Firebase-ETag': 'true'})
            .timeout(const Duration(seconds: 10));
        if (getResponse.statusCode != 404 &&
            (getResponse.statusCode < 200 || getResponse.statusCode >= 300)) {
          return SyncResult(
            success: false,
            message: 'Cloud sync failed checking remote state (Status ${getResponse.statusCode})',
          );
        }

        final etag = getResponse.headers['etag'];
        final serverNow = _parseHttpDate(getResponse.headers['date']);

        Map<String, dynamic>? remoteData;
        if (getResponse.statusCode >= 200 &&
            getResponse.statusCode < 300 &&
            getResponse.body.isNotEmpty &&
            getResponse.body.trim() != 'null') {
          try {
            final parsed = jsonDecode(getResponse.body);
            if (parsed is Map<String, dynamic>) {
              remoteData = parsed;
            } else if (parsed != null) {
              return const SyncResult(
                success: false,
                message: 'Remote backup format was unrecognized; preserved local and cloud state.',
              );
            }
          } catch (_) {
            return const SyncResult(
              success: false,
              message: 'Remote backup JSON was unreadable; preserved local and cloud state.',
            );
          }
        }

        // 2. Read authoritative local snapshot & revision/tombstone metadata
        final localSnapshot = await _readLocalSnapshotState();
        if (localSnapshot == null) {
          return const SyncResult(success: false, message: 'Create a profile before backing up.');
        }
        final base = _loadSyncBase(prefs, sanitizedKey);
        final adjustedLocalMeta = _prepareLocalMetaForMerge(
          rawLocalMeta: localSnapshot.syncMeta,
          localProfile: localSnapshot.profile,
          localPeriods: localSnapshot.periods,
          localLogs: localSnapshot.logs,
          localMemories: localSnapshot.memories,
          localUnknownCycle: localSnapshot.unknownCycle,
          localUnknownPeriod: localSnapshot.unknownPeriod,
          localDiet: localSnapshot.diet,
          localNotifications: localSnapshot.notifications,
          base: base,
          serverNow: serverNow,
        );

        // 3. Merge remote vault (if present) with local vault deterministically
        final merged = _mergeLocalWithRemote(
          syncId: syncId,
          sanitizedKey: sanitizedKey,
          localProfile: localSnapshot.profile,
          localPeriods: localSnapshot.periods,
          localLogs: localSnapshot.logs,
          localMemories: localSnapshot.memories,
          localUnknownCycle: localSnapshot.unknownCycle,
          localUnknownPeriod: localSnapshot.unknownPeriod,
          localDiet: localSnapshot.diet,
          localOnboarded: localSnapshot.onboardingComplete,
          localChat: localSnapshot.chatSession,
          localCustomScience: localSnapshot.customScienceTiles,
          localNotifications: localSnapshot.notifications,
          localRefinement: localSnapshot.refinement,
          localMeta: adjustedLocalMeta,
          remoteData: remoteData,
        );

        if (merged == null) {
          return const SyncResult(
            success: false,
            message: 'Remote vault failed validation; local changes preserved.',
          );
        }

        final now = _nextUploadTimestamp(merged.syncMeta, serverNow: serverNow);
        final periodRows = merged.periods.map((e) => e.toMap()).toList();
        final logRows = merged.logs.map((e) => e.toMap()).toList();
        final memoryRows = merged.memories.map((e) => e.toMap()).toList();

        final priorAuditRaw =
            (remoteData?['absolute_ground_truth'] as Map?)?['audit_trail'];
        final priorAudit = priorAuditRaw is List
            ? priorAuditRaw
                .whereType<Map>()
                .map((e) => Map<String, dynamic>.from(e))
                .toList()
            : <Map<String, dynamic>>[];
        final auditTrail = [
          ...priorAudit.length > 19
              ? priorAudit.sublist(priorAudit.length - 19)
              : priorAudit,
          {
            'timestamp': now.toIso8601String(),
            'event': merged.mergedRemoteChanges ? 'cloud_merge_sync' : 'cloud_sync',
            'periods_count': periodRows.length,
            'logs_count': logRows.length,
            'memories_count': memoryRows.length,
            'chat_count': merged.chatSession.length,
          }
        ];

        final absoluteGroundTruth = {
          'period_history': periodRows,
          'log_entries': logRows,
          'baseline': {
            'average_cycle_length': merged.profile.averageCycleLength,
            'average_period_length': merged.profile.averagePeriodLength,
            'is_cycle_length_unknown': merged.unknownCycle,
            'is_period_length_unknown': merged.unknownPeriod,
            'diet_preference': merged.dietPreference,
            if (merged.refinement.isNotEmpty) 'refinement': merged.refinement,
          },
          'audit_trail': auditTrail,
          'last_synced_at': now.toIso8601String(),
        };

        final fullCompanionSnapshot = {
          'profile': merged.profile.toMap(),
          'memories': memoryRows,
          'settings': {
            'onboarding_complete': merged.onboardingComplete,
            'diet_preference': merged.dietPreference,
            if (merged.notifications.isNotEmpty)
              'notifications': merged.notifications,
          },
          'chat_session': merged.chatSession,
          if (merged.customScienceTiles.isNotEmpty)
            'custom_science_tiles': merged.customScienceTiles,
          'snapshot_at': now.toIso8601String(),
        };

        final payload = {
          'account_key': sanitizedKey,
          'display_id': syncId,
          'updated_at': now.toIso8601String(),
          'schema_version': 5,
          'sync_meta': merged.syncMeta,
          'absolute_ground_truth': absoluteGroundTruth,
          'full_companion_snapshot': fullCompanionSnapshot,
        };

        // 4. Conditional Upload (uses If-Match ETag when RTDB/server provides one)
        final putHeaders = <String, String>{
          'Content-Type': 'application/json',
          if (etag != null && etag.isNotEmpty) 'If-Match': etag,
        };
        final putResponse = await http
            .put(
              url,
              headers: putHeaders,
              body: jsonEncode(payload),
            )
            .timeout(const Duration(seconds: 10));

        if (putResponse.statusCode == 412) {
          // Concurrent remote write raced between GET and PUT; re-fetch and re-merge.
          continue;
        }

        if (putResponse.statusCode >= 200 && putResponse.statusCode < 300) {
          // Check if local state mutated while PUT was awaiting network.
          final postPutSnapshot = await _readLocalSnapshotState();
          if (postPutSnapshot == null || postPutSnapshot.digest != localSnapshot.digest) {
            if (attempt + 1 < _maxCasAttempts) {
              continue;
            }
            return const SyncResult(
              success: false,
              message: 'Local data updated during sync; changes preserved for next sync.',
            );
          }

          try {
            if (merged.mergedRemoteChanges) {
              final metadata = <String, Object>{
                'user_profile': jsonEncode(merged.profile.toMap()),
                'cycle_length_unknown': merged.unknownCycle,
                'period_length_unknown': merged.unknownPeriod,
                'onboarding_complete': merged.onboardingComplete,
                'legacy_starts_migrated': true,
                'diet_preference': merged.dietPreference,
                'last_chat_session': jsonEncode(merged.chatSession),
                'custom_science_tiles': jsonEncode(merged.customScienceTiles),
                'cloud_sync_id': syncId.trim(),
                'last_cloud_sync_time': now.toIso8601String(),
                'sync_meta_v1': jsonEncode(merged.syncMeta),
                'cloud_sync_dirty': false,
                ...StorageService.metadataEntriesForNotifications(
                    merged.notifications),
                ...StorageService.metadataEntriesForRefinement(
                    merged.refinement),
              };
              await StorageService.replaceSnapshotRows(
                merged.periods,
                merged.logs,
                merged.memories,
                metadata,
              );
              await _saveSyncBase(
                prefs,
                sanitizedKey: sanitizedKey,
                syncMeta: merged.syncMeta,
                profile: merged.profile,
                periods: merged.periods,
                logs: merged.logs,
                memories: merged.memories,
                unknownCycle: merged.unknownCycle,
                unknownPeriod: merged.unknownPeriod,
                diet: merged.dietPreference,
                notifications: merged.notifications,
                updatedAt: now,
              );
              onLocalDataMerged?.call();
            } else {
              await StorageService.saveSyncMeta(merged.syncMeta);
              await StorageService.setCloudSyncId(syncId);
              await StorageService.setLastCloudSyncTime(now);
              await StorageService.clearCloudSyncDirty();
              await _saveSyncBase(
                prefs,
                sanitizedKey: sanitizedKey,
                syncMeta: merged.syncMeta,
                profile: merged.profile,
                periods: merged.periods,
                logs: merged.logs,
                memories: merged.memories,
                unknownCycle: merged.unknownCycle,
                unknownPeriod: merged.unknownPeriod,
                diet: merged.dietPreference,
                notifications: merged.notifications,
                updatedAt: now,
              );
            }
          } catch (_) {
            return const SyncResult(
              success: false,
              message: 'Cloud sync merge failed saving locally; local data preserved.',
            );
          }

          return SyncResult(
            success: true,
            message: merged.conflictsDetectedLabel,
            timestamp: now,
            mergedRemoteChanges: merged.mergedRemoteChanges,
            conflictsDetected: merged.conflictNotes.length,
            conflictNotes: merged.conflictNotes,
          );
        }

        return SyncResult(
          success: false,
          message: 'Cloud sync failed with code ${putResponse.statusCode}',
        );
      }

      return const SyncResult(
        success: false,
        message: 'Cloud vault changed concurrently on another device; local changes preserved.',
      );
    } catch (_) {
      return const SyncResult(
        success: false,
        message: 'Cloud sync unavailable (offline)',
      );
    }
  }

  /// Restores ground-truth and companion snapshot from Cloud Vault.
  /// Populates SQLite tables and SharedPreferences only after full validation succeeds.
  static Future<RestoreResult> restoreFromCloud(String rawSyncId) {
    _globalCancelEpoch++;
    return _inOrder(() => _restoreFromCloud(rawSyncId));
  }

  static Future<RestoreResult> _restoreFromCloud(String rawSyncId) async {
    try {
      if (rawSyncId.trim().isEmpty) {
        return const RestoreResult(
          success: false,
          message: 'Please enter a valid Sync ID or email.',
        );
      }
      final sanitizedKey = sanitizeAccountKey(rawSyncId);
      final url = Uri.parse('$_firebaseBaseUrl/luna/users/$sanitizedKey.json');
      final response = await http.get(url).timeout(const Duration(seconds: 10));

      if (response.statusCode < 200 || response.statusCode >= 300) {
        return RestoreResult(
          success: false,
          message: 'Could not fetch cloud vault (Status ${response.statusCode})',
        );
      }

      if (response.body.isEmpty || response.body.trim() == 'null') {
        return const RestoreResult(
          success: false,
          message: 'No cloud vault found for this ID or email.',
        );
      }

      final decoded = jsonDecode(response.body);
      if (decoded is! Map<String, dynamic>) {
        return const RestoreResult(
          success: false,
          message: 'Cloud vault payload is malformed.',
        );
      }
      return await restoreSnapshot(decoded, rawSyncId);
    } catch (e) {
      return RestoreResult(success: false, message: 'Could not restore the cloud vault: $e');
    }
  }

  static Future<RestoreResult> restoreSnapshot(Map<String, dynamic> data, String syncId) async {
    try {
      if (syncId.trim().isEmpty) {
        throw const FormatException('Empty Sync ID.');
      }
      final sanitizedKey = sanitizeAccountKey(syncId);
      if ((data['schema_version'] != 5 && data['schema_version'] != 6) ||
          data['account_key'] != sanitizedKey) {
        throw const FormatException('Unrecognized snapshot or account.');
      }
      final absolute = data['absolute_ground_truth'] as Map;
      final snapshot = data['full_companion_snapshot'] as Map;
      final auditList = absolute['audit_trail'];
      if (auditList is! List || auditList.isEmpty) {
        throw const FormatException('Missing audit_trail in backup.');
      }
      final counts = auditList.last as Map;
      final baseline = absolute['baseline'] as Map;
      final settings = snapshot['settings'] as Map;
      final rawProfile = UserProfile.fromMap(Map<String, dynamic>.from(snapshot['profile'] as Map));
      if (rawProfile.id.trim().isEmpty ||
          rawProfile.name.trim().isEmpty ||
          rawProfile.averageCycleLength < 1 ||
          rawProfile.averageCycleLength > 180 ||
          rawProfile.averagePeriodLength < 1 ||
          rawProfile.averagePeriodLength > 30) {
        throw const FormatException('Invalid profile metadata.');
      }
      List<Map<String, dynamic>> rows(
        Map tier,
        String field,
        String countName, {
        bool legacyEmptyAllowed = false,
      }) {
        final raw = tier[field];
        final count = counts[countName];
        if (raw == null && (count == 0 || (count == null && legacyEmptyAllowed))) return [];
        if (raw is! List || (count != null && raw.length != count)) {
          throw FormatException('Incomplete $field in backup.');
        }
        return raw.map((e) => Map<String, dynamic>.from(e as Map)).toList();
      }

      final periods = rows(absolute, 'period_history', 'periods_count')
          .map(PeriodEntry.fromMap)
          .toList();
      for (final p in periods) {
        if (p.id.trim().isEmpty) {
          throw const FormatException('Invalid period ID in backup.');
        }
        if (p.endDate != null &&
            p.endDate!.toCalendarDate().isBefore(p.startDate.toCalendarDate())) {
          throw const FormatException('Invalid period range in backup.');
        }
      }
      periods.sort((a, b) => b.startDate.toCalendarDate().compareTo(a.startDate.toCalendarDate()));
      final profile = periods.isNotEmpty
          ? rawProfile.copyWith(lastPeriodStart: periods.first.startDate.toCalendarDate())
          : rawProfile;

      final logs = rows(absolute, 'log_entries', 'logs_count')
          .map(LogEntry.fromMap)
          .toList();
      for (final l in logs) {
        if (l.id.trim().isEmpty) {
          throw const FormatException('Invalid log ID in backup.');
        }
      }
      // Legacy v1.1.24.61 backups did not include memories_count/chat_count in audit_trail
      // and Firebase RTDB strips empty [] arrays to null.
      final memories = rows(
        snapshot,
        'memories',
        'memories_count',
        legacyEmptyAllowed: true,
      ).map(LunaMemoryEntry.fromMap).toList();
      for (final m in memories) {
        if (m.id.trim().isEmpty) {
          throw const FormatException('Invalid memory ID in backup.');
        }
      }
      final chat = rows(
        snapshot,
        'chat_session',
        'chat_count',
        legacyEmptyAllowed: true,
      );
      final customScience = (snapshot['custom_science_tiles'] is List)
          ? (snapshot['custom_science_tiles'] as List)
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList()
          : const <Map<String, dynamic>>[];
      final diet = settings['diet_preference'] as String? ??
          baseline['diet_preference'] as String? ??
          'veg';
      final unknownCycle = baseline['is_cycle_length_unknown'] as bool? ?? false;
      final unknownPeriod = baseline['is_period_length_unknown'] as bool? ?? false;
      final onboarded = settings['onboarding_complete'] as bool? ?? true;
      final notificationsRaw = settings['notifications'];
      final notifications = notificationsRaw is Map
          ? Map<String, dynamic>.from(notificationsRaw)
          : const <String, dynamic>{};
      final refinementRaw = baseline['refinement'];
      final refinement = refinementRaw is Map
          ? Map<String, dynamic>.from(refinementRaw)
          : const <String, dynamic>{};

      final snapshotFallbackIso = _snapshotFallbackIso(
        data: data,
        absolute: absolute,
        snapshot: snapshot,
        counts: counts,
      );

      final normalizedMeta = data['sync_meta'] is Map
          ? _normalizeSyncMeta(
              Map<String, dynamic>.from(data['sync_meta'] as Map),
              fallbackIso: snapshotFallbackIso,
              periods: periods,
              logs: logs,
              memories: memories,
            )
          : _bootstrapSyncMeta(
              fallbackIso: snapshotFallbackIso,
              periods: periods,
              logs: logs,
              memories: memories,
            );

      final now = _nowUtc();
      final metadata = <String, Object>{
        'user_profile': jsonEncode(profile.toMap()),
        'cycle_length_unknown': unknownCycle,
        'period_length_unknown': unknownPeriod,
        'onboarding_complete': onboarded,
        'legacy_starts_migrated': true,
        'diet_preference': diet,
        'last_chat_session': jsonEncode(chat),
        'custom_science_tiles': jsonEncode(customScience),
        'cloud_sync_id': syncId.trim(),
        'last_cloud_sync_time': now.toIso8601String(),
        'sync_meta_v1': jsonEncode(normalizedMeta),
        'cloud_sync_dirty': false,
        ...StorageService.metadataEntriesForNotifications(notifications),
        ...StorageService.metadataEntriesForRefinement(refinement),
      };
      await StorageService.replaceSnapshotRows(periods, logs, memories, metadata);
      final prefs = await SharedPreferences.getInstance();
      await _saveSyncBase(
        prefs,
        sanitizedKey: sanitizedKey,
        syncMeta: normalizedMeta,
        profile: profile,
        periods: periods,
        logs: logs,
        memories: memories,
        unknownCycle: unknownCycle,
        unknownPeriod: unknownPeriod,
        diet: diet,
        notifications: StorageService.getNotificationPreferencesMap(),
        updatedAt: _ts(snapshotFallbackIso),
      );
      onLocalDataMerged?.call();
      return RestoreResult(
        success: true,
        message: 'Restored cloud vault',
        cyclesRestored: periods.length,
        logsRestored: logs.length,
        memoriesRestored: memories.length,
        restoredProfile: profile,
      );
    } catch (e) {
      return RestoreResult(success: false, message: 'Could not restore the cloud vault: $e');
    }
  }

  /// Irreversibly wipes the user's cloud vault from Firebase Realtime Database.
  static Future<bool> wipeCloudData(String rawSyncId) {
    _globalCancelEpoch++;
    return _inOrder(() => _wipeCloudData(rawSyncId));
  }

  static Future<bool> _wipeCloudData(String rawSyncId) async {
    try {
      if (rawSyncId.trim().isEmpty) return false;
      final sanitizedKey = sanitizeAccountKey(rawSyncId);
      final url = Uri.parse('$_firebaseBaseUrl/luna/users/$sanitizedKey.json');
      final response = await http.delete(url).timeout(const Duration(seconds: 10));
      if (response.statusCode < 200 || response.statusCode >= 300) return false;
      await StorageService.clearCloudSyncId();
      await StorageService.clearLastCloudSyncTime();
      await StorageService.clearCloudSyncDirty();
      await StorageService.removeScopedKey('$_syncBasePrefsPrefix$sanitizedKey');
      return true;
    } catch (_) {
      return false;
    }
  }

  // ── Deterministic Fetch-Merge-Put Internals ───────────────────────────────

  static _MergedVaultState? _mergeLocalWithRemote({
    required String syncId,
    required String sanitizedKey,
    required UserProfile localProfile,
    required List<PeriodEntry> localPeriods,
    required List<LogEntry> localLogs,
    required List<LunaMemoryEntry> localMemories,
    required bool localUnknownCycle,
    required bool localUnknownPeriod,
    required String localDiet,
    required bool localOnboarded,
    required List<Map<String, dynamic>> localChat,
    List<Map<String, dynamic>> localCustomScience = const [],
    required Map<String, dynamic> localNotifications,
    required Map<String, int> localRefinement,
    required Map<String, dynamic> localMeta,
    required Map<String, dynamic>? remoteData,
  }) {
    final localFallbackTs = _resolveLocalFallbackTs(localMeta, localProfile);
    final normedLocalMeta = _ensureRevsPopulated(
      localMeta,
      periods: localPeriods,
      logs: localLogs,
      memories: localMemories,
      fallbackIso: localFallbackTs.toIso8601String(),
      useItemDateFloor: localMeta['profile_updated_at'] == null,
    );

    if (remoteData == null) {
      return _MergedVaultState(
        periods: localPeriods,
        logs: localLogs,
        memories: localMemories,
        profile: localProfile,
        unknownCycle: localUnknownCycle,
        unknownPeriod: localUnknownPeriod,
        dietPreference: localDiet,
        onboardingComplete: localOnboarded,
        chatSession: localChat,
        customScienceTiles: localCustomScience,
        syncMeta: normedLocalMeta,
        notifications: localNotifications,
        refinement: localRefinement,
        mergedRemoteChanges: false,
        conflictNotes: const [],
      );
    }

    try {
      if ((remoteData['schema_version'] != 5 &&
              remoteData['schema_version'] != 6) ||
          remoteData['account_key'] != sanitizedKey) {
        return null;
      }
      final absolute = remoteData['absolute_ground_truth'] as Map;
      final snapshot = remoteData['full_companion_snapshot'] as Map;
      final baseline = absolute['baseline'] as Map? ?? const {};
      final settings = snapshot['settings'] as Map? ?? const {};
      final rawRemoteProfile = snapshot['profile'];
      final UserProfile remoteProfile;
      final bool hasRemoteProfile;
      if (rawRemoteProfile is Map) {
        remoteProfile = UserProfile.fromMap(Map<String, dynamic>.from(rawRemoteProfile));
        if (remoteProfile.id.trim().isEmpty ||
            remoteProfile.name.trim().isEmpty ||
            remoteProfile.averageCycleLength < 1 ||
            remoteProfile.averageCycleLength > 180 ||
            remoteProfile.averagePeriodLength < 1 ||
            remoteProfile.averagePeriodLength > 30) {
          return null;
        }
        hasRemoteProfile = true;
      } else if (rawRemoteProfile == null) {
        remoteProfile = localProfile;
        hasRemoteProfile = false;
      } else {
        return null;
      }

      final remotePeriods = ((absolute['period_history'] as List?) ?? const [])
          .map((e) => PeriodEntry.fromMap(Map<String, dynamic>.from(e as Map)))
          .toList();
      final remoteLogs = ((absolute['log_entries'] as List?) ?? const [])
          .map((e) => LogEntry.fromMap(Map<String, dynamic>.from(e as Map)))
          .toList();
      final remoteMemories = ((snapshot['memories'] as List?) ?? const [])
          .map((e) => LunaMemoryEntry.fromMap(Map<String, dynamic>.from(e as Map)))
          .toList();
      final remoteChat = ((snapshot['chat_session'] as List?) ?? const [])
          .map((e) => Map<String, dynamic>.from(e as Map))
          .toList();
      final remoteCustomScience = ((snapshot['custom_science_tiles'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();

      final remoteUpdatedIso = _snapshotFallbackIso(
        data: remoteData,
        absolute: absolute,
        snapshot: snapshot,
        counts: (absolute['audit_trail'] is List && (absolute['audit_trail'] as List).isNotEmpty)
            ? (absolute['audit_trail'] as List).last as Map?
            : null,
      );
      final remoteMetaRaw = remoteData['sync_meta'] is Map
          ? Map<String, dynamic>.from(remoteData['sync_meta'] as Map)
          : _bootstrapSyncMeta(
              fallbackIso: remoteUpdatedIso,
              periods: remotePeriods,
              logs: remoteLogs,
              memories: remoteMemories,
            );
      final normedRemoteMeta = _normalizeSyncMeta(
        remoteMetaRaw,
        fallbackIso: remoteUpdatedIso,
        periods: remotePeriods,
        logs: remoteLogs,
        memories: remoteMemories,
      );

      final conflictNotes = <String>[];
      var mergedRemoteChanges = false;

      // 1. Merge Tombstones (latest delete wins at that timestamp)
      final mergedPeriodTombs = _mergeTimestampMaps(
        Map<String, String>.from(normedLocalMeta['period_tombstones'] as Map),
        Map<String, String>.from(normedRemoteMeta['period_tombstones'] as Map),
      );
      final mergedLogTombs = _mergeTimestampMaps(
        Map<String, String>.from(normedLocalMeta['log_tombstones'] as Map),
        Map<String, String>.from(normedRemoteMeta['log_tombstones'] as Map),
      );
      final mergedMemTombs = _mergeTimestampMaps(
        Map<String, String>.from(normedLocalMeta['memory_tombstones'] as Map),
        Map<String, String>.from(normedRemoteMeta['memory_tombstones'] as Map),
      );

      // 2. Merge Period History (respecting ID identity edits + day tombstones + newest rev)
      final localPeriodRevs =
          Map<String, String>.from(normedLocalMeta['period_revs'] as Map);
      final remotePeriodRevs =
          Map<String, String>.from(normedRemoteMeta['period_revs'] as Map);

      DateTime periodRev(PeriodEntry p, Map<String, String> revs, String fbIso) {
        final dk = _dayKey(p.startDate);
        final byId = revs[p.id];
        final byDay = revs['day:$dk'];
        if (byId == null && byDay == null) return _ts(fbIso);
        if (byId == null) return _ts(byDay);
        if (byDay == null) return _ts(byId);
        final tsId = _ts(byId);
        final tsDay = _ts(byDay);
        return tsDay.isAfter(tsId) ? tsDay : tsId;
      }

      bool isPeriodDeleted(PeriodEntry p, DateTime rev) {
        final dk = _dayKey(p.startDate);
        final idDel = mergedPeriodTombs[p.id];
        final dayDel = mergedPeriodTombs['day:$dk'];
        if (idDel != null && _ts(idDel).isAfter(rev)) return true;
        if (dayDel != null && _ts(dayDel).isAfter(rev)) return true;
        return false;
      }

      bool periodsDiffer(PeriodEntry a, PeriodEntry b) {
        return _dayKey(a.startDate) != _dayKey(b.startDate) ||
            _nullableDayKey(a.endDate) != _nullableDayKey(b.endDate) ||
            a.bleedDurationDays != b.bleedDurationDays ||
            a.isUserSpecifiedDuration != b.isUserSpecifiedDuration ||
            a.source != b.source;
      }

      final remoteById = {for (final rp in remotePeriods) rp.id: rp};
      final survivingById = <String, ({PeriodEntry entry, DateTime rev, bool fromRemote})>{};
      for (final lp in localPeriods) {
        final rev = periodRev(lp, localPeriodRevs, localFallbackTs.toIso8601String());
        if (isPeriodDeleted(lp, rev)) {
          final movedRemote = remoteById[lp.id];
          if (movedRemote != null &&
              _dayKey(movedRemote.startDate) != _dayKey(lp.startDate)) {
            conflictNotes.add(
              'Resolved period conflict (${lp.id}): kept remote start ${_dayKey(movedRemote.startDate)} over stale ${_dayKey(lp.startDate)}',
            );
          }
          mergedRemoteChanges = true;
          continue;
        }
        survivingById[lp.id] = (entry: lp, rev: rev, fromRemote: false);
      }
      for (final rp in remotePeriods) {
        final rev = periodRev(rp, remotePeriodRevs, remoteUpdatedIso);
        if (isPeriodDeleted(rp, rev)) continue;
        final existing = survivingById[rp.id];
        if (existing == null) {
          survivingById[rp.id] = (entry: rp, rev: rev, fromRemote: true);
          mergedRemoteChanges = true;
        } else if (periodsDiffer(existing.entry, rp)) {
          final lDk = _dayKey(existing.entry.startDate);
          final rDk = _dayKey(rp.startDate);
          if (rev.isAfter(existing.rev)) {
            conflictNotes.add(
              lDk != rDk
                  ? 'Resolved period conflict (${rp.id}): kept remote start $rDk over $lDk'
                  : 'Resolved period conflict (${rp.id}): kept newer remote duration/end for $rDk',
            );
            survivingById[rp.id] = (entry: rp, rev: rev, fromRemote: true);
            mergedRemoteChanges = true;
          } else {
            conflictNotes.add(
              lDk != rDk
                  ? 'Resolved period conflict (${rp.id}): kept local start $lDk over remote $rDk'
                  : 'Resolved period conflict (${rp.id}): kept newer local duration/end for $lDk',
            );
          }
        }
      }

      // Deduplicate by calendar startDayKey keeping higher revision (preserving stop metadata if missing on winner)
      final byDayPeriod = <String, ({PeriodEntry entry, DateTime rev})>{};
      for (final item in survivingById.values) {
        final dk = _dayKey(item.entry.startDate);
        final prev = byDayPeriod[dk];
        if (prev == null) {
          byDayPeriod[dk] = (entry: item.entry, rev: item.rev);
        } else if (item.rev.isAfter(prev.rev)) {
          var winner = item.entry;
          if (winner.endDate == null && prev.entry.endDate != null) {
            winner = winner.copyWith(
              endDate: prev.entry.endDate,
              bleedDurationDays: prev.entry.bleedDurationDays,
              isUserSpecifiedDuration: prev.entry.isUserSpecifiedDuration,
            );
          }
          byDayPeriod[dk] = (entry: winner, rev: item.rev);
          mergedRemoteChanges = true;
        } else if (prev.entry.endDate == null && item.entry.endDate != null) {
          byDayPeriod[dk] = (
            entry: prev.entry.copyWith(
              endDate: item.entry.endDate,
              bleedDurationDays: item.entry.bleedDurationDays,
              isUserSpecifiedDuration: item.entry.isUserSpecifiedDuration,
            ),
            rev: prev.rev,
          );
          mergedRemoteChanges = true;
        }
      }
      final mergedPeriodsAsc = byDayPeriod.values.map((e) => e.entry).toList()
        ..sort((a, b) =>
            a.startDate.toCalendarDate().compareTo(b.startDate.toCalendarDate()));
      final recomputedPeriods = <PeriodEntry>[];
      final mergedPeriodRevs = <String, String>{};
      final mergedPeriodDayKeys = <String>{};
      for (int i = 0; i < mergedPeriodsAsc.length; i++) {
        final cur = mergedPeriodsAsc[i];
        final dk = _dayKey(cur.startDate);
        mergedPeriodDayKeys.add(dk);
        final revDt = byDayPeriod[dk]!.rev;
        final revIso = revDt.toIso8601String();
        mergedPeriodRevs[cur.id] = revIso;
        mergedPeriodRevs['day:$dk'] = revIso;

        // Prune obsolete period tombstones superseded by a live survivor at >= revision
        final idTomb = mergedPeriodTombs[cur.id];
        if (idTomb != null && !revDt.isBefore(_ts(idTomb))) {
          mergedPeriodTombs.remove(cur.id);
        }
        final dayTomb = mergedPeriodTombs['day:$dk'];
        if (dayTomb != null && !revDt.isBefore(_ts(dayTomb))) {
          mergedPeriodTombs.remove('day:$dk');
        }

        if (i + 1 < mergedPeriodsAsc.length && cur.endDate != null) {
          final nextStart = mergedPeriodsAsc[i + 1].startDate.toCalendarDate();
          if (!cur.endDate!.toCalendarDate().isBefore(nextStart)) {
            conflictNotes.add(
              'Period on $dk overlaps next cycle start ${_dayKey(nextStart)}; preserved both for review',
            );
          }
        }

        final gap = i + 1 < mergedPeriodsAsc.length
            ? mergedPeriodsAsc[i + 1]
                .startDate
                .calendarDaysDifference(cur.startDate)
            : null;
        recomputedPeriods.add(PeriodEntry(
          id: cur.id,
          startDate: cur.startDate.toCalendarDate(),
          endDate: cur.endDate?.toCalendarDate(),
          bleedDurationDays: cur.bleedDurationDays,
          isUserSpecifiedDuration: cur.isUserSpecifiedDuration,
          actualCycleLength: gap,
          source: cur.source,
        ));
      }
      final mergedPeriodsDesc = recomputedPeriods.reversed.toList();

      // 3. Merge Daily Logs (by dayKey + field-level newer-wins + symptom union)
      final localLogRevs = Map<String, String>.from(normedLocalMeta['log_revs'] as Map);
      final remoteLogRevs = Map<String, String>.from(normedRemoteMeta['log_revs'] as Map);
      final localLogMap = <String, LogEntry>{
        for (final l in localLogs) _dayKey(l.date): l,
      };
      final remoteLogMap = <String, LogEntry>{
        for (final l in remoteLogs) _dayKey(l.date): l,
      };
      final allLogDays = {...localLogMap.keys, ...remoteLogMap.keys};
      final mergedLogs = <LogEntry>[];
      final mergedLogRevs = <String, String>{};

      bool logsDiffer(LogEntry a, LogEntry b) {
        return a.id != b.id ||
            a.mood != b.mood ||
            a.energyLevel != b.energyLevel ||
            a.sleepQuality != b.sleepQuality ||
            a.flow != b.flow ||
            a.cramps != b.cramps ||
            a.notes != b.notes ||
            a.periodStarted != b.periodStarted ||
            !listEquals(a.symptoms, b.symptoms);
      }

      for (final dk in allLogDays) {
        final ll = localLogMap[dk];
        final rl = remoteLogMap[dk];
        final lRev = _ts(localLogRevs[dk] ?? localFallbackTs.toIso8601String());
        final rRev = _ts(remoteLogRevs[dk] ?? remoteUpdatedIso);
        final delTs = mergedLogTombs[dk] != null ? _ts(mergedLogTombs[dk]) : null;

        final lAlive = ll != null && (delTs == null || !delTs.isAfter(lRev));
        final rAlive = rl != null && (delTs == null || !delTs.isAfter(rRev));
        if (!lAlive && !rAlive) {
          if (ll != null) mergedRemoteChanges = true;
          continue;
        }
        late final LogEntry winning;
        late final DateTime winRev;
        if (lAlive && !rAlive) {
          winning = ll;
          winRev = lRev;
        } else if (!lAlive && rAlive) {
          winning = rl;
          winRev = rRev;
          mergedRemoteChanges = true;
        } else {
          final localNewer = !rRev.isAfter(lRev);
          final newer = localNewer ? ll! : rl!;
          final older = localNewer ? rl! : ll!;
          winRev = localNewer ? lRev : rRev;
          final mergedSymptoms = LogEntry.canonicalizeSymptoms([
            ...older.symptoms,
            ...newer.symptoms,
          ]);
          winning = LogEntry(
            id: newer.id,
            date: newer.date.toCalendarDate(),
            mood: newer.mood ?? older.mood,
            energyLevel: newer.energyLevel ?? older.energyLevel,
            sleepQuality: newer.sleepQuality ?? older.sleepQuality,
            flow: newer.flow ?? older.flow,
            cramps: newer.cramps ?? older.cramps,
            symptoms: mergedSymptoms,
            notes: newer.notes ?? older.notes,
            periodStarted: mergedPeriodDayKeys.contains(dk),
          );
        }
        final syncedStart = mergedPeriodDayKeys.contains(dk);
        final finalLog = winning.periodStarted == syncedStart
            ? winning
            : winning.copyWith(periodStarted: syncedStart);
        if (ll == null || logsDiffer(finalLog, ll)) {
          mergedRemoteChanges = true;
        }
        if (delTs != null && !winRev.isBefore(delTs)) {
          mergedLogTombs.remove(dk);
        }
        mergedLogs.add(finalLog);
        mergedLogRevs[dk] = winRev.toIso8601String();
      }

      // Ensure every surviving period day has a log start flag & valid revision when missing locally/remotely
      final coveredDays = mergedLogs.map((l) => _dayKey(l.date)).toSet();
      for (final p in mergedPeriodsDesc) {
        final dk = _dayKey(p.startDate);
        if (!coveredDays.contains(dk)) {
          mergedLogs.add(LogEntry(
            id: PeriodEntry.newId(),
            date: p.startDate.toCalendarDate(),
            symptoms: const [],
            periodStarted: true,
          ));
          mergedLogRevs[dk] = byDayPeriod[dk]!.rev.toIso8601String();
          mergedRemoteChanges = true;
        }
      }
      mergedLogs.sort((a, b) => b.date.compareTo(a.date));

      // 4. Merge Memories (respect tombstones & ID revisions)
      final localMemRevs =
          Map<String, String>.from(normedLocalMeta['memory_revs'] as Map);
      final remoteMemRevs =
          Map<String, String>.from(normedRemoteMeta['memory_revs'] as Map);
      final localMemMap = {for (final m in localMemories) m.id: m};
      final remoteMemMap = {for (final m in remoteMemories) m.id: m};
      final allMemIds = {...localMemMap.keys, ...remoteMemMap.keys};
      final mergedMemories = <LunaMemoryEntry>[];
      final mergedMemRevs = <String, String>{};

      for (final id in allMemIds) {
        final lm = localMemMap[id];
        final rm = remoteMemMap[id];
        final lRev = _ts(localMemRevs[id] ?? lm?.createdAt.toUtc().toIso8601String());
        final rRev = _ts(remoteMemRevs[id] ?? rm?.createdAt.toUtc().toIso8601String());
        final delTs = mergedMemTombs[id] != null ? _ts(mergedMemTombs[id]) : null;
        final lAlive = lm != null && (delTs == null || !delTs.isAfter(lRev));
        final rAlive = rm != null && (delTs == null || !delTs.isAfter(rRev));
        if (!lAlive && !rAlive) {
          if (lm != null) mergedRemoteChanges = true;
          continue;
        }
        late final LunaMemoryEntry winningMem;
        late final DateTime winMemRev;
        if (lAlive && !rAlive) {
          winningMem = lm;
          winMemRev = lRev;
        } else if (!lAlive && rAlive) {
          winningMem = rm;
          winMemRev = rRev;
          mergedRemoteChanges = true;
        } else {
          final pickRemote = rRev.isAfter(lRev);
          winningMem = pickRemote ? rm! : lm!;
          winMemRev = pickRemote ? rRev : lRev;
          if (pickRemote &&
              (rm!.content != lm!.content ||
                  rm.category != lm.category ||
                  rm.lastSurfaced?.toIso8601String() !=
                      lm.lastSurfaced?.toIso8601String())) {
            mergedRemoteChanges = true;
          }
        }
        if (delTs != null && !winMemRev.isBefore(delTs)) {
          mergedMemTombs.remove(id);
        }
        mergedMemories.add(winningMem);
        mergedMemRevs[id] = winMemRev.toIso8601String();
      }
      mergedMemories.sort((a, b) => b.createdAt.compareTo(a.createdAt));

      // 5. Merge Profile & Baseline (newer wins, always anchored to merged periods)
      final localProfTs = _ts(normedLocalMeta['profile_updated_at'] as String?);
      final remoteProfTs = hasRemoteProfile
          ? _ts(normedRemoteMeta['profile_updated_at'] as String? ?? remoteUpdatedIso)
          : DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
      final useRemoteProfile = hasRemoteProfile && remoteProfTs.isAfter(localProfTs);
      final baseProfile = useRemoteProfile ? remoteProfile : localProfile;
      final newestAnchor = mergedPeriodsDesc.isNotEmpty
          ? mergedPeriodsDesc.first.startDate.toCalendarDate()
          : null;
      final mergedProfile = UserProfile(
        id: baseProfile.id,
        name: baseProfile.name,
        averageCycleLength: baseProfile.averageCycleLength,
        averagePeriodLength: baseProfile.averagePeriodLength,
        lastPeriodStart: newestAnchor,
        createdAt: baseProfile.createdAt,
      );

      final unknownCycle = useRemoteProfile
          ? (baseline['is_cycle_length_unknown'] as bool? ?? localUnknownCycle)
          : localUnknownCycle;
      final unknownPeriod = useRemoteProfile
          ? (baseline['is_period_length_unknown'] as bool? ?? localUnknownPeriod)
          : localUnknownPeriod;
      final diet = useRemoteProfile
          ? (settings['diet_preference'] as String? ??
              baseline['diet_preference'] as String? ??
              localDiet)
          : localDiet;
      final onboarded = localOnboarded || (settings['onboarding_complete'] as bool? ?? false);

      final remoteNotifRaw = settings['notifications'];
      final remoteNotif = remoteNotifRaw is Map
          ? Map<String, dynamic>.from(remoteNotifRaw)
          : const <String, dynamic>{};
      final mergedNotifications = useRemoteProfile && remoteNotif.isNotEmpty
          ? {...localNotifications, ...remoteNotif}
          : {...remoteNotif, ...localNotifications};
      final remoteRefRaw = baseline['refinement'];
      final remoteRef = <String, int>{};
      if (remoteRefRaw is Map) {
        remoteRefRaw.forEach((k, v) {
          if (v is num) remoteRef[k.toString()] = v.toInt();
        });
      }
      final mergedRefinement = useRemoteProfile && remoteRef.isNotEmpty
          ? {...localRefinement, ...remoteRef}
          : {...remoteRef, ...localRefinement};

      final mergedChat = _mergeChatSessions(localChat, remoteChat);
      final mergedScienceTiles = _mergeScienceTileMaps(localCustomScience, remoteCustomScience);
      if (useRemoteProfile ||
          mergedProfile.lastPeriodStart != localProfile.lastPeriodStart?.toCalendarDate() ||
          unknownCycle != localUnknownCycle ||
          unknownPeriod != localUnknownPeriod ||
          diet != localDiet ||
          onboarded != localOnboarded ||
          jsonEncode(mergedNotifications) != jsonEncode(localNotifications) ||
          jsonEncode(mergedChat) != jsonEncode(localChat) ||
          jsonEncode(mergedScienceTiles) != jsonEncode(localCustomScience)) {
        mergedRemoteChanges = true;
      }

      final nextProfileIso =
          (useRemoteProfile ? remoteProfTs : localProfTs).toIso8601String();
      final mergedMeta = <String, dynamic>{
        'period_revs': mergedPeriodRevs,
        'log_revs': mergedLogRevs,
        'memory_revs': mergedMemRevs,
        'period_tombstones': mergedPeriodTombs,
        'log_tombstones': mergedLogTombs,
        'memory_tombstones': mergedMemTombs,
        'profile_updated_at': nextProfileIso,
      };

      return _MergedVaultState(
        periods: mergedPeriodsDesc,
        logs: mergedLogs,
        memories: mergedMemories,
        profile: mergedProfile,
        unknownCycle: unknownCycle,
        unknownPeriod: unknownPeriod,
        dietPreference: diet,
        onboardingComplete: onboarded,
        chatSession: mergedChat,
        customScienceTiles: mergedScienceTiles,
        syncMeta: mergedMeta,
        notifications: mergedNotifications,
        refinement: mergedRefinement,
        mergedRemoteChanges: mergedRemoteChanges,
        conflictNotes: conflictNotes,
      );
    } catch (_) {
      return null;
    }
  }

  static Map<String, dynamic> _bootstrapSyncMeta({
    required String fallbackIso,
    required List<PeriodEntry> periods,
    required List<LogEntry> logs,
    required List<LunaMemoryEntry> memories,
  }) {
    return {
      'period_revs': {
        for (final p in periods) ...{
          p.id: fallbackIso,
          'day:${_dayKey(p.startDate)}': fallbackIso,
        },
      },
      'log_revs': {
        for (final l in logs) _dayKey(l.date): fallbackIso,
      },
      'memory_revs': {
        for (final m in memories) m.id: fallbackIso,
      },
      'period_tombstones': <String, String>{},
      'log_tombstones': <String, String>{},
      'memory_tombstones': <String, String>{},
      'profile_updated_at': fallbackIso,
    };
  }

  static Map<String, dynamic> _ensureRevsPopulated(
    Map<String, dynamic> rawMeta, {
    required List<PeriodEntry> periods,
    required List<LogEntry> logs,
    required List<LunaMemoryEntry> memories,
    required String fallbackIso,
    bool useItemDateFloor = false,
  }) =>
      _normalizeSyncMeta(
        rawMeta,
        fallbackIso: fallbackIso,
        periods: periods,
        logs: logs,
        memories: memories,
        useItemDateFloor: useItemDateFloor,
      );

  static Map<String, dynamic> _normalizeSyncMeta(
    Map<String, dynamic> rawMeta, {
    required String fallbackIso,
    required List<PeriodEntry> periods,
    required List<LogEntry> logs,
    required List<LunaMemoryEntry> memories,
    bool useItemDateFloor = false,
  }) {
    final pRevs = Map<String, String>.from(rawMeta['period_revs'] as Map? ?? const {});
    final lRevs = Map<String, String>.from(rawMeta['log_revs'] as Map? ?? const {});
    final mRevs = Map<String, String>.from(rawMeta['memory_revs'] as Map? ?? const {});
    final fbTs = _ts(fallbackIso);
    for (final p in periods) {
      final dk = 'day:${_dayKey(p.startDate)}';
      final pDateTs = p.startDate.toCalendarDate().toUtc();
      final itemFb = useItemDateFloor && pDateTs.isAfter(fbTs)
          ? pDateTs.toIso8601String()
          : fallbackIso;
      pRevs.putIfAbsent(p.id, () => pRevs[dk] ?? itemFb);
      pRevs.putIfAbsent(dk, () => pRevs[p.id] ?? itemFb);
    }
    for (final l in logs) {
      final lDateTs = l.date.toCalendarDate().toUtc();
      final itemFb = useItemDateFloor && lDateTs.isAfter(fbTs)
          ? lDateTs.toIso8601String()
          : fallbackIso;
      lRevs.putIfAbsent(_dayKey(l.date), () => itemFb);
    }
    for (final m in memories) {
      mRevs.putIfAbsent(m.id, () => m.createdAt.toUtc().toIso8601String());
    }
    return {
      'period_revs': pRevs,
      'log_revs': lRevs,
      'memory_revs': mRevs,
      'period_tombstones':
          Map<String, String>.from(rawMeta['period_tombstones'] as Map? ?? const {}),
      'log_tombstones':
          Map<String, String>.from(rawMeta['log_tombstones'] as Map? ?? const {}),
      'memory_tombstones':
          Map<String, String>.from(rawMeta['memory_tombstones'] as Map? ?? const {}),
      'profile_updated_at': rawMeta['profile_updated_at'] as String? ?? fallbackIso,
    };
  }

  static Future<_LocalSnapshotState?> _readLocalSnapshotState() async {
    final profile = StorageService.getProfile();
    if (profile == null) return null;
    final tables = await StorageService.readSnapshotRows();
    final periods = tables['period_history']!.map(PeriodEntry.fromMap).toList();
    final logs = tables['log_entries']!.map(LogEntry.fromMap).toList();
    final memories = tables['luna_memories']!.map(LunaMemoryEntry.fromMap).toList();
    final syncMeta = StorageService.getSyncMeta();
    final chatSession = StorageService.getLastChatSession();
    final customScience = StorageService.getCustomScienceTiles()
        .map((e) => e.toCustomMap())
        .toList();
    final unknownCycle = StorageService.isCycleLengthUnknown();
    final unknownPeriod = StorageService.isPeriodLengthUnknown();
    final diet = StorageService.dietPreference;
    final onboardingComplete = StorageService.onboardingComplete;
    final notifications = StorageService.getNotificationPreferencesMap();
    final refinement = StorageService.getRefinementPreferencesMap();
    final digest = jsonEncode({
      'meta': syncMeta,
      'profile': profile.toMap(),
      'periods': periods.map((e) => e.toMap()).toList(),
      'logs': logs.map((e) => e.toMap()).toList(),
      'memories': memories.map((e) => e.toMap()).toList(),
      'chat': chatSession,
      'customScience': customScience,
      'unknownCycle': unknownCycle,
      'unknownPeriod': unknownPeriod,
      'diet': diet,
      'onboarded': onboardingComplete,
      'notifications': notifications,
      'refinement': refinement,
    });
    return _LocalSnapshotState(
      profile: profile,
      periods: periods,
      logs: logs,
      memories: memories,
      syncMeta: syncMeta,
      chatSession: chatSession,
      customScienceTiles: customScience,
      unknownCycle: unknownCycle,
      unknownPeriod: unknownPeriod,
      diet: diet,
      onboardingComplete: onboardingComplete,
      notifications: notifications,
      refinement: refinement,
      digest: digest,
    );
  }

  static DateTime _resolveLocalFallbackTs(
    Map<String, dynamic> localMeta,
    UserProfile localProfile,
  ) {
    final existing = localMeta['profile_updated_at'] as String?;
    if (existing != null && existing.isNotEmpty) {
      return _ts(existing);
    }
    final lastSync = StorageService.getLastCloudSyncTime()?.toUtc();
    final created = localProfile.createdAt.toUtc();
    if (lastSync != null && lastSync.isAfter(created)) return lastSync;
    return created;
  }

  static String _snapshotFallbackIso({
    required Map data,
    required Map absolute,
    required Map snapshot,
    Map? counts,
  }) {
    final candidates = [
      data['updated_at']?.toString(),
      snapshot['snapshot_at']?.toString(),
      absolute['last_synced_at']?.toString(),
      counts?['timestamp']?.toString(),
    ];
    for (final raw in candidates) {
      if (raw != null && raw.trim().isNotEmpty) {
        final parsed = DateTime.tryParse(raw.trim());
        if (parsed != null) return parsed.toUtc().toIso8601String();
      }
    }
    return DateTime.fromMillisecondsSinceEpoch(1, isUtc: true).toIso8601String();
  }

  static DateTime _nextUploadTimestamp(
    Map<String, dynamic> syncMeta, {
    DateTime? serverNow,
  }) {
    var candidate = nowOverride != null
        ? _nowUtc()
        : StorageService.nextSyncTimestamp();
    if (serverNow != null) {
      final skew = serverNow.difference(_nowUtc());
      if (skew.abs() > const Duration(seconds: 5)) {
        candidate = candidate.add(skew);
      }
    }
    final maxMeta = _maxTimestampInMeta(syncMeta);
    if (!candidate.isAfter(maxMeta)) {
      candidate = maxMeta.add(const Duration(microseconds: 1));
    }
    return candidate;
  }

  static Map<String, dynamic> _prepareLocalMetaForMerge({
    required Map<String, dynamic> rawLocalMeta,
    required UserProfile localProfile,
    required List<PeriodEntry> localPeriods,
    required List<LogEntry> localLogs,
    required List<LunaMemoryEntry> localMemories,
    required bool localUnknownCycle,
    required bool localUnknownPeriod,
    required String localDiet,
    required Map<String, dynamic> localNotifications,
    required Map<String, dynamic>? base,
    required DateTime? serverNow,
  }) {
    final fallbackTs = _resolveLocalFallbackTs(rawLocalMeta, localProfile);
    final normed = _ensureRevsPopulated(
      rawLocalMeta,
      periods: localPeriods,
      logs: localLogs,
      memories: localMemories,
      fallbackIso: fallbackTs.toIso8601String(),
      useItemDateFloor: rawLocalMeta['profile_updated_at'] == null,
    );

    final skew = serverNow != null ? serverNow.difference(_nowUtc()) : Duration.zero;
    final hasSkew = skew.abs() > const Duration(seconds: 5);

    if (base == null) {
      if (!hasSkew) return normed;
      // Without a common synced ancestor, align skewed local timestamps to server UTC clock.
      return _shiftAllMetaTimestamps(normed, skew);
    }

    final basePeriodRevs = Map<String, String>.from(base['period_revs'] as Map? ?? const {});
    final baseLogRevs = Map<String, String>.from(base['log_revs'] as Map? ?? const {});
    final baseMemRevs = Map<String, String>.from(base['memory_revs'] as Map? ?? const {});
    final basePeriodTombs =
        Map<String, String>.from(base['period_tombstones'] as Map? ?? const {});
    final baseLogTombs =
        Map<String, String>.from(base['log_tombstones'] as Map? ?? const {});
    final baseMemTombs =
        Map<String, String>.from(base['memory_tombstones'] as Map? ?? const {});
    final basePeriodHashes =
        Map<String, String>.from(base['period_hashes'] as Map? ?? const {});
    final baseLogHashes = Map<String, String>.from(base['log_hashes'] as Map? ?? const {});
    final baseMemHashes = Map<String, String>.from(base['memory_hashes'] as Map? ?? const {});

    final pRevs = Map<String, String>.from(normed['period_revs'] as Map);
    final lRevs = Map<String, String>.from(normed['log_revs'] as Map);
    final mRevs = Map<String, String>.from(normed['memory_revs'] as Map);
    final pTombs = Map<String, String>.from(normed['period_tombstones'] as Map);
    final lTombs = Map<String, String>.from(normed['log_tombstones'] as Map);
    final mTombs = Map<String, String>.from(normed['memory_tombstones'] as Map);
    var profileIso = normed['profile_updated_at'] as String;

    var causalCursor = _ts(base['max_ts'] as String?);
    String promoteTimestamp(String? rawIso) {
      var ts = _ts(rawIso);
      if (hasSkew) ts = ts.add(skew);
      if (!ts.isAfter(causalCursor)) {
        causalCursor = causalCursor.add(const Duration(microseconds: 1));
        return causalCursor.toIso8601String();
      }
      causalCursor = ts;
      return ts.toIso8601String();
    }

    for (final entry in pTombs.entries.toList()) {
      if (basePeriodTombs[entry.key] != entry.value) {
        pTombs[entry.key] = promoteTimestamp(entry.value);
      }
    }
    for (final entry in lTombs.entries.toList()) {
      if (baseLogTombs[entry.key] != entry.value) {
        lTombs[entry.key] = promoteTimestamp(entry.value);
      }
    }
    for (final entry in mTombs.entries.toList()) {
      if (baseMemTombs[entry.key] != entry.value) {
        mTombs[entry.key] = promoteTimestamp(entry.value);
      }
    }
    for (final p in localPeriods) {
      final dk = 'day:${_dayKey(p.startDate)}';
      final mutated = !basePeriodHashes.containsKey(p.id) ||
          basePeriodHashes[p.id] != _periodHash(p) ||
          pRevs[p.id] != basePeriodRevs[p.id] ||
          pRevs[dk] != basePeriodRevs[dk];
      if (mutated) {
        final nextIso = promoteTimestamp(pRevs[p.id] ?? pRevs[dk]);
        pRevs[p.id] = nextIso;
        pRevs[dk] = nextIso;
      }
    }
    for (final l in localLogs) {
      final dk = _dayKey(l.date);
      final mutated = !baseLogHashes.containsKey(dk) ||
          baseLogHashes[dk] != _logHash(l) ||
          lRevs[dk] != baseLogRevs[dk];
      if (mutated) {
        lRevs[dk] = promoteTimestamp(lRevs[dk]);
      }
    }
    for (final m in localMemories) {
      final mutated = !baseMemHashes.containsKey(m.id) ||
          baseMemHashes[m.id] != _memHash(m) ||
          mRevs[m.id] != baseMemRevs[m.id];
      if (mutated) {
        mRevs[m.id] = promoteTimestamp(mRevs[m.id]);
      }
    }
    final settingsHash = _settingsHash(
      unknownCycle: localUnknownCycle,
      unknownPeriod: localUnknownPeriod,
      diet: localDiet,
      notifications: localNotifications,
    );
    final profileMutated = profileIso != base['profile_updated_at'] ||
        _profileHash(localProfile) != base['profile_hash'] ||
        settingsHash != base['settings_hash'];
    if (profileMutated) {
      profileIso = promoteTimestamp(profileIso);
    }

    return {
      'period_revs': pRevs,
      'log_revs': lRevs,
      'memory_revs': mRevs,
      'period_tombstones': pTombs,
      'log_tombstones': lTombs,
      'memory_tombstones': mTombs,
      'profile_updated_at': profileIso,
    };
  }

  static Map<String, dynamic> _shiftAllMetaTimestamps(
    Map<String, dynamic> meta,
    Duration delta,
  ) {
    Map<String, String> shiftMap(Map raw) => {
          for (final e in raw.entries)
            e.key.toString(): _ts(e.value?.toString()).add(delta).toIso8601String(),
        };
    return {
      'period_revs': shiftMap(meta['period_revs'] as Map? ?? const {}),
      'log_revs': shiftMap(meta['log_revs'] as Map? ?? const {}),
      'memory_revs': shiftMap(meta['memory_revs'] as Map? ?? const {}),
      'period_tombstones': shiftMap(meta['period_tombstones'] as Map? ?? const {}),
      'log_tombstones': shiftMap(meta['log_tombstones'] as Map? ?? const {}),
      'memory_tombstones': shiftMap(meta['memory_tombstones'] as Map? ?? const {}),
      'profile_updated_at':
          _ts(meta['profile_updated_at'] as String?).add(delta).toIso8601String(),
    };
  }

  static Map<String, dynamic>? _loadSyncBase(
    SharedPreferences prefs,
    String sanitizedKey,
  ) {
    final key = '$_syncBasePrefsPrefix$sanitizedKey';
    final raw = StorageService.isInitialized
        ? StorageService.getScopedString(key)
        : prefs.getString(key);
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      return decoded is Map<String, dynamic> ? decoded : null;
    } catch (_) {
      return null;
    }
  }

  static Future<void> _saveSyncBase(
    SharedPreferences prefs, {
    required String sanitizedKey,
    required Map<String, dynamic> syncMeta,
    required UserProfile profile,
    required List<PeriodEntry> periods,
    required List<LogEntry> logs,
    required List<LunaMemoryEntry> memories,
    required bool unknownCycle,
    required bool unknownPeriod,
    required String diet,
    required Map<String, dynamic> notifications,
    required DateTime updatedAt,
  }) async {
    final maxMeta = _maxTimestampInMeta(syncMeta);
    final maxTs = maxMeta.isAfter(updatedAt.toUtc()) ? maxMeta : updatedAt.toUtc();
    final payload = {
      'max_ts': maxTs.toIso8601String(),
      ...syncMeta,
      'period_hashes': {for (final p in periods) p.id: _periodHash(p)},
      'log_hashes': {for (final l in logs) _dayKey(l.date): _logHash(l)},
      'memory_hashes': {for (final m in memories) m.id: _memHash(m)},
      'profile_hash': _profileHash(profile),
      'settings_hash': _settingsHash(
        unknownCycle: unknownCycle,
        unknownPeriod: unknownPeriod,
        diet: diet,
        notifications: notifications,
      ),
    };
    final key = '$_syncBasePrefsPrefix$sanitizedKey';
    final encoded = jsonEncode(payload);
    if (StorageService.isInitialized) {
      await StorageService.setScopedString(key, encoded);
    } else {
      await prefs.setString(key, encoded);
    }
  }

  static DateTime _maxTimestampInMeta(Map<String, dynamic> meta) {
    var best = _ts(meta['profile_updated_at'] as String?);
    for (final key in const [
      'period_revs',
      'log_revs',
      'memory_revs',
      'period_tombstones',
      'log_tombstones',
      'memory_tombstones',
    ]) {
      final m = meta[key];
      if (m is Map) {
        for (final v in m.values) {
          final ts = _ts(v?.toString());
          if (ts.isAfter(best)) best = ts;
        }
      }
    }
    return best;
  }

  static List<Map<String, dynamic>> _mergeScienceTileMaps(
    List<Map<String, dynamic>> localTiles,
    List<Map<String, dynamic>> remoteTiles,
  ) {
    if (localTiles.isEmpty) return remoteTiles;
    if (remoteTiles.isEmpty) return localTiles;
    final seen = <String>{};
    final merged = <Map<String, dynamic>>[];
    for (final t in [...localTiles, ...remoteTiles]) {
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

  static List<Map<String, dynamic>> _mergeChatSessions(
    List<Map<String, dynamic>> localChat,
    List<Map<String, dynamic>> remoteChat,
  ) {
    if (localChat.isEmpty) return ChatHistoryService.migrateAndNormalize(remoteChat);
    if (remoteChat.isEmpty) return ChatHistoryService.migrateAndNormalize(localChat);
    final normalized = ChatHistoryService.migrateAndNormalize([...localChat, ...remoteChat]);
    return ChatHistoryService.trimPreservingWholeDays(
      normalized,
      maxMessages: ChatHistoryService.maxPersistedMessages,
    );
  }

  static String _periodHash(PeriodEntry p) => jsonEncode(p.toMap());
  static String _logHash(LogEntry l) => jsonEncode(l.toMap());
  static String _memHash(LunaMemoryEntry m) => jsonEncode(m.toMap());
  static String _profileHash(UserProfile p) => jsonEncode(p.toMap());
  static String _settingsHash({
    required bool unknownCycle,
    required bool unknownPeriod,
    required String diet,
    Map<String, dynamic> notifications = const {},
  }) =>
      '$unknownCycle|$unknownPeriod|$diet|${jsonEncode(notifications)}';

  static String? _nullableDayKey(DateTime? d) => d == null ? null : _dayKey(d);

  static DateTime? _parseHttpDate(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    final trimmed = raw.trim();
    final iso = DateTime.tryParse(trimmed);
    if (iso != null) return iso.toUtc();
    final match = RegExp(
      r'^[A-Za-z]{3},\s+(\d{1,2})\s+([A-Za-z]{3})\s+(\d{4})\s+(\d{2}):(\d{2}):(\d{2})\s+GMT$',
    ).firstMatch(trimmed);
    if (match == null) return null;
    const months = {
      'jan': 1,
      'feb': 2,
      'mar': 3,
      'apr': 4,
      'may': 5,
      'jun': 6,
      'jul': 7,
      'aug': 8,
      'sep': 9,
      'oct': 10,
      'nov': 11,
      'dec': 12,
    };
    final month = months[match.group(2)!.toLowerCase()];
    if (month == null) return null;
    return DateTime.utc(
      int.parse(match.group(3)!),
      month,
      int.parse(match.group(1)!),
      int.parse(match.group(4)!),
      int.parse(match.group(5)!),
      int.parse(match.group(6)!),
    );
  }

  static Map<String, String> _mergeTimestampMaps(
    Map<String, String> a,
    Map<String, String> b,
  ) {
    final out = Map<String, String>.from(a);
    for (final entry in b.entries) {
      final existing = out[entry.key];
      if (existing == null || _ts(entry.value).isAfter(_ts(existing))) {
        out[entry.key] = entry.value;
      }
    }
    return out;
  }

  static DateTime _ts(String? iso) {
    if (iso == null || iso.isEmpty) {
      return DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    }
    return DateTime.tryParse(iso)?.toUtc() ??
        DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
  }

  static String _dayKey(DateTime d) {
    final cal = d.toCalendarDate();
    return '${cal.year.toString().padLeft(4, '0')}-${cal.month.toString().padLeft(2, '0')}-${cal.day.toString().padLeft(2, '0')}';
  }
}

extension on _MergedVaultState {
  String get conflictsDetectedLabel {
    if (conflictNotes.isNotEmpty) {
      return 'Merged & synced (${conflictNotes.length} conflict(s) resolved)';
    }
    if (mergedRemoteChanges) {
      return 'Merged remote updates to Cloud Vault';
    }
    return 'Saved securely to Cloud Vault';
  }
}
