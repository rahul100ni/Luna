import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../core/constants/phase_constants.dart';
import '../../core/services/admin_pin_service.dart';

Future<_PinSubmissionResult> _verifyPinSubmission(
  String pin, {
  Future<void> Function(String pin)? onVerified,
}) async {
  final verify = await AdminPinService.verifyPin(pin);
  switch (verify.outcome) {
    case PinVerifyOutcome.verified:
    case PinVerifyOutcome.notConfigured:
      if (onVerified != null) {
        await onVerified(pin);
      }
      return const _PinSubmissionResult.success();
    case PinVerifyOutcome.lockedOut:
      final secs =
          ((verify.remainingLockout?.inMilliseconds ?? 30000) / 1000)
              .ceil()
              .clamp(1, 30);
      return _PinSubmissionResult.error('Too many attempts · wait ${secs}s');
    case PinVerifyOutcome.wrongPin:
      return _PinSubmissionResult.error(
        'Incorrect PIN · ${verify.remainingAttempts} left',
      );
  }
}

/// Prompts for the local 4- or 6-digit admin PIN after the 5-tap admin unlock.
/// Returns `true` when unlocked, or `false` if cancelled.
Future<bool> showAdminPinGateDialog(
  BuildContext context, {
  required PhaseColors colors,
}) async {
  final length = await AdminPinService.getConfiguredPinLength();
  if (!context.mounted) return false;
  final result = await showDialog<bool>(
    context: context,
    barrierColor: Colors.black.withValues(alpha: 0.72),
    builder: (ctx) => _PinEntryDialog(
      colors: colors,
      title: 'Admin Access',
      subtitle: 'Enter your $length-digit local PIN to unlock Admin Mode.',
      expectedLength: length,
      onCompletePin: _verifyPinSubmission,
    ),
  );
  return result ?? false;
}

class _PinSubmissionResult {
  final bool accepted;
  final String? errorMessage;

  const _PinSubmissionResult.success()
      : accepted = true,
        errorMessage = null;

  const _PinSubmissionResult.error(this.errorMessage) : accepted = false;
}

class _PinEntryDialog extends StatefulWidget {
  final PhaseColors colors;
  final String title;
  final String subtitle;
  final int expectedLength;
  final bool allowLengthToggle;
  final ValueChanged<int>? onLengthChanged;
  final Future<_PinSubmissionResult> Function(String pin) onCompletePin;

  const _PinEntryDialog({
    required this.colors,
    required this.title,
    required this.subtitle,
    required this.expectedLength,
    required this.onCompletePin,
    this.allowLengthToggle = false,
    this.onLengthChanged,
  });

  @override
  State<_PinEntryDialog> createState() => _PinEntryDialogState();
}

class _PinEntryDialogState extends State<_PinEntryDialog> {
  String _digits = '';
  bool _checking = false;
  String? _error;
  late int _length;

  @override
  void initState() {
    super.initState();
    _length = widget.expectedLength;
  }

  Future<void> _tapDigit(int d) async {
    if (_checking || _digits.length >= _length) return;
    setState(() {
      _error = null;
      _digits = '$_digits$d';
    });
    if (_digits.length == _length) {
      await _submit(_digits);
    }
  }

  void _backspace() {
    if (_checking || _digits.isEmpty) return;
    setState(() {
      _error = null;
      _digits = _digits.substring(0, _digits.length - 1);
    });
  }

  void _switchLength(int nextLen) {
    if (_checking || nextLen == _length) return;
    setState(() {
      _length = nextLen;
      _digits = '';
      _error = null;
    });
    widget.onLengthChanged?.call(nextLen);
  }

  Future<void> _submit(String pin) async {
    setState(() => _checking = true);
    final res = await widget.onCompletePin(pin);
    if (!mounted) return;
    if (res.accepted) {
      Navigator.of(context).pop(true);
    } else {
      setState(() {
        _checking = false;
        _digits = '';
        _error = res.errorMessage ?? 'Please try again.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.colors;
    final compact = MediaQuery.sizeOf(context).height < 640;
    final keypadSize = compact ? 48.0 : 56.0;
    final rowGap = compact ? 8.0 : 10.0;

    return Dialog(
      backgroundColor: c.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      insetPadding: EdgeInsets.symmetric(
        horizontal: compact ? 18 : 24,
        vertical: compact ? 12 : 20,
      ),
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          compact ? 18 : 22,
          compact ? 16 : 22,
          compact ? 18 : 22,
          compact ? 14 : 18,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.lock_outline_rounded,
              size: compact ? 20 : 22,
              color: c.accent,
            ),
            SizedBox(height: compact ? 6 : 8),
            Text(
              widget.title,
              textAlign: TextAlign.center,
              style: GoogleFonts.cormorantGaramond(
                fontSize: compact ? 20 : 22,
                fontWeight: FontWeight.w700,
                color: c.onSurface,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              widget.subtitle,
              textAlign: TextAlign.center,
              style: GoogleFonts.dmSans(
                fontSize: compact ? 12 : 12.5,
                color: c.onSurface.withValues(alpha: 0.58),
                height: compact ? 1.3 : 1.4,
              ),
            ),
            if (widget.allowLengthToggle) ...[
              SizedBox(height: compact ? 8 : 12),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  _LengthChip(
                    colors: c,
                    label: '4 digits',
                    selected: _length == 4,
                    onTap: () => _switchLength(4),
                  ),
                  const SizedBox(width: 8),
                  _LengthChip(
                    colors: c,
                    label: '6 digits',
                    selected: _length == 6,
                    onTap: () => _switchLength(6),
                  ),
                ],
              ),
            ],
            SizedBox(height: compact ? 12 : 18),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: List.generate(_length, (i) {
                final filled = i < _digits.length;
                return AnimatedContainer(
                  duration: const Duration(milliseconds: 120),
                  width: 13,
                  height: 13,
                  margin: const EdgeInsets.symmetric(horizontal: 6),
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: filled ? c.accent : Colors.transparent,
                    border: Border.all(
                      color: _error != null
                          ? const Color(0xFFD94F6E)
                          : (filled
                              ? c.accent
                              : c.onSurface.withValues(alpha: 0.3)),
                      width: 1.5,
                    ),
                  ),
                );
              }),
            ),
            SizedBox(height: compact ? 6 : 10),
            ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 20),
              child: _error != null
                  ? Text(
                      _error!,
                      textAlign: TextAlign.center,
                      style: GoogleFonts.dmSans(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: const Color(0xFFD94F6E),
                      ),
                    )
                  : const SizedBox.shrink(),
            ),
            SizedBox(height: compact ? 6 : 10),
            for (final row in const [
              [1, 2, 3],
              [4, 5, 6],
              [7, 8, 9],
            ])
              Padding(
                padding: EdgeInsets.only(bottom: rowGap),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    for (final n in row)
                      _KeypadButton(
                        colors: c,
                        label: '$n',
                        size: keypadSize,
                        onTap: () => _tapDigit(n),
                      ),
                  ],
                ),
              ),
            Row(
              children: [
                Expanded(
                  child: Align(
                    alignment: Alignment.center,
                    child: TextButton(
                      onPressed:
                          _checking ? null : () => Navigator.pop(context, false),
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          'Cancel',
                          style: GoogleFonts.dmSans(
                            fontSize: 12.5,
                            color: c.onSurface.withValues(alpha: 0.55),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                _KeypadButton(
                  colors: c,
                  label: '0',
                  size: keypadSize,
                  onTap: () => _tapDigit(0),
                ),
                Expanded(
                  child: Align(
                    alignment: Alignment.center,
                    child: SizedBox(
                      width: keypadSize,
                      height: keypadSize,
                      child: IconButton(
                        key: const Key('admin_pin_backspace'),
                        onPressed: _backspace,
                        icon: Icon(
                          Icons.backspace_outlined,
                          size: 19,
                          color: c.onSurface.withValues(alpha: 0.68),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _KeypadButton extends StatelessWidget {
  final PhaseColors colors;
  final String label;
  final double size;
  final VoidCallback onTap;

  const _KeypadButton({
    required this.colors,
    required this.label,
    this.size = 56,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: colors.background.withValues(alpha: 0.6),
      shape: const CircleBorder(),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: Container(
          width: size,
          height: size,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(
              color: colors.onSurface.withValues(alpha: 0.08),
            ),
          ),
          child: Text(
            label,
            style: GoogleFonts.dmSans(
              fontSize: size < 52 ? 18 : 20,
              fontWeight: FontWeight.w600,
              color: colors.onSurface,
            ),
          ),
        ),
      ),
    );
  }
}

class _LengthChip extends StatelessWidget {
  final PhaseColors colors;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _LengthChip({
    required this.colors,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(18),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
        decoration: BoxDecoration(
          color: selected
              ? colors.primary.withValues(alpha: 0.24)
              : colors.background.withValues(alpha: 0.45),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: selected
                ? colors.accent
                : colors.onSurface.withValues(alpha: 0.12),
          ),
        ),
        child: Text(
          label,
          style: GoogleFonts.dmSans(
            fontSize: 11.5,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            color: selected
                ? colors.accent
                : colors.onSurface.withValues(alpha: 0.65),
          ),
        ),
      ),
    );
  }
}

/// Optional Admin PIN setting card inside VersionManagerScreen.
class AdminPinManagementCard extends StatefulWidget {
  final PhaseColors colors;
  final ValueChanged<String> onFeedback;

  const AdminPinManagementCard({
    super.key,
    required this.colors,
    required this.onFeedback,
  });

  @override
  State<AdminPinManagementCard> createState() => _AdminPinManagementCardState();
}

class _AdminPinManagementCardState extends State<AdminPinManagementCard> {
  bool _loading = true;
  bool _enabled = false;
  int? _pinLength;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    try {
      final enabled = await AdminPinService.isEnabled();
      final len = await AdminPinService.getConfiguredPinLength();
      if (!mounted) return;
      setState(() {
        _enabled = enabled;
        _pinLength = len;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _loading = false);
    }
  }

  Future<void> _setOrChangePin() async {
    final wasEnabled = _enabled;
    String? verifiedCurrent;
    if (wasEnabled) {
      final currentLen = _pinLength ?? 4;
      final ok = await showDialog<bool>(
        context: context,
        barrierColor: Colors.black.withValues(alpha: 0.72),
        builder: (ctx) => _PinEntryDialog(
          colors: widget.colors,
          title: 'Current PIN',
          subtitle: 'Verify your current $currentLen-digit PIN first.',
          expectedLength: currentLen,
          onCompletePin: (pin) => _verifyPinSubmission(
            pin,
            onVerified: (verifiedPin) async {
              verifiedCurrent = verifiedPin;
            },
          ),
        ),
      );
      if (ok != true || verifiedCurrent == null || !mounted) return;
    }

    String? firstEntry;
    var selectedLength = wasEnabled ? (_pinLength ?? 4) : 4;
    final entered = await showDialog<bool>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.72),
      builder: (ctx) => _PinEntryDialog(
        colors: widget.colors,
        title: wasEnabled ? 'New Admin PIN' : 'Set Admin PIN',
        subtitle: 'Choose 4 or 6 digits. Protects local Admin Mode access.',
        expectedLength: selectedLength,
        allowLengthToggle: true,
        onLengthChanged: (v) => selectedLength = v,
        onCompletePin: (pin) async {
          firstEntry = pin;
          return const _PinSubmissionResult.success();
        },
      ),
    );
    if (entered != true || firstEntry == null || !mounted) return;
    selectedLength = firstEntry!.length;

    final confirmed = await showDialog<bool>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.72),
      builder: (ctx) => _PinEntryDialog(
        colors: widget.colors,
        title: 'Confirm PIN',
        subtitle: 'Re-enter your $selectedLength-digit PIN to save.',
        expectedLength: selectedLength,
        onCompletePin: (pin) async {
          if (pin != firstEntry) {
            return const _PinSubmissionResult.error('PINs did not match');
          }
          if (verifiedCurrent != null) {
            final changed = await AdminPinService.changePin(
              currentPin: verifiedCurrent!,
              nextPin: pin,
            );
            if (!changed) {
              return const _PinSubmissionResult.error('Could not update PIN');
            }
          } else {
            await AdminPinService.setPin(pin);
          }
          return const _PinSubmissionResult.success();
        },
      ),
    );
    if (confirmed == true) {
      await _refresh();
      widget.onFeedback(
        wasEnabled ? 'Admin PIN updated ✓' : 'Local Admin PIN enabled ✓',
      );
    }
  }

  Future<void> _disablePin() async {
    final currentLen = _pinLength ?? 4;
    final ok = await showDialog<bool>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.72),
      builder: (ctx) => _PinEntryDialog(
        colors: widget.colors,
        title: 'Disable Admin PIN',
        subtitle: 'Enter your current PIN to turn off the lock.',
        expectedLength: currentLen,
        onCompletePin: (pin) => _verifyPinSubmission(
          pin,
          onVerified: (_) =>
              AdminPinService.disablePin(requireCurrentPin: false),
        ),
      ),
    );
    if (ok == true) {
      await _refresh();
      widget.onFeedback('Admin PIN disabled');
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.colors;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: c.surface.withValues(alpha: 0.8),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: _enabled
              ? c.accent.withValues(alpha: 0.45)
              : c.onSurface.withValues(alpha: 0.1),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 6,
            children: [
              Icon(Icons.pin_outlined, size: 18, color: c.accent),
              Text(
                'Admin Access Lock',
                style: GoogleFonts.cormorantGaramond(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  color: c.onSurface,
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: (_enabled ? c.accent : c.onSurface)
                      .withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  _loading
                      ? 'Checking...'
                      : (_enabled ? '${_pinLength ?? 4}-DIGIT PIN' : 'OFF'),
                  style: GoogleFonts.dmSans(
                    fontSize: 9.5,
                    fontWeight: FontWeight.w700,
                    color: _enabled
                        ? c.accent
                        : c.onSurface.withValues(alpha: 0.55),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            'Optional local privacy PIN required after the 5-tap Admin Mode unlock. Public updates stay open.',
            style: GoogleFonts.dmSans(
              fontSize: 11,
              color: c.onSurface.withValues(alpha: 0.48),
              height: 1.4,
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.tonal(
                onPressed: _loading ? null : _setOrChangePin,
                style: FilledButton.styleFrom(
                  backgroundColor: c.primary.withValues(alpha: 0.2),
                  foregroundColor: c.accent,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                child: Text(
                  _enabled ? 'Change PIN' : 'Set 4/6-Digit PIN',
                  style: GoogleFonts.dmSans(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (_enabled)
                TextButton(
                  onPressed: _loading ? null : _disablePin,
                  child: Text(
                    'Disable PIN',
                    style: GoogleFonts.dmSans(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: const Color(0xFFD94F6E),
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
