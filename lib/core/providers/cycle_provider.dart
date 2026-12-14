import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/user_profile.dart';
import '../models/log_entry.dart';
import '../models/period_entry.dart';
import '../services/storage_service.dart';
import '../services/cycle_engine.dart';
import '../services/notification_service.dart';
import '../services/pattern_analysis_service.dart';
import '../services/cloud_ground_truth_service.dart';
import '../constants/phase_constants.dart';

class CycleBaselineDrift {
  final int currentBaseline;
  final int suggestedBaseline;
  final int cyclesAnalyzed;

  const CycleBaselineDrift({
    required this.currentBaseline,
    required this.suggestedBaseline,
    required this.cyclesAnalyzed,
  });
}

// -- Profile Provider -----------------------------------------------------------
final profileProvider = StateNotifierProvider<ProfileNotifier, UserProfile?>((ref) {
  return ProfileNotifier(ref);
});

class ProfileNotifier extends StateNotifier<UserProfile?> {
  final Ref _ref;
  ProfileNotifier(this._ref) : super(null) {
    _load();
  }

  void _load() {
    state = StorageService.getProfile();
  }

  Future<void> saveProfile(UserProfile profile) async {
    await StorageService.saveProfile(profile);
    await StorageService.invalidateDailyAiCaches();
    if (!mounted) return;
    state = profile;
    final history = _ref.read(periodHistoryProvider);
    final cycleState = CycleEngine.calculate(
      profile,
      periodHistory: history,
      isCycleLengthUnknown: StorageService.isCycleLengthUnknown(),
    );
    NotificationService.schedulePhaseNotifications(cycleState);
    CloudGroundTruthService.syncIfConnected();
  }

  /// Syncs profile.lastPeriodStart. Internal use only.
  /// External callers must use PeriodHistoryNotifier.addPeriodStart().
  Future<void> syncLastPeriod(DateTime? date) async {
    if (!mounted || state == null) return;
    final updated = date == null
        ? state!.copyWith(clearLastPeriod: true)
        : state!.copyWith(lastPeriodStart: date.toCalendarDate());
    await StorageService.saveProfile(updated);
    await StorageService.invalidateDailyAiCaches();
    if (!mounted) return;
    state = updated;
    final history = _ref.read(periodHistoryProvider);
    final cycleState = CycleEngine.calculate(
      updated,
      periodHistory: history,
      isCycleLengthUnknown: StorageService.isCycleLengthUnknown(),
    );
    NotificationService.schedulePhaseNotifications(cycleState);
    CloudGroundTruthService.syncIfConnected();
  }

  Future<void> updateCycleLengths({int? cycleLength, int? periodLength}) async {
    if (!mounted || state == null) return;
    final updated = state!.copyWith(
      averageCycleLength: cycleLength,
      averagePeriodLength: periodLength,
    );
    await StorageService.saveProfile(updated);
    await StorageService.invalidateDailyAiCaches();
    if (!mounted) return;
    state = updated;
    final history = _ref.read(periodHistoryProvider);
    final cycleState = CycleEngine.calculate(
      updated,
      periodHistory: history,
      isCycleLengthUnknown: StorageService.isCycleLengthUnknown(),
    );
    NotificationService.schedulePhaseNotifications(cycleState);
    CloudGroundTruthService.syncIfConnected();
  }

  Future<void> clear() async {
    await StorageService.clearProfile();
    await StorageService.invalidateDailyAiCaches();
    await NotificationService.cancelAll();
    state = null;
  }
}

// -- Period History Provider ----------------------------------------------------
final periodHistoryProvider =
    StateNotifierProvider<PeriodHistoryNotifier, List<PeriodEntry>>((ref) {
  return PeriodHistoryNotifier(ref);
});

class PeriodHistoryNotifier extends StateNotifier<List<PeriodEntry>> {
  final Ref _ref;
  bool _isLoaded = false;
  Future<void>? _loadFuture;
  Future<void> get ready => _loadFuture ?? Future.value();

  PeriodHistoryNotifier(this._ref) : super([]) {
    _loadFuture = _load();
  }

  Future<void> _load() async {
    final loaded = await StorageService.getPeriodHistory();
    if (!mounted) return;
    state = loaded;
    _isLoaded = true;
    await _syncAnchorWithProfile();
    if (mounted && StorageService.learnedCycle) await _recomputeCycleLength();
  }

  /// Keeps [UserProfile.lastPeriodStart] aligned with the newest period start in [state].
  Future<void> _syncAnchorWithProfile() async {
    if (!mounted) return;
    final profile = _ref.read(profileProvider);
    if (state.isNotEmpty) {
      final mostRecent = state.first.startDate.toCalendarDate();
      final currentAnchor = profile?.lastPeriodStart?.toCalendarDate();
      if (profile != null &&
          (currentAnchor == null || currentAnchor.calendarDaysDifference(mostRecent) != 0)) {
        await _ref.read(profileProvider.notifier).syncLastPeriod(mostRecent);
      }
    } else if (profile?.lastPeriodStart != null) {
      await _ref.read(profileProvider.notifier).syncLastPeriod(null);
    }
  }

  /// The single correct entry point for recording a period start anywhere in the app.
  /// Idempotent: safe to call multiple times for the same date.
  Future<void> addPeriodStart(DateTime date,
      {PeriodEntry? closePrevious, String source = 'logged'}) async {
    final normDate = date.toCalendarDate();

    if (!_isLoaded && _loadFuture != null) {
      await _loadFuture;
    }

    if (state.any((p) => p.startDate.calendarDaysDifference(normDate) == 0)) return;
    await StorageService.savePeriodEntry(
        PeriodEntry(
            id: PeriodEntry.newId(), startDate: normDate, source: source),
        closePrevious: closePrevious,
        markStart: true,
        addOnly: true);
    await _refreshAfterAnchorChange();
  }

  Future<void> _refreshAfterAnchorChange() async {
    final loaded = await StorageService.getPeriodHistory();
    if (!mounted) return;
    state = loaded;
    await _ref.read(logEntriesProvider.notifier).refresh();
    if (!mounted) return;
    await _ref.read(profileProvider.notifier).syncLastPeriod(state.firstOrNull?.startDate);
    if (!mounted) return;
    await _recomputeCycleLength();
    await _ref.read(logEntriesProvider.notifier).recomputePeriodLength();
    await StorageService.invalidateDailyAiCaches();
    final profile = _ref.read(profileProvider);
    if (profile != null) {
      final cycleState = CycleEngine.calculate(
        profile,
        periodHistory: state,
        isCycleLengthUnknown: StorageService.isCycleLengthUnknown(),
      );
      NotificationService.schedulePhaseNotifications(cycleState);
    }
  }

  Future<void> editPeriodEntry(String id, DateTime newDate,
      {PeriodEntry? expected}) async {
    await ready;
    final entry = state.where((e) => e.id == id).firstOrNull;
    if (entry == null) throw StateError('This period is no longer in history.');
    final date = newDate.toCalendarDate();
    if (entry.startDate.calendarDaysDifference(date) == 0) return;
    if (state.any((e) => e.id != id && e.startDate.calendarDaysDifference(date) == 0)) {
      throw StateError('A period already starts on this date.');
    }
    final end = entry.endDate?.toCalendarDate();
    if (end != null && end.isBefore(date)) {
      throw StateError('The start must be on or before the recorded end.');
    }
    final otherAsc = state.where((e) => e.id != id).toList()
      ..sort((a, b) => a.startDate.toCalendarDate().compareTo(b.startDate.toCalendarDate()));
    for (final other in otherAsc) {
      final oStart = other.startDate.toCalendarDate();
      final oEnd = other.endDate?.toCalendarDate();
      if (oStart.isBefore(date) && oEnd != null && !date.isAfter(oEnd)) {
        throw StateError('This date overlaps with your previous recorded period.');
      }
      if (end != null && oStart.isAfter(date) && !oStart.isAfter(end)) {
        throw StateError('This period end overlaps with the following recorded cycle.');
      }
    }
    final updated = entry.copyWith(
        startDate: date,
        bleedDurationDays:
            end == null ? null : end.calendarDaysDifference(date) + 1,
        clearBleedDuration: end == null,
        clearActualCycleLength: true);
    await StorageService.savePeriodEntry(updated,
        markStart: true,
        previousStart: entry.startDate,
        expected: expected ?? entry);
    await _refreshAfterAnchorChange();
    await _ref
        .read(logEntriesProvider.notifier)
        .syncActiveCycleBleedDuration(date);
  }

  Future<void> updatePeriodStart(DateTime newDate, {DateTime? oldDate}) async {
    await ready;
    if (state.isEmpty) {
      await addPeriodStart(newDate, source: 'settings');
      return;
    }
    if (oldDate == null) {
      final nearby = state
          .where((p) => newDate.calendarDaysDifference(p.startDate).abs() < 14)
          .firstOrNull;
      if (nearby == null) {
        await addPeriodStart(newDate, source: 'ai');
        return;
      }
      await editPeriodEntry(nearby.id, newDate);
      return;
    }
    final target = state
        .where((e) => e.startDate.calendarDaysDifference(oldDate) == 0)
        .firstOrNull;
    if (target == null) throw StateError('The original period could not be found.');
    await editPeriodEntry(target.id, newDate);
  }

  /// Auto-calibrates cycle length ONLY when the user marked their baseline as unknown.
  /// Explicitly configured user settings are never silently overwritten; sustained
  /// multi-cycle shifts are surfaced via [cycleBaselineDriftProvider] instead.
  Future<void> _recomputeCycleLength() async {
    if (!StorageService.isCycleLengthUnknown() && !StorageService.learnedCycle) {
      return;
    }
    final sorted = [...state]..sort((a, b) =>
        a.startDate.toCalendarDate().compareTo(b.startDate.toCalendarDate()));
    final validGaps = <int>[];
    for (int i = 1; i < sorted.length; i++) {
      final gap = sorted[i].startDate.calendarDaysDifference(sorted[i - 1].startDate);
      if (gap >= 21 && gap <= 45) {
        validGaps.add(gap);
      }
    }
    if (validGaps.length < 3) {
      if (StorageService.learnedCycle &&
          !StorageService.isCycleLengthUnknown()) {
        await StorageService.setCycleLengthUnknown(true);
        _ref.read(_calibrationRevisionProvider.notifier).state++;
      }
      return;
    }
    final recent = validGaps.sublist(validGaps.length - 3);
    final avgCycle = (recent.reduce((a, b) => a + b) / recent.length).round();
    final profile = _ref.read(profileProvider);
    if (profile != null) {
      final wasUnknown = StorageService.isCycleLengthUnknown();
      if (!wasUnknown && profile.averageCycleLength == avgCycle) return;
      if (wasUnknown) {
        await StorageService.setCycleLengthCalibrated(learned: true);
      }
      await _ref
          .read(profileProvider.notifier)
          .updateCycleLengths(cycleLength: avgCycle);
      if (wasUnknown && mounted) {
        _ref.read(_calibrationRevisionProvider.notifier).state++;
      }
    }
  }

  /// One-tap rollback of cycle anchor changes
  Future<void> undoPeriodStartUpdate(DateTime previousAnchor) async {
    final normPrev = DateTime(previousAnchor.year, previousAnchor.month, previousAnchor.day);
    if (!_isLoaded && _loadFuture != null) {
      await _loadFuture;
    }
    await updatePeriodStart(normPrev, oldDate: state.firstOrNull?.startDate);
  }

  /// Records the end of bleeding for the active cycle, locking its bleed duration
  /// so that future settings changes never alter this cycle's bleeding days.
  Future<void> recordPeriodStop(DateTime stopDate,
      {PeriodEntry? expected}) async {
    final generation = StorageService.storageGeneration;
    final normStop = stopDate.toCalendarDate();
    if (!_isLoaded && _loadFuture != null) {
      await _loadFuture;
    }
    final history = await StorageService.getPeriodHistory();
    final anchor =
        history.where((p) => !p.startDate.isAfter(normStop)).firstOrNull;
    if (anchor == null ||
        !mounted ||
        generation != StorageService.storageGeneration ||
        (expected != null && expected.id != anchor.id)) {
      throw StateError('The period changed. Review the dates again.');
    }
    final bleedDays = normStop.calendarDaysDifference(anchor.startDate) + 1;

    final updated = anchor.copyWith(
      endDate: normStop,
      bleedDurationDays: bleedDays,
      isUserSpecifiedDuration: true,
    );

    await StorageService.savePeriodEntry(updated, expected: expected ?? anchor);
    await StorageService.invalidateDailyAiCaches();
    state = await StorageService.getPeriodHistory();
    await _ref.read(logEntriesProvider.notifier).recomputePeriodLength();
    if (!mounted) return;
    final profile = _ref.read(profileProvider);
    if (profile != null) {
      final cycleState = CycleEngine.calculate(
        profile,
        periodHistory: state,
        isCycleLengthUnknown: StorageService.isCycleLengthUnknown(),
      );
      NotificationService.schedulePhaseNotifications(cycleState);
    }
    CloudGroundTruthService.syncIfConnected();
  }

  /// Clears the user-specified period stop date for the cycle containing [date],
  /// reverting to natural baseline or dynamically logged flow continuity.
  Future<void> clearPeriodStop(DateTime date, {PeriodEntry? expected}) async {
    final generation = StorageService.storageGeneration;
    final normDate = date.toCalendarDate();
    if (!_isLoaded && _loadFuture != null) {
      await _loadFuture;
    }
    state = await StorageService.getPeriodHistory();
    if (state.isEmpty) return;

    final sorted = [...state]
      ..sort((a, b) => b.startDate.toCalendarDate().compareTo(a.startDate.toCalendarDate()));
    final candidates = sorted
        .where((p) => normDate.calendarDaysDifference(p.startDate.toCalendarDate()) >= 0)
        .toList();
    if (candidates.isEmpty) return;
    final anchor = candidates.first;

    final updated = anchor.copyWith(
      clearEndDate: true,
      clearBleedDuration: true,
      isUserSpecifiedDuration: false,
    );

    if (generation != StorageService.storageGeneration ||
        expected != null && expected.id != anchor.id) {
      throw StateError('The period changed. Review the dates again.');
    }
    await StorageService.savePeriodEntry(updated, expected: expected ?? anchor);
    await StorageService.invalidateDailyAiCaches();
    state = await StorageService.getPeriodHistory();
    await _ref.read(logEntriesProvider.notifier).syncActiveCycleBleedDuration(anchor.startDate);
    await _ref.read(logEntriesProvider.notifier).recomputePeriodLength();
    final profile = _ref.read(profileProvider);
    if (profile != null) {
      final cycleState = CycleEngine.calculate(
        profile,
        periodHistory: state,
        isCycleLengthUnknown: StorageService.isCycleLengthUnknown(),
      );
      NotificationService.schedulePhaseNotifications(cycleState);
    }
    CloudGroundTruthService.syncIfConnected();
  }

  Future<void> removePeriodEntry(String id) async {
    await StorageService.deletePeriodEntry(id);
    await _refreshAfterAnchorChange();
  }

  Future<void> refresh() async {
    final loaded = await StorageService.getPeriodHistory();
    if (!mounted) return;
    state = loaded;
    _isLoaded = true;
    await _syncAnchorWithProfile();
  }
}

// -- Reactive Authoritative Local Calendar Day --------------------------------
final currentCalendarDateProvider = StateProvider<DateTime>(
  (ref) => CycleEngine.currentNow().toCalendarDate(),
);

// -- Cycle State Provider -------------------------------------------------------
final cycleStateProvider = Provider<CycleState?>((ref) {
  final profile = ref.watch(profileProvider);
  final history = ref.watch(periodHistoryProvider);
  final isUnknown = ref.watch(isCycleLengthUnknownProvider);
  final today = ref.watch(currentCalendarDateProvider);
  if (profile == null) return null;
  final flow = ref.watch(todayLogProvider)?.flow;
  return CycleEngine.calculate(
    profile,
    asOf: today,
    observedFlow: flow != null && flow != FlowLevel.spotting,
    periodHistory: history,
    isCycleLengthUnknown: isUnknown,
  );
});

// -- Cycle Anchor Presence Provider ---------------------------------------------
final hasCycleAnchorProvider = Provider<bool>((ref) {
  final profile = ref.watch(profileProvider);
  final history = ref.watch(periodHistoryProvider);
  return profile?.lastPeriodStart != null || history.isNotEmpty;
});

final _calibrationRevisionProvider = StateProvider<int>((ref) => 0);

// -- Unknown Cycle Length State Provider ----------------------------------------
final isCycleLengthUnknownProvider = Provider<bool>((ref) {
  ref.watch(profileProvider);
  ref.watch(periodHistoryProvider);
  ref.watch(_calibrationRevisionProvider);
  return StorageService.isCycleLengthUnknown();
});

// -- Current Phase Provider -----------------------------------------------------
final currentPhaseProvider = Provider<CyclePhase>((ref) {
  final hasCycle = ref.watch(hasCycleAnchorProvider);
  if (!hasCycle) return CyclePhase.follicular;
  final cycleState = ref.watch(cycleStateProvider);
  return cycleState?.phase ?? CyclePhase.follicular;
});

// -- Cycle Gap Analysis & Abnormality Provider ------------------------------
final cycleGapAnalysisProvider = Provider<CycleGapAnalysis>((ref) {
  final profile = ref.watch(profileProvider);
  final history = ref.watch(periodHistoryProvider);
  final today = ref.watch(currentCalendarDateProvider);
  if (profile == null) return CycleGapAnalysis.unknown;
  final prediction = ref.watch(cycleStateProvider);
  final analysis = CycleEngine.analyzeGaps(
    profile,
    history,
    asOf: today,
    isCycleLengthUnknown: StorageService.isCycleLengthUnknown(),
  );
  return prediction?.isAnchored == true &&
          prediction?.nextPeriodDate == null &&
          !StorageService.isCycleLengthUnknown()
      ? analysis.withoutPrediction()
      : analysis;
});

// -- Baseline Drift Suggestion Provider (non-destructive) ----------------------
final cycleBaselineDriftProvider = Provider<CycleBaselineDrift?>((ref) {
  final profile = ref.watch(profileProvider);
  final history = ref.watch(periodHistoryProvider);
  final isUnknown = ref.watch(isCycleLengthUnknownProvider);
  if (profile == null || isUnknown || history.length < 4) return null;

  final sorted = [...history]
    ..sort((a, b) => a.startDate.toCalendarDate().compareTo(b.startDate.toCalendarDate()));
  final validGaps = <int>[];
  for (int i = 1; i < sorted.length; i++) {
    final gap = sorted[i].startDate.calendarDaysDifference(sorted[i - 1].startDate);
    if (gap >= 21 && gap <= 45) validGaps.add(gap);
  }
  if (validGaps.length < 3) return null;
  final recent = validGaps.length > 5 ? validGaps.sublist(validGaps.length - 5) : validGaps;
  final avg = (recent.reduce((a, b) => a + b) / recent.length).round();
  if ((avg - profile.averageCycleLength).abs() < 2) return null;
  return CycleBaselineDrift(
    currentBaseline: profile.averageCycleLength,
    suggestedBaseline: avg,
    cyclesAnalyzed: recent.length,
  );
});

// -- Unknown Period Length State Provider ---------------------------------------
final isPeriodLengthUnknownProvider = Provider<bool>((ref) {
  ref.watch(profileProvider);
  ref.watch(periodHistoryProvider);
  ref.watch(logEntriesProvider);
  ref.watch(_calibrationRevisionProvider);
  return StorageService.isPeriodLengthUnknown();
});

// -- Log Entries Provider -------------------------------------------------------
final logEntriesProvider =
    StateNotifierProvider<LogEntriesNotifier, List<LogEntry>>((ref) {
  return LogEntriesNotifier(ref);
});

class LogEntriesNotifier extends StateNotifier<List<LogEntry>> {
  final Ref _ref;
  Future<void>? _loadFuture;
  Future<void> get ready => _loadFuture ?? Future.value();

  LogEntriesNotifier(this._ref) : super([]) {
    _loadFuture = _load();
  }

  Future<void> _load() async {
    await _ref.read(periodHistoryProvider.notifier).ready;
    if (!mounted) return;
    // Use a generous limit (5 years) to ensure full longitudinal pattern analysis
    final loaded = await StorageService.getLogEntries(limit: 1825);
    if (!mounted) return;
    state = loaded;
    await _recomputePeriodLength();
  }

  Future<void> addEntry(LogEntry entry,
      {bool removeStart = false,
      PeriodEntry? closePrevious,
      PeriodEntry? movePrevious,
      LogEntry? expectedLog}) async {
    await ready;
    await _ref.read(periodHistoryProvider.notifier).ready;
    if (!mounted) return;
    final periods = _ref.read(periodHistoryProvider);
    final anchor = periods.where((p) => p.startDate.calendarDaysDifference(entry.date) == 0).firstOrNull;
    final previous = await StorageService.getLogForDate(entry.date);
    await StorageService.saveLogEntry(entry,
        reconcileStart: true,
        removeStart: removeStart,
        closePrevious: closePrevious,
        movePrevious: movePrevious,
        expectedLog: expectedLog);
    if (!mounted) return;
    if ((entry.periodStarted && anchor == null) || (removeStart && anchor != null)) {
      await _ref.read(periodHistoryProvider.notifier)._refreshAfterAnchorChange();
    } else {
      await refresh();
    }
    if (!mounted) return;
    await syncActiveCycleBleedDuration(entry.date,
        flowChanged: previous?.flow != entry.flow);
    if (!mounted) return;
    await _recomputePeriodLength();
    await StorageService.invalidateDailyAiCaches();
    final profile = _ref.read(profileProvider);
    if (profile != null) {
      final cycleState = CycleEngine.calculate(
        profile,
        periodHistory: _ref.read(periodHistoryProvider),
        isCycleLengthUnknown: StorageService.isCycleLengthUnknown(),
      );
      NotificationService.schedulePhaseNotifications(cycleState);
    }
    CloudGroundTruthService.syncIfConnected();
  }

  Future<void> deleteEntry(String id, {LogEntry? expected}) async {
    await ready;
    await _ref.read(periodHistoryProvider.notifier).ready;
    if (!mounted) return;
    final entry =
        state.where((e) => e.id == id).firstOrNull ?? await StorageService.getLogById(id);
    if (!mounted) return;
    await StorageService.deleteLogEntry(id, expected: expected);
    if (!mounted) return;
    state = state.where((e) => e.id != id).toList();
    if (entry != null) {
      final history = _ref.read(periodHistoryProvider);
      final normDate = entry.date.toCalendarDate();
      final anchor = history
          .where((p) => p.startDate.calendarDaysDifference(normDate) == 0)
          .firstOrNull;
      if (anchor != null) {
        await _ref.read(periodHistoryProvider.notifier).removePeriodEntry(anchor.id);
      }
      if (!mounted) return;
      await syncActiveCycleBleedDuration(entry.date);
    }
    if (!mounted) return;
    await _recomputePeriodLength();
    await StorageService.invalidateDailyAiCaches();
    final profile = _ref.read(profileProvider);
    if (profile != null) {
      final cycleState = CycleEngine.calculate(
        profile,
        periodHistory: _ref.read(periodHistoryProvider),
        isCycleLengthUnknown: StorageService.isCycleLengthUnknown(),
      );
      NotificationService.schedulePhaseNotifications(cycleState);
    }
    CloudGroundTruthService.syncIfConnected();
  }

  Future<void> deleteTodayEntry() async {
    await ready;
    await _ref.read(periodHistoryProvider.notifier).ready;
    if (!mounted) return;
    final todayNorm = CycleEngine.currentNow().toCalendarDate();
    final history = _ref.read(periodHistoryProvider);
    final anchorToday = history
        .where((p) => p.startDate.calendarDaysDifference(todayNorm) == 0)
        .firstOrNull;
    final toRemove = state
        .where((e) => e.date.calendarDaysDifference(todayNorm) == 0)
        .toList();

    if (anchorToday != null) {
      // Preserve the confirmed period start anchor while clearing today's check-in observations.
      final keptId = toRemove.isNotEmpty ? toRemove.first.id : PeriodEntry.newId();
      final bareAnchor = LogEntry(
        id: keptId,
        date: todayNorm,
        symptoms: const [],
        periodStarted: true,
      );
      await StorageService.saveLogEntry(bareAnchor, reconcileStart: true);
      state = [
        bareAnchor,
        ...state.where((e) => e.date.calendarDaysDifference(todayNorm) != 0),
      ];
    } else {
      for (final entry in toRemove) {
        await StorageService.deleteLogEntry(entry.id);
      }
      state = state
          .where((e) => e.date.calendarDaysDifference(todayNorm) != 0)
          .toList();
    }

    await syncActiveCycleBleedDuration(todayNorm);
    await _recomputePeriodLength();
    await StorageService.invalidateDailyAiCaches();
    CloudGroundTruthService.syncIfConnected();
  }

  /// Restores a previous snapshot of LogEntry for a specific date (Universal Undo)
  /// without ever erasing a confirmed period start anchor.
  Future<void> restoreSnapshot(DateTime date, LogEntry? previousEntry) async {
    await ready;
    await _ref.read(periodHistoryProvider.notifier).ready;
    if (!mounted) return;
    final normDate = date.toCalendarDate();
    final history = _ref.read(periodHistoryProvider);
    final anchor = history
        .where((p) => p.startDate.calendarDaysDifference(normDate) == 0)
        .firstOrNull;
    final index = state.indexWhere((e) => e.date.calendarDaysDifference(normDate) == 0);

    if (previousEntry == null) {
      if (anchor != null) {
        final keptId = index != -1 ? state[index].id : PeriodEntry.newId();
        final bareAnchor = LogEntry(
          id: keptId,
          date: normDate,
          symptoms: const [],
          periodStarted: true,
        );
        await StorageService.saveLogEntry(bareAnchor, reconcileStart: true);
      } else if (index != -1) {
        final existingId = state[index].id;
        await StorageService.deleteLogEntry(existingId);
      }
    } else {
      final safePrev = LogEntry(
        id: previousEntry.id,
        date: normDate,
        mood: previousEntry.mood,
        energyLevel: previousEntry.energyLevel,
        sleepQuality: previousEntry.sleepQuality,
        flow: previousEntry.flow,
        cramps: previousEntry.cramps,
        symptoms: previousEntry.symptoms,
        notes: previousEntry.notes,
        periodStarted: anchor != null ? true : previousEntry.periodStarted,
      );
      await StorageService.saveLogEntry(safePrev, reconcileStart: true);
    }
    await refresh();
    if (!mounted) return;
    await syncActiveCycleBleedDuration(normDate);
    if (!mounted) return;
    await _recomputePeriodLength();
    await StorageService.invalidateDailyAiCaches();
    final profile = _ref.read(profileProvider);
    if (profile != null) {
      final cycleState = CycleEngine.calculate(
        profile,
        periodHistory: _ref.read(periodHistoryProvider),
        isCycleLengthUnknown: StorageService.isCycleLengthUnknown(),
      );
      NotificationService.schedulePhaseNotifications(cycleState);
    }
    CloudGroundTruthService.syncIfConnected();
  }

  static bool _isActiveBleedFlow(FlowLevel? flow) =>
      flow != null && flow != FlowLevel.spotting;

  /// Dynamically synchronizes cycle bleed duration when active flow (light/medium/heavy)
  /// is logged after an end date or on extended bleed days, while guarding against
  /// spotting, closed historical cycles, and unrelated logs overwriting a corrected stop date.
  Future<void> syncActiveCycleBleedDuration(DateTime date,
      {bool flowChanged = false}) async {
    await _ref.read(periodHistoryProvider.notifier).ready;
    if (!mounted) return;
    final normDate = date.toCalendarDate();
    final history = _ref.read(periodHistoryProvider);
    if (history.isEmpty) return;

    final sortedAsc = [...history]
      ..sort((a, b) => a.startDate.toCalendarDate().compareTo(b.startDate.toCalendarDate()));

    PeriodEntry? cycle;
    DateTime? nextStart;
    for (var i = 0; i < sortedAsc.length; i++) {
      final candidate = sortedAsc[i];
      final candidateStart = candidate.startDate.toCalendarDate();
      final candidateNext = i + 1 < sortedAsc.length
          ? sortedAsc[i + 1].startDate.toCalendarDate()
          : null;
      final diff = normDate.calendarDaysDifference(candidateStart);
      if (diff >= 0 &&
          diff < 14 &&
          (candidateNext == null || normDate.isBefore(candidateNext))) {
        cycle = candidate;
        nextStart = candidateNext;
        break;
      }
    }
    if (cycle == null) return;

    final cycleStart = cycle.startDate.toCalendarDate();
    final profile = _ref.read(profileProvider);
    final baselinePeriod = profile?.averagePeriodLength ?? 5;
    final savedDayLog = state
        .where((e) => e.date.calendarDaysDifference(normDate) == 0)
        .firstOrNull;

    final bool shouldReopenActiveStop;
    if (flowChanged &&
        cycle.endDate != null &&
        nextStart == null &&
        savedDayLog != null &&
        _isActiveBleedFlow(savedDayLog.flow)) {
      final endNorm = cycle.endDate!.toCalendarDate();
      final diffFromStart = normDate.calendarDaysDifference(cycleStart);
      final daysAfterStop = normDate.calendarDaysDifference(endNorm);
      shouldReopenActiveStop =
          diffFromStart >= 0 && diffFromStart < 14 && daysAfterStop > 0 && daysAfterStop <= 4;
    } else {
      shouldReopenActiveStop = false;
    }

    if (cycle.endDate != null && !shouldReopenActiveStop) {
      return;
    }

    // Collect all dates with active bleed flow within this cycle's 14-day bleed window
    final flowDays = state.where((e) {
      final eNorm = e.date.toCalendarDate();
      final diff = eNorm.calendarDaysDifference(cycleStart);
      return diff >= 0 &&
          diff < 14 &&
          (nextStart == null || eNorm.isBefore(nextStart)) &&
          _isActiveBleedFlow(e.flow);
    }).map((e) => e.date.toCalendarDate().calendarDaysDifference(cycleStart) + 1).toList();

    final maxFlowDay = flowDays.isNotEmpty ? flowDays.reduce((a, b) => a > b ? a : b) : null;

    if (shouldReopenActiveStop) {
      final reopenedDays = maxFlowDay ?? (normDate.calendarDaysDifference(cycleStart) + 1);
      final updated = cycle.copyWith(
        clearEndDate: true,
        bleedDurationDays: reopenedDays,
        isUserSpecifiedDuration: true,
      );
      await StorageService.savePeriodEntry(updated, expected: cycle);
      await StorageService.invalidateDailyAiCaches();
      await _ref.read(periodHistoryProvider.notifier).refresh();
    } else if (maxFlowDay != null &&
        (maxFlowDay > baselinePeriod ||
            (cycle.isUserSpecifiedDuration && maxFlowDay > (cycle.bleedDurationDays ?? 0)))) {
      if (cycle.bleedDurationDays != maxFlowDay || cycle.endDate != null) {
        final updated = cycle.copyWith(
          clearEndDate: true,
          bleedDurationDays: maxFlowDay,
          isUserSpecifiedDuration: true,
        );
        await StorageService.savePeriodEntry(updated, expected: cycle);
        await StorageService.invalidateDailyAiCaches();
        await _ref.read(periodHistoryProvider.notifier).refresh();
      }
    } else if (cycle.endDate == null &&
        cycle.isUserSpecifiedDuration &&
        ((cycle.bleedDurationDays ?? 0) > baselinePeriod ||
            maxFlowDay == null ||
            maxFlowDay < (cycle.bleedDurationDays ?? 0))) {
      final updated = cycle.copyWith(
        clearEndDate: true,
        clearBleedDuration: true,
        isUserSpecifiedDuration: false,
      );
      await StorageService.savePeriodEntry(updated, expected: cycle);
      await StorageService.invalidateDailyAiCaches();
      await _ref.read(periodHistoryProvider.notifier).refresh();
    }
  }

  /// Re-evaluates period length calibration against completed Start+End periods and flow logs.
  Future<void> recomputePeriodLength() async {
    await ready;
    await _recomputePeriodLength();
  }

  /// Clinically guarded period length calibration:
  /// 1. Excludes bleeding from the current active cycle (ongoing bleeds must NEVER shrink period length).
  /// 2. Requires at least 2 completed historical cycles before calibrating baseline.
  /// 3. Treats single 1-2 day or 9+ day bleeds as individual anomalies, protecting baseline rhythm.
  /// 4. Floor is strictly 3 days (normal physiological lower bound).
  Future<void> _recomputePeriodLength() async {
    await _ref.read(periodHistoryProvider.notifier).ready;
    if (!StorageService.isPeriodLengthUnknown() &&
        !StorageService.learnedPeriod) {
      return;
    }
    final history = [..._ref.read(periodHistoryProvider)]
      ..sort((a, b) => b.startDate.compareTo(a.startDate));
    final today = CycleEngine.currentNow().toCalendarDate();
    // One duration per episode. Missing observations do not count as flow.
    final runs = <int>[];
    for (int i = 0; i < history.length; i++) {
      final start = history[i].startDate.toCalendarDate();
      final end = history[i].endDate;
      if (end != null) {
        if (today.calendarDaysDifference(end) >= 14) {
          runs.add(end.calendarDaysDifference(start) + 1);
        }
        continue;
      }
      if (i == 0) continue;
      final next = history[i - 1].startDate.toCalendarDate();
      final observed = <int>{0};
      for (final e in state) {
        if (!_isActiveBleedFlow(e.flow) || !e.date.isBefore(next)) continue;
        final offset = e.date.calendarDaysDifference(start);
        if (offset >= 0 && offset < 14) observed.add(offset);
      }
      if (observed.length == observed.reduce((a, b) => a > b ? a : b) + 1 &&
          today.calendarDaysDifference(start) >= observed.length + 13) {
        runs.add(observed.length);
      }
    }
    final physiologicalRuns = runs.where((r) => r >= 3 && r <= 8).toList();
    if (physiologicalRuns.length < 2) {
      if (StorageService.learnedPeriod &&
          !StorageService.isPeriodLengthUnknown()) {
        await StorageService.setPeriodLengthUnknown(true);
        _ref.read(_calibrationRevisionProvider.notifier).state++;
      }
      return;
    }
    final avgPeriod = (physiologicalRuns.reduce((a, b) => a + b) / physiologicalRuns.length).round().clamp(3, 8);
    final profile = _ref.read(profileProvider);
    if (profile != null) {
      final wasUnknown = StorageService.isPeriodLengthUnknown();
      if (wasUnknown) {
        await StorageService.setPeriodLengthCalibrated(learned: true);
      }
      if (profile.averagePeriodLength != avgPeriod) {
        await _ref.read(profileProvider.notifier).updateCycleLengths(periodLength: avgPeriod);
      }
      if (wasUnknown && mounted) {
        _ref.read(_calibrationRevisionProvider.notifier).state++;
      }
    }
  }

  Future<void> refresh() async {
    final loaded = await StorageService.getLogEntries(limit: 1825);
    if (!mounted) return;
    state = loaded;
  }

  LogEntry? get todayEntry {
    final today = CycleEngine.currentNow().toCalendarDate();
    try {
      return state.firstWhere(
        (e) =>
            e.date.year == today.year &&
            e.date.month == today.month &&
            e.date.day == today.day,
      );
    } catch (_) {
      return null;
    }
  }
}

// -- Today Log Provider ---------------------------------------------------------
final todayLogProvider = Provider<LogEntry?>((ref) {
  final entries = ref.watch(logEntriesProvider);
  final today = ref.watch(currentCalendarDateProvider);
  try {
    return entries.firstWhere(
      (e) =>
          e.date.year == today.year &&
          e.date.month == today.month &&
          e.date.day == today.day,
    );
  } catch (_) {
    return null;
  }
});

// -- Longitudinal Pattern Intelligence Provider ---------------------------------
final patternProfileProvider = Provider<LongitudinalProfile>((ref) {
  final logs = ref.watch(logEntriesProvider);
  final profile = ref.watch(profileProvider);
  final history = ref.watch(periodHistoryProvider);
  final today = ref.watch(currentCalendarDateProvider);
  final isCycleUnknown = ref.watch(isCycleLengthUnknownProvider);
  if (profile == null) {
    return PatternAnalysisService.analyze(
      logs: logs,
      profile: UserProfile(
        id: 'default',
        name: 'You',
        averageCycleLength: 28,
        averagePeriodLength: 5,
        createdAt: today,
      ),
      periodHistory: history,
      asOf: today,
      isCycleLengthUnknown: isCycleUnknown,
    );
  }
  return PatternAnalysisService.analyze(
    logs: logs,
    profile: profile,
    periodHistory: history,
    asOf: today,
    isCycleLengthUnknown: isCycleUnknown,
  );
});
