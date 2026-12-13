import 'dart:math' as math;

import 'package:intl/intl.dart';

import '../constants/phase_constants.dart';
import '../models/log_entry.dart';
import '../models/period_entry.dart';
import '../models/user_profile.dart';
import 'cycle_engine.dart';

enum PeriodDayKind {
  future,
  confirmedStart,
  ongoingBleed,
  recordedEnd,
  recentlyEnded,
  nonPeriod,
}

enum StartPromptPlacement {
  none,
  prominent,
  quietApproaching,
  quietPostExpected,
  tuckedInPeriodDates,
}

/// Shared period-action decision model consumed by both Logging and Calendar.
///
/// Separates recorded cycle facts from predicted estimates, keeps routine flow
/// controls scoped to recorded bleed days or explicit corrections, and avoids
/// fabricating starts or urgent overdue banners.
class PeriodActionDecision {
  final DateTime selectedDate;
  final DateTime today;
  final bool isToday;
  final bool isPast;
  final bool isFuture;
  final bool hasAnchor;

  final PeriodDayKind kind;
  final PeriodEntry? matchingPeriod;
  final DateTime? cycleStart;
  final int? daysSinceStart;
  final int? periodDayNumber;
  final int cycleDayNumber;
  final DateTime? recordedEndDate;
  final int? recordedBleedLength;
  final bool isOneDayPeriod;
  final bool isConfirmedStart;
  final bool isOngoingBleed;
  final bool isRecordedEndDate;
  final bool isRecentlyEnded;
  final bool hasSavedActiveBleed;
  final bool isImmediateExtensionCandidate;

  final bool isCycleLengthUnknown;
  final bool hasIrregularHistory;
  final bool isPhaseCalibrating;
  final bool hasReliablePrediction;
  final DateTime? expectedNextStart;
  final int? daysFromExpectedStart;

  final bool showRoutineFlowOnMain;
  final bool showCrampsOnMain;
  final StartPromptPlacement startPromptPlacement;
  final String startActionLabel;
  final String? calendarStartActionLabel;
  final String statusHeadline;
  final String? statusDetail;
  final String? endActionLabel;

  const PeriodActionDecision({
    required this.selectedDate,
    required this.today,
    required this.isToday,
    required this.isPast,
    required this.isFuture,
    required this.hasAnchor,
    required this.kind,
    required this.matchingPeriod,
    required this.cycleStart,
    required this.daysSinceStart,
    required this.periodDayNumber,
    required this.cycleDayNumber,
    required this.recordedEndDate,
    required this.recordedBleedLength,
    required this.isOneDayPeriod,
    required this.isConfirmedStart,
    required this.isOngoingBleed,
    required this.isRecordedEndDate,
    required this.isRecentlyEnded,
    required this.hasSavedActiveBleed,
    required this.isImmediateExtensionCandidate,
    required this.isCycleLengthUnknown,
    required this.hasIrregularHistory,
    required this.isPhaseCalibrating,
    required this.hasReliablePrediction,
    required this.expectedNextStart,
    required this.daysFromExpectedStart,
    required this.showRoutineFlowOnMain,
    required this.showCrampsOnMain,
    required this.startPromptPlacement,
    required this.startActionLabel,
    required this.calendarStartActionLabel,
    required this.statusHeadline,
    required this.statusDetail,
    required this.endActionLabel,
  });

  bool get suppressStartPrompt => startPromptPlacement == StartPromptPlacement.none;

  bool get showStartInMainBody =>
      startPromptPlacement == StartPromptPlacement.prominent ||
      startPromptPlacement == StartPromptPlacement.quietApproaching ||
      startPromptPlacement == StartPromptPlacement.quietPostExpected;

  static bool hasIrregularCycleHistory(List<PeriodEntry> periodHistory) {
    if (periodHistory.length < 3) return false;
    final sortedAsc = [...periodHistory]
      ..sort((a, b) => a.startDate.toCalendarDate().compareTo(b.startDate.toCalendarDate()));
    final validGaps = <int>[];
    for (var i = 1; i < sortedAsc.length; i++) {
      final gap = sortedAsc[i].startDate.calendarDaysDifference(sortedAsc[i - 1].startDate);
      if (gap >= 14 && gap <= 60) {
        validGaps.add(gap);
      }
    }
    if (validGaps.length < 2) return false;
    final minGap = validGaps.reduce(math.min);
    final maxGap = validGaps.reduce(math.max);
    return (maxGap - minGap) >= 8;
  }

  static PeriodActionDecision evaluate({
    required DateTime selectedDate,
    required DateTime today,
    required UserProfile? profile,
    required List<PeriodEntry> periodHistory,
    required LogEntry? dayLog,
    required bool isCycleLengthUnknown,
    CycleState? cycleState,
    bool draftPeriodStarted = false,
    FlowLevel? draftFlow,
    CrampLevel? draftCramps,
  }) {
    final normDate = selectedDate.toCalendarDate();
    final normToday = today.toCalendarDate();
    final isToday = normDate == normToday;
    final isFuture = normDate.isAfter(normToday);
    final isPast = normDate.isBefore(normToday);

    final hasAnchor = (profile?.lastPeriodStart != null) || periodHistory.isNotEmpty;
    final effectiveCycleState = cycleState ??
        (profile == null
            ? null
            : CycleEngine.calculateForDate(
                profile,
                normDate,
                asOf: normToday,
                periodHistory: periodHistory,
                isCycleLengthUnknown: isCycleLengthUnknown,
              ));

    final ctx = profile == null
        ? null
        : CycleEngine.findCycleContext(normDate, profile, periodHistory);
    final cycleStart = ctx?.cycleStart;
    final daysSinceStart =
        cycleStart != null ? normDate.calendarDaysDifference(cycleStart) : null;
    final matchingPeriod = ctx?.entry ??
        (cycleStart == null
            ? null
            : periodHistory
                .where((p) => p.startDate.toCalendarDate() == cycleStart)
                .firstOrNull);

    final isConfirmedStart = !isFuture &&
        periodHistory.any((p) => p.startDate.toCalendarDate() == normDate);
    final recordedEndDate = matchingPeriod?.endDate?.toCalendarDate();
    final isRecordedEndDate = !isFuture &&
        recordedEndDate != null &&
        recordedEndDate == normDate;
    final isOneDayPeriod = isConfirmedStart && isRecordedEndDate;

    final int openBleedSpan;
    if (recordedEndDate != null && cycleStart != null) {
      openBleedSpan = (recordedEndDate.calendarDaysDifference(cycleStart) + 1).clamp(1, 30);
    } else if (matchingPeriod?.bleedDurationDays != null) {
      openBleedSpan = matchingPeriod!.bleedDurationDays!.clamp(1, 14);
    } else {
      openBleedSpan = (profile?.averagePeriodLength ?? 5).clamp(1, 12);
    }

    final int? recordedBleedLength = (recordedEndDate != null && cycleStart != null)
        ? (recordedEndDate.calendarDaysDifference(cycleStart) + 1).clamp(1, 30)
        : null;

    final int maxOpenDayBound;
    if (ctx?.nextCycleStart != null && cycleStart != null) {
      maxOpenDayBound = math.min(
        openBleedSpan,
        ctx!.nextCycleStart!.calendarDaysDifference(cycleStart),
      );
    } else {
      maxOpenDayBound = openBleedSpan;
    }

    final activeFlowInDraftOrSaved = (draftFlow ?? dayLog?.flow) != null &&
        (draftFlow ?? dayLog?.flow) != FlowLevel.spotting;
    final hasSavedActiveBleed = !isFuture &&
        ((dayLog?.flow != null && dayLog!.flow != FlowLevel.spotting) ||
            (dayLog?.periodStarted ?? false) ||
            activeFlowInDraftOrSaved);

    final bool withinRecordedEndRange = !isFuture &&
        recordedEndDate != null &&
        daysSinceStart != null &&
        daysSinceStart >= 0 &&
        !normDate.isAfter(recordedEndDate);

    final bool withinOpenBleedRange = !isFuture &&
        recordedEndDate == null &&
        daysSinceStart != null &&
        daysSinceStart >= 0 &&
        daysSinceStart < maxOpenDayBound;

    final bool isOngoingBleed = !isFuture &&
        (isConfirmedStart ||
            withinRecordedEndRange ||
            withinOpenBleedRange ||
            (!isFuture &&
                daysSinceStart != null &&
                daysSinceStart >= 0 &&
                daysSinceStart < 14 &&
                recordedEndDate == null &&
                hasSavedActiveBleed));

    final int? daysAfterEnd = (!isFuture &&
            recordedEndDate != null &&
            normDate.isAfter(recordedEndDate) &&
            !(ctx?.isClosed ?? false))
        ? normDate.calendarDaysDifference(recordedEndDate)
        : null;
    final isRecentlyEnded = daysAfterEnd != null && daysAfterEnd >= 1 && daysAfterEnd <= 4;

    final isImmediateExtensionCandidate = !isFuture &&
        !isConfirmedStart &&
        matchingPeriod != null &&
        matchingPeriod.endDate == null &&
        !(ctx?.isClosed ?? false) &&
        dayLog?.flow == null &&
        daysSinceStart != null &&
        daysSinceStart == maxOpenDayBound &&
        maxOpenDayBound < 12;

    final irregular = hasIrregularCycleHistory(periodHistory);
    final isPhaseCalibrating = effectiveCycleState?.isPhaseCalibrating ?? false;

    DateTime? expectedNextStart;
    if (!isFuture &&
        hasAnchor &&
        cycleStart != null &&
        ctx != null &&
        !ctx.isClosed &&
        !isCycleLengthUnknown &&
        !irregular) {
      expectedNextStart = cycleStart.addCalendarDays(ctx.cycleLength);
    }
    final bool hasReliablePrediction = expectedNextStart != null;
    final int? daysFromExpectedStart = expectedNextStart != null
        ? normDate.calendarDaysDifference(expectedNextStart)
        : null;

    final PeriodDayKind kind;
    if (isFuture) {
      kind = PeriodDayKind.future;
    } else if (isConfirmedStart) {
      kind = PeriodDayKind.confirmedStart;
    } else if (isRecordedEndDate) {
      kind = PeriodDayKind.recordedEnd;
    } else if (isOngoingBleed) {
      kind = PeriodDayKind.ongoingBleed;
    } else if (isRecentlyEnded) {
      kind = PeriodDayKind.recentlyEnded;
    } else {
      kind = PeriodDayKind.nonPeriod;
    }

    final int? periodDayNumber = (!isFuture &&
            (isConfirmedStart || isOngoingBleed || isRecordedEndDate) &&
            daysSinceStart != null &&
            daysSinceStart >= 0)
        ? (daysSinceStart + 1)
        : null;

    final int cycleDayNumber = effectiveCycleState?.dayOfCycle ??
        (daysSinceStart != null && daysSinceStart >= 0 ? daysSinceStart + 1 : 0);

    // Routine flow stays strictly scoped to recorded/ongoing period days or
    // days with saved/draft active bleed flow or explicit new-start selection.
    final bool showRoutineFlowOnMain = !isFuture &&
        (draftPeriodStarted ||
            isConfirmedStart ||
            isOngoingBleed ||
            isRecordedEndDate ||
            hasSavedActiveBleed);

    final bool inMenstrualOrLateLuteal = hasAnchor &&
        !isPhaseCalibrating &&
        effectiveCycleState != null &&
        (effectiveCycleState.phase == CyclePhase.menstrual ||
            effectiveCycleState.phase == CyclePhase.lateLuteal);

    final bool showCrampsOnMain = !isFuture &&
        (showRoutineFlowOnMain ||
            draftCramps != null ||
            dayLog?.cramps != null ||
            inMenstrualOrLateLuteal);

    // Decide start prompt placement and exact wording.
    final StartPromptPlacement startPromptPlacement;
    final String startActionLabel;
    final String? calendarStartActionLabel;

    if (isFuture || isConfirmedStart || isOngoingBleed) {
      startPromptPlacement = StartPromptPlacement.none;
      startActionLabel = isToday ? 'Started today' : 'Started on this day';
      calendarStartActionLabel = null;
    } else if (!hasAnchor) {
      // During initial calibration without any start yet, keep recording a first start discoverable.
      startPromptPlacement = StartPromptPlacement.prominent;
      startActionLabel = isToday ? 'My period started today' : 'Record period start';
      calendarStartActionLabel = startActionLabel;
    } else if (isRecordedEndDate || isRecentlyEnded || (ctx?.isClosed ?? false)) {
      startPromptPlacement = StartPromptPlacement.tuckedInPeriodDates;
      startActionLabel = 'Record period start';
      calendarStartActionLabel = 'Record period start';
    } else if (hasReliablePrediction && daysFromExpectedStart != null) {
      if (daysFromExpectedStart == -3) {
        startPromptPlacement = StartPromptPlacement.quietApproaching;
        startActionLabel = isToday ? 'My period started early' : 'Period started early';
        calendarStartActionLabel = startActionLabel;
      } else if (daysFromExpectedStart >= -2 && daysFromExpectedStart <= -1) {
        startPromptPlacement = StartPromptPlacement.prominent;
        startActionLabel = isToday ? 'My period started early' : 'Period started early';
        calendarStartActionLabel = startActionLabel;
      } else if (daysFromExpectedStart >= 0 && daysFromExpectedStart <= 2) {
        startPromptPlacement = StartPromptPlacement.prominent;
        startActionLabel =
            isToday ? 'My period started today' : 'Period started on this day';
        calendarStartActionLabel = startActionLabel;
      } else if (daysFromExpectedStart >= 3) {
        startPromptPlacement = StartPromptPlacement.quietPostExpected;
        startActionLabel =
            isToday ? 'My period started today' : 'Period started on this day';
        calendarStartActionLabel = 'Record period start';
      } else {
        startPromptPlacement = StartPromptPlacement.tuckedInPeriodDates;
        startActionLabel = 'Record period start';
        calendarStartActionLabel = 'Record period start';
      }
    } else {
      // Irregular, calibrating cycle length, or far from expected date.
      startPromptPlacement = StartPromptPlacement.tuckedInPeriodDates;
      startActionLabel = 'Record period start';
      calendarStartActionLabel = 'Record period start';
    }

    // Status copy + end-period CTA.
    final String statusHeadline;
    final String? statusDetail;
    final String? endActionLabel;
    final fmt = DateFormat('MMM d');

    if (isOneDayPeriod) {
      statusHeadline = isToday ? 'Started today · 1-day period' : '${fmt.format(normDate)} · 1-day period';
      statusDetail = 'Final bleeding day';
      endActionLabel = null;
    } else if (isConfirmedStart) {
      statusHeadline = isToday ? 'Started today' : 'Started on ${fmt.format(normDate)}';
      statusDetail = recordedEndDate != null
          ? 'Ended on ${fmt.format(recordedEndDate)} (${recordedBleedLength ?? 1}d bleed)'
          : 'Period day 1';
      endActionLabel = recordedEndDate == null
          ? (isToday ? 'End period today' : 'Ended on this day')
          : null;
    } else if (isRecordedEndDate) {
      final dNum = periodDayNumber ?? 1;
      statusHeadline = isToday ? 'Period ended today · Day $dNum' : 'Period ended · Day $dNum';
      statusDetail = 'Final bleeding day (${fmt.format(normDate)})';
      endActionLabel = null;
    } else if (isOngoingBleed && periodDayNumber != null) {
      statusHeadline = 'Period day $periodDayNumber';
      statusDetail = cycleStart != null ? 'Started ${fmt.format(cycleStart)}' : null;
      endActionLabel = recordedEndDate == null
          ? (isToday ? 'End period today' : 'Ended on this day')
          : null;
    } else if (isRecentlyEnded && recordedEndDate != null) {
      final lenStr = recordedBleedLength != null ? ' · ${recordedBleedLength}d period' : '';
      statusHeadline = 'Period ended ${fmt.format(recordedEndDate)}';
      statusDetail = 'Final bleeding day: ${fmt.format(recordedEndDate)}$lenStr';
      endActionLabel = null;
    } else if (!isFuture && !hasAnchor) {
      statusHeadline = 'No period start recorded yet';
      statusDetail = 'Record your first known start when ready';
      endActionLabel = null;
    } else {
      statusHeadline = '';
      statusDetail = null;
      endActionLabel = null;
    }

    return PeriodActionDecision(
      selectedDate: normDate,
      today: normToday,
      isToday: isToday,
      isPast: isPast,
      isFuture: isFuture,
      hasAnchor: hasAnchor,
      kind: kind,
      matchingPeriod: matchingPeriod,
      cycleStart: cycleStart,
      daysSinceStart: daysSinceStart,
      periodDayNumber: periodDayNumber,
      cycleDayNumber: cycleDayNumber,
      recordedEndDate: recordedEndDate,
      recordedBleedLength: recordedBleedLength,
      isOneDayPeriod: isOneDayPeriod,
      isConfirmedStart: isConfirmedStart,
      isOngoingBleed: isOngoingBleed,
      isRecordedEndDate: isRecordedEndDate,
      isRecentlyEnded: isRecentlyEnded,
      hasSavedActiveBleed: hasSavedActiveBleed,
      isImmediateExtensionCandidate: isImmediateExtensionCandidate,
      isCycleLengthUnknown: isCycleLengthUnknown,
      hasIrregularHistory: irregular,
      isPhaseCalibrating: isPhaseCalibrating,
      hasReliablePrediction: hasReliablePrediction,
      expectedNextStart: expectedNextStart,
      daysFromExpectedStart: daysFromExpectedStart,
      showRoutineFlowOnMain: showRoutineFlowOnMain,
      showCrampsOnMain: showCrampsOnMain,
      startPromptPlacement: startPromptPlacement,
      startActionLabel: startActionLabel,
      calendarStartActionLabel: calendarStartActionLabel,
      statusHeadline: statusHeadline,
      statusDetail: statusDetail,
      endActionLabel: endActionLabel,
    );
  }
}
