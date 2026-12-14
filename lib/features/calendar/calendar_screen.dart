import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/intl.dart';
import '../../core/services/storage_service.dart';
import '../../core/constants/phase_constants.dart';
import '../../core/models/log_entry.dart';
import '../../core/models/period_entry.dart';
import '../../core/models/user_profile.dart';
import '../../core/providers/cycle_provider.dart';
import '../../core/providers/theme_provider.dart';
import '../../core/services/cycle_engine.dart';
import '../../core/services/cycle_daily_intelligence.dart';
import '../../core/services/period_action_decision.dart';
import '../../core/theme/luna_tokens.dart';
import '../../shared/widgets/bottom_nav.dart';
import '../../shared/widgets/luna_dialogs.dart';
import '../../shared/widgets/period_action_helpers.dart';

class CalendarScreen extends ConsumerStatefulWidget {
  const CalendarScreen({super.key});

  @override
  ConsumerState<CalendarScreen> createState() => _CalendarScreenState();
}

class _CalendarScreenState extends ConsumerState<CalendarScreen> with WidgetsBindingObserver {
  late DateTime _focusedMonth = DateTime(
    CycleEngine.currentNow().year,
    CycleEngine.currentNow().month,
  );
  late DateTime _selectedDay = CycleEngine.currentNow().toCalendarDate();
  DateTime _knownToday = CycleEngine.currentNow().toCalendarDate();
  late final ScrollController _scrollController =
      LunaScrollMemory.attachController('calendar_scroll', context: context);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    _scrollController.dispose();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Future<bool> didPopRoute() async {
    if (!mounted) return false;
    if (context.canPop()) {
      context.pop();
      return true;
    }
    context.go('/home');
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final colors = ref.watch(phaseColorsProvider);
    final profile = ref.watch(profileProvider);
    final logEntries = ref.watch(logEntriesProvider);
    final periodHistory = ref.watch(periodHistoryProvider);
    final isCycleLengthUnknown = ref.watch(isCycleLengthUnknownProvider) ||
        CycleEngine.hasVariableIntervals(periodHistory);
    final today = ref.watch(currentCalendarDateProvider);

    if (today.calendarDaysDifference(_knownToday) != 0) {
      final wasOnOldToday = _selectedDay.calendarDaysDifference(_knownToday) == 0;
      final wasInOldMonth =
          _focusedMonth.year == _knownToday.year && _focusedMonth.month == _knownToday.month;
      _knownToday = today;
      if (wasOnOldToday) {
        _selectedDay = today;
      }
      if (wasInOldMonth) {
        _focusedMonth = DateTime(today.year, today.month);
      }
    }

    final isViewingCurrentMonth =
        _focusedMonth.year == today.year && _focusedMonth.month == today.month;
    final isSelectedToday =
        _selectedDay.year == today.year && _selectedDay.month == today.month && _selectedDay.day == today.day;

    final gutter = LunaTokens.pageGutter(context);
    final compact = LunaTokens.isCompactWidth(context);
    final topInset = MediaQuery.paddingOf(context).top;

    return Scaffold(
      backgroundColor: colors.background,
      body: Stack(
        children: [
          // Ambient glow circles
          Positioned(
            top: -100,
            right: -60,
            child: Container(
              width: 260,
              height: 260,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: RadialGradient(
                  colors: [colors.primary.withValues(alpha: 0.14), Colors.transparent],
                ),
              ),
            ),
          ),
          Positioned(
            bottom: 120,
            left: -50,
            child: Container(
              width: 220,
              height: 220,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: RadialGradient(
                  colors: [colors.accent.withValues(alpha: 0.08), Colors.transparent],
                ),
              ),
            ),
          ),

          SafeArea(
            bottom: false,
            child: SingleChildScrollView(
              controller: _scrollController,
              padding: EdgeInsets.only(bottom: LunaTokens.navBottomClearance(context)),
              child: Column(
                children: [
                  // ── Header Row ────────────────────────────────────────────────
                  Padding(
                    padding: EdgeInsets.fromLTRB(gutter, 14, gutter, 0),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Cycle Rhythm',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: LunaTypography.displaySerif(
                                  colors.onSurface,
                                  fontSize: compact ? 25 : 28,
                                ),
                              ),
                              const SizedBox(height: 1),
                              Text(
                                ref.watch(hasCycleAnchorProvider)
                                    ? (isCycleLengthUnknown ||
                                            CycleEngine.hasVariableIntervals(
                                                periodHistory)
                                        ? 'Calibrating rhythm · Learning from your history'
                                        : '${profile?.averageCycleLength ?? 28}-day rhythm · Predictions synced')
                                    : 'Cycle Blueprint · Tap date to log',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: LunaTypography.label(
                                  colors.onSurface.withValues(alpha: 0.54),
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),

                        // Quick Jump to Today (if not on today)
                        if (!isSelectedToday || !isViewingCurrentMonth)
                          GestureDetector(
                            onTap: () {
                              setState(() {
                                _focusedMonth = DateTime(today.year, today.month);
                                _selectedDay = today;
                              });
                            },
                            child: Container(
                              margin: const EdgeInsets.only(right: 6),
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                              decoration: BoxDecoration(
                                color: colors.primary.withValues(alpha: 0.18),
                                borderRadius: BorderRadius.circular(16),
                                border: Border.all(color: colors.primary.withValues(alpha: 0.35)),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(Icons.today_rounded, size: 12, color: colors.accent),
                                  const SizedBox(width: 4),
                                  Text(
                                    'Today',
                                    style: LunaTypography.label(
                                      colors.accent,
                                      fontSize: 11,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),

                        // Phase Guide Pill
                        _PhaseLegendButton(
                          colors: colors,
                          profile: profile,
                          isCycleLengthUnknown: isCycleLengthUnknown,
                        ),
                      ],
                    ),
                  ),

                  const SizedBox(height: 14),

                  // ── Month Navigator Glass Capsule ─────────────────────────────
                  Padding(
                    padding: EdgeInsets.symmetric(horizontal: gutter),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                      decoration: BoxDecoration(
                        color: colors.surface.withValues(alpha: 0.55),
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(color: colors.onSurface.withValues(alpha: 0.08)),
                      ),
                      child: Row(
                        children: [
                          IconButton(
                            icon: Icon(Icons.chevron_left_rounded,
                                color: colors.onSurface.withValues(alpha: 0.7), size: 22),
                            onPressed: () => setState(() => _focusedMonth =
                                DateTime(_focusedMonth.year, _focusedMonth.month - 1)),
                            visualDensity: VisualDensity.compact,
                          ),
                          Expanded(
                            child: Center(
                              child: AnimatedSwitcher(
                                duration: LunaMotion.duration(
                                  context,
                                  LunaMotion.standard,
                                ),
                                child: Text(
                                  DateFormat('MMMM yyyy').format(_focusedMonth),
                                  key: ValueKey(_focusedMonth),
                                  style: LunaTypography.cardTitle(
                                    colors.onSurface,
                                    fontSize: 20,
                                  ),
                                ),
                              ),
                            ),
                          ),
                          IconButton(
                            icon: Icon(Icons.chevron_right_rounded,
                                color: colors.onSurface.withValues(alpha: 0.7), size: 22),
                            onPressed: () => setState(() => _focusedMonth =
                                DateTime(_focusedMonth.year, _focusedMonth.month + 1)),
                            visualDensity: VisualDensity.compact,
                          ),
                        ],
                      ),
                    ),
                  ),

                  const SizedBox(height: 12),

                  // ── Weekday Headers ───────────────────────────────────────────
                  Padding(
                    padding: EdgeInsets.symmetric(horizontal: compact ? 10 : 14),
                    child: Row(
                      children: ['SUN', 'MON', 'TUE', 'WED', 'THU', 'FRI', 'SAT'].map((d) {
                        final isWeekend = d == 'SUN' || d == 'SAT';
                        return Expanded(
                          child: Center(
                            child: Text(
                              d,
                              maxLines: 1,
                              style: LunaTypography.eyebrow(
                                isWeekend
                                    ? colors.primary.withValues(alpha: 0.65)
                                    : colors.onSurface.withValues(alpha: 0.36),
                                fontSize: compact ? 9 : 10,
                                letterSpacing: 0.7,
                              ),
                            ),
                          ),
                        );
                      }).toList(),
                    ),
                  ),

                  const SizedBox(height: 4),

                  // ── Calendar Grid ─────────────────────────────────────────────
                  if (profile != null)
                    Padding(
                      padding: EdgeInsets.symmetric(horizontal: compact ? 10 : 14),
                      child: _CalendarGrid(
                        focusedMonth: _focusedMonth,
                        selectedDay: _selectedDay,
                        profile: profile,
                        colors: colors,
                        logEntries: logEntries,
                        periodHistory: periodHistory,
                        isCycleLengthUnknown: isCycleLengthUnknown,
                        onDayTap: (d) => setState(() => _selectedDay = d),
                      ),
                    )
                  else
                    const SizedBox(height: 240),

                  const SizedBox(height: 14),

                  // ── Selected Day Interactive Detail Card ──────────────────────
                  Padding(
                    padding: EdgeInsets.symmetric(horizontal: gutter),
                    child: profile != null
                        ? _SelectedDayCard(
                            selectedDay: _selectedDay,
                            profile: profile,
                            colors: colors,
                            logEntries: logEntries,
                            periodHistory: periodHistory,
                            isCycleLengthUnknown: isCycleLengthUnknown,
                          )
                        : const SizedBox(),
                  ),
                ],
              ),
            ),
          ),

          if (topInset > 0)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              height: topInset + 22,
              child: IgnorePointer(
                child: Container(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      stops: const [0.0, 0.72, 1.0],
                      colors: [
                        colors.background,
                        colors.background.withValues(alpha: 0.92),
                        colors.background.withValues(alpha: 0),
                      ],
                    ),
                  ),
                ),
              ),
            ),

          // Floating bottom nav
          const Positioned(
            bottom: 0,
            left: 0,
            right: 0,
            child: LunaBottomNav(currentIndex: 1),
          ),
        ],
      ),
    );
  }
}

// ── Phase Legend Button & Modal ────────────────────────────────────────────────
class _PhaseLegendButton extends StatelessWidget {
  final PhaseColors colors;
  final UserProfile? profile;
  final bool isCycleLengthUnknown;
  const _PhaseLegendButton({
    required this.colors,
    this.profile,
    this.isCycleLengthUnknown = false,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: () => _showLegend(context),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: colors.surface.withValues(alpha: 0.65),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: colors.onSurface.withValues(alpha: 0.08)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 7,
              height: 7,
              decoration: const BoxDecoration(
                color: Color(0xFFD94F6E),
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 4),
            Container(
              width: 7,
              height: 7,
              decoration: const BoxDecoration(
                color: Color(0xFF4CAF87),
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 4),
            Container(
              width: 7,
              height: 7,
              decoration: const BoxDecoration(
                color: Color(0xFFF2B43A),
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 6),
            Icon(Icons.help_outline_rounded,
                size: 13, color: colors.onSurface.withValues(alpha: 0.4)),
          ],
        ),
      ),
    );
  }

  void _showLegend(BuildContext context) {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (_) => _LegendSheet(
        colors: colors,
        profile: profile,
        isCycleLengthUnknown: isCycleLengthUnknown,
      ),
    );
  }
}

class _LegendSheet extends StatelessWidget {
  final PhaseColors colors;
  final UserProfile? profile;
  final bool isCycleLengthUnknown;
  const _LegendSheet({
    required this.colors,
    this.profile,
    this.isCycleLengthUnknown = false,
  });

  @override
  Widget build(BuildContext context) {
    final cycleLen = profile?.averageCycleLength ?? 28;
    final periodLen = profile?.averagePeriodLength ?? 5;
    final ranges = PhaseConstants.phaseRanges(cycleLen, periodLength: periodLen);
    String fmtRange(CyclePhase p) {
      if (isCycleLengthUnknown && p != CyclePhase.menstrual) {
        return 'Calibrating rhythm';
      }
      final r = ranges[p];
      if (r == null) return 'Cycle adaptive';
      return r.$1 == r.$2 ? 'Day ${r.$1}' : 'Days ${r.$1}-${r.$2}';
    }
    final items = [
      (
        const Color(0xFFD94F6E),
        '🩸',
        'Menstrual Phase',
        '${fmtRange(CyclePhase.menstrual)} · Period flow & deep system reset'
      ),
      (
        const Color(0xFF4CAF87),
        '🌱',
        'Follicular Phase',
        '${fmtRange(CyclePhase.follicular)} · Rising estrogen & mental drive'
      ),
      (
        const Color(0xFFF2B43A),
        '✨',
        'Estimated ovulation',
        '${fmtRange(CyclePhase.ovulatory)} · Timing varies by cycle'
      ),
      (
        const Color(0xFFE8A87C),
        '🍂',
        'Early Luteal',
        '${fmtRange(CyclePhase.earlyLuteal)} · Calming progesterone & focus'
      ),
      (
        const Color(0xFF9B84D4),
        '🌙',
        'Late Luteal (PMS)',
        '${fmtRange(CyclePhase.lateLuteal)} · Amygdala sensitivity & gentle pacing'
      ),
    ];

    return Container(
      margin: const EdgeInsets.all(16),
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(30),
        border: Border.all(color: colors.primary.withValues(alpha: 0.25), width: 1.2),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Typical phase ranges',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: GoogleFonts.cormorantGaramond(
                    fontSize: 22,
                    fontWeight: FontWeight.w700,
                    color: colors.onSurface,
                  ),
                ),
              ),
              IconButton(
                icon: Icon(Icons.close_rounded, color: colors.onSurface.withValues(alpha: 0.4), size: 20),
                onPressed: () => Navigator.of(context).pop(),
              ),
            ],
          ),
          const SizedBox(height: 16),
          ...items.map((item) => Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Row(
                  children: [
                    Container(
                      width: 10,
                      height: 10,
                      decoration: BoxDecoration(color: item.$1, shape: BoxShape.circle),
                    ),
                    const SizedBox(width: 12),
                    Text(item.$2, style: const TextStyle(fontSize: 16)),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            item.$3,
                            style: GoogleFonts.dmSans(
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                              color: colors.onSurface,
                            ),
                          ),
                          Text(
                            item.$4,
                            style: GoogleFonts.dmSans(
                              fontSize: 11,
                              color: colors.onSurface.withValues(alpha: 0.5),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              )),
        ],
      ),
    );
  }
}

// ── Calendar Grid ─────────────────────────────────────────────────────────────
class _CalendarGrid extends StatelessWidget {
  final DateTime focusedMonth;
  final DateTime selectedDay;
  final UserProfile profile;
  final PhaseColors colors;
  final List<LogEntry> logEntries;
  final List<PeriodEntry> periodHistory;
  final bool isCycleLengthUnknown;
  final ValueChanged<DateTime> onDayTap;

  const _CalendarGrid({
    required this.focusedMonth,
    required this.selectedDay,
    required this.profile,
    required this.colors,
    required this.logEntries,
    required this.periodHistory,
    required this.isCycleLengthUnknown,
    required this.onDayTap,
  });

  Color _phaseColor(CyclePhase phase) {
    switch (phase) {
      case CyclePhase.menstrual:
        return const Color(0xFFD94F6E);
      case CyclePhase.follicular:
        return const Color(0xFF4CAF87);
      case CyclePhase.ovulatory:
        return const Color(0xFFF2B43A);
      case CyclePhase.earlyLuteal:
        return const Color(0xFFE8A87C);
      case CyclePhase.lateLuteal:
        return const Color(0xFF9B84D4);
    }
  }

  @override
  Widget build(BuildContext context) {
    final firstDay = DateTime(focusedMonth.year, focusedMonth.month, 1);
    final daysInMonth = DateTime(focusedMonth.year, focusedMonth.month + 1, 0).day;
    final startWeekday = firstDay.weekday % 7; // Sun=0
    final today = DateTime.now();
    final hasAnchor = profile.lastPeriodStart != null || periodHistory.isNotEmpty;
    final textScale = MediaQuery.textScalerOf(context).scale(13) / 13.0;

    return LayoutBuilder(
      builder: (context, constraints) {
        final cellWidth = constraints.maxWidth / 7.0;
        final circleSize = (cellWidth * 0.68).clamp(26.0, 34.0);
        final minCellHeight = (circleSize + 12.0 * textScale.clamp(1.0, 1.5)).clamp(38.0, 56.0);
        final cellHeight = minCellHeight > cellWidth ? minCellHeight : cellWidth * 0.96;
        final aspectRatio = cellWidth / cellHeight;

        final cells = <Widget>[];
        for (int i = 0; i < startWeekday; i++) {
          cells.add(const SizedBox());
        }

        for (int day = 1; day <= daysInMonth; day++) {
          final date = DateTime(focusedMonth.year, focusedMonth.month, day);
          final isToday = date.year == today.year && date.month == today.month && date.day == today.day;
          final isSelected =
              date.year == selectedDay.year && date.month == selectedDay.month && date.day == selectedDay.day;

          final isConfirmedStart = hasAnchor && CycleEngine.isConfirmedPeriodStart(date, periodHistory);
          final phase = hasAnchor
              ? CycleEngine.phaseForDate(
                  date,
                  profile,
                  periodHistory: periodHistory,
                  isCycleLengthUnknown: isCycleLengthUnknown,
                )
              : null;
          final phaseColor = phase != null ? _phaseColor(phase) : colors.accent.withValues(alpha: 0.3);
          final dayLog = logEntries.where((e) =>
              e.date.year == date.year && e.date.month == date.month && e.date.day == date.day).firstOrNull;
          final hasActiveFlow = dayLog != null &&
              ((dayLog.flow != null && dayLog.flow != FlowLevel.spotting) || dayLog.periodStarted);
          final isMenstrual = hasAnchor && (phase == CyclePhase.menstrual || isConfirmedStart || hasActiveFlow);
          final isOvulation = hasAnchor && phase == CyclePhase.ovulatory && !isConfirmedStart && !hasActiveFlow;
          final hasLog = dayLog != null && dayLog.hasBiomarkerData;

          cells.add(
            GestureDetector(
              onTap: () => onDayTap(date),
              behavior: HitTestBehavior.opaque,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                mainAxisSize: MainAxisSize.min,
                children: [
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 180),
                    width: circleSize,
                    height: circleSize,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: isSelected
                          ? colors.primary
                          : isConfirmedStart
                              ? const Color(0xFFD94F6E)
                              : isMenstrual
                                  ? const Color(0xFFD94F6E).withValues(
                                      alpha: hasActiveFlow ||
                                              periodHistory.any((p) =>
                                                  p.endDate != null &&
                                                  !date.isBefore(p.startDate) &&
                                                  !date.isAfter(p.endDate!))
                                          ? 0.22
                                          : 0.09)
                                  : isToday
                                      ? colors.primary.withValues(alpha: 0.14)
                                      : Colors.transparent,
                      border: isSelected
                          ? null
                          : isToday
                              ? Border.all(color: colors.accent, width: 1.5)
                              : isOvulation
                                  ? Border.all(
                                      color: const Color(0xFFF2B43A).withValues(alpha: 0.4),
                                      width: 1.2,
                                    )
                                  : null,
                      boxShadow: isSelected
                          ? [
                              BoxShadow(
                                color: colors.primary.withValues(alpha: 0.4),
                                blurRadius: 8,
                                offset: const Offset(0, 2),
                              ),
                            ]
                          : isConfirmedStart
                              ? [
                                  BoxShadow(
                                    color: const Color(0xFFD94F6E).withValues(alpha: 0.35),
                                    blurRadius: 6,
                                    offset: const Offset(0, 2),
                                  ),
                                ]
                              : null,
                    ),
                    child: Center(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          '$day',
                          style: LunaTypography.label(
                            isSelected || isConfirmedStart
                                ? Colors.white
                                : isMenstrual
                                    ? const Color(0xFFFF8FA3)
                                    : colors.onSurface.withValues(alpha: isToday ? 1.0 : 0.8),
                            fontSize: circleSize < 30 ? 12 : 13,
                            fontWeight: isSelected || isToday || isConfirmedStart
                                ? FontWeight.w700
                                : FontWeight.w500,
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 3),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      if (hasAnchor && phase != null)
                        Container(
                          width: 4.5,
                          height: 4.5,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: isConfirmedStart
                                ? const Color(0xFFD94F6E)
                                : phaseColor.withValues(alpha: 0.85),
                          ),
                        ),
                      if (hasLog) ...[
                        const SizedBox(width: 3),
                        Container(
                          width: 4.5,
                          height: 4.5,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: colors.accent,
                          ),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
          );
        }

        return GridView.count(
          crossAxisCount: 7,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          childAspectRatio: aspectRatio,
          children: cells,
        );
      },
    );
  }
}

// ── Selected Day Info Card ───────────────────────────────────────────────────
class _SelectedDayCard extends ConsumerStatefulWidget {
  final DateTime selectedDay;
  final UserProfile profile;
  final PhaseColors colors;
  final List<LogEntry> logEntries;
  final List<PeriodEntry> periodHistory;
  final bool isCycleLengthUnknown;

  const _SelectedDayCard({
    required this.selectedDay,
    required this.profile,
    required this.colors,
    required this.logEntries,
    required this.periodHistory,
    required this.isCycleLengthUnknown,
  });

  @override
  ConsumerState<_SelectedDayCard> createState() => _SelectedDayCardState();
}

class _SelectedDayCardState extends ConsumerState<_SelectedDayCard> {
  bool _mutatingPeriod = false;

  Future<void> _runGuarded(Future<void> Function() task) async {
    if (_mutatingPeriod) return;
    setState(() => _mutatingPeriod = true);
    try {
      await task();
    } on StateError catch (e) {
      if (mounted) {
        showLunaSnackBar(context,
            colors: widget.colors, message: e.message, isError: true);
      }
    } finally {
      if (mounted) {
        setState(() => _mutatingPeriod = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final selectedDay = widget.selectedDay;
    final profile = widget.profile;
    final colors = widget.colors;
    final logEntries = widget.logEntries;
    final periodHistory = widget.periodHistory;
    final isCycleLengthUnknown = widget.isCycleLengthUnknown;

    final hasAnchor = profile.lastPeriodStart != null || periodHistory.isNotEmpty;
    final today = ref.watch(currentCalendarDateProvider);
    final savedFlow = logEntries
        .where((e) => e.date.calendarDaysDifference(selectedDay) == 0)
        .firstOrNull
        ?.flow;
    final state = hasAnchor
        ? CycleEngine.calculateForDate(
            profile,
            selectedDay,
            asOf: today,
            observedFlow: savedFlow != null && savedFlow != FlowLevel.spotting,
            periodHistory: periodHistory,
            isCycleLengthUnknown: isCycleLengthUnknown,
          )
        : null;

    final target = DateTime(selectedDay.year, selectedDay.month, selectedDay.day);
    final isToday = target.isAtSameMomentAs(today);
    final isPast = target.isBefore(today);
    final isFuture = target.isAfter(today);
    final daysFromToday = target.calendarDaysDifference(today);

    // Check if user logged on this selected date
    LogEntry? entry;
    for (final e in logEntries) {
      if (e.date.year == selectedDay.year &&
          e.date.month == selectedDay.month &&
          e.date.day == selectedDay.day) {
        entry = e;
        break;
      }
    }

    final isPhaseCalibrating = state?.isPhaseCalibrating ?? false;
    final phase = isPhaseCalibrating ? null : state?.phase;
    final phaseInfo = phase != null ? PhaseConstants.getPhaseInfo(phase) : null;

    Color phaseAccent;
    if (phase != null) {
      switch (phase) {
        case CyclePhase.menstrual:
          phaseAccent = const Color(0xFFD94F6E);
          break;
        case CyclePhase.follicular:
          phaseAccent = const Color(0xFF4CAF87);
          break;
        case CyclePhase.ovulatory:
          phaseAccent = const Color(0xFFF2B43A);
          break;
        case CyclePhase.earlyLuteal:
          phaseAccent = const Color(0xFFE8A87C);
          break;
        case CyclePhase.lateLuteal:
          phaseAccent = const Color(0xFF9B84D4);
          break;
      }
    } else {
      phaseAccent = colors.accent;
    }
    final dayNumber = state?.dayOfCycle ?? 0;
    final ctxForDay = CycleEngine.findCycleContext(selectedDay, profile, periodHistory);
    final dayGuidance = phase != null
        ? CycleDailyIntelligence.getGuidance(
            dayNumber,
            phase,
            cycleLength: ctxForDay?.cycleLength ?? profile.averageCycleLength,
            periodLength: ctxForDay?.periodLength ?? profile.averagePeriodLength,
            observedFlow: entry?.flow,
            isCalibrating: state?.isPhaseCalibrating ?? false,
          )
        : null;

    final decision = PeriodActionDecision.evaluate(
      selectedDate: selectedDay,
      today: today,
      profile: profile,
      periodHistory: periodHistory,
      dayLog: entry,
      isCycleLengthUnknown: isCycleLengthUnknown,
      cycleState: state,
    );

    final isConfirmedStart = decision.isConfirmedStart;
    final isRecordedEndDate = decision.isRecordedEndDate;
    final isOngoingBleed = decision.isOngoingBleed;
    final isRecentlyEnded = decision.isRecentlyEnded;
    final daysDiff = decision.daysSinceStart;
    final hasCheckIn = entry != null && entry.hasBiomarkerData;
    final ctx = hasAnchor
        ? CycleEngine.findCycleContext(selectedDay, profile, periodHistory)
        : null;
    final isExtendedCycleDay = !isFuture &&
        !isCycleLengthUnknown &&
        ctx != null &&
        !ctx.isClosed &&
        daysDiff != null &&
        (daysDiff + 1) > ctx.cycleLength &&
        !isConfirmedStart;


    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: colors.surface.withValues(alpha: 0.65),
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: phaseAccent.withValues(alpha: 0.25), width: 1.2),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          // ── Row 1: Date + Phase pill (Overflow-immune, zero truncation) ─
          SizedBox(
            width: double.infinity,
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              runSpacing: 6,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      isToday ? 'Today' : DateFormat('EEEE, d MMMM').format(selectedDay),
                      style: GoogleFonts.cormorantGaramond(
                        fontSize: 19,
                        fontWeight: FontWeight.w700,
                        color: colors.onSurface,
                      ),
                    ),
                    Text(
                      isToday
                          ? DateFormat('d MMMM yyyy').format(selectedDay)
                          : isFuture
                              ? (daysFromToday == 1 ? 'Tomorrow' : 'In $daysFromToday days')
                              : (daysFromToday == -1 ? 'Yesterday' : '${-daysFromToday} days ago'),
                      style: GoogleFonts.dmSans(
                        fontSize: 11,
                        color: colors.onSurface.withValues(alpha: 0.45),
                      ),
                    ),
                  ],
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4.5),
                  decoration: BoxDecoration(
                    color: (hasAnchor && phase != null ? phaseAccent : colors.accent).withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(
                      color: (hasAnchor && phase != null ? phaseAccent : colors.accent).withValues(alpha: 0.25),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        isPhaseCalibrating
                            ? '🌙'
                            : (phaseInfo != null ? phaseInfo.emoji : '✨'),
                        style: const TextStyle(fontSize: 12),
                      ),
                      const SizedBox(width: 5),
                      Flexible(
                        child: Text(
                          isPhaseCalibrating
                              ? 'Calibrating · Day ${state?.dayOfCycle ?? 0}'
                              : phaseInfo != null
                                  ? (isFuture
                                      ? 'Est. ${phaseInfo.name}'
                                      : isExtendedCycleDay
                                          ? 'Cycle Day ${daysDiff + 1}'
                                          : '${(isConfirmedStart || (isOngoingBleed && decision.recordedEndDate != null) || isRecordedEndDate || (entry?.flow != null && entry?.flow != FlowLevel.spotting)) ? '' : 'Est. '}${phaseInfo.name} · Day ${state?.dayOfCycle ?? 0}')
                                  : (hasAnchor
                                      ? 'Unrecorded Cycle'
                                      : 'Day View'),
                          style: GoogleFonts.dmSans(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: hasAnchor && phase != null ? phaseAccent : colors.accent,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),

          const SizedBox(height: 12),

          // ── Consolidated Cycle Status / Period Start & End Controls ──────
          if (isConfirmedStart || isRecordedEndDate || isOngoingBleed || isRecentlyEnded) ...[
            Divider(height: 1, color: colors.onSurface.withValues(alpha: 0.08)),
            const SizedBox(height: 12),
          ],
          if (isConfirmedStart) ...[
            Container(
              width: double.infinity,
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
              decoration: BoxDecoration(
                color: const Color(0xFFD94F6E).withValues(alpha: 0.09),
                borderRadius: BorderRadius.circular(14),
                border: Border(
                  left: BorderSide(
                    color: const Color(0xFFD94F6E).withValues(alpha: 0.78),
                    width: 3,
                  ),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.water_drop_rounded, size: 14, color: Color(0xFFD94F6E)),
                      const SizedBox(width: 7),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              decision.statusHeadline,
                              style: LunaTypography.label(
                                colors.onSurface,
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            if (decision.statusDetail != null)
                              Text(
                                decision.statusDetail!,
                                style: LunaTypography.label(
                                  colors.onSurface.withValues(alpha: 0.62),
                                  fontSize: 11,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                          ],
                        ),
                      ),
                      if (decision.matchingPeriod != null)
                        GestureDetector(
                          onTap: _mutatingPeriod
                              ? null
                              : () => _editConfirmedStartDate(
                                    context,
                                    ref,
                                    colors,
                                    decision.matchingPeriod!,
                                  ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            child: Text(
                              'Edit',
                              style: LunaTypography.label(
                                colors.accent.withValues(alpha: 0.9),
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ),
                      GestureDetector(
                        onTap: _mutatingPeriod
                            ? null
                            : () => _showRemovePeriodDialog(
                                  context,
                                  colors,
                                  ref,
                                  selectedDay,
                                  periodHistory,
                                ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          child: Text(
                            isToday ? 'Undo' : 'Remove',
                            style: LunaTypography.label(
                              const Color(0xFFFF8FA3).withValues(alpha: 0.85),
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (!isFuture) ...[
                    const SizedBox(height: 9),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        if (isRecordedEndDate)
                          _CalendarActionPill(
                            icon: Icons.edit_outlined,
                            label: 'Change end',
                            borderColor: const Color(0xFF4CAF87).withValues(alpha: 0.45),
                            bgColor: const Color(0xFF4CAF87).withValues(alpha: 0.12),
                            fgColor: const Color(0xFF4CAF87),
                            onTap: _mutatingPeriod
                                ? () {}
                                : () => _showClearPeriodEndedDialog(context, colors, ref, selectedDay),
                          )
                        else if (decision.endActionLabel != null)
                          _CalendarActionPill(
                            icon: Icons.stop_circle_outlined,
                            label: decision.endActionLabel!,
                            borderColor: colors.accent.withValues(alpha: 0.42),
                            bgColor: colors.primary.withValues(alpha: 0.14),
                            fgColor: colors.accent,
                            onTap: _mutatingPeriod
                                ? () {}
                                : () => _showPeriodEndedDialog(
                                      context,
                                      colors,
                                      ref,
                                      selectedDay,
                                      1,
                                      isToday: isToday,
                                    ),
                          ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 12),
          ] else if (isRecordedEndDate && !isFuture) ...[
            Container(
              width: double.infinity,
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
              decoration: BoxDecoration(
                color: const Color(0xFF4CAF87).withValues(alpha: 0.09),
                borderRadius: BorderRadius.circular(14),
                border: Border(
                  left: BorderSide(
                    color: const Color(0xFF4CAF87).withValues(alpha: 0.78),
                    width: 3,
                  ),
                ),
              ),
              child: SizedBox(
                width: double.infinity,
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.check_circle_outline_rounded, size: 15, color: Color(0xFF4CAF87)),
                        const SizedBox(width: 7),
                        Flexible(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                decision.statusHeadline,
                                style: LunaTypography.label(
                                  colors.onSurface.withValues(alpha: 0.92),
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              if (decision.statusDetail != null)
                                Text(
                                  decision.statusDetail!,
                                  style: LunaTypography.label(
                                    colors.onSurface.withValues(alpha: 0.62),
                                    fontSize: 11,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    _CalendarActionPill(
                      icon: Icons.edit_outlined,
                      label: 'Change',
                      borderColor: colors.accent.withValues(alpha: 0.38),
                      bgColor: colors.primary.withValues(alpha: 0.1),
                      fgColor: colors.accent,
                      onTap: _mutatingPeriod
                          ? () {}
                          : () => _showClearPeriodEndedDialog(context, colors, ref, selectedDay),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
          ] else if (isOngoingBleed && !isFuture) ...[
            Container(
              width: double.infinity,
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
              decoration: BoxDecoration(
                color: const Color(0xFFD94F6E).withValues(alpha: 0.07),
                borderRadius: BorderRadius.circular(14),
                border: Border(
                  left: BorderSide(
                    color: const Color(0xFFD94F6E).withValues(alpha: 0.55),
                    width: 3,
                  ),
                ),
              ),
              child: SizedBox(
                width: double.infinity,
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.water_drop_rounded, size: 13, color: Color(0xFFD94F6E)),
                        const SizedBox(width: 7),
                        Flexible(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                decision.statusHeadline,
                                style: LunaTypography.label(
                                  colors.onSurface.withValues(alpha: 0.88),
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              if (decision.statusDetail != null)
                                Text(
                                  decision.statusDetail!,
                                  style: LunaTypography.label(
                                    colors.onSurface.withValues(alpha: 0.58),
                                    fontSize: 11,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    if (decision.endActionLabel != null &&
                        decision.periodDayNumber != null)
                      _CalendarActionPill(
                        icon: Icons.stop_circle_outlined,
                        label: decision.endActionLabel!,
                        borderColor: colors.accent.withValues(alpha: 0.42),
                        bgColor: colors.primary.withValues(alpha: 0.14),
                        fgColor: colors.accent,
                        onTap: _mutatingPeriod
                            ? () {}
                            : () => _showPeriodEndedDialog(
                                  context,
                                  colors,
                                  ref,
                                  selectedDay,
                                  decision.periodDayNumber!,
                                  isToday: isToday,
                                ),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
          ] else if (isRecentlyEnded && !isFuture) ...[
            Container(
              width: double.infinity,
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
              decoration: BoxDecoration(
                color: const Color(0xFF4CAF87).withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(14),
                border: Border(
                  left: BorderSide(
                    color: const Color(0xFF4CAF87).withValues(alpha: 0.65),
                    width: 3,
                  ),
                ),
              ),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        decision.statusHeadline,
                        style: LunaTypography.label(
                          colors.onSurface.withValues(alpha: 0.9),
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (decision.statusDetail != null)
                        Text(
                          decision.statusDetail!,
                          style: LunaTypography.label(
                            colors.onSurface.withValues(alpha: 0.6),
                            fontSize: 11,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                    ],
                  ),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      _CalendarActionPill(
                        icon: Icons.edit_outlined,
                        label: 'Change end',
                        borderColor: colors.onSurface.withValues(alpha: 0.18),
                        bgColor: colors.surface.withValues(alpha: 0.55),
                        fgColor: colors.onSurface.withValues(alpha: 0.78),
                        onTap: _mutatingPeriod
                            ? () {}
                            : () => _showClearPeriodEndedDialog(
                                  context,
                                  colors,
                                  ref,
                                  decision.recordedEndDate!,
                                ),
                      ),
                      _CalendarActionPill(
                        icon: Icons.water_drop_outlined,
                        label: isToday ? 'Still bleeding' : 'Extend',
                        borderColor: const Color(0xFFD94F6E).withValues(alpha: 0.35),
                        bgColor: const Color(0xFFD94F6E).withValues(alpha: 0.1),
                        fgColor: const Color(0xFFFF8FA3),
                        onTap: _mutatingPeriod
                            ? () {}
                            : () => _extendPeriodToDate(
                                  context,
                                  ref,
                                  colors,
                                  selectedDay,
                                  entry,
                                  confirmOnly: true,
                                ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
          ],

          // ── Logged State Summary (Integrated Editorial Row, not double-boxed) ──
          if (hasCheckIn) ...[
            if (!isConfirmedStart && !isRecordedEndDate && !isOngoingBleed && !isRecentlyEnded) ...[
              Divider(height: 1, color: colors.onSurface.withValues(alpha: 0.08)),
              const SizedBox(height: 12),
            ],
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Container(
                      width: 32,
                      height: 32,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: colors.primary.withValues(alpha: 0.14),
                        border: Border.all(
                          color: colors.primary.withValues(alpha: 0.24),
                          width: 0.9,
                        ),
                      ),
                      child: Center(
                        child: entry.mood != null
                            ? Text(
                                entry.mood!.emoji,
                                style: const TextStyle(fontSize: 16),
                              )
                            : Icon(
                                entry.symptoms.isNotEmpty
                                    ? Icons.spa_outlined
                                    : Icons.checklist_rounded,
                                size: 16,
                                color: colors.accent,
                              ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            entry.mood != null
                                ? 'MOOD LOGGED'
                                : (entry.symptoms.isNotEmpty
                                    ? 'SYMPTOMS LOGGED'
                                    : 'DAILY OBSERVATIONS'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: LunaTypography.eyebrow(
                              colors.accent.withValues(alpha: 0.85),
                              fontSize: 9.5,
                              letterSpacing: 0.85,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            entry.mood?.label ??
                                (entry.symptoms.isNotEmpty &&
                                        entry.flow == null &&
                                        (entry.cramps == null ||
                                            entry.cramps == CrampLevel.none) &&
                                        entry.energyLevel == null &&
                                        entry.sleepQuality == null &&
                                        (entry.notes?.trim().isEmpty ?? true)
                                    ? '${entry.symptoms.length} ${entry.symptoms.length == 1 ? 'symptom' : 'symptoms'} noted'
                                    : 'Check-in recorded'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: LunaTypography.label(
                              colors.onSurface,
                              fontSize: 13.5,
                              fontWeight: FontWeight.w700,
                            ).copyWith(fontFeatures: LunaTypography.liningDigits),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Semantics(
                      button: true,
                      label: 'Edit check-in',
                      child: Material(
                        color: colors.primary.withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(14),
                        child: InkWell(
                          onTap: () => context.push('/log', extra: selectedDay),
                          borderRadius: BorderRadius.circular(14),
                          child: Container(
                            constraints: const BoxConstraints(minHeight: 32),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 11,
                              vertical: 5,
                            ),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(
                                color: colors.accent.withValues(alpha: 0.25),
                                width: 0.8,
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.edit_outlined,
                                  size: 13,
                                  color: colors.accent,
                                ),
                                const SizedBox(width: 5),
                                Text(
                                  'Edit',
                                  style: LunaTypography.label(
                                    colors.accent,
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                if (entry.flow != null ||
                    (entry.cramps != null && entry.cramps != CrampLevel.none) ||
                    entry.energyLevel != null ||
                    entry.sleepQuality != null ||
                    entry.symptoms.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 5,
                    children: [
                      if (entry.flow != null)
                        _buildBiomarkerBadge(
                          '🩸 ${entry.flow!.name[0].toUpperCase()}${entry.flow!.name.substring(1)} flow',
                          colors.primary.withValues(alpha: 0.16),
                          colors.accent,
                        ),
                      if (entry.cramps != null && entry.cramps != CrampLevel.none)
                        _buildBiomarkerBadge(
                          '⚡ ${entry.cramps!.name[0].toUpperCase()}${entry.cramps!.name.substring(1)} cramps',
                          colors.primary.withValues(alpha: 0.14),
                          colors.onSurface.withValues(alpha: 0.85),
                        ),
                      if (entry.energyLevel != null)
                        _buildBiomarkerBadge(
                          '⚡ ${entry.energyLevel}/5 energy',
                          colors.onSurface.withValues(alpha: 0.08),
                          colors.onSurface.withValues(alpha: 0.8),
                        ),
                      if (entry.sleepQuality != null)
                        _buildBiomarkerBadge(
                          '😴 Sleep: ${entry.sleepQuality!.label}',
                          colors.onSurface.withValues(alpha: 0.08),
                          colors.onSurface.withValues(alpha: 0.8),
                        ),
                      for (final s in entry.symptoms)
                        _buildBiomarkerBadge(
                          s,
                          colors.onSurface.withValues(alpha: 0.06),
                          colors.onSurface.withValues(alpha: 0.75),
                        ),
                    ],
                  ),
                ],
                if (entry.notes != null && entry.notes!.trim().isNotEmpty) ...[
                  const SizedBox(height: 7),
                  Text(
                    '"${entry.notes!.trim()}"',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: LunaTypography.body(
                      colors.onSurface.withValues(alpha: 0.58),
                      fontSize: 12,
                      height: 1.38,
                    ).copyWith(fontStyle: FontStyle.italic),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 12),
            Divider(height: 1, color: colors.onSurface.withValues(alpha: 0.08)),
            const SizedBox(height: 12),
          ],

          // ── Biological Attunement / Foresight ───────────────────────────
          if (isPhaseCalibrating) ...[
            Text(
              'Calibrating Rhythm',
              style: GoogleFonts.cormorantGaramond(
                fontSize: 18,
                fontWeight: FontWeight.w700,
                color: colors.onSurface,
              ),
            ),
            const SizedBox(height: 3),
            Text(
              'Luna is observing your cycle history before predicting post-period phases or ovulation windows.',
              style: GoogleFonts.dmSans(
                fontSize: 12,
                color: colors.onSurface.withValues(alpha: 0.55),
                height: 1.35,
              ),
            ),
            const SizedBox(height: 12),
          ] else if (!hasAnchor || state == null || dayGuidance == null) ...[
            Text(
              'Cycle Blueprint',
              style: GoogleFonts.cormorantGaramond(
                fontSize: 18,
                fontWeight: FontWeight.w700,
                color: colors.onSurface,
              ),
            ),
            const SizedBox(height: 3),
            Text(
              isFuture && isCycleLengthUnknown
                  ? 'Luna is still learning your cycle length.'
                  : hasAnchor
                  ? 'This date is before your earliest recorded cycle. Record a log or period start to track this date.'
                  : 'No cycle anchor recorded yet. Mark your period start date to unlock hormonal guidance and accurate rhythm predictions.',
              style: GoogleFonts.dmSans(
                fontSize: 12,
                color: colors.onSurface.withValues(alpha: 0.5),
                height: 1.35,
              ),
            ),
            const SizedBox(height: 12),
          ] else if (isFuture && isCycleLengthUnknown) ...[
            Text(
              'Upcoming Rhythm',
              style: GoogleFonts.cormorantGaramond(
                fontSize: 18,
                fontWeight: FontWeight.w700,
                color: colors.onSurface,
              ),
            ),
            const SizedBox(height: 3),
            Text(
              'Future phase predictions will activate once your personal cycle baseline is calibrated from your logged periods.',
              style: GoogleFonts.dmSans(
                fontSize: 12,
                color: colors.onSurface.withValues(alpha: 0.5),
                height: 1.35,
              ),
            ),
            const SizedBox(height: 12),
          ] else ...[
            Text(
              isFuture ? 'Predicted ${phaseInfo!.name} Window' : dayGuidance.dayHighlight,
              style: GoogleFonts.cormorantGaramond(
                fontSize: 18,
                fontWeight: FontWeight.w700,
                color: colors.onSurface,
              ),
            ),
            const SizedBox(height: 3),
            Text(
              dayGuidance.biologicalContext,
              style: GoogleFonts.dmSans(
                fontSize: 12,
                color: colors.onSurface.withValues(alpha: 0.55),
                height: 1.35,
              ),
            ),
            const SizedBox(height: 10),

            // Classy dual insight cards (No childish ✓ or ✗)
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: colors.onSurface.withValues(alpha: 0.035),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: colors.onSurface.withValues(alpha: 0.05)),
              ),
              child: Column(
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(top: 1.5),
                        child: Text(
                          '✦',
                          style: TextStyle(
                            color: phaseAccent,
                            fontSize: 11,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'BEST ALIGNED',
                              style: GoogleFonts.dmSans(
                                fontSize: 9.5,
                                fontWeight: FontWeight.w700,
                                color: phaseAccent,
                                letterSpacing: 0.7,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              dayGuidance.doThis,
                              style: GoogleFonts.dmSans(
                                fontSize: 11.5,
                                color: colors.onSurface.withValues(alpha: 0.85),
                                height: 1.35,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Divider(
                      height: 1,
                      color: colors.onSurface.withValues(alpha: 0.06),
                    ),
                  ),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(top: 1.5),
                        child: Icon(
                          Icons.shield_outlined,
                          size: 12,
                          color: colors.primary.withValues(alpha: 0.8),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'MINDFUL CARE',
                              style: GoogleFonts.dmSans(
                                fontSize: 9.5,
                                fontWeight: FontWeight.w700,
                                color: colors.primary,
                                letterSpacing: 0.7,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              dayGuidance.avoidThis,
                              style: GoogleFonts.dmSans(
                                fontSize: 11.5,
                                color: colors.onSurface.withValues(alpha: 0.7),
                                height: 1.35,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
          ],

          // Subtle extended cycle reassurance (Not in the face, but comforting)
          if (isExtendedCycleDay && !isOngoingBleed && !isRecordedEndDate && !isConfirmedStart) ...[
            Container(
              margin: const EdgeInsets.only(bottom: 10),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              decoration: BoxDecoration(
                color: colors.primary.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: colors.primary.withValues(alpha: 0.16)),
              ),
              child: Row(
                children: [
                  const Text('🌙', style: TextStyle(fontSize: 12)),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Extended cycle: Stress, travel, or sleep changes often delay ovulation. Your cycle will recalibrate once your period arrives.',
                      style: GoogleFonts.dmSans(
                        fontSize: 11,
                        color: colors.onSurface.withValues(alpha: 0.7),
                        height: 1.35,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],

          // ── Contextual Action Buttons ───────────────────────────────────
          // On FUTURE dates: Zero buttons! Foresight information only.
          if (!isFuture) ...[
            if (isToday) ...[
              if (!hasCheckIn)
                GestureDetector(
                  onTap: () => context.push('/log', extra: selectedDay),
                  child: Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(vertical: 11),
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        colors: [colors.primary, colors.secondary],
                      ),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const Icon(Icons.edit_note_rounded, size: 16, color: Colors.white),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            'Check In for Today',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: GoogleFonts.dmSans(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

              if (decision.calendarStartActionLabel != null &&
                  !isConfirmedStart &&
                  !isOngoingBleed)
                GestureDetector(
                  onTap: _mutatingPeriod
                      ? null
                      : () => _handleMarkPeriodStart(
                            context,
                            ref,
                            selectedDay,
                            entry,
                            daysDiff,
                            colors,
                            isToday: true,
                          ),
                  child: Container(
                    margin: EdgeInsets.only(top: !hasCheckIn ? 8 : 0),
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 10),
                    decoration: BoxDecoration(
                      color: decision.startPromptPlacement == StartPromptPlacement.prominent
                          ? const Color(0xFFD94F6E).withValues(alpha: 0.14)
                          : colors.surface.withValues(alpha: 0.45),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: decision.startPromptPlacement == StartPromptPlacement.prominent
                            ? const Color(0xFFD94F6E).withValues(alpha: 0.34)
                            : colors.onSurface.withValues(alpha: 0.12),
                      ),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const Text('🩸', style: TextStyle(fontSize: 12)),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            decision.calendarStartActionLabel!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: GoogleFonts.dmSans(
                              fontSize: 12,
                              fontWeight: decision.startPromptPlacement ==
                                      StartPromptPlacement.prominent
                                  ? FontWeight.w700
                                  : FontWeight.w600,
                              color: decision.startPromptPlacement ==
                                      StartPromptPlacement.prominent
                                  ? colors.accent
                                  : colors.onSurface.withValues(alpha: 0.8),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

              if (decision.isImmediateExtensionCandidate)
                GestureDetector(
                  onTap: _mutatingPeriod
                      ? null
                      : () => _extendPeriodToDate(
                            context,
                            ref,
                            colors,
                            selectedDay,
                            entry,
                          ),
                  child: Container(
                    margin: EdgeInsets.only(top: !hasCheckIn ? 8 : 0),
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    decoration: BoxDecoration(
                      color: const Color(0xFFD94F6E).withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: const Color(0xFFD94F6E).withValues(alpha: 0.22)),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const Text('🩸', style: TextStyle(fontSize: 12)),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            'Still bleeding today · Log flow',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: GoogleFonts.dmSans(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: colors.accent,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ] else if (isPast) ...[
              // Past day actions
              if (!hasCheckIn)
                Row(
                  children: [
                    Expanded(
                      child: GestureDetector(
                        onTap: () => context.push('/log', extra: selectedDay),
                        child: Container(
                          padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 8),
                          decoration: BoxDecoration(
                            color: colors.primary.withValues(alpha: 0.16),
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(color: colors.primary.withValues(alpha: 0.3)),
                          ),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(Icons.edit_note_rounded, size: 15, color: colors.accent),
                              const SizedBox(width: 5),
                              Flexible(
                                child: Text(
                                  'Record Past Log',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  softWrap: false,
                                  style: GoogleFonts.dmSans(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w700,
                                    color: colors.accent,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),

                    if (decision.calendarStartActionLabel != null &&
                        !isConfirmedStart &&
                        !isOngoingBleed) ...[
                      const SizedBox(width: 8),
                      Expanded(
                        child: GestureDetector(
                          onTap: _mutatingPeriod
                              ? null
                              : () => _handleMarkPeriodStart(
                                    context,
                                    ref,
                                    selectedDay,
                                    entry,
                                    daysDiff,
                                    colors,
                                    isToday: false,
                                  ),
                          child: Container(
                            padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 8),
                            decoration: BoxDecoration(
                              color: decision.startPromptPlacement ==
                                      StartPromptPlacement.prominent
                                  ? const Color(0xFFD94F6E).withValues(alpha: 0.14)
                                  : colors.surface.withValues(alpha: 0.45),
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(
                                color: decision.startPromptPlacement ==
                                        StartPromptPlacement.prominent
                                    ? const Color(0xFFD94F6E).withValues(alpha: 0.3)
                                    : colors.onSurface.withValues(alpha: 0.12),
                              ),
                            ),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                const Text('🩸', style: TextStyle(fontSize: 11)),
                                const SizedBox(width: 5),
                                Flexible(
                                  child: Text(
                                    decision.calendarStartActionLabel!,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    softWrap: false,
                                    style: GoogleFonts.dmSans(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w600,
                                      color: decision.startPromptPlacement ==
                                              StartPromptPlacement.prominent
                                          ? colors.accent
                                          : colors.onSurface.withValues(alpha: 0.8),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),

              if (decision.isImmediateExtensionCandidate)
                GestureDetector(
                  onTap: _mutatingPeriod
                      ? null
                      : () => _extendPeriodToDate(
                            context,
                            ref,
                            colors,
                            selectedDay,
                            entry,
                          ),
                  child: Container(
                    margin: const EdgeInsets.only(top: 8),
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    decoration: BoxDecoration(
                      color: const Color(0xFFD94F6E).withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: const Color(0xFFD94F6E).withValues(alpha: 0.22)),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const Text('🩸', style: TextStyle(fontSize: 12)),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            'Still bled on Day ${(daysDiff ?? 0) + 1} · Log flow',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: GoogleFonts.dmSans(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: colors.accent,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                )
              else if (hasCheckIn &&
                  decision.calendarStartActionLabel != null &&
                  !isConfirmedStart &&
                  !isOngoingBleed &&
                  !isRecordedEndDate)
                GestureDetector(
                  onTap: _mutatingPeriod
                      ? null
                      : () => _handleMarkPeriodStart(
                            context,
                            ref,
                            selectedDay,
                            entry,
                            daysDiff,
                            colors,
                            isToday: false,
                          ),
                  child: Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(vertical: 9),
                    decoration: BoxDecoration(
                      color: colors.surface.withValues(alpha: 0.45),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: colors.onSurface.withValues(alpha: 0.12)),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const Text('🩸', style: TextStyle(fontSize: 11)),
                        const SizedBox(width: 5),
                        Flexible(
                          child: Text(
                            decision.calendarStartActionLabel!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: GoogleFonts.dmSans(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: colors.onSurface.withValues(alpha: 0.8),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ],
        ],
      ),
    );
  }

  Future<void> _editConfirmedStartDate(
    BuildContext context,
    WidgetRef ref,
    PhaseColors colors,
    PeriodEntry entry,
  ) async {
    await _runGuarded(() async {
      final today = ref.read(currentCalendarDateProvider);
      final picked = await pickPeriodStartDateEdit(
        context,
        currentStart: entry.startDate,
        lastAllowedDate: today,
        colors: colors,
      );
      if (picked == null || !context.mounted) return;
      final norm = picked.toCalendarDate();
      if (norm == entry.startDate.toCalendarDate()) return;
      try {
        await ref
            .read(periodHistoryProvider.notifier)
            .editPeriodEntry(entry.id, norm, expected: entry);
        if (context.mounted) {
          showLunaSnackBar(
            context,
            colors: colors,
            message: 'Period start moved to ${DateFormat('MMMM d').format(norm)}',
          );
        }
      } on StateError catch (err) {
        if (context.mounted) {
          showLunaSnackBar(
            context,
            colors: colors,
            message: err.message,
            isError: true,
          );
        }
      }
    });
  }

  Future<void> _extendPeriodToDate(BuildContext context, WidgetRef ref,
      PhaseColors colors, DateTime targetDay, LogEntry? entry,
      {bool confirmOnly = false}) async {
    await _runGuarded(() async {
      final previous = ref
          .read(periodHistoryProvider)
          .where((p) => !p.startDate.isAfter(targetDay))
          .firstOrNull;
      if (confirmOnly &&
          previous?.endDate != null &&
          previous!.endDate!.isBefore(targetDay) &&
          targetDay.calendarDaysDifference(previous.startDate) <
              widget.profile.averagePeriodLength) {
        await ref
            .read(periodHistoryProvider.notifier)
            .clearPeriodStop(targetDay, expected: previous);
        if (context.mounted) {
          showLunaSnackBar(context,
              colors: colors,
              message: 'End cleared. You can log flow for this date.');
        }
        return;
      }
      if (context.mounted) await context.push('/log?flow=1', extra: targetDay);
    });
  }

  Future<void> _handleMarkPeriodStart(
    BuildContext context,
    WidgetRef ref,
    DateTime targetDay,
    LogEntry? entry,
    int? daysDiff,
    PhaseColors colors, {
    required bool isToday,
  }) async {
    await _runGuarded(() async {
      final history = ref.read(periodHistoryProvider);
      final res = await resolvePeriodStartConflictDialog(
        context,
        colors: colors,
        targetDate: targetDay,
        periodHistory: history,
        daysSinceAnchor: daysDiff,
        allowMoveLaterStart: true,
      );
      if (!context.mounted) return;
      switch (res.outcome) {
        case PeriodConflictOutcome.cancelled:
          return;
        case PeriodConflictOutcome.ongoingFlow:
          await context.push('/log?flow=1', extra: targetDay);
          return;
        case PeriodConflictOutcome.moveExistingStart:
          try {
            await ref.read(periodHistoryProvider.notifier).editPeriodEntry(
                res.movePeriodEntry!.id, targetDay,
                expected: res.movePeriodEntry);
          } on StateError catch (err) {
            if (context.mounted) {
              showLunaSnackBar(
                context,
                colors: colors,
                message: err.message,
                isError: true,
              );
            }
          }
          return;
        case PeriodConflictOutcome.newStartClosingPrevious:
          await ref.read(periodHistoryProvider.notifier).addPeriodStart(
              targetDay,
              source: 'calendar',
              closePrevious: res.movePeriodEntry);
          break;
        case PeriodConflictOutcome.newStartSeparate:
          await ref
              .read(periodHistoryProvider.notifier)
              .addPeriodStart(targetDay, source: 'calendar');
          break;
      }
      if (context.mounted) {
        showLunaSnackBar(
          context,
          colors: colors,
          message: isToday
              ? 'Period start recorded for today'
              : 'Period start recorded: ${DateFormat('MMMM d').format(targetDay)}',
        );
      }
    });
  }

  Widget _buildBiomarkerBadge(String text, Color bg, Color textColor) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(
        text,
        style: GoogleFonts.dmSans(
          fontSize: 10.5,
          fontWeight: FontWeight.w600,
          color: textColor,
        ),
      ),
    );
  }

  Future<void> _showRemovePeriodDialog(
    BuildContext context,
    PhaseColors colors,
    WidgetRef ref,
    DateTime selectedDay,
    List<PeriodEntry> periodHistory,
  ) async {
    await _runGuarded(() async {
      final match = periodHistory.where((p) =>
          p.startDate.year == selectedDay.year &&
          p.startDate.month == selectedDay.month &&
          p.startDate.day == selectedDay.day).firstOrNull;
      if (match != null) {
        final confirm = await showLunaChoiceDialog<bool>(
          context,
          colors: colors,
          title: 'Remove period start?',
          message:
              'Remove period start record for ${DateFormat('MMMM d').format(selectedDay)}? Your cycle calculations will update.',
          actions: const [
            LunaDialogAction(label: 'Cancel', value: false),
            LunaDialogAction(label: 'Remove', value: true, isDestructive: true),
          ],
        );
        if (confirm == true) {
          await ref.read(periodHistoryProvider.notifier).removePeriodEntry(match.id);
        }
      }
    });
  }

  Future<void> _showPeriodEndedDialog(
    BuildContext context,
    PhaseColors colors,
    WidgetRef ref,
    DateTime selectedDay,
    int dayNumber, {
    required bool isToday,
  }) async {
    await _runGuarded(() async {
      final expected = widget.periodHistory
          .where((p) => !p.startDate.isAfter(selectedDay))
          .firstOrNull;
      final generation = StorageService.storageGeneration;
      if (expected == null) return;
      final confirmed = await confirmEndPeriodDialog(
        context,
        colors: colors,
        endDate: selectedDay,
        dayNumber: dayNumber,
        isToday: isToday,
      );
      if (confirmed &&
          context.mounted &&
          generation == StorageService.storageGeneration) {
        await ref
            .read(periodHistoryProvider.notifier)
            .recordPeriodStop(selectedDay, expected: expected);
        if (context.mounted) {
          showLunaSnackBar(
            context,
            colors: colors,
            message: 'Final bleeding day (Day $dayNumber) recorded',
          );
        }
      }
    });
  }

  Future<void> _showClearPeriodEndedDialog(
    BuildContext context,
    PhaseColors colors,
    WidgetRef ref,
    DateTime selectedDay,
  ) async {
    await _runGuarded(() async {
      final changed = await ref
          .read(periodHistoryProvider.notifier)
          .chooseEnd(context, selectedDay, colors);
      if (changed) {
        if (context.mounted) {
          showLunaSnackBar(
            context,
            colors: colors,
            message: 'Period dates updated',
          );
        }
      }
    });
  }
}

class _CalendarActionPill extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color borderColor;
  final Color bgColor;
  final Color fgColor;
  final VoidCallback onTap;

  const _CalendarActionPill({
    required this.icon,
    required this.label,
    required this.borderColor,
    required this.bgColor,
    required this.fgColor,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5.5),
          decoration: BoxDecoration(
            color: bgColor,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: borderColor, width: 1),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 13, color: fgColor),
              const SizedBox(width: 5),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: LunaTypography.label(
                    fgColor,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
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

