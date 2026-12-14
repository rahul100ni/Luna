import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:smooth_page_indicator/smooth_page_indicator.dart';
import 'package:uuid/uuid.dart';

import '../../core/constants/phase_constants.dart';
import '../../core/models/user_profile.dart';
import '../../core/providers/cycle_provider.dart';
import '../../core/services/cycle_engine.dart';
import '../../core/services/notification_service.dart';
import '../../core/services/storage_service.dart';
import '../../core/theme/luna_tokens.dart';
import '../../shared/widgets/luna_dialogs.dart';

const _onboardingAccent = Color(0xFF9B84D4);
const _onboardingRose = Color(0xFFD96A88);
const _onboardingBg = Color(0xFF120D1A);
const _onboardingSurface = Color(0xFF191224);

class OnboardingScreen extends ConsumerStatefulWidget {
  const OnboardingScreen({super.key});

  @override
  ConsumerState<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends ConsumerState<OnboardingScreen>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  // Onboarding can also be the router's only page. In that case the
  // router has no stack to pop and delegates system Back to observers.
  @override
  Future<bool> didPopRoute() async {
    if (!mounted || ModalRoute.of(context)?.isCurrent != true) return false;
    if (_isFinishing) return true;
    if (_currentPage == 0) return false;
    _previous();
    return true;
  }

  final PageController _pageController = PageController();
  int _currentPage = 0;

  // Form data
  final _nameController = TextEditingController();
  int _cycleLength = 28;
  int _periodLength = 5;
  DateTime? _lastPeriodDate;
  bool _cycleLengthUnknown = false;
  bool _periodLengthUnknown = false;
  bool _isFinishing = false;

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _pageController.dispose();
    _nameController.dispose();
    super.dispose();
  }

  void _next() {
    if (_currentPage < 4) {
      _pageController.nextPage(
        duration: const Duration(milliseconds: 360),
        curve: Curves.easeInOutCubic,
      );
    } else {
      _finish();
    }
  }

  void _previous() {
    if (_currentPage > 0) {
      FocusScope.of(context).unfocus();
      _pageController.previousPage(
        duration: const Duration(milliseconds: 320),
        curve: Curves.easeInOutCubic,
      );
    }
  }

  Future<void> _finish() async {
    if (_isFinishing) return;
    setState(() => _isFinishing = true);

    try {
      final normLastPeriod = _lastPeriodDate == null
          ? null
          : DateTime(
              _lastPeriodDate!.year,
              _lastPeriodDate!.month,
              _lastPeriodDate!.day,
            );
      final profile = UserProfile(
        id: const Uuid().v4(),
        name: _nameController.text.trim().isEmpty
            ? 'gorgeous'
            : _nameController.text.trim(),
        averageCycleLength: _cycleLength,
        averagePeriodLength: _periodLength,
        lastPeriodStart: normLastPeriod,
        createdAt: DateTime.now(),
      );
      await StorageService.setCycleLengthUnknown(_cycleLengthUnknown);
      await StorageService.setPeriodLengthUnknown(_periodLengthUnknown);
      await ref.read(periodHistoryProvider.notifier).ready;
      await ref.read(profileProvider.notifier).saveProfile(
            normLastPeriod != null
                ? profile.copyWith(clearLastPeriod: true)
                : profile,
          );

      // Persist the last period date to history so Period History and anchor are set cleanly in one sequence
      if (normLastPeriod != null) {
        await ref.read(periodHistoryProvider.notifier).addPeriodStart(
              normLastPeriod,
              source: 'onboarding',
            );
      }

      await StorageService.setOnboardingComplete();
      // Non-blocking notification permission request with 1.2s timeout
      try {
        await NotificationService.requestPermission().timeout(
          const Duration(milliseconds: 1200),
          onTimeout: () => false,
        );
      } catch (_) {}
      if (mounted) context.go('/home');
    } catch (e) {
      if (mounted) {
        setState(() => _isFinishing = false);
        showLunaSnackBar(
          context,
          colors: PhaseConstants.neutralColors,
          message: 'Could not save your profile: $e',
          isError: true,
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final compact =
        LunaTokens.isCompactHeight(context) || LunaTokens.isCompactWidth(context);
    final gutter = LunaTokens.pageGutter(context);

    final screen = Scaffold(
      backgroundColor: _onboardingBg,
      body: DecoratedBox(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Color(0xFF1A1326),
              _onboardingBg,
              Color(0xFF0C0812),
            ],
          ),
        ),
        child: SafeArea(
          child: Column(
            children: [
              Padding(
                padding: EdgeInsets.fromLTRB(
                  gutter - 8,
                  compact ? 6 : 10,
                  gutter,
                  compact ? 4 : 8,
                ),
                child: Row(
                  children: [
                    AnimatedOpacity(
                      opacity: _currentPage > 0 ? 1.0 : 0.0,
                      duration: const Duration(milliseconds: 200),
                      child: IgnorePointer(
                        ignoring: _currentPage == 0,
                        child: IconButton(
                          tooltip: 'Previous step',
                          onPressed: _previous,
                          icon: Icon(
                            Icons.arrow_back_ios_new_rounded,
                            size: 18,
                            color: Colors.white.withValues(alpha: 0.72),
                          ),
                        ),
                      ),
                    ),
                    Expanded(
                        child: Align(
                            alignment: Alignment.centerRight,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 4,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.white.withValues(alpha: 0.05),
                                borderRadius: BorderRadius.circular(
                                    LunaTokens.radiusPill),
                                border: Border.all(
                                  color: Colors.white.withValues(alpha: 0.08),
                                ),
                              ),
                              child: Text(
                                'STEP ${_currentPage + 1} OF 5',
                                style: LunaTypography.eyebrow(
                                  const Color(0xFFCBB8F6),
                                  fontSize: 10,
                                  letterSpacing: 1.0,
                                ),
                              ),
                            ))),
                  ],
                ),
              ),
              Expanded(
                child: PageView(
                  controller: _pageController,
                  onPageChanged: (i) => setState(() => _currentPage = i),
                  physics: const NeverScrollableScrollPhysics(),
                  children: [
                    _WelcomePage(onNext: _next),
                    _NamePage(controller: _nameController, onNext: _next),
                    _CycleLengthPage(
                      cycleLength: _cycleLength,
                      periodLength: _periodLength,
                      cycleLengthUnknown: _cycleLengthUnknown,
                      periodLengthUnknown: _periodLengthUnknown,
                      onCycleChanged: (v) => setState(() => _cycleLength = v),
                      onPeriodChanged: (v) => setState(() => _periodLength = v),
                      onCycleUnknownChanged: (v) => setState(() {
                        _cycleLengthUnknown = v;
                        if (v) _cycleLength = 28;
                      }),
                      onPeriodUnknownChanged: (v) => setState(() {
                        _periodLengthUnknown = v;
                        if (v) _periodLength = 5;
                      }),
                      onNext: _next,
                    ),
                    _LastPeriodPage(
                      selectedDate: _lastPeriodDate,
                      onDateSelected: (d) => setState(() => _lastPeriodDate = d),
                      onNext: _next,
                    ),
                    _ReadyPage(onNext: _finish, isLoading: _isFinishing),
                  ],
                ),
              ),
              Padding(
                padding: EdgeInsets.only(bottom: compact ? 16 : 24, top: 8),
                child: SmoothPageIndicator(
                  controller: _pageController,
                  count: 5,
                  effect: const ExpandingDotsEffect(
                    activeDotColor: _onboardingAccent,
                    dotColor: Colors.white24,
                    dotHeight: 7,
                    dotWidth: 7,
                    expansionFactor: 3,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    return PopScope(
      canPop: _currentPage == 0 && !_isFinishing,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop && !_isFinishing) _previous();
      },
      child: screen,
    );
  }
}

class _OnboardingBadge extends StatelessWidget {
  final IconData icon;
  final Color color;
  final double size;

  const _OnboardingBadge({
    required this.icon,
    required this.color,
    this.size = 64,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: RadialGradient(
          colors: [
            color.withValues(alpha: 0.28),
            color.withValues(alpha: 0.08),
          ],
        ),
        border: Border.all(color: color.withValues(alpha: 0.35)),
        boxShadow: [
          BoxShadow(
            color: color.withValues(alpha: 0.2),
            blurRadius: 24,
            spreadRadius: 2,
          ),
        ],
      ),
      child: Icon(icon, size: size * 0.44, color: color),
    );
  }
}

// ── Onboarding Pages ─────────────────────────────────────────────────────────

class _WelcomePage extends StatelessWidget {
  final VoidCallback onNext;
  const _WelcomePage({required this.onNext});

  @override
  Widget build(BuildContext context) {
    final compact =
        LunaTokens.isCompactHeight(context) || LunaTokens.isLargeText(context);
    final superTight =
        LunaTokens.isCompactHeight(context) && LunaTokens.isLargeText(context);
    final gutter = LunaTokens.pageGutter(context);

    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        padding: EdgeInsets.symmetric(
          horizontal: gutter + 4,
          vertical: superTight ? 8 : 16,
        ),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minHeight: (constraints.maxHeight - (superTight ? 16 : 32))
                .clamp(0.0, double.infinity),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              _OnboardingBadge(
                icon: Icons.nights_stay_rounded,
                color: const Color(0xFFCBB8F6),
                size: superTight ? 42 : (compact ? 64 : 82),
              ).animate().scale(duration: 380.ms, curve: Curves.easeOutBack),
              SizedBox(height: superTight ? 8 : (compact ? 18 : 28)),
              Text(
                'Hi, I\'m Luna',
                textAlign: TextAlign.center,
                style: LunaTypography.displaySerif(
                  Colors.white,
                  fontSize: superTight ? 26 : (compact ? 34 : 40),
                ),
              ).animate().fadeIn(delay: 80.ms, duration: 280.ms),
              SizedBox(height: superTight ? 6 : 12),
              Text(
                'I\'m about to become your favourite app.',
                textAlign: TextAlign.center,
                style: LunaTypography.body(
                  Colors.white.withValues(alpha: 0.78),
                  fontSize: superTight ? 13 : (compact ? 15 : 16.5),
                  fontWeight: FontWeight.w500,
                  height: 1.32,
                ),
              ).animate().fadeIn(delay: 140.ms, duration: 280.ms),
              SizedBox(height: superTight ? 4 : 10),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 360),
                child: Text(
                  'I\'ll learn your cycle, understand your moods, and show up for you at the right moments with science and warmth.',
                  textAlign: TextAlign.center,
                  style: LunaTypography.body(
                    Colors.white.withValues(alpha: 0.6),
                    fontSize: superTight ? 11.5 : (compact ? 13.5 : 14.5),
                    height: superTight ? 1.32 : 1.55,
                  ),
                ),
              ).animate().fadeIn(delay: 200.ms, duration: 280.ms),
              SizedBox(height: superTight ? 12 : (compact ? 24 : 40)),
              _LunaButton(label: 'Let\'s begin', onTap: onNext),
            ],
          ),
        ),
      ),
    );
  }
}

class _NamePage extends StatelessWidget {
  final TextEditingController controller;
  final VoidCallback onNext;
  const _NamePage({required this.controller, required this.onNext});

  @override
  Widget build(BuildContext context) {
    final compact =
        LunaTokens.isCompactHeight(context) || LunaTokens.isLargeText(context);
    final gutter = LunaTokens.pageGutter(context);

    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: EdgeInsets.symmetric(horizontal: gutter + 4, vertical: 16),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minHeight: (constraints.maxHeight - 32).clamp(0.0, double.infinity),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _OnboardingBadge(
                icon: Icons.auto_awesome_rounded,
                color: const Color(0xFFCBB8F6),
                size: compact ? 52 : 60,
              ),
              SizedBox(height: compact ? 16 : 20),
              Text(
                'What should I call you?',
                style: LunaTypography.displaySerif(
                  Colors.white,
                  fontSize: compact ? 28 : 34,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'Just your first name. It stays safely on your phone.',
                style: LunaTypography.body(
                  Colors.white.withValues(alpha: 0.62),
                  fontSize: compact ? 13.5 : 14.5,
                ),
              ),
              SizedBox(height: compact ? 22 : 28),
              TextField(
                controller: controller,
                autofocus: true,
                textCapitalization: TextCapitalization.words,
                style: LunaTypography.body(
                  Colors.white,
                  fontSize: 17,
                  fontWeight: FontWeight.w500,
                ),
                decoration: InputDecoration(
                  filled: true,
                  fillColor: const Color(0xFF1E1530),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(16),
                    borderSide: BorderSide(
                      color: Colors.white.withValues(alpha: 0.08),
                    ),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(16),
                    borderSide: BorderSide(
                      color: Colors.white.withValues(alpha: 0.08),
                    ),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(16),
                    borderSide: const BorderSide(
                      color: Color(0xFF9B84D4),
                      width: 1.5,
                    ),
                  ),
                  hintText: 'Your first name...',
                  hintStyle: LunaTypography.body(
                    Colors.white.withValues(alpha: 0.45),
                    fontSize: 15.5,
                  ),
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 18,
                    vertical: 16,
                  ),
                ),
                onSubmitted: (_) {
                  FocusScope.of(context).unfocus();
                  Future.delayed(const Duration(milliseconds: 180), onNext);
                },
              ),
              SizedBox(height: compact ? 22 : 30),
              _LunaButton(
                label: 'Continue',
                onTap: () {
                  FocusScope.of(context).unfocus();
                  Future.delayed(const Duration(milliseconds: 180), onNext);
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CycleLengthPage extends StatelessWidget {
  final int cycleLength;
  final int periodLength;
  final bool cycleLengthUnknown;
  final bool periodLengthUnknown;
  final ValueChanged<int> onCycleChanged;
  final ValueChanged<int> onPeriodChanged;
  final ValueChanged<bool> onCycleUnknownChanged;
  final ValueChanged<bool> onPeriodUnknownChanged;
  final VoidCallback onNext;

  const _CycleLengthPage({
    required this.cycleLength,
    required this.periodLength,
    required this.cycleLengthUnknown,
    required this.periodLengthUnknown,
    required this.onCycleChanged,
    required this.onPeriodChanged,
    required this.onCycleUnknownChanged,
    required this.onPeriodUnknownChanged,
    required this.onNext,
  });

  @override
  Widget build(BuildContext context) {
    const cyclePresets = [21, 24, 28, 30, 35];
    const periodPresets = [3, 4, 5, 6, 7];
    final size = MediaQuery.sizeOf(context);
    final compact = LunaTokens.isCompactWidth(context) ||
        LunaTokens.isCompactHeight(context) ||
        LunaTokens.isLargeText(context) ||
        size.height < 780;
    final tight = size.height < 880 || compact;
    final gutter = LunaTokens.pageGutter(context);

    return SingleChildScrollView(
      physics: const BouncingScrollPhysics(),
      padding: EdgeInsets.fromLTRB(
        gutter,
        tight ? 2 : 8,
        gutter,
        tight ? 12 : 18,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (!tight) ...[
            const _OnboardingBadge(
              icon: Icons.timelapse_rounded,
              color: Color(0xFFCBB8F6),
              size: 40,
            ),
            const SizedBox(height: 8),
          ],
          Text(
            'Tell me about your cycle',
            style: LunaTypography.displaySerif(
              Colors.white,
              fontSize: compact ? 24 : 27,
              height: 1.08,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            'Luna personalizes every phase and body insight around your rhythm.',
            style: LunaTypography.body(
              Colors.white.withValues(alpha: 0.62),
              fontSize: 12.5,
              height: 1.35,
            ),
          ),
          SizedBox(height: tight ? 10 : 14),

          // ── Section 1: Cycle Length Card ───────────────────────────
          _RhythmSectionCard(
            eyebrow: 'CYCLE RHYTHM',
            icon: Icons.repeat_rounded,
            accentColor: const Color(0xFF9B84D4),
            badgeText: cycleLengthUnknown
                ? 'Auto-calibrating'
                : (cycleLength == 28
                    ? 'Typical · 4 weeks'
                    : 'Every ${(cycleLength / 7).toStringAsFixed(1)} weeks'),
            unknown: cycleLengthUnknown,
            valueLabel: cycleLengthUnknown ? '~28' : '$cycleLength',
            unitLabel: cycleLengthUnknown
                ? 'calibrating baseline'
                : 'days between periods',
            canDecrement: !cycleLengthUnknown && cycleLength > 21,
            canIncrement: !cycleLengthUnknown && cycleLength < 45,
            onDecrement: () {
              if (cycleLengthUnknown) {
                onCycleUnknownChanged(false);
                onCycleChanged(27);
              } else if (cycleLength > 21) {
                onCycleChanged(cycleLength - 1);
              }
            },
            onIncrement: () {
              if (cycleLengthUnknown) {
                onCycleUnknownChanged(false);
                onCycleChanged(29);
              } else if (cycleLength < 45) {
                onCycleChanged(cycleLength + 1);
              }
            },
            presets: cyclePresets,
            selectedValue: cycleLength,
            onSelectPreset: (days) {
              onCycleUnknownChanged(false);
              onCycleChanged(days);
            },
            unknownLabel: cycleLengthUnknown
                ? 'Not sure: Luna will learn and calibrate'
                : 'I am not sure yet, let Luna learn my pattern',
            onToggleUnknown: () {
              if (cycleLengthUnknown) {
                onCycleUnknownChanged(false);
                onCycleChanged(28);
              } else {
                onCycleUnknownChanged(true);
                onCycleChanged(28);
              }
            },
          ),
          SizedBox(height: tight ? 8 : 12),

          // ── Section 2: Period Duration Card ────────────────────────
          _RhythmSectionCard(
            eyebrow: 'PERIOD DURATION',
            icon: Icons.water_drop_rounded,
            accentColor: _onboardingRose,
            badgeText: periodLengthUnknown
                ? 'Auto-calibrating'
                : (periodLength == 5 ? 'Typical · 5 days' : '$periodLength days flow'),
            unknown: periodLengthUnknown,
            valueLabel: periodLengthUnknown ? '~5' : '$periodLength',
            unitLabel: periodLengthUnknown
                ? 'calibrating baseline'
                : 'days of bleeding',
            canDecrement: !periodLengthUnknown && periodLength > 2,
            canIncrement: !periodLengthUnknown && periodLength < 10,
            onDecrement: () {
              if (periodLengthUnknown) {
                onPeriodUnknownChanged(false);
                onPeriodChanged(4);
              } else if (periodLength > 2) {
                onPeriodChanged(periodLength - 1);
              }
            },
            onIncrement: () {
              if (periodLengthUnknown) {
                onPeriodUnknownChanged(false);
                onPeriodChanged(6);
              } else if (periodLength < 10) {
                onPeriodChanged(periodLength + 1);
              }
            },
            presets: periodPresets,
            selectedValue: periodLength,
            onSelectPreset: (days) {
              onPeriodUnknownChanged(false);
              onPeriodChanged(days);
            },
            unknownLabel: periodLengthUnknown
                ? 'Not sure: use 5-day baseline'
                : 'I am not sure yet, let Luna calibrate',
            onToggleUnknown: () {
              if (periodLengthUnknown) {
                onPeriodUnknownChanged(false);
                onPeriodChanged(5);
              } else {
                onPeriodUnknownChanged(true);
                onPeriodChanged(5);
              }
            },
          ),
          SizedBox(height: tight ? 12 : 16),
          _LunaButton(label: 'Continue', onTap: onNext),
        ],
      ),
    );
  }
}

class _RhythmSectionCard extends StatelessWidget {
  final String eyebrow;
  final IconData icon;
  final Color accentColor;
  final String badgeText;
  final bool unknown;
  final String valueLabel;
  final String unitLabel;
  final bool canDecrement;
  final bool canIncrement;
  final VoidCallback onDecrement;
  final VoidCallback onIncrement;
  final List<int> presets;
  final int selectedValue;
  final ValueChanged<int> onSelectPreset;
  final String unknownLabel;
  final VoidCallback onToggleUnknown;

  const _RhythmSectionCard({
    required this.eyebrow,
    required this.icon,
    required this.accentColor,
    required this.badgeText,
    required this.unknown,
    required this.valueLabel,
    required this.unitLabel,
    required this.canDecrement,
    required this.canIncrement,
    required this.onDecrement,
    required this.onIncrement,
    required this.presets,
    required this.selectedValue,
    required this.onSelectPreset,
    required this.unknownLabel,
    required this.onToggleUnknown,
  });

  @override
  Widget build(BuildContext context) {
    final compact = LunaTokens.isCompactWidth(context) ||
        LunaTokens.isCompactHeight(context) ||
        MediaQuery.sizeOf(context).height < 780;
    final largeText = LunaTokens.isLargeText(context);

    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 14 : 16,
        vertical: compact ? 12 : 14,
      ),
      decoration: BoxDecoration(
        color: _onboardingSurface,
        borderRadius: BorderRadius.circular(LunaTokens.radiusCard),
        border: Border.all(
          color: unknown
              ? accentColor.withValues(alpha: 0.16)
              : accentColor.withValues(alpha: 0.28),
          width: 1.1,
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
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(icon, size: 14, color: accentColor),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        eyebrow,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: LunaTypography.eyebrow(
                          accentColor,
                          fontSize: 10.5,
                          letterSpacing: 0.9,
                        ),
                      ),
                    ),
                  ],
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: accentColor.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    badgeText,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: LunaTypography.label(
                      accentColor,
                      fontSize: 10.5,
                      fontWeight: FontWeight.w600,
                    ).copyWith(fontFeatures: LunaTypography.liningDigits),
                  ),
                ),
              ],
            ),
          ),
          SizedBox(height: compact ? 10 : 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              _StepButton(
                icon: Icons.remove_rounded,
                enabled: canDecrement,
                accentColor: accentColor,
                onTap: onDecrement,
              ),
              SizedBox(width: compact ? 14 : 20),
              Expanded(
                child: Column(
                  children: [
                    Text(
                      valueLabel,
                      textAlign: TextAlign.center,
                      style: LunaTypography.displaySerif(
                        Colors.white,
                        fontSize: compact ? 34 : 38,
                        height: 1.0,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      unitLabel,
                      textAlign: TextAlign.center,
                      style: LunaTypography.body(
                        Colors.white.withValues(alpha: 0.6),
                        fontSize: 11.5,
                        fontWeight: FontWeight.w500,
                        height: 1.25,
                      ),
                    ),
                  ],
                ),
              ),
              SizedBox(width: compact ? 14 : 20),
              _StepButton(
                icon: Icons.add_rounded,
                enabled: canIncrement,
                accentColor: accentColor,
                onTap: onIncrement,
              ),
            ],
          ),
          SizedBox(height: compact ? 10 : 12),
          if (largeText)
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final days in presets) _buildPresetChip(days),
              ],
            )
          else
            Row(
              children: [
                for (int i = 0; i < presets.length; i++) ...[
                  if (i > 0) const SizedBox(width: 6),
                  Expanded(
                    child: _buildPresetChip(presets[i], expandWidth: true),
                  ),
                ],
              ],
            ),
          SizedBox(height: compact ? 10 : 12),
          Material(
            color: unknown
                ? accentColor.withValues(alpha: 0.14)
                : Colors.white.withValues(alpha: 0.03),
            borderRadius: BorderRadius.circular(12),
            child: InkWell(
              onTap: onToggleUnknown,
              borderRadius: BorderRadius.circular(12),
              child: Container(
                padding: EdgeInsets.symmetric(
                  horizontal: 11,
                  vertical: compact ? 9 : 10,
                ),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: unknown
                        ? accentColor.withValues(alpha: 0.42)
                        : Colors.white.withValues(alpha: 0.08),
                  ),
                ),
                child: Row(
                  children: [
                    Icon(
                      unknown
                          ? Icons.check_circle_rounded
                          : Icons.radio_button_unchecked_rounded,
                      size: 16,
                      color: unknown
                          ? accentColor
                          : Colors.white.withValues(alpha: 0.45),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        unknownLabel,
                        style: LunaTypography.body(
                          unknown
                              ? Colors.white
                              : Colors.white.withValues(alpha: 0.72),
                          fontSize: 12,
                          fontWeight: unknown ? FontWeight.w600 : FontWeight.w500,
                          height: 1.3,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPresetChip(int days, {bool expandWidth = false}) {
    final isSelected = !unknown && selectedValue == days;
    return Material(
      color: isSelected ? accentColor : const Color(0xFF221733),
      borderRadius: BorderRadius.circular(11),
      child: InkWell(
        onTap: () => onSelectPreset(days),
        borderRadius: BorderRadius.circular(11),
        child: Container(
          alignment: expandWidth ? Alignment.center : null,
          padding: EdgeInsets.symmetric(
            horizontal: expandWidth ? 4 : 10,
            vertical: 7,
          ),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(11),
            border: Border.all(
              color: isSelected
                  ? accentColor
                  : Colors.white.withValues(alpha: 0.09),
            ),
          ),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              '$days days',
              maxLines: 1,
              style: LunaTypography.label(
                isSelected
                    ? Colors.white
                    : Colors.white.withValues(alpha: 0.78),
                fontSize: 11.5,
                fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
              ).copyWith(fontFeatures: LunaTypography.liningDigits),
            ),
          ),
        ),
      ),
    );
  }
}

class _StepButton extends StatelessWidget {
  final IconData icon;
  final bool enabled;
  final Color accentColor;
  final VoidCallback onTap;

  const _StepButton({
    required this.icon,
    required this.enabled,
    required this.accentColor,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: enabled
          ? accentColor.withValues(alpha: 0.16)
          : Colors.white.withValues(alpha: 0.03),
      shape: const CircleBorder(),
      child: InkWell(
        onTap: enabled ? onTap : null,
        customBorder: const CircleBorder(),
        child: Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(
              color: enabled
                  ? accentColor.withValues(alpha: 0.38)
                  : Colors.white.withValues(alpha: 0.08),
            ),
          ),
          child: Center(
            child: Icon(
              icon,
              size: 20,
              color: enabled ? accentColor : Colors.white24,
            ),
          ),
        ),
      ),
    );
  }
}

class _LastPeriodPage extends StatelessWidget {
  final DateTime? selectedDate;
  final ValueChanged<DateTime> onDateSelected;
  final VoidCallback onNext;

  const _LastPeriodPage({
    required this.selectedDate,
    required this.onDateSelected,
    required this.onNext,
  });

  @override
  Widget build(BuildContext context) {
    final compact =
        LunaTokens.isCompactHeight(context) || LunaTokens.isLargeText(context);
    final gutter = LunaTokens.pageGutter(context);

    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        padding: EdgeInsets.symmetric(horizontal: gutter + 4, vertical: 16),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minHeight: (constraints.maxHeight - 32).clamp(0.0, double.infinity),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _OnboardingBadge(
                icon: Icons.water_drop_rounded,
                color: _onboardingRose,
                size: compact ? 52 : 60,
              ),
              SizedBox(height: compact ? 16 : 22),
              Text(
                'When did your last period start?',
                style: LunaTypography.displaySerif(
                  Colors.white,
                  fontSize: compact ? 28 : 34,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'This helps me place where you are in your cycle right now.',
                style: LunaTypography.body(
                  Colors.white.withValues(alpha: 0.62),
                  fontSize: compact ? 13.5 : 14.5,
                  height: 1.5,
                ),
              ),
              SizedBox(height: compact ? 24 : 34),
              Material(
                color: const Color(0xFF1E1530),
                borderRadius: BorderRadius.circular(LunaTokens.radiusCard),
                child: InkWell(
                  borderRadius: BorderRadius.circular(LunaTokens.radiusCard),
                  onTap: () async {
                    final now = DateTime.now();
                    final picked = await showDatePicker(
                      context: context,
                      initialDate: selectedDate ?? now,
                      firstDate:
                          DateTime(now.year, now.month, now.day).addCalendarDays(-60),
                      lastDate: now,
                      builder: (context, child) {
                        return Theme(
                          data: Theme.of(context).copyWith(
                            colorScheme: const ColorScheme.dark(
                              primary: _onboardingAccent,
                              surface: Color(0xFF1E1530),
                            ),
                          ),
                          child: child!,
                        );
                      },
                    );
                    if (picked != null) onDateSelected(picked);
                  },
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 18,
                      vertical: 18,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(LunaTokens.radiusCard),
                      border: Border.all(
                        color: selectedDate != null
                            ? _onboardingAccent
                            : Colors.white.withValues(alpha: 0.1),
                        width: 1.3,
                      ),
                    ),
                    child: Row(
                      children: [
                        const Icon(
                          Icons.calendar_today_rounded,
                          color: Color(0xFFCBB8F6),
                          size: 19,
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Text(
                            selectedDate != null
                                ? '${selectedDate!.day}/${selectedDate!.month}/${selectedDate!.year}'
                                : 'Tap to choose date',
                            style: LunaTypography.body(
                              selectedDate != null
                                  ? Colors.white
                                  : Colors.white.withValues(alpha: 0.56),
                              fontSize: 15.5,
                              fontWeight: FontWeight.w500,
                            ).copyWith(fontFeatures: LunaTypography.liningDigits),
                          ),
                        ),
                        Icon(
                          Icons.chevron_right_rounded,
                          size: 20,
                          color: Colors.white.withValues(alpha: 0.48),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              TextButton(
                onPressed: onNext,
                child: Text(
                  'Not sure? Skip for now',
                  style: LunaTypography.label(
                    Colors.white.withValues(alpha: 0.62),
                    fontSize: 13.5,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
              SizedBox(height: compact ? 18 : 26),
              _LunaButton(label: 'Continue', onTap: onNext),
            ],
          ),
        ),
      ),
    );
  }
}

class _ReadyPage extends StatelessWidget {
  final VoidCallback onNext;
  final bool isLoading;
  const _ReadyPage({required this.onNext, this.isLoading = false});

  @override
  Widget build(BuildContext context) {
    final compact =
        LunaTokens.isCompactHeight(context) || LunaTokens.isLargeText(context);
    final superTight =
        LunaTokens.isCompactHeight(context) && LunaTokens.isLargeText(context);
    final gutter = LunaTokens.pageGutter(context);

    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        padding: EdgeInsets.symmetric(
          horizontal: gutter + 4,
          vertical: superTight ? 8 : 16,
        ),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minHeight: (constraints.maxHeight - (superTight ? 16 : 32))
                .clamp(0.0, double.infinity),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              _OnboardingBadge(
                icon: Icons.spa_rounded,
                color: const Color(0xFFCBB8F6),
                size: superTight ? 52 : (compact ? 64 : 82),
              ).animate().scale(duration: 380.ms, curve: Curves.easeOutBack),
              SizedBox(height: superTight ? 14 : (compact ? 20 : 30)),
              Text(
                'You\'re all set',
                textAlign: TextAlign.center,
                style: LunaTypography.displaySerif(
                  Colors.white,
                  fontSize: superTight ? 28 : (compact ? 34 : 40),
                ),
              ).animate().fadeIn(delay: 80.ms, duration: 280.ms),
              SizedBox(height: superTight ? 10 : 14),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 360),
                child: Text(
                  'Luna is ready to be your companion. I\'ll learn your patterns, celebrate your good days, and support you through the hard ones.',
                  textAlign: TextAlign.center,
                  style: LunaTypography.body(
                    Colors.white.withValues(alpha: 0.72),
                    fontSize: superTight ? 13 : (compact ? 14 : 15.5),
                    height: superTight ? 1.45 : 1.6,
                  ),
                ),
              ).animate().fadeIn(delay: 140.ms, duration: 280.ms),
              SizedBox(height: superTight ? 18 : (compact ? 26 : 44)),
              _LunaButton(
                label: 'Meet Luna',
                onTap: onNext,
                isLoading: isLoading,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _LunaButton extends StatelessWidget {
  final String label;
  final VoidCallback onTap;
  final bool isLoading;
  const _LunaButton({
    required this.label,
    required this.onTap,
    this.isLoading = false,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: double.infinity,
      child: ElevatedButton(
        onPressed: isLoading ? null : onTap,
        style: ElevatedButton.styleFrom(
          backgroundColor: _onboardingAccent,
          foregroundColor: Colors.white,
          disabledBackgroundColor: _onboardingAccent.withValues(alpha: 0.6),
          minimumSize: const Size.fromHeight(52),
          padding: const EdgeInsets.symmetric(vertical: 15, horizontal: 20),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(LunaTokens.radiusButton),
          ),
          elevation: 0,
        ),
        child: isLoading
            ? const SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(
                  strokeWidth: 2.2,
                  valueColor: AlwaysStoppedAnimation<Color>(Colors.white),
                ),
              )
            : Text(
                label,
                style: LunaTypography.label(
                  Colors.white,
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                ),
              ),
      ),
    );
  }
}
