import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../core/constants/phase_constants.dart';
import '../../core/services/admin_auth_service.dart';
import '../../core/theme/luna_tokens.dart';

/// Prompts for the centrally verified shared 6-digit Admin PIN.
///
/// Supports one-time setup, seamless password -> PIN migration for the v1.2.24
/// beta, shared PIN unlock across devices, cooldown timers, offline feedback,
/// screen readers, large text, and reduced motion.
Future<bool> showCentralAdminAuthDialog(
  BuildContext context, {
  required PhaseColors colors,
}) async {
  final result = await showDialog<bool>(
    context: context,
    barrierDismissible: true,
    builder: (ctx) => _CentralAdminPinDialog(colors: colors),
  );
  return result == true && AdminAuthService.isUnlocked;
}

enum _PinStep {
  unlock,
  setupCreate,
  setupConfirm,
  migratePassword,
  migrateCreate,
  migrateConfirm,
  changeCurrent,
  changeCreate,
  changeConfirm,
}

class _CentralAdminPinDialog extends StatefulWidget {
  final PhaseColors colors;
  final bool changePinMode;

  const _CentralAdminPinDialog({
    required this.colors,
    this.changePinMode = false,
  });

  @override
  State<_CentralAdminPinDialog> createState() => _CentralAdminPinDialogState();
}

class _CentralAdminPinDialogState extends State<_CentralAdminPinDialog>
    with SingleTickerProviderStateMixin {
  final _legacyPasswordCtrl = TextEditingController();
  late final AnimationController _shakeCtrl;
  Timer? _cooldownTimer;

  bool _loadingStatus = true;
  bool _submitting = false;
  bool _obscurePassword = true;
  AdminServerStatus? _status;
  _PinStep _step = _PinStep.unlock;

  // Kept strictly in ephemeral widget memory and wiped on completion/dispose.
  String _pin = '';
  String _firstPin = '';
  String _currentPin = '';
  String _verifiedLegacyPassword = '';

  String? _error;
  int _cooldownSeconds = 0;

  @override
  void initState() {
    super.initState();
    _shakeCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 360),
    );
    if (widget.changePinMode) {
      _loadingStatus = false;
      _step = _PinStep.changeCurrent;
      _status = const AdminServerStatus(
        configured: true,
        authMode: 'pin',
        passwordVersion: 1,
        reachable: true,
      );
    } else {
      _loadStatus();
    }
  }

  @override
  void dispose() {
    _cooldownTimer?.cancel();
    _shakeCtrl.dispose();
    _legacyPasswordCtrl.dispose();
    _pin = '';
    _firstPin = '';
    _currentPin = '';
    _verifiedLegacyPassword = '';
    super.dispose();
  }

  void _triggerErrorFeedback(String message, {bool shake = true}) {
    if (!mounted) return;
    setState(() {
      _error = message;
    });
    if (shake && !LunaMotion.isReduced(context)) {
      _shakeCtrl.forward(from: 0);
      HapticFeedback.heavyImpact();
    }
  }

  void _startCooldown(int seconds) {
    _cooldownTimer?.cancel();
    final bounded = seconds.clamp(1, 86400);
    setState(() {
      _cooldownSeconds = bounded;
      _pin = '';
      _error = 'Too many incorrect attempts.';
    });
    _cooldownTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) {
        t.cancel();
        return;
      }
      if (_cooldownSeconds <= 1) {
        t.cancel();
        setState(() {
          _cooldownSeconds = 0;
          _error = null;
        });
      } else {
        setState(() => _cooldownSeconds--);
      }
    });
  }

  String _formatCooldown(int secs) {
    final mins = secs ~/ 60;
    final rem = secs % 60;
    if (mins > 0) {
      return '${mins}m ${rem.toString().padLeft(2, '0')}s';
    }
    return '${secs}s';
  }

  Future<void> _loadStatus() async {
    setState(() {
      _loadingStatus = true;
      _error = null;
      _pin = '';
      _firstPin = '';
    });
    final status = await AdminAuthService.fetchStatus();
    if (!mounted) return;
    setState(() {
      _status = status;
      _loadingStatus = false;
      if (!status.reachable) {
        _error = status.error ?? 'Central admin service is unavailable.';
      } else if (!status.configured) {
        _step = _PinStep.setupCreate;
      } else if (status.requiresPinMigration) {
        _step = _PinStep.migratePassword;
      } else {
        _step = _PinStep.unlock;
      }
    });
  }

  void _onDigitTap(String digit) {
    if (_submitting || _cooldownSeconds > 0 || _pin.length >= 6) return;
    if (!LunaMotion.isReduced(context)) {
      HapticFeedback.selectionClick();
    }
    setState(() {
      _pin = '$_pin$digit';
      _error = null;
    });
    if (_pin.length == 6) {
      _onSixDigitsEntered();
    }
  }

  void _onBackspace() {
    if (_submitting || _pin.isEmpty) return;
    if (!LunaMotion.isReduced(context)) {
      HapticFeedback.lightImpact();
    }
    setState(() {
      _pin = _pin.substring(0, _pin.length - 1);
      _error = null;
    });
  }

  void _onClear() {
    if (_submitting) return;
    setState(() {
      _pin = '';
      _error = null;
    });
  }

  Future<void> _onSixDigitsEntered() async {
    final entered = _pin;
    switch (_step) {
      case _PinStep.unlock:
        await _submitPinUnlock(entered);
      case _PinStep.setupCreate:
        setState(() {
          _firstPin = entered;
          _pin = '';
          _step = _PinStep.setupConfirm;
          _error = null;
        });
      case _PinStep.setupConfirm:
        if (entered != _firstPin) {
          setState(() => _pin = '');
          _triggerErrorFeedback('PINs did not match. Enter it again.');
          return;
        }
        await _submitInitialPinSetup(entered);
      case _PinStep.migratePassword:
        break;
      case _PinStep.migrateCreate:
        setState(() {
          _firstPin = entered;
          _pin = '';
          _step = _PinStep.migrateConfirm;
          _error = null;
        });
      case _PinStep.migrateConfirm:
        if (entered != _firstPin) {
          setState(() => _pin = '');
          _triggerErrorFeedback('PINs did not match. Enter it again.');
          return;
        }
        await _submitPasswordMigration(entered);
      case _PinStep.changeCurrent:
        setState(() {
          _currentPin = entered;
          _pin = '';
          _step = _PinStep.changeCreate;
          _error = null;
        });
      case _PinStep.changeCreate:
        if (entered == _currentPin) {
          setState(() => _pin = '');
          _triggerErrorFeedback('Choose a different 6-digit PIN.');
          return;
        }
        setState(() {
          _firstPin = entered;
          _pin = '';
          _step = _PinStep.changeConfirm;
          _error = null;
        });
      case _PinStep.changeConfirm:
        if (entered != _firstPin) {
          setState(() => _pin = '');
          _triggerErrorFeedback('New PINs did not match. Enter it again.');
          return;
        }
        await _submitPinChange(_currentPin, entered);
    }
  }

  Future<void> _submitPinUnlock(String pin) async {
    setState(() => _submitting = true);
    final res = await AdminAuthService.loginWithPin(pin);
    if (!mounted) return;
    if (res.ok) {
      _pin = '';
      Navigator.of(context).pop(true);
      return;
    }
    setState(() {
      _submitting = false;
      _pin = '';
    });
    if (res.rateLimited && res.retryAfterSeconds != null) {
      _startCooldown(res.retryAfterSeconds!);
      return;
    }
    if (res.requiresPinMigration) {
      setState(() => _step = _PinStep.migratePassword);
      _triggerErrorFeedback(
        res.error ?? 'Verify your beta password once to set the 6-digit PIN.',
        shake: false,
      );
      return;
    }
    final remaining = res.remainingAttempts;
    final msg = remaining != null && remaining > 0
        ? 'Incorrect PIN · $remaining ${remaining == 1 ? 'try' : 'tries'} left'
        : (res.error ?? 'Incorrect PIN.');
    _triggerErrorFeedback(msg);
  }

  Future<void> _submitInitialPinSetup(String pin) async {
    setState(() => _submitting = true);
    final res = await AdminAuthService.setupInitialPin(pin);
    if (!mounted) return;
    if (res.ok) {
      _pin = '';
      _firstPin = '';
      Navigator.of(context).pop(true);
      return;
    }
    setState(() {
      _submitting = false;
      _pin = '';
      _firstPin = '';
      _step = _PinStep.setupCreate;
    });
    _triggerErrorFeedback(res.error ?? 'Setup failed.');
    if ((res.error ?? '').toLowerCase().contains('already')) {
      _loadStatus();
    }
  }

  Future<void> _submitLegacyPasswordCheck() async {
    if (_submitting || _cooldownSeconds > 0) return;
    final pwd = _legacyPasswordCtrl.text;
    if (pwd.isEmpty) {
      _triggerErrorFeedback('Enter your current shared password.', shake: false);
      return;
    }
    setState(() {
      _submitting = true;
      _error = null;
    });
    final res = await AdminAuthService.loginWithPassword(pwd);
    if (!mounted) return;
    if (res.ok) {
      _verifiedLegacyPassword = pwd;
      _legacyPasswordCtrl.clear();
      // Drop pre-migration session locally until atomic PIN migration completes.
      AdminAuthService.lock();
      setState(() {
        _submitting = false;
        _pin = '';
        _firstPin = '';
        _step = _PinStep.migrateCreate;
      });
      return;
    }
    setState(() => _submitting = false);
    if (res.rateLimited && res.retryAfterSeconds != null) {
      _startCooldown(res.retryAfterSeconds!);
      return;
    }
    final remaining = res.remainingAttempts;
    final msg = remaining != null && remaining > 0
        ? 'Incorrect password · $remaining ${remaining == 1 ? 'try' : 'tries'} left'
        : (res.error ?? 'Incorrect shared password.');
    _triggerErrorFeedback(msg);
  }

  Future<void> _submitPasswordMigration(String newPin) async {
    setState(() => _submitting = true);
    final res = await AdminAuthService.migratePasswordToPin(
      currentPassword: _verifiedLegacyPassword,
      newPin: newPin,
    );
    if (!mounted) return;
    if (res.ok) {
      _pin = '';
      _firstPin = '';
      _verifiedLegacyPassword = '';
      Navigator.of(context).pop(true);
      return;
    }
    setState(() {
      _submitting = false;
      _pin = '';
      _firstPin = '';
    });
    if (res.rateLimited && res.retryAfterSeconds != null) {
      _startCooldown(res.retryAfterSeconds!);
      return;
    }
    if ((res.error ?? '').toLowerCase().contains('already')) {
      _verifiedLegacyPassword = '';
      _loadStatus();
      return;
    }
    _triggerErrorFeedback(res.error ?? 'Could not migrate password to PIN.');
  }

  Future<void> _submitPinChange(String currentPin, String newPin) async {
    setState(() => _submitting = true);
    final res = await AdminAuthService.changeSharedPin(
      currentPin: currentPin,
      newPin: newPin,
    );
    if (!mounted) return;
    if (res.ok) {
      _pin = '';
      _firstPin = '';
      _currentPin = '';
      Navigator.of(context).pop(true);
      return;
    }
    setState(() {
      _submitting = false;
      _pin = '';
      _firstPin = '';
      _currentPin = '';
      _step = _PinStep.changeCurrent;
    });
    if (res.rateLimited && res.retryAfterSeconds != null) {
      _startCooldown(res.retryAfterSeconds!);
      return;
    }
    _triggerErrorFeedback(res.error ?? 'Could not change PIN.');
  }

  (String title, String subtitle) _headerCopy() {
    return switch (_step) {
      _PinStep.setupCreate => (
        'Create Shared Admin PIN',
        'Pick a 6-digit PIN shared across every device opening Admin.',
      ),
      _PinStep.setupConfirm => (
        'Confirm Admin PIN',
        'Re-enter your 6-digit PIN so it locks in cleanly across devices.',
      ),
      _PinStep.migratePassword => (
        'Upgrade Beta to 6-Digit PIN',
        'Verify your current shared password once to move to a cleaner 6-digit PIN.',
      ),
      _PinStep.migrateCreate => (
        'Choose Your 6-Digit PIN',
        'Pick a 6-digit PIN. Your previous beta password session will lock out cleanly.',
      ),
      _PinStep.migrateConfirm => (
        'Confirm Your New PIN',
        'Re-enter your 6-digit PIN to finish switching across all devices.',
      ),
      _PinStep.changeCurrent => (
        'Current Admin PIN',
        'Enter the current 6-digit PIN before setting a new one.',
      ),
      _PinStep.changeCreate => (
        'New 6-Digit PIN',
        'Choose your next shared 6-digit PIN. Other phones will be locked out immediately.',
      ),
      _PinStep.changeConfirm => (
        'Confirm New PIN',
        'Re-enter the new 6-digit PIN to save it across all devices.',
      ),
      _PinStep.unlock => (
        'Central Admin Access',
        'Enter the shared 6-digit PIN for Admin.',
      ),
    };
  }

  Widget _buildPinDots(PhaseColors c, {required bool compact}) {
    final dotSize = compact ? 11.5 : 15.0;
    final reduced = LunaMotion.isReduced(context);
    return Semantics(
      container: true,
      excludeSemantics: true,
      label: 'PIN entry, ${_pin.length} of 6 digits entered',
      liveRegion: true,
      child: AnimatedBuilder(
        animation: _shakeCtrl,
        builder: (context, child) {
          final dx = reduced || !_shakeCtrl.isAnimating
              ? 0.0
              : math.sin(_shakeCtrl.value * math.pi * 6) *
                  (1 - _shakeCtrl.value) *
                  10.0;
          return Transform.translate(offset: Offset(dx, 0), child: child);
        },
        child: Container(
          key: const ValueKey('admin-pin-dots'),
          padding: EdgeInsets.symmetric(
            horizontal: compact ? 14 : 20,
            vertical: compact ? 9 : 14,
          ),
          decoration: BoxDecoration(
            color: c.background.withValues(alpha: 0.55),
            borderRadius: BorderRadius.circular(LunaTokens.radiusButton),
            border: Border.all(
              color: _error != null
                  ? const Color(0xFFFF8FA3).withValues(alpha: 0.5)
                  : c.onSurface.withValues(alpha: 0.1),
            ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            mainAxisSize: MainAxisSize.min,
            children: List.generate(6, (idx) {
              final filled = idx < _pin.length;
              return Padding(
                padding: EdgeInsets.symmetric(horizontal: compact ? 6 : 8),
                child: AnimatedContainer(
                  duration:
                      reduced ? Duration.zero : const Duration(milliseconds: 140),
                  curve: Curves.easeOutCubic,
                  width: dotSize,
                  height: dotSize,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: filled
                        ? c.accent
                        : c.onSurface.withValues(alpha: 0.08),
                    border: Border.all(
                      color: filled
                          ? c.accent
                          : c.onSurface.withValues(alpha: 0.24),
                      width: 1.4,
                    ),
                    boxShadow: filled
                        ? [
                            BoxShadow(
                              color: c.accent.withValues(alpha: 0.42),
                              blurRadius: 8,
                            ),
                          ]
                        : null,
                  ),
                ),
              );
            }),
          ),
        ),
      ),
    );
  }

  Widget _buildKeypad(PhaseColors c, {required bool compact}) {
    final disabled = _submitting || _cooldownSeconds > 0;
    final keyHeight = compact ? 38.0 : 54.0;
    final gap = compact ? 5.0 : 10.0;

    Widget digitButton(String digit) {
      return Expanded(
        child: Semantics(
          button: true,
          excludeSemantics: true,
          enabled: !disabled,
          label: 'Digit $digit',
          child: Material(
            key: ValueKey('admin-pin-key-$digit'),
            color: c.background.withValues(alpha: disabled ? 0.25 : 0.62),
            borderRadius: BorderRadius.circular(14),
            child: InkWell(
              onTap: disabled ? null : () => _onDigitTap(digit),
              borderRadius: BorderRadius.circular(14),
              child: Container(
                height: keyHeight,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: c.onSurface.withValues(alpha: disabled ? 0.05 : 0.1),
                  ),
                ),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    digit,
                    style: LunaTypography.displaySerif(
                      c.onSurface.withValues(alpha: disabled ? 0.32 : 0.94),
                      fontSize: compact ? 20 : 24,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    Widget actionButton({
      required Key key,
      required String semanticLabel,
      required IconData icon,
      required VoidCallback? onTap,
    }) {
      return Expanded(
        child: Semantics(
          button: true,
          excludeSemantics: true,
          enabled: onTap != null,
          label: semanticLabel,
          child: Material(
            key: key,
            color: Colors.transparent,
            borderRadius: BorderRadius.circular(14),
            child: InkWell(
              onTap: onTap,
              borderRadius: BorderRadius.circular(14),
              child: Container(
                height: keyHeight,
                alignment: Alignment.center,
                child: Icon(
                  icon,
                  size: 20,
                  color: c.onSurface.withValues(
                    alpha: onTap == null ? 0.24 : 0.72,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            digitButton('1'),
            SizedBox(width: gap),
            digitButton('2'),
            SizedBox(width: gap),
            digitButton('3'),
          ],
        ),
        SizedBox(height: gap),
        Row(
          children: [
            digitButton('4'),
            SizedBox(width: gap),
            digitButton('5'),
            SizedBox(width: gap),
            digitButton('6'),
          ],
        ),
        SizedBox(height: gap),
        Row(
          children: [
            digitButton('7'),
            SizedBox(width: gap),
            digitButton('8'),
            SizedBox(width: gap),
            digitButton('9'),
          ],
        ),
        SizedBox(height: gap),
        Row(
          children: [
            actionButton(
              key: const ValueKey('admin-pin-clear'),
              semanticLabel: 'Clear PIN',
              icon: Icons.refresh_rounded,
              onTap: _submitting || _pin.isEmpty ? null : _onClear,
            ),
            SizedBox(width: gap),
            digitButton('0'),
            SizedBox(width: gap),
            actionButton(
              key: const ValueKey('admin-pin-backspace'),
              semanticLabel: 'Backspace',
              icon: Icons.backspace_outlined,
              onTap: _submitting || _pin.isEmpty ? null : _onBackspace,
            ),
          ],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.colors;
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    final compact = LunaTokens.isCompactWidth(context) ||
        LunaTokens.isCompactHeight(context) ||
        LunaTokens.isLargeText(context);
    final status = _status;
    final (title, subtitle) = _headerCopy();
    final isConfirmStep = _step == _PinStep.setupConfirm ||
        _step == _PinStep.migrateConfirm ||
        _step == _PinStep.changeConfirm;

    return Dialog(
      backgroundColor: c.surface,
      insetPadding: EdgeInsets.fromLTRB(
        compact ? 14 : 20,
        compact ? 10 : 16,
        compact ? 14 : 20,
        (compact ? 10 : 16) + bottomInset,
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(LunaTokens.radiusCard),
        side: BorderSide(color: c.primary.withValues(alpha: 0.22)),
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: (MediaQuery.sizeOf(context).height -
                  (compact ? 20 : 32) -
                  bottomInset)
              .clamp(280.0, 900.0),
        ),
        child: SingleChildScrollView(
          padding: EdgeInsets.all(compact ? 12 : LunaTokens.cardPadding(context)),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (!compact) ...[
                Center(
                  child: Container(
                    width: 46,
                    height: 46,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: RadialGradient(
                        colors: [
                          c.primary.withValues(alpha: 0.28),
                          c.surface,
                        ],
                      ),
                      border: Border.all(color: c.accent.withValues(alpha: 0.35)),
                    ),
                    child: Icon(
                      Icons.nights_stay_rounded,
                      color: c.accent,
                      size: 22,
                    ),
                  ),
                ),
                const SizedBox(height: 12),
              ],
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (compact) ...[
                    Icon(Icons.nights_stay_rounded, color: c.accent, size: 17),
                    const SizedBox(width: 6),
                  ],
                  Flexible(
                    child: Text(
                      title,
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: LunaTypography.cardTitle(
                        c.onSurface,
                        fontSize: compact ? 17.5 : 21,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                subtitle,
                textAlign: TextAlign.center,
                style: LunaTypography.body(
                  c.onSurface.withValues(alpha: 0.68),
                  fontSize: compact ? 11.5 : 12.5,
                  height: 1.32,
                ),
              ),
              SizedBox(height: compact ? 8 : 16),
            if (_loadingStatus)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 22),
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
            else if (_step == _PinStep.migratePassword) ...[
              TextField(
                key: const ValueKey('migrate-admin-password-field'),
                controller: _legacyPasswordCtrl,
                obscureText: _obscurePassword,
                enabled: !_submitting && _cooldownSeconds == 0,
                onSubmitted: (_) => _submitLegacyPasswordCheck(),
                style: LunaTypography.body(c.onSurface, fontSize: 14),
                decoration: InputDecoration(
                  hintText: 'Current shared beta password',
                  hintStyle: TextStyle(
                    color: c.onSurface.withValues(alpha: 0.36),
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
                    borderSide: BorderSide(
                      color: c.onSurface.withValues(alpha: 0.12),
                    ),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide(
                      color: c.onSurface.withValues(alpha: 0.12),
                    ),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide(color: c.accent),
                  ),
                  suffixIcon: IconButton(
                    tooltip: _obscurePassword ? 'Show password' : 'Hide password',
                    icon: Icon(
                      _obscurePassword
                          ? Icons.visibility_off
                          : Icons.visibility,
                      size: 18,
                      color: c.onSurface.withValues(alpha: 0.55),
                    ),
                    onPressed: () =>
                        setState(() => _obscurePassword = !_obscurePassword),
                  ),
                ),
              ),
              if (_error != null || _cooldownSeconds > 0) ...[
                const SizedBox(height: 10),
                Text(
                  _cooldownSeconds > 0
                      ? 'Too many attempts · try again in ${_formatCooldown(_cooldownSeconds)}'
                      : _error!,
                  textAlign: TextAlign.center,
                  style: LunaTypography.label(
                    const Color(0xFFFF8FA3),
                    fontSize: 12,
                  ),
                ),
              ],
              const SizedBox(height: 14),
              ElevatedButton(
                key: const ValueKey('migrate-admin-verify-btn'),
                onPressed: _submitting || _cooldownSeconds > 0
                    ? null
                    : _submitLegacyPasswordCheck,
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
                        'Verify & Choose 6-Digit PIN',
                        style: LunaTypography.label(
                          Colors.white,
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
              ),
            ] else ...[
              Center(child: _buildPinDots(c, compact: compact)),
              const SizedBox(height: 10),
              ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 20),
                child: Center(
                  child: _submitting
                      ? SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                            color: c.accent,
                            strokeWidth: 2,
                          ),
                        )
                      : (_cooldownSeconds > 0 || _error != null)
                          ? Semantics(
                              liveRegion: true,
                              child: Text(
                                _cooldownSeconds > 0
                                    ? 'Too many tries · wait ${_formatCooldown(_cooldownSeconds)}'
                                    : _error!,
                                textAlign: TextAlign.center,
                                style: LunaTypography.label(
                                  const Color(0xFFFF8FA3),
                                  fontSize: 12,
                                ),
                              ),
                            )
                          : const SizedBox.shrink(),
                ),
              ),
              SizedBox(height: compact ? 6 : 10),
              _buildKeypad(c, compact: compact),
              if (isConfirmStep && !_submitting) ...[
                const SizedBox(height: 4),
                TextButton(
                  style: TextButton.styleFrom(
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    visualDensity: VisualDensity.compact,
                  ),
                  onPressed: () {
                    setState(() {
                      _pin = '';
                      _firstPin = '';
                      _error = null;
                      if (_step == _PinStep.setupConfirm) {
                        _step = _PinStep.setupCreate;
                      } else if (_step == _PinStep.migrateConfirm) {
                        _step = _PinStep.migrateCreate;
                      } else {
                        _step = _PinStep.changeCreate;
                      }
                    });
                  },
                  child: Text(
                    'Start over with a different PIN',
                    style: LunaTypography.label(
                      c.accent.withValues(alpha: 0.85),
                      fontSize: 12.5,
                    ),
                  ),
                ),
              ],
            ],
            const SizedBox(height: 2),
            TextButton(
              style: TextButton.styleFrom(
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                visualDensity: compact ? VisualDensity.compact : null,
              ),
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
  Future<void> _changePin() async {
    final changed = await showDialog<bool>(
      context: context,
      barrierDismissible: true,
      builder: (ctx) => _CentralAdminPinDialog(
        colors: widget.colors,
        changePinMode: true,
      ),
    );
    if (changed == true && mounted) {
      final ver = AdminAuthService.activePasswordVersion;
      widget.onFeedback(
        'Shared admin PIN updated (v${ver ?? '?'}) ✓',
      );
      setState(() {});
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
            'Verified against the central service in memory only. Changing the shared PIN invalidates active sessions across all phones.',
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
                key: const ValueKey('admin-change-pin-btn'),
                onPressed: _changePin,
                icon: Icon(Icons.dialpad_rounded, size: 16, color: c.accent),
                style: OutlinedButton.styleFrom(
                  side: BorderSide(color: c.primary.withValues(alpha: 0.45)),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(LunaTokens.radiusButton),
                  ),
                ),
                label: Text(
                  'Change PIN',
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
