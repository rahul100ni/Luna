import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../core/constants/phase_constants.dart';
import '../../core/providers/cycle_provider.dart';
import '../../core/services/cloud_ground_truth_service.dart';
import '../../core/services/google_auth_bridge.dart';
import '../../core/services/google_vault_service.dart';
import '../../core/services/notification_service.dart';
import '../../core/services/portable_backup_service.dart';
import '../../core/services/storage_service.dart';
import '../../core/services/vault_merge_planner.dart';
import '../../core/theme/luna_tokens.dart';

/// Test hooks for platform file-picker and OS share channels.
class VaultFileActions {
  @visibleForTesting
  static Future<String?> Function()? pickBackupJsonOverride;

  @visibleForTesting
  static Future<void> Function(File exportedFile)? shareBackupFileOverride;

  @visibleForTesting
  static bool Function()? shareCancelledOverrideForTest;

  @visibleForTesting
  static Directory? exportDirOverride;

  static bool _portableFlowBusy = false;

  @visibleForTesting
  static void resetForTest() {
    pickBackupJsonOverride = null;
    shareBackupFileOverride = null;
    shareCancelledOverrideForTest = null;
    exportDirOverride = null;
    _portableFlowBusy = false;
  }

  static Future<String?> pickEncryptedBackupContent() async {
    if (pickBackupJsonOverride != null) {
      return pickBackupJsonOverride!();
    }
    final picked = await FilePicker.pickFile(
      dialogTitle: 'Select your .luna backup file',
      type: FileType.any,
    );
    if (picked == null) return null;
    final bytes = await picked.readAsBytes();
    return utf8.decode(bytes);
  }

  /// Writes the encrypted `.luna` file and triggers the OS share sheet.
  /// Returns `true` when shared/completed and `false` if the user dismissed share.
  static Future<bool> exportAndShareFile(
    String encryptedJson,
    String suggestedFileName,
  ) async {
    final dir = exportDirOverride ?? await getTemporaryDirectory();
    final file = File('${dir.path}/$suggestedFileName');
    await file.writeAsString(encryptedJson, flush: true);
    if (shareBackupFileOverride != null) {
      await shareBackupFileOverride!(file);
      return !(shareCancelledOverrideForTest?.call() ?? false);
    }
    final result = await SharePlus.instance.share(
      ShareParams(
        files: [XFile(file.path)],
        subject: 'Luna Encrypted Backup',
        text: 'Encrypted Luna cycle history backup (.luna)',
      ),
    );
    return result.status != ShareResultStatus.dismissed;
  }
}

/// Refreshes all Riverpod providers and notification schedules from active storage.
Future<void> refreshLunaProvidersFromStorage(ProviderContainer container) async {
  container.invalidate(profileProvider);
  await container.read(periodHistoryProvider.notifier).refresh();
  await container.read(logEntriesProvider.notifier).refresh();
  container.invalidate(isCycleLengthUnknownProvider);
  container.invalidate(isPeriodLengthUnknownProvider);
  container.invalidate(cycleStateProvider);
  container.invalidate(todayLogProvider);
  container.invalidate(cycleGapAnalysisProvider);
  container.invalidate(patternProfileProvider);
  StorageService.chatSessionVersion.value++;

  final cs = container.read(cycleStateProvider);
  try {
    if (cs != null && cs.isAnchored) {
      await NotificationService.schedulePhaseNotifications(cs);
    } else {
      await NotificationService.cancelAll();
    }
  } catch (_) {}
}

String _formatSyncTimestamp(DateTime? dt) {
  if (dt == null) return 'just now';
  return DateFormat('MMM d, h:mm a').format(dt.toLocal());
}

// ── Shared Clean Dark-Glass Sheet Primitives ──────────────────────────────────

class _VaultSheetFrame extends StatelessWidget {
  final PhaseColors colors;
  final String title;
  final String? subtitle;
  final Widget child;
  final Widget? footer;

  const _VaultSheetFrame({
    required this.colors,
    required this.title,
    this.subtitle,
    required this.child,
    this.footer,
  });

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    final bottomSafe = MediaQuery.paddingOf(context).bottom;
    final gutter = LunaTokens.pageGutter(context);
    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.9,
      ),
      padding: EdgeInsets.fromLTRB(
        gutter,
        14,
        gutter,
        20 + (bottomInset > 0 ? bottomInset : bottomSafe),
      ),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: const BorderRadius.vertical(
          top: Radius.circular(LunaTokens.radiusHero),
        ),
        border: Border.all(color: colors.primary.withValues(alpha: 0.22)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Center(
            child: Container(
              width: 38,
              height: 4,
              decoration: BoxDecoration(
                color: colors.onSurface.withValues(alpha: 0.22),
                borderRadius: BorderRadius.circular(LunaTokens.radiusPill),
              ),
            ),
          ),
          const SizedBox(height: 16),
          Text(
            title,
            style: LunaTypography.cardTitle(colors.onSurface, fontSize: 23),
          ),
          if (subtitle != null) ...[
            const SizedBox(height: 4),
            Text(
              subtitle!,
              style: LunaTypography.body(
                colors.onSurface.withValues(alpha: 0.66),
                fontSize: 13,
                height: 1.45,
              ),
            ),
          ],
          const SizedBox(height: 16),
          Flexible(
            child: SingleChildScrollView(child: child),
          ),
          if (footer != null) ...[
            const SizedBox(height: 14),
            footer!,
          ],
        ],
      ),
    );
  }
}

class _VaultOptionTile extends StatelessWidget {
  final PhaseColors colors;
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback? onTap;
  final bool highlight;
  final bool destructive;
  final Widget? trailing;

  const _VaultOptionTile({
    required this.colors,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.highlight = false,
    this.destructive = false,
    this.trailing,
  });

  @override
  Widget build(BuildContext context) {
    final tint = destructive
        ? const Color(0xFFE07D7D)
        : (highlight ? colors.accent : colors.primary);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: highlight
            ? colors.primary.withValues(alpha: 0.14)
            : colors.background.withValues(alpha: 0.48),
        borderRadius: BorderRadius.circular(LunaTokens.radiusInset),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(LunaTokens.radiusInset),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(LunaTokens.radiusInset),
              border: Border.all(
                color: highlight
                    ? colors.primary.withValues(alpha: 0.42)
                    : colors.onSurface.withValues(alpha: 0.08),
              ),
            ),
            child: Row(
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: tint.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(11),
                  ),
                  child: Icon(icon, size: 18, color: tint),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: LunaTypography.body(
                          destructive
                              ? const Color(0xFFE07D7D)
                              : colors.onSurface,
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          height: 1.3,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        style: LunaTypography.body(
                          colors.onSurface.withValues(alpha: 0.6),
                          fontSize: 12,
                          height: 1.38,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 6),
                trailing ??
                    Icon(
                      Icons.chevron_right_rounded,
                      size: 18,
                      color: colors.onSurface.withValues(alpha: 0.36),
                    ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PrimaryPillButton extends StatelessWidget {
  final PhaseColors colors;
  final String label;
  final bool loading;
  final VoidCallback? onPressed;

  const _PrimaryPillButton({
    required this.colors,
    required this.label,
    required this.onPressed,
    this.loading = false,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: double.infinity,
      child: FilledButton(
        onPressed: loading ? null : onPressed,
        style: FilledButton.styleFrom(
          backgroundColor: colors.primary,
          foregroundColor: Colors.white,
          padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 16),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
        ),
        child: loading
            ? const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: Colors.white,
                ),
              )
            : Text(
                label,
                style: GoogleFonts.dmSans(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                ),
              ),
      ),
    );
  }
}

class _BackupPreviewCard extends StatelessWidget {
  final PhaseColors colors;
  final String title;
  final String? email;
  final int cycles;
  final int logs;
  final int memories;
  final DateTime? updatedAt;

  const _BackupPreviewCard({
    required this.colors,
    required this.title,
    this.email,
    required this.cycles,
    required this.logs,
    required this.memories,
    this.updatedAt,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colors.background.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: colors.primary.withValues(alpha: 0.3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.verified_user_outlined, size: 18, color: colors.accent),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  title,
                  style: GoogleFonts.dmSans(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: colors.onSurface,
                  ),
                ),
              ),
            ],
          ),
          if (email != null && email!.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              email!,
              style: GoogleFonts.dmSans(
                fontSize: 12.5,
                color: colors.onSurface.withValues(alpha: 0.62),
              ),
            ),
          ],
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              _CountChip(colors: colors, label: '$cycles cycles'),
              _CountChip(colors: colors, label: '$logs daily logs'),
              _CountChip(colors: colors, label: '$memories memories'),
            ],
          ),
          if (updatedAt != null) ...[
            const SizedBox(height: 10),
            Text(
              'Last backed up ${_formatSyncTimestamp(updatedAt)}',
              style: GoogleFonts.dmSans(
                fontSize: 12,
                color: colors.onSurface.withValues(alpha: 0.5),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _CountChip extends StatelessWidget {
  final PhaseColors colors;
  final String label;

  const _CountChip({required this.colors, required this.label});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: colors.primary.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(LunaTokens.radiusPill),
      ),
      child: Text(
        label,
        style: LunaTypography.label(
          colors.accent,
          fontSize: 11.5,
          fontWeight: FontWeight.w600,
        ).copyWith(fontFeatures: LunaTypography.liningDigits),
      ),
    );
  }
}

// ── 1. Splash / Reinstall Restore History Sheet ──────────────────────────────

Future<bool> showRestoreHistorySheet(
  BuildContext context, {
  required PhaseColors colors,
  required VoidCallback onRestoredToHome,
}) async {
  final result = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) => _RestoreHistorySheet(
      colors: colors,
      onRestoredToHome: onRestoredToHome,
    ),
  );
  return result ?? false;
}

enum _RestoreMode { chooser, googlePreview, portablePreview, legacySyncId }

class _RestoreHistorySheet extends StatefulWidget {
  final PhaseColors colors;
  final VoidCallback onRestoredToHome;

  const _RestoreHistorySheet({
    required this.colors,
    required this.onRestoredToHome,
  });

  @override
  State<_RestoreHistorySheet> createState() => _RestoreHistorySheetState();
}

class _RestoreHistorySheetState extends State<_RestoreHistorySheet> {
  _RestoreMode _mode = _RestoreMode.chooser;
  bool _busy = false;
  String? _statusMessage;

  VaultAuthSession? _googleSession;
  RemoteVaultPreview? _googlePreview;
  PortableBackupPreview? _portablePreview;
  final _syncIdCtrl = TextEditingController();

  @override
  void dispose() {
    _syncIdCtrl.dispose();
    super.dispose();
  }

  Future<void> _startGoogleRestore() async {
    setState(() {
      _busy = true;
      _statusMessage = null;
    });
    try {
      final signIn = await GoogleAuthBridge.signInInteractive();
      if (!mounted) return;
      if (signIn.wasCancelled) return;
      if (!signIn.isSuccess || signIn.session == null) {
        setState(() {
          _statusMessage =
              signIn.errorMessage ?? 'Could not sign in with Google right now.';
        });
        return;
      }

      final session = signIn.session!;
      final preview = await GoogleVaultService.inspectRemoteVault(session);
      if (!mounted) return;

      if (preview.errorMessage != null) {
        setState(() => _statusMessage = preview.errorMessage);
        return;
      }

      if (!preview.hasData || preview.snapshot == null) {
        setState(() {
          _statusMessage =
              'No Google Vault backup found for ${session.email ?? 'this Google account'}. If Google backup was never enabled on your previous phone, try a .luna backup file or your legacy Sync ID below.';
        });
        return;
      }

      setState(() {
        _googleSession = session;
        _googlePreview = preview;
        _mode = _RestoreMode.googlePreview;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _statusMessage = 'Could not sign in with Google right now ($e).';
      });
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _confirmGoogleRestore() async {
    final session = _googleSession;
    final preview = _googlePreview;
    if (session == null || preview == null) return;

    setState(() {
      _busy = true;
      _statusMessage = null;
    });

    try {
      final container = ProviderScope.containerOf(context, listen: false);
      final targetScope = StorageService.uidScope(session.uid);
      if (StorageService.activeScope != targetScope) {
        await StorageService.switchAccountScope(
          targetScope,
          uid: session.uid,
          email: session.email,
          displayName: preview.profileName ?? session.displayName,
        );
      }

      final res = await GoogleVaultService.restoreFromRemotePreview(
        session: session,
        preview: preview,
      );
      if (!mounted) return;
      if (!res.success) {
        setState(() => _statusMessage = res.message);
        return;
      }

      await refreshLunaProvidersFromStorage(container);
      if (!mounted) return;
      Navigator.of(context).pop(true);
      widget.onRestoredToHome();
    } catch (e) {
      if (!mounted) return;
      setState(() => _statusMessage = 'Restore paused safely ($e).');
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _startPortableRestore() async {
    setState(() {
      _busy = true;
      _statusMessage = null;
    });
    String? raw;
    try {
      raw = await VaultFileActions.pickEncryptedBackupContent();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _statusMessage = 'Could not read that backup file ($e).';
      });
      return;
    }
    if (!mounted) return;
    if (raw == null || raw.trim().isEmpty) {
      setState(() => _busy = false);
      return;
    }

    final password = await _askPasswordDialog(
      context,
      colors: widget.colors,
      title: 'Unlock backup file',
      subtitle: 'Enter the password you used when exporting this .luna file.',
      confirmLabel: 'Unlock',
    );
    if (!mounted) return;
    if (password == null) {
      setState(() => _busy = false);
      return;
    }

    try {
      final preview = await PortableBackupService.inspectEncryptedJson(
        rawJson: raw,
        password: password,
      );
      if (!mounted) return;
      setState(() {
        _busy = false;
        _portablePreview = preview;
        _mode = _RestoreMode.portablePreview;
      });
    } on PortableBackupException catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _statusMessage = e.message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _statusMessage = 'Could not unlock backup ($e).';
      });
    }
  }

  Future<void> _confirmPortableRestore() async {
    final preview = _portablePreview;
    if (preview == null) return;
    setState(() {
      _busy = true;
      _statusMessage = null;
    });
    final container = ProviderScope.containerOf(context, listen: false);
    try {
      await VaultMergePlanner.commitSnapshotToActiveContainer(
        preview.snapshot,
        markDirty: false,
        createRecoveryPoint: true,
      );
      await refreshLunaProvidersFromStorage(container);
      if (!mounted) return;
      Navigator.of(context).pop(true);
      widget.onRestoredToHome();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _statusMessage = 'Restore paused safely ($e).';
      });
    }
  }

  Future<void> _submitLegacyRestore() async {
    final syncId = _syncIdCtrl.text.trim();
    if (syncId.isEmpty) {
      setState(() => _statusMessage = 'Please enter your Cloud Sync ID.');
      return;
    }
    setState(() {
      _busy = true;
      _statusMessage = null;
    });
    final container = ProviderScope.containerOf(context, listen: false);
    final res = await CloudGroundTruthService.restoreFromCloud(syncId);
    if (!mounted) return;
    if (!res.success) {
      setState(() {
        _busy = false;
        _statusMessage = res.message;
      });
      return;
    }
    await refreshLunaProvidersFromStorage(container);
    if (!mounted) return;
    Navigator.of(context).pop(true);
    widget.onRestoredToHome();
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.colors;
    return _VaultSheetFrame(
      colors: c,
      title: switch (_mode) {
        _RestoreMode.chooser => 'Restore your history',
        _RestoreMode.googlePreview => 'Backup ready to restore',
        _RestoreMode.portablePreview => 'Encrypted backup unlocked',
        _RestoreMode.legacySyncId => 'Legacy Sync ID restore',
      },
      subtitle: switch (_mode) {
        _RestoreMode.chooser =>
          'Bring back your cycles, logs, memories, and preferences without starting over.',
        _RestoreMode.googlePreview =>
          'Everything below will be restored right where you left off.',
        _RestoreMode.portablePreview =>
          'Review your backup summary before restoring it to this phone.',
        _RestoreMode.legacySyncId =>
          'Enter the Sync ID from your previous phone to restore your existing Cloud Vault.',
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_statusMessage != null) ...[
            Container(
              width: double.infinity,
              margin: const EdgeInsets.only(bottom: 14),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: c.primary.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: c.primary.withValues(alpha: 0.28)),
              ),
              child: Text(
                _statusMessage!,
                style: GoogleFonts.dmSans(
                  fontSize: 12.5,
                  color: c.onSurface.withValues(alpha: 0.85),
                  height: 1.4,
                ),
              ),
            ),
          ],
          if (_mode == _RestoreMode.chooser) ...[
            _VaultOptionTile(
              colors: c,
              icon: Icons.cloud_done_outlined,
              title: 'Continue with Google',
              subtitle: 'Find and restore your private Google Vault backup',
              highlight: true,
              trailing: _busy
                  ? SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: c.accent,
                      ),
                    )
                  : null,
              onTap: _busy ? null : _startGoogleRestore,
            ),
            _VaultOptionTile(
              colors: c,
              icon: Icons.lock_open_outlined,
              title: 'Import .luna backup file',
              subtitle: 'Restore an encrypted portable backup from storage',
              onTap: _busy ? null : _startPortableRestore,
            ),
            _VaultOptionTile(
              colors: c,
              icon: Icons.key_outlined,
              title: 'Use a legacy Sync ID',
              subtitle: 'Recover using your existing email or Sync ID key',
              onTap: _busy
                  ? null
                  : () => setState(() {
                        _statusMessage = null;
                        _mode = _RestoreMode.legacySyncId;
                      }),
            ),
          ] else if (_mode == _RestoreMode.googlePreview &&
              _googlePreview != null) ...[
            _BackupPreviewCard(
              colors: c,
              title: _googlePreview!.profileName ?? 'Your Luna History',
              email: _googleSession?.email,
              cycles: _googlePreview!.cycleCount,
              logs: _googlePreview!.logCount,
              memories: _googlePreview!.memoryCount,
              updatedAt: _googlePreview!.updatedAt,
            ),
            const SizedBox(height: 16),
            _PrimaryPillButton(
              colors: c,
              label: 'Restore & Open Luna',
              loading: _busy,
              onPressed: _confirmGoogleRestore,
            ),
            const SizedBox(height: 8),
            Center(
              child: TextButton(
                onPressed: _busy
                    ? null
                    : () => setState(() => _mode = _RestoreMode.chooser),
                child: Text(
                  'Choose a different restore method',
                  style: GoogleFonts.dmSans(
                    fontSize: 12.5,
                    color: c.onSurface.withValues(alpha: 0.55),
                  ),
                ),
              ),
            ),
          ] else if (_mode == _RestoreMode.portablePreview &&
              _portablePreview != null) ...[
            _BackupPreviewCard(
              colors: c,
              title: _portablePreview!.profileName,
              cycles: _portablePreview!.periodCount,
              logs: _portablePreview!.logCount,
              memories: _portablePreview!.memoryCount,
              updatedAt: _portablePreview!.exportedAt,
            ),
            const SizedBox(height: 16),
            _PrimaryPillButton(
              colors: c,
              label: 'Restore & Open Luna',
              loading: _busy,
              onPressed: _confirmPortableRestore,
            ),
            const SizedBox(height: 8),
            Center(
              child: TextButton(
                onPressed: _busy
                    ? null
                    : () => setState(() => _mode = _RestoreMode.chooser),
                child: Text(
                  'Back',
                  style: GoogleFonts.dmSans(
                    fontSize: 12.5,
                    color: c.onSurface.withValues(alpha: 0.55),
                  ),
                ),
              ),
            ),
          ] else if (_mode == _RestoreMode.legacySyncId) ...[
            TextField(
              controller: _syncIdCtrl,
              style: GoogleFonts.dmSans(color: c.onSurface, fontSize: 14),
              decoration: InputDecoration(
                hintText: 'Sync ID or email key',
                hintStyle: GoogleFonts.dmSans(
                  color: c.onSurface.withValues(alpha: 0.35),
                ),
                filled: true,
                fillColor: c.background.withValues(alpha: 0.65),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide(
                    color: c.primary.withValues(alpha: 0.25),
                  ),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide(
                    color: c.onSurface.withValues(alpha: 0.12),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 14),
            _PrimaryPillButton(
              colors: c,
              label: 'Find & Restore Backup',
              loading: _busy,
              onPressed: _submitLegacyRestore,
            ),
            const SizedBox(height: 6),
            Center(
              child: TextButton(
                onPressed: _busy
                    ? null
                    : () => setState(() {
                          _statusMessage = null;
                          _mode = _RestoreMode.chooser;
                        }),
                child: Text(
                  'Back',
                  style: GoogleFonts.dmSans(
                    fontSize: 12.5,
                    color: c.onSurface.withValues(alpha: 0.55),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

// ── 2. Google Vault Reconciliation Sheet ─────────────────────────────────────

Future<SyncResult?> showVaultReconciliationSheet(
  BuildContext context, {
  required PhaseColors colors,
  required VaultAuthSession session,
  required VaultMergePlan plan,
}) {
  return showModalBottomSheet<SyncResult>(
    context: context,
    isScrollControlled: true,
    isDismissible: false,
    backgroundColor: Colors.transparent,
    builder: (ctx) => _VaultReconciliationSheet(
      colors: colors,
      session: session,
      plan: plan,
    ),
  );
}

class _VaultReconciliationSheet extends StatefulWidget {
  final PhaseColors colors;
  final VaultAuthSession session;
  final VaultMergePlan plan;

  const _VaultReconciliationSheet({
    required this.colors,
    required this.session,
    required this.plan,
  });

  @override
  State<_VaultReconciliationSheet> createState() =>
      _VaultReconciliationSheetState();
}

class _VaultReconciliationSheetState extends State<_VaultReconciliationSheet> {
  late VaultMergePlan _plan = widget.plan;
  TransferMode _strategy = TransferMode.mergeWithDestination;
  bool _reviewingConflicts = false;
  bool _busy = false;
  String? _error;
  final Map<String, VaultConflictChoice> _choices = {};

  bool get _allConflictsChosen =>
      _plan.conflicts.every((c) => _choices.containsKey(c.id));

  Future<void> _apply() async {
    if (_strategy == TransferMode.mergeWithDestination &&
        _plan.hasConflicts &&
        !_reviewingConflicts) {
      setState(() => _reviewingConflicts = true);
      return;
    }
    if (_strategy == TransferMode.mergeWithDestination &&
        _plan.hasConflicts &&
        !_allConflictsChosen) {
      setState(
        () => _error = 'Please choose an option for each highlighted item.',
      );
      return;
    }

    setState(() {
      _busy = true;
      _error = null;
    });

    final container = ProviderScope.containerOf(context, listen: false);
    try {
      final res = await GoogleVaultService.commitReconciliation(
        session: widget.session,
        plan: _plan,
        mode: _strategy,
        conflictChoices: _choices,
      );
      await refreshLunaProvidersFromStorage(container);
      if (!mounted) return;
      if (res.conflictsDetected > 0 &&
          GoogleVaultService.pendingConflictPlan != null) {
        setState(() {
          _plan = GoogleVaultService.pendingConflictPlan!;
          _choices.clear();
          _reviewingConflicts =
              _strategy == TransferMode.mergeWithDestination && _plan.hasConflicts;
          _busy = false;
          _error = res.message;
        });
        return;
      }
      Navigator.of(context).pop(res);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = 'Could not finish reconciling ($e).';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.colors;
    final p = _plan;

    return _VaultSheetFrame(
      colors: c,
      title: _reviewingConflicts
          ? 'Resolve differences'
          : 'Google Vault already has history',
      subtitle: _reviewingConflicts
          ? 'Everything else combines automatically. Choose what to keep for these items:'
          : 'This phone (${p.local.periods.length} cycles, ${p.local.logs.length} logs) and your Google Vault (${p.incoming.periods.length} cycles, ${p.incoming.logs.length} logs) both have history.',
      footer: _PrimaryPillButton(
        colors: c,
        label: _reviewingConflicts
            ? 'Save & Sync'
            : (p.hasConflicts &&
                    _strategy == TransferMode.mergeWithDestination
                ? 'Review ${p.conflicts.length} difference(s)'
                : 'Continue'),
        loading: _busy,
        onPressed: _apply,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_error != null) ...[
            Text(
              _error!,
              style: GoogleFonts.dmSans(
                fontSize: 12.5,
                color: const Color(0xFFD94F6E),
              ),
            ),
            const SizedBox(height: 10),
          ],
          if (!_reviewingConflicts) ...[
            _StrategyChoiceCard(
              colors: c,
              selected: _strategy == TransferMode.mergeWithDestination,
              badge: 'Recommended',
              title: 'Merge safely',
              subtitle: p.hasConflicts
                  ? 'Combines both histories (+${p.autoMergedCycles} cycles, +${p.autoMergedLogs} logs) and lets you pick ${p.conflicts.length} conflicting item(s).'
                  : 'Combines both histories cleanly without losing records (+${p.autoMergedCycles} cycles, +${p.autoMergedLogs} logs).',
              onTap: () =>
                  setState(() => _strategy = TransferMode.mergeWithDestination),
            ),
            _StrategyChoiceCard(
              colors: c,
              selected: _strategy == TransferMode.replaceDestinationWithSource,
              title: 'Keep this phone\'s copy',
              subtitle:
                  'Saves a recovery point locally and updates your Google Vault to match this phone.',
              onTap: () => setState(
                () => _strategy = TransferMode.replaceDestinationWithSource,
              ),
            ),
            _StrategyChoiceCard(
              colors: c,
              selected: _strategy == TransferMode.useIncomingVault,
              title: 'Use Google Vault copy',
              subtitle:
                  'Saves a local recovery point first, then restores your Google Vault history.',
              onTap: () =>
                  setState(() => _strategy = TransferMode.useIncomingVault),
            ),
          ] else ...[
            for (final conflict in p.conflicts)
              _ConflictResolutionCard(
                colors: c,
                conflict: conflict,
                selected: _choices[conflict.id],
                onChanged: (choice) => setState(() {
                  _error = null;
                  _choices[conflict.id] = choice;
                }),
              ),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: _busy
                    ? null
                    : () => setState(() => _reviewingConflicts = false),
                child: Text(
                  '← Back to options',
                  style: GoogleFonts.dmSans(
                    fontSize: 12.5,
                    color: c.onSurface.withValues(alpha: 0.55),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _StrategyChoiceCard extends StatelessWidget {
  final PhaseColors colors;
  final bool selected;
  final String title;
  final String subtitle;
  final String? badge;
  final VoidCallback onTap;

  const _StrategyChoiceCard({
    required this.colors,
    required this.selected,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.badge,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: selected
            ? colors.primary.withValues(alpha: 0.14)
            : colors.background.withValues(alpha: 0.48),
        borderRadius: BorderRadius.circular(LunaTokens.radiusInset),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(LunaTokens.radiusInset),
          child: Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(LunaTokens.radiusInset),
              border: Border.all(
                color: selected
                    ? colors.primary.withValues(alpha: 0.58)
                    : colors.onSurface.withValues(alpha: 0.08),
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  selected
                      ? Icons.radio_button_checked_rounded
                      : Icons.radio_button_off_rounded,
                  size: 20,
                  color: selected
                      ? colors.accent
                      : colors.onSurface.withValues(alpha: 0.4),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            title,
                            style: LunaTypography.body(
                              colors.onSurface,
                              fontSize: 14,
                              fontWeight: FontWeight.w700,
                              height: 1.25,
                            ),
                          ),
                          if (badge != null)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: colors.primary.withValues(alpha: 0.22),
                                borderRadius:
                                    BorderRadius.circular(LunaTokens.radiusPill),
                              ),
                              child: Text(
                                badge!,
                                style: LunaTypography.eyebrow(
                                  colors.accent,
                                  fontSize: 10,
                                ),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        subtitle,
                        style: LunaTypography.body(
                          colors.onSurface.withValues(alpha: 0.65),
                          fontSize: 12.5,
                          height: 1.4,
                        ).copyWith(fontFeatures: LunaTypography.liningDigits),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ConflictResolutionCard extends StatelessWidget {
  final PhaseColors colors;
  final VaultConflict conflict;
  final VaultConflictChoice? selected;
  final ValueChanged<VaultConflictChoice> onChanged;

  const _ConflictResolutionCard({
    required this.colors,
    required this.conflict,
    required this.selected,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colors.background.withValues(alpha: 0.52),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: colors.onSurface.withValues(alpha: 0.1)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            conflict.title,
            style: GoogleFonts.dmSans(
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
              color: colors.onSurface,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            conflict.description,
            style: GoogleFonts.dmSans(
              fontSize: 12,
              color: colors.onSurface.withValues(alpha: 0.58),
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _ChoicePill(
                colors: colors,
                label: 'Phone: ${conflict.localLabel}',
                selected: selected == VaultConflictChoice.keepLocal,
                onTap: () => onChanged(VaultConflictChoice.keepLocal),
              ),
              _ChoicePill(
                colors: colors,
                label: 'Vault: ${conflict.incomingLabel}',
                selected: selected == VaultConflictChoice.useIncoming,
                onTap: () => onChanged(VaultConflictChoice.useIncoming),
              ),
              if (conflict.supportsCombine)
                _ChoicePill(
                  colors: colors,
                  label: 'Keep both',
                  selected: selected == VaultConflictChoice.mergeCombine,
                  onTap: () => onChanged(VaultConflictChoice.mergeCombine),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _ChoicePill extends StatelessWidget {
  final PhaseColors colors;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _ChoicePill({
    required this.colors,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
        decoration: BoxDecoration(
          color: selected
              ? colors.primary.withValues(alpha: 0.25)
              : colors.surface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: selected
                ? colors.accent
                : colors.onSurface.withValues(alpha: 0.14),
          ),
        ),
        child: Text(
          label,
          style: GoogleFonts.dmSans(
            fontSize: 12,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            color: selected
                ? colors.accent
                : colors.onSurface.withValues(alpha: 0.8),
          ),
        ),
      ),
    );
  }
}

// ── 3. Password-Encrypted Portable .luna Export / Import ─────────────────────

Future<void> showExportPortableBackupSheet(
  BuildContext context, {
  required PhaseColors colors,
}) async {
  if (VaultFileActions._portableFlowBusy) return;
  VaultFileActions._portableFlowBusy = true;
  final messenger = ScaffoldMessenger.of(context);
  try {
    final password = await _askPasswordDialog(
      context,
      colors: colors,
      title: 'Export encrypted .luna backup',
      subtitle:
          'Choose a password to encrypt your cycles, logs, memories, and preferences. API keys and logins are never exported.',
      confirmLabel: 'Create & Share File',
      requireConfirmation: true,
    );
    if (!context.mounted || password == null) return;

    final encrypted = await PortableBackupService.exportEncryptedJson(
      password: password,
    );
    final stamp = DateFormat('yyyyMMdd_HHmm').format(DateTime.now());
    final shared = await VaultFileActions.exportAndShareFile(
      encrypted,
      'luna_backup_$stamp.luna',
    );
    if (!context.mounted) return;
    messenger.showSnackBar(
      SnackBar(
        backgroundColor: colors.surface,
        content: Text(
          shared
              ? 'Encrypted .luna backup ready.'
              : 'Share cancelled. Backup file was not sent.',
          style: LunaTypography.body(colors.onSurface, fontSize: 13.5),
        ),
      ),
    );
  } catch (e) {
    if (!context.mounted) return;
    messenger.showSnackBar(
      SnackBar(
        backgroundColor: colors.surface,
        content: Text(
          'Could not export backup ($e).',
          style: LunaTypography.body(const Color(0xFFE07D7D), fontSize: 13.5),
        ),
      ),
    );
  } finally {
    VaultFileActions._portableFlowBusy = false;
  }
}

Future<void> showImportPortableBackupSheet(
  BuildContext context, {
  required PhaseColors colors,
}) async {
  if (VaultFileActions._portableFlowBusy) return;
  VaultFileActions._portableFlowBusy = true;
  final messenger = ScaffoldMessenger.of(context);
  final container = ProviderScope.containerOf(context, listen: false);
  try {
    String? raw;
    try {
      raw = await VaultFileActions.pickEncryptedBackupContent();
    } catch (e) {
      if (!context.mounted) return;
      messenger.showSnackBar(
        SnackBar(
          backgroundColor: colors.surface,
          content: Text(
            'Could not open file ($e).',
            style: LunaTypography.body(const Color(0xFFE07D7D), fontSize: 13.5),
          ),
        ),
      );
      return;
    }
    if (!context.mounted || raw == null || raw.trim().isEmpty) return;

    final password = await _askPasswordDialog(
      context,
      colors: colors,
      title: 'Unlock .luna backup',
      subtitle: 'Enter the password used to protect this backup file.',
      confirmLabel: 'Preview Backup',
    );
    if (!context.mounted || password == null) return;

    late final PortableBackupPreview preview;
    try {
      preview = await PortableBackupService.inspectEncryptedJson(
        rawJson: raw,
        password: password,
      );
    } on PortableBackupException catch (e) {
      if (!context.mounted) return;
      messenger.showSnackBar(
        SnackBar(
          backgroundColor: colors.surface,
          content: Text(
            e.message,
            style: LunaTypography.body(const Color(0xFFE07D7D), fontSize: 13.5),
          ),
        ),
      );
      return;
    }

    if (!context.mounted) return;
    final generation = StorageService.storageGeneration;
    final currentLocal = await VaultSnapshotData.captureLocal();
    if (!context.mounted) return;

    final mode = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => _VaultSheetFrame(
        colors: colors,
        title: 'Import .luna backup',
        subtitle: 'A safety recovery checkpoint is written before applying.',
        child: Column(
          children: [
            _BackupPreviewCard(
              colors: colors,
              title: preview.profileName,
              cycles: preview.periodCount,
              logs: preview.logCount,
              memories: preview.memoryCount,
              updatedAt: preview.exportedAt,
            ),
            const SizedBox(height: 16),
            if (currentLocal != null && currentLocal.hasSubstantiveData)
              _VaultOptionTile(
                colors: colors,
                icon: Icons.merge_rounded,
                title: 'Merge safely with this phone (Recommended)',
                subtitle:
                    'Keeps existing history and fills in missing cycles, logs, and memories.',
                highlight: true,
                onTap: () => Navigator.pop(ctx, 'merge'),
              ),
            _VaultOptionTile(
              colors: colors,
              icon: Icons.restore_page_outlined,
              title: currentLocal != null && currentLocal.hasSubstantiveData
                  ? 'Replace phone copy with backup'
                  : 'Restore to this phone',
              subtitle: 'Uses this backup\'s timeline, preferences, and memories.',
              onTap: () => Navigator.pop(ctx, 'replace'),
            ),
          ],
        ),
      ),
    );
    if (!context.mounted || mode == null) return;

    if (generation != StorageService.storageGeneration) return;
    try {
    VaultSnapshotData target = preview.snapshot;
    if (mode == 'merge' && currentLocal != null) {
      final plan = VaultMergePlanner.plan(
        local: currentLocal,
        incoming: preview.snapshot,
      );
      if (plan.hasConflicts) {
        if (!context.mounted) return;
        final pickedChoices = await showModalBottomSheet<Map<String, VaultConflictChoice>>(
          context: context,
          isScrollControlled: true,
          backgroundColor: Colors.transparent,
          builder: (ctx) => _InlineConflictPickerSheet(colors: colors, plan: plan),
        );
        if (pickedChoices == null) return;
        target = plan.buildResolvedSnapshot(
          pickedChoices,
          requireExplicitResolution: true,
        );
      } else {
        target = plan.buildResolvedSnapshot(const {});
      }
    }

    await VaultMergePlanner.commitSnapshotToActiveContainer(
      target,
      expectedGeneration:generation,
      expectedRevision:currentLocal?.revision,
      requireCheckpoint:true,
      markDirty: StorageService.hasExplicitCloudOptIn(),
      createRecoveryPoint: true,
    );
    } on StateError catch(e){
      if(context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text(e.message)));
      return;
    }
    await refreshLunaProvidersFromStorage(container);
    await CloudGroundTruthService.syncIfConnected();
    if (!context.mounted) return;
    messenger.showSnackBar(
      SnackBar(
        backgroundColor: colors.surface,
        content: Text(
          'Backup imported safely.',
          style: GoogleFonts.dmSans(color: colors.onSurface),
        ),
      ),
    );
  } finally {
    VaultFileActions._portableFlowBusy = false;
  }
}

class _InlineConflictPickerSheet extends StatefulWidget {
  final PhaseColors colors;
  final VaultMergePlan plan;

  const _InlineConflictPickerSheet({required this.colors, required this.plan});

  @override
  State<_InlineConflictPickerSheet> createState() =>
      _InlineConflictPickerSheetState();
}

class _InlineConflictPickerSheetState
    extends State<_InlineConflictPickerSheet> {
  final Map<String, VaultConflictChoice> _choices = {};

  @override
  Widget build(BuildContext context) {
    final allPicked = widget.plan.conflicts.every(
      (c) => _choices.containsKey(c.id),
    );
    return _VaultSheetFrame(
      colors: widget.colors,
      title: 'Resolve backup differences',
      subtitle: 'Pick which value to keep before importing.',
      footer: _PrimaryPillButton(
        colors: widget.colors,
        label: 'Apply Selected Choices',
        onPressed: allPicked
            ? () => Navigator.of(context).pop(_choices)
            : null,
      ),
      child: Column(
        children: [
          for (final c in widget.plan.conflicts)
            _ConflictResolutionCard(
              colors: widget.colors,
              conflict: c,
              selected: _choices[c.id],
              onChanged: (choice) => setState(() => _choices[c.id] = choice),
            ),
        ],
      ),
    );
  }
}

Future<String?> _askPasswordDialog(
  BuildContext context, {
  required PhaseColors colors,
  required String title,
  required String subtitle,
  required String confirmLabel,
  bool requireConfirmation = false,
}) {
  return showDialog<String>(
    context: context,
    barrierColor: Colors.black.withValues(alpha: 0.7),
    builder: (ctx) => _PasswordPromptDialog(
      colors: colors,
      title: title,
      subtitle: subtitle,
      confirmLabel: confirmLabel,
      requireConfirmation: requireConfirmation,
    ),
  );
}

class _PasswordPromptDialog extends StatefulWidget {
  final PhaseColors colors;
  final String title;
  final String subtitle;
  final String confirmLabel;
  final bool requireConfirmation;

  const _PasswordPromptDialog({
    required this.colors,
    required this.title,
    required this.subtitle,
    required this.confirmLabel,
    required this.requireConfirmation,
  });

  @override
  State<_PasswordPromptDialog> createState() => _PasswordPromptDialogState();
}

class _PasswordPromptDialogState extends State<_PasswordPromptDialog> {
  final _p1 = TextEditingController();
  final _p2 = TextEditingController();
  bool _obscure = true;
  bool _submitting = false;

  @override
  void initState() {
    super.initState();
    _p1.addListener(_onInputChanged);
    _p2.addListener(_onInputChanged);
  }

  void _onInputChanged() {
    if (mounted) setState(() {});
  }

  bool get _hasMinLength => _p1.text.length >= 4;
  bool get _matchesConfirmation =>
      !widget.requireConfirmation || _p1.text == _p2.text;
  bool get _canSubmit => _hasMinLength && _matchesConfirmation && !_submitting;

  void _submit() {
    if (!_canSubmit) return;
    _submitting = true;
    Navigator.pop(context, _p1.text);
  }

  @override
  void dispose() {
    _p1.removeListener(_onInputChanged);
    _p2.removeListener(_onInputChanged);
    _p1.dispose();
    _p2.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.colors;
    String? liveValidationMessage;
    Color liveValidationColor = c.onSurface.withValues(alpha: 0.62);
    if (_p1.text.isNotEmpty && !_hasMinLength) {
      liveValidationMessage = 'Use at least 4 characters.';
      liveValidationColor = const Color(0xFFE56B85);
    } else if (widget.requireConfirmation &&
        _p2.text.isNotEmpty &&
        !_matchesConfirmation) {
      liveValidationMessage = 'Passwords do not match.';
      liveValidationColor = const Color(0xFFE56B85);
    } else if (widget.requireConfirmation &&
        _hasMinLength &&
        _matchesConfirmation) {
      liveValidationMessage = 'Passwords match · ready to encrypt.';
      liveValidationColor = const Color(0xFF4CAF87);
    }

    return Dialog(
      backgroundColor: c.surface,
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 400),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(22, 20, 22, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                widget.title,
                style: GoogleFonts.cormorantGaramond(
                  fontSize: 21,
                  fontWeight: FontWeight.w700,
                  color: c.onSurface,
                ),
              ),
              const SizedBox(height: 10),
              Text(
                widget.subtitle,
                style: GoogleFonts.dmSans(
                  fontSize: 12.5,
                  color: c.onSurface.withValues(alpha: 0.68),
                  height: 1.4,
                ),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: _p1,
                obscureText: _obscure,
                textInputAction: widget.requireConfirmation
                    ? TextInputAction.next
                    : TextInputAction.done,
                onSubmitted: (_) {
                  if (!widget.requireConfirmation && _canSubmit) _submit();
                },
                style: GoogleFonts.dmSans(color: c.onSurface),
                decoration: InputDecoration(
                  labelText: 'Password',
                  labelStyle: GoogleFonts.dmSans(
                    color: c.onSurface.withValues(alpha: 0.68),
                    fontSize: 13,
                  ),
                  filled: true,
                  fillColor: c.background.withValues(alpha: 0.45),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: BorderSide(
                      color: c.onSurface.withValues(alpha: 0.14),
                    ),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: BorderSide(
                      color: c.onSurface.withValues(alpha: 0.14),
                    ),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: BorderSide(color: c.primary, width: 1.5),
                  ),
                  suffixIcon: IconButton(
                    tooltip: _obscure ? 'Show password' : 'Hide password',
                    icon: Icon(
                      _obscure
                          ? Icons.visibility_off_outlined
                          : Icons.visibility_outlined,
                      size: 18,
                      color: c.onSurface.withValues(alpha: 0.58),
                    ),
                    onPressed: () => setState(() => _obscure = !_obscure),
                  ),
                ),
              ),
              const SizedBox(height: 6),
              Text(
                'At least 4 characters',
                style: GoogleFonts.dmSans(
                  fontSize: 11.5,
                  color: c.onSurface.withValues(alpha: 0.56),
                  height: 1.3,
                ),
              ),
              if (widget.requireConfirmation) ...[
                const SizedBox(height: 12),
                TextField(
                  controller: _p2,
                  obscureText: _obscure,
                  textInputAction: TextInputAction.done,
                  onSubmitted: (_) => _submit(),
                  style: GoogleFonts.dmSans(color: c.onSurface),
                  decoration: InputDecoration(
                    labelText: 'Confirm password',
                    labelStyle: GoogleFonts.dmSans(
                      color: c.onSurface.withValues(alpha: 0.68),
                      fontSize: 13,
                    ),
                    filled: true,
                    fillColor: c.background.withValues(alpha: 0.45),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide(
                        color: c.onSurface.withValues(alpha: 0.14),
                      ),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide(
                        color: c.onSurface.withValues(alpha: 0.14),
                      ),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide(color: c.primary, width: 1.5),
                    ),
                  ),
                ),
              ],
              if (liveValidationMessage != null) ...[
                const SizedBox(height: 10),
                Text(
                  liveValidationMessage,
                  style: GoogleFonts.dmSans(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    color: liveValidationColor,
                  ),
                ),
              ],
              const SizedBox(height: 16),
              Align(
                alignment: Alignment.centerRight,
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  alignment: WrapAlignment.end,
                  children: [
                    TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: Text(
                        'Cancel',
                        style: GoogleFonts.dmSans(
                          color: c.onSurface.withValues(alpha: 0.68),
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    FilledButton(
                      style: FilledButton.styleFrom(
                        backgroundColor: c.primary,
                        foregroundColor: Colors.white,
                        disabledBackgroundColor:
                            c.onSurface.withValues(alpha: 0.12),
                        disabledForegroundColor:
                            c.onSurface.withValues(alpha: 0.36),
                        padding: const EdgeInsets.symmetric(
                            horizontal: 16, vertical: 11),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      onPressed: _canSubmit ? _submit : null,
                      child: Text(
                        widget.confirmLabel,
                        style: LunaTypography.label(
                          _canSubmit
                              ? Colors.white
                              : c.onSurface.withValues(alpha: 0.36),
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ── 4. Account & Portability Sheet (Progressive Disclosure) ──────────────────

Future<void> showAccountPortabilitySheet(
  BuildContext context, {
  required PhaseColors colors,
  required VoidCallback onResetToOnboarding,
  required VoidCallback onStateChanged,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) => _AccountPortabilitySheet(
      colors: colors,
      onResetToOnboarding: onResetToOnboarding,
      onStateChanged: onStateChanged,
    ),
  );
}

class _AccountPortabilitySheet extends StatefulWidget {
  final PhaseColors colors;
  final VoidCallback onResetToOnboarding;
  final VoidCallback onStateChanged;

  const _AccountPortabilitySheet({
    required this.colors,
    required this.onResetToOnboarding,
    required this.onStateChanged,
  });

  @override
  State<_AccountPortabilitySheet> createState() =>
      _AccountPortabilitySheetState();
}

class _AccountPortabilitySheetState extends State<_AccountPortabilitySheet> {
  bool _busy = false;

  void _showMessage(
    ScaffoldMessengerState? messenger,
    String text, {
    bool error = false,
  }) {
    messenger?.showSnackBar(
      SnackBar(
        backgroundColor: widget.colors.surface,
        content: Text(
          text,
          style: LunaTypography.body(
            error ? const Color(0xFFE07D7D) : widget.colors.onSurface,
            fontSize: 13.5,
          ),
        ),
      ),
    );
  }

  void _toast(String text, {bool error = false}) {
    if (!mounted) return;
    _showMessage(ScaffoldMessenger.maybeOf(context), text, error: error);
  }

  Future<void> _switchToContainer(AccountContainerInfo containerInfo) async {
    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.maybeOf(context);
    final providerContainer = ProviderScope.containerOf(context, listen: false);
    await GoogleVaultService.switchAccountScope(
      targetScope: containerInfo.scope,
      uid: containerInfo.uid,
      email: containerInfo.email,
      displayName: containerInfo.displayName,
    );
    await refreshLunaProvidersFromStorage(providerContainer);
    widget.onStateChanged();
    if (!mounted) return;
    setState(() => _busy = false);
    Navigator.of(context).pop();
    _showMessage(
      messenger,
      containerInfo.isGuest
          ? 'Switched to local guest space cleanly.'
          : 'Switched to ${containerInfo.email ?? containerInfo.displayName ?? 'account'} cleanly.',
    );
  }

  Future<void> _connectAnotherGoogleAccount() async {
    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.maybeOf(context);
    final router = GoRouter.maybeOf(context);
    final providerContainer = ProviderScope.containerOf(context, listen: false);
    try {
      final signIn = await GoogleAuthBridge.signInInteractive(
        promptAccountPicker: true,
      );
      if (!mounted) return;
      if (signIn.wasCancelled) return;
      if (!signIn.isSuccess || signIn.session == null) {
        _showMessage(
          messenger,
          signIn.errorMessage ?? 'Could not sign in with Google.',
          error: true,
        );
        return;
      }
      final session = signIn.session!;
      final prep = await GoogleVaultService.connectAndPrepare(session);
      if (!mounted) return;

      var feedback = prep.message;
      if (prep.disposition == GoogleConnectDisposition.restoreAvailable &&
          prep.remotePreview != null) {
        final restoreRes = await GoogleVaultService.restoreFromRemotePreview(
          session: session,
          preview: prep.remotePreview!,
        );
        feedback = restoreRes.message;
      } else if (prep.disposition ==
              GoogleConnectDisposition.reconciliationRequired &&
          prep.mergePlan != null) {
        final recRes = await showVaultReconciliationSheet(
          context,
          colors: widget.colors,
          session: session,
          plan: prep.mergePlan!,
        );
        if (recRes != null) {
          feedback = recRes.message;
        }
      }
      await refreshLunaProvidersFromStorage(providerContainer);
      widget.onStateChanged();
      if (!mounted) return;
      Navigator.of(context).pop();
      _showMessage(messenger, feedback);
      if (StorageService.getProfile() == null) {
        router?.go('/onboarding');
      }
    } catch (e) {
      if (mounted) {
        _showMessage(messenger, 'Could not connect Google account ($e).', error: true);
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _transferOrMerge({required bool samePersonMerge}) async {
    final currentSession = await GoogleAuthBridge.sessionForActiveVaultAsync();
    if (!mounted) return;
    if (currentSession == null) {
      _toast('Sign in to your current Google Vault first.', error: true);
      return;
    }

    if (samePersonMerge) {
      final confirmed = await _confirmCheckboxDialog(
        context,
        colors: widget.colors,
        title: 'Combine two Google accounts?',
        body:
            'Only merge if both Google accounts belong to the same person. Your primary account remains intact.',
        checkboxText: 'Both Google accounts belong to me.',
        actionLabel: 'Continue',
      );
      if (!confirmed || !mounted) return;
    }

    setState(() => _busy = true);
    try {
      final providerContainer = ProviderScope.containerOf(context, listen: false);
      final destSignIn = await GoogleAuthBridge.signInInteractive(
        promptAccountPicker: true,
      );
      if (!mounted) return;
      if (destSignIn.wasCancelled) {
        return;
      }
      if (!destSignIn.isSuccess || destSignIn.session == null) {
        _toast(
          destSignIn.errorMessage ?? 'Could not authenticate destination account.',
          error: true,
        );
        return;
      }

      final secondSession = destSignIn.session!;
      var res = samePersonMerge
          ? await GoogleVaultService.mergeSamePersonAccounts(
              primarySession: currentSession,
              secondarySession: secondSession,
              samePersonConfirmed: true,
            )
          : await GoogleVaultService.transferAccountData(
              sourceSession: currentSession,
              destinationSession: secondSession,
            );

      if (res.conflictResolutionRequired && res.plan != null && mounted) {
        final choices =
            await showModalBottomSheet<Map<String, VaultConflictChoice>>(
          context: context,
          isScrollControlled: true,
          backgroundColor: Colors.transparent,
          builder: (ctx) =>
              _InlineConflictPickerSheet(colors: widget.colors, plan: res.plan!),
        );
        if (choices != null) {
          res = samePersonMerge
              ? await GoogleVaultService.mergeSamePersonAccounts(
                  primarySession: currentSession,
                  secondarySession: secondSession,
                  samePersonConfirmed: true,
                  conflictChoices: choices,
                )
              : await GoogleVaultService.transferAccountData(
                  sourceSession: currentSession,
                  destinationSession: secondSession,
                  conflictChoices: choices,
                );
        }
      }

      await refreshLunaProvidersFromStorage(providerContainer);
      widget.onStateChanged();
      if (!mounted) return;
      _toast(res.message, error: !res.success);
    } catch (e) {
      if (mounted) {
        _toast('Could not update account right now ($e).', error: true);
      }
    } finally {
      if (mounted && _busy) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _disconnectKeepLocal() async {
    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.maybeOf(context);
    await GoogleVaultService.disconnectKeepLocal();
    try {
      await GoogleAuthBridge.signOutAuth().timeout(const Duration(seconds: 2));
    } catch (_) {}
    widget.onStateChanged();
    if (!mounted) return;
    setState(() => _busy = false);
    Navigator.of(context).pop();
    _showMessage(
      messenger,
      'Google Vault disconnected. Your phone history is untouched.',
    );
  }

  Future<void> _removeLocalCopyOnly() async {
    final uid = StorageService.googleVaultUid;
    if (uid == null) return;
    final ok = await _confirmDestructiveDialog(
      context,
      colors: widget.colors,
      title: 'Remove copy from this phone?',
      body:
          'This removes this account\'s local history from this device only. Your Google Cloud Vault stays untouched.',
      actionLabel: 'Remove from phone',
    );
    if (!ok || !mounted) return;

    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.maybeOf(context);
    final providerContainer = ProviderScope.containerOf(context, listen: false);
    await GoogleVaultService.removeLocalAccountData(uid);
    await GoogleAuthBridge.signOutAuth();
    await refreshLunaProvidersFromStorage(providerContainer);
    widget.onStateChanged();
    if (!mounted) return;
    Navigator.of(context).pop();
    if (!StorageService.onboardingComplete) {
      widget.onResetToOnboarding();
    } else {
      _showMessage(messenger, 'Removed from this phone; Google Vault remains safe.');
    }
  }

  Future<void> _deleteCloudOnly() async {
    final session = await GoogleAuthBridge.sessionForActiveVaultAsync();
    if (!mounted) return;
    if (session == null) {
      _toast('Sign in again before deleting your Cloud Vault.', error: true);
      return;
    }
    final ok = await _confirmDestructiveDialog(
      context,
      colors: widget.colors,
      title: 'Delete Google Cloud Vault?',
      body:
          'Permanently deletes your cloud backup while keeping everything on this phone untouched.',
      actionLabel: 'Delete Cloud Vault',
    );
    if (!ok || !mounted) return;

    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.maybeOf(context);
    final deleted = await GoogleVaultService.deleteCloudVaultOnly(session);
    if (deleted) {
      await GoogleAuthBridge.signOutAuth();
    }
    widget.onStateChanged();
    if (!mounted) return;
    setState(() => _busy = false);
    if (deleted) {
      Navigator.of(context).pop();
      _showMessage(messenger, 'Cloud Vault deleted; phone history remains intact.');
    } else {
      _showMessage(messenger, 'Could not reach Firebase; nothing was deleted.', error: true);
    }
  }

  Future<void> _deleteEverywhere() async {
    final session = await GoogleAuthBridge.sessionForActiveVaultAsync();
    if (!mounted) return;
    if (session == null) {
      _toast('Sign in again before deleting Phone & Cloud data.', error: true);
      return;
    }
    final ok = await _confirmDestructiveDialog(
      context,
      colors: widget.colors,
      title: 'Delete Phone & Cloud data?',
      body:
          'Deletes your Google Cloud Vault first, then removes this account from this phone. Aborts safely if offline.',
      actionLabel: 'Delete Everywhere',
    );
    if (!ok || !mounted) return;

    setState(() => _busy = true);
    final providerContainer = ProviderScope.containerOf(context, listen: false);
    final okDel = await GoogleVaultService.deletePhoneAndCloud(session);
    if (!mounted) return;
    if (!okDel) {
      setState(() => _busy = false);
      _toast(
        'Cloud deletion failed, so local data was preserved.',
        error: true,
      );
      return;
    }
    await GoogleAuthBridge.signOutAuth();
    await refreshLunaProvidersFromStorage(providerContainer);
    widget.onStateChanged();
    if (!mounted) return;
    Navigator.of(context).pop();
    if (!StorageService.onboardingComplete) {
      widget.onResetToOnboarding();
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.colors;
    return ValueListenableBuilder<VaultSyncUiState>(
      valueListenable: GoogleVaultService.syncState,
      builder: (context, _, __) {
        final activeScope = StorageService.activeScope;
        final containers = StorageService.listSavedAccountContainers();
        final isGoogleConnected = StorageService.isGoogleVaultEnabled;
        final linkedEmail = isGoogleConnected ? StorageService.googleVaultEmail : null;

        return _VaultSheetFrame(
          colors: c,
          title: 'Account & Portability',
          subtitle: (linkedEmail != null && linkedEmail.isNotEmpty)
              ? linkedEmail
              : 'Saved locally on this phone. Connect a Google account, switch profiles, or manage removal cleanly.',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (_busy)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(2),
                    child: LinearProgressIndicator(
                      minHeight: 2.5,
                      color: c.primary,
                      backgroundColor: c.onSurface.withValues(alpha: 0.08),
                    ),
                  ),
                ),
              if (containers.length > 1) ...[
                Text(
                  'LOCAL PROFILES ON THIS PHONE',
                  style: GoogleFonts.dmSans(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 1.1,
                    color: c.onSurface.withValues(alpha: 0.4),
                  ),
                ),
                const SizedBox(height: 8),
                for (final info in containers)
                  _VaultOptionTile(
                    colors: c,
                    icon: info.isGuest
                        ? Icons.smartphone_outlined
                        : Icons.person_outline_rounded,
                    title: ((info.scope != activeScope || isGoogleConnected) ? info.email : null) ??
                        info.displayName ??
                        (info.isGuest ? 'Local Phone Profile' : 'Saved Local Profile'),
                    subtitle: info.scope == activeScope
                        ? (isGoogleConnected
                            ? 'Active · Linked to Google Vault'
                            : 'Active · Saved on this phone')
                        : 'Tap to switch without mixing histories',
                    highlight: info.scope == activeScope,
                    onTap: _busy || info.scope == activeScope
                        ? null
                        : () => _switchToContainer(info),
                  ),
                const SizedBox(height: 10),
              ],
              Text(
                'CLOUD BACKUP & TRANSFER',
                style: GoogleFonts.dmSans(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.1,
                  color: c.onSurface.withValues(alpha: 0.4),
                ),
              ),
              const SizedBox(height: 8),
              _VaultOptionTile(
                colors: c,
                icon: Icons.switch_account_outlined,
                title: 'Use another Google account',
                subtitle: isGoogleConnected
                    ? 'Sign in separately without overwriting existing saved accounts'
                    : 'Connect or restore a Google Vault without overwriting saved accounts',
                onTap: _busy ? null : _connectAnotherGoogleAccount,
              ),
              if (isGoogleConnected) ...[
                _VaultOptionTile(
                  colors: c,
                  icon: Icons.drive_file_move_outlined,
                  title: 'Move history to another Google account',
                  subtitle:
                      'Copy and verify your history to Account B while keeping original safe',
                  onTap: _busy ? null : () => _transferOrMerge(samePersonMerge: false),
                ),
                _VaultOptionTile(
                  colors: c,
                  icon: Icons.merge_type_rounded,
                  title: 'Combine two Google accounts (Same person)',
                  subtitle:
                      'Reconcile another Google Vault belonging to you into this one',
                  onTap: _busy ? null : () => _transferOrMerge(samePersonMerge: true),
                ),
                _VaultOptionTile(
                  colors: c,
                  icon: Icons.link_off_rounded,
                  title: 'Disconnect Google Vault',
                  subtitle: 'Keep all phone history and leave Cloud Vault untouched',
                  onTap: _busy ? null : _disconnectKeepLocal,
                ),
                const SizedBox(height: 10),
                Text(
                  'DESTRUCTIVE REMOVAL',
                  style: GoogleFonts.dmSans(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 1.1,
                    color: const Color(0xFFD94F6E).withValues(alpha: 0.8),
                  ),
                ),
                const SizedBox(height: 8),
                _VaultOptionTile(
                  colors: c,
                  icon: Icons.phonelink_erase_outlined,
                  title: 'Remove copy from this phone only',
                  subtitle: 'Clear this phone copy while keeping Cloud Vault intact',
                  destructive: true,
                  onTap: _busy ? null : _removeLocalCopyOnly,
                ),
                _VaultOptionTile(
                  colors: c,
                  icon: Icons.cloud_off_outlined,
                  title: 'Delete Cloud Vault only',
                  subtitle: 'Remove cloud backup while preserving everything on phone',
                  destructive: true,
                  onTap: _busy ? null : _deleteCloudOnly,
                ),
                _VaultOptionTile(
                  colors: c,
                  icon: Icons.delete_forever_outlined,
                  title: 'Delete Phone & Cloud data',
                  subtitle: 'Deletes Cloud Vault first, then clears local copy',
                  destructive: true,
                  onTap: _busy ? null : _deleteEverywhere,
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}

Future<bool> _confirmDestructiveDialog(
  BuildContext context, {
  required PhaseColors colors,
  required String title,
  required String body,
  required String actionLabel,
}) async {
  final res = await showDialog<bool>(
    context: context,
    barrierColor: Colors.black.withValues(alpha: 0.7),
    builder: (ctx) => AlertDialog(
      backgroundColor: colors.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      title: Text(
        title,
        style: GoogleFonts.cormorantGaramond(
          fontSize: 20,
          fontWeight: FontWeight.w700,
          color: colors.onSurface,
        ),
      ),
      content: Text(
        body,
        style: GoogleFonts.dmSans(
          fontSize: 13,
          color: colors.onSurface.withValues(alpha: 0.68),
          height: 1.45,
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: Text(
            'Cancel',
            style: GoogleFonts.dmSans(
              color: colors.onSurface.withValues(alpha: 0.55),
            ),
          ),
        ),
        TextButton(
          onPressed: () => Navigator.pop(ctx, true),
          child: Text(
            actionLabel,
            style: GoogleFonts.dmSans(
              color: const Color(0xFFD94F6E),
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ],
    ),
  );
  return res ?? false;
}

Future<bool> _confirmCheckboxDialog(
  BuildContext context, {
  required PhaseColors colors,
  required String title,
  required String body,
  required String checkboxText,
  required String actionLabel,
}) async {
  var checked = false;
  final res = await showDialog<bool>(
    context: context,
    barrierColor: Colors.black.withValues(alpha: 0.7),
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) => AlertDialog(
        backgroundColor: colors.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text(
          title,
          style: GoogleFonts.cormorantGaramond(
            fontSize: 20,
            fontWeight: FontWeight.w700,
            color: colors.onSurface,
          ),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              body,
              style: GoogleFonts.dmSans(
                fontSize: 13,
                color: colors.onSurface.withValues(alpha: 0.68),
                height: 1.45,
              ),
            ),
            const SizedBox(height: 12),
            CheckboxListTile(
              value: checked,
              contentPadding: EdgeInsets.zero,
              activeColor: colors.primary,
              controlAffinity: ListTileControlAffinity.leading,
              title: Text(
                checkboxText,
                style: GoogleFonts.dmSans(fontSize: 12.5, color: colors.onSurface),
              ),
              onChanged: (v) => setState(() => checked = v ?? false),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(
              'Cancel',
              style: GoogleFonts.dmSans(
                color: colors.onSurface.withValues(alpha: 0.55),
              ),
            ),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: colors.primary),
            onPressed: checked ? () => Navigator.pop(ctx, true) : null,
            child: Text(actionLabel),
          ),
        ],
      ),
    ),
  );
  return res ?? false;
}
