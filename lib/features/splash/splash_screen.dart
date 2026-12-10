import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/constants/phase_constants.dart';
import '../../core/services/storage_service.dart';
import '../../core/theme/luna_tokens.dart';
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
    final largeText = LunaTokens.isLargeText(context);
    final gutter = LunaTokens.pageGutter(context);

    return Scaffold(
      backgroundColor: _splashColors.background,
      body: DecoratedBox(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Color(0xFF1B1427),
              Color(0xFF120D1A),
              Color(0xFF0B0812),
            ],
          ),
        ),
        child: SafeArea(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final compactHeight = constraints.maxHeight < 640;
              final compactWidth = constraints.maxWidth < 340;
              final superTight = compactHeight && largeText;
              final compact = compactHeight || compactWidth || largeText;
              final orbSize = superTight
                  ? 64.0
                  : (compactHeight ? 82.0 : (largeText ? 96.0 : 116.0));
              final emojiSize =
                  superTight ? 28.0 : (compactHeight ? 34.0 : 44.0);
              final titleSize = superTight
                  ? 32.0
                  : (compactHeight ? 38.0 : (compactWidth ? 44.0 : 50.0));

              return SingleChildScrollView(
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    minWidth: constraints.maxWidth,
                    minHeight: constraints.maxHeight,
                  ),
                  child: Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: gutter,
                      vertical: superTight ? 8 : (compact ? 14 : 24),
                    ),
                    child: Column(
                      mainAxisAlignment: isFreshLaunch
                          ? MainAxisAlignment.spaceBetween
                          : MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        if (isFreshLaunch)
                          SizedBox(height: superTight ? 0 : (compactHeight ? 6 : 24)),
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
                                        )!.withValues(alpha: 0.28),
                                      ],
                                    ),
                                    border: Border.all(
                                      color: Colors.white.withValues(alpha: 0.1),
                                    ),
                                    boxShadow: [
                                      BoxShadow(
                                        color: Color.lerp(
                                          const Color(0xFF9B84D4),
                                          const Color(0xFFE07070),
                                          _orbController.value,
                                        )!.withValues(alpha: 0.36),
                                        blurRadius:
                                            38 + (_orbController.value * 18),
                                        spreadRadius: 8,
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
                            SizedBox(height: superTight ? 10 : (compact ? 16 : 28)),
                            Text(
                              'Luna',
                              textAlign: TextAlign.center,
                              style: LunaTypography.displaySerif(
                                _splashColors.onSurface,
                                fontSize: titleSize,
                                fontWeight: FontWeight.w700,
                                letterSpacing: 1.6,
                              ),
                            ).animate().fadeIn(duration: 450.ms, delay: 200.ms),
                            SizedBox(height: superTight ? 2 : 6),
                            Text(
                              'Your cycle companion',
                              textAlign: TextAlign.center,
                              style: LunaTypography.body(
                                _splashColors.onSurface.withValues(alpha: 0.62),
                                fontSize: superTight ? 12.5 : (compact ? 14 : 15.5),
                                fontWeight: FontWeight.w400,
                                height: 1.3,
                              ).copyWith(letterSpacing: 1.0),
                            ).animate().fadeIn(duration: 450.ms, delay: 380.ms),
                          ],
                        ),
                        if (isFreshLaunch) ...[
                          SizedBox(height: superTight ? 10 : (compact ? 18 : 28)),
                          AnimatedOpacity(
                            opacity: _showWelcomeChoices ? 1.0 : 0.0,
                            duration: const Duration(milliseconds: 420),
                            curve: Curves.easeOut,
                            child: AnimatedSlide(
                              offset: _showWelcomeChoices
                                  ? Offset.zero
                                  : const Offset(0, 0.05),
                              duration: const Duration(milliseconds: 420),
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
      ),
    );
  }
}
