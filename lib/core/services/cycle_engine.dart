import "package:flutter/foundation.dart" show visibleForTesting;
import "../constants/phase_constants.dart";
import "../models/user_profile.dart";
import "../models/period_entry.dart";

extension CalendarDays on DateTime {
  /// Converts UTC timestamps that include non-midnight time components to local time
  /// before stripping time-of-day, while keeping UTC date-only values (`00:00:00Z`) stable.
  DateTime toCalendarDate() {
    final hasSubDayUtc = isUtc &&
        (hour != 0 || minute != 0 || second != 0 || millisecond != 0 || microsecond != 0);
    final d = hasSubDayUtc ? toLocal() : this;
    return DateTime(d.year, d.month, d.day);
  }

  DateTime addCalendarDays(int days) {
    final d = toCalendarDate();
    return DateTime(d.year, d.month, d.day + days);
  }

  int calendarDaysDifference(DateTime other) {
    final d1 = toCalendarDate();
    final d2 = other.toCalendarDate();
    final a = DateTime.utc(d1.year, d1.month, d1.day);
    final b = DateTime.utc(d2.year, d2.month, d2.day);
    return a.difference(b).inDays;
  }
}

class CycleState {
  final int dayOfCycle;
  final CyclePhase phase;
  final PhaseInfo phaseInfo;
  final DateTime? nextPeriodDate;
  final int daysUntilNextPeriod;
  final int daysUntilPhaseChange;
  final bool isPeriodOverdue;
  final bool isPeriodSoon;
  final bool isAnchored;
  final bool isCycleLengthUnknown;
  final bool isPhaseCalibrating;
  final bool isEstimate;

  const CycleState({
    required this.dayOfCycle,
    required this.phase,
    required this.phaseInfo,
    this.nextPeriodDate,
    required this.daysUntilNextPeriod,
    required this.daysUntilPhaseChange,
    this.isPeriodOverdue = false,
    this.isPeriodSoon = false,
    this.isAnchored = true,
    this.isCycleLengthUnknown = false,
    this.isPhaseCalibrating = false,
    this.isEstimate = false,
  });
}

enum CycleRegularity {
  normal,
  delayed,
  early,
  overdue,
  unknown,
}

class CycleGapAnalysis {
  final int? lastCycleGap;
  final int? deviationFromBaseline;
  final int currentDaysOverdue;
  final bool withholdPrediction;
  final CycleRegularity regularity;
  final String biologicalSummary;
  final String clinicalGuidanceDirective;

  const CycleGapAnalysis({
    this.lastCycleGap,
    this.deviationFromBaseline,
    this.currentDaysOverdue = 0,
    this.withholdPrediction = false,
    required this.regularity,
    required this.biologicalSummary,
    required this.clinicalGuidanceDirective,
  });

  CycleGapAnalysis withoutPrediction() => CycleGapAnalysis(
      lastCycleGap: lastCycleGap,
      withholdPrediction: true,
      regularity: CycleRegularity.unknown,
      biologicalSummary: lastCycleGap == null
          ? 'Timing is uncertain.'
          : 'Latest recorded starts were $lastCycleGap days apart.',
      clinicalGuidanceDirective:
          'Timing is uncertain. Avoid assuming an overdue period or guessing hormone levels.');
  bool get hasAbnormality =>
      regularity == CycleRegularity.delayed ||
      regularity == CycleRegularity.early ||
      regularity == CycleRegularity.overdue;

  static const unknown = CycleGapAnalysis(
    regularity: CycleRegularity.unknown,
    biologicalSummary: 'Baseline rhythm calibrating.',
    clinicalGuidanceDirective: '',
  );
}

class CycleContext {
  final PeriodEntry? entry;
  final DateTime cycleStart;
  final DateTime? nextCycleStart;
  final bool isClosed;
  final int cycleLength;
  final int periodLength;

  const CycleContext({
    this.entry,
    required this.cycleStart,
    this.nextCycleStart,
    required this.isClosed,
    required this.cycleLength,
    required this.periodLength,
  });
}

class PeriodStartConflict {
  final PeriodEntry? overlappingPeriod;
  final PeriodEntry? nearbyEarlierPeriod;
  final PeriodEntry? nearbyLaterPeriod;

  const PeriodStartConflict({
    this.overlappingPeriod,
    this.nearbyEarlierPeriod,
    this.nearbyLaterPeriod,
  });

  bool get hasConflict =>
      overlappingPeriod != null ||
      nearbyEarlierPeriod != null ||
      nearbyLaterPeriod != null;
}

class CycleEngine {
  @visibleForTesting
  static DateTime Function()? clockOverride;

  static bool get hasClockOverride => clockOverride != null;

  static DateTime currentNow() => clockOverride?.call() ?? DateTime.now();

  static PeriodStartConflict inspectStartCandidate(
    DateTime targetDate,
    List<PeriodEntry> history,
  ) {
    final norm = targetDate.toCalendarDate();
    final sortedAsc = [...history]
      ..sort((a, b) => a.startDate.toCalendarDate().compareTo(b.startDate.toCalendarDate()));

    PeriodEntry? overlapping;
    PeriodEntry? earlier;
    PeriodEntry? later;

    for (final p in sortedAsc) {
      final pStart = p.startDate.toCalendarDate();
      final pEnd = p.endDate?.toCalendarDate();
      if (pStart.isBefore(norm) && pEnd != null && !norm.isAfter(pEnd)) {
        overlapping = p;
      }
      final diffAfter = norm.calendarDaysDifference(pStart);
      if (diffAfter >= 1 && diffAfter < 14) {
        earlier = p; // closest earlier start (< 14 days before target)
      }
      final diffBefore = pStart.calendarDaysDifference(norm);
      if (diffBefore >= 1 && diffBefore < 14 && later == null) {
        later = p; // closest later start (< 14 days after target)
      }
    }

    return PeriodStartConflict(
      overlappingPeriod: overlapping,
      nearbyEarlierPeriod: earlier,
      nearbyLaterPeriod: later,
    );
  }
  static CycleContext? findCycleContext(
    DateTime normDate,
    UserProfile profile,
    List<PeriodEntry>? periodHistory, {
    int? periodLength,
  }) {
    final targetDate = normDate.toCalendarDate();
    if (periodHistory != null && periodHistory.isNotEmpty) {
      final sorted = [...periodHistory]
        ..sort((a, b) => a.startDate.toCalendarDate().compareTo(b.startDate.toCalendarDate()));
      final candidates = sorted.where((p) {
        final startNorm = p.startDate.toCalendarDate();
        return !startNorm.isAfter(targetDate);
      }).toList();
      if (candidates.isEmpty) {
        return null;
      }
      final current = candidates.last;
      final currentStart = current.startDate.toCalendarDate();
      final currentIndex = sorted.indexOf(current);
      final hasNext = currentIndex != -1 && currentIndex + 1 < sorted.length;
      final nextEntry = hasNext ? sorted[currentIndex + 1] : null;
      final nextStart = nextEntry?.startDate.toCalendarDate();

      final endNorm = current.endDate?.toCalendarDate();
      int bleedLength = endNorm != null
          ? endNorm.calendarDaysDifference(currentStart) + 1
          : (current.bleedDurationDays ?? (periodLength ?? profile.averagePeriodLength));

      if (nextStart != null) {
        // Closed historical cycle: calendar gap is absolute truth
        final actualGap = nextStart.calendarDaysDifference(currentStart);
        final cycleLength = actualGap > 0
            ? actualGap
            : (current.actualCycleLength ?? profile.averageCycleLength);
        return CycleContext(
          entry: current,
          cycleStart: currentStart,
          nextCycleStart: nextStart,
          isClosed: true,
          cycleLength: cycleLength,
          periodLength: bleedLength,
        );
      } else {
        // Active ongoing cycle or future dates
        return CycleContext(
          entry: current,
          cycleStart: currentStart,
          nextCycleStart: null,
          isClosed: false,
          cycleLength: profile.averageCycleLength,
          periodLength: bleedLength,
        );
      }
    }

    final lp = profile.lastPeriodStart;
    if (lp == null) return null;
    final lpDate = DateTime(lp.year, lp.month, lp.day);
    if (lpDate.isAfter(targetDate)) return null;

    int fallbackBleedLength = periodLength ?? profile.averagePeriodLength;

    return CycleContext(
      entry: null,
      cycleStart: lpDate,
      nextCycleStart: null,
      isClosed: false,
      cycleLength: profile.averageCycleLength,
      periodLength: fallbackBleedLength,
    );
  }

  static DateTime? findCycleStart(
    DateTime normDate, UserProfile profile, List<PeriodEntry>? periodHistory) {
    final ctx = findCycleContext(normDate, profile, periodHistory);
    return ctx?.cycleStart;
  }

  static CycleState calculate(
    UserProfile profile, {
    DateTime? asOf,
    List<PeriodEntry>? periodHistory,
    int? periodLength,
    bool observedFlow = false,
    bool isCycleLengthUnknown = false,
  }) {
    final today = (asOf ?? currentNow()).toCalendarDate();
    final ctx = findCycleContext(today, profile, periodHistory,
        periodLength: periodLength);
    if (ctx == null) {
      return CycleState(
        dayOfCycle: 0,
        phase: CyclePhase.follicular,
        phaseInfo: PhaseConstants.getPhaseInfo(CyclePhase.follicular),
        daysUntilNextPeriod: profile.averageCycleLength,
        daysUntilPhaseChange: 0,
        isAnchored: false,
        isCycleLengthUnknown: isCycleLengthUnknown,
        isPhaseCalibrating: false,
        isEstimate: true,
      );
    }
    final cycleLen = ctx.cycleLength;
    final periodLen = ctx.periodLength;
    final anchor = ctx.cycleStart;

    final dayOfCycle = today.calendarDaysDifference(anchor) + 1;
    final irregular = !ctx.isClosed && hasVariableIntervals(periodHistory);
    final confirmedBleeding =
        ctx.entry?.endDate != null && dayOfCycle <= periodLen;
    final ambiguousFlow = observedFlow && dayOfCycle > periodLen;
    final isPhaseCalibrating = ambiguousFlow ||
        ((isCycleLengthUnknown || irregular) &&
            !ctx.isClosed &&
            dayOfCycle > periodLen);
    final phase = isPhaseCalibrating
        ? CyclePhase.follicular
        : PhaseConstants.phaseFromDay(
            dayOfCycle.clamp(1, cycleLen),
            cycleLen,
            periodLength: periodLen,
          );
    final phaseInfo = PhaseConstants.getPhaseInfo(phase);
    final nextPeriodDate = anchor.addCalendarDays(cycleLen);
    final daysUntilNextPeriod = nextPeriodDate.calendarDaysDifference(today);
    int daysUntilPhaseChange = 0;
    if (!isCycleLengthUnknown) {
      for (int d = dayOfCycle + 1; d <= dayOfCycle + 14; d++) {
        final np = d.clamp(1, cycleLen);
        if (PhaseConstants.phaseFromDay(np, cycleLen, periodLength: periodLen) != phase) {
          daysUntilPhaseChange = d - dayOfCycle;
          break;
        }
      }
    }
    return CycleState(
      dayOfCycle: dayOfCycle,
      phase: phase,
      phaseInfo: phaseInfo,
      nextPeriodDate: isCycleLengthUnknown ||
              irregular ||
              ambiguousFlow ||
              (confirmedBleeding && dayOfCycle >= cycleLen)
          ? null
          : nextPeriodDate,
      daysUntilNextPeriod: daysUntilNextPeriod,
      daysUntilPhaseChange: daysUntilPhaseChange,
      isPeriodOverdue: !isCycleLengthUnknown &&
          !irregular &&
          !ambiguousFlow &&
          !confirmedBleeding &&
          daysUntilNextPeriod < -3,
      isPeriodSoon: !isCycleLengthUnknown &&
          !irregular &&
          !ambiguousFlow &&
          !confirmedBleeding &&
          daysUntilNextPeriod >= 0 &&
          daysUntilNextPeriod <= 3,
      isAnchored: true,
      isCycleLengthUnknown: isCycleLengthUnknown,
      isPhaseCalibrating: isPhaseCalibrating,
      isEstimate: isPhaseCalibrating ||
          (!observedFlow &&
              !confirmedBleeding &&
              dayOfCycle > 1 &&
              dayOfCycle <= periodLen),
    );
  }

  static CyclePhase? phaseForDate(DateTime date, UserProfile profile,
      {DateTime? asOf, List<PeriodEntry>? periodHistory, bool isCycleLengthUnknown = false, int? periodLength}) {
    if (profile.lastPeriodStart == null && (periodHistory == null || periodHistory.isEmpty)) return null;
    final normDate = DateTime(date.year, date.month, date.day);
    final now = asOf ?? currentNow();
    final today = DateTime(now.year, now.month, now.day);
    final ctx = findCycleContext(normDate, profile, periodHistory, periodLength: periodLength);
    if (ctx == null) return null;

    final daysSinceStart = normDate.calendarDaysDifference(ctx.cycleStart);
    if (daysSinceStart < 0) return null;

    if (!normDate.isAfter(today)) {
      final dayOfCycle = daysSinceStart + 1;
      if ((isCycleLengthUnknown || hasVariableIntervals(periodHistory)) &&
          !ctx.isClosed &&
          dayOfCycle > ctx.periodLength) {
        return null;
      }
      final phaseDay = dayOfCycle.clamp(1, ctx.cycleLength);
      return PhaseConstants.phaseFromDay(phaseDay, ctx.cycleLength, periodLength: ctx.periodLength);
    }
    if (isCycleLengthUnknown || hasVariableIntervals(periodHistory)) {
      return null;
    }
    final todaySinceStart = today.calendarDaysDifference(ctx.cycleStart);
    if (!ctx.isClosed && todaySinceStart >= ctx.cycleLength) {
      // Expected start already passed without a confirmed log: never wrap into phantom bleed.
      return CyclePhase.lateLuteal;
    }
    final futureDay = (daysSinceStart % ctx.cycleLength) + 1;
    final futurePeriodLen = daysSinceStart >= ctx.cycleLength
        ? (periodLength ?? profile.averagePeriodLength)
        : ctx.periodLength;
    return PhaseConstants.phaseFromDay(futureDay, ctx.cycleLength, periodLength: futurePeriodLen);
  }

  static CycleState? calculateForDate(UserProfile profile, DateTime date,
      {DateTime? asOf,
      List<PeriodEntry>? periodHistory,
      bool isCycleLengthUnknown = false,
      int? periodLength,
      bool observedFlow = false}) {
    if (profile.lastPeriodStart == null &&
        (periodHistory == null || periodHistory.isEmpty)) {
      return null;
    }
    final normDate = DateTime(date.year, date.month, date.day);
    final now = asOf ?? currentNow();
    final today = DateTime(now.year, now.month, now.day);
    final ctx = findCycleContext(normDate, profile, periodHistory, periodLength: periodLength);
    if (ctx == null) return null;

    final daysSinceStart = normDate.calendarDaysDifference(ctx.cycleStart);
    if (daysSinceStart < 0) return null;
    final isFuture = normDate.isAfter(today);
    isCycleLengthUnknown = isCycleLengthUnknown ||
        (!ctx.isClosed && hasVariableIntervals(periodHistory));
    int dayOfCycle;
    DateTime? nextPeriodDate;
    final int daysUntilNextPeriod;

    if (ctx.isClosed && ctx.nextCycleStart != null) {
      dayOfCycle = daysSinceStart + 1;
      final exactNext = ctx.nextCycleStart!;
      nextPeriodDate = exactNext;
      daysUntilNextPeriod = exactNext.calendarDaysDifference(normDate);
    } else if (!isFuture) {
      dayOfCycle = daysSinceStart + 1;
      final projectedNext = ctx.cycleStart.addCalendarDays(ctx.cycleLength);
      nextPeriodDate = isCycleLengthUnknown ? null : projectedNext;
      daysUntilNextPeriod = projectedNext.calendarDaysDifference(normDate);
    } else {
      if (isCycleLengthUnknown) {
        return null;
      }
      final todaySinceStart = today.calendarDaysDifference(ctx.cycleStart);
      if (todaySinceStart >= ctx.cycleLength) {
        dayOfCycle = daysSinceStart + 1;
        final overdueNext = ctx.cycleStart.addCalendarDays(ctx.cycleLength);
        nextPeriodDate = null;
        daysUntilNextPeriod = overdueNext.calendarDaysDifference(normDate);
      } else {
        dayOfCycle = (daysSinceStart % ctx.cycleLength) + 1;
        final cyclesAhead = daysSinceStart ~/ ctx.cycleLength;
        final projectedNext = ctx.cycleStart.addCalendarDays((cyclesAhead + 1) * ctx.cycleLength);
        nextPeriodDate = projectedNext;
        daysUntilNextPeriod = projectedNext.calendarDaysDifference(normDate);
      }
    }

    final isFutureProjectedCycle =
        isFuture && !ctx.isClosed && daysSinceStart >= ctx.cycleLength;
    final effectivePeriodLength = isFutureProjectedCycle
        ? (periodLength ?? profile.averagePeriodLength)
        : ctx.periodLength;
    final confirmedBleeding = !isFuture &&
        ctx.entry?.endDate != null &&
        dayOfCycle <= effectivePeriodLength;
    final ambiguousFlow = observedFlow && dayOfCycle > effectivePeriodLength;
    if (!ctx.isClosed &&
        (ambiguousFlow || (confirmedBleeding && dayOfCycle >= ctx.cycleLength))) {
      nextPeriodDate = null;
    }
    final isPhaseCalibrating = ambiguousFlow ||
        (isCycleLengthUnknown &&
            !ctx.isClosed &&
            dayOfCycle > effectivePeriodLength);
    final phase = isPhaseCalibrating
        ? CyclePhase.follicular
        : PhaseConstants.phaseFromDay(
            dayOfCycle.clamp(1, ctx.cycleLength),
            ctx.cycleLength,
            periodLength: effectivePeriodLength,
          );
    final phaseInfo = PhaseConstants.getPhaseInfo(phase);
    return CycleState(
      dayOfCycle: dayOfCycle,
      phase: phase,
      phaseInfo: phaseInfo,
      nextPeriodDate: nextPeriodDate,
      daysUntilNextPeriod: daysUntilNextPeriod,
      daysUntilPhaseChange: 0,
      isPeriodOverdue:
          isCycleLengthUnknown || confirmedBleeding || ambiguousFlow
              ? false
              : daysUntilNextPeriod < -3,
      isPeriodSoon: isCycleLengthUnknown || confirmedBleeding || ambiguousFlow
          ? false
          : (daysUntilNextPeriod >= 0 && daysUntilNextPeriod <= 3),
      isAnchored: true,
      isCycleLengthUnknown: isCycleLengthUnknown,
      isPhaseCalibrating: isPhaseCalibrating,
      isEstimate: isFuture ||
          isPhaseCalibrating ||
          (!observedFlow &&
              !confirmedBleeding &&
              dayOfCycle > 1 &&
              dayOfCycle <= effectivePeriodLength),
    );
  }

  static List<DateTime> getPeriodDatesForMonth(DateTime month, UserProfile profile,
      {DateTime? asOf, List<PeriodEntry>? periodHistory, bool isCycleLengthUnknown = false, int? periodLength}) {
    final dates = <DateTime>[];
    if (profile.lastPeriodStart == null && (periodHistory == null || periodHistory.isEmpty)) return dates;
    final dim = DateTime(month.year, month.month + 1, 0).day;
    for (int d = 1; d <= dim; d++) {
      final dt = DateTime(month.year, month.month, d);
      if (phaseForDate(dt, profile, asOf: asOf, periodHistory: periodHistory, isCycleLengthUnknown: isCycleLengthUnknown, periodLength: periodLength) == CyclePhase.menstrual) dates.add(dt);
    }
    return dates;
  }

  static bool isConfirmedPeriodStart(DateTime date, List<PeriodEntry> history) {
    final n = DateTime(date.year, date.month, date.day);
    return history.any((p) => p.startDate.year == n.year &&
        p.startDate.month == n.month && p.startDate.day == n.day);
  }

  static bool hasVariableIntervals(List<PeriodEntry>? history) {
    if (history == null || history.length < 3) return false;
    final starts = history.map((p) => p.startDate.toCalendarDate()).toList()
      ..sort();
    final gaps = [
      for (int i = 1; i < starts.length; i++)
        starts[i].calendarDaysDifference(starts[i - 1])
    ];
    final recent = gaps.reversed.take(3).toList()..sort();
    return recent.last - recent.first >= 8 || recent.last > 60;
  }

  static CycleGapAnalysis analyzeGaps(UserProfile profile, List<PeriodEntry>? periodHistory, {DateTime? asOf, bool isCycleLengthUnknown = false}) {
    final now = asOf ?? currentNow();
    final today = DateTime(now.year, now.month, now.day);
    final baseline = profile.averageCycleLength;

    final latestAnchor = (periodHistory != null && periodHistory.isNotEmpty)
        ? ([...periodHistory]
              ..sort((a, b) => b.startDate.toCalendarDate().compareTo(a.startDate.toCalendarDate())))
            .first
            .startDate
        : profile.lastPeriodStart;
    int overdueDays = 0;
    if (latestAnchor != null) {
      final daysSinceStart = today.calendarDaysDifference(DateTime(latestAnchor.year, latestAnchor.month, latestAnchor.day));
      overdueDays = daysSinceStart - baseline;
    }

    if (periodHistory == null || periodHistory.length < 2) {
      if (overdueDays >= 4) {
        if (isCycleLengthUnknown) {
          // If baseline is unknown and history is insufficient, she cannot be delayed past an unconfirmed baseline!
          return CycleGapAnalysis.unknown;
        }
        return CycleGapAnalysis(
          currentDaysOverdue: overdueDays,
          regularity: CycleRegularity.overdue,
          biologicalSummary: 'Current cycle is Day ${overdueDays + baseline + 1}, delayed by $overdueDays days past expected date.',
          clinicalGuidanceDirective: 'Her period is currently $overdueDays days delayed past expected date. Explain endocrinology of delayed ovulation (stress, cortisol, sleep or metabolic shift) rather than generic dos and donts.',
        );
      }
      return CycleGapAnalysis.unknown;
    }

    final sorted = [...periodHistory]
      ..sort((a, b) => a.startDate.toCalendarDate().compareTo(b.startDate.toCalendarDate()));
    final latestRawGap = sorted.length >= 2
        ? sorted.last.startDate.calendarDaysDifference(sorted[sorted.length - 2].startDate)
        : null;
    final gaps = <int>[];
    for (int i = 1; i < sorted.length; i++) {
      final gap = sorted[i].startDate.calendarDaysDifference(sorted[i - 1].startDate);
      if (gap >= 14 && gap <= 60) gaps.add(gap);
    }
    if (latestRawGap != null && latestRawGap > 60) {
      return CycleGapAnalysis(
        lastCycleGap: latestRawGap,
        currentDaysOverdue:
            isCycleLengthUnknown || overdueDays < 4 ? 0 : overdueDays,
        regularity: CycleRegularity.unknown,
        biologicalSummary:
            'Latest recorded starts were $latestRawGap days apart. Some dates may be missing.',
        clinicalGuidanceDirective:
            'Keep this interval separate from the typical length. Avoid guessing the cause.',
      );
    }
    if (latestRawGap != null && latestRawGap > 0 && latestRawGap < 14 && !isCycleLengthUnknown) {
      return CycleGapAnalysis(
        lastCycleGap: latestRawGap,
        currentDaysOverdue: overdueDays >= 4 ? overdueDays : 0,
        deviationFromBaseline: latestRawGap - baseline,
        regularity: CycleRegularity.early,
        biologicalSummary:
            'Most recent bleed started only $latestRawGap days after the prior cycle start (short <14-day interval vs $baseline-day baseline).',
        clinicalGuidanceDirective:
            'Her latest recorded bleeding episode began only $latestRawGap days after the prior cycle start. Acknowledge this gently: an interval under 14 days may reflect breakthrough bleeding, an anovulatory cycle, or a mid-cycle shift rather than a standard ovulatory cycle, and encourage checking in with a clinician if it recurs.',
      );
    }

    if (gaps.isEmpty) {
      if (overdueDays >= 4) {
        final overdueText = isCycleLengthUnknown
            ? 'Current cycle is Day ${overdueDays + baseline + 1}. Baseline rhythm is still calibrating from her real history.'
            : 'Current cycle is Day ${overdueDays + baseline + 1}, delayed by $overdueDays days.';
        return CycleGapAnalysis(
          currentDaysOverdue: isCycleLengthUnknown ? 0 : overdueDays,
          regularity: isCycleLengthUnknown ? CycleRegularity.normal : CycleRegularity.overdue,
          biologicalSummary: overdueText,
          clinicalGuidanceDirective: isCycleLengthUnknown
              ? 'Cycle is in progress. Continue observing rhythm without assuming an overdue state.'
              : 'Her period is currently $overdueDays days delayed. Address with biological empathy on delayed follicular phase.',
        );
      }
      return CycleGapAnalysis.unknown;
    }

    final latestGap = gaps.last;
    final deviation = latestGap - baseline;

    if (isCycleLengthUnknown) {
      return CycleGapAnalysis(
        lastCycleGap: latestGap,
        deviationFromBaseline: null,
        currentDaysOverdue: 0,
        regularity: CycleRegularity.normal,
        biologicalSummary:
            'Last completed cycle was $latestGap days. Baseline rhythm is still calibrating from her real history.',
        clinicalGuidanceDirective:
            'Her baseline cycle length is still calibrating from her real history (most recent completed cycle was $latestGap days). Do not assume a 28-day baseline or label her early, delayed, or overdue.',
      );
    }

    // Build baseline reference string: avoid stating "28-day baseline" if user never confirmed one.
    final baselineRef = 'her $baseline-day baseline';

    if (deviation >= 4) {
      return CycleGapAnalysis(
        lastCycleGap: latestGap,
        deviationFromBaseline: deviation,
        currentDaysOverdue: overdueDays >= 4 ? overdueDays : 0,
        regularity: CycleRegularity.delayed,
        biologicalSummary:
            'Last cycle was $latestGap days ($deviation days longer than $baselineRef).',
        clinicalGuidanceDirective:
            'The previous interval was $deviation days longer. Changes in the follicular phase or stress and cortisol are possible topics if asked. The dates alone cannot identify a cause.',
      );
    } else if (deviation <= -4) {
      return CycleGapAnalysis(
        lastCycleGap: latestGap,
        deviationFromBaseline: deviation,
        currentDaysOverdue: overdueDays >= 4 ? overdueDays : 0,
        regularity: CycleRegularity.early,
        biologicalSummary:
            'Last cycle was $latestGap days (${-deviation} days shorter than $baselineRef).',
        clinicalGuidanceDirective:
            'The previous start was ${-deviation} days early relative to baseline. Do not infer an individual hormonal cause from dates alone.',
      );
    } else if (overdueDays >= 4) {
      final summary =
          'Current cycle is Day ${overdueDays + baseline + 1} ($overdueDays days overdue), previous gap was $latestGap days.';
      return CycleGapAnalysis(
        lastCycleGap: latestGap,
        deviationFromBaseline: deviation,
        currentDaysOverdue: overdueDays,
        regularity: CycleRegularity.overdue,
        biologicalSummary: summary,
        clinicalGuidanceDirective: 'Her period is currently $overdueDays days delayed past expected date. Explain endocrinology of delayed ovulation (stress, cortisol, sleep or metabolic shift) rather than generic dos and donts.',
      );
    } else {
      return CycleGapAnalysis(
        lastCycleGap: latestGap,
        deviationFromBaseline: deviation,
        currentDaysOverdue: overdueDays >= 4 ? overdueDays : 0,
        regularity: CycleRegularity.normal,
        biologicalSummary:
            'Cycle gap is $latestGap days (consistent with $baselineRef).',
        clinicalGuidanceDirective: 'Cycle rhythm is consistent with baseline.',
      );
    }
  }
}
