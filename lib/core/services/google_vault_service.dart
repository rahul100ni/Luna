import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart'
    show ValueNotifier, VoidCallback, visibleForTesting;
import 'package:http/http.dart' as http;
import 'cloud_ground_truth_service.dart';
import 'cycle_engine.dart';
import 'notification_service.dart';
import 'storage_service.dart';
import 'vault_merge_planner.dart';

enum VaultSyncStatus {
  savedLocally,
  waitingToSync,
  syncing,
  backedUp,
  needsAttention,
  restoreAvailable,
}

class VaultSyncUiState {
  final VaultSyncStatus status;
  final String? email;
  final DateTime? lastVerifiedAt;
  final String? detailMessage;

  const VaultSyncUiState({
    required this.status,
    this.email,
    this.lastVerifiedAt,
    this.detailMessage,
  });
}

abstract interface class VaultAuthSession {
  String get uid;
  String? get email;
  String? get displayName;
  Future<String?> getIdToken({bool forceRefresh = false});
}

class RemoteVaultPreview {
  final bool hasData;
  final VaultSnapshotData? snapshot;
  final String? etag;
  final String? errorMessage;

  const RemoteVaultPreview({
    required this.hasData,
    this.snapshot,
    this.etag,
    this.errorMessage,
  });

  int get cycleCount => snapshot?.periods.length ?? 0;
  int get logCount => snapshot?.logs.length ?? 0;
  int get memoryCount => snapshot?.memories.length ?? 0;
  String? get profileName => snapshot?.profile.name;
  DateTime? get updatedAt => snapshot?.updatedAt;
}

enum GoogleConnectDisposition {
  backedUpNewVault,
  savedLocallyWaitingToSync,
  restoreAvailable,
  reconciliationRequired,
  alreadyInSync,
  needsSetup,
  failed,
}

class GoogleConnectPreparation {
  final GoogleConnectDisposition disposition;
  final RemoteVaultPreview? remotePreview;
  final VaultMergePlan? mergePlan;
  final String message;

  const GoogleConnectPreparation({
    required this.disposition,
    required this.message,
    this.remotePreview,
    this.mergePlan,
  });
}

enum TransferMode {
  copyToEmptyDestination,
  mergeWithDestination,
  replaceDestinationWithSource,
  useIncomingVault,
}

class AccountTransferResult {
  final bool success;
  final bool conflictResolutionRequired;
  final VaultMergePlan? plan;
  final String message;

  const AccountTransferResult({
    required this.success,
    required this.message,
    this.conflictResolutionRequired = false,
    this.plan,
  });
}

/// Additive, UID-scoped Google Cloud Vault service backed by `/luna/v2/users/<uid>/vault.json`.
///
/// Legacy unauthenticated `/luna/users/<syncId>` remains untouched for manual/existing
/// transitions; background sync to Google Vault occurs ONLY when explicitly connected.
class GoogleVaultService {
  static const String _firebaseBaseUrl =
      'https://luna-8ce40-default-rtdb.asia-southeast1.firebasedatabase.app';
  static const int _maxCasAttempts = 4;

  static final ValueNotifier<VaultSyncUiState> syncState =
      ValueNotifier<VaultSyncUiState>(
    const VaultSyncUiState(status: VaultSyncStatus.savedLocally),
  );

  static VaultAuthSession? Function()? activeSessionProvider;
  static Future<VaultAuthSession?> Function()? activeAsyncSessionProvider;
  static VoidCallback? onVaultDataChanged;

  static int _scopeGeneration = 0;
  static Future<void> _opQueue = Future.value();
  static VaultMergePlan? pendingConflictPlan;
  static RemoteVaultPreview? pendingConflictPreview;
  static String? pendingConflictSessionUid;

  static void bumpGeneration() {
    _scopeGeneration++;
    pendingConflictPlan = null;
    pendingConflictPreview = null;
    pendingConflictSessionUid = null;
  }

  static Future<T> _serialized<T>(Future<T> Function() action) {
    final result = _opQueue.then((_) => action());
    _opQueue = result.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return result;
  }

  static Future<void> finishPendingOperations() {
    bumpGeneration();
    return _opQueue;
  }

  static String _snapshotDigest(
    VaultSnapshotData snap,
    VaultAuthSession session,
  ) =>
      jsonEncode(
        snap.toVaultPayload(
          accountKey: session.uid,
          displayId: session.email ?? session.uid,
          timestampUtc: DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
        ),
      );

  static void registerRuntime({
    required VaultAuthSession? Function() sessionProvider,
    Future<VaultAuthSession?> Function()? asyncSessionProvider,
    VoidCallback? onDataChanged,
  }) {
    activeSessionProvider = sessionProvider;
    activeAsyncSessionProvider = asyncSessionProvider;
    onVaultDataChanged = onDataChanged;
    CloudGroundTruthService.onGoogleVaultSync = _handleAutoSyncHook;
    CloudGroundTruthService.onGoogleVaultPendingSync = _handlePendingSyncHook;
    refreshSyncStatusNotifier();
  }

  @visibleForTesting
  static void resetForTest() {
    bumpGeneration();
    _opQueue = Future.value();
    activeSessionProvider = null;
    activeAsyncSessionProvider = null;
    onVaultDataChanged = null;
    CloudGroundTruthService.onGoogleVaultSync = null;
    CloudGroundTruthService.onGoogleVaultPendingSync = null;
    syncState.value =
        const VaultSyncUiState(status: VaultSyncStatus.savedLocally);
  }

  static void refreshSyncStatusNotifier() {
    if (!StorageService.isInitialized) return;
    if (!StorageService.isGoogleVaultEnabled) {
      syncState.value = const VaultSyncUiState(
        status: VaultSyncStatus.savedLocally,
        detailMessage: 'Saved on this phone',
      );
      return;
    }
    final statusName = StorageService.getVaultSyncStateName();
    final parsedStatus = VaultSyncStatus.values.firstWhere(
      (s) => s.name == statusName,
      orElse: () => StorageService.hasPendingCloudSync()
          ? VaultSyncStatus.waitingToSync
          : VaultSyncStatus.backedUp,
    );
    syncState.value = VaultSyncUiState(
      status: parsedStatus,
      email: StorageService.googleVaultEmail,
      lastVerifiedAt: StorageService.getLastCloudSyncTime(),
      detailMessage: StorageService.getVaultLastError(),
    );
  }

  static Future<void> _setSyncState(
    VaultSyncStatus status, {
    String? email,
    String? detailMessage,
    DateTime? verifiedAt,
  }) async {
    await StorageService.setVaultSyncStatus(
      statusName: status.name,
      errorMessage: detailMessage,
      verifiedAt: verifiedAt,
    );
    syncState.value = VaultSyncUiState(
      status: status,
      email: email ?? StorageService.googleVaultEmail,
      lastVerifiedAt: verifiedAt ?? StorageService.getLastCloudSyncTime(),
      detailMessage: detailMessage,
    );
  }

  static Future<SyncResult?> _handleAutoSyncHook() async {
    final session = activeSessionProvider?.call() ??
        await activeAsyncSessionProvider?.call();
    if (session == null) {
      await _setSyncState(
        VaultSyncStatus.needsAttention,
        detailMessage: 'Sign in again to sync your Cloud Vault',
      );
      return const SyncResult(
        success: false,
        message: 'Sign in again to sync your Cloud Vault.',
      );
    }
    return syncNow(session);
  }

  static Future<SyncResult?> _handlePendingSyncHook() async {
    if (!StorageService.hasPendingCloudSync()) return null;
    return _handleAutoSyncHook();
  }

  static Uri _vaultUrl(String uid, String idToken) => Uri.parse(
        '$_firebaseBaseUrl/luna/v2/users/${Uri.encodeComponent(uid)}/vault.json',
      ).replace(queryParameters: {'auth': idToken});

  static Future<http.Response> _authedRequest(
    VaultAuthSession session,
    Future<http.Response> Function(String token) run,
  ) async {
    var token = await session.getIdToken(forceRefresh: false);
    if (token == null || token.trim().isEmpty) {
      token = await session.getIdToken(forceRefresh: true);
    }
    if (token == null || token.trim().isEmpty) {
      throw const HttpException('Authentication token unavailable.');
    }
    var res = await run(token.trim());
    if (res.statusCode == 401) {
      final refreshed = await session.getIdToken(forceRefresh: true);
      if (refreshed != null && refreshed.trim().isNotEmpty) {
        res = await run(refreshed.trim());
      }
    }
    return res;
  }

  /// Fetches and validates an existing Google Vault preview without mutating local data.
  static Future<RemoteVaultPreview> inspectRemoteVault(
    VaultAuthSession session,
  ) async {
    try {
      final getRes = await _authedRequest(
        session,
        (token) => http
            .get(_vaultUrl(session.uid, token),
                headers: const {'X-Firebase-ETag': 'true'})
            .timeout(const Duration(seconds: 10)),
      );
      if (getRes.statusCode == 404 ||
          (getRes.statusCode >= 200 &&
              getRes.statusCode < 300 &&
              (getRes.body.trim().isEmpty || getRes.body.trim() == 'null'))) {
        return RemoteVaultPreview(
          hasData: false,
          etag: getRes.headers['etag'],
        );
      }
      if (getRes.statusCode < 200 || getRes.statusCode >= 300) {
        return RemoteVaultPreview(
          hasData: false,
          errorMessage: 'Cloud check failed (Status ${getRes.statusCode})',
        );
      }
      final decoded = jsonDecode(getRes.body);
      if (decoded is! Map<String, dynamic>) {
        return const RemoteVaultPreview(
          hasData: false,
          errorMessage: 'Unrecognized Cloud Vault format.',
        );
      }
      final snapshot = VaultSnapshotData.parseVaultPayload(decoded);
      return RemoteVaultPreview(
        hasData: true,
        snapshot: snapshot,
        etag: getRes.headers['etag'],
      );
    } catch (e) {
      return RemoteVaultPreview(
        hasData: false,
        errorMessage: 'Cloud Vault unavailable ($e)',
      );
    }
  }

  /// Evaluates what should happen when connecting [session]:
  /// 1) Preserve local history; 2) check remote Google Vault; 3) copy local if empty;
  /// 4) offer preview/reconciliation if populated; 5) verify upload before reporting backedUp.
  static Future<GoogleConnectPreparation> connectAndPrepare(
    VaultAuthSession session,
  ) =>
      _serialized(() => _connectAndPrepareInternal(session));

  static Future<GoogleConnectPreparation> _connectAndPrepareInternal(
    VaultAuthSession session,
  ) async {
    final targetScope = StorageService.uidScope(session.uid);
    final previousScope = StorageService.activeScope;
    final wasGoogleConnected = StorageService.isGoogleVaultEnabled;

    // Inspect target scope + guest data safely without erasing either.
    VaultSnapshotData? sourceLocal = await VaultSnapshotData.captureLocal();
    if (previousScope != targetScope) {
      bumpGeneration();
      await CloudGroundTruthService.finishPendingUploads();
      final switchedInto = StorageService.listSavedAccountContainers()
          .any((c) => c.scope == targetScope);
      if (switchedInto) {
        await StorageService.switchAccountScope(
          targetScope,
          uid: session.uid,
          email: session.email,
          displayName: session.displayName,
        );
        sourceLocal = await VaultSnapshotData.captureLocal();
      } else if (sourceLocal != null &&
          previousScope == StorageService.guestScope &&
          !wasGoogleConnected) {
        // Non-destructively copy first-time guest history into the isolated UID container.
        // Never copy a disconnected named UID container into a different UID.
        await StorageService.copyActiveContainerToScope(
          targetScope,
          uid: session.uid,
          email: session.email,
          displayName: session.displayName,
        );
        sourceLocal = await VaultSnapshotData.captureLocal();
      } else {
        await StorageService.switchAccountScope(
          targetScope,
          uid: session.uid,
          email: session.email,
          displayName: session.displayName,
        );
        sourceLocal = await VaultSnapshotData.captureLocal();
      }
    }

    await StorageService.setGoogleVaultBinding(
      uid: session.uid,
      email: session.email,
      displayName: session.displayName ?? sourceLocal?.profile.name,
    );

    final preview = await inspectRemoteVault(session);
    if (preview.errorMessage != null) {
      final isAuthIssue = preview.errorMessage!.contains('401') ||
          preview.errorMessage!.contains('403') ||
          preview.errorMessage!.contains('Authentication');
      await _setSyncState(
        isAuthIssue ? VaultSyncStatus.needsAttention : VaultSyncStatus.waitingToSync,
        email: session.email,
        detailMessage: preview.errorMessage,
      );
      return GoogleConnectPreparation(
        disposition: GoogleConnectDisposition.savedLocallyWaitingToSync,
        message: 'Connected on this phone. ${preview.errorMessage}',
      );
    }

    // Remote is empty -> copy local if present and verify upload.
    if (!preview.hasData || preview.snapshot == null) {
      if (sourceLocal == null) {
        await _setSyncState(
          VaultSyncStatus.savedLocally,
          email: session.email,
        );
        return const GoogleConnectPreparation(
          disposition: GoogleConnectDisposition.needsSetup,
          message: 'Google account linked; complete setup to start your vault.',
        );
      }
      final syncRes = await _syncNowInternal(session);
      if (syncRes.success) {
        return const GoogleConnectPreparation(
          disposition: GoogleConnectDisposition.backedUpNewVault,
          message: 'Your history is safely backed up to Google Vault.',
        );
      }
      return GoogleConnectPreparation(
        disposition: GoogleConnectDisposition.savedLocallyWaitingToSync,
        message: syncRes.message,
      );
    }

    // Remote has data: if local lacks substantive data/profile -> offer clean restore preview.
    final remoteSnap = preview.snapshot!;
    final hasLocalSubstance = sourceLocal != null && sourceLocal.hasSubstantiveData;
    if (sourceLocal == null || !hasLocalSubstance) {
      await _setSyncState(
        VaultSyncStatus.restoreAvailable,
        email: session.email,
        detailMessage: 'Restore available from Google Vault',
      );
      return GoogleConnectPreparation(
        disposition: GoogleConnectDisposition.restoreAvailable,
        remotePreview: preview,
        message: 'Found an existing Google Vault backup ready to restore.',
      );
    }

    // Both local & remote have substantive records -> inspect via conflict-aware MergePlanner.
    final plan = VaultMergePlanner.plan(
      local: sourceLocal,
      incoming: remoteSnap,
      baseline: _loadBaselineSnapshot(),
    );
    pendingConflictPlan = plan;
    pendingConflictPreview = preview;
    pendingConflictSessionUid = session.uid;
    return GoogleConnectPreparation(
      disposition: GoogleConnectDisposition.reconciliationRequired,
      remotePreview: preview,
      mergePlan: plan,
      message: plan.hasConflicts
          ? '${plan.conflicts.length} difference(s) need your choice before merging.'
          : 'Ready to safely combine both copies without losing data.',
    );
  }

  /// Restores an existing remote Google Vault preview (creating a rollback point if non-empty),
  /// restores settings/notification preferences, and rebuilds local OS notification schedules.
  static Future<RestoreResult> restoreFromRemotePreview({
    required VaultAuthSession session,
    required RemoteVaultPreview preview,
    Directory? recoveryDirOverride,
  }) =>
      _serialized(() => _restoreFromRemotePreviewInternal(
            session: session,
            preview: preview,
            recoveryDirOverride: recoveryDirOverride,
          ));

  static Future<RestoreResult> _restoreFromRemotePreviewInternal({
    required VaultAuthSession session,
    required RemoteVaultPreview preview,
    Directory? recoveryDirOverride,
  }) async {
    final snap = preview.snapshot;
    if (!preview.hasData || snap == null) {
      return const RestoreResult(
        success: false,
        message: 'No backup data found to restore.',
      );
    }
    try {
      await VaultMergePlanner.commitSnapshotToActiveContainer(
        snap,
        markDirty: false,
        createRecoveryPoint: true,
        recoveryDirOverride: recoveryDirOverride,
      );
      await StorageService.setGoogleVaultBinding(
        uid: session.uid,
        email: session.email,
        displayName: snap.profile.name,
      );
      final now = DateTime.now().toUtc();
      await StorageService.setLastCloudSyncTime(now);
      await StorageService.clearCloudSyncDirty();
      await _saveBaselineSnapshot(snap, session);
      await _setSyncState(
        VaultSyncStatus.backedUp,
        email: session.email,
        verifiedAt: now,
      );
      await _rescheduleAfterStateChange(snap);
      onVaultDataChanged?.call();
      CloudGroundTruthService.onLocalDataMerged?.call();
      return RestoreResult(
        success: true,
        message: 'Restored your Google Vault history.',
        cyclesRestored: snap.periods.length,
        logsRestored: snap.logs.length,
        memoriesRestored: snap.memories.length,
        restoredProfile: snap.profile,
      );
    } catch (e) {
      return RestoreResult(
        success: false,
        message: 'Restore paused safely; local records unchanged ($e)',
      );
    }
  }

  /// Commits a user-chosen reconciliation plan (`merge`, `keepLocal`, or `useIncoming`),
  /// uploads & verifies the reconciled snapshot under ETag CAS, and refreshes UI/notifications.
  static Future<SyncResult> commitReconciliation({
    required VaultAuthSession session,
    required VaultMergePlan plan,
    required TransferMode mode,
    Map<String, VaultConflictChoice> conflictChoices = const {},
    RemoteVaultPreview? remotePreview,
    Directory? recoveryDirOverride,
  }) =>
      _serialized(() => _commitReconciliationInternal(
            session: session,
            plan: plan,
            mode: mode,
            conflictChoices: conflictChoices,
            remotePreview: remotePreview,
            recoveryDirOverride: recoveryDirOverride,
          ));

  static Future<SyncResult> _commitReconciliationInternal({
    required VaultAuthSession session,
    required VaultMergePlan plan,
    required TransferMode mode,
    Map<String, VaultConflictChoice> conflictChoices = const {},
    RemoteVaultPreview? remotePreview,
    Directory? recoveryDirOverride,
  }) async {
    final targetScope = StorageService.uidScope(session.uid);
    if (StorageService.activeScope != targetScope ||
        (pendingConflictSessionUid != null &&
            pendingConflictSessionUid != session.uid)) {
      return const SyncResult(
        success: false,
        message: 'Account changed during review; aborted safely.',
      );
    }

    final reviewedPreview = remotePreview ??
        (identical(plan, pendingConflictPlan) ? pendingConflictPreview : null);
    final reviewedEtag = reviewedPreview?.etag;
    final generation = StorageService.storageGeneration;

    final http.Response getRes;
    try {
      getRes = await _authedRequest(
        session,
        (token) => http
            .get(_vaultUrl(session.uid, token),
                headers: const {'X-Firebase-ETag': 'true'})
            .timeout(const Duration(seconds: 25)),
      );
    } catch (e) {
      return SyncResult(
        success: false,
        message: 'Could not verify latest Vault state before saving ($e).',
      );
    }

    if (StorageService.activeScope != targetScope) {
      return const SyncResult(
        success: false,
        message: 'Account changed during review; aborted safely.',
      );
    }
    if (getRes.statusCode == 401 || getRes.statusCode == 403) {
      return SyncResult(
        success: false,
        message: 'Authentication expired (${getRes.statusCode}); data safe locally.',
      );
    }
    if (getRes.statusCode != 404 &&
        (getRes.statusCode < 200 || getRes.statusCode >= 300)) {
      return SyncResult(
        success: false,
        message: 'Cloud check failed (${getRes.statusCode}); local history unchanged.',
      );
    }

    final liveEtag = getRes.headers['etag'];
    VaultSnapshotData? liveRemoteSnap;
    if (getRes.statusCode >= 200 &&
        getRes.statusCode < 300 &&
        getRes.body.trim().isNotEmpty &&
        getRes.body.trim() != 'null') {
      try {
        final parsed = jsonDecode(getRes.body);
        if (parsed is Map<String, dynamic>) {
          liveRemoteSnap = VaultSnapshotData.parseVaultPayload(parsed);
        }
      } catch (_) {
        return const SyncResult(
          success: false,
          message: 'Remote vault format unreadable; local history preserved.',
        );
      }
    }

    // The network read can take seconds. Include edits made during that read.
    final currentLocal = await VaultSnapshotData.captureLocal();
    if (StorageService.activeScope != targetScope ||
        StorageService.storageGeneration != generation ||
        currentLocal == null ||
        liveRemoteSnap == null) {
      return const SyncResult(
        success: false,
        message: 'The account or backup changed. Reopen Vault to review it again.',
      );
    }
    final localChanged = _snapshotDigest(currentLocal, session) !=
        _snapshotDigest(plan.local, session);
    final remoteChanged = (reviewedEtag != null &&
            liveEtag != null &&
            reviewedEtag != liveEtag) ||
        (reviewedEtag != null && liveEtag == null) ||
        _snapshotDigest(liveRemoteSnap, session) !=
            _snapshotDigest(plan.incoming, session);

    var effectivePlan = plan;
    var effectiveEtag = reviewedEtag ?? liveEtag;
    var effectiveChoices = conflictChoices;

    if (localChanged || remoteChanged) {
      final freshIncoming = liveRemoteSnap;
      final freshLocal = currentLocal;
      final freshPlan = VaultMergePlanner.plan(
        local: freshLocal,
        incoming: freshIncoming,
        baseline: _loadBaselineSnapshot(),
      );
      if (mode == TransferMode.mergeWithDestination && !freshPlan.hasConflicts) {
        effectivePlan = freshPlan;
        effectiveEtag = liveEtag;
        effectiveChoices = const {};
      } else {
        pendingConflictPlan = freshPlan;
        pendingConflictPreview = RemoteVaultPreview(
          hasData: true,
          snapshot: freshIncoming,
          etag: liveEtag,
        );
        pendingConflictSessionUid = session.uid;
        await _setSyncState(
          VaultSyncStatus.needsAttention,
          email: session.email,
          detailMessage: 'Vault changed during review; please check updates',
        );
        return SyncResult(
          success: false,
          conflictsDetected:
              freshPlan.conflicts.isNotEmpty ? freshPlan.conflicts.length : 1,
          conflictNotes: freshPlan.conflicts.isNotEmpty
              ? freshPlan.conflicts.map((c) => c.title).toList()
              : const ['Remote or local history updated while reviewing'],
          message:
              'Vault changed while reviewing; please review the updated differences.',
        );
      }
    }

    if (effectiveEtag == null || effectiveEtag.isEmpty) {
      return const SyncResult(
        success: false,
        message: 'Could not verify the Vault revision. Try syncing again.',
      );
    }
    late final VaultSnapshotData chosen;
    switch (mode) {
      case TransferMode.copyToEmptyDestination:
      case TransferMode.replaceDestinationWithSource:
        chosen = effectivePlan.local;
      case TransferMode.useIncomingVault:
        chosen = effectivePlan.incoming;
      case TransferMode.mergeWithDestination:
        chosen = effectivePlan.buildResolvedSnapshot(
          effectiveChoices,
          requireExplicitResolution: effectivePlan.hasConflicts,
        );
    }

    await VaultMergePlanner.commitSnapshotToActiveContainer(
      chosen,
      expectedGeneration: generation,
      expectedRevision: currentLocal.revision,
      markDirty: true,
      createRecoveryPoint: true,
      recoveryDirOverride: recoveryDirOverride,
    );
    await StorageService.setGoogleVaultBinding(
      uid: session.uid,
      email: session.email,
      displayName: chosen.profile.name,
    );
    pendingConflictPlan = null;
    pendingConflictPreview = null;
    pendingConflictSessionUid = null;
    await _rescheduleAfterStateChange(chosen);
    onVaultDataChanged?.call();
    CloudGroundTruthService.onLocalDataMerged?.call();
    return _syncNowInternal(
      session,
      hasReviewedResolution: true,
      reviewedRemoteEtag: effectiveEtag,
    );
  }

  static VaultSnapshotData? _loadBaselineSnapshot() {
    final raw = StorageService.getLastSyncedBaselineJson();
    if (raw == null || raw.trim().isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        return VaultSnapshotData.parseVaultPayload(decoded);
      }
    } catch (_) {}
    return null;
  }

  static Future<void> _saveBaselineSnapshot(
    VaultSnapshotData snap,
    VaultAuthSession session,
  ) async {
    try {
      final payload = snap.toVaultPayload(
        accountKey: session.uid,
        displayId: session.email ?? session.uid,
        timestampUtc: DateTime.now().toUtc(),
      );
      await StorageService.saveLastSyncedBaselineJson(jsonEncode(payload));
    } catch (_) {}
  }

  /// Synchronizes the active Google Vault account using ETag / If-Match CAS
  /// and strictly sets [VaultSyncStatus.backedUp] only after verified HTTP 2xx + digest check.
  static Future<SyncResult> syncNow(VaultAuthSession session) =>
      _serialized(() => _syncNowInternal(session));

  static Future<SyncResult> _syncNowInternal(
    VaultAuthSession session, {
    bool hasReviewedResolution = false,
    String? reviewedRemoteEtag,
  }) async {
    final targetScope = StorageService.uidScope(session.uid);
    final startGen = _scopeGeneration;
    bool isStillOwner() =>
        StorageService.isInitialized &&
        _scopeGeneration == startGen &&
        StorageService.activeScope == targetScope &&
        StorageService.isGoogleVaultEnabled &&
        StorageService.googleVaultUid == session.uid;

    if (!isStillOwner()) {
      return const SyncResult(
        success: false,
        message: 'Active local container does not match signed-in Google account.',
      );
    }

    await _setSyncState(VaultSyncStatus.syncing, email: session.email);
    try {
      for (var attempt = 0; attempt < _maxCasAttempts; attempt++) {
        if (!isStillOwner()) {
          return const SyncResult(
            success: false,
            message: 'Account changed during sync; aborted safely.',
          );
        }
        final localSnap = await VaultSnapshotData.captureLocal();
        if (!isStillOwner()) {
          return const SyncResult(
            success: false,
            message: 'Account changed during sync; aborted safely.',
          );
        }
        if (localSnap == null) {
          await _setSyncState(VaultSyncStatus.savedLocally, email: session.email);
          return const SyncResult(
            success: false,
            message: 'Complete initial setup before backing up.',
          );
        }
        final sourceDigest = _snapshotDigest(localSnap, session);

        final getRes = await _authedRequest(
          session,
          (token) => http
              .get(_vaultUrl(session.uid, token),
                  headers: const {'X-Firebase-ETag': 'true'})
              .timeout(const Duration(seconds: 10)),
        );
        if (!isStillOwner()) {
          return const SyncResult(
            success: false,
            message: 'Account changed during sync; aborted safely.',
          );
        }

        if (getRes.statusCode == 401 || getRes.statusCode == 403) {
          await _setSyncState(
            VaultSyncStatus.needsAttention,
            email: session.email,
            detailMessage: 'Sign in again to resume backup',
          );
          return SyncResult(
            success: false,
            message: 'Authentication expired (${getRes.statusCode}); data safe locally.',
          );
        }

        if (getRes.statusCode != 404 &&
            (getRes.statusCode < 200 || getRes.statusCode >= 300)) {
          await _setSyncState(
            VaultSyncStatus.waitingToSync,
            email: session.email,
            detailMessage: 'Cloud check failed (${getRes.statusCode})',
          );
          return SyncResult(
            success: false,
            message: 'Cloud check failed (${getRes.statusCode})',
          );
        }

        final midSnap = await VaultSnapshotData.captureLocal();
        if (!isStillOwner()) {
          return const SyncResult(
            success: false,
            message: 'Account changed during sync; aborted safely.',
          );
        }
        if (midSnap == null || _snapshotDigest(midSnap, session) != sourceDigest) {
          if (attempt + 1 < _maxCasAttempts) continue;
          await _setSyncState(
            VaultSyncStatus.waitingToSync,
            email: session.email,
            detailMessage: 'Waiting to sync recent edit',
          );
          return const SyncResult(
            success: false,
            message: 'Local edits occurred during sync; queued for next sync.',
          );
        }

        final vacant = getRes.statusCode == 404 || getRes.body.trim() == 'null';
        final etag = vacant ? 'null_etag' : getRes.headers['etag'];
        if (etag == null || etag.trim().isEmpty) {
          const reason = 'Backup pending. Could not verify the cloud revision.';
          await _setSyncState(VaultSyncStatus.waitingToSync,
              email: session.email, detailMessage: reason);
          return const SyncResult(success: false, message: reason);
        }
        VaultSnapshotData? remoteSnap;
        if (getRes.statusCode >= 200 &&
            getRes.statusCode < 300 &&
            getRes.body.trim().isNotEmpty &&
            getRes.body.trim() != 'null') {
          try {
            final parsed = jsonDecode(getRes.body);
            if (parsed is Map<String, dynamic>) {
              remoteSnap = VaultSnapshotData.parseVaultPayload(parsed);
            }
          } catch (_) {
            await _setSyncState(
              VaultSyncStatus.needsAttention,
              email: session.email,
              detailMessage: 'Remote vault unreadable; preserved local history',
            );
            return const SyncResult(
              success: false,
              message: 'Remote vault format unreadable; local history preserved.',
            );
          }
        }

        VaultSnapshotData uploadSnap = localSnap;
        var mergedRemote = false;
        final skipPlannerForReviewedEtag = hasReviewedResolution &&
            reviewedRemoteEtag != null &&
            etag == reviewedRemoteEtag;
        if (remoteSnap != null && !skipPlannerForReviewedEtag) {
          final baselineSnap = _loadBaselineSnapshot();
          final plan = VaultMergePlanner.plan(
            local: localSnap,
            incoming: remoteSnap,
            baseline: baselineSnap,
          );
          if (plan.hasConflicts) {
            pendingConflictPlan = plan;
            pendingConflictPreview = RemoteVaultPreview(
              hasData: true,
              snapshot: remoteSnap,
              etag: etag,
            );
            pendingConflictSessionUid = session.uid;
            await _setSyncState(
              VaultSyncStatus.needsAttention,
              email: session.email,
              detailMessage:
                  '${plan.conflicts.length} difference(s) need your review',
            );
            return SyncResult(
              success: false,
              conflictsDetected: plan.conflicts.length,
              conflictNotes: plan.conflicts.map((c) => c.title).toList(),
              message:
                  '${plan.conflicts.length} difference(s) need your review before syncing.',
            );
          }
          if (plan.hasAutoMergedChanges) {
            uploadSnap = plan.buildResolvedSnapshot(const {});
            mergedRemote = true;
          }
        }

        final now = DateTime.now().toUtc();
        final payload = uploadSnap.toVaultPayload(
          accountKey: session.uid,
          displayId: session.email ?? session.uid,
          timestampUtc: now,
        );
        payload['owner_uid'] = session.uid;

        final putRes = await _authedRequest(
          session,
          (token) => http
              .put(
                _vaultUrl(session.uid, token),
                headers: {
                  'Content-Type': 'application/json',
                  'If-Match': etag,
                },
                body: jsonEncode(payload),
              )
              .timeout(const Duration(seconds: 12)),
        );
        if (!isStillOwner()) {
          return const SyncResult(
            success: false,
            message: 'Account changed during sync; aborted safely.',
          );
        }

        if (putRes.statusCode == 412) {
          continue;
        }
        if (putRes.statusCode == 401 || putRes.statusCode == 403) {
          await _setSyncState(
            VaultSyncStatus.needsAttention,
            email: session.email,
            detailMessage: 'Sign in again to resume backup',
          );
          return SyncResult(
            success: false,
            message: 'Sign in expired (${putRes.statusCode}); local data safe.',
          );
        }
        if (putRes.statusCode < 200 || putRes.statusCode >= 300) {
          await _setSyncState(
            VaultSyncStatus.waitingToSync,
            email: session.email,
            detailMessage: 'Cloud upload pending (${putRes.statusCode})',
          );
          return SyncResult(
            success: false,
            message: 'Cloud upload failed (${putRes.statusCode})',
          );
        }

        final postSnap = await VaultSnapshotData.captureLocal();
        if (!isStillOwner()) {
          return const SyncResult(
            success: false,
            message: 'Account changed during sync; aborted safely.',
          );
        }
        if (postSnap == null || _snapshotDigest(postSnap, session) != sourceDigest) {
          if (attempt + 1 < _maxCasAttempts) continue;
          await _setSyncState(
            VaultSyncStatus.waitingToSync,
            email: session.email,
            detailMessage: 'Waiting to sync recent edit',
          );
          return const SyncResult(
            success: false,
            message: 'Local edits occurred during upload; queued for next sync.',
          );
        }

        pendingConflictPlan = null;
        pendingConflictPreview = null;
        pendingConflictSessionUid = null;
        if (mergedRemote) {
          await VaultMergePlanner.commitSnapshotToActiveContainer(
            uploadSnap,
            expectedGeneration: StorageService.storageGeneration,
            expectedRevision: postSnap.revision,
            markDirty: false,
            createRecoveryPoint: false,
          );
          if (!isStillOwner()) {
            return const SyncResult(
              success: false,
              message: 'Account changed during sync; aborted safely.',
            );
          }
          await _rescheduleAfterStateChange(uploadSnap);
          onVaultDataChanged?.call();
          CloudGroundTruthService.onLocalDataMerged?.call();
        } else {
          await StorageService.clearCloudSyncDirty();
          await StorageService.setLastCloudSyncTime(now);
        }
        await _saveBaselineSnapshot(uploadSnap, session);
        await _setSyncState(
          VaultSyncStatus.backedUp,
          email: session.email,
          verifiedAt: now,
        );
        return SyncResult(
          success: true,
          message: 'Backed up to Google Vault',
          timestamp: now,
          mergedRemoteChanges: mergedRemote,
        );
      }

      if (!isStillOwner()) {
        return const SyncResult(
          success: false,
          message: 'Account changed during sync; aborted safely.',
        );
      }
      await _setSyncState(
        VaultSyncStatus.waitingToSync,
        email: session.email,
        detailMessage: 'Concurrent device update; will retry',
      );
      return const SyncResult(
        success: false,
        message: 'Concurrent cloud update; local edits safe and queued.',
      );
    } catch (_) {
      if (!isStillOwner()) {
        return const SyncResult(
          success: false,
          message: 'Account changed during sync; aborted safely.',
        );
      }
      await _setSyncState(
        VaultSyncStatus.waitingToSync,
        email: session.email,
        detailMessage: 'Waiting for network',
      );
      return const SyncResult(
        success: false,
        message: 'Offline · changes saved on this phone and queued to sync.',
      );
    }
  }

  /// Safely switches between isolated local account scopes without losing or
  /// mixing data across accounts.
  static Future<void> switchAccountScope({
    required String targetScope,
    String? uid,
    String? email,
    String? displayName,
  }) async {
    bumpGeneration();
    await CloudGroundTruthService.finishPendingUploads();
    await _serialized(() async {
      await StorageService.switchAccountScope(
        targetScope,
        uid: uid,
        email: email,
        displayName: displayName,
      );
      final profile = StorageService.getProfile();
      if (profile != null) {
        final history = await StorageService.getPeriodHistory();
        final cs = CycleEngine.calculate(
          profile,
          periodHistory: history,
          isCycleLengthUnknown: StorageService.isCycleLengthUnknown(),
        );
        try {
          await NotificationService.schedulePhaseNotifications(cs);
        } catch (_) {}
      } else {
        try {
          await NotificationService.cancelAll();
        } catch (_) {}
      }
      refreshSyncStatusNotifier();
      onVaultDataChanged?.call();
      CloudGroundTruthService.onLocalDataMerged?.call();
    });
  }

  /// Explicit authenticated Account A -> Account B portability transfer.
  /// Preserves Account A (cloud + local recovery copy) until deleted separately.
  static Future<AccountTransferResult> transferAccountData({
    required VaultAuthSession sourceSession,
    required VaultAuthSession destinationSession,
    Map<String, VaultConflictChoice> conflictChoices = const {},
    bool allowOverwriteConflicts = false,
    Directory? recoveryDirOverride,
  }) async {
    if (sourceSession.uid == destinationSession.uid) {
      return const AccountTransferResult(
        success: false,
        message: 'Source and destination accounts are the same.',
      );
    }
    final sourcePreview = await inspectRemoteVault(sourceSession);
    VaultSnapshotData? sourceData;
    if (StorageService.activeScope == StorageService.uidScope(sourceSession.uid)) {
      sourceData = await VaultSnapshotData.captureLocal();
    } else {
      sourceData = sourcePreview.snapshot;
    }
    if (sourceData == null) {
      return const AccountTransferResult(
        success: false,
        message: 'No history found on the source account to transfer.',
      );
    }

    final destPreview = await inspectRemoteVault(destinationSession);
    if (destPreview.errorMessage != null) {
      return AccountTransferResult(
        success: false,
        message: 'Could not reach destination account: ${destPreview.errorMessage}',
      );
    }

    if (destPreview.hasData && (destPreview.etag?.trim().isEmpty ?? true)) {
      return const AccountTransferResult(
          success: false,
          message:
              'Could not verify the destination revision. Please try again.');
    }
    VaultSnapshotData finalPayloadSnap = sourceData;
    if (destPreview.hasData && destPreview.snapshot != null) {
      final plan = VaultMergePlanner.plan(
        local: sourceData,
        incoming: destPreview.snapshot!,
      );
      if (plan.hasConflicts &&
          !allowOverwriteConflicts &&
          plan.conflicts.any((c) => !conflictChoices.containsKey(c.id))) {
        return AccountTransferResult(
          success: false,
          conflictResolutionRequired: true,
          plan: plan,
          message: 'Destination account already contains history with conflicts to resolve.',
        );
      }
      finalPayloadSnap = plan.buildResolvedSnapshot(
        conflictChoices,
        requireExplicitResolution: !allowOverwriteConflicts && plan.hasConflicts,
      );
    }

    // Write verified payload to destination & read back to confirm integrity.
    final now = DateTime.now().toUtc();
    final uploadBody = finalPayloadSnap.toVaultPayload(
      accountKey: destinationSession.uid,
      displayId: destinationSession.email ?? destinationSession.uid,
      timestampUtc: now,
    );
    uploadBody['owner_uid'] = destinationSession.uid;

    final putRes = await _authedRequest(
      destinationSession,
      (token) => http
          .put(
            _vaultUrl(destinationSession.uid, token),
            headers: {
              'Content-Type': 'application/json',
              'If-Match': destPreview.hasData ? destPreview.etag! : 'null_etag',
            },
            body: jsonEncode(uploadBody),
          )
          .timeout(const Duration(seconds: 12)),
    );
    if (putRes.statusCode < 200 || putRes.statusCode >= 300) {
      return AccountTransferResult(
        success: false,
        message: 'Destination upload failed (${putRes.statusCode}); source history intact.',
      );
    }

    final verifyRes = await inspectRemoteVault(destinationSession);
    if (!verifyRes.hasData || verifyRes.snapshot == null) {
      return const AccountTransferResult(
        success: false,
        message: 'Could not verify transferred copy; source history intact.',
      );
    }

    final destScope = StorageService.uidScope(destinationSession.uid);
    await StorageService.switchAccountScope(
      destScope,
      uid: destinationSession.uid,
      email: destinationSession.email,
      displayName: finalPayloadSnap.profile.name,
    );
    await VaultMergePlanner.commitSnapshotToActiveContainer(
      finalPayloadSnap,
      markDirty: false,
      createRecoveryPoint: true,
      recoveryDirOverride: recoveryDirOverride,
    );
    await StorageService.setGoogleVaultBinding(
      uid: destinationSession.uid,
      email: destinationSession.email,
      displayName: finalPayloadSnap.profile.name,
    );
    await _setSyncState(
      VaultSyncStatus.backedUp,
      email: destinationSession.email,
      verifiedAt: now,
    );
    await _rescheduleAfterStateChange(finalPayloadSnap);
    onVaultDataChanged?.call();

    return const AccountTransferResult(
      success: true,
      message: 'Transferred and verified on destination account. Original backup remains untouched.',
    );
  }

  /// Deliberate same-person merge of two authenticated Google accounts.
  static Future<AccountTransferResult> mergeSamePersonAccounts({
    required VaultAuthSession primarySession,
    required VaultAuthSession secondarySession,
    required bool samePersonConfirmed,
    Map<String, VaultConflictChoice> conflictChoices = const {},
    Directory? recoveryDirOverride,
  }) async {
    if (!samePersonConfirmed) {
      return const AccountTransferResult(
        success: false,
        message: 'Same-person confirmation is required before merging two timelines.',
      );
    }
    return transferAccountData(
      sourceSession: secondarySession,
      destinationSession: primarySession,
      conflictChoices: conflictChoices,
      allowOverwriteConflicts: false,
      recoveryDirOverride: recoveryDirOverride,
    );
  }

  // ── Separated Disconnect / Delete Operations ────────────────────────────────

  /// Disconnects Google Vault while preserving all local history on the phone
  /// and leaving the Cloud Vault intact for future reconnection.
  static Future<void> disconnectKeepLocal() async {
    bumpGeneration();
    await CloudGroundTruthService.finishPendingUploads();
    await _serialized(() async {
      await StorageService.clearGoogleVaultBinding();
      refreshSyncStatusNotifier();
      onVaultDataChanged?.call();
    });
  }

  /// Removes ONLY this device's local container for [uid] (Cloud Vault stays safe).
  static Future<void> removeLocalAccountData(String uid) async {
    bumpGeneration();
    await CloudGroundTruthService.finishPendingUploads();
    await _serialized(() => _removeLocalAccountDataInternal(uid));
  }

  static Future<void> _removeLocalAccountDataInternal(String uid) async {
    await StorageService.removeLocalAccountContainer(StorageService.uidScope(uid));
    refreshSyncStatusNotifier();
    onVaultDataChanged?.call();
  }

  /// Deletes ONLY the authenticated Cloud Vault on Firebase while preserving local phone data.
  static Future<bool> deleteCloudVaultOnly(VaultAuthSession session) async {
    bumpGeneration();
    await CloudGroundTruthService.finishPendingUploads();
    return _serialized(() => _deleteCloudVaultOnlyInternal(session));
  }

  static Future<bool> _deleteCloudVaultOnlyInternal(VaultAuthSession session) async {
    try {
      final res = await _authedRequest(
        session,
        (token) => http
            .delete(_vaultUrl(session.uid, token))
            .timeout(const Duration(seconds: 10)),
      );
      if (res.statusCode >= 200 && res.statusCode < 300) {
        final targetScope = StorageService.uidScope(session.uid);
        await StorageService.clearGoogleVaultBinding(scope: targetScope);
        await StorageService.removeScopedKey('last_cloud_sync_time', targetScope);
        refreshSyncStatusNotifier();
        return true;
      }
      return false;
    } catch (_) {
      return false;
    }
  }

  /// Deletes Cloud Vault FIRST; only removes the local phone container if cloud deletion succeeded.
  static Future<bool> deletePhoneAndCloud(VaultAuthSession session) async {
    bumpGeneration();
    await CloudGroundTruthService.finishPendingUploads();
    return _serialized(() async {
      final cloudOk = await _deleteCloudVaultOnlyInternal(session);
      if (!cloudOk) return false;
      await _removeLocalAccountDataInternal(session.uid);
      return true;
    });
  }

  static Future<void> _rescheduleAfterStateChange(VaultSnapshotData snap) async {
    try {
      final cs = CycleEngine.calculate(
        snap.profile,
        periodHistory: snap.periods,
        isCycleLengthUnknown: snap.unknownCycle,
      );
      await NotificationService.schedulePhaseNotifications(cs);
    } catch (_) {}
  }
}
