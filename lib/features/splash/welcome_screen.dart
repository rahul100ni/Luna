import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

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
    final compact = MediaQuery.sizeOf(context).height < 660;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Private, science-led cycle care, right where you are.',
          textAlign: TextAlign.center,
          style: GoogleFonts.dmSans(
            fontSize: compact ? 13 : 14,
            color: const Color(0xFFF5F1FC).withValues(alpha: 0.72),
            height: compact ? 1.35 : 1.45,
          ),
        ),
        SizedBox(height: compact ? 14 : 20),
        ElevatedButton(
          onPressed: onStartNew,
          style: ElevatedButton.styleFrom(
            backgroundColor: const Color(0xFF9B84D4),
            foregroundColor: Colors.white,
            minimumSize: Size.fromHeight(compact ? 48 : 54),
            padding: EdgeInsets.symmetric(
              horizontal: 20,
              vertical: compact ? 12 : 15,
            ),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(18),
            ),
            elevation: 0,
          ),
          child: Text(
            "I'm new to Luna",
            textAlign: TextAlign.center,
            style: GoogleFonts.dmSans(
              fontSize: 16,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.2,
            ),
          ),
        ),
        SizedBox(height: compact ? 10 : 12),
        MergeSemantics(
          child: Semantics(
            button: true,
            child: Material(
              color: const Color(0xFF1B1426),
              borderRadius: BorderRadius.circular(18),
              child: InkWell(
                onTap: onRestoreHistory,
                borderRadius: BorderRadius.circular(18),
                child: Container(
                  width: double.infinity,
                  constraints: BoxConstraints(minHeight: compact ? 52 : 56),
                  padding: EdgeInsets.symmetric(
                    horizontal: compact ? 14 : 16,
                    vertical: compact ? 11 : 14,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(
                      color: const Color(0xFF9B84D4).withValues(alpha: 0.45),
                      width: 1.2,
                    ),
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: compact ? 36 : 40,
                        height: compact ? 36 : 40,
                        decoration: BoxDecoration(
                          color:
                              const Color(0xFF9B84D4).withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: const Icon(
                          Icons.history_rounded,
                          size: 20,
                          color: Color(0xFFCBB8F6),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              'Already using Luna? Restore your history',
                              style: GoogleFonts.dmSans(
                                fontSize: compact ? 14 : 14.5,
                                fontWeight: FontWeight.w600,
                                color: const Color(0xFFF5F1FC),
                                height: 1.25,
                              ),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              'Google Vault, .luna backup file, or Sync ID',
                              style: GoogleFonts.dmSans(
                                fontSize: compact ? 11.5 : 12,
                                color: const Color(0xFFF5F1FC)
                                    .withValues(alpha: 0.65),
                                height: 1.3,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Icon(
                        Icons.chevron_right_rounded,
                        size: 20,
                        color: const Color(0xFFCBB8F6).withValues(alpha: 0.75),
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
