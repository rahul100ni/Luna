import 'package:flutter/material.dart';

import '../../core/constants/phase_constants.dart';
import '../../core/theme/luna_tokens.dart';

/// Shared root scaffold messenger key so route transitions (such as saving a log
/// and popping back) can present calm integrated confirmations on destination screens.
final GlobalKey<ScaffoldMessengerState> lunaMessengerKey =
    GlobalKey<ScaffoldMessengerState>();

/// Represents a choice button inside [showLunaChoiceDialog].
class LunaDialogAction<T> {
  final String label;
  final T? value;
  final bool isPrimary;
  final bool isDestructive;
  final bool isSecondaryAccent;

  const LunaDialogAction({
    required this.label,
    required this.value,
    this.isPrimary = false,
    this.isDestructive = false,
    this.isSecondaryAccent = false,
  });
}

/// Cohesive modal dialog helper matching Luna's dark OLED surface, serif
/// headings, hairline borders, and accessible action hierarchy.
Future<T?> showLunaChoiceDialog<T>(
  BuildContext context, {
  required PhaseColors colors,
  required String title,
  required String message,
  required List<LunaDialogAction<T>> actions,
  bool barrierDismissible = true,
}) {
  return showDialog<T>(
    context: context,
    barrierDismissible: barrierDismissible,
    builder: (ctx) => AlertDialog(
      backgroundColor: colors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(LunaTokens.radiusCard),
        side: BorderSide(color: colors.onSurface.withValues(alpha: 0.1)),
      ),
      titlePadding: const EdgeInsets.fromLTRB(22, 22, 22, 8),
      contentPadding: const EdgeInsets.fromLTRB(22, 0, 22, 14),
      actionsPadding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
      title: Text(
        title,
        style: LunaTypography.cardTitle(colors.onSurface, fontSize: 21),
      ),
      content: Text(
        message,
        style: LunaTypography.body(
          colors.onSurface.withValues(alpha: 0.74),
          fontSize: 13.5,
          height: 1.5,
        ),
      ),
      actions: [
        for (final action in actions)
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(action.value),
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
              backgroundColor: action.isPrimary
                  ? colors.primary.withValues(alpha: 0.16)
                  : action.isDestructive
                      ? const Color(0xFFE07D7D).withValues(alpha: 0.12)
                      : Colors.transparent,
            ),
            child: Text(
              action.label,
              style: LunaTypography.label(
                action.isDestructive
                    ? const Color(0xFFE07D7D)
                    : action.isPrimary
                        ? colors.accent
                        : action.isSecondaryAccent
                            ? colors.accent.withValues(alpha: 0.9)
                            : colors.onSurface.withValues(alpha: 0.64),
                fontSize: 13,
                fontWeight: (action.isPrimary || action.isDestructive)
                    ? FontWeight.w700
                    : FontWeight.w600,
              ),
            ),
          ),
      ],
    ),
  );
}

/// Shows a phase-harmonized floating feedback toast across Luna screens.
void showLunaSnackBar(
  BuildContext context, {
  required PhaseColors colors,
  required String message,
  bool isError = false,
  EdgeInsetsGeometry? margin,
  Duration duration = const Duration(seconds: 2),
}) {
  final target = ScaffoldMessenger.of(context);
  target.clearSnackBars();
  target.showSnackBar(
    SnackBar(
      content: Text(
        message,
        style: LunaTypography.body(
          isError ? const Color(0xFFE07D7D) : colors.onSurface,
          fontSize: 13,
          fontWeight: FontWeight.w500,
        ),
      ),
      backgroundColor: colors.surface,
      behavior: SnackBarBehavior.floating,
      margin: margin,
      duration: duration,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: isError
              ? const Color(0xFFE07D7D).withValues(alpha: 0.32)
              : colors.onSurface.withValues(alpha: 0.12),
        ),
      ),
    ),
  );
}

/// Shows a calm, non-blocking save confirmation toast after returning to the
/// caller screen, without interrupting with a full-screen overlay.
void showLunaLogSavedConfirmation({
  ScaffoldMessengerState? messenger,
  required PhaseColors colors,
  required String message,
  bool reduceMotion = false,
}) {
  final target = lunaMessengerKey.currentState ?? messenger;
  if (target == null) return;
  target.clearSnackBars();
  target.showSnackBar(
    SnackBar(
      behavior: SnackBarBehavior.floating,
      elevation: 0,
      backgroundColor: colors.surface,
      duration: Duration(milliseconds: reduceMotion ? 2400 : 2100),
      margin: const EdgeInsets.fromLTRB(20, 0, 20, 18),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(
          color: colors.accent.withValues(alpha: 0.28),
          width: 1.0,
        ),
      ),
      content: Row(
        children: [
          Container(
            width: 24,
            height: 24,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: colors.primary.withValues(alpha: 0.22),
            ),
            child: Icon(
              Icons.check_rounded,
              size: 14,
              color: colors.accent,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: LunaTypography.label(
                colors.onSurface,
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    ),
  );
}
