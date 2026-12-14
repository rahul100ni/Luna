import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:go_router/go_router.dart';
import '../../core/constants/phase_constants.dart';
import '../../core/providers/cycle_provider.dart';
import '../../core/providers/theme_provider.dart';
import '../../core/services/cycle_engine.dart';
import '../../core/services/notification_service.dart';
import '../../core/services/storage_service.dart';
import '../../core/services/cloud_ground_truth_service.dart';
import '../../core/services/google_auth_bridge.dart';
import '../../core/services/google_vault_service.dart';
import '../vault/vault_sheets.dart';
import 'version_manager_screen.dart';
import 'luna_memories_screen.dart';
import '../../core/theme/luna_tokens.dart';

// Notification preference keys: imported from notification_service.dart (single source of truth)
// kNotifDailyCheckin, kNotifPeriodSoon, kNotifPhaseChange, kNotifPms,
// kNotifDailyHour, kNotifDailyMinute are top-level constants in notification_service.dart


class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});
  static const String _appVersion = kLunaAppVersion;

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  int _versionTapCount = 0;
  DateTime? _lastVersionTapTime;
  bool _openingVersionManager = false;
  bool _isWiping = false;
  bool _isSyncing = false;

  Future<void> _syncNotificationsFromContainer(ProviderContainer container) async {
    final cycleState = container.read(cycleStateProvider);
    try {
      if (cycleState != null && cycleState.isAnchored) {
        await NotificationService.schedulePhaseNotifications(cycleState);
      } else {
        await NotificationService.cancelAll();
      }
    } catch (_) {}
  }

  // ── Secret version footer tap handler ───────────────────────────────────────
  void _onVersionTap(PhaseColors colors) {
    if (_openingVersionManager) return;
    final now = DateTime.now();
    final elapsedOk = _lastVersionTapTime != null &&
        now.difference(_lastVersionTapTime!).inSeconds <= 2;
    _lastVersionTapTime = now;
    final n = elapsedOk ? _versionTapCount + 1 : 1;
    if (n >= 5) {
      setState(() {
        _versionTapCount = 0;
        _openingVersionManager = true;
      });
      Navigator.of(context)
          .push(
            MaterialPageRoute(
              builder: (_) => VersionManagerScreen(
                colors: colors,
                onClose: () => Navigator.of(context).pop(),
              ),
            ),
          )
          .whenComplete(() {
        if (mounted) {
          setState(() => _openingVersionManager = false);
        }
      });
    } else {
      setState(() => _versionTapCount = n);
    }
  }

  // ── 1. Edit name bottom sheet ────────────────────────────────────────────────
  void _showEditNameSheet(PhaseColors colors, String currentName) {
    final container = ProviderScope.containerOf(context, listen: false);
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => _EditNameSheet(
        colors: colors,
        initialName: currentName,
        onSave: (newName) async {
          final profile = container.read(profileProvider);
          if (profile != null) {
            await container
                .read(profileProvider.notifier)
                .saveProfile(profile.copyWith(name: newName));
          }
        },
      ),
    );
  }

  // ── 2. Cycle length bottom sheet ─────────────────────────────────────────────
  void _showCycleLengthSheet(PhaseColors colors, int current) {
    final container = ProviderScope.containerOf(context, listen: false);
    int selected = current;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        return _BottomSheetContainer(
          colors: colors,
          child: StatefulBuilder(
            builder: (ctx, setSheetState) {
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _SheetTitle(label: 'Cycle Length', colors: colors),
                  const SizedBox(height: 6),
                  Text(
                    'Average days between periods (21 to 45).\nApplies to current and upcoming cycles; past logged cycles remain untouched.',
                    style: GoogleFonts.dmSans(
                      fontSize: 13,
                      color: colors.onSurface.withValues(alpha: 0.6),
                      height: 1.4,
                    ),
                  ),
                  const SizedBox(height: 24),
                  _NumberPicker(
                    colors: colors,
                    value: selected,
                    min: 21,
                    max: 45,
                    onChanged: (v) => setSheetState(() => selected = v),
                  ),
                  const SizedBox(height: 24),
                  _SheetSaveButton(
                    colors: colors,
                    onTap: () async {
                      final profile = container.read(profileProvider);
                      if (profile != null) {
                        await StorageService.setCycleLengthCalibrated();
                        await container
                            .read(profileProvider.notifier)
                            .saveProfile(profile.copyWith(
                              averageCycleLength: selected,
                            ));
                      }
                      if (ctx.mounted) Navigator.of(ctx).pop();
                    },
                  ),
                ],
              );
            },
          ),
        );
      },
    );
  }

  // ── 3. Period length bottom sheet ────────────────────────────────────────────
  void _showPeriodLengthSheet(PhaseColors colors, int current) {
    final container = ProviderScope.containerOf(context, listen: false);
    int selected = current;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        return _BottomSheetContainer(
          colors: colors,
          child: StatefulBuilder(
            builder: (ctx, setSheetState) {
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _SheetTitle(label: 'Period Length', colors: colors),
                  const SizedBox(height: 6),
                  Text(
                    'Average days of bleeding (2 to 10).\nApplies to current and upcoming cycles; past logged cycles remain untouched.',
                    style: GoogleFonts.dmSans(
                      fontSize: 13,
                      color: colors.onSurface.withValues(alpha: 0.6),
                      height: 1.4,
                    ),
                  ),
                  const SizedBox(height: 24),
                  _NumberPicker(
                    colors: colors,
                    value: selected,
                    min: 2,
                    max: 10,
                    onChanged: (v) => setSheetState(() => selected = v),
                  ),
                  const SizedBox(height: 24),
                  _SheetSaveButton(
                    colors: colors,
                    onTap: () async {
                      final profile = container.read(profileProvider);
                      if (profile != null) {
                        await StorageService.setPeriodLengthCalibrated();
                        await container
                            .read(profileProvider.notifier)
                            .saveProfile(profile.copyWith(
                              averagePeriodLength: selected,
                            ));
                      }
                      if (ctx.mounted) Navigator.of(ctx).pop();
                    },
                  ),
                ],
              );
            },
          ),
        );
      },
    );
  }

  // ── 4. Log period start date ─────────────────────────────────────────────────
  Future<void> _showLogPeriodDate(PhaseColors colors) async {
    final container = ProviderScope.containerOf(context, listen: false);
    final notifier = container.read(periodHistoryProvider.notifier);
    await notifier.ready;
    if (!mounted) return;
    final profile = container.read(profileProvider);
    final historyNow = container.read(periodHistoryProvider);
    final existingDate = historyNow.firstOrNull?.startDate ?? profile?.lastPeriodStart;
    final hasExisting = existingDate != null;

    if (hasExisting) {
      final existingStr = '${existingDate.day}/${existingDate.month}/${existingDate.year}';
      final action = await showModalBottomSheet<String>(
        context: context,
        backgroundColor: Colors.transparent,
        builder: (ctx) => Container(
          decoration: BoxDecoration(
            color: colors.surface,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
          ),
          padding: const EdgeInsets.fromLTRB(24, 20, 24, 32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: colors.onSurface.withValues(alpha: 0.2),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 20),
              Text(
                'Period Start Date',
                style: GoogleFonts.cormorantGaramond(
                  fontSize: 22,
                  fontWeight: FontWeight.w700,
                  color: colors.onSurface,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                'Currently set to $existingStr',
                style: GoogleFonts.dmSans(
                  fontSize: 13,
                  color: colors.onSurface.withValues(alpha: 0.5),
                ),
              ),
              const SizedBox(height: 20),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: colors.primary.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(Icons.edit_calendar_rounded,
                      color: colors.accent, size: 20),
                ),
                title: Text('Change start date',
                    style: GoogleFonts.dmSans(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: colors.onSurface)),
                onTap: () => Navigator.pop(ctx, 'change'),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: Colors.red.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Icon(Icons.delete_outline_rounded,
                      color: Colors.redAccent, size: 20),
                ),
                title: Text('Clear start date (not started yet)',
                    style: GoogleFonts.dmSans(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: Colors.redAccent)),
                subtitle: Text(
                    'Removes current assumptions until you log your period',
                    style: GoogleFonts.dmSans(
                        fontSize: 12,
                        color: colors.onSurface.withValues(alpha: 0.4))),
                onTap: () => Navigator.pop(ctx, 'clear'),
              ),
            ],
          ),
        ),
      );

      if (action == 'clear') {
        await notifier.ready;
        final entry = container.read(periodHistoryProvider).where(
            (p) => DateUtils.isSameDay(p.startDate, existingDate)).firstOrNull;
        if (entry != null) {
          await notifier.removePeriodEntry(entry.id);
        } else {
          await container.read(profileProvider.notifier).syncLastPeriod(null);
        }
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
                content: Text('Period date cleared.')),
          );
        }
        return;
      }

      if (action != 'change') return;
    }

    if (!mounted) return;

    final now = DateTime.now();
    final todayNorm = DateTime(now.year, now.month, now.day);
    final initialDate = existingDate ?? todayNorm;
    final safeInitial = initialDate.isAfter(todayNorm) ? todayNorm : initialDate;
    final minBound = todayNorm.addCalendarDays(-365);
    final firstDate = safeInitial.isBefore(minBound)
        ? safeInitial
        : minBound;

    final picked = await showDatePicker(
      context: context,
      initialDate: safeInitial,
      firstDate: firstDate,
      lastDate: now,
      builder: (context, child) {
        return Theme(
          data: Theme.of(context).copyWith(
            colorScheme: ColorScheme.dark(
              primary: colors.primary,
              surface: colors.surface,
              onSurface: colors.onSurface,
            ),
          ),
          child: child!,
        );
      },
    );
    if (picked == null || !mounted) return;

    final dateStr = '${picked.day}/${picked.month}/${picked.year}';

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: colors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(LunaTokens.radiusCard),
          side: BorderSide(color: colors.onSurface.withValues(alpha: 0.1)),
        ),
        title: Text(
          'Update Cycle Start Date',
          style: LunaTypography.cardTitle(colors.onSurface, fontSize: 21),
        ),
        content: Text(
          'This will set your cycle start date to $dateStr. Continue?',
          style: LunaTypography.body(
            colors.onSurface.withValues(alpha: 0.72),
            fontSize: 13.5,
            height: 1.5,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(
              'Cancel',
              style: LunaTypography.label(
                colors.onSurface.withValues(alpha: 0.62),
                fontSize: 13,
              ),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(
              'Save',
              style: LunaTypography.label(
                colors.accent,
                fontSize: 13,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      await notifier.ready;
      final pickedNorm = picked.toCalendarDate();
      final history = container.read(periodHistoryProvider);
      final earlierPeriod = existingDate != null &&
          history.any(
            (p) =>
                p.startDate.calendarDaysDifference(existingDate) != 0 &&
                pickedNorm.isBefore(p.startDate.toCalendarDate()) &&
                p.startDate.calendarDaysDifference(pickedNorm) >= 14,
          );
      try {
        if (earlierPeriod) {
          await notifier.addPeriodStart(pickedNorm, source: 'settings');
        } else {
          await notifier.updatePeriodStart(pickedNorm, oldDate: existingDate);
        }
      } on StateError catch (error) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error.message)));
        return;
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              earlierPeriod
                  ? 'Earlier period start added for ${picked.day}/${picked.month}/${picked.year}'
                  : 'Period start date updated to ${picked.day}/${picked.month}/${picked.year}',
              style: LunaTypography.body(
                colors.onSurface,
                fontSize: 13,
                fontWeight: FontWeight.w500,
              ),
            ),
            backgroundColor: colors.surface,
            behavior: SnackBarBehavior.floating,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
              side: BorderSide(color: colors.onSurface.withValues(alpha: 0.12)),
            ),
            duration: const Duration(seconds: 2),
          ),
        );
      }
    }


  }

  // ── 5. Notification preferences bottom sheet ─────────────────────────────────
  void _showNotificationSheet(PhaseColors colors) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => _NotificationSheet(colors: colors),
    );
  }

  // ── 6. Cloud Vault & Multi-Device Sync Helpers ─────────────────────────────
  String _formatSyncIdSubtitle() {
    final syncId = StorageService.getCloudSyncId();
    if (syncId == null || syncId.isEmpty) {
      return 'Not linked yet (tap to set email or Sync ID)';
    }
    return 'ID: $syncId';
  }

  String _formatLastSyncSubtitle() {
    final lastSync = StorageService.getLastCloudSyncTime();
    if (lastSync == null) {
      return 'Tap to back up your cycle history';
    }
    final now = DateTime.now();
    final diff = now.difference(lastSync);
    if (diff.inMinutes < 1) {
      return 'Synced just now';
    } else if (diff.inHours < 1) {
      return 'Synced ${diff.inMinutes}m ago';
    } else if (diff.inDays < 1) {
      return 'Synced ${diff.inHours}h ago';
    } else {
      return 'Synced on ${lastSync.day}/${lastSync.month}/${lastSync.year}';
    }
  }

  Future<void> _connectGoogleVault(PhaseColors colors) async {
    if (_isSyncing) return;
    setState(() => _isSyncing = true);
    final container = ProviderScope.containerOf(context, listen: false);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final signIn = await GoogleAuthBridge.signInInteractive();
      if (!mounted) return;
      if (signIn.wasCancelled) return;
      if (!signIn.isSuccess || signIn.session == null) {
        messenger.showSnackBar(
          SnackBar(
            backgroundColor: colors.surface,
            content: Text(
              signIn.errorMessage ?? 'Could not sign in with Google right now.',
              style: GoogleFonts.dmSans(color: colors.onSurface),
            ),
          ),
        );
        return;
      }

      final session = signIn.session!;
      final prep = await GoogleVaultService.connectAndPrepare(session);
      if (!mounted) return;

      String feedback = prep.message;
      if (prep.disposition == GoogleConnectDisposition.restoreAvailable &&
          prep.remotePreview != null) {
        final preview = prep.remotePreview!;
        final ok = await showDialog<bool>(
          context: context,
          barrierColor: Colors.black.withValues(alpha: 0.7),
          builder: (ctx) => AlertDialog(
            backgroundColor: colors.surface,
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
            title: Text(
              'Restore Google Vault?',
              style: GoogleFonts.cormorantGaramond(
                fontSize: 21,
                fontWeight: FontWeight.w700,
                color: colors.onSurface,
              ),
            ),
            content: Text(
              'Found existing history for ${session.email ?? 'this Google account'} '
              '(${preview.cycleCount} cycles, ${preview.logCount} daily logs, ${preview.memoryCount} memories). Restore it now?',
              style: GoogleFonts.dmSans(
                fontSize: 13,
                color: colors.onSurface.withValues(alpha: 0.7),
                height: 1.45,
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(
                  'Later',
                  style: GoogleFonts.dmSans(
                    color: colors.onSurface.withValues(alpha: 0.55),
                  ),
                ),
              ),
              FilledButton(
                style: FilledButton.styleFrom(backgroundColor: colors.primary),
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Restore Now'),
              ),
            ],
          ),
        );
        if (ok == true && mounted) {
          final restoreRes = await GoogleVaultService.restoreFromRemotePreview(
            session: session,
            preview: preview,
          );
          feedback = restoreRes.message;
        }
      } else if (prep.disposition ==
              GoogleConnectDisposition.reconciliationRequired &&
          prep.mergePlan != null) {
        final reconcileRes = await showVaultReconciliationSheet(
          context,
          colors: colors,
          session: session,
          plan: prep.mergePlan!,
        );
        if (reconcileRes != null) {
          feedback = reconcileRes.message;
        }
      }

      await refreshLunaProvidersFromStorage(container);
      if (!mounted) return;
      setState(() {});
      messenger.showSnackBar(
        SnackBar(
          backgroundColor: colors.surface,
          content: Text(
            feedback,
            style: GoogleFonts.dmSans(color: colors.onSurface),
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _isSyncing = false);
    }
  }

  Future<void> _syncGoogleVaultNow(PhaseColors colors) async {
    if (_isSyncing) return;
    setState(() => _isSyncing = true);
    final container = ProviderScope.containerOf(context, listen: false);
    final messenger = ScaffoldMessenger.of(context);
    var delegatedToConnect = false;
    try {
      final session = await GoogleAuthBridge.sessionForActiveVaultAsync();
      if (!mounted) return;
      if (session == null) {
        delegatedToConnect = true;
        setState(() => _isSyncing = false);
        await _connectGoogleVault(colors);
        return;
      }
      var res = await GoogleVaultService.syncNow(session);
      if (res.conflictsDetected > 0 &&
          GoogleVaultService.pendingConflictPlan != null &&
          mounted) {
        final recRes = await showVaultReconciliationSheet(
          context,
          colors: colors,
          session: session,
          plan: GoogleVaultService.pendingConflictPlan!,
        );
        if (recRes != null) {
          res = recRes;
        }
      }
      if (res.mergedRemoteChanges || res.success) {
        await refreshLunaProvidersFromStorage(container);
      }
      if (!mounted) return;
      setState(() {});
      messenger.showSnackBar(
        SnackBar(
          backgroundColor: colors.surface,
          content: Text(
            res.message,
            style: GoogleFonts.dmSans(color: colors.onSurface),
          ),
        ),
      );
    } finally {
      if (mounted && !delegatedToConnect) {
        setState(() => _isSyncing = false);
      }
    }
  }

  Future<void> _triggerManualSync(PhaseColors colors) async {
    if (_isSyncing) return;
    _isSyncing = true;
    final container = ProviderScope.containerOf(context, listen: false);
    final scaffoldMessenger = ScaffoldMessenger.of(context);
    try {
      scaffoldMessenger.showSnackBar(
        SnackBar(
          content: Text('Syncing to Cloud Vault...', style: GoogleFonts.dmSans()),
          duration: const Duration(seconds: 1),
          backgroundColor: colors.surface,
        ),
      );
      final res = await CloudGroundTruthService.syncAll();
      if (res.mergedRemoteChanges) {
        container.invalidate(profileProvider);
        await container.read(periodHistoryProvider.notifier).refresh();
        await container.read(logEntriesProvider.notifier).refresh();
        await _syncNotificationsFromContainer(container);
      }
      if (!mounted) return;
      setState(() {});
      scaffoldMessenger.showSnackBar(
        SnackBar(
          content: Text(res.message, style: GoogleFonts.dmSans(color: colors.onSurface)),
          backgroundColor: colors.surface,
        ),
      );
    } finally {
      if (mounted) _isSyncing = false;
    }
  }

  Future<void> _showCloudVaultDialog(PhaseColors colors) async {
    final container = ProviderScope.containerOf(context, listen: false);
    final current = StorageService.getCloudSyncId() ?? '';
    final result = await showDialog<_CloudVaultActionResult>(
      context: context,
      builder: (ctx) => _CloudVaultDialog(colors: colors, initialId: current),
    );
    if (result == null) return;
    await StorageService.setCloudSyncId(result.syncId);
    if (result.backupNow) {
      final syncRes = await CloudGroundTruthService.syncAll(explicitSyncId: result.syncId);
      if (syncRes.mergedRemoteChanges) {
        container.invalidate(profileProvider);
        await container.read(periodHistoryProvider.notifier).refresh();
        await container.read(logEntriesProvider.notifier).refresh();
        await _syncNotificationsFromContainer(container);
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            backgroundColor: colors.surface,
            content: Text(
              syncRes.success
                  ? 'Cloud Vault linked & backed up!'
                  : 'Sync ID saved locally; backup failed: ${syncRes.message}',
              style: GoogleFonts.dmSans(
                color: syncRes.success ? colors.onSurface : const Color(0xFFD94F6E),
              ),
            ),
          ),
        );
      }
    }
    if (mounted) setState(() {});
  }

  Future<void> _showRestoreFromCloudDialog(PhaseColors colors) async {
    if (_isSyncing) return;
    final container = ProviderScope.containerOf(context, listen: false);
    final current = StorageService.getCloudSyncId() ?? '';
    final syncKey = await showDialog<String>(
      context: context,
      builder: (ctx) => _RestoreCloudDialog(colors: colors, initialId: current),
    );
    if (!mounted || syncKey == null || syncKey.isEmpty) return;

    // SAFETY: Show a destructive action confirmation before wiping local data.
    // Restoring from a new Sync ID completely replaces all local records.
    final confirmed = await showDialog<bool>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.7),
      builder: (confirmCtx) => AlertDialog(
        backgroundColor: colors.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text(
          'Replace device data?',
          style: GoogleFonts.cormorantGaramond(
            fontSize: 20,
            fontWeight: FontWeight.w700,
            color: colors.onSurface,
          ),
        ),
        content: Text(
          'Restoring from this Cloud Vault will replace ALL cycle data, logs, and memories on this device. This prevents mixing different accounts and cannot be undone.',
          style: GoogleFonts.dmSans(
            fontSize: 13.5,
            color: colors.onSurface.withValues(alpha: 0.65),
            height: 1.5,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(confirmCtx, false),
            child: Text(
              'Cancel',
              style: GoogleFonts.dmSans(
                color: colors.onSurface.withValues(alpha: 0.5),
              ),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.pop(confirmCtx, true),
            child: Text(
              'Replace & Restore',
              style: GoogleFonts.dmSans(
                color: const Color(0xFFD94F6E),
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    _isSyncing = true;
    final scaffoldMessenger = ScaffoldMessenger.of(context);
    try {
      scaffoldMessenger.showSnackBar(
        SnackBar(
          content: Text(
            'Restoring data from Cloud Vault...',
            style: GoogleFonts.dmSans(color: colors.onSurface),
          ),
          backgroundColor: colors.surface,
        ),
      );

      final res = await CloudGroundTruthService.restoreFromCloud(syncKey);
      if (res.success) {
        container.invalidate(profileProvider);
        await container.read(periodHistoryProvider.notifier).refresh();
        await container.read(logEntriesProvider.notifier).refresh();
        await _syncNotificationsFromContainer(container);
        if (!mounted) return;
        setState(() {});
        scaffoldMessenger.showSnackBar(
          SnackBar(
            content: Text(
              'Restored ${res.cyclesRestored} cycles, ${res.logsRestored} logs, and ${res.memoriesRestored} companion memories! 🌸',
              style: GoogleFonts.dmSans(color: colors.onSurface),
            ),
            backgroundColor: colors.surface,
          ),
        );
      } else if (mounted) {
        scaffoldMessenger.showSnackBar(
          SnackBar(
            content: Text(res.message, style: GoogleFonts.dmSans(color: const Color(0xFFD94F6E))),
            backgroundColor: colors.surface,
          ),
        );
      }
    } finally {
      if (mounted) _isSyncing = false;
    }
  }

  // ── 7. Reset All Data ─────────────────────────────────────────────────────────────
  Future<void> _performDeviceWipe({required bool wipeCloud}) async {
    if (_isWiping) return;
    _isWiping = true;
    final generation = StorageService.storageGeneration;
    final profiles = StorageService.listSavedAccountContainers();
    final last = StorageService.lastVerifiedBackup?.toLocal();
    final names = <String>{
      'Guest',
      ...profiles.map((p) => p.email ?? p.displayName ?? 'Saved profile'),
      if (StorageService.googleVaultEmail != null)
        StorageService.googleVaultEmail!
    };
    final cloud = <String>[
      if (StorageService.isGoogleVaultEnabled)
        StorageService.googleVaultEmail ?? 'active Google Vault',
      if ((StorageService.getCloudSyncId() ?? '').isNotEmpty)
        'active legacy Sync ID'
    ];
    final approved = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
              title: Text(wipeCloud
                  ? 'Erase device and connected backup?'
                  : 'Erase this device?'),
              scrollable: true,
              content: Text([
                'This deletes local history and recovery copies for all profiles including ${names.join(", ")}.',
                if (wipeCloud)
                  cloud.isEmpty
                      ? 'No connected backup to delete.'
                      : 'Also delete ${cloud.join(" and ")}. Other cloud profiles stay unchanged.',
                if (!wipeCloud) 'Cloud backups stay unchanged.',
                last == null
                    ? 'No verified backup for the current profile.'
                    : 'Last sync for the current profile was ${last.toString().substring(0, 16)}.',
                if (StorageService.hasPendingCloudSync())
                  'This profile has unsynced changes.',
                'Anything missing from a retained backup will be lost. This cannot be undone.',
              ].join('\n\n')),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(ctx, false),
                    child: const Text('Cancel')),
                TextButton(
                    onPressed: () => Navigator.pop(ctx, true),
                    child: Text(
                        wipeCloud ? 'Erase device and backup' : 'Erase device'))
              ],
            ));
    if (approved != true ||
        !mounted ||
        generation != StorageService.storageGeneration) {
      _isWiping = false;
      return;
    }
    final container = ProviderScope.containerOf(context, listen: false);
    final router = GoRouter.maybeOf(context);
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      await CloudGroundTruthService.finishPendingUploads();
      await GoogleVaultService.finishPendingOperations();
      if (generation != StorageService.storageGeneration) return;
      if (wipeCloud && StorageService.isGoogleVaultEnabled) {
        final session = await GoogleAuthBridge.sessionForActiveVaultAsync();
        if (session == null ||
            !await GoogleVaultService.deleteCloudVaultOnly(session)) {
          if (mounted) {
            messenger?.showSnackBar(
              const SnackBar(
                content: Text(
                  'Cloud deletion failed. Your local data is still available.',
                ),
              ),
            );
          }
          return;
        }
      }
      if (generation != StorageService.storageGeneration) return;
      final syncId = StorageService.getCloudSyncId();
      if (wipeCloud && syncId != null && syncId.isNotEmpty) {
        if (!await CloudGroundTruthService.wipeCloudData(syncId)) {
          if (mounted) {
            messenger?.showSnackBar(
                const SnackBar(content: Text('Cloud deletion failed. Your local data is still available.')));
          }
          return;
        }
      }
      try {
        await NotificationService.cancelAll();
      } catch (_) {}
      if (generation != StorageService.storageGeneration) return;
      await StorageService.clearAllDeviceData();
      await GoogleAuthBridge.signOutAuth();
      GoogleVaultService.refreshSyncStatusNotifier();
      container.invalidate(profileProvider);
      container.invalidate(periodHistoryProvider);
      container.invalidate(logEntriesProvider);
      if (mounted) {
        context.go('/onboarding');
      } else {
        router?.go('/onboarding');
      }
    } finally {
      if (mounted) _isWiping = false;
    }
  }

  // ── 7. About Luna dialog ─────────────────────────────────────────────────────

  void _showAboutLunaSheet(PhaseColors colors) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => Container(
        padding: const EdgeInsets.fromLTRB(24, 20, 24, 36),
        decoration: BoxDecoration(
          color: colors.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
          border: Border.all(color: colors.primary.withValues(alpha: 0.2)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: colors.onSurface.withValues(alpha: 0.2),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            const SizedBox(height: 20),
            Row(
              children: [
                Container(
                  width: 52,
                  height: 52,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: RadialGradient(
                      colors: [colors.primary, colors.secondary],
                    ),
                  ),
                  child: const Center(
                    child: Icon(
                      Icons.nightlight_round,
                      color: Colors.white,
                      size: 24,
                    ),
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Luna',
                        style: LunaTypography.displaySerif(
                          colors.onSurface,
                          fontSize: 26,
                          fontWeight: FontWeight.w700,
                          height: 1.05,
                        ),
                      ),
                      Text(
                        SettingsScreen._appVersion,
                        style: LunaTypography.label(
                          colors.accent,
                          fontSize: 13,
                        ).copyWith(fontFeatures: LunaTypography.liningDigits),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 20),
            Text(
              'Luna is an intimate, scientifically grounded companion designed to honor and demystify your natural biological rhythms.',
              style: GoogleFonts.dmSans(
                fontSize: 14,
                color: colors.onSurface.withValues(alpha: 0.8),
                height: 1.5,
              ),
            ),
            const SizedBox(height: 20),
            _buildAboutPillar(
              icon: Icons.lock_outline_rounded,
              title: '100% Private & Device-Owned',
              desc: 'Your logs and period dates live strictly on your device. Zero tracking, zero third-party data brokers.',
              colors: colors,
            ),
            const SizedBox(height: 12),
            _buildAboutPillar(
              icon: Icons.biotech_outlined,
              title: 'Endocrinology-First Science',
              desc: 'No artificial 28-day assumptions. Luna respects your real biology, whether your rhythm is 21, 35, or 45 days.',
              colors: colors,
            ),
            const SizedBox(height: 12),
            _buildAboutPillar(
              icon: Icons.favorite_outline_rounded,
              title: 'Intimate Neural Memory',
              desc: 'Luna remembers your emotional context, pain patterns, and vulnerabilities with deep, gentle empathy.',
              colors: colors,
            ),
            const SizedBox(height: 12),
            _buildAboutPillar(
              icon: Icons.cloud_done_outlined,
              title: 'Offline-First & Cloud Vault',
              desc: 'Works completely offline on your phone. Optional Cloud Vault sync transfers data over HTTPS so you can restore or switch devices anytime.',
              colors: colors,
            ),
            const SizedBox(height: 24),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed: () => Navigator.pop(ctx),
                style: ElevatedButton.styleFrom(
                  backgroundColor: colors.primary,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                  ),
                  padding: const EdgeInsets.symmetric(vertical: 14),
                ),
                child: Text(
                  'Close',
                  style: GoogleFonts.dmSans(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildAboutPillar({
    required IconData icon,
    required String title,
    required String desc,
    required PhaseColors colors,
  }) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 20, color: colors.accent),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: GoogleFonts.dmSans(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                  color: colors.onSurface,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                desc,
                style: GoogleFonts.dmSans(
                  fontSize: 12,
                  color: colors.onSurface.withValues(alpha: 0.65),
                  height: 1.4,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  String _formatDisplayName(String? raw) {
    final trimmed = (raw ?? '').trim();
    if (trimmed.isEmpty) return 'Luna User';
    return trimmed
        .split(RegExp(r'\s+'))
        .map((w) => w.isEmpty
            ? ''
            : '${w.characters.first.toUpperCase()}${w.substring(w.characters.first.length)}')
        .join(' ');
  }

  // ── Build ────────────────────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    final colors = ref.watch(phaseColorsProvider);
    final profile = ref.watch(profileProvider);
    final periodHistory = ref.watch(periodHistoryProvider);
    final hasCycleAnchor = ref.watch(hasCycleAnchorProvider);
    final isCycleUnknown = ref.watch(isCycleLengthUnknownProvider);
    final isPeriodUnknown = ref.watch(isPeriodLengthUnknownProvider);
    final displayName = _formatDisplayName(profile?.name);
    final trimmedName = profile?.name.trim() ?? '';
    final avatarInitial = trimmedName.isNotEmpty
        ? trimmedName.characters.first.toUpperCase()
        : null;
    final gutter = LunaTokens.pageGutter(context);
    final bottomPad = MediaQuery.paddingOf(context).bottom + 32;

    return Scaffold(
      backgroundColor: colors.background,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        leading: IconButton(
          tooltip: 'Back',
          icon: Icon(
            Icons.arrow_back_ios_new_rounded,
            color: colors.onSurface.withValues(alpha: 0.7),
            size: 19,
          ),
          onPressed: () {
            if (context.canPop()) {
              context.pop();
            } else {
              context.go('/home');
            }
          },
        ),
        title: Text(
          'Settings',
          style: LunaTypography.displaySerif(
            colors.onSurface,
            fontSize: 24,
            fontWeight: FontWeight.w700,
          ),
        ),
        centerTitle: true,
      ),
      body: ListView(
        padding: EdgeInsets.fromLTRB(gutter, 12, gutter, bottomPad),
        children: [
          // ── Profile card (tap to edit name) ──────────────────────────────
          Material(
            color: colors.surface,
            borderRadius: BorderRadius.circular(LunaTokens.radiusCard),
            child: InkWell(
              onTap: () => _showEditNameSheet(colors, profile?.name ?? ''),
              borderRadius: BorderRadius.circular(LunaTokens.radiusCard),
              child: Container(
                padding: EdgeInsets.all(LunaTokens.cardPadding(context)),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(LunaTokens.radiusCard),
                  border: Border.all(
                    color: colors.primary.withValues(alpha: 0.16),
                  ),
                ),
                child: Row(
                  children: [
                    Container(
                      width: 56,
                      height: 56,
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          colors: [colors.primary, colors.secondary],
                        ),
                        shape: BoxShape.circle,
                      ),
                      child: Center(
                        child: avatarInitial != null
                            ? Text(
                                avatarInitial,
                                style: LunaTypography.displaySerif(
                                  Colors.white,
                                  fontSize: 27,
                                  fontWeight: FontWeight.w700,
                                ),
                              )
                            : const Icon(
                                Icons.person_outline_rounded,
                                color: Colors.white,
                                size: 26,
                              ),
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            displayName,
                            style: LunaTypography.cardTitle(
                              colors.onSurface,
                              fontSize: 22,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '${isCycleUnknown ? (hasCycleAnchor ? 'Cycle: Calibrating' : 'Cycle: Not set') : 'Cycle: ${profile?.averageCycleLength ?? 28} days'} · '
                            '${isPeriodUnknown ? (hasCycleAnchor ? 'Period: Calibrating' : 'Period: Not set') : 'Period: ${profile?.averagePeriodLength ?? 5} days'}',
                            style: LunaTypography.body(
                              colors.onSurface.withValues(alpha: 0.62),
                              fontSize: 13,
                              height: 1.35,
                            ).copyWith(fontFeatures: LunaTypography.liningDigits),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      width: 34,
                      height: 34,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: colors.onSurface.withValues(alpha: 0.06),
                      ),
                      child: Icon(
                        Icons.edit_outlined,
                        color: colors.onSurface.withValues(alpha: 0.56),
                        size: 16,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 22),

          // ── Cycle section ─────────────────────────────────────────────────
          _SectionHeader(label: 'Cycle', colors: colors),
          _SettingsGroup(
            colors: colors,
            children: [
              _SettingsTile(
                icon: Icons.calendar_today_outlined,
                label: 'Update cycle length',
                colors: colors,
                grouped: true,
                onTap: () => _showCycleLengthSheet(
                  colors,
                  profile?.averageCycleLength ?? 28,
                ),
              ),
              _SettingsTile(
                icon: Icons.av_timer_outlined,
                label: 'Update period length',
                colors: colors,
                grouped: true,
                onTap: () => _showPeriodLengthSheet(
                  colors,
                  profile?.averagePeriodLength ?? 5,
                ),
              ),
              Builder(
                builder: (context) {
                  final pStart =
                      periodHistory.firstOrNull?.startDate ??
                      profile?.lastPeriodStart;
                  return _SettingsTile(
                    icon: Icons.water_drop_outlined,
                    label: pStart != null
                        ? 'Period start: ${pStart.day}/${pStart.month}/${pStart.year}'
                        : 'Period start date (Not set)',
                    colors: colors,
                    grouped: true,
                    onTap: () => _showLogPeriodDate(colors),
                  );
                },
              ),
            ],
          ),
          const SizedBox(height: 20),

          // ── Notifications section ─────────────────────────────────────────
          _SectionHeader(label: 'Notifications', colors: colors),
          _SettingsGroup(
            colors: colors,
            children: [
              _SettingsTile(
                icon: Icons.notifications_outlined,
                label: 'Notification preferences',
                colors: colors,
                grouped: true,
                onTap: () => _showNotificationSheet(colors),
              ),
            ],
          ),
          const SizedBox(height: 20),

          // -- Luna's Memory section -------------------------------------------
          _SectionHeader(label: 'What Luna Knows', colors: colors),
          _SettingsGroup(
            colors: colors,
            children: [
              _SettingsTile(
                icon: Icons.auto_awesome_outlined,
                label: "Luna's memories",
                sublabel: 'What she quietly holds for you',
                colors: colors,
                grouped: true,
                onTap: () {
                  Navigator.of(context).push(MaterialPageRoute(
                    builder: (_) => const LunaMemoriesScreen(),
                  ));
                },
              ),
            ],
          ),
          const SizedBox(height: 20),

          // -- Data & Privacy section -------------------------------------------
          _SectionHeader(label: 'Data & Privacy', colors: colors),
          _SettingsGroup(
            colors: colors,
            children: [
              ValueListenableBuilder<VaultSyncUiState>(
                valueListenable: GoogleVaultService.syncState,
                builder: (context, vaultState, _) {
                  final linked = StorageService.isGoogleVaultEnabled;
                  final email = linked
                      ? (vaultState.email ?? StorageService.googleVaultEmail)
                      : null;
                  return _SettingsTile(
                    icon: Icons.shield_outlined,
                    label: 'Data & Privacy',
                    sublabel: _isSyncing
                        ? 'Syncing Google Vault...'
                        : (linked
                            ? 'Google Vault · ${(email != null && email.isNotEmpty) ? email : 'Connected'}'
                            : 'Local storage, backup, and reset options'),
                    colors: colors,
                    grouped: true,
                    onTap: () {
                  showModalBottomSheet(
                    context: context,
                    isScrollControlled: true,
                    backgroundColor: Colors.transparent,
                    builder: (ctx) => _DataPrivacySheet(
                      colors: colors,
                      syncIdSubtitle: _formatSyncIdSubtitle(),
                      lastSyncSubtitle: _formatLastSyncSubtitle(),
                      onTapConnectGoogle: () {
                        Navigator.pop(ctx);
                        _connectGoogleVault(colors);
                      },
                      onTapSyncGoogleNow: () {
                        Navigator.pop(ctx);
                        _syncGoogleVaultNow(colors);
                      },
                      onTapAccountPortability: () {
                        Navigator.pop(ctx);
                        showAccountPortabilitySheet(
                          context,
                          colors: colors,
                          onResetToOnboarding: () {
                            if (mounted) context.go('/onboarding');
                          },
                          onStateChanged: () {
                            if (mounted) setState(() {});
                          },
                        );
                      },
                      onTapExportPortable: () {
                        Navigator.pop(ctx);
                        showExportPortableBackupSheet(context, colors: colors);
                      },
                      onTapImportPortable: () {
                        Navigator.pop(ctx);
                        showImportPortableBackupSheet(context, colors: colors);
                      },
                      onTapSyncId: () {
                        Navigator.pop(ctx);
                        _showCloudVaultDialog(colors);
                      },
                      onTapSyncNow: () {
                        Navigator.pop(ctx);
                        _triggerManualSync(colors);
                      },
                      onTapRestore: () {
                        Navigator.pop(ctx);
                        _showRestoreFromCloudDialog(colors);
                      },
                      onTapReset: () {
                        Navigator.pop(ctx);
                        showModalBottomSheet(
                          context: context,
                          isScrollControlled: true,
                          backgroundColor: Colors.transparent,
                          builder: (innerCtx) => _ResetDataSheet(
                            colors: colors,
                            onWipe: _performDeviceWipe,
                          ),
                        );
                      },
                    ),
                  );
                },
              );
                },
              ),
            ],
          ),
          const SizedBox(height: 20),

          // -- About section ---------------------------------------------------
          _SectionHeader(label: 'About', colors: colors),
          _SettingsGroup(
            colors: colors,
            children: [
              _SettingsTile(
                icon: Icons.favorite_outline,
                label: 'About Luna',
                sublabel: '${SettingsScreen._appVersion} · Philosophy & privacy',
                colors: colors,
                grouped: true,
                onTap: () => _showAboutLunaSheet(colors),
              ),
            ],
          ),
          const SizedBox(height: 28),

          // ── Secret version footer (tap 5× to open version manager) ────────
          GestureDetector(
            onTap: () => _onVersionTap(colors),
            behavior: HitTestBehavior.opaque,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Column(
                children: [
                  Text(
                    'Luna ${SettingsScreen._appVersion}',
                    style: LunaTypography.label(
                      colors.onSurface.withValues(alpha: 0.36),
                      fontSize: 11.5,
                      letterSpacing: 0.3,
                    ).copyWith(fontFeatures: LunaTypography.liningDigits),
                  ),
                  if (_versionTapCount > 0) ...[
                    const SizedBox(height: 6),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: List.generate(
                        5,
                        (i) => Container(
                          width: 4,
                          height: 4,
                          margin: const EdgeInsets.symmetric(horizontal: 2),
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: i < _versionTapCount
                                ? colors.primary.withValues(alpha: 0.65)
                                : colors.onSurface.withValues(alpha: 0.14),
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ── Notification bottom sheet (ConsumerStatefulWidget to manage prefs state & reschedule) ──────────
class _NotificationSheet extends ConsumerStatefulWidget {
  final PhaseColors colors;
  const _NotificationSheet({required this.colors});

  @override
  ConsumerState<_NotificationSheet> createState() => _NotificationSheetState();
}

class _NotificationSheetState extends ConsumerState<_NotificationSheet> {
  bool _dailyCheckin = true;
  bool _periodSoon = true;
  bool _phaseChange = true;
  bool _pms = true;
  bool _permissionWarning = false;
  TimeOfDay _dailyTime = const TimeOfDay(hour: 20, minute: 0); // 8:00 PM
  Future<void> _rescheduleQueue = Future.value();

  @override
  void initState() {
    super.initState();
    _loadPrefs();
  }

  Future<void> _loadPrefs() async {
    final dailyCheckin =
        await StorageService.getNotificationBool(kNotifDailyCheckin);
    final periodSoon =
        await StorageService.getNotificationBool(kNotifPeriodSoon);
    final phaseChange =
        await StorageService.getNotificationBool(kNotifPhaseChange);
    final pms = await StorageService.getNotificationBool(kNotifPms);
    final hour =
        await StorageService.getNotificationInt(kNotifDailyHour, defaultValue: 20);
    final minute =
        await StorageService.getNotificationInt(kNotifDailyMinute, defaultValue: 0);
    if (!mounted) return;
    setState(() {
      _dailyCheckin = dailyCheckin;
      _periodSoon = periodSoon;
      _phaseChange = phaseChange;
      _pms = pms;
      _dailyTime = TimeOfDay(hour: hour, minute: minute);
    });
  }

  Future<void> _setPref(String key, bool value) async {
    final container = ProviderScope.containerOf(context, listen: false);
    await StorageService.setNotificationBool(key, value);
    if (value) {
      final granted = await NotificationService.requestPermission();
      if (mounted) {
        setState(() => _permissionWarning = !granted);
      }
    }
    await _rescheduleNotifications(container);
    CloudGroundTruthService.syncIfConnected();
  }

  Future<void> _rescheduleNotifications(ProviderContainer container) {
    _rescheduleQueue = _rescheduleQueue.then((_) async {
      final cycleState = container.read(cycleStateProvider);
      if (cycleState != null) {
        await NotificationService.schedulePhaseNotifications(cycleState);
      }
    }).catchError((Object _) {});
    return _rescheduleQueue;
  }

  Future<void> _pickTime() async {
    final container = ProviderScope.containerOf(context, listen: false);
    final picked = await showTimePicker(
      context: context,
      initialTime: _dailyTime,
      builder: (ctx, child) => Theme(
        data: Theme.of(ctx).copyWith(
          colorScheme: ColorScheme.dark(
            primary: widget.colors.primary,
            surface: widget.colors.surface,
            onSurface: widget.colors.onSurface,
          ),
        ),
        child: child!,
      ),
    );
    if (picked != null) {
      if (mounted) {
        setState(() => _dailyTime = picked);
      }
      await StorageService.setNotificationInt(kNotifDailyHour, picked.hour);
      await StorageService.setNotificationInt(kNotifDailyMinute, picked.minute);
      await _rescheduleNotifications(container);
      CloudGroundTruthService.syncIfConnected();
    }
  }

  String _formatTime(TimeOfDay t) {
    final h = t.hourOfPeriod == 0 ? 12 : t.hourOfPeriod;
    final m = t.minute.toString().padLeft(2, '0');
    final period = t.period == DayPeriod.am ? 'AM' : 'PM';
    return '$h:$m $period';
  }

  @override
  Widget build(BuildContext context) {
    final colors = widget.colors;
    return _BottomSheetContainer(
      colors: colors,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _SheetTitle(label: 'Notifications', colors: colors),
          const SizedBox(height: 16),

          // Daily check-in with time picker
          _NotifRow(
            colors: colors,
            label: 'Daily check-in reminder',
            value: _dailyCheckin,
            onChanged: (v) {
              setState(() => _dailyCheckin = v);
              _setPref(kNotifDailyCheckin, v);
            },
            trailing: _dailyCheckin
                ? GestureDetector(
                    onTap: _pickTime,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 5),
                      decoration: BoxDecoration(
                        color: colors.primary.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        _formatTime(_dailyTime),
                        style: GoogleFonts.dmSans(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: colors.primary,
                        ),
                      ),
                    ),
                  )
                : null,
          ),

          _NotifRow(
            colors: colors,
            label: 'Period approaching (3 days)',
            value: _periodSoon,
            onChanged: (v) {
              setState(() => _periodSoon = v);
              _setPref(kNotifPeriodSoon, v);
            },
          ),

          _NotifRow(
            colors: colors,
            label: 'Phase change updates',
            value: _phaseChange,
            onChanged: (v) {
              setState(() => _phaseChange = v);
              _setPref(kNotifPhaseChange, v);
            },
          ),

          _NotifRow(
            colors: colors,
            label: 'PMS week heads-up',
            value: _pms,
            onChanged: (v) {
              setState(() => _pms = v);
              _setPref(kNotifPms, v);
            },
          ),

          const SizedBox(height: 12),
          if (_permissionWarning) ...[
            Container(
              width: double.infinity,
              margin: const EdgeInsets.only(bottom: 12),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: const Color(0xFFD94F6E).withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: const Color(0xFFD94F6E).withValues(alpha: 0.3),
                ),
              ),
              child: Text(
                'System notification permission appears disabled. Enable alerts in Android Settings so reminders can ring.',
                style: GoogleFonts.dmSans(
                  fontSize: 11.5,
                  color: colors.onSurface.withValues(alpha: 0.8),
                  height: 1.35,
                ),
              ),
            ),
          ],

          // Immediate test notification button
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: () async {
                final granted = await NotificationService.requestPermission();
                await NotificationService.showImmediateNotification(
                  title: 'Luna is active',
                  body:
                      'Your cycle notifications and daily reminders are working smoothly.',
                );
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      backgroundColor: colors.surface,
                      content: Text(
                        granted
                            ? 'Test notification sent to status bar'
                            : 'Notification sent (ensure notifications are enabled in Android settings)',
                        style: LunaTypography.body(colors.onSurface, fontSize: 13),
                      ),
                    ),
                  );
                }
              },
              icon: Icon(
                Icons.notifications_active_outlined,
                size: 18,
                color: colors.accent,
              ),
              label: Text(
                'Send Test Notification',
                style: LunaTypography.label(
                  colors.accent,
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
              style: OutlinedButton.styleFrom(
                side: BorderSide(color: colors.primary.withValues(alpha: 0.34)),
                backgroundColor: colors.primary.withValues(alpha: 0.1),
                padding: const EdgeInsets.symmetric(vertical: 14),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(LunaTokens.radiusButton),
                ),
              ),
            ),
          ),

          const SizedBox(height: 8),
        ],
      ),
    );
  }
}

class _EditNameSheet extends StatefulWidget {
  final PhaseColors colors;
  final String initialName;
  final Future<void> Function(String name) onSave;

  const _EditNameSheet({
    required this.colors,
    required this.initialName,
    required this.onSave,
  });

  @override
  State<_EditNameSheet> createState() => _EditNameSheetState();
}

class _EditNameSheetState extends State<_EditNameSheet> {
  late final TextEditingController _controller;
  String? _errorText;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialName);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = widget.colors;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: _BottomSheetContainer(
        colors: colors,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _SheetTitle(label: 'Edit Name', colors: colors),
            const SizedBox(height: 16),
            TextField(
              controller: _controller,
              autofocus: true,
              onChanged: (_) {
                if (_errorText != null) setState(() => _errorText = null);
              },
              style: GoogleFonts.dmSans(color: colors.onSurface, fontSize: 16),
              decoration: InputDecoration(
                hintText: 'Your name',
                errorText: _errorText,
                hintStyle: GoogleFonts.dmSans(
                  color: colors.onSurface.withValues(alpha: 0.35),
                ),
                filled: true,
                fillColor: colors.background,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide.none,
                ),
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 14,
                ),
              ),
            ),
            const SizedBox(height: 20),
            _SheetSaveButton(
              colors: colors,
              onTap: () async {
                final newName = _controller.text.trim();
                if (newName.isEmpty) {
                  setState(() => _errorText = 'Please enter your name');
                  return;
                }
                final navigator = Navigator.of(context);
                await widget.onSave(newName);
                if (mounted) navigator.pop();
              },
            ),
          ],
        ),
      ),
    );
  }
}

class _CloudVaultActionResult {
  final String syncId;
  final bool backupNow;
  const _CloudVaultActionResult(this.syncId, {required this.backupNow});
}

class _CloudVaultDialog extends StatefulWidget {
  final PhaseColors colors;
  final String initialId;

  const _CloudVaultDialog({required this.colors, required this.initialId});

  @override
  State<_CloudVaultDialog> createState() => _CloudVaultDialogState();
}

class _CloudVaultDialogState extends State<_CloudVaultDialog> {
  late final TextEditingController _controller;
  String? _errorText;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialId);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit(bool backupNow) {
    final newId = _controller.text.trim();
    if (newId.isEmpty) {
      setState(() => _errorText = 'Please enter your email or Sync ID');
      return;
    }
    Navigator.pop(context, _CloudVaultActionResult(newId, backupNow: backupNow));
  }

  @override
  Widget build(BuildContext context) {
    final colors = widget.colors;
    return AlertDialog(
      scrollable: true,
      backgroundColor: colors.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      title: Text(
        'Cloud Vault & Sync ID',
        style: GoogleFonts.cormorantGaramond(
          fontSize: 22,
          fontWeight: FontWeight.w700,
          color: colors.onSurface,
        ),
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Link your email or a private Sync ID so you never lose your history and can continue seamlessly on any phone.',
            style: GoogleFonts.dmSans(
              fontSize: 13,
              color: colors.onSurface.withValues(alpha: 0.7),
              height: 1.4,
            ),
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _controller,
            onChanged: (_) {
              if (_errorText != null) setState(() => _errorText = null);
            },
            style: GoogleFonts.dmSans(color: colors.onSurface),
            decoration: InputDecoration(
              hintText: 'e.g. name@email.com or my-luna-id',
              errorText: _errorText,
              hintStyle: GoogleFonts.dmSans(
                color: colors.onSurface.withValues(alpha: 0.35),
              ),
              filled: true,
              fillColor: colors.background,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
                borderSide: BorderSide.none,
              ),
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 16,
                vertical: 14,
              ),
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(
            'Cancel',
            style: GoogleFonts.dmSans(
              color: colors.onSurface.withValues(alpha: 0.5),
            ),
          ),
        ),
        TextButton(
          onPressed: () => _submit(false),
          child: Text(
            'Save ID',
            style: GoogleFonts.dmSans(
              color: colors.onSurface.withValues(alpha: 0.7),
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
        TextButton(
          onPressed: () => _submit(true),
          child: Text(
            'Save & Backup',
            style: GoogleFonts.dmSans(
              color: colors.accent,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    );
  }
}

class _RestoreCloudDialog extends StatefulWidget {
  final PhaseColors colors;
  final String initialId;

  const _RestoreCloudDialog({required this.colors, required this.initialId});

  @override
  State<_RestoreCloudDialog> createState() => _RestoreCloudDialogState();
}

class _RestoreCloudDialogState extends State<_RestoreCloudDialog> {
  late final TextEditingController _controller;
  String? _errorText;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialId);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = widget.colors;
    return AlertDialog(
      scrollable: true,
      backgroundColor: colors.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      title: Text(
        'Restore from Cloud Vault',
        style: GoogleFonts.cormorantGaramond(
          fontSize: 22,
          fontWeight: FontWeight.w700,
          color: colors.onSurface,
        ),
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Enter the email or Sync ID from your other phone to restore your cycle dates, logs, and companion memories.',
            style: LunaTypography.body(
              colors.onSurface.withValues(alpha: 0.72),
              fontSize: 13,
              height: 1.45,
            ),
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _controller,
            onChanged: (_) {
              if (_errorText != null) setState(() => _errorText = null);
            },
            style: GoogleFonts.dmSans(color: colors.onSurface),
            decoration: InputDecoration(
              hintText: 'Your email or Sync ID',
              errorText: _errorText,
              hintStyle: GoogleFonts.dmSans(
                color: colors.onSurface.withValues(alpha: 0.35),
              ),
              filled: true,
              fillColor: colors.background,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
                borderSide: BorderSide.none,
              ),
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 16,
                vertical: 14,
              ),
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(
            'Cancel',
            style: GoogleFonts.dmSans(
              color: colors.onSurface.withValues(alpha: 0.5),
            ),
          ),
        ),
        TextButton(
          onPressed: () {
            final syncKey = _controller.text.trim();
            if (syncKey.isEmpty) {
              setState(() => _errorText = 'Please enter your email or Sync ID');
              return;
            }
            Navigator.pop(context, syncKey);
          },
          child: Text(
            'Restore',
            style: GoogleFonts.dmSans(
              color: colors.accent,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ],
    );
  }
}

// ── Shared bottom-sheet container ─────────────────────────────────────────────
class _BottomSheetContainer extends StatelessWidget {
  final PhaseColors colors;
  final Widget child;
  const _BottomSheetContainer({required this.colors, required this.child});

  @override
  Widget build(BuildContext context) {
    final maxHeight = MediaQuery.sizeOf(context).height * 0.9;
    final bottomSafe = MediaQuery.paddingOf(context).bottom;
    final viewBottom = MediaQuery.viewInsetsOf(context).bottom;
    final gutter = LunaTokens.pageGutter(context);
    return Container(
      margin: EdgeInsets.fromLTRB(12, 0, 12, viewBottom > 0 ? 10 : 12),
      constraints: BoxConstraints(maxHeight: maxHeight),
      padding: EdgeInsets.fromLTRB(
        gutter,
        14,
        gutter,
        18 + (viewBottom > 0 ? 0 : bottomSafe),
      ),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(LunaTokens.radiusHero),
        border: Border.all(color: colors.primary.withValues(alpha: 0.18)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Center(
            child: Container(
              width: 38,
              height: 4,
              decoration: BoxDecoration(
                color: colors.onSurface.withValues(alpha: 0.2),
                borderRadius: BorderRadius.circular(LunaTokens.radiusPill),
              ),
            ),
          ),
          const SizedBox(height: 14),
          Flexible(child: SingleChildScrollView(child: child)),
        ],
      ),
    );
  }
}

// ── Sheet title ───────────────────────────────────────────────────────────────
class _SheetTitle extends StatelessWidget {
  final String label;
  final PhaseColors colors;
  const _SheetTitle({required this.label, required this.colors});

  @override
  Widget build(BuildContext context) {
    return Text(
      label,
      style: LunaTypography.cardTitle(colors.onSurface, fontSize: 23),
    );
  }
}

// ── Sheet save button ─────────────────────────────────────────────────────────
class _SheetSaveButton extends StatelessWidget {
  final PhaseColors colors;
  final VoidCallback onTap;
  const _SheetSaveButton({required this.colors, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: double.infinity,
      child: ElevatedButton(
        onPressed: onTap,
        style: ElevatedButton.styleFrom(
          backgroundColor: colors.primary,
          foregroundColor: Colors.white,
          elevation: 0,
          padding: const EdgeInsets.symmetric(vertical: 15),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(LunaTokens.radiusButton),
          ),
        ),
        child: Text(
          'Save',
          style: LunaTypography.body(
            Colors.white,
            fontSize: 15,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }
}

// ── +/- Number picker ─────────────────────────────────────────────────────────
class _NumberPicker extends StatelessWidget {
  final PhaseColors colors;
  final int value;
  final int min;
  final int max;
  final ValueChanged<int> onChanged;

  const _NumberPicker({
    required this.colors,
    required this.value,
    required this.min,
    required this.max,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        _PickerButton(
          colors: colors,
          icon: Icons.remove,
          enabled: value > min,
          onTap: () {
            if (value > min) onChanged(value - 1);
          },
        ),
        const SizedBox(width: 24),
        Column(
          children: [
            Text(
              '$value',
              style: LunaTypography.displaySerif(
                colors.onSurface,
                fontSize: 48,
                fontWeight: FontWeight.w700,
                height: 1.0,
              ).copyWith(fontFeatures: LunaTypography.liningDigits),
            ),
            Text(
              'days',
              style: LunaTypography.label(
                colors.onSurface.withValues(alpha: 0.54),
                fontSize: 13,
              ),
            ),
          ],
        ),
        const SizedBox(width: 24),
        _PickerButton(
          colors: colors,
          icon: Icons.add,
          enabled: value < max,
          onTap: () {
            if (value < max) onChanged(value + 1);
          },
        ),
      ],
    );
  }
}

class _PickerButton extends StatelessWidget {
  final PhaseColors colors;
  final IconData icon;
  final bool enabled;
  final VoidCallback onTap;

  const _PickerButton({
    required this.colors,
    required this.icon,
    required this.enabled,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: enabled
          ? colors.primary.withValues(alpha: 0.16)
          : colors.onSurface.withValues(alpha: 0.06),
      shape: const CircleBorder(),
      child: InkWell(
        onTap: enabled ? onTap : null,
        customBorder: const CircleBorder(),
        child: SizedBox(
          width: 48,
          height: 48,
          child: Icon(
            icon,
            color: enabled
                ? colors.accent
                : colors.onSurface.withValues(alpha: 0.25),
            size: 22,
          ),
        ),
      ),
    );
  }
}

// ── Notification toggle row ───────────────────────────────────────────────────
class _NotifRow extends StatelessWidget {
  final PhaseColors colors;
  final String label;
  final bool value;
  final ValueChanged<bool> onChanged;
  final Widget? trailing;

  const _NotifRow({
    required this.colors,
    required this.label,
    required this.value,
    required this.onChanged,
    this.trailing,
  });

  @override
  Widget build(BuildContext context) {
    final compactStack =
        trailing != null &&
        (LunaTokens.isCompactWidth(context) || LunaTokens.isLargeText(context));
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: LunaTypography.body(
                    colors.onSurface.withValues(alpha: 0.88),
                    fontSize: 14,
                    height: 1.35,
                  ),
                ),
                if (compactStack) ...[
                  const SizedBox(height: 6),
                  trailing!,
                ],
              ],
            ),
          ),
          if (!compactStack && trailing != null) ...[
            trailing!,
            const SizedBox(width: 10),
          ],
          Switch.adaptive(
            value: value,
            onChanged: onChanged,
            activeThumbColor: colors.primary,
            activeTrackColor: colors.primary.withValues(alpha: 0.35),
          ),
        ],
      ),
    );
  }
}

// ── Grouped Settings Container ────────────────────────────────────────────────
class _SettingsGroup extends StatelessWidget {
  final PhaseColors colors;
  final List<Widget> children;

  const _SettingsGroup({
    required this.colors,
    required this.children,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: LunaTokens.cardSurface(colors, radius: 18),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          for (int i = 0; i < children.length; i++) ...[
            children[i],
            if (i < children.length - 1)
              Divider(
                height: 1,
                indent: 50,
                endIndent: 16,
                color: colors.onSurface.withValues(alpha: 0.06),
              ),
          ],
        ],
      ),
    );
  }
}

// ── Section header ────────────────────────────────────────────────────────────
class _SectionHeader extends StatelessWidget {
  final String label;
  final PhaseColors colors;
  const _SectionHeader({required this.label, required this.colors});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8, left: 4),
      child: Text(
        label.toUpperCase(),
        style: LunaTypography.eyebrow(
          colors.onSurface.withValues(alpha: 0.52),
          fontSize: 10.5,
          letterSpacing: 1.2,
        ),
      ),
    );
  }
}

// ── Settings tile ─────────────────────────────────────────────────────────────
class _SettingsTile extends StatelessWidget {
  final IconData icon;
  final String label;
  final String? sublabel;
  final PhaseColors colors;
  final VoidCallback onTap;
  final bool isDestructive;
  final bool compact;
  final bool grouped;

  const _SettingsTile({
    required this.icon,
    required this.label,
    required this.colors,
    required this.onTap,
    this.sublabel,
    this.isDestructive = false,
    this.compact = false,
    this.grouped = false,
  });

  @override
  Widget build(BuildContext context) {
    const dangerColor = Color(0xFFE07D7D);
    final iconColor = isDestructive
        ? dangerColor
        : colors.accent.withValues(alpha: 0.9);
    final labelColor = isDestructive
        ? dangerColor
        : colors.onSurface.withValues(alpha: 0.92);

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: grouped ? null : BorderRadius.circular(14),
        child: Container(
          margin: grouped ? null : EdgeInsets.only(bottom: compact ? 6 : 8),
          padding: EdgeInsets.symmetric(
            horizontal: compact ? 13 : 16,
            vertical: compact ? 11 : 14,
          ),
          decoration: grouped
              ? null
              : BoxDecoration(
                  color: isDestructive
                      ? dangerColor.withValues(alpha: 0.04)
                      : colors.background.withValues(alpha: 0.35),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: isDestructive
                        ? dangerColor.withValues(alpha: 0.16)
                        : colors.onSurface.withValues(alpha: 0.08),
                    width: 0.8,
                  ),
                ),
          child: Row(
            children: [
              Icon(icon, color: iconColor, size: compact ? 18 : 19),
              SizedBox(width: compact ? 12 : 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      label,
                      maxLines: compact ? 2 : null,
                      overflow: compact ? TextOverflow.ellipsis : null,
                      style: LunaTypography.body(
                        labelColor,
                        fontSize: compact ? 13.5 : 14.5,
                        fontWeight: FontWeight.w500,
                        height: 1.3,
                      ).copyWith(fontFeatures: LunaTypography.liningDigits),
                    ),
                    if (sublabel != null) ...[
                      SizedBox(height: compact ? 2 : 3),
                      Text(
                        sublabel!,
                        maxLines: compact ? 2 : null,
                        overflow: compact ? TextOverflow.ellipsis : null,
                        style: LunaTypography.body(
                          isDestructive
                              ? dangerColor.withValues(alpha: 0.72)
                              : colors.onSurface.withValues(alpha: 0.56),
                          fontSize: compact ? 11.5 : 12.5,
                          height: 1.32,
                        ).copyWith(fontFeatures: LunaTypography.liningDigits),
                      ),
                    ],
                  ],
                ),
              ),
              SizedBox(width: compact ? 6 : 8),
              Icon(
                Icons.chevron_right_rounded,
                color: isDestructive
                    ? dangerColor.withValues(alpha: 0.45)
                    : colors.onSurface.withValues(alpha: 0.34),
                size: compact ? 18 : 19,
              ),
            ],
          ),
        ),
      ),
    );
  }
}


// ── Reset Data Sheet ─────────────────────────────────────────────────────────
class _ResetDataSheet extends StatelessWidget {
  final PhaseColors colors;
  final Future<void> Function({required bool wipeCloud}) onWipe;

  const _ResetDataSheet({required this.colors, required this.onWipe});

  @override
  Widget build(BuildContext context) {
    const dangerColor = Color(0xFFE57373);
    
    return _BottomSheetContainer(
      colors: colors,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Reset Luna',
            style: GoogleFonts.cormorantGaramond(
              fontSize: 26,
              fontWeight: FontWeight.w700,
              color: dangerColor,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'This action is irreversible. Choose how thoroughly you want to erase your footprint.',
            style: GoogleFonts.dmSans(
              fontSize: 14,
              color: colors.onSurface.withValues(alpha: 0.7),
              height: 1.5,
            ),
          ),
          const SizedBox(height: 24),
          
          _ResetOptionTile(
            colors: colors,
            icon: Icons.phone_android_rounded,
            title: 'Wipe Device Only',
            subtitle:
                'Removes all local profiles. Unsynced changes will be lost.',
            isDestructive: false,
            onTap: () {
              Navigator.of(context).pop();
              onWipe(wipeCloud: false);
            },
          ),
          const SizedBox(height: 12),
          
          _ResetOptionTile(
            colors: colors,
            icon: Icons.delete_forever_rounded,
            title: 'Wipe Everything (Device + Cloud)',
            subtitle:
                'Removes all local profiles and the active connected backup.',
            isDestructive: true,
            onTap: () {
              Navigator.of(context).pop();
              onWipe(wipeCloud: true);
            },
          ),
          const SizedBox(height: 12),
        ],
      ),
    );
  }
}

class _ResetOptionTile extends StatelessWidget {
  final PhaseColors colors;
  final IconData icon;
  final String title;
  final String subtitle;
  final bool isDestructive;
  final VoidCallback onTap;

  const _ResetOptionTile({
    required this.colors,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.isDestructive,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    const dangerColor = Color(0xFFE57373);
    
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        decoration: BoxDecoration(
          color: isDestructive 
              ? dangerColor.withValues(alpha: 0.03)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: isDestructive 
                ? dangerColor.withValues(alpha: 0.1)
                : colors.onSurface.withValues(alpha: 0.08),
            width: 0.5,
          ),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Icon(
                icon, 
                color: isDestructive ? dangerColor : colors.onSurface.withValues(alpha: 0.8), 
                size: 18
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: GoogleFonts.dmSans(
                      fontSize: 14,
                      fontWeight: FontWeight.w500,
                      color: isDestructive ? dangerColor : colors.onSurface,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: GoogleFonts.dmSans(
                      fontSize: 12,
                      color: colors.onSurface.withValues(alpha: 0.4),
                      height: 1.3,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}


// ── Data & Privacy Sheet ─────────────────────────────────────────────────────
class _DataPrivacySheet extends StatelessWidget {
  final PhaseColors colors;
  final String? syncIdSubtitle;
  final String? lastSyncSubtitle;
  final VoidCallback onTapConnectGoogle;
  final VoidCallback onTapSyncGoogleNow;
  final VoidCallback onTapAccountPortability;
  final VoidCallback onTapExportPortable;
  final VoidCallback onTapImportPortable;
  final VoidCallback onTapSyncId;
  final VoidCallback onTapSyncNow;
  final VoidCallback onTapRestore;
  final VoidCallback onTapReset;

  const _DataPrivacySheet({
    required this.colors,
    this.syncIdSubtitle,
    this.lastSyncSubtitle,
    required this.onTapConnectGoogle,
    required this.onTapSyncGoogleNow,
    required this.onTapAccountPortability,
    required this.onTapExportPortable,
    required this.onTapImportPortable,
    required this.onTapSyncId,
    required this.onTapSyncNow,
    required this.onTapRestore,
    required this.onTapReset,
  });

  String _statusLabel(VaultSyncUiState st) {
    switch (st.status) {
      case VaultSyncStatus.savedLocally:
        return 'Saved on phone';
      case VaultSyncStatus.waitingToSync:
        return 'Waiting to sync';
      case VaultSyncStatus.syncing:
        return 'Backing up...';
      case VaultSyncStatus.backedUp:
        return 'Backed up';
      case VaultSyncStatus.needsAttention:
        return 'Needs attention';
      case VaultSyncStatus.restoreAvailable:
        return 'Restore available';
    }
  }

  @override
  Widget build(BuildContext context) {
    return _BottomSheetContainer(
      colors: colors,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _SheetTitle(label: 'Data & Privacy', colors: colors),
          const SizedBox(height: 10),
          ValueListenableBuilder<VaultSyncUiState>(
            valueListenable: GoogleVaultService.syncState,
            builder: (context, vaultState, _) {
              final isGoogleLinked = StorageService.isGoogleVaultEnabled;
              final isSyncingNow = vaultState.status == VaultSyncStatus.syncing;
              final badgeColor = switch (vaultState.status) {
                VaultSyncStatus.backedUp => const Color(0xFF4CAF88),
                VaultSyncStatus.needsAttention => const Color(0xFFD94F6E),
                VaultSyncStatus.waitingToSync ||
                VaultSyncStatus.syncing => colors.accent,
                _ => colors.onSurface.withValues(alpha: 0.65),
              };
              final showDetailHint = (vaultState.detailMessage?.isNotEmpty ?? false) &&
                  (vaultState.status == VaultSyncStatus.needsAttention ||
                      vaultState.status == VaultSyncStatus.waitingToSync);
              return Container(
                width: double.infinity,
                padding: const EdgeInsets.all(11),
                decoration: BoxDecoration(
                  color: colors.background.withValues(alpha: 0.55),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                    color: isGoogleLinked
                        ? colors.primary.withValues(alpha: 0.4)
                        : colors.onSurface.withValues(alpha: 0.1),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: double.infinity,
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        alignment: WrapAlignment.spaceBetween,
                        children: [
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                isGoogleLinked
                                    ? Icons.cloud_done_outlined
                                    : Icons.cloud_queue_outlined,
                                size: 16,
                                color: colors.accent,
                              ),
                              const SizedBox(width: 6),
                              Flexible(
                                child: Text(
                                  isGoogleLinked
                                      ? ((vaultState.email?.isNotEmpty == true
                                              ? vaultState.email
                                              : StorageService.googleVaultEmail) ??
                                          'Google Cloud Vault')
                                      : 'Google Cloud Vault',
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: LunaTypography.label(
                                    colors.onSurface,
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: badgeColor.withValues(alpha: 0.15),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (isSyncingNow) ...[
                                  SizedBox(
                                    width: 10,
                                    height: 10,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 1.6,
                                      color: badgeColor,
                                    ),
                                  ),
                                  const SizedBox(width: 4),
                                ],
                                Text(
                                  _statusLabel(vaultState),
                                  style: LunaTypography.label(
                                    badgeColor,
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (showDetailHint) ...[
                      const SizedBox(height: 5),
                      Text(
                        vaultState.detailMessage!,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.dmSans(
                          fontSize: 11.5,
                          color: colors.onSurface.withValues(alpha: 0.6),
                        ),
                      ),
                    ],
                    const SizedBox(height: 8),
                    if (!isGoogleLinked)
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton(
                          onPressed: isSyncingNow ? null : onTapConnectGoogle,
                          style: FilledButton.styleFrom(
                            backgroundColor: colors.primary,
                            foregroundColor: Colors.white,
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(vertical: 9),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                          child: Text(
                            'Connect Google Account',
                            style: GoogleFonts.dmSans(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      )
                    else
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          FilledButton.tonal(
                            onPressed: isSyncingNow ? null : onTapSyncGoogleNow,
                            style: FilledButton.styleFrom(
                              backgroundColor:
                                  colors.primary.withValues(alpha: 0.2),
                              foregroundColor: colors.accent,
                              visualDensity: VisualDensity.compact,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                            ),
                            child: Text(
                              'Back Up Now',
                              style: LunaTypography.label(
                                colors.accent,
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          OutlinedButton(
                            onPressed: onTapAccountPortability,
                            style: OutlinedButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                              side: BorderSide(
                                color: colors.onSurface.withValues(alpha: 0.16),
                              ),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                            ),
                            child: Text(
                              'Account & Portability',
                              style: LunaTypography.label(
                                colors.onSurface.withValues(alpha: 0.86),
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                    if (!isGoogleLinked) ...[
                      const SizedBox(height: 8),
                      SizedBox(
                        width: double.infinity,
                        child: _MiniVaultChip(
                          colors: colors,
                          icon: Icons.manage_accounts_outlined,
                          label: 'Portability',
                          onTap: onTapAccountPortability,
                        ),
                      ),
                    ],
                  ],
                ),
              );
            },
          ),
          const SizedBox(height: 16),
          Text(
            'MANUAL BACKUP & LEGACY SYNC',
            style: GoogleFonts.dmSans(
              fontSize: 10.5,
              fontWeight: FontWeight.w700,
              letterSpacing: 1.0,
              color: colors.onSurface.withValues(alpha: 0.42),
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: _MiniVaultChip(
                  colors: colors,
                  icon: Icons.lock_outline_rounded,
                  label: 'Export .luna',
                  onTap: onTapExportPortable,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _MiniVaultChip(
                  colors: colors,
                  icon: Icons.file_open_outlined,
                  label: 'Import .luna',
                  onTap: onTapImportPortable,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          _SettingsTile(
            icon: Icons.cloud_outlined,
            label: 'Cloud Vault Sync ID',
            sublabel: syncIdSubtitle,
            colors: colors,
            compact: true,
            onTap: onTapSyncId,
          ),
          _SettingsTile(
            icon: Icons.sync_rounded,
            label: 'Sync Legacy Vault Now',
            sublabel: lastSyncSubtitle,
            colors: colors,
            compact: true,
            onTap: onTapSyncNow,
          ),
          _SettingsTile(
            icon: Icons.cloud_download_outlined,
            label: 'Restore from Legacy Sync ID',
            sublabel: 'Restore with a legacy Sync ID',
            colors: colors,
            compact: true,
            onTap: onTapRestore,
          ),
          const SizedBox(height: 12),
          Divider(color: colors.onSurface.withValues(alpha: 0.08), height: 1),
          const SizedBox(height: 12),
          Text(
            'RESET & REMOVAL',
            style: GoogleFonts.dmSans(
              fontSize: 10.5,
              fontWeight: FontWeight.w700,
              letterSpacing: 1.0,
              color: const Color(0xFFD94F6E).withValues(alpha: 0.78),
            ),
          ),
          const SizedBox(height: 6),
          _SettingsTile(
            icon: Icons.delete_sweep_outlined,
            label: 'Reset all data',
            sublabel: 'Wipe phone copy and start fresh',
            colors: colors,
            compact: true,
            isDestructive: true,
            onTap: onTapReset,
          ),
        ],
      ),
    );
  }
}

class _MiniVaultChip extends StatelessWidget {
  final PhaseColors colors;
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  const _MiniVaultChip({
    required this.colors,
    required this.icon,
    required this.label,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: colors.surface.withValues(alpha: 0.85),
      borderRadius: BorderRadius.circular(11),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(11),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(11),
            border: Border.all(
              color: colors.onSurface.withValues(alpha: 0.12),
            ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 14, color: colors.accent),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: LunaTypography.label(
                    colors.onSurface.withValues(alpha: 0.86),
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
