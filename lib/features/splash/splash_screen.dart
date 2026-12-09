import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../core/constants/phase_constants.dart';
import '../../core/services/storage_service.dart';
import '../vault/vault_sheets.dart';
import 'welcome_screen.dart';

class SplashScreen extends ConsumerStatefulWidget {
  const SplashScreen({super.key});

  @override
  ConsumerState<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends ConsumerState<SplashScreen>
    with SingleTickerProviderStateMixin {
  late AnimationController _orbController;
  Timer? _navTimer;
  Timer? _welcomeRevealTimer;
  bool _restoreOpen = false;
  bool _showWelcomeChoices = false;

  static const _splashColors = PhaseColors(
    primary: Color(0xFF9B84D4),
    secondary: Color(0xFF6B5AA0),
    background: Color(0xFF120D1A),
    surface: Color(0xFF1B1426),
    onSurface: Color(0xFFF5F1FC),
    accent: Color(0xFFCBB8F6),
    gradient: [Color(0xFF1B1426), Color(0xFF120D1A), Color(0xFF0A0710)],
  );

  @override
  void initState() {
    super.initState();
    _orbController = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 3),
    )..repeat(reverse: true);

    if (StorageService.onboardingComplete) {
      _navTimer = Timer(const Duration(milliseconds: 2800), _autoNavigateHome);
    } else {
      // Brief intentional brand beat before gliding in persistent welcome choices.
      _welcomeRevealTimer = Timer(const Duration(milliseconds: 650), () {
        if (mounted) setState(() => _showWelcomeChoices = true);
      });
    }
  }

  void _autoNavigateHome() {
    if (!mounted || !StorageService.onboardingComplete) return;
    context.go('/home');
  }

  Future<void> _openRestoreSheet() async {
    if (_restoreOpen) return;
    setState(() => _restoreOpen = true);
    final restored = await showRestoreHistorySheet(
      context,
      colors: _splashColors,
      onRestoredToHome: () {
        if (mounted) context.go('/home');
      },
    );
    if (!mounted) return;
    if (!restored) {
      setState(() => _restoreOpen = false);
    }
  }

  @override
  void dispose() {
    _navTimer?.cancel();
    _welcomeRevealTimer?.cancel();
    _orbController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isFreshLaunch = !StorageService.onboardingComplete;

    return Scaffold(
      backgroundColor: const Color(0xFF120D1A),
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final compact = constraints.maxHeight < 640;
            final orbSize = compact ? 84.0 : 120.0;
            final emojiSize = compact ? 34.0 : 48.0;
            final titleSize = compact ? 40.0 : 52.0;

            return SingleChildScrollView(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  minWidth: constraints.maxWidth,
                  minHeight: constraints.maxHeight,
                ),
                child: Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: 24,
                    vertical: compact ? 12 : 24,
                  ),
                  child: Column(
                    mainAxisAlignment: isFreshLaunch
                        ? MainAxisAlignment.spaceBetween
                        : MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      if (isFreshLaunch) SizedBox(height: compact ? 4 : 20),
                      Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          AnimatedBuilder(
                            animation: _orbController,
                            builder: (context, child) {
                              return Container(
                                width: orbSize,
                                height: orbSize,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  gradient: RadialGradient(
                                    colors: [
                                      Color.lerp(
                                        const Color(0xFF9B84D4),
                                        const Color(0xFFE07070),
                                        _orbController.value,
                                      )!,
                                      Color.lerp(
                                        const Color(0xFF6B5AA0),
                                        const Color(0xFFB04040),
                                        _orbController.value,
                                      )!.withValues(alpha: 0.3),
                                    ],
                                  ),
                                  boxShadow: [
                                    BoxShadow(
                                      color: Color.lerp(
                                        const Color(0xFF9B84D4),
                                        const Color(0xFFE07070),
                                        _orbController.value,
                                      )!.withValues(alpha: 0.4),
                                      blurRadius: 40 + (_orbController.value * 20),
                                      spreadRadius: 10,
                                    ),
                                  ],
                                ),
                                child: Center(
                                  child: Text(
                                    '🌙',
                                    style: TextStyle(fontSize: emojiSize),
                                  ),
                                ),
                              );
                            },
                          ),
                          SizedBox(height: compact ? 14 : 32),
                          Text(
                            'Luna',
                            textAlign: TextAlign.center,
                            style: GoogleFonts.cormorantGaramond(
                              fontSize: titleSize,
                              fontWeight: FontWeight.w700,
                              color: Colors.white,
                              letterSpacing: 2,
                            ),
                          ).animate().fadeIn(duration: 550.ms, delay: 300.ms),
                          const SizedBox(height: 8),
                          Text(
                            'Your cycle companion',
                            textAlign: TextAlign.center,
                            style: GoogleFonts.dmSans(
                              fontSize: 16,
                              color: Colors.white54,
                              letterSpacing: 1.5,
                            ),
                          ).animate().fadeIn(duration: 500.ms, delay: 550.ms),
                        ],
                      ),
                      if (isFreshLaunch) ...[
                        SizedBox(height: compact ? 14 : 28),
                        AnimatedOpacity(
                          opacity: _showWelcomeChoices ? 1.0 : 0.0,
                          duration: const Duration(milliseconds: 450),
                          curve: Curves.easeOut,
                          child: AnimatedSlide(
                            offset: _showWelcomeChoices
                                ? Offset.zero
                                : const Offset(0, 0.06),
                            duration: const Duration(milliseconds: 450),
                            curve: Curves.easeOutCubic,
                            child: IgnorePointer(
                              ignoring: !_showWelcomeChoices,
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(maxWidth: 420),
                                child: FirstLaunchWelcomeActions(
                                  onStartNew: () => context.push('/onboarding'),
                                  onRestoreHistory: _openRestoreSheet,
                                ),
                              ),
                            ),
                          ),
                        ),
                        SizedBox(height: compact ? 4 : 12),
                      ],
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
