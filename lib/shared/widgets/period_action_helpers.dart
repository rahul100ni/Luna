import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../../core/providers/cycle_provider.dart';
import '../../core/services/storage_service.dart';

import '../../core/constants/phase_constants.dart';
import '../../core/models/log_entry.dart';
import '../../core/models/period_entry.dart';
import '../../core/services/cycle_engine.dart';
import 'luna_dialogs.dart';

enum PeriodConflictOutcome {
  cancelled,
  ongoingFlow,
  newStartClosingPrevious,
  newStartSeparate,
  moveExistingStart,
}

class PeriodConflictResolution {
  final PeriodConflictOutcome outcome;
  final PeriodEntry? movePeriodEntry;

  const PeriodConflictResolution({
    required this.outcome,
    this.movePeriodEntry,
  });

  static const cancelled = PeriodConflictResolution(
    outcome: PeriodConflictOutcome.cancelled,
  );
}

/// Resolves overlapping or short-interval (<14d) period-start candidates consistently
/// across Logging and Calendar before mutating period history.
Future<PeriodConflictResolution> resolvePeriodStartConflictDialog(
  BuildContext context, {
  required PhaseColors colors,
  required DateTime targetDate,
  required List<PeriodEntry> periodHistory,
  int? daysSinceAnchor,
  bool allowMoveLaterStart = true,
}) async {
  final normTarget = targetDate.toCalendarDate();
  final conflict = CycleEngine.inspectStartCandidate(normTarget, periodHistory);

  if (conflict.overlappingPeriod != null) {
    final overlap = conflict.overlappingPeriod!;
    final choice = await showLunaChoiceDialog<String>(
      context,
      colors: colors,
      title: 'Overlaps recorded period',
      message:
          '${DateFormat('MMM d').format(normTarget)} falls inside your recorded period '
          '(${DateFormat('MMM d').format(overlap.startDate)}–'
          '${DateFormat('MMM d').format(overlap.endDate!)}). '
          'Log ongoing flow instead, or change the final day to ${DateFormat('MMM d, yyyy').format(normTarget.addCalendarDays(-1))} and start a new cycle?',
      actions: const [
        LunaDialogAction(label: 'Cancel', value: null),
        LunaDialogAction(
          label: 'Ongoing flow',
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
    if (!context.mounted || choice == null) {
      return PeriodConflictResolution.cancelled;
    }
    if (choice == 'flow') {
      return const PeriodConflictResolution(
        outcome: PeriodConflictOutcome.ongoingFlow,
      );
    }
    return PeriodConflictResolution(
      outcome: PeriodConflictOutcome.newStartClosingPrevious,
      movePeriodEntry: overlap,
    );
  }

  if (conflict.nearbyLaterPeriod != null &&
      conflict.nearbyEarlierPeriod == null) {
    final nextStart = conflict.nearbyLaterPeriod!;
    final gap = nextStart.startDate.calendarDaysDifference(normTarget);
    final choice = await showLunaChoiceDialog<String>(
      context,
      colors: colors,
      title: allowMoveLaterStart ? 'Move existing start or add new?' : 'Nearby recorded start',
      message:
          'You already have a period starting ${DateFormat('MMM d').format(nextStart.startDate)} '
          '($gap days later). Did that cycle start on ${DateFormat('MMM d').format(normTarget)} instead?',
      actions: [
        const LunaDialogAction(label: 'Cancel', value: null),
        if (allowMoveLaterStart)
          const LunaDialogAction(
            label: 'Move start here',
            value: 'move',
            isSecondaryAccent: true,
          ),
        const LunaDialogAction(
          label: 'Separate start',
          value: 'separate',
          isPrimary: true,
        ),
      ],
    );
    if (!context.mounted || choice == null) {
      return PeriodConflictResolution.cancelled;
    }
    if (choice == 'move') {
      return PeriodConflictResolution(
        outcome: PeriodConflictOutcome.moveExistingStart,
        movePeriodEntry: nextStart,
      );
    }
    return const PeriodConflictResolution(
      outcome: PeriodConflictOutcome.newStartSeparate,
    );
  }

  if (daysSinceAnchor != null && daysSinceAnchor >= 1 && daysSinceAnchor < 14) {
    final choice = await showLunaChoiceDialog<String>(
      context,
      colors: colors,
      title: 'New cycle or ongoing flow?',
      message:
          'You are on Day ${daysSinceAnchor + 1} of an active cycle. '
          'Did your current period just continue, or did a new cycle start here?',
      actions: const [
        LunaDialogAction(label: 'Cancel', value: null),
        LunaDialogAction(
          label: 'Ongoing flow',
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
    if (!context.mounted || choice == null) {
      return PeriodConflictResolution.cancelled;
    }
    if (choice == 'flow') {
      return const PeriodConflictResolution(
        outcome: PeriodConflictOutcome.ongoingFlow,
      );
    }
  }

  return const PeriodConflictResolution(
    outcome: PeriodConflictOutcome.newStartSeparate,
  );
}

Future<DateTime?> pickPeriodStartDateEdit(
  BuildContext context, {
  required DateTime currentStart,
  required DateTime lastAllowedDate,
  required PhaseColors colors,
}) {
  final init = currentStart.toCalendarDate();
  final last = lastAllowedDate.toCalendarDate();
  final safeInit = init.isAfter(last) ? last : init;
  return showDatePicker(
    context: context,
    initialDate: safeInit,
    firstDate: DateTime(2015),
    lastDate: last,
    helpText: 'Edit period start date',
    builder: (ctx, child) {
      return Theme(
        data: Theme.of(ctx).copyWith(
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
}

Future<bool> confirmEndPeriodDialog(
  BuildContext context, {
  required PhaseColors colors,
  required DateTime endDate,
  required int dayNumber,
  required bool isToday,
}) async {
  final dateStr = DateFormat('MMMM d').format(endDate.toCalendarDate());
  final bodyCopy = dayNumber <= 1
      ? 'Luna will record $dateStr as a 1-day period (your final bleeding day). Your flow entry on this date stays editable.'
      : 'Luna will mark $dateStr (Day $dayNumber) as the final bleeding day of this period. Any flow already logged here stays visible and editable.';

  final confirm = await showLunaChoiceDialog<bool>(
    context,
    colors: colors,
    title: isToday ? 'End period today?' : 'Ended on Day $dayNumber?',
    message: dayNumber > 14
        ? 'Does this bleeding belong to the period starting ${DateFormat('MMM d, yyyy').format(endDate.addCalendarDays(1 - dayNumber))}? Confirming records $dayNumber days. Cancel to record a separate start.\n\n$bodyCopy'
        : bodyCopy,
    actions: [
      const LunaDialogAction(label: 'Cancel', value: false),
      LunaDialogAction(
        label: isToday ? 'End period today' : 'Confirm end',
        value: true,
        isPrimary: true,
      ),
    ],
  );
  return confirm == true;
}

extension PeriodEndEditor on PeriodHistoryNotifier {
  Future<bool> chooseEnd(
      BuildContext context, DateTime endDate, PhaseColors colors) async {
    final gen = StorageService.storageGeneration;
    final entries = await StorageService.getPeriodHistory();
    final p = entries.where((p) => p.endDate == endDate).firstOrNull;
    if (p == null || !context.mounted) return false;
    final next =
        entries.where((e) => e.startDate.isAfter(p.startDate)).lastOrNull;
    final last = next?.startDate.addCalendarDays(-1) ??
        CycleEngine.currentNow().toCalendarDate();
    final choice = await choosePeriodEnd(context,
        colors: colors, period: p, lastDay: last);
    if (choice == null ||
        !context.mounted ||
        gen != StorageService.storageGeneration) {
      return false;
    }
    if (choice.date == null) {
      await clearPeriodStop(endDate, expected: p);
    } else {
      final later = (await StorageService.getLogEntries())
          .where((e) =>
              e.date.isAfter(choice.date!) &&
              (next == null || e.date.isBefore(next.startDate)) &&
              e.flow != null &&
              e.flow != FlowLevel.spotting)
          .toList();
      if (!context.mounted || gen != StorageService.storageGeneration) {
        return false;
      }
      if (later.isNotEmpty) {
        final ok = await showLunaChoiceDialog<bool>(context,
            colors: colors,
            title: 'Flow after this date',
            message:
                'Flow is also logged on ${DateFormat('MMM d').format(later.last.date)}. Keep that entry and change only the period end?',
            actions: const [
              LunaDialogAction(label: 'Cancel', value: false),
              LunaDialogAction(
                  label: 'Change end', value: true, isPrimary: true)
            ]);
        if (ok != true ||
            !context.mounted ||
            gen != StorageService.storageGeneration) {
          return false;
        }
      }
      await recordPeriodStop(choice.date!, expected: p);
    }
    return true;
  }
}

Future<({DateTime? date})?> choosePeriodEnd(
  BuildContext context, {
  required PhaseColors colors,
  required PeriodEntry period,
  required DateTime lastDay,
}) async {
  final edit = await showLunaChoiceDialog<bool>(context,
      colors: colors,
      title: 'Change recorded end date',
      message:
          'The final bleeding day is ${DateFormat('MMM d, yyyy').format(period.endDate!)}.',
      actions: const [
        LunaDialogAction(label: 'Cancel', value: null),
        LunaDialogAction(
            label: 'Clear end date', value: false, isDestructive: true),
        LunaDialogAction(label: 'Choose date', value: true, isPrimary: true),
      ]);
  if (!context.mounted || edit == null) return null;
  if (!edit) return (date: null,);
  final picked = await showDatePicker(
      context: context,
      firstDate: period.startDate,
      initialDate: period.endDate!.isAfter(lastDay) ? lastDay : period.endDate,
      lastDate: lastDay,
      helpText: 'Final bleeding day');
  return picked == null ? null : (date: picked,);
}
