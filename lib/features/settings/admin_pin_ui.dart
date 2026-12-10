import 'package:flutter/material.dart';
import '../../core/constants/phase_constants.dart';
import '../../core/services/admin_auth_service.dart';
import '../../core/theme/luna_tokens.dart';

/// Prompts for the centrally verified shared Admin password.
///
/// Ordinary Version Manager updates remain open without calling this gate.
/// No Google Sign-In or owner account is required; every device follows the
/// same shared password rules.
Future<bool> showCentralAdminAuthDialog(
  BuildContext context, {
  required PhaseColors colors,
}) async {
  final result = await showDialog<bool>(
    context: context,
    barrierDismissible: true,
    builder: (ctx) => _CentralAdminAuthDialog(colors: colors),
  );
  return result == true && AdminAuthService.isUnlocked;
}

class _CentralAdminAuthDialog extends StatefulWidget {
  final PhaseColors colors;
  const _CentralAdminAuthDialog({required this.colors});

  @override
  State<_CentralAdminAuthDialog> createState() =>
      _CentralAdminAuthDialogState();
}

class _CentralAdminAuthDialogState extends State<_CentralAdminAuthDialog> {
  final _passwordCtrl = TextEditingController();
  final _setupPasswordCtrl = TextEditingController();
  final _setupConfirmCtrl = TextEditingController();
  bool _loadingStatus = true;
  bool _submitting = false;
  bool _obscure = true;
  bool _initialSetupMode = false;
  AdminServerStatus? _status;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadStatus();
  }

  @override
  void dispose() {
    _passwordCtrl.dispose();
    _setupPasswordCtrl.dispose();
    _setupConfirmCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadStatus() async {
    setState(() {
      _loadingStatus = true;
      _error = null;
    });
    final status = await AdminAuthService.fetchStatus();
    if (!mounted) return;
    setState(() {
      _status = status;
      _loadingStatus = false;
      _initialSetupMode = status.reachable && !status.configured;
      if (!status.reachable) {
        _error = status.error ?? 'Central admin service is unavailable.';
      }
    });
  }

  Future<void> _submitPasswordLogin() async {
    if (_submitting) return;
    setState(() {
      _submitting = true;
      _error = null;
    });
    final res = await AdminAuthService.loginWithPassword(_passwordCtrl.text);
    if (!mounted) return;
    if (res.ok) {
      Navigator.of(context).pop(true);
    } else {
      setState(() {
        _submitting = false;
        _error = res.error ?? 'Authentication failed.';
      });
    }
  }

  Future<void> _submitInitialSetup() async {
    if (_submitting) return;
    final pwd = _setupPasswordCtrl.text;
    final confirm = _setupConfirmCtrl.text;
    if (pwd.length < 8) {
      setState(() {
        _error = 'Password must be at least 8 characters.';
      });
      return;
    }
    if (confirm.isNotEmpty && pwd != confirm) {
      setState(() {
        _error = 'Passwords do not match.';
      });
      return;
    }
    setState(() {
      _submitting = true;
      _error = null;
    });
    final res = await AdminAuthService.setupInitialPassword(pwd);
    if (!mounted) return;
    if (res.ok) {
      Navigator.of(context).pop(true);
    } else {
      setState(() {
        _submitting = false;
        _error = res.error ?? 'Setup failed.';
      });
      if ((res.error ?? '').toLowerCase().contains('already')) {
        _loadStatus();
      }
    }
  }

  InputDecoration _inputDecoration(PhaseColors c, String hint, {Widget? suffix}) {
    return InputDecoration(
      hintText: hint,
      hintStyle: TextStyle(
        color: c.onSurface.withValues(alpha: 0.35),
        fontSize: 13,
      ),
      filled: true,
      fillColor: c.background.withValues(alpha: 0.55),
      contentPadding: const EdgeInsets.symmetric(
        horizontal: 14,
        vertical: 12,
      ),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: c.onSurface.withValues(alpha: 0.12)),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: c.onSurface.withValues(alpha: 0.12)),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: c.accent),
      ),
      suffixIcon: suffix,
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.colors;
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    final status = _status;

    return Dialog(
      backgroundColor: c.surface,
      insetPadding: EdgeInsets.fromLTRB(20, 24, 20, 24 + bottomInset),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(LunaTokens.radiusCard),
        side: BorderSide(color: c.onSurface.withValues(alpha: 0.1)),
      ),
      child: SingleChildScrollView(
        padding: EdgeInsets.all(LunaTokens.cardPadding(context)),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              width: 48,
              height: 48,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: c.primary.withValues(alpha: 0.16),
              ),
              child: Icon(
                Icons.admin_panel_settings_outlined,
                color: c.accent,
                size: 24,
              ),
            ),
            const SizedBox(height: 14),
            Text(
              _initialSetupMode ? 'Set Shared Admin Password' : 'Central Admin Access',
              textAlign: TextAlign.center,
              style: LunaTypography.cardTitle(c.onSurface, fontSize: 21),
            ),
            const SizedBox(height: 6),
            Text(
              _initialSetupMode
                  ? 'One-time setup before rollout. Every phone opening Admin will require this same password.'
                  : 'Enter the shared admin password to unlock publishing and configuration.',
              textAlign: TextAlign.center,
              style: LunaTypography.body(
                c.onSurface.withValues(alpha: 0.68),
                fontSize: 13,
                height: 1.4,
              ),
            ),
            const SizedBox(height: 18),
            if (_loadingStatus)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 20),
                child: Center(
                  child: SizedBox(
                    width: 24,
                    height: 24,
                    child: CircularProgressIndicator(strokeWidth: 2.4),
                  ),
                ),
              )
            else if (status == null || !status.reachable)
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: const Color(0xFFD94F6E).withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: const Color(0xFFD94F6E).withValues(alpha: 0.3),
                      ),
                    ),
                    child: Text(
                      _error ?? 'Central admin service is offline or unreachable.',
                      textAlign: TextAlign.center,
                      style: LunaTypography.body(
                        const Color(0xFFFF9DB2),
                        fontSize: 12.5,
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextButton(
                    onPressed: _loadStatus,
                    child: Text(
                      'Retry check',
                      style: LunaTypography.label(c.accent, fontSize: 13),
                    ),
                  ),
                ],
              )
            else if (!_initialSetupMode) ...[
              TextField(
                key: const ValueKey('central-admin-password-field'),
                controller: _passwordCtrl,
                obscureText: _obscure,
                onSubmitted: (_) => _submitPasswordLogin(),
                style: LunaTypography.body(c.onSurface, fontSize: 14),
                decoration: _inputDecoration(
                  c,
                  'Shared admin password',
                  suffix: IconButton(
                    icon: Icon(
                      _obscure ? Icons.visibility_off : Icons.visibility,
                      size: 18,
                      color: c.onSurface.withValues(alpha: 0.5),
                    ),
                    onPressed: () => setState(() => _obscure = !_obscure),
                  ),
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: 8),
                Text(
                  _error!,
                  style: LunaTypography.label(
                    const Color(0xFFFF8FA3),
                    fontSize: 12,
                  ),
                ),
              ],
              const SizedBox(height: 14),
              ElevatedButton(
                onPressed: _submitting ? null : _submitPasswordLogin,
                style: ElevatedButton.styleFrom(
                  backgroundColor: c.primary,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 13),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(LunaTokens.radiusButton),
                  ),
                ),
                child: _submitting
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          color: Colors.white,
                          strokeWidth: 2,
                        ),
                      )
                    : Text(
                        'Unlock Admin',
                        style: LunaTypography.label(
                          Colors.white,
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
              ),
            ] else ...[
              TextField(
                key: const ValueKey('setup-admin-password-field'),
                controller: _setupPasswordCtrl,
                obscureText: _obscure,
                style: LunaTypography.body(c.onSurface, fontSize: 14),
                decoration: _inputDecoration(
                  c,
                  'Shared admin password (min 8 chars)',
                  suffix: IconButton(
                    icon: Icon(
                      _obscure ? Icons.visibility_off : Icons.visibility,
                      size: 18,
                      color: c.onSurface.withValues(alpha: 0.5),
                    ),
                    onPressed: () => setState(() => _obscure = !_obscure),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                key: const ValueKey('setup-admin-confirm-field'),
                controller: _setupConfirmCtrl,
                obscureText: _obscure,
                onSubmitted: (_) => _submitInitialSetup(),
                style: LunaTypography.body(c.onSurface, fontSize: 14),
                decoration: _inputDecoration(c, 'Confirm password'),
              ),
              if (_error != null) ...[
                const SizedBox(height: 8),
                Text(
                  _error!,
                  style: LunaTypography.label(
                    const Color(0xFFFF8FA3),
                    fontSize: 12,
                  ),
                ),
              ],
              const SizedBox(height: 14),
              ElevatedButton(
                onPressed: _submitting ? null : _submitInitialSetup,
                style: ElevatedButton.styleFrom(
                  backgroundColor: c.primary,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 13),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(LunaTokens.radiusButton),
                  ),
                ),
                child: _submitting
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          color: Colors.white,
                          strokeWidth: 2,
                        ),
                      )
                    : Text(
                        'Save Shared Password',
                        style: LunaTypography.label(
                          Colors.white,
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
              ),
            ],
            const SizedBox(height: 4),
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: Text(
                'Cancel',
                style: LunaTypography.label(
                  c.onSurface.withValues(alpha: 0.58),
                  fontSize: 13,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Admin management card displayed inside unlocked Admin Mode on [VersionManagerScreen].
class AdminAuthManagementCard extends StatefulWidget {
  final PhaseColors colors;
  final void Function(String message) onFeedback;
  final VoidCallback? onLocked;

  const AdminAuthManagementCard({
    super.key,
    required this.colors,
    required this.onFeedback,
    this.onLocked,
  });

  @override
  State<AdminAuthManagementCard> createState() =>
      _AdminAuthManagementCardState();
}

class _AdminAuthManagementCardState extends State<AdminAuthManagementCard> {
  bool _changing = false;

  Future<void> _changePassword() async {
    final c = widget.colors;
    final currentCtrl = TextEditingController();
    final nextCtrl = TextEditingController();
    final confirmCtrl = TextEditingController();
    final submitted = await showDialog<({String current, String next, String confirm})>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: c.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(LunaTokens.radiusCard),
        ),
        title: Text(
          'Change Shared Password',
          style: LunaTypography.cardTitle(c.onSurface, fontSize: 19),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Enter the current password and choose a new one. All active admin sessions on other phones will immediately lock out.',
              style: LunaTypography.body(
                c.onSurface.withValues(alpha: 0.7),
                fontSize: 12.5,
                height: 1.4,
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('change-admin-current-field'),
              controller: currentCtrl,
              obscureText: true,
              decoration: const InputDecoration(hintText: 'Current password'),
            ),
            const SizedBox(height: 8),
            TextField(
              key: const ValueKey('change-admin-new-field'),
              controller: nextCtrl,
              obscureText: true,
              decoration: const InputDecoration(
                hintText: 'New password (min 8 characters)',
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              key: const ValueKey('change-admin-confirm-field'),
              controller: confirmCtrl,
              obscureText: true,
              decoration: const InputDecoration(hintText: 'Confirm new password'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(null),
            child: Text(
              'Cancel',
              style: LunaTypography.label(c.onSurface.withValues(alpha: 0.65)),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop((
              current: currentCtrl.text,
              next: nextCtrl.text,
              confirm: confirmCtrl.text,
            )),
            child: Text(
              'Update Password',
              style: LunaTypography.label(c.accent, fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
    );
    currentCtrl.dispose();
    nextCtrl.dispose();
    confirmCtrl.dispose();
    if (submitted == null || !mounted) return;
    if (submitted.next.length < 8) {
      widget.onFeedback('Password must be at least 8 characters');
      return;
    }
    if (submitted.confirm.isNotEmpty && submitted.next != submitted.confirm) {
      widget.onFeedback('New passwords do not match');
      return;
    }

    setState(() => _changing = true);
    try {
      final res = await AdminAuthService.changeSharedPassword(
        currentPassword: submitted.current,
        newPassword: submitted.next,
      );
      if (!mounted) return;
      if (res.ok) {
        widget.onFeedback(
          'Shared admin password updated (v${res.session?.passwordVersion ?? '?'}) ✓',
        );
        setState(() {});
      } else {
        widget.onFeedback(res.error ?? 'Failed to change password');
      }
    } finally {
      if (mounted) setState(() => _changing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.colors;
    final ver = AdminAuthService.activePasswordVersion;

    return Container(
      padding: EdgeInsets.all(LunaTokens.cardPadding(context)),
      decoration: LunaTokens.cardSurface(
        c,
        borderColor: c.accent.withValues(alpha: 0.38),
        radius: LunaTokens.radiusCard,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.verified_user_outlined, color: c.accent, size: 18),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Shared Admin Session',
                  style: LunaTypography.label(
                    c.onSurface,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (ver != null)
                Text(
                  'v$ver',
                  style: LunaTypography.eyebrow(c.accent, fontSize: 10),
                ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            'Verified against the central service in memory only. Changing the shared password invalidates active sessions across all phones.',
            style: LunaTypography.body(
              c.onSurface.withValues(alpha: 0.64),
              fontSize: 12,
              height: 1.4,
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: _changing ? null : _changePassword,
                icon: Icon(Icons.sync_lock_rounded, size: 16, color: c.accent),
                style: OutlinedButton.styleFrom(
                  side: BorderSide(color: c.primary.withValues(alpha: 0.45)),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(LunaTokens.radiusButton),
                  ),
                ),
                label: Text(
                  _changing ? 'Updating...' : 'Change Password',
                  style: LunaTypography.label(
                    c.accent,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              OutlinedButton.icon(
                onPressed: () {
                  AdminAuthService.lock();
                  widget.onLocked?.call();
                  widget.onFeedback('Admin session locked');
                },
                icon: Icon(
                  Icons.lock_outline_rounded,
                  size: 16,
                  color: c.onSurface.withValues(alpha: 0.72),
                ),
                style: OutlinedButton.styleFrom(
                  side: BorderSide(color: c.onSurface.withValues(alpha: 0.2)),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(LunaTokens.radiusButton),
                  ),
                ),
                label: Text(
                  'Lock Session',
                  style: LunaTypography.label(
                    c.onSurface.withValues(alpha: 0.8),
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
