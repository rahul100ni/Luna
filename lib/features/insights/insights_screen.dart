import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';

import '../../core/constants/phase_constants.dart';
import '../../core/models/log_entry.dart';
import '../../core/models/period_entry.dart';
import '../../core/models/user_profile.dart';
import '../../core/providers/cycle_provider.dart';
import '../../core/providers/theme_provider.dart';
import '../../core/services/cycle_engine.dart';
import '../../core/services/pattern_analysis_service.dart';
import '../../core/theme/luna_tokens.dart';
import '../../shared/widgets/bottom_nav.dart';
import '../../shared/widgets/luna_dialogs.dart';

String _monthName(int m) {
  const months = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'
  ];
  if (m >= 1 && m <= 12) return months[m - 1];
  return '';
}

class InsightsScreen extends ConsumerStatefulWidget {
  const InsightsScreen({super.key});

  @override
  ConsumerState<InsightsScreen> createState() => _InsightsScreenState();
}

class _InsightsScreenState extends ConsumerState<InsightsScreen> {
  late final ScrollController _scrollController =
      LunaScrollMemory.attachController('insights_scroll', context: context);

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = ref.watch(phaseColorsProvider);
    final logs = ref.watch(logEntriesProvider);
    final profile = ref.watch(profileProvider);
    final cycleState = ref.watch(cycleStateProvider);
    final todayEntry = ref.watch(todayLogProvider);
    final currentPhase = ref.watch(currentPhaseProvider);
    final patternProfile = ref.watch(patternProfileProvider);
    final gutter = LunaTokens.pageGutter(context);
    final navClearance = LunaTokens.navBottomClearance(context);
    final topInset = MediaQuery.paddingOf(context).top;

    return BackButtonListener(
      onBackButtonPressed: () async {
        if (context.canPop()) {
          context.pop();
        } else {
          context.go('/home');
        }
        return true;
      },
      child: Scaffold(
      backgroundColor: colors.background,
      body: Stack(
        children: [
          // Ambient luxury glow
          Positioned(
            top: -70,
            right: -50,
            child: Container(
              width: 260,
              height: 260,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: RadialGradient(
                  colors: [
                    colors.primary.withValues(alpha: 0.14),
                    Colors.transparent,
                  ],
                ),
              ),
            ),
          ),
          Positioned(
            top: 240,
            left: -80,
            child: Container(
              width: 220,
              height: 220,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: RadialGradient(
                  colors: [
                    colors.accent.withValues(alpha: 0.08),
                    Colors.transparent,
                  ],
                ),
              ),
            ),
          ),

          SafeArea(
            bottom: false,
            child: ListView(
              controller: _scrollController,
              padding: EdgeInsets.fromLTRB(
                gutter,
                14,
                gutter,
                navClearance,
              ),
              children: [
                // Top App Bar / Header
                _InsightsHeader(
                  colors: colors,
                  cycleState: cycleState,
                  profile: profile,
                  currentPhase: currentPhase,
                ),
                const SizedBox(height: 18),

                // 1. Cycle Architecture & Blueprint Card (Top Placement)
                _CycleBlueprintCard(
                  colors: colors,
                  profile: profile,
                  cycleState: cycleState,
                  currentPhase: currentPhase,
                ),
                const SizedBox(height: 16),

                // 2. Daily Check-in Card (Today's Biological Pulse)
                _TodayPulseCard(
                  colors: colors,
                  todayEntry: todayEntry,
                  cycleState: cycleState,
                  currentPhase: currentPhase,
                ),
                const SizedBox(height: 16),

                // 3. What Your Check-ins Actually Show (real records & explicit timeframes)
                _PhaseIntelligenceSection(
                  colors: colors,
                  logs: logs,
                  currentPhase: currentPhase,
                  cycleState: cycleState,
                ),
                const SizedBox(height: 16),

                // 4. 7-Day Energy Rhythm (Hidden if no energy logged this week)
                _EnergyRhythmCard(
                  colors: colors,
                  logs: logs,
                  profile: profile,
                  currentPhase: currentPhase,
                ),
                const SizedBox(height: 16),

                // 5. Emotional Climate & Mood Trends
                _MoodClimateCard(
                  colors: colors,
                  logs: logs,
                  cycleState: cycleState,
                  currentPhase: currentPhase,
                ),
                const SizedBox(height: 16),

                // 6. Symptom Watchlist & Logged History
                _SymptomsSection(
                  colors: colors,
                  logs: logs,
                  currentPhase: currentPhase,
                  cycleState: cycleState,
                ),
                const SizedBox(height: 16),

                // 7. Pattern Intelligence (Personal Biomarker Discoveries)
                if (ref.watch(hasCycleAnchorProvider) && (cycleState?.dayOfCycle ?? 0) > 0) ...[
                  _DiscoveredPatternsCard(
                    colors: colors,
                    patternProfile: patternProfile,
                  ),
                  const SizedBox(height: 16),
                ],

                // 8. Cycle & Period History
                _PeriodHistorySection(
                  colors: colors,
                  profile: profile,
                ),
                const SizedBox(height: 20),
              ],
            ),
          ),

          if (topInset > 0)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              height: topInset + 20,
              child: IgnorePointer(
                child: Container(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      stops: const [0.0, 0.72, 1.0],
                      colors: [
                        colors.background,
                        colors.background.withValues(alpha: 0.72),
                        Colors.transparent,
                      ],
                    ),
                  ),
                ),
              ),
            ),

          // Floating Navigation Bar
          const Positioned(
            bottom: 0,
            left: 0,
            right: 0,
            child: LunaBottomNav(currentIndex: 4),
          ),
        ],
      ),
    ),
  );
}
}

// ─────────────────────────────────────────────────────────────────────────────
// HEADER
// ─────────────────────────────────────────────────────────────────────────────
class _InsightsHeader extends ConsumerWidget {
  final PhaseColors colors;
  final CycleState? cycleState;
  final UserProfile? profile;
  final CyclePhase currentPhase;

  const _InsightsHeader({
    required this.colors,
    required this.cycleState,
    required this.profile,
    required this.currentPhase,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final phaseInfo = PhaseConstants.getPhaseInfo(currentPhase);
    final isCycleUnknown = ref.watch(isCycleLengthUnknownProvider);
    final hasCycleStarted =
        ref.watch(hasCycleAnchorProvider) && cycleState != null && cycleState!.dayOfCycle > 0;
    final compactW = LunaTokens.isCompactWidth(context);
    final largeText = LunaTokens.isLargeText(context);

    final statusCopy = hasCycleStarted
        ? (cycleState!.isPhaseCalibrating
            ? 'Day ${cycleState!.dayOfCycle} · Calibrating'
            : isCycleUnknown
                ? '${phaseInfo.name} Phase · Day ${cycleState!.dayOfCycle} · Calibrating'
                : '${phaseInfo.name} Phase · Day ${cycleState!.dayOfCycle} of ${profile?.averageCycleLength ?? 28}')
        : (isCycleUnknown
            ? 'No cycle logged · Learning rhythm'
            : 'No cycle logged · ${profile?.averageCycleLength ?? 28}-day baseline');

    final logBtn = InkWell(
      onTap: () => context.push('/log'),
      borderRadius: BorderRadius.circular(LunaTokens.radiusPill),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 7.5),
        decoration: BoxDecoration(
          color: colors.primary.withValues(alpha: 0.16),
          borderRadius: BorderRadius.circular(LunaTokens.radiusPill),
          border: Border.all(
            color: colors.primary.withValues(alpha: 0.34),
            width: 1,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.edit_note_rounded, size: 15.5, color: colors.accent),
            const SizedBox(width: 5),
            Text(
              'Log Day',
              style: LunaTypography.label(
                colors.accent,
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    );

    final statusRow = Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Container(
          width: 7,
          height: 7,
          decoration: BoxDecoration(
            color: hasCycleStarted
                ? colors.accent
                : colors.onSurface.withValues(alpha: 0.45),
            shape: BoxShape.circle,
          ),
        ),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            statusCopy,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: LunaTypography.label(
              colors.onSurface.withValues(alpha: 0.58),
              fontSize: 12,
              fontWeight: FontWeight.w500,
              height: 1.3,
            ),
          ),
        ),
      ],
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              child: Text(
                'Cycle Insights',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: LunaTypography.displaySerif(
                  colors.onSurface,
                  fontSize: (compactW || largeText) ? 25 : 29,
                  height: 1.06,
                ),
              ),
            ),
            const SizedBox(width: 10),
            logBtn,
          ],
        ),
        const SizedBox(height: 5),
        statusRow,
      ],
    ).lunaEntrance(
      context,
      play: LunaMotion.claimFirstEntrance(context, 'insights'),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// 1. CYCLE BLUEPRINT & ARCHITECTURE CARD
// ─────────────────────────────────────────────────────────────────────────────
class _CycleBlueprintCard extends ConsumerWidget {
  final PhaseColors colors;
  final UserProfile? profile;
  final CycleState? cycleState;
  final CyclePhase currentPhase;

  const _CycleBlueprintCard({
    required this.colors,
    required this.profile,
    required this.cycleState,
    required this.currentPhase,
  });

  void _showPhaseDetails(BuildContext context, CyclePhase phase) {
    final info = PhaseConstants.getPhaseInfo(phase);
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (ctx) => Container(
        decoration: BoxDecoration(
          color: colors.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(LunaTokens.radiusHero)),
          border: Border.all(color: colors.onSurface.withValues(alpha: 0.08)),
        ),
        child: SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(22, 16, 22, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(
                      color: colors.onSurface.withValues(alpha: 0.2),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                const SizedBox(height: 18),
                Row(
                  children: [
                    Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: info.colors.primary.withValues(alpha: 0.18),
                        border: Border.all(color: info.colors.accent.withValues(alpha: 0.4)),
                      ),
                      child: Center(
                        child: Container(
                          width: 12,
                          height: 12,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: info.colors.accent,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${info.name} Phase',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: LunaTypography.displaySerif(
                              colors.onSurface,
                              fontSize: 24,
                              height: 1.08,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            info.tagline,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: LunaTypography.label(
                              colors.accent,
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Text(
                  info.scienceBody,
                  style: LunaTypography.body(
                    colors.onSurface.withValues(alpha: 0.82),
                    fontSize: 13,
                    height: 1.55,
                  ),
                ),
                const SizedBox(height: 18),
                Text(
                  'Optimal Nutrition Focus',
                  style: LunaTypography.label(
                    colors.onSurface,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: info.eatThis.take(3).map((e) {
                    return Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                      decoration: BoxDecoration(
                        color: colors.primary.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Text(
                        e,
                        style: LunaTypography.body(
                          colors.onSurface.withValues(alpha: 0.85),
                          fontSize: 11.5,
                          height: 1.35,
                        ),
                      ),
                    );
                  }).toList(),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cycleLen = profile?.averageCycleLength ?? 28;
    final periodLen = profile?.averagePeriodLength ?? 5;
    final hasCycle = ref.watch(hasCycleAnchorProvider) && cycleState != null;
    final dayNum = hasCycle ? cycleState!.dayOfCycle : 0;
    final isUnknown = ref.watch(isCycleLengthUnknownProvider);
    final isPeriodUnknown = ref.watch(isPeriodLengthUnknownProvider);
    final drift = ref.watch(cycleBaselineDriftProvider);

    String nextPeriodText;
    String nextPeriodSub;
    if (hasCycle && isUnknown) {
      nextPeriodText = 'Learning';
      nextPeriodSub = 'More history needed';
    } else if (hasCycle) {
      final daysLeft = cycleState!.daysUntilNextPeriod;
      if (daysLeft > 0) {
        nextPeriodText = 'In $daysLeft days';
        nextPeriodSub = 'Est. ${_monthName(cycleState!.nextPeriodDate!.month)} ${cycleState!.nextPeriodDate!.day}';
      } else if (daysLeft == 0) {
        nextPeriodText = 'Expected Today';
        nextPeriodSub = 'Estimate only';
      } else if (daysLeft.abs() <= 5) {
        nextPeriodText = '${daysLeft.abs()}d past est.';
        nextPeriodSub = 'Normal variation';
      } else {
        nextPeriodText = 'Day $dayNum';
        nextPeriodSub = 'Unfolding rhythm';
      }
    } else {
      nextPeriodText = 'Ready';
      nextPeriodSub = 'Tap to record';
    }

    final isCalibrating = cycleState?.isPhaseCalibrating ?? false;
    final showPhaseBlueprint = hasCycle && !isUnknown && !isCalibrating;

    // Segment lengths derived directly from PhaseConstants.phaseFromDay via phaseRanges
    final ranges = PhaseConstants.phaseRanges(cycleLen, periodLength: periodLen);
    String fmtRange(CyclePhase p) {
      if (!hasCycle) return 'Tap to read';
      if (isUnknown && p != CyclePhase.menstrual) return 'Calibrating';
      final r = ranges[p];
      if (r == null) return '-';
      return r.$1 == r.$2 ? '${r.$1} d' : '${r.$1}-${r.$2} d';
    }
    int lenFor(CyclePhase p, int fallback) {
      final r = ranges[p];
      return r == null ? fallback : (r.$2 - r.$1 + 1);
    }
    final mDays = lenFor(CyclePhase.menstrual, periodLen);
    final fDays = lenFor(CyclePhase.follicular, 8);
    final oDays = lenFor(CyclePhase.ovulatory, 3);
    final lDays = lenFor(CyclePhase.earlyLuteal, 5) + lenFor(CyclePhase.lateLuteal, 7);
    final lutealStart = ranges[CyclePhase.earlyLuteal]?.$1 ??
        ranges[CyclePhase.lateLuteal]?.$1 ??
        cycleLen;

    final cardPad = LunaTokens.cardPadding(context);
    final compactW = LunaTokens.isCompactWidth(context);
    final largeText = LunaTokens.isLargeText(context);

    return Container(
      width: double.infinity,
      padding: EdgeInsets.all(cardPad),
      decoration: LunaTokens.cardSurface(colors, borderColor: colors.onSurface.withValues(alpha: 0.06)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 6,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                'Cycle Architecture',
                style: LunaTypography.cardTitle(colors.onSurface, fontSize: 20),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                decoration: BoxDecoration(
                  color: colors.accent.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(LunaTokens.radiusPill),
                ),
                child: Text(
                  hasCycle
                      ? (isUnknown ? 'Day $dayNum · Learning' : 'Day $dayNum of $cycleLen')
                      : 'Waiting to Learn',
                  style: LunaTypography.label(
                    colors.accent,
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                  ).copyWith(fontFeatures: LunaTypography.liningDigits),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),

          // 3 Metric Tiles: equal-height 3-column at standard widths, vertical stacked rows at compact/1.3x+
          if (compactW || largeText)
            Container(
              decoration: BoxDecoration(
                color: colors.onSurface.withValues(alpha: 0.035),
                borderRadius: BorderRadius.circular(LunaTokens.radiusInset),
                border: Border.all(color: colors.onSurface.withValues(alpha: 0.06)),
              ),
              child: Column(
                children: [
                  _MetricRowTile(
                    title: 'Cycle Length',
                    value: isUnknown
                        ? (hasCycle ? 'Calibrating' : 'Not set')
                        : '$cycleLen days',
                    subtitle: isUnknown
                        ? (hasCycle ? 'Learning rhythm' : 'Log to learn')
                        : 'Typical rhythm',
                    colors: colors,
                  ),
                  Divider(height: 1, thickness: 1, color: colors.onSurface.withValues(alpha: 0.06)),
                  _MetricRowTile(
                    title: 'Period Flow',
                    value: isPeriodUnknown
                        ? (hasCycle ? 'Calibrating' : 'Not set')
                        : '$periodLen days',
                    subtitle: isPeriodUnknown ? 'Observing flow' : 'Window length',
                    colors: colors,
                  ),
                  Divider(height: 1, thickness: 1, color: colors.onSurface.withValues(alpha: 0.06)),
                  _MetricRowTile(
                    title: 'Next Cycle',
                    value: nextPeriodText,
                    subtitle: nextPeriodSub,
                    colors: colors,
                    onTap: hasCycle ? null : () => context.push('/log'),
                  ),
                ],
              ),
            )
          else
            IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _MetricTile(
                    title: 'Cycle Length',
                    value: isUnknown
                        ? (hasCycle ? 'Calibrating' : 'Not set')
                        : '$cycleLen days',
                    subtitle: isUnknown
                        ? (hasCycle ? 'Learning rhythm' : 'Log to learn')
                        : 'Typical rhythm',
                    colors: colors,
                  ),
                  const SizedBox(width: 8),
                  _MetricTile(
                    title: 'Period Flow',
                    value: isPeriodUnknown
                        ? (hasCycle ? 'Calibrating' : 'Not set')
                        : '$periodLen days',
                    subtitle: isPeriodUnknown ? 'Observing flow' : 'Window length',
                    colors: colors,
                  ),
                  const SizedBox(width: 8),
                  _MetricTile(
                    title: 'Next Cycle',
                    value: nextPeriodText,
                    subtitle: nextPeriodSub,
                    colors: colors,
                    onTap: hasCycle ? null : () => context.push('/log'),
                  ),
                ],
              ),
            ),
          const SizedBox(height: 18),

          if (showPhaseBlueprint) ...[
            // Horizontal Phase Segmented Bar
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: SizedBox(
                height: 10,
                child: Row(
                  children: [
                    Expanded(
                      flex: mDays,
                      child: Container(
                        color: const Color(0xFFE07070),
                        margin: const EdgeInsets.only(right: 2),
                      ),
                    ),
                    Expanded(
                      flex: fDays,
                      child: Container(
                        color: const Color(0xFF4CAF87),
                        margin: const EdgeInsets.only(right: 2),
                      ),
                    ),
                    Expanded(
                      flex: oDays,
                      child: Container(
                        color: const Color(0xFFF2B43A),
                        margin: const EdgeInsets.only(right: 2),
                      ),
                    ),
                    Expanded(
                      flex: lDays,
                      child: Container(
                        color: const Color(0xFF9B84D4),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ] else ...[
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: Container(
                height: 8,
                width: double.infinity,
                color: colors.primary.withValues(alpha: 0.22),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              hasCycle
                  ? 'Luna is learning your rhythm before mapping phase durations. Tap any phase to explore the science:'
                  : 'No phase guesses yet. Log your period start date to map your cycle, or tap any phase below to read the science:',
              style: LunaTypography.body(
                colors.onSurface.withValues(alpha: 0.58),
                fontSize: 11.5,
                height: 1.4,
              ),
            ),
          ],
          const SizedBox(height: 12),

          // Interactive 4-Phase Chips (IntrinsicHeight 2x2 grid with crisp phase dots)
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: _PhasePill(
                    label: 'Menstrual',
                    range: fmtRange(CyclePhase.menstrual),
                    color: const Color(0xFFE07070),
                    colors: colors,
                    onTap: () => _showPhaseDetails(context, CyclePhase.menstrual),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _PhasePill(
                    label: 'Follicular',
                    range: fmtRange(CyclePhase.follicular),
                    color: const Color(0xFF4CAF87),
                    colors: colors,
                    onTap: () => _showPhaseDetails(context, CyclePhase.follicular),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: _PhasePill(
                    label: 'Ovulation',
                    range: fmtRange(CyclePhase.ovulatory),
                    color: const Color(0xFFF2B43A),
                    colors: colors,
                    onTap: () => _showPhaseDetails(context, CyclePhase.ovulatory),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _PhasePill(
                    label: 'Luteal',
                    range: !hasCycle
                        ? 'Tap to read'
                        : (isUnknown ? 'Calibrating' : '$lutealStart-$cycleLen d'),
                    color: const Color(0xFF9B84D4),
                    colors: colors,
                    onTap: () => _showPhaseDetails(context, CyclePhase.lateLuteal),
                  ),
                ),
              ],
            ),
          ),
          if (drift != null) ...[
            const SizedBox(height: 14),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: colors.accent.withValues(alpha: 0.09),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: colors.accent.withValues(alpha: 0.25)),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'Recent ${drift.cyclesAnalyzed} cycles averaged ${drift.suggestedBaseline}d vs your ${drift.currentBaseline}d setting.',
                      style: LunaTypography.body(
                        colors.onSurface.withValues(alpha: 0.78),
                        fontSize: 11.5,
                        height: 1.35,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  GestureDetector(
                    onTap: () => ref
                        .read(profileProvider.notifier)
                        .updateCycleLengths(cycleLength: drift.suggestedBaseline),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                      decoration: BoxDecoration(
                        color: colors.accent.withValues(alpha: 0.2),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        'Use ${drift.suggestedBaseline}d',
                        style: LunaTypography.label(
                          colors.accent,
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    ).lunaEntrance(
      context,
      play: LunaMotion.claimFirstEntrance(context, 'insights'),
      slideY: 0.03,
    );
  }
}

class _MetricRowTile extends StatelessWidget {
  final String title;
  final String value;
  final String subtitle;
  final PhaseColors colors;
  final VoidCallback? onTap;

  const _MetricRowTile({
    required this.title,
    required this.value,
    required this.subtitle,
    required this.colors,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final isInteractive = onTap != null;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Row(
          children: [
            Expanded(
              flex: 3,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: LunaTypography.label(
                      colors.onSurface.withValues(alpha: 0.8),
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      height: 1.25,
                    ),
                  ),
                  const SizedBox(height: 1),
                  Text(
                    subtitle,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: LunaTypography.label(
                      colors.accent.withValues(alpha: isInteractive ? 0.95 : 0.72),
                      fontSize: 10.5,
                      fontWeight: FontWeight.w400,
                      height: 1.25,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            Flexible(
              flex: 2,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  Flexible(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerRight,
                      child: Text(
                        value,
                        maxLines: 1,
                        style: LunaTypography.cardTitle(
                          isInteractive ? colors.accent : colors.onSurface,
                          fontSize: 17,
                        ),
                      ),
                    ),
                  ),
                  if (isInteractive) ...[
                    const SizedBox(width: 4),
                    Icon(Icons.arrow_forward_rounded, size: 12, color: colors.accent),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MetricTile extends StatelessWidget {
  final String title;
  final String value;
  final String subtitle;
  final PhaseColors colors;
  final VoidCallback? onTap;

  const _MetricTile({
    required this.title,
    required this.value,
    required this.subtitle,
    required this.colors,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final isInteractive = onTap != null;
    return Expanded(
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 11, horizontal: 10),
          decoration: BoxDecoration(
            color: isInteractive
                ? colors.primary.withValues(alpha: 0.14)
                : colors.onSurface.withValues(alpha: 0.04),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: isInteractive
                  ? colors.accent.withValues(alpha: 0.3)
                  : colors.onSurface.withValues(alpha: 0.05),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Text(
                      title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: LunaTypography.label(
                        colors.onSurface.withValues(alpha: 0.56),
                        fontSize: 10.5,
                        fontWeight: FontWeight.w600,
                        height: 1.2,
                      ),
                    ),
                  ),
                  if (isInteractive) ...[
                    const SizedBox(width: 2),
                    Icon(Icons.arrow_forward_rounded, size: 11, color: colors.accent),
                  ],
                ],
              ),
              const SizedBox(height: 6),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(
                      value,
                      maxLines: 1,
                      style: LunaTypography.cardTitle(
                        isInteractive ? colors.accent : colors.onSurface,
                        fontSize: 17.5,
                      ),
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: LunaTypography.label(
                      colors.accent.withValues(alpha: isInteractive ? 0.95 : 0.72),
                      fontSize: 9.5,
                      fontWeight: isInteractive ? FontWeight.w600 : FontWeight.w400,
                      height: 1.2,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PhasePill extends StatelessWidget {
  final String label;
  final String range;
  final Color color;
  final PhaseColors colors;
  final VoidCallback onTap;

  const _PhasePill({
    required this.label,
    required this.range,
    required this.color,
    required this.colors,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(13),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: colors.onSurface.withValues(alpha: 0.035),
            borderRadius: BorderRadius.circular(13),
            border: Border.all(color: colors.onSurface.withValues(alpha: 0.06)),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: color,
                ),
              ),
              const SizedBox(width: 7),
              Flexible(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: LunaTypography.label(
                        colors.onSurface.withValues(alpha: 0.9),
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      range,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: LunaTypography.label(
                        colors.onSurface.withValues(alpha: 0.48),
                        fontSize: 10,
                        fontWeight: FontWeight.w400,
                      ).copyWith(fontFeatures: LunaTypography.liningDigits),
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

// ─────────────────────────────────────────────────────────────────────────────
// 2. TODAY'S BIOLOGICAL PULSE CARD
// ─────────────────────────────────────────────────────────────────────────────
class _TodayPulseCard extends ConsumerWidget {
  final PhaseColors colors;
  final LogEntry? todayEntry;
  final CycleState? cycleState;
  final CyclePhase currentPhase;

  const _TodayPulseCard({
    required this.colors,
    required this.todayEntry,
    required this.cycleState,
    required this.currentPhase,
  });

  Future<void> _recordQuickMood(
      BuildContext context, WidgetRef ref, MoodLevel mood) async {
    if (todayEntry != null && todayEntry!.mood == mood) {
      // Tapped already selected mood: unlog mood cleanly
      if (!todayEntry!.periodStarted &&
          todayEntry!.symptoms.isEmpty &&
          todayEntry!.energyLevel == null &&
          todayEntry!.flow == null &&
          todayEntry!.cramps == null &&
          todayEntry!.sleepQuality == null &&
          (todayEntry!.notes == null || todayEntry!.notes!.isEmpty)) {
        await ref.read(logEntriesProvider.notifier).deleteTodayEntry();
      } else {
        await ref.read(logEntriesProvider.notifier).addEntry(
              todayEntry!.copyWith(clearMood: true),
            );
      }
      return;
    }

    final entry = LogEntry(
      id: todayEntry?.id ?? const Uuid().v4(),
      date: CycleEngine.currentNow(),
      mood: mood,
      energyLevel: todayEntry?.energyLevel, // NEVER default to 3
      flow: todayEntry?.flow,
      cramps: todayEntry?.cramps,
      sleepQuality: todayEntry?.sleepQuality,
      symptoms: todayEntry?.symptoms ?? [],
      notes: todayEntry?.notes,
      periodStarted: todayEntry?.periodStarted ?? false,
    );
    await ref.read(logEntriesProvider.notifier).addEntry(entry);
  }

  String _getBiologicalTakeaway({
    required bool hasCycle,
    required CyclePhase phase,
    MoodLevel? mood,
    int? energy,
  }) {
    if (mood == MoodLevel.struggling || mood == MoodLevel.low) {
      return hasCycle
          ? 'Noted for today: lower mood during your ${PhaseConstants.getPhaseInfo(phase).name.toLowerCase()} days is logged alongside your cycle context.'
          : 'Noted for today: checking in on harder days helps map your real baseline over time.';
    }
    if (energy != null && energy <= 2) {
      return 'Low energy logged today · treating lighter pacing as normal gives you clearer data over time.';
    }
    if (energy != null && energy >= 4) {
      return 'Higher energy logged today · saved to compare against your rhythm across upcoming cycles.';
    }
    return 'Today\'s check-in is saved to your personal log.';
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hasLogged = todayEntry != null && todayEntry!.hasBiomarkerData;
    final cardPad = LunaTokens.cardPadding(context);

    return Container(
      width: double.infinity,
      padding: EdgeInsets.all(cardPad),
      decoration: LunaTokens.cardSurface(
        colors,
        borderColor: hasLogged
            ? colors.accent.withValues(alpha: 0.25)
            : colors.onSurface.withValues(alpha: 0.06),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Header row with status badge and unlog button
          Wrap(
            spacing: 8,
            runSpacing: 6,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                'Daily Check-in',
                style: LunaTypography.cardTitle(colors.onSurface, fontSize: 20),
              ),
              if (hasLogged)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(
                        color: colors.accent.withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.check_circle_rounded,
                            size: 11,
                            color: colors.accent,
                          ),
                          const SizedBox(width: 4),
                          Flexible(
                            child: Text(
                              'Logged',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: LunaTypography.label(
                                colors.accent,
                                fontSize: 10.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 6),
                    InkWell(
                      onTap: () async {
                        await ref
                            .read(logEntriesProvider.notifier)
                            .deleteTodayEntry();
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content:
                                  const Text("Today's check-in unlogged"),
                              backgroundColor: colors.surface,
                              behavior: SnackBarBehavior.floating,
                              shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12)),
                              duration: const Duration(seconds: 2),
                            ),
                          );
                        }
                      },
                      borderRadius: BorderRadius.circular(12),
                      child: Container(
                        padding: const EdgeInsets.all(5),
                        decoration: BoxDecoration(
                          color: colors.onSurface.withValues(alpha: 0.08),
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          Icons.close_rounded,
                          size: 13,
                          color: colors.onSurface.withValues(alpha: 0.55),
                        ),
                      ),
                    ),
                  ],
                )
              else
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: colors.onSurface.withValues(alpha: 0.06),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.radio_button_unchecked_rounded,
                        size: 11,
                        color: colors.onSurface.withValues(alpha: 0.62),
                      ),
                      const SizedBox(width: 5),
                      Flexible(
                        child: Text(
                          'Awaiting check-in',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: LunaTypography.label(
                            colors.onSurface.withValues(alpha: 0.68),
                            fontSize: 10.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),

          Text(
            hasLogged
                ? 'Tap your selected mood again to unlog, or switch anytime:'
                : 'How are you feeling today?',
            style: LunaTypography.body(
              colors.onSurface.withValues(alpha: 0.58),
              fontSize: 12.5,
            ),
          ),
          const SizedBox(height: 14),

          // 6 Mood Emoji Selector (fluid width via LayoutBuilder, constant geometry on selection)
          LayoutBuilder(
            builder: (context, constraints) {
              final count = MoodLevel.values.length;
              final rawSize = ((constraints.maxWidth - 20) / count).floorToDouble();
              final baseSize = rawSize.clamp(34.0, 44.0);
              return Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: MoodLevel.values.map((m) {
                  final isSelected = hasLogged && todayEntry!.mood == m;
                  return Semantics(
                    button: true,
                    selected: isSelected,
                    label: '${m.label} mood',
                    child: InkWell(
                      onTap: () => _recordQuickMood(context, ref, m),
                      borderRadius: BorderRadius.circular(24),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 200),
                        width: baseSize,
                        height: baseSize,
                        decoration: BoxDecoration(
                          color: isSelected
                              ? colors.primary.withValues(alpha: 0.28)
                              : colors.onSurface.withValues(alpha: 0.04),
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: isSelected
                                ? colors.accent
                                : colors.onSurface.withValues(alpha: 0.08),
                            width: 1.4,
                          ),
                          boxShadow: isSelected
                              ? [
                                  BoxShadow(
                                    color: colors.accent.withValues(alpha: 0.24),
                                    blurRadius: 10,
                                    spreadRadius: 1,
                                  )
                                ]
                              : null,
                        ),
                        child: Center(
                          child: Text(
                            m.emoji,
                            style: TextStyle(fontSize: baseSize < 40 ? 18 : 20),
                          ),
                        ),
                      ),
                    ),
                  );
                }).toList(),
              );
            },
          ),

          if (hasLogged) ...[
            const SizedBox(height: 14),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  todayEntry!.mood?.label ?? 'Check-in Recorded',
                  style: LunaTypography.label(
                    colors.accent,
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                if (todayEntry!.energyLevel != null)
                  Text(
                    '· Energy: ${todayEntry!.energyLevel}/5',
                    style: LunaTypography.label(
                      colors.onSurface.withValues(alpha: 0.68),
                      fontSize: 12.5,
                      fontWeight: FontWeight.w500,
                    ).copyWith(fontFeatures: LunaTypography.liningDigits),
                  ),
              ],
            ),
            if (todayEntry!.symptoms.isNotEmpty) ...[
              const SizedBox(height: 10),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: todayEntry!.symptoms.map((s) {
                  return Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 9, vertical: 3.5),
                    decoration: BoxDecoration(
                      color: colors.onSurface.withValues(alpha: 0.05),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                          color: colors.onSurface.withValues(alpha: 0.07)),
                    ),
                    child: Text(
                      s,
                      style: LunaTypography.label(
                        colors.onSurface.withValues(alpha: 0.78),
                        fontSize: 11,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  );
                }).toList(),
              ),
            ],
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: colors.primary.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(14),
                border:
                    Border.all(color: colors.primary.withValues(alpha: 0.14)),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.auto_awesome_rounded, size: 15, color: colors.accent),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      _getBiologicalTakeaway(
                        hasCycle: cycleState != null && cycleState!.dayOfCycle > 0,
                        phase: currentPhase,
                        mood: todayEntry!.mood,
                        energy: todayEntry!.energyLevel,
                      ),
                      style: LunaTypography.body(
                        colors.onSurface.withValues(alpha: 0.78),
                        fontSize: 11.5,
                        height: 1.45,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],

          const SizedBox(height: 14),
          InkWell(
            onTap: () => context.push('/log'),
            borderRadius: BorderRadius.circular(12),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.tune_rounded, size: 14, color: colors.accent),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      hasLogged
                          ? 'Edit detailed check-in →'
                          : 'Log mood, energy, flow & symptoms →',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: LunaTypography.label(
                        colors.accent,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    ).lunaEntrance(
      context,
      play: LunaMotion.claimFirstEntrance(context, 'insights'),
      delay: const Duration(milliseconds: 50),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// 3. 7-DAY ENERGY RHYTHM MATRIX (HIDDEN IF NO ENERGY LOGGED THIS WEEK)
// ─────────────────────────────────────────────────────────────────────────────
class _EnergyRhythmCard extends StatelessWidget {
  final PhaseColors colors;
  final List<LogEntry> logs;
  final UserProfile? profile;
  final CyclePhase currentPhase;

  const _EnergyRhythmCard({
    required this.colors,
    required this.logs,
    required this.profile,
    required this.currentPhase,
  });

  @override
  Widget build(BuildContext context) {
    final now = CycleEngine.currentNow();
    final todayNorm = DateTime(now.year, now.month, now.day);
    final todayWeekday = todayNorm.weekday; // 1 = Mon, 7 = Sun
    final monday = todayNorm.addCalendarDays(-(todayWeekday - 1));

    final weekDays = List.generate(7, (i) => monday.addCalendarDays(i));

    // Count days that explicitly recorded an energy level (never infer from mood).
    int loggedEnergyDays = 0;
    for (final d in weekDays) {
      final hasEnergy = logs.any((l) =>
          l.energyLevel != null &&
          l.date.year == d.year &&
          l.date.month == d.month &&
          l.date.day == d.day);
      if (hasEnergy) loggedEnergyDays++;
    }

    // When no energy is logged for this week, cleanly hide the card
    if (loggedEnergyDays == 0) {
      return const SizedBox.shrink();
    }

    const dayLabels = ['Mo', 'Tu', 'We', 'Th', 'Fr', 'Sa', 'Su'];
    final cardPad = LunaTokens.cardPadding(context);
    final compactW = LunaTokens.isCompactWidth(context);
    final weekRangeLabel =
        '${_monthName(weekDays.first.month)} ${weekDays.first.day} - ${_monthName(weekDays.last.month)} ${weekDays.last.day}';

    return Container(
      width: double.infinity,
      padding: EdgeInsets.all(cardPad),
      decoration: LunaTokens.cardSurface(colors, borderColor: colors.onSurface.withValues(alpha: 0.06)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 6,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                'Energy This Week',
                style: LunaTypography.cardTitle(colors.onSurface, fontSize: 20),
              ),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 9, vertical: 3.5),
                decoration: BoxDecoration(
                  color: colors.accent.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  '1–5 scale · $loggedEnergyDays/7 days',
                  style: LunaTypography.label(
                    colors.accent,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                  ).copyWith(fontFeatures: LunaTypography.liningDigits),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '$weekRangeLabel · 1 Low · 3 Steady · 5 Peak (-- unlogged)',
            style: LunaTypography.body(
              colors.onSurface.withValues(alpha: 0.56),
              fontSize: 11.5,
            ).copyWith(fontFeatures: LunaTypography.liningDigits),
          ),
          const SizedBox(height: 18),

          // 7 Days Clean Separated Energy Bars (no connecting line across missing days)
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: List.generate(7, (i) {
              final date = weekDays[i];
              final isToday = date.year == now.year &&
                  date.month == now.month &&
                  date.day == now.day;

              // Find log for this day
              LogEntry? matchingLog;
              for (final l in logs) {
                if (l.date.year == date.year &&
                    l.date.month == date.month &&
                    l.date.day == date.day) {
                  matchingLog = l;
                  break;
                }
              }

              final hasLog =
                  matchingLog != null && matchingLog.energyLevel != null;
              final energy = hasLog ? matchingLog.energyLevel!.clamp(0, 5) : null;
              final barHeight = hasLog
                  ? (energy == 0 ? 10.0 : (energy! / 5.0) * 52.0 + 10.0)
                  : 10.0;
              final tooltipText = hasLog
                  ? '${dayLabels[i]}, ${_monthName(date.month)} ${date.day}: Energy $energy/5'
                  : '${dayLabels[i]}, ${_monthName(date.month)} ${date.day}: Not logged';

              return Expanded(
                child: Tooltip(
                  message: tooltipText,
                  child: Semantics(
                    label: tooltipText,
                    child: Padding(
                      padding: EdgeInsets.symmetric(horizontal: compactW ? 3 : 5),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          Text(
                            hasLog ? '$energy' : '--',
                            style: LunaTypography.label(
                              hasLog
                                  ? colors.accent
                                  : colors.onSurface.withValues(alpha: 0.3),
                              fontSize: 10.5,
                              fontWeight: hasLog ? FontWeight.w700 : FontWeight.w400,
                            ).copyWith(fontFeatures: LunaTypography.liningDigits),
                          ),
                          const SizedBox(height: 6),

                          Container(
                            height: barHeight,
                            decoration: BoxDecoration(
                              gradient: hasLog
                                  ? LinearGradient(
                                      colors: [
                                        colors.primary,
                                        colors.accent,
                                      ],
                                      begin: Alignment.bottomCenter,
                                      end: Alignment.topCenter,
                                    )
                                  : null,
                              color: hasLog
                                  ? null
                                  : Colors.transparent,
                              border: hasLog
                                  ? null
                                  : Border.all(
                                      color: colors.onSurface.withValues(alpha: 0.16),
                                      width: 1,
                                    ),
                              borderRadius: BorderRadius.circular(6),
                              boxShadow: hasLog && isToday
                                  ? [
                                      BoxShadow(
                                        color: colors.accent.withValues(alpha: 0.35),
                                        blurRadius: 8,
                                        spreadRadius: 1,
                                      )
                                    ]
                                  : null,
                            ),
                          ),
                          const SizedBox(height: 8),

                          Text(
                            dayLabels[i],
                            style: LunaTypography.label(
                              isToday
                                  ? colors.accent
                                  : colors.onSurface.withValues(alpha: 0.58),
                              fontSize: 10.5,
                              fontWeight: isToday ? FontWeight.w700 : FontWeight.w500,
                            ),
                          ),
                          Text(
                            '${date.day}',
                            style: LunaTypography.label(
                              isToday
                                  ? colors.accent.withValues(alpha: 0.85)
                                  : colors.onSurface.withValues(alpha: 0.4),
                              fontSize: 9.5,
                              fontWeight: isToday ? FontWeight.w600 : FontWeight.w400,
                            ).copyWith(fontFeatures: LunaTypography.liningDigits),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            }),
          ),
        ],
      ),
    ).lunaEntrance(
      context,
      play: LunaMotion.claimFirstEntrance(context, 'insights'),
      delay: const Duration(milliseconds: 80),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// 4. EMOTIONAL CLIMATE & MOOD TRENDS
// ─────────────────────────────────────────────────────────────────────────────
class _MoodClimateCard extends StatelessWidget {
  final PhaseColors colors;
  final List<LogEntry> logs;
  final CycleState? cycleState;
  final CyclePhase currentPhase;

  const _MoodClimateCard({
    required this.colors,
    required this.logs,
    required this.cycleState,
    required this.currentPhase,
  });

  @override
  Widget build(BuildContext context) {
    final sorted = [...logs]..sort((a, b) => b.date.compareTo(a.date));
    final moodCounts = <MoodLevel, int>{};
    for (final l in sorted) {
      if (l.mood != null) {
        moodCounts[l.mood!] = (moodCounts[l.mood!] ?? 0) + 1;
      }
    }

    final totalCount = moodCounts.values.fold(0, (sum, count) => sum + count);
    final dominantMood = moodCounts.isEmpty
        ? null
        : moodCounts.entries.reduce((a, b) => a.value >= b.value ? a : b).key;

    final cardPad = LunaTokens.cardPadding(context);
    return Container(
      width: double.infinity,
      padding: EdgeInsets.all(cardPad),
      decoration: LunaTokens.cardSurface(colors, borderColor: colors.onSurface.withValues(alpha: 0.06)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 6,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                'Emotional Climate',
                style: LunaTypography.cardTitle(colors.onSurface, fontSize: 20),
              ),
              if (dominantMood != null)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: colors.primary.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(LunaTokens.radiusPill),
                  ),
                  child: Text(
                    '${dominantMood.emoji} ${dominantMood.label}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: LunaTypography.label(
                      colors.accent,
                      fontSize: 10.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 14),

          if (totalCount == 0) ...[
            Text(
              'No mood check-ins recorded yet. Your emotional distribution will appear here once you log a few days.',
              style: LunaTypography.body(
                colors.onSurface.withValues(alpha: 0.64),
                fontSize: 12.5,
                height: 1.5,
              ),
            ),
          ] else if (totalCount == 1) ...[
            // Single entry anchor presentation
            Row(
              children: [
                Container(
                  width: 48,
                  height: 48,
                  decoration: BoxDecoration(
                    color: colors.primary.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(15),
                  ),
                  child: Center(
                    child: Text(
                      dominantMood!.emoji,
                      style: const TextStyle(fontSize: 24),
                    ),
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'First Mood Anchor Recorded',
                        style: LunaTypography.label(
                          colors.onSurface,
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'Feeling ${dominantMood.label} (100% of tracking)',
                        style: LunaTypography.label(
                          colors.accent,
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                        ).copyWith(fontFeatures: LunaTypography.liningDigits),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Text(
              'As you continue logging through your cycle, Luna compares your emotional baseline across all 4 hormonal phases.',
              style: LunaTypography.body(
                colors.onSurface.withValues(alpha: 0.62),
                fontSize: 11.5,
                height: 1.45,
              ),
            ),
          ] else ...[
            // Multi-entry breakdown
            ...MoodLevel.values.reversed.where((m) => (moodCounts[m] ?? 0) > 0).map((m) {
              final count = moodCounts[m] ?? 0;
              final pct = count / totalCount;

              return Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Row(
                  children: [
                    SizedBox(
                      width: 24,
                      child: Text(m.emoji, style: const TextStyle(fontSize: 15)),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Stack(
                        children: [
                          Container(
                            height: 8,
                            decoration: BoxDecoration(
                              color: colors.onSurface.withValues(alpha: 0.08),
                              borderRadius: BorderRadius.circular(4),
                            ),
                          ),
                          FractionallySizedBox(
                            widthFactor: pct.clamp(0.05, 1.0),
                            child: Container(
                              height: 8,
                              decoration: BoxDecoration(
                                color: colors.accent.withValues(alpha: 0.85),
                                borderRadius: BorderRadius.circular(4),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),
                    SizedBox(
                      width: 40,
                      child: Text(
                        '${(pct * 100).round()}%',
                        textAlign: TextAlign.right,
                        style: LunaTypography.label(
                          colors.onSurface.withValues(alpha: 0.65),
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                        ).copyWith(fontFeatures: LunaTypography.liningDigits),
                      ),
                    ),
                  ],
                ),
              );
            }),
          ],
        ],
      ),
    ).lunaEntrance(
      context,
      play: LunaMotion.claimFirstEntrance(context, 'insights'),
      delay: const Duration(milliseconds: 110),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// 5. PHASE HORMONE INTELLIGENCE (METABOLISM, SLEEP & TRAINING)
// ─────────────────────────────────────────────────────────────────────────────
class _PhaseIntelligenceSection extends StatelessWidget {
  final PhaseColors colors;
  final List<LogEntry> logs;
  final CyclePhase currentPhase;
  final CycleState? cycleState;

  const _PhaseIntelligenceSection({
    required this.colors,
    required this.logs,
    required this.currentPhase,
    required this.cycleState,
  });

  @override
  Widget build(BuildContext context) {
    final cardPad = LunaTokens.cardPadding(context);
    final now = CycleEngine.currentNow().toCalendarDate();
    final cutoff30 = now.addCalendarDays(-29);
    final cutoff14 = now.addCalendarDays(-13);

    final bioLogs = logs.where((l) => l.hasBiomarkerData).toList()
      ..sort((a, b) => b.date.compareTo(a.date));
    final recent30 = bioLogs
        .where((l) => !l.date.toCalendarDate().isBefore(cutoff30))
        .toList();
    final recent14 = recent30
        .where((l) => !l.date.toCalendarDate().isBefore(cutoff14))
        .toList();
    final windowLogs = recent14.length >= 3
        ? recent14
        : (recent30.isNotEmpty ? recent30 : bioLogs);
    final windowLabel = recent14.length >= 3
        ? 'Last 14 days'
        : (recent30.isNotEmpty ? 'Last 30 days' : 'All logged check-ins');

    if (windowLogs.isEmpty) {
      return Container(
        width: double.infinity,
        padding: EdgeInsets.all(cardPad),
        decoration: LunaTokens.cardSurface(
          colors,
          borderColor: colors.onSurface.withValues(alpha: 0.06),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'What Your Check-ins Show',
              style: LunaTypography.cardTitle(colors.onSurface, fontSize: 20),
            ),
            const SizedBox(height: 8),
            Text(
              'No check-ins recorded yet. Log mood, sleep, energy, or symptoms to build a real personal record here.',
              style: LunaTypography.body(
                colors.onSurface.withValues(alpha: 0.64),
                fontSize: 12.5,
                height: 1.48,
              ),
            ),
          ],
        ),
      );
    }

    if (windowLogs.length < 3) {
      final count = windowLogs.length;
      final latest = windowLogs.first;
      final dateTxt = DateFormat('MMM d').format(latest.date);
      final latestBits = <String>[
        if (latest.mood != null) latest.mood!.label,
        if (latest.energyLevel != null) 'Energy ${latest.energyLevel}/5',
        if (latest.sleepQuality != null) '${latest.sleepQuality!.label} sleep',
        if (latest.symptoms.isNotEmpty) latest.symptoms.take(2).join(', '),
      ];
      return Container(
        width: double.infinity,
        padding: EdgeInsets.all(cardPad),
        decoration: LunaTokens.cardSurface(
          colors,
          borderColor: colors.onSurface.withValues(alpha: 0.06),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 6,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  'What Your Check-ins Show',
                  style: LunaTypography.cardTitle(colors.onSurface, fontSize: 20),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3.5),
                  decoration: BoxDecoration(
                    color: colors.accent.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    '$windowLabel · $count ${count == 1 ? 'entry' : 'entries'}',
                    style: LunaTypography.label(
                      colors.accent,
                      fontSize: 10.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              latestBits.isNotEmpty
                  ? 'Most recent ($dateTxt): ${latestBits.join(' · ')}. Log a couple more days to reveal recurring averages.'
                  : '$count ${count == 1 ? 'check-in' : 'check-ins'} logged over $windowLabel · a few more days will highlight your real trends.',
              style: LunaTypography.body(
                colors.onSurface.withValues(alpha: 0.68),
                fontSize: 12.5,
                height: 1.48,
              ),
            ),
          ],
        ),
      );
    }

    final energyVals = windowLogs
        .map((e) => e.energyLevel)
        .whereType<int>()
        .toList();
    final avgEnergy = energyVals.isEmpty
        ? null
        : (energyVals.reduce((a, b) => a + b) / energyVals.length);

    final moodFreq = <MoodLevel, int>{};
    for (final l in windowLogs) {
      if (l.mood != null) moodFreq[l.mood!] = (moodFreq[l.mood!] ?? 0) + 1;
    }
    final topMood = moodFreq.isEmpty
        ? null
        : moodFreq.entries.reduce((a, b) => a.value >= b.value ? a : b);

    final sleepFreq = <SleepQuality, int>{};
    for (final l in windowLogs) {
      if (l.sleepQuality != null) {
        sleepFreq[l.sleepQuality!] = (sleepFreq[l.sleepQuality!] ?? 0) + 1;
      }
    }
    final topSleep = sleepFreq.isEmpty
        ? null
        : sleepFreq.entries.reduce((a, b) => a.value >= b.value ? a : b);

    final symFreq = <String, int>{};
    for (final l in windowLogs) {
      for (final s in LogEntry.canonicalizeSymptoms(l.symptoms)) {
        symFreq[s] = (symFreq[s] ?? 0) + 1;
      }
    }
    final topSym = symFreq.isEmpty
        ? null
        : symFreq.entries.reduce((a, b) => a.value >= b.value ? a : b);

    final isCalibrating = cycleState?.isPhaseCalibrating ?? false;

    return Container(
      width: double.infinity,
      padding: EdgeInsets.all(cardPad),
      decoration: LunaTokens.cardSurface(
        colors,
        borderColor: colors.onSurface.withValues(alpha: 0.06),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 6,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                'What Your Check-ins Show',
                style: LunaTypography.cardTitle(colors.onSurface, fontSize: 20),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3.5),
                decoration: BoxDecoration(
                  color: colors.accent.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  '$windowLabel · ${windowLogs.length} check-ins',
                  style: LunaTypography.label(
                    colors.accent,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                  ).copyWith(fontFeatures: LunaTypography.liningDigits),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            isCalibrating
                ? 'Cycle day ${cycleState!.dayOfCycle} · Summarizing your logged entries while your baseline calibrates.'
                : 'Based strictly on the ${windowLogs.length} check-ins you logged in this window:',
            style: LunaTypography.body(
              colors.onSurface.withValues(alpha: 0.62),
              fontSize: 12,
              height: 1.45,
            ),
          ),
          const SizedBox(height: 12),

          if (avgEnergy != null) ...[
            _ScienceTipTile(
              iconData: Icons.bolt_rounded,
              title: 'Average Energy',
              body:
                  '${avgEnergy.toStringAsFixed(1)} / 5 across ${energyVals.length} energy ${energyVals.length == 1 ? 'log' : 'logs'}.',
              colors: colors,
            ),
            const SizedBox(height: 8),
          ],
          if (topMood != null) ...[
            _ScienceTipTile(
              iconData: Icons.mood_rounded,
              title: 'Most Frequent Mood',
              body:
                  '${topMood.key.emoji} ${topMood.key.label} (${topMood.value} of ${moodFreq.values.fold(0, (a, b) => a + b)} mood logs).',
              colors: colors,
            ),
            const SizedBox(height: 8),
          ],
          if (topSleep != null) ...[
            _ScienceTipTile(
              iconData: Icons.bedtime_outlined,
              title: 'Logged Sleep Pattern',
              body:
                  'Mostly "${topSleep.key.label}" (${topSleep.value} of ${sleepFreq.values.fold(0, (a, b) => a + b)} sleep notes).',
              colors: colors,
            ),
            const SizedBox(height: 8),
          ],
          if (topSym != null)
            _ScienceTipTile(
              iconData: Icons.spa_outlined,
              title: 'Most Noted Symptom',
              body:
                  '${topSym.key} recorded ${topSym.value} ${topSym.value == 1 ? 'time' : 'times'} during $windowLabel.',
              colors: colors,
            ),
        ],
      ),
    ).lunaEntrance(
      context,
      play: LunaMotion.claimFirstEntrance(context, 'insights'),
      delay: const Duration(milliseconds: 110),
    );
  }
}

class _ScienceTipTile extends StatelessWidget {
  final IconData iconData;
  final String title;
  final String body;
  final PhaseColors colors;

  const _ScienceTipTile({
    required this.iconData,
    required this.title,
    required this.body,
    required this.colors,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: colors.onSurface.withValues(alpha: 0.03),
        borderRadius: BorderRadius.circular(LunaTokens.radiusInset),
        border: Border.all(color: colors.onSurface.withValues(alpha: 0.05)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 30,
            height: 30,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: colors.primary.withValues(alpha: 0.14),
            ),
            child: Icon(iconData, size: 15, color: colors.accent),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: LunaTypography.label(
                    colors.onSurface,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  body,
                  style: LunaTypography.body(
                    colors.onSurface.withValues(alpha: 0.68),
                    fontSize: 11.5,
                    height: 1.45,
                  ).copyWith(fontFeatures: LunaTypography.liningDigits),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// 6. SYMPTOM WATCHLIST & LOGGED HISTORY
// ─────────────────────────────────────────────────────────────────────────────
class _SymptomsSection extends StatelessWidget {
  final PhaseColors colors;
  final List<LogEntry> logs;
  final CyclePhase currentPhase;
  final CycleState? cycleState;

  const _SymptomsSection({
    required this.colors,
    required this.logs,
    required this.currentPhase,
    this.cycleState,
  });

  @override
  Widget build(BuildContext context) {
    final hidePhaseWatchlist = cycleState == null ||
        !cycleState!.isAnchored ||
        cycleState!.isPhaseCalibrating;
    final symptomCounts = <String, int>{};
    for (final l in logs) {
      final daySymptoms = LogEntry.canonicalizeSymptoms(l.symptoms);
      for (final s in daySymptoms) {
        symptomCounts[s] = (symptomCounts[s] ?? 0) + 1;
      }
    }

    final sortedSymptoms = symptomCounts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    // Phase-specific recommended watchlist
    List<String> phaseWatchlist;
    if (hidePhaseWatchlist) {
      phaseWatchlist = ['Cramps', 'Bloating', 'Fatigue', 'Headache', 'Mood Swings'];
    } else {
      switch (currentPhase) {
        case CyclePhase.menstrual:
          phaseWatchlist = ['Cramps', 'Bloating', 'Fatigue', 'Headache', 'Backache'];
          break;
        case CyclePhase.follicular:
          phaseWatchlist = ['High Energy', 'Mental Clarity', 'Clear Skin', 'Light'];
          break;
        case CyclePhase.ovulatory:
          phaseWatchlist = ['Cervical Fluid', 'Ovulation Twinge', 'High Libido', 'Tender Breasts'];
          break;
        case CyclePhase.earlyLuteal:
          phaseWatchlist = ['Calm Focus', 'Appetite Increase', 'Bloating'];
          break;
        case CyclePhase.lateLuteal:
          phaseWatchlist = ['Mood Sensitivity', 'Cravings', 'Bloating', 'Insomnia', 'Tired'];
          break;
      }
    }

    final cardPad = LunaTokens.cardPadding(context);
    return Container(
      width: double.infinity,
      padding: EdgeInsets.all(cardPad),
      decoration: LunaTokens.cardSurface(colors, borderColor: colors.onSurface.withValues(alpha: 0.06)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 6,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                'Symptom Intelligence',
                style: LunaTypography.cardTitle(colors.onSurface, fontSize: 20),
              ),
              InkWell(
                onTap: () => context.push('/log'),
                borderRadius: BorderRadius.circular(10),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                  child: Text(
                    '+ Add today',
                    style: LunaTypography.label(
                      colors.accent,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),

          if (sortedSymptoms.isNotEmpty) ...[
            Text(
              'Your tracked symptoms across all logs:',
              style: GoogleFonts.dmSans(
                fontSize: 11,
                color: colors.onSurface.withValues(alpha: 0.5),
              ),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: sortedSymptoms.map((e) {
                return Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  decoration: BoxDecoration(
                    color: colors.primary.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: colors.primary.withValues(alpha: 0.2)),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: Text(
                          e.key,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: GoogleFonts.dmSans(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: colors.onSurface,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                        decoration: BoxDecoration(
                          color: colors.accent.withValues(alpha: 0.25),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          '${e.value}×',
                          style: GoogleFonts.dmSans(
                            fontSize: 10,
                            fontWeight: FontWeight.w700,
                            color: colors.accent,
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              }).toList(),
            ),
            const SizedBox(height: 14),
          ],

          Text(
            hidePhaseWatchlist
                ? 'Common cycle signals to track:'
                : 'Typical signals for ${PhaseConstants.getPhaseInfo(currentPhase).name} phase:',
            style: GoogleFonts.dmSans(
              fontSize: 11,
              color: colors.onSurface.withValues(alpha: 0.5),
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: phaseWatchlist.map((s) {
              return Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  color: colors.onSurface.withValues(alpha: 0.04),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: colors.onSurface.withValues(alpha: 0.06)),
                ),
                child: Text(
                  s,
                  style: GoogleFonts.dmSans(
                    fontSize: 11,
                    color: colors.onSurface.withValues(alpha: 0.65),
                  ),
                ),
              );
            }).toList(),
          ),
        ],
      ),
    ).lunaEntrance(
      context,
      play: LunaMotion.claimFirstEntrance(context, 'insights'),
      delay: const Duration(milliseconds: 140),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// 7. CYCLE & PERIOD HISTORY SECTION
// ─────────────────────────────────────────────────────────────────────────────
class _PeriodHistorySection extends ConsumerWidget {
  final PhaseColors colors;
  final UserProfile? profile;

  const _PeriodHistorySection({
    required this.colors,
    required this.profile,
  });

  Future<void> _recordPeriodDate(BuildContext context, WidgetRef ref) async {
    final now = CycleEngine.currentNow();
    final todayNorm = DateTime(now.year, now.month, now.day);
    final profile = ref.read(profileProvider);
    final initial = profile?.lastPeriodStart ?? todayNorm;
    final safeInitial = initial.isAfter(todayNorm) ? todayNorm : initial;
    final minBound = todayNorm.addCalendarDays(-730);
    final firstDate = safeInitial.isBefore(minBound)
        ? safeInitial
        : minBound;

    final picked = await showDatePicker(
      context: context,
      initialDate: safeInitial,
      firstDate: firstDate,
      lastDate: now,
      builder: (ctx, child) {
        return Theme(
          data: Theme.of(context).copyWith(
            colorScheme: ColorScheme.dark(
              primary: colors.primary,
              onPrimary: Colors.white,
              surface: colors.surface,
              onSurface: colors.onSurface,
            ),
          ),
          child: child!,
        );
      },
    );

    if (picked == null || !context.mounted) return;
    final pickedNorm = picked.toCalendarDate();
    final history = ref.read(periodHistoryProvider);
    final alreadyExists = history.any(
      (p) => p.startDate.calendarDaysDifference(pickedNorm) == 0,
    );
    if (alreadyExists) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'A period start is already recorded for ${pickedNorm.day} ${_monthName(pickedNorm.month)}.',
            style: GoogleFonts.dmSans(color: Colors.white, fontWeight: FontWeight.w500),
          ),
          backgroundColor: const Color(0xFF2A1F3D),
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
      );
      return;
    }

    final effectiveProfile = profile ??
        UserProfile(
          id: 'default',
          name: 'You',
          averageCycleLength: 28,
          averagePeriodLength: 5,
          createdAt: pickedNorm,
        );
    final conflict = CycleEngine.inspectStartCandidate(pickedNorm, history);
    if (conflict.overlappingPeriod != null) {
      final overlap = conflict.overlappingPeriod!;
      final choice = await showLunaChoiceDialog<String>(
        context,
        colors: colors,
        title: 'Overlaps recorded period',
        message:
            '${pickedNorm.day} ${_monthName(pickedNorm.month)} falls inside your recorded period (${overlap.startDate.day} ${_monthName(overlap.startDate.month)}–${overlap.endDate!.day} ${_monthName(overlap.endDate!.month)}). Log ongoing flow instead, or end that bleed the day before?',
        actions: const [
          LunaDialogAction(label: 'Cancel', value: null),
          LunaDialogAction(
            label: 'Log ongoing flow',
            value: 'flow',
            isSecondaryAccent: true,
          ),
          LunaDialogAction(
            label: 'Start new cycle here',
            value: 'split',
            isPrimary: true,
          ),
        ],
      );
      if (!context.mounted || choice == null) return;
      if (choice == 'flow') {
        final matchingCycle = history.where((p) {
          final diff = pickedNorm.calendarDaysDifference(p.startDate.toCalendarDate());
          return diff >= 0 && diff < 14;
        }).firstOrNull;
        if (matchingCycle != null &&
            matchingCycle.endDate != null &&
            matchingCycle.endDate!.toCalendarDate().isBefore(pickedNorm)) {
          await ref
              .read(periodHistoryProvider.notifier)
              .clearPeriodStop(pickedNorm);
        }
        return;
      }
      await ref
          .read(periodHistoryProvider.notifier)
          .recordPeriodStop(pickedNorm.addCalendarDays(-1));
      await ref
          .read(periodHistoryProvider.notifier)
          .addPeriodStart(pickedNorm, source: 'insights');
      return;
    }

    if (conflict.nearbyLaterPeriod != null && conflict.nearbyEarlierPeriod == null) {
      final nextStart = conflict.nearbyLaterPeriod!;
      final gap = nextStart.startDate.calendarDaysDifference(pickedNorm);
      final choice = await showLunaChoiceDialog<String>(
        context,
        colors: colors,
        title: 'Move existing start or add new?',
        message:
            'You already have a period starting ${nextStart.startDate.day} ${_monthName(nextStart.startDate.month)} ($gap days later). Did that cycle start on ${pickedNorm.day} ${_monthName(pickedNorm.month)} instead?',
        actions: const [
          LunaDialogAction(label: 'Cancel', value: null),
          LunaDialogAction(
            label: 'Separate start',
            value: 'separate',
            isSecondaryAccent: true,
          ),
          LunaDialogAction(
            label: 'Move start here',
            value: 'move',
            isPrimary: true,
          ),
        ],
      );
      if (!context.mounted || choice == null) return;
      if (choice == 'move') {
        try {
          await ref
              .read(periodHistoryProvider.notifier)
              .editPeriodEntry(nextStart.id, pickedNorm);
        } on StateError catch (err) {
          if (context.mounted) {
            ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(err.message)));
          }
        }
        return;
      }
    }

    final closestAnchor =
        CycleEngine.findCycleStart(pickedNorm, effectiveProfile, history);
    final daysDiff =
        closestAnchor != null ? pickedNorm.calendarDaysDifference(closestAnchor) : null;
    if (daysDiff != null && daysDiff >= 1 && daysDiff < 14) {
      final choice = await showLunaChoiceDialog<String>(
        context,
        colors: colors,
        title: 'New cycle or ongoing flow?',
        message:
            'That date is Day ${daysDiff + 1} of an active cycle. Did bleeding just continue, or did a new cycle start on ${pickedNorm.day} ${_monthName(pickedNorm.month)}?',
        actions: const [
          LunaDialogAction(label: 'Cancel', value: null),
          LunaDialogAction(
            label: 'Log ongoing flow',
            value: 'flow',
            isSecondaryAccent: true,
          ),
          LunaDialogAction(
            label: 'New cycle start',
            value: 'start',
            isPrimary: true,
          ),
        ],
      );
      if (!context.mounted || choice == null) return;
      if (choice == 'flow') {
        final matchingCycle = history.where((p) {
          final diff = pickedNorm.calendarDaysDifference(p.startDate.toCalendarDate());
          return diff >= 0 && diff < 14;
        }).firstOrNull;
        if (matchingCycle != null &&
            matchingCycle.endDate != null &&
            matchingCycle.endDate!.toCalendarDate().isBefore(pickedNorm)) {
          await ref
              .read(periodHistoryProvider.notifier)
              .clearPeriodStop(pickedNorm);
        }
        if (context.mounted) {
          showLunaSnackBar(
            context,
            colors: colors,
            message: 'Bleeding flow recorded for Day ${daysDiff + 1}',
          );
        }
        return;
      }
    }

    await ref.read(periodHistoryProvider.notifier).addPeriodStart(pickedNorm, source: 'insights');
    if (context.mounted) {
      showLunaSnackBar(
        context,
        colors: colors,
        message:
            'Period start logged: ${pickedNorm.day} ${_monthName(pickedNorm.month)}',
      );
    }
  }

  Future<void> _editExistingPeriodDate(BuildContext context, WidgetRef ref, PeriodEntry entry) async {
    final now = CycleEngine.currentNow();
    final todayNorm = DateTime(now.year, now.month, now.day);
    final initial = entry.startDate.isAfter(todayNorm) ? todayNorm : entry.startDate;
    final minBound = todayNorm.addCalendarDays(-730);
    final firstDate = initial.isBefore(minBound)
        ? initial
        : minBound;

    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: firstDate,
      lastDate: now,
      builder: (ctx, child) {
        return Theme(
          data: Theme.of(context).copyWith(
            colorScheme: ColorScheme.dark(
              primary: colors.primary,
              onPrimary: Colors.white,
              surface: colors.surface,
              onSurface: colors.onSurface,
            ),
          ),
          child: child!,
        );
      },
    );

    if (picked != null) {
      final oldNorm = entry.startDate;
      if (oldNorm.year == picked.year && oldNorm.month == picked.month && oldNorm.day == picked.day) {
        return;
      }

      try {
        await ref.read(periodHistoryProvider.notifier).editPeriodEntry(entry.id, picked);
      } on StateError catch (error) {
        if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error.message)));
        return;
      }
      if (context.mounted) {
        showLunaSnackBar(
          context,
          colors: colors,
          message:
              'Period date updated: ${picked.day} ${_monthName(picked.month)}',
        );
      }
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Read from the dedicated period_history table: the single source of truth
    final periodHistory = ref.watch(periodHistoryProvider);
    final sortedHistory = [...periodHistory]
      ..sort((a, b) => b.startDate.compareTo(a.startDate));

    final seenDays = <String>{};
    final deduplicatedHistory = sortedHistory
        .where((p) => seenDays.add('${p.startDate.year}-${p.startDate.month}-${p.startDate.day}'))
        .toList();

    final cardPad = LunaTokens.cardPadding(context);
    return Container(
      width: double.infinity,
      padding: EdgeInsets.all(cardPad),
      decoration: LunaTokens.cardSurface(colors, borderColor: colors.onSurface.withValues(alpha: 0.06)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 6,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                'Period History',
                style: LunaTypography.cardTitle(colors.onSurface, fontSize: 20),
              ),
              InkWell(
                onTap: () => _recordPeriodDate(context, ref),
                borderRadius: BorderRadius.circular(LunaTokens.radiusPill),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
                  decoration: BoxDecoration(
                    color: colors.primary.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(LunaTokens.radiusPill),
                  ),
                  child: Text(
                    '+ Log Period',
                    style: LunaTypography.label(
                      colors.accent,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),

          if (deduplicatedHistory.isNotEmpty) ...[
            ...deduplicatedHistory.asMap().entries.map((entry) {
              final i = entry.key;
              final p = entry.value;
              final d = p.startDate;
              // Compute gap to previous period if available
              String? gapText;
              if (i + 1 < deduplicatedHistory.length) {
                final prev = deduplicatedHistory[i + 1];
                final gap = d.calendarDaysDifference(prev.startDate);
                if (gap >= 14 && gap <= 60) gapText = '$gap-day cycle';
              }
              return Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: InkWell(
                  borderRadius: BorderRadius.circular(14),
                  onTap: () => _editExistingPeriodDate(context, ref, p),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 2),
                    child: Row(
                      children: [
                        Container(
                          width: 36,
                          height: 36,
                          decoration: BoxDecoration(
                            color: colors.primary.withValues(alpha: 0.16),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Center(
                            child: Text(
                              '${d.day}',
                              style: LunaTypography.cardTitle(
                                colors.accent,
                                fontSize: 16,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '${_monthName(d.month)} ${d.day}, ${d.year}',
                                style: LunaTypography.label(
                                  colors.onSurface,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                ).copyWith(fontFeatures: LunaTypography.liningDigits),
                              ),
                              Text(
                                gapText ?? (i == 0 ? 'Latest period start · Tap to edit' : 'Period start · Tap to edit'),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: LunaTypography.label(
                                  colors.onSurface.withValues(alpha: 0.48),
                                  fontSize: 11,
                                  fontWeight: FontWeight.w400,
                                ).copyWith(fontFeatures: LunaTypography.liningDigits),
                              ),
                            ],
                          ),
                        ),
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: () => _editExistingPeriodDate(context, ref, p),
                              child: Container(
                                padding: const EdgeInsets.all(6),
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: colors.onSurface.withValues(alpha: 0.05),
                                ),
                                child: Icon(
                                  Icons.edit_calendar_rounded,
                                  size: 14,
                                  color: colors.accent.withValues(alpha: 0.8),
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: () async {
                                final confirm = await showLunaChoiceDialog<bool>(
                                  context,
                                  colors: colors,
                                  title: 'Remove period record?',
                                  message:
                                      'Remove ${_monthName(d.month)} ${d.day}, ${d.year} from period history? Your cycle calculations will update.',
                                  actions: const [
                                    LunaDialogAction(label: 'Cancel', value: false),
                                    LunaDialogAction(
                                      label: 'Remove',
                                      value: true,
                                      isDestructive: true,
                                    ),
                                  ],
                                );
                                if (confirm == true) {
                                  await ref.read(periodHistoryProvider.notifier).removePeriodEntry(p.id);
                                }
                              },
                              child: Container(
                                padding: const EdgeInsets.all(6),
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: colors.onSurface.withValues(alpha: 0.05),
                                ),
                                child: Icon(
                                  Icons.close_rounded,
                                  size: 13,
                                  color: colors.onSurface.withValues(alpha: 0.4),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              );
            }),
          ] else ...[
            Text(
              'No period start date recorded yet. Tap "+ Log Period" above whenever your cycle begins.',
              style: GoogleFonts.dmSans(
                fontSize: 12,
                color: colors.onSurface.withValues(alpha: 0.55),
                height: 1.45,
              ),
            ),
          ],
        ],
      ),
    ).lunaEntrance(
      context,
      play: LunaMotion.claimFirstEntrance(context, 'insights'),
      delay: const Duration(milliseconds: 160),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// 7. DISCOVERED LONGITUDINAL PATTERNS (DEEP BIOMARKER INTELLIGENCE)
// ─────────────────────────────────────────────────────────────────────────────
class _DiscoveredPatternsCard extends StatelessWidget {
  final PhaseColors colors;
  final LongitudinalProfile patternProfile;

  const _DiscoveredPatternsCard({
    required this.colors,
    required this.patternProfile,
  });

  @override
  Widget build(BuildContext context) {
    final evalStatus = patternProfile.status;
    final hasPatterns = evalStatus == PatternEvaluationStatus.patternFound;
    final isAnalyzedSteady = evalStatus == PatternEvaluationStatus.analyzedNoPattern;
    final totalLogs = patternProfile.totalLogsAnalyzed;
    final distinctPhases = patternProfile.distinctPhasesWithData;
    final needsPhasesOnly = totalLogs >= 7 && distinctPhases < 2;
    final progress = needsPhasesOnly
        ? (distinctPhases / 2).clamp(0.0, 1.0)
        : (totalLogs / 7).clamp(0.0, 1.0);
    final cardPad = LunaTokens.cardPadding(context);

    final badgeColor = hasPatterns
        ? colors.accent
        : (isAnalyzedSteady ? colors.secondary : colors.primary);
    final badgeLabel = hasPatterns
        ? '${patternProfile.patterns.length} Identified'
        : isAnalyzedSteady
            ? 'Steady baseline'
            : needsPhasesOnly
                ? '$distinctPhases/2 Phases'
                : '$totalLogs/7 Check-ins';

    final statusPill = Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: badgeColor.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(LunaTokens.radiusPill),
        border: Border.all(
          color: badgeColor.withValues(alpha: 0.25),
          width: 1,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: badgeColor,
            ),
          ),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              badgeLabel,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: LunaTypography.label(
                badgeColor,
                fontSize: 11,
                fontWeight: FontWeight.w600,
              ).copyWith(fontFeatures: LunaTypography.liningDigits),
            ),
          ),
        ],
      ),
    );

    return Container(
      width: double.infinity,
      padding: EdgeInsets.all(cardPad),
      decoration: LunaTokens.cardSurface(colors, borderColor: colors.onSurface.withValues(alpha: 0.06)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Header: gives Pattern Intelligence full width so it doesn't squeeze into 2 awkward lines next to badge
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: badgeColor.withValues(alpha: 0.15),
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  Icons.insights_rounded,
                  size: 17,
                  color: badgeColor,
                ),
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Pattern Intelligence',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: LunaTypography.cardTitle(colors.onSurface, fontSize: 20),
                    ),
                    Text(
                      hasPatterns
                          ? 'Longitudinal biomarker discoveries'
                          : isAnalyzedSteady
                              ? 'Evaluated across $totalLogs check-ins'
                              : 'Personal pattern calibration',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: LunaTypography.label(
                        colors.onSurface.withValues(alpha: 0.5),
                        fontSize: 11,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          statusPill,
          const SizedBox(height: 14),

          if (evalStatus == PatternEvaluationStatus.insufficientData) ...[
            // Calibration / Learning State (Calm, dignified, honest — zero "10 of 7" contradictions)
            Container(
              padding: const EdgeInsets.all(15),
              decoration: BoxDecoration(
                color: colors.background.withValues(alpha: 0.4),
                borderRadius: BorderRadius.circular(LunaTokens.radiusInset),
                border: Border.all(
                  color: colors.onSurface.withValues(alpha: 0.05),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    totalLogs == 0
                        ? 'Luna tracks your mood, energy, and symptoms across cycle phases to identify your personal patterns with biological precision.'
                        : needsPhasesOnly
                            ? 'You have $totalLogs wellness check-ins logged, all within one cycle phase. Log in at least one other phase so Luna can compare shifts accurately.'
                            : 'Luna needs at least 7 daily check-ins with symptoms or wellness data across 2 or more cycle phases before declaring personal patterns ($totalLogs of 7 check-ins logged).',
                    style: LunaTypography.body(
                      colors.onSurface.withValues(alpha: 0.68),
                      fontSize: 12,
                      height: 1.5,
                    ),
                  ),
                  const SizedBox(height: 14),

                  // Progress Track
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: SizedBox(
                      height: 6,
                      child: LinearProgressIndicator(
                        value: progress,
                        backgroundColor:
                            colors.onSurface.withValues(alpha: 0.08),
                        valueColor:
                            AlwaysStoppedAnimation<Color>(colors.accent),
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        needsPhasesOnly
                            ? '$totalLogs check-ins logged · $distinctPhases of 2 phases covered'
                            : '$totalLogs of 7 wellness check-ins logged',
                        style: LunaTypography.label(
                          colors.onSurface.withValues(alpha: 0.5),
                          fontSize: 11,
                          fontWeight: FontWeight.w500,
                        ).copyWith(fontFeatures: LunaTypography.liningDigits),
                      ),
                      Text(
                        needsPhasesOnly
                            ? '${2 - distinctPhases} more phase needed'
                            : '${7 - totalLogs} more needed',
                        style: LunaTypography.label(
                          colors.accent,
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                        ).copyWith(fontFeatures: LunaTypography.liningDigits),
                      ),
                    ],
                  ),

                  const SizedBox(height: 14),
                  Text(
                    'Upcoming discoveries',
                    style: LunaTypography.label(
                      colors.onSurface.withValues(alpha: 0.48),
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      _PatternPreviewBadge(
                          iconData: Icons.trending_down_rounded, label: 'Energy dips', colors: colors),
                      _PatternPreviewBadge(
                          iconData: Icons.bolt_rounded, label: 'Stamina peaks', colors: colors),
                      _PatternPreviewBadge(
                          iconData: Icons.favorite_outline_rounded, label: 'Mood shifts', colors: colors),
                      _PatternPreviewBadge(
                          iconData: Icons.water_drop_outlined, label: 'Cramp patterns', colors: colors),
                    ],
                  ),
                ],
              ),
            ),
          ] else if (evalStatus == PatternEvaluationStatus.analyzedNoPattern) ...[
            // Threshold met (>= 7 logs & >= 2 phases), evaluated honestly, no strong pattern shift yet
            Container(
              padding: const EdgeInsets.all(15),
              decoration: BoxDecoration(
                color: colors.background.withValues(alpha: 0.4),
                borderRadius: BorderRadius.circular(LunaTokens.radiusInset),
                border: Border.all(
                  color: colors.onSurface.withValues(alpha: 0.06),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        'Evaluated $totalLogs check-ins across $distinctPhases phases',
                        style: LunaTypography.label(
                          colors.onSurface.withValues(alpha: 0.85),
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ).copyWith(fontFeatures: LunaTypography.liningDigits),
                      ),
                      Text(
                        'No strong shift yet',
                        style: LunaTypography.label(
                          colors.accent,
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Your logged mood, energy, and symptoms have stayed fairly steady across the cycle phases recorded so far, without a recurring dip or spike crossing our threshold yet. Keep checking in to surface subtler shifts over time.',
                    style: LunaTypography.body(
                      colors.onSurface.withValues(alpha: 0.68),
                      fontSize: 12,
                      height: 1.5,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      _PatternPreviewBadge(
                        iconData: Icons.check_circle_outline_rounded,
                        label: '$totalLogs check-ins checked',
                        colors: colors,
                      ),
                      _PatternPreviewBadge(
                        iconData: Icons.pie_chart_outline_rounded,
                        label: '$distinctPhases/4 phases covered',
                        colors: colors,
                      ),
                      _PatternPreviewBadge(
                        iconData: Icons.bolt_rounded,
                        label: '${patternProfile.energyLogsAnalyzed} energy logs',
                        colors: colors,
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ] else ...[
            // Active Discovered Patterns List with Progressive Disclosure
            Text(
              'Recurring hormonal tendencies identified from your logged cycle data. Tap any pattern for deep endocrine breakdown.',
              style: GoogleFonts.dmSans(
                fontSize: 12,
                color: colors.onSurface.withValues(alpha: 0.55),
                height: 1.4,
              ),
            ),
            const SizedBox(height: 14),
            ListView.separated(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: patternProfile.patterns.length,
              separatorBuilder: (context, index) => const SizedBox(height: 10),
              itemBuilder: (context, index) {
                final pattern = patternProfile.patterns[index];
                return _PatternTile(
                  key: ValueKey(pattern.id),
                  pattern: pattern,
                  colors: colors,
                );
              },
            ),
          ],
        ],
      ),
    ).lunaEntrance(
      context,
      play: LunaMotion.claimFirstEntrance(context, 'insights'),
      slideY: 0.03,
    );
  }
}

class _PatternPreviewBadge extends StatelessWidget {
  final IconData iconData;
  final String label;
  final PhaseColors colors;

  const _PatternPreviewBadge({
    required this.iconData,
    required this.label,
    required this.colors,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5.5),
      decoration: BoxDecoration(
        color: colors.onSurface.withValues(alpha: 0.045),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colors.onSurface.withValues(alpha: 0.06)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(iconData, size: 13, color: colors.accent.withValues(alpha: 0.85)),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              label,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: LunaTypography.label(
                colors.onSurface.withValues(alpha: 0.68),
                fontSize: 11,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _PatternTile extends StatefulWidget {
  final DiscoveredPattern pattern;
  final PhaseColors colors;

  const _PatternTile({
    super.key,
    required this.pattern,
    required this.colors,
  });

  @override
  State<_PatternTile> createState() => _PatternTileState();
}

class _PatternTileState extends State<_PatternTile> {
  bool _isExpanded = false;

  @override
  Widget build(BuildContext context) {
    final pattern = widget.pattern;
    final colors = widget.colors;
    final isConfirmed = pattern.confidence.contains('Confirmed') || pattern.confidence.contains('High');

    return AnimatedContainer(
      duration: LunaMotion.duration(context, LunaMotion.standard),
      curve: LunaMotion.easeOut,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colors.background.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: (isConfirmed ? colors.accent : colors.primary).withValues(alpha: _isExpanded ? 0.35 : 0.18),
          width: 1,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Row 1: Emoji, Title, Confidence Badge
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: colors.surface.withValues(alpha: 0.8),
                ),
                child: Center(
                  child: Text(pattern.emoji, style: const TextStyle(fontSize: 18)),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  pattern.title,
                  style: GoogleFonts.dmSans(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: colors.onSurface,
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: (isConfirmed ? colors.accent : colors.primary).withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  pattern.confidence,
                  style: GoogleFonts.dmSans(
                    fontSize: 10,
                    fontWeight: FontWeight.w600,
                    color: isConfirmed ? colors.accent : colors.primary,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),

          // Brief Observation (Clean 1-liner accessible to all users)
          Text(
            pattern.description,
            style: GoogleFonts.dmSans(
              fontSize: 12,
              color: colors.onSurface.withValues(alpha: 0.8),
              height: 1.45,
            ),
          ),
          const SizedBox(height: 12),

          // Footer Row: Cycle Days & Expandable Deep Science Button
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              if (pattern.cycleDays.isNotEmpty)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.schedule_rounded,
                      size: 12,
                      color: colors.onSurface.withValues(alpha: 0.45),
                    ),
                    const SizedBox(width: 5),
                    Text(
                      'Days ${pattern.cycleDays.first}-${pattern.cycleDays.last}',
                      style: GoogleFonts.dmSans(
                        fontSize: 11,
                        fontWeight: FontWeight.w500,
                        color: colors.onSurface.withValues(alpha: 0.55),
                      ),
                    ),
                  ],
                )
              else
                const SizedBox.shrink(),

              // Deep Science Toggle (Opt-in for those who want to dive deep!)
              InkWell(
                onTap: () => setState(() => _isExpanded = !_isExpanded),
                borderRadius: BorderRadius.circular(12),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        _isExpanded ? 'Hide breakdown' : 'Hormonal breakdown',
                        style: GoogleFonts.dmSans(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: colors.accent,
                        ),
                      ),
                      const SizedBox(width: 4),
                      Icon(
                        _isExpanded ? Icons.keyboard_arrow_up_rounded : Icons.keyboard_arrow_down_rounded,
                        size: 14,
                        color: colors.accent,
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),

          // Collapsible Deep Endocrine Breakdown
          AnimatedCrossFade(
            firstChild: const SizedBox(width: double.infinity, height: 0),
            secondChild: Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: colors.surface.withValues(alpha: 0.8),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: colors.accent.withValues(alpha: 0.15),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(Icons.insights_rounded, size: 13, color: colors.accent),
                        const SizedBox(width: 6),
                        Text(
                          'Endocrine Mechanism',
                          style: LunaTypography.label(
                            colors.accent,
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 0.2,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      pattern.clinicalInsight,
                      style: GoogleFonts.dmSans(
                        fontSize: 11,
                        color: colors.onSurface.withValues(alpha: 0.75),
                        height: 1.45,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            crossFadeState: _isExpanded ? CrossFadeState.showSecond : CrossFadeState.showFirst,
            duration: const Duration(milliseconds: 200),
          ),
        ],
      ),
    );
  }
}
