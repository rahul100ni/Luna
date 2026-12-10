import 'package:flutter/material.dart';

import '../../core/theme/luna_tokens.dart';

/// Persistent first-launch welcome choices rendered after the brief Luna splash
/// reveal on fresh installs (`onboardingComplete == false`).
class FirstLaunchWelcomeActions extends StatelessWidget {
  final VoidCallback onStartNew;
  final VoidCallback onRestoreHistory;

  const FirstLaunchWelcomeActions({
    super.key,
    required this.onStartNew,
    required this.onRestoreHistory,
  });

  @override
  Widget build(BuildContext context) {
    final compact = LunaTokens.isCompactHeight(context) ||
        LunaTokens.isCompactWidth(context);
    final largeText = LunaTokens.isLargeText(context);
    final superTight = LunaTokens.isCompactHeight(context) && largeText;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Private, science-led cycle care, right where you are.',
          textAlign: TextAlign.center,
          style: LunaTypography.body(
            const Color(0xFFF5F1FC).withValues(alpha: 0.74),
            fontSize: superTight ? 11.5 : (compact ? 13 : 14),
            height: superTight ? 1.3 : 1.4,
          ),
        ),
        SizedBox(height: superTight ? 10 : (compact ? 14 : 18)),
        ElevatedButton(
          onPressed: onStartNew,
          style: ElevatedButton.styleFrom(
            backgroundColor: const Color(0xFF9B84D4),
            foregroundColor: Colors.white,
            minimumSize: Size.fromHeight(superTight ? 50 : (compact ? 54 : 56)),
            padding: EdgeInsets.symmetric(
              horizontal: 20,
              vertical: superTight ? 11 : (compact ? 14 : 16),
            ),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(LunaTokens.radiusButton),
            ),
            elevation: 0,
          ),
          child: Text(
            "I'm new to Luna",
            textAlign: TextAlign.center,
            style: LunaTypography.label(
              Colors.white,
              fontSize: superTight ? 14 : 15.5,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        SizedBox(height: superTight ? 6 : (compact ? 8 : 10)),
        MergeSemantics(
          child: Center(
            child: Semantics(
              button: true,
              label: 'Already using Luna? Restore your history',
              child: InkWell(
                onTap: onRestoreHistory,
                borderRadius: BorderRadius.circular(LunaTokens.radiusPill),
                child: Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: compact ? 8 : 12,
                    vertical: (superTight || compact || largeText) ? 4 : 7,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const Icon(
                        Icons.history_rounded,
                        size: 14,
                        color: Color(0xFFCBB8F6),
                      ),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          'Already using Luna? Restore your history',
                          textAlign: TextAlign.center,
                          style: LunaTypography.label(
                            const Color(0xFFDCD0F8),
                            fontSize: (superTight || compact || largeText) ? 11.5 : 12.5,
                            fontWeight: FontWeight.w500,
                            height: 1.2,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
