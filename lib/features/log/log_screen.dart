import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:go_router/go_router.dart';
import 'package:uuid/uuid.dart';
import 'package:intl/intl.dart' hide TextDirection;
import '../../core/constants/phase_constants.dart';
import '../../core/models/log_entry.dart';
import '../../core/models/period_entry.dart';
import '../../core/providers/cycle_provider.dart';
import '../../core/providers/theme_provider.dart';
import '../../core/services/cycle_engine.dart';
import '../../core/services/period_action_decision.dart';
import '../../core/services/storage_service.dart';
import '../../core/theme/luna_tokens.dart';
import '../../shared/widgets/luna_dialogs.dart';
import '../../shared/widgets/period_action_helpers.dart';

class LogScreen extends ConsumerStatefulWidget {
  final DateTime? initialDate;
  final bool editFlow;
  const LogScreen({super.key, this.initialDate, this.editFlow = false});

  @override
  ConsumerState<LogScreen> createState() => _LogScreenState();
}

class _LogScreenState extends ConsumerState<LogScreen> with WidgetsBindingObserver {
  late final DateTime _targetDate;
  LogEntry? _original;
  late int _loadedGeneration;
  bool _loading = true;
  bool _loadFailed = false;
  bool _hasAnimatedOnce = false;

  bool get _isLoggingToday {
    final now = CycleEngine.currentNow();
    return _targetDate.year == now.year &&
        _targetDate.month == now.month &&
        _targetDate.day == now.day;
  }
  MoodLevel _mood = MoodLevel.decent;
  bool _moodSelected = false;
  bool _isSaving = false;
  bool _isMutatingPeriod = false;
  String? _existingEntryId;

  // Energy level: adult slider (1 to 5, nullable if untouched)
  int? _energy;

  // Optional deeper fields
  FlowLevel? _flow;
  CrampLevel? _cramps;
  SleepQuality? _sleep;
  final _notesController = TextEditingController();

  // Period start state
  bool _periodStarted = false;
  bool _periodAlreadyLoggedToday = false;
  bool _periodToggledLocally = false;
  PeriodEntry? _pendingOverlap;
  PeriodEntry? _pendingMove;
  bool _explicitFlowCorrection = false;
  bool _periodDatesExpanded = false;

  // Symptoms (session-locked ordering prevents tiles from jumping when tapped)
  final List<String> _symptoms = [];
  List<Map<String, String>>? _sessionSymptomOrder;

  static const List<Map<String, String>> _quickSymptoms = [
    {'e': '💧', 'l': 'Bloating'},
    {'e': '🤕', 'l': 'Headache'},
    {'e': '😴', 'l': 'Tired'},
    {'e': '🧠', 'l': 'Brain fog'},
    {'e': '😰', 'l': 'Anxious'},
    {'e': '😢', 'l': 'Sad'},
    {'e': '🍫', 'l': 'Cravings'},
    {'e': '😤', 'l': 'Irritable'},
    {'e': '🤢', 'l': 'Nausea'},
    {'e': '💪', 'l': 'Tender'},
    {'e': '🔥', 'l': 'Hot flashes'},
    {'e': '🌟', 'l': 'Feeling good'},
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _notesController.addListener(() {
      if (mounted) setState(() {});
    });
    final date = widget.initialDate ?? CycleEngine.currentNow();
    _explicitFlowCorrection = widget.editFlow;
    _targetDate = DateTime(date.year, date.month, date.day);
    _loadDate();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) {
      final nowDate = CycleEngine.currentNow().toCalendarDate();
      final current = ref.read(currentCalendarDateProvider);
      if (current.calendarDaysDifference(nowDate) != 0) {
        ref.read(currentCalendarDateProvider.notifier).state = nowDate;
      }
    }
  }

  List<Map<String, String>> _buildInitialSymptomOrder() {
    final profile = ref.read(profileProvider);
    final history = ref.read(periodHistoryProvider);
    final isUnknown = ref.read(isCycleLengthUnknownProvider);
    final today = ref.read(currentCalendarDateProvider);
    final cycleState = profile == null
        ? null
        : CycleEngine.calculateForDate(
            profile,
            _targetDate,
            asOf: today,
            periodHistory: history,
            isCycleLengthUnknown: isUnknown,
          );
    final hasAnchor = profile?.lastPeriodStart != null || history.isNotEmpty;
    final phase = cycleState?.phase;
    final calibrating = cycleState?.isPhaseCalibrating ?? false;
    final suggested = <String>{};
    if (hasAnchor && phase != null && !calibrating) {
      switch (phase) {
        case CyclePhase.menstrual:
          suggested.addAll(['Tired', 'Bloating', 'Headache', 'Sad', 'Tender']);
          break;
        case CyclePhase.follicular:
          suggested.addAll(['Feeling good', 'Brain fog']);
          break;
        case CyclePhase.ovulatory:
          suggested.addAll(['Feeling good', 'Tender', 'Hot flashes', 'Cravings']);
          break;
        case CyclePhase.earlyLuteal:
          suggested.addAll(['Bloating', 'Cravings', 'Tired', 'Tender']);
          break;
        case CyclePhase.lateLuteal:
          suggested.addAll(['Irritable', 'Bloating', 'Cravings', 'Anxious', 'Tired', 'Headache']);
          break;
      }
      final dominant = ref.read(patternProfileProvider).dominantPhaseSymptoms[phase];
      if (dominant != null) {
        for (final s in dominant) {
          suggested.add(s.split(' ').last);
        }
      }
    }
    return [..._quickSymptoms]..sort((a, b) {
        final sugA = suggested.contains(a['l']);
        final sugB = suggested.contains(b['l']);
        if (sugA != sugB) return sugA ? -1 : 1;
        return 0;
      });
  }

  Future<void> _loadDate() async {
    try {
      await ref.read(periodHistoryProvider.notifier).ready;
      final generation = StorageService.storageGeneration;
      final existing = await StorageService.getLogForDate(_targetDate);
      if (generation != StorageService.storageGeneration) {
        throw StateError('Profile changed.');
      }
      if (!mounted) return;
      final anchored = ref.read(periodHistoryProvider).any(
          (p) => p.startDate.calendarDaysDifference(_targetDate) == 0);
      final initialOrder = _buildInitialSymptomOrder();
      setState(() {
        _loadedGeneration = StorageService.storageGeneration;
        _original = existing;
        _existingEntryId = existing?.id;
        _mood = existing?.mood ?? MoodLevel.decent;
        _moodSelected = existing?.mood != null;
        _energy = existing?.energyLevel;
        _flow = existing?.flow;
        _cramps = existing?.cramps;
        _sleep = existing?.sleepQuality;
        _symptoms..clear()..addAll(existing?.symptoms ?? []);
        _notesController.text = existing?.notes ?? '';
        _periodAlreadyLoggedToday = anchored;
        _periodStarted = anchored;
        _periodToggledLocally = false;
        _pendingOverlap = null;
        _pendingMove = null;
        _sessionSymptomOrder = initialOrder;
        _loadFailed = false;
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() { _loadFailed = true; _loading = false; });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _notesController.dispose();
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

  bool get _canSave =>
      _existingEntryId != null ||
      (_periodAlreadyLoggedToday && !_periodStarted) ||
      _moodSelected ||
      _energy != null ||
      _symptoms.isNotEmpty ||
      _periodStarted ||
      _flow != null ||
      _cramps != null ||
      _sleep != null ||
      _notesController.text.trim().isNotEmpty;

  Future<void> _save() async {
    if (_isSaving) return;
    if (_targetDate.isAfter(CycleEngine.currentNow().toCalendarDate())) {
      showLunaSnackBar(
        context,
        colors: ref.read(phaseColorsProvider),
        message: 'Future dates are for predictions only',
      );
      return;
    }
    if (!_canSave) {
      showLunaSnackBar(
        context,
        colors: ref.read(phaseColorsProvider),
        message: 'Record at least one detail first',
      );
      return;
    }

    final colors = ref.read(phaseColorsProvider);
    final messenger = lunaMessengerKey.currentState ?? ScaffoldMessenger.maybeOf(context);
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    setState(() => _isSaving = true);

    try {
      final trimmedNotes = _notesController.text.trim();
      final entryId = _existingEntryId ?? const Uuid().v4();
      var entry = LogEntry(
        id: entryId,
        date: _targetDate,
        mood: _moodSelected ? _mood : null,
        energyLevel: _energy,
        flow: _flow,
        cramps: _cramps,
        sleepQuality: _sleep,
        symptoms: _symptoms,
        notes: trimmedNotes.isEmpty ? null : trimmedNotes,
        periodStarted: _periodStarted,
      );
      final latest = await StorageService.getLogForDate(_targetDate);
      if (!mounted) return;
      if (_loadedGeneration != StorageService.storageGeneration ||
          (_original != null && latest?.id != _original?.id)) {
        throw StateError(
            'This log changed. Reopen it to review the latest version.');
      }
      if (latest != null) {
        final conflicts = <String>[];
        final base = _original ??
            LogEntry(id: latest.id, date: _targetDate, symptoms: []);
        entry = LogEntry.mergeEdits(base, latest, entry, conflicts);
        if (conflicts.isNotEmpty) {
          throw StateError(
              'New edits to ${conflicts.join(", ")}. Reopen this date to review them.');
        }
      }
      final bool isRemoval = !entry.hasBiomarkerData && !entry.periodStarted;
      final bool isUpdate = !isRemoval && _existingEntryId != null;

      if (isRemoval) {
        if (_existingEntryId != null) {
          await ref
              .read(logEntriesProvider.notifier)
              .deleteEntry(_existingEntryId!, expected: latest);
        } else if (_periodAlreadyLoggedToday) {
          final anchored = ref.read(periodHistoryProvider).where(
              (p) => p.startDate.calendarDaysDifference(_targetDate) == 0).firstOrNull;
          if (anchored != null) {
            await ref.read(periodHistoryProvider.notifier).removePeriodEntry(anchored.id);
          }
        }
      } else {
        await ref.read(logEntriesProvider.notifier).addEntry(entry,
            closePrevious: entry.periodStarted ? _pendingOverlap : null,
            movePrevious: entry.periodStarted ? _pendingMove : null,
            removeStart: _periodAlreadyLoggedToday && !_periodStarted,
            expectedLog: latest);
      }
      if (!mounted) return;
      final isToday = _isLoggingToday;
      final dateLabel = DateFormat('MMM d').format(_targetDate);
      final confirmationMessage = isRemoval
          ? (isToday ? 'Today\'s check-in removed' : 'Removed log for $dateLabel')
          : (isUpdate
              ? (isToday ? 'Today\'s log updated' : 'Updated log for $dateLabel')
              : (isToday ? 'Today\'s log saved' : 'Saved log for $dateLabel'));

      if (!reduceMotion) {
        unawaited(HapticFeedback.lightImpact());
      }

      final router = GoRouter.maybeOf(context);
      if (router != null && router.canPop()) {
        router.pop(true);
      } else if (Navigator.of(context).canPop()) {
        Navigator.of(context).pop(true);
      } else if (router != null) {
        router.go('/home');
      }

      WidgetsBinding.instance.addPostFrameCallback((_) {
        showLunaLogSavedConfirmation(
          messenger: messenger,
          colors: colors,
          message: confirmationMessage,
          reduceMotion: reduceMotion,
        );
      });
    } catch (e) {
      if (mounted) {
        setState(() => _isSaving = false);
        showLunaSnackBar(
          context,
          colors: colors,
          message: 'Could not save this log: $e',
          isError: true,
        );
      }
    }
  }

  void _openDetailSheet(
    PhaseColors colors, {
    bool hideFlow = false,
    bool hideCramps = false,
  }) {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (_) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          return SingleChildScrollView(child: Container(
            padding: EdgeInsets.only(
              bottom: MediaQuery.of(ctx).viewInsets.bottom + 20,
              top: 24,
              left: 24,
              right: 24,
            ),
            decoration: BoxDecoration(
              color: Color.lerp(colors.background, colors.surface, 0.5),
              borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
              border: Border.all(
                color: colors.onSurface.withValues(alpha: 0.07),
              ),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Handle
                Center(
                  child: Container(
                    width: 36,
                    height: 4,
                    decoration: BoxDecoration(
                      color: colors.onSurface.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                const SizedBox(height: 22),

                Text(
                  'A little more?',
                  style: GoogleFonts.cormorantGaramond(
                    fontSize: 22,
                    fontWeight: FontWeight.w700,
                    color: colors.onSurface,
                  ),
                ),
                Text(
                  'Only what you want to share. Nothing is saved unless you select it.',
                  style: GoogleFonts.dmSans(
                    fontSize: 12,
                    color: colors.onSurface.withValues(alpha: 0.4),
                    height: 1.4,
                  ),
                ),
                const SizedBox(height: 22),

                // ── Independent Spotting (when routine Flow is hidden outside recorded period) ──
                if (!hideFlow) ...[
                  _SheetSectionLabel(label: 'Spotting', colors: colors),
                  const SizedBox(height: 10),
                  GestureDetector(
                    onTap: () {
                      final next = _flow == FlowLevel.spotting
                          ? null
                          : FlowLevel.spotting;
                      setSheetState(() => _flow = next);
                      setState(() => _flow = next);
                    },
                    child: AnimatedContainer(
                      duration: LunaMotion.duration(context, LunaMotion.fast),
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                      decoration: BoxDecoration(
                        color: _flow == FlowLevel.spotting
                            ? colors.primary.withValues(alpha: 0.22)
                            : colors.background.withValues(alpha: 0.6),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: _flow == FlowLevel.spotting
                              ? colors.primary
                              : colors.onSurface.withValues(alpha: 0.1),
                          width: 1.25,
                        ),
                      ),
                      child: Row(
                        children: [
                          const Text('🩸', style: TextStyle(fontSize: 13)),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  'Spotting',
                                  style: GoogleFonts.dmSans(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600,
                                    color: _flow == FlowLevel.spotting
                                        ? colors.accent
                                        : colors.onSurface.withValues(alpha: 0.8),
                                  ),
                                ),
                                Text(
                                  'Does not start a period or count as menstrual flow',
                                  style: GoogleFonts.dmSans(
                                    fontSize: 11,
                                    color: colors.onSurface.withValues(alpha: 0.45),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (_flow == FlowLevel.spotting)
                            Icon(Icons.check_rounded, size: 16, color: colors.accent),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 20),
                ],

                // ── Sleep ─────────────────────────────────────────────
                _SheetSectionLabel(label: 'Sleep last night', colors: colors),
                const SizedBox(height: 10),
                Row(
                  children: SleepQuality.values.map((s) {
                    final sel = _sleep == s;
                    return Expanded(
                      child: GestureDetector(
                        onTap: () {
                          setSheetState(() => _sleep = sel ? null : s);
                          setState(() => _sleep = sel ? null : s);
                        },
                        child: AnimatedContainer(
                          duration: LunaMotion.duration(context, LunaMotion.fast),
                          margin: const EdgeInsets.only(right: 8),
                          padding: const EdgeInsets.symmetric(vertical: 10),
                          decoration: BoxDecoration(
                            color: sel
                                ? colors.primary.withValues(alpha: 0.22)
                                : colors.background.withValues(alpha: 0.6),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: sel
                                  ? colors.primary
                                  : colors.onSurface.withValues(alpha: 0.1),
                              width: 1.25,
                            ),
                          ),
                          child: Center(
                            child: Text(
                              s.label,
                              style: GoogleFonts.dmSans(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: sel
                                    ? colors.accent
                                    : colors.onSurface.withValues(alpha: 0.58),
                              ),
                            ),
                          ),
                        ),
                      ),
                    );
                  }).toList(),
                ),

                const SizedBox(height: 20),

                // ── Cramps (omitted when already shown on main screen) ───
                if (!hideCramps) ...[
                  _SheetSectionLabel(label: 'Cramps', colors: colors),
                  const SizedBox(height: 10),
                  Row(
                    children: CrampLevel.values.map((c) {
                      const labels = ['None', 'Mild', 'Moderate', 'Severe'];
                      final sel = _cramps == c;
                      return Expanded(
                        child: GestureDetector(
                          onTap: () {
                            setSheetState(() => _cramps = sel ? null : c);
                            setState(() => _cramps = sel ? null : c);
                          },
                          child: AnimatedContainer(
                            duration: LunaMotion.duration(context, LunaMotion.fast),
                            margin: EdgeInsets.only(right: c == CrampLevel.values.last ? 0 : 8),
                            padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
                            decoration: BoxDecoration(
                              color: sel
                                  ? const Color(0xFFD94F6E).withValues(alpha: 0.2)
                                  : colors.background.withValues(alpha: 0.6),
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: sel
                                    ? const Color(0xFFD94F6E)
                                    : colors.onSurface.withValues(alpha: 0.1),
                                width: 1.25,
                              ),
                            ),
                            child: Center(
                              child: Text(
                                labels[c.index],
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: LunaTypography.label(
                                  sel
                                      ? const Color(0xFFFF8FA3)
                                      : colors.onSurface.withValues(alpha: 0.62),
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 20),
                ],

                // ── Notes ────────────────────────────────────────────
                _SheetSectionLabel(label: 'Anything specific?', colors: colors),
                const SizedBox(height: 10),
                TextField(
                  controller: _notesController,
                  maxLines: 2,
                  style: GoogleFonts.dmSans(fontSize: 14, color: colors.onSurface),
                  decoration: InputDecoration(
                    filled: true,
                    fillColor: colors.background.withValues(alpha: 0.5),
                    border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none),
                    focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(14),
                        borderSide: BorderSide(color: colors.accent, width: 1.5)),
                    hintText: 'Notes, observations, anything...',
                    hintStyle:
                        TextStyle(color: colors.onSurface.withValues(alpha: 0.3), fontSize: 13),
                    contentPadding: const EdgeInsets.all(14),
                  ),
                ),

                const SizedBox(height: 24),

                // Done button
                GestureDetector(
                  onTap: () => Navigator.of(ctx).pop(),
                  child: Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(vertical: 15),
                    decoration: BoxDecoration(
                      gradient: LinearGradient(colors: [colors.primary, colors.secondary]),
                      borderRadius: BorderRadius.circular(18),
                      boxShadow: [
                        BoxShadow(
                          color: colors.primary.withValues(alpha: 0.3),
                          blurRadius: 16,
                          offset: const Offset(0, 6),
                        ),
                      ],
                    ),
                    child: Center(
                      child: Text(
                        'Done',
                        style: GoogleFonts.dmSans(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ));
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const Scaffold(body: Center(child: CircularProgressIndicator()));
    if (_loadFailed) {
      return Scaffold(body: Center(child: TextButton(
          onPressed: _loadDate, child: const Text('Could not load this log. Retry'))));
    }

    ref.listen<List<PeriodEntry>>(periodHistoryProvider, (_, next) {
      if (!mounted || _periodToggledLocally) return;
      final anchoredNow =
          next.any((p) => p.startDate.calendarDaysDifference(_targetDate) == 0);
      if (anchoredNow != _periodAlreadyLoggedToday) {
        setState(() {
          _periodAlreadyLoggedToday = anchoredNow;
          _periodStarted = anchoredNow;
        });
      }
    });

    final colors = ref.watch(phaseColorsProvider);
    final profile = ref.watch(profileProvider);
    final today = ref.watch(currentCalendarDateProvider);
    final periodHistory = ref.watch(periodHistoryProvider);
    final logEntries = ref.watch(logEntriesProvider);
    final isUnknown = ref.watch(isCycleLengthUnknownProvider);

    final cycleState = profile == null
        ? null
        : CycleEngine.calculateForDate(
            profile,
            _targetDate,
            asOf: today,
            periodHistory: periodHistory,
            isCycleLengthUnknown: isUnknown,
          );
    final hasCycleAnchor =
        ref.watch(hasCycleAnchorProvider) && (cycleState?.dayOfCycle ?? 0) > 0;

    LogEntry? savedDayLog;
    for (final e in logEntries) {
      if (e.date.calendarDaysDifference(_targetDate) == 0) {
        savedDayLog = e;
        break;
      }
    }

    // ── Phase & Pattern based energy suggestion (dynamic baseline) ─────────
    final phase = cycleState?.phase;
    final isPhaseCalibrating = cycleState?.isPhaseCalibrating ?? false;
    final patternProfile = ref.watch(patternProfileProvider);
    final bool isPersonalized = hasCycleAnchor &&
        !isPhaseCalibrating &&
        phase != null &&
        patternProfile.hasSufficientData &&
        patternProfile.phaseEnergyAverages.containsKey(phase);

    final int suggestedEnergy;
    if (!hasCycleAnchor || phase == null || isPhaseCalibrating) {
      suggestedEnergy = 3; // neutral middle
    } else if (isPersonalized) {
      final userAvg = patternProfile.phaseEnergyAverages[phase]!;
      suggestedEnergy = userAvg.round().clamp(1, 5);
    } else {
      switch (phase) {
        case CyclePhase.menstrual:    suggestedEnergy = 2; // typically lower
        case CyclePhase.follicular:   suggestedEnergy = 4; // rising energy
        case CyclePhase.ovulatory:    suggestedEnergy = 5; // peak
        case CyclePhase.earlyLuteal:  suggestedEnergy = 4; // steady
        case CyclePhase.lateLuteal:   suggestedEnergy = 2; // tends to dip
      }
    }

    final decision = PeriodActionDecision.evaluate(
      selectedDate: _targetDate,
      today: today,
      profile: profile,
      periodHistory: periodHistory,
      dayLog: savedDayLog,
      isCycleLengthUnknown: isUnknown,
      cycleState: cycleState,
      draftPeriodStarted: _periodStarted,
      draftFlow: _flow,
      draftCramps: _cramps,
    );

    final isToday = decision.isToday;
    final lastPeriod = decision.cycleStart;
    final isBleedWindow = decision.isOngoingBleed;
    final showFlowOnMainScreen =
        !decision.isFuture && (decision.showRoutineFlowOnMain || _explicitFlowCorrection);
    final showCrampsOnMainScreen =
        !decision.isFuture && decision.showCrampsOnMain;
    final bool playEntrance = !_hasAnimatedOnce && !LunaMotion.isReduced(context);
    if (playEntrance) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _hasAnimatedOnce = true;
      });
    }

    // Inline detail badge for summary (no duplicates with main controls)
    final List<String> detailSet = [
      if (!showFlowOnMainScreen && _flow != null)
        ['Spotting', 'Light', 'Medium', 'Heavy'][_flow!.index],
      if (_sleep != null) _sleep!.label,
      if (!showCrampsOnMainScreen && _cramps != null)
        ['No cramps', 'Mild cramps', 'Moderate cramps', 'Severe cramps'][_cramps!.index],
    ];

    final mainScaffold = Scaffold(
      backgroundColor: colors.background,
      body: Stack(
        children: [
          // Ambient glow
          Positioned(
            top: -80,
            right: -60,
            child: Container(
              width: 260,
              height: 260,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: RadialGradient(colors: [
                  colors.primary.withValues(alpha: 0.12),
                  Colors.transparent,
                ]),
              ),
            ),
          ),

          SafeArea(
            child: Column(
              children: [
                // ── Header ──────────────────────────────────────────────
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      // Phase context pill
                      Flexible(
                        child: hasCycleAnchor && cycleState != null
                            ? Container(
                                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                                decoration: BoxDecoration(
                                  color: colors.primary.withValues(alpha: 0.15),
                                  borderRadius: BorderRadius.circular(20),
                                  border: Border.all(color: colors.primary.withValues(alpha: 0.3)),
                                ),
                                child: Text(
                                  decision.isFuture
                                      ? '${DateFormat('MMM d').format(_targetDate)} · Forecast only'
                                      : _isLoggingToday
                                          ? (decision.periodDayNumber != null
                                              ? 'Period day ${decision.periodDayNumber} · Menstrual'
                                              : isPhaseCalibrating
                                                  ? 'Day ${cycleState.dayOfCycle} · Calibrating'
                                                  : 'Day ${cycleState.dayOfCycle} · ${cycleState.phaseInfo.name}')
                                          : (decision.periodDayNumber != null
                                              ? '${DateFormat('MMM d').format(_targetDate)} · Period day ${decision.periodDayNumber}'
                                              : isPhaseCalibrating
                                                  ? '${DateFormat('MMM d').format(_targetDate)} · Calibrating'
                                                  : '${DateFormat('MMM d').format(_targetDate)} · ${cycleState.phaseInfo.name}'),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: GoogleFonts.dmSans(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                    color: colors.accent,
                                  ),
                                ),
                              )
                            : Container(
                                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                                decoration: BoxDecoration(
                                  color: colors.surface.withValues(alpha: 0.5),
                                  borderRadius: BorderRadius.circular(20),
                                ),
                                child: Text(
                                  _isLoggingToday
                                      ? 'Today\'s check-in'
                                      : 'Check-in · ${DateFormat('MMMM d').format(_targetDate)}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: GoogleFonts.dmSans(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                    color: colors.onSurface.withValues(alpha: 0.5),
                                  ),
                                ),
                              ),
                      ),
                      const SizedBox(width: 8),
                      IconButton(
                        icon: Icon(Icons.close_rounded,
                            color: colors.onSurface.withValues(alpha: 0.35), size: 20),
                        onPressed: () {
                          if (context.canPop()) {
                            context.pop();
                          } else {
                            context.go('/home');
                          }
                        },
                      ),
                    ],
                  ),
                ),

                Expanded(
                  child: SingleChildScrollView(
                    padding: EdgeInsets.fromLTRB(
                      LunaTokens.pageGutter(context),
                      14,
                      LunaTokens.pageGutter(context),
                      24,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // ── Heading ────────────────────────────────────
                        Text(
                          'How are you\ntoday?',
                          style: LunaTypography.displaySerif(
                            colors.onSurface,
                            fontSize: LunaTokens.isCompactWidth(context) ? 30 : 34,
                            height: 1.08,
                          ),
                        ).lunaEntrance(context, play: playEntrance),
                        const SizedBox(height: 4),
                        SizedBox(
                          height: 24,
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: Text(
                              _moodSelected
                                  ? '${_mood.emoji}  ${_mood.label}'
                                  : 'Tap one',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: LunaTypography.label(
                                _moodSelected
                                    ? colors.accent
                                    : colors.onSurface.withValues(alpha: 0.48),
                                fontSize: 13,
                                fontWeight: FontWeight.w500,
                              ),
                            ).lunaEntrance(
                              context,
                              play: playEntrance,
                              delay: const Duration(milliseconds: 40),
                            ),
                          ),
                        ),

                        const SizedBox(height: 16),

                        // ── Mood orbs (responsive across 320-480dp) ───
                        LayoutBuilder(
                          builder: (context, constraints) {
                            final cellMax = (constraints.maxWidth - 25) / 6;
                            final baseOrb = cellMax.clamp(38.0, 48.0);
                            return Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: MoodLevel.values.map((m) {
                                final sel = _mood == m && _moodSelected;
                                return Semantics(
                                  button: true,
                                  selected: sel,
                                  label: '${m.label} mood',
                                  child: GestureDetector(
                                    onTap: () => setState(() {
                                      if (sel) {
                                        _moodSelected = false;
                                      } else {
                                        _mood = m;
                                        _moodSelected = true;
                                      }
                                    }),
                                    child: AnimatedContainer(
                                      duration: LunaMotion.duration(context, LunaMotion.fast),
                                      width: baseOrb,
                                      height: baseOrb,
                                      decoration: BoxDecoration(
                                        color: sel
                                            ? colors.primary.withValues(alpha: 0.22)
                                            : colors.surface.withValues(alpha: 0.65),
                                        shape: BoxShape.circle,
                                        border: Border.all(
                                          color: sel
                                              ? colors.primary
                                              : colors.onSurface.withValues(alpha: 0.09),
                                          width: 1.5,
                                        ),
                                        boxShadow: sel
                                            ? [
                                                BoxShadow(
                                                  color: colors.primary.withValues(alpha: 0.28),
                                                  blurRadius: 14,
                                                  spreadRadius: 1,
                                                )
                                              ]
                                            : [],
                                      ),
                                      child: Center(
                                        child: Text(
                                          m.emoji,
                                          style: TextStyle(fontSize: baseOrb * 0.48),
                                        ),
                                      ),
                                    ),
                                  ),
                                );
                              }).toList(),
                            );
                          },
                        ).lunaEntrance(
                          context,
                          play: playEntrance,
                          delay: const Duration(milliseconds: 60),
                        ),

                        const SizedBox(height: 24),

                        // ── Energy Level (Dynamic Cycle & Pattern Slider) ───
                        _EnergySection(
                          energy: _energy,
                          suggestedEnergy: suggestedEnergy,
                          isPersonalized: isPersonalized,
                          hasCycleBaseline:
                              hasCycleAnchor && !isPhaseCalibrating,
                          colors: colors,
                          onChanged: (v) => setState(() => _energy = v),
                        ),

                        // ── Contextual Period Status & Actions (Shared Decision) ───
                        if (decision.isFuture) ...[
                          const SizedBox(height: 18),
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                            decoration: BoxDecoration(
                              color: colors.surface.withValues(alpha: 0.4),
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(
                                color: colors.onSurface.withValues(alpha: 0.08),
                              ),
                            ),
                            child: Text(
                              'Future date · predictions only. Observed bleeding cannot be logged ahead of time.',
                              style: LunaTypography.body(
                                colors.onSurface.withValues(alpha: 0.65),
                                fontSize: 12.5,
                              ),
                            ),
                          ),
                        ] else if (decision.isConfirmedStart) ...[
                          const SizedBox(height: 18),
                          _buildConfirmedStartCard(decision, colors),
                        ] else if (decision.isOngoingBleed && !decision.isRecordedEndDate) ...[
                          const SizedBox(height: 18),
                          _buildOngoingBleedCard(decision, colors),
                        ] else if (decision.isRecordedEndDate || decision.isRecentlyEnded) ...[
                          const SizedBox(height: 18),
                          _buildEndedStatusCard(decision, colors),
                        ] else if (decision.showStartInMainBody) ...[
                          const SizedBox(height: 18),
                          _buildStartToggleCard(
                            decision: decision,
                            colors: colors,
                            prominent: decision.startPromptPlacement ==
                                StartPromptPlacement.prominent,
                          ).lunaEntrance(
                            context,
                            play: playEntrance,
                            delay: const Duration(milliseconds: 70),
                          ),
                        ],

                        // ── Adaptive Period Flow (Only when in active bleed or active flow) ─
                        if (showFlowOnMainScreen) ...[
                          const SizedBox(height: 20),
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              SizedBox(
                                height: 20,
                                child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.center,
                                  children: [
                                    Expanded(
                                      child: Text(
                                        (isBleedWindow || _periodStarted)
                                            ? 'PERIOD FLOW · DAY ${(isBleedWindow && lastPeriod != null) ? (_targetDate.calendarDaysDifference(lastPeriod) + 1) : 1}'
                                            : 'FLOW INTENSITY',
                                        overflow: TextOverflow.ellipsis,
                                        style: LunaTypography.eyebrow(
                                          colors.onSurface.withValues(alpha: 0.45),
                                          fontSize: 10.5,
                                          letterSpacing: 1.0,
                                        ),
                                      ),
                                    ),
                                    IgnorePointer(
                                      ignoring: _flow == null,
                                      child: Opacity(
                                        opacity: _flow != null ? 1 : 0,
                                        child: GestureDetector(
                                          onTap: () => setState(() => _flow = null),
                                          child: Padding(
                                            padding: const EdgeInsets.only(left: 8),
                                            child: Text(
                                              'Clear',
                                              style: LunaTypography.label(
                                                colors.onSurface.withValues(alpha: 0.5),
                                                fontSize: 11,
                                                fontWeight: FontWeight.w500,
                                              ).copyWith(decoration: TextDecoration.underline),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 10),
                              Row(
                                children: FlowLevel.values.map((f) {
                                  final labels = ['Spotting', 'Light', 'Medium', 'Heavy'];
                                  final sel = _flow == f;
                                  return Expanded(
                                    child: Semantics(
                                      button: true,
                                      selected: sel,
                                      label: labels[f.index],
                                      child: GestureDetector(
                                        onTap: () => setState(() => _flow = sel ? null : f),
                                        child: AnimatedContainer(
                                          duration: const Duration(milliseconds: 180),
                                          margin: const EdgeInsets.symmetric(horizontal: 3),
                                          padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 4),
                                          decoration: BoxDecoration(
                                            color: sel
                                                ? const Color(0xFFD94F6E).withValues(alpha: 0.18)
                                                : colors.surface.withValues(alpha: 0.45),
                                            borderRadius: BorderRadius.circular(12),
                                            border: Border.all(
                                              color: sel
                                                  ? const Color(0xFFD94F6E)
                                                  : colors.onSurface.withValues(alpha: 0.08),
                                              width: 1.3,
                                            ),
                                          ),
                                          child: Center(
                                            child: FittedBox(
                                              fit: BoxFit.scaleDown,
                                              child: Text(
                                                labels[f.index],
                                                maxLines: 1,
                                                style: LunaTypography.label(
                                                  sel
                                                      ? const Color(0xFFFF8FA3)
                                                      : colors.onSurface.withValues(alpha: 0.68),
                                                  fontSize: 11.5,
                                                  fontWeight: FontWeight.w600,
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  );
                                }).toList(),
                              ),
                            ],
                          ).lunaEntrance(
                            context,
                            play: playEntrance,
                            delay: const Duration(milliseconds: 80),
                          ),
                        ],

                        if (showCrampsOnMainScreen) ...[
                          const SizedBox(height: 18),
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              SizedBox(
                                height: 20,
                                child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.center,
                                  children: [
                                    Expanded(
                                      child: Text(
                                        'CRAMPS',
                                        style: LunaTypography.eyebrow(
                                          colors.onSurface.withValues(alpha: 0.45),
                                          fontSize: 10.5,
                                          letterSpacing: 1.0,
                                        ),
                                      ),
                                    ),
                                    IgnorePointer(
                                      ignoring: _cramps == null,
                                      child: Opacity(
                                        opacity: _cramps != null ? 1 : 0,
                                        child: GestureDetector(
                                          onTap: () => setState(() => _cramps = null),
                                          child: Padding(
                                            padding: const EdgeInsets.only(left: 8),
                                            child: Text(
                                              'Clear',
                                              style: LunaTypography.label(
                                                colors.onSurface.withValues(alpha: 0.5),
                                                fontSize: 11,
                                                fontWeight: FontWeight.w500,
                                              ).copyWith(decoration: TextDecoration.underline),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 10),
                              Row(
                                children: CrampLevel.values.map((c) {
                                  const labels = ['None', 'Mild', 'Moderate', 'Severe'];
                                  final sel = _cramps == c;
                                  return Expanded(
                                    child: Semantics(
                                      button: true,
                                      selected: sel,
                                      label: labels[c.index],
                                      child: GestureDetector(
                                        onTap: () => setState(() => _cramps = sel ? null : c),
                                        child: AnimatedContainer(
                                          duration: const Duration(milliseconds: 180),
                                          margin: const EdgeInsets.symmetric(horizontal: 3),
                                          padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 4),
                                          decoration: BoxDecoration(
                                            color: sel
                                                ? const Color(0xFFD94F6E).withValues(alpha: 0.18)
                                                : colors.surface.withValues(alpha: 0.45),
                                            borderRadius: BorderRadius.circular(12),
                                            border: Border.all(
                                              color: sel
                                                  ? const Color(0xFFD94F6E)
                                                  : colors.onSurface.withValues(alpha: 0.08),
                                              width: 1.3,
                                            ),
                                          ),
                                          child: Center(
                                            child: FittedBox(
                                              fit: BoxFit.scaleDown,
                                              child: Text(
                                                labels[c.index],
                                                maxLines: 1,
                                                style: LunaTypography.label(
                                                  sel
                                                      ? const Color(0xFFFF8FA3)
                                                      : colors.onSurface.withValues(alpha: 0.68),
                                                  fontSize: 11.5,
                                                  fontWeight: FontWeight.w600,
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  );
                                }).toList(),
                              ),
                            ],
                          ).lunaEntrance(
                            context,
                            play: playEntrance,
                            delay: const Duration(milliseconds: 90),
                          ),
                        ],

                        const SizedBox(height: 24),

                        // ── Symptoms ──────────────────────────────────
                        Builder(builder: (_) {
                          final patternProfile = ref.watch(patternProfileProvider);
                          final currentPhase = cycleState?.phase;

                          // Adaptive symptom suggestion set
                          final suggestedLabels = <String>{};
                          if (hasCycleAnchor && currentPhase != null && !isPhaseCalibrating) {
                            switch (currentPhase) {
                              case CyclePhase.menstrual:
                                suggestedLabels.addAll(['Tired', 'Bloating', 'Headache', 'Sad', 'Tender']);
                                break;
                              case CyclePhase.follicular:
                                suggestedLabels.addAll(['Feeling good', 'Brain fog']);
                                break;
                              case CyclePhase.ovulatory:
                                suggestedLabels.addAll(['Feeling good', 'Tender', 'Hot flashes', 'Cravings']);
                                break;
                              case CyclePhase.earlyLuteal:
                                suggestedLabels.addAll(['Bloating', 'Cravings', 'Tired', 'Tender']);
                                break;
                              case CyclePhase.lateLuteal:
                                suggestedLabels.addAll(['Irritable', 'Bloating', 'Cravings', 'Anxious', 'Tired', 'Headache']);
                                break;
                            }
                            // Boost symptoms identified in personal patterns for this phase
                            final phaseSymptoms = patternProfile.dominantPhaseSymptoms[currentPhase];
                            if (phaseSymptoms != null && phaseSymptoms.isNotEmpty) {
                              for (final s in phaseSymptoms) {
                                suggestedLabels.add(s.split(' ').last);
                              }
                            }
                          }

                          // Stable session-locked symptom order: never re-sort on tap so tiles and neighbors stay stationary
                          final orderedSymptoms = _sessionSymptomOrder ?? _quickSymptoms;

                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Flexible(
                                    child: Text(
                                      'WHAT\'S GOING ON',
                                      overflow: TextOverflow.ellipsis,
                                      style: GoogleFonts.dmSans(
                                        fontSize: 10,
                                        fontWeight: FontWeight.w700,
                                        color: colors.onSurface.withValues(alpha: 0.35),
                                        letterSpacing: 1.2,
                                      ),
                                    ),
                                  ),
                                  if (hasCycleAnchor && suggestedLabels.isNotEmpty) ...[
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        '· Adaptive to your rhythm',
                                        overflow: TextOverflow.ellipsis,
                                        style: GoogleFonts.dmSans(
                                          fontSize: 10,
                                          fontWeight: FontWeight.w500,
                                          color: colors.accent.withValues(alpha: 0.7),
                                        ),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                              const SizedBox(height: 12),
                              Wrap(
                                spacing: 8,
                                runSpacing: 8,
                                children: orderedSymptoms.map((s) {
                                  final key = LogEntry.canonicalizeSymptom(s['l']!);
                                  final sel = _symptoms.contains(key);
                                  final isSuggested = hasCycleAnchor && suggestedLabels.contains(s['l']);

                                  return Semantics(
                                    button: true,
                                    selected: sel,
                                    label: s['l']!,
                                    child: GestureDetector(
                                      onTap: () => setState(() {
                                        if (sel) {
                                          _symptoms.remove(key);
                                        } else {
                                          _symptoms.add(key);
                                        }
                                      }),
                                      child: AnimatedContainer(
                                        duration: LunaMotion.duration(context, LunaMotion.fast),
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 14, vertical: 9),
                                        decoration: BoxDecoration(
                                          color: sel
                                              ? colors.primary.withValues(alpha: 0.22)
                                              : isSuggested
                                                  ? colors.primary.withValues(alpha: 0.08)
                                                  : colors.surface.withValues(alpha: 0.6),
                                          borderRadius: BorderRadius.circular(20),
                                          border: Border.all(
                                            color: sel
                                                ? colors.primary
                                                : isSuggested
                                                    ? colors.accent.withValues(alpha: 0.35)
                                                    : colors.onSurface.withValues(alpha: 0.07),
                                            width: 1.3,
                                          ),
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Text(s['e']!, style: const TextStyle(fontSize: 13)),
                                            const SizedBox(width: 5),
                                            Flexible(
                                              child: Text(
                                                s['l']!,
                                                softWrap: true,
                                                style: GoogleFonts.dmSans(
                                                  fontSize: 12,
                                                  color: sel
                                                      ? colors.accent
                                                      : isSuggested
                                                          ? colors.onSurface.withValues(alpha: 0.9)
                                                          : colors.onSurface.withValues(alpha: 0.64),
                                                  fontWeight: FontWeight.w500,
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  );
                                }).toList(),
                              ),
                            ],
                          );
                        }).lunaEntrance(
                          context,
                          play: playEntrance,
                          delay: const Duration(milliseconds: 110),
                        ),

                        const SizedBox(height: 24),

                        // ── Detail sheet trigger ──────────────────────
                        GestureDetector(
                          onTap: () => _openDetailSheet(
                            colors,
                            hideFlow: showFlowOnMainScreen,
                            hideCramps: showCrampsOnMainScreen,
                          ),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
                            decoration: BoxDecoration(
                              color: colors.surface.withValues(alpha: 0.5),
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(
                                color: detailSet.isNotEmpty
                                    ? colors.primary.withValues(alpha: 0.35)
                                    : colors.onSurface.withValues(alpha: 0.08),
                              ),
                            ),
                            child: Row(
                              children: [
                                Icon(
                                  detailSet.isNotEmpty
                                      ? Icons.check_circle_outline_rounded
                                      : Icons.add_circle_outline_rounded,
                                  size: 16,
                                  color: detailSet.isNotEmpty
                                      ? colors.accent
                                      : colors.onSurface.withValues(alpha: 0.45),
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Text(
                                    detailSet.isNotEmpty
                                        ? detailSet.join(' · ')
                                        : (showFlowOnMainScreen && showCrampsOnMainScreen
                                            ? 'Add sleep & notes (optional)'
                                            : showFlowOnMainScreen
                                                ? 'Add sleep, cramps & notes (optional)'
                                                : showCrampsOnMainScreen
                                                    ? 'Add sleep, spotting & notes (optional)'
                                                    : 'Add sleep, spotting, cramps & notes (optional)'),
                                    style: LunaTypography.label(
                                      detailSet.isNotEmpty
                                          ? colors.accent
                                          : colors.onSurface.withValues(alpha: 0.52),
                                      fontSize: 12.5,
                                      fontWeight: detailSet.isNotEmpty
                                          ? FontWeight.w600
                                          : FontWeight.w400,
                                    ),
                                  ),
                                ),
                                Icon(
                                  Icons.chevron_right_rounded,
                                  size: 16,
                                  color: colors.onSurface.withValues(alpha: 0.35),
                                ),
                              ],
                            ),
                          ),
                        ).lunaEntrance(
                          context,
                          play: playEntrance,
                          delay: const Duration(milliseconds: 130),
                        ),
                        if (!decision.isFuture &&
                            !decision.isConfirmedStart &&
                            !decision.showStartInMainBody) ...[
                          const SizedBox(height: 16),
                          _buildPeriodDatesSection(decision, colors),
                        ],
                      ],
                    ),
                  ),
                ),
                ],
              ),
            ),
          ],
        ),
        bottomNavigationBar: Container(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              stops: const [0.0, 0.28, 1.0],
              colors: [
                colors.background.withValues(alpha: 0),
                colors.background.withValues(alpha: 0.94),
                colors.background,
              ],
            ),
          ),
          padding: EdgeInsets.fromLTRB(
            LunaTokens.pageGutter(context),
            16,
            LunaTokens.pageGutter(context),
            14,
          ),
          child: SafeArea(
            top: false,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Semantics(
                  button: true,
                  label: _isSaving
                      ? 'Saving'
                      : (_canSave
                          ? (isToday ? 'Save today' : 'Save log')
                          : 'Record your check-in'),
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: _isSaving ? null : _save,
                    child: AnimatedContainer(
                      duration: LunaMotion.duration(context, LunaMotion.fast),
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      decoration: BoxDecoration(
                        gradient: _canSave
                            ? LinearGradient(colors: [colors.primary, colors.secondary])
                            : LinearGradient(colors: [
                                colors.onSurface.withValues(alpha: 0.1),
                                colors.onSurface.withValues(alpha: 0.07),
                              ]),
                        borderRadius: BorderRadius.circular(18),
                        boxShadow: _canSave
                            ? [
                                BoxShadow(
                                  color: colors.primary.withValues(alpha: 0.32),
                                  blurRadius: 18,
                                  offset: const Offset(0, 6),
                                ),
                              ]
                            : [],
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          if (_isSaving)
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2.2,
                                    valueColor: AlwaysStoppedAnimation<Color>(Colors.white),
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Text(
                                  'Saving...',
                                  style: LunaTypography.label(
                                    Colors.white,
                                    fontSize: 15,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ],
                            )
                          else
                            Flexible(
                              child: Text(
                                _canSave
                                    ? (isToday ? 'Save today 💜' : 'Save log 💜')
                                    : 'Record your check-in 💜',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: LunaTypography.label(
                                  _canSave
                                      ? Colors.white
                                      : colors.onSurface.withValues(alpha: 0.42),
                                  fontSize: 16,
                                  fontWeight: FontWeight.w700,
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
          ),
        ),
      );

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        if (context.canPop()) {
          context.pop();
        } else {
          context.go('/home');
        }
      },
      child: mainScaffold,
    );
  }

  Future<void> _handleStartToggle(
    PeriodActionDecision decision,
    PhaseColors colors,
  ) async {
    if (_isMutatingPeriod) return;
    if (!_periodStarted && !_periodAlreadyLoggedToday) {
      final history = ref.read(periodHistoryProvider);
      final res = await resolvePeriodStartConflictDialog(
        context,
        colors: colors,
        targetDate: _targetDate,
        periodHistory: history,
        daysSinceAnchor: decision.daysSinceStart,
        allowMoveLaterStart: true,
      );
      if (!mounted) return;
      switch (res.outcome) {
        case PeriodConflictOutcome.cancelled:
          return;
        case PeriodConflictOutcome.ongoingFlow:
          setState(() {
            _explicitFlowCorrection = true;
          });
          return;
        case PeriodConflictOutcome.moveExistingStart:
          setState(() {
            _periodToggledLocally = true;
            _periodStarted = true;
            _pendingMove = res.movePeriodEntry;
            _pendingOverlap = null;
          });
          return;
        case PeriodConflictOutcome.newStartClosingPrevious:
          setState(() {
            _periodToggledLocally = true;
            _periodStarted = true;
            _pendingOverlap = res.movePeriodEntry;
            _pendingMove = null;
          });
          return;
        case PeriodConflictOutcome.newStartSeparate:
          break;
      }
    }
    setState(() {
      _periodToggledLocally = true;
      _periodStarted = !_periodStarted;
      if (!_periodStarted) {
        _pendingOverlap = null;
        _pendingMove = null;
      }
    });
  }

  Future<void> _handleEditConfirmedStart(
    PeriodActionDecision decision,
    PhaseColors colors,
  ) async {
    final entry = decision.matchingPeriod;
    if (entry == null || _isMutatingPeriod) return;
    setState(() => _isMutatingPeriod = true);
    try {
      final today = ref.read(currentCalendarDateProvider);
      final picked = await pickPeriodStartDateEdit(
        context,
        currentStart: entry.startDate,
        lastAllowedDate: today,
        colors: colors,
      );
      if (!mounted || picked == null) return;
      final norm = picked.toCalendarDate();
      if (norm == entry.startDate.toCalendarDate()) return;
      try {
        await ref
            .read(periodHistoryProvider.notifier)
            .editPeriodEntry(entry.id, norm, expected: entry);
        if (mounted) {
          setState(() {
            _periodStarted = norm == _targetDate.toCalendarDate();
            _periodToggledLocally = false;
          });
          showLunaSnackBar(
            context,
            colors: colors,
            message: 'Period start moved to ${DateFormat('MMMM d').format(norm)}',
          );
        }
      } on StateError catch (err) {
        if (mounted) {
          showLunaSnackBar(context, colors: colors, message: err.message, isError: true);
        }
      }
    } finally {
      if (mounted) setState(() => _isMutatingPeriod = false);
    }
  }

  Future<void> _handleEndPeriod(
    PeriodActionDecision decision,
    PhaseColors colors, {
    required int dayNumber,
  }) async {
    if (_isMutatingPeriod) return;
    setState(() => _isMutatingPeriod = true);
    try {
      final generation = StorageService.storageGeneration;
      final confirmed = await confirmEndPeriodDialog(
        context,
        colors: colors,
        endDate: _targetDate,
        dayNumber: dayNumber,
        isToday: decision.isToday,
      );
      if (!mounted ||
          !confirmed ||
          StorageService.storageGeneration != generation ||
          decision.matchingPeriod == null) {
        return;
      }
      await ref
          .read(periodHistoryProvider.notifier)
          .recordPeriodStop(_targetDate, expected: decision.matchingPeriod);
      if (mounted) {
        showLunaSnackBar(
          context,
          colors: colors,
          message: 'Final bleeding day (Day $dayNumber) recorded',
        );
      }
    } on StateError catch (e) {
      if (mounted) {
        showLunaSnackBar(context,
            colors: colors, message: e.message, isError: true);
      }
    } finally {
      if (mounted) setState(() => _isMutatingPeriod = false);
    }
  }

  Future<void> _handleClearPeriodEnd(
    DateTime endDate,
    PhaseColors colors,
  ) async {
    if (_isMutatingPeriod) return;
    setState(() => _isMutatingPeriod = true);
    try {
      final changed = await ref
          .read(periodHistoryProvider.notifier)
          .chooseEnd(context, endDate, colors);
      if (!changed) return;
      if (mounted) {
        showLunaSnackBar(
          context,
          colors: colors,
          message: 'Period dates updated',
        );
      }
    } on StateError catch (e) {
      if (mounted) {
        showLunaSnackBar(context,
            colors: colors, message: e.message, isError: true);
      }
    } finally {
      if (mounted) setState(() => _isMutatingPeriod = false);
    }
  }

  Widget _buildConfirmedStartCard(
    PeriodActionDecision decision,
    PhaseColors colors,
  ) {
    final willRemove = _periodAlreadyLoggedToday && !_periodStarted;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: willRemove
            ? colors.surface.withValues(alpha: 0.45)
            : const Color(0xFFD94F6E).withValues(alpha: 0.13),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: willRemove
              ? colors.onSurface.withValues(alpha: 0.14)
              : const Color(0xFFD94F6E).withValues(alpha: 0.42),
          width: 1.2,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Text('🩸', style: TextStyle(fontSize: 15)),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      decision.statusHeadline,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: LunaTypography.label(
                        willRemove
                            ? colors.onSurface.withValues(alpha: 0.72)
                            : const Color(0xFFFF8FA3),
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text(
                      willRemove
                          ? 'Will remove start when you save'
                          : (decision.statusDetail ?? 'Period day 1'),
                      style: LunaTypography.label(
                        colors.onSurface.withValues(alpha: 0.6),
                        fontSize: 11.5,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              _LogActionPill(
                label: 'Edit',
                colors: colors,
                onTap: () => _handleEditConfirmedStart(decision, colors),
              ),
              _LogActionPill(
                label: willRemove ? 'Keep' : 'Undo',
                colors: colors,
                highlighted: !willRemove,
                onTap: () {
                  setState(() {
                    _periodToggledLocally = true;
                    _periodStarted = !_periodStarted;
                    if (!_periodStarted) {
                      _pendingOverlap = null;
                      _pendingMove = null;
                    }
                  });
                },
              ),
              if (!willRemove && decision.isOneDayPeriod)
                _LogActionPill(
                  label: 'Change end',
                  colors: colors,
                  onTap: () => _handleClearPeriodEnd(_targetDate, colors),
                )
              else if (!willRemove && decision.endActionLabel != null)
                _LogActionPill(
                  label: decision.endActionLabel!,
                  colors: colors,
                  onTap: () => _handleEndPeriod(
                    decision,
                    colors,
                    dayNumber: 1,
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildOngoingBleedCard(
    PeriodActionDecision decision,
    PhaseColors colors,
  ) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: const Color(0xFFD94F6E).withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: const Color(0xFFD94F6E).withValues(alpha: 0.28),
          width: 1.2,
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
                const Text('🩸', style: TextStyle(fontSize: 15)),
                const SizedBox(width: 10),
                Flexible(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        decision.statusHeadline,
                        style: LunaTypography.label(
                          const Color(0xFFFF8FA3),
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      if (decision.statusDetail != null)
                        Text(
                          decision.statusDetail!,
                          style: LunaTypography.label(
                            colors.onSurface.withValues(alpha: 0.58),
                            fontSize: 11.5,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
            if (decision.endActionLabel != null)
              _LogActionPill(
                label: decision.endActionLabel!,
                colors: colors,
                onTap: () => _handleEndPeriod(
                  decision,
                  colors,
                  dayNumber: decision.periodDayNumber ?? 1,
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildEndedStatusCard(
    PeriodActionDecision decision,
    PhaseColors colors,
  ) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: const Color(0xFF4CAF87).withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: const Color(0xFF4CAF87).withValues(alpha: 0.3),
          width: 1.2,
        ),
      ),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.check_circle_outline_rounded,
                size: 16,
                color: Color(0xFF4CAF87),
              ),
              const SizedBox(width: 9),
              Flexible(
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
                          fontSize: 11.5,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              if (decision.recordedEndDate != null)
                _LogActionPill(
                  label: 'Change',
                  colors: colors,
                  onTap: () => _handleClearPeriodEnd(
                    decision.recordedEndDate!,
                    colors,
                  ),
                ),
              if (decision.isRecentlyEnded && !_explicitFlowCorrection)
                _LogActionPill(
                  label: decision.isToday ? 'Still bleeding' : 'Extend',
                  colors: colors,
                  onTap: () {
                    setState(() {
                      _explicitFlowCorrection = true;
                    });
                  },
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildStartToggleCard({
    required PeriodActionDecision decision,
    required PhaseColors colors,
    required bool prominent,
    String? overrideUncheckedLabel,
  }) {
    final activeBorder = prominent
        ? const Color(0xFFD94F6E).withValues(alpha: 0.38)
        : colors.onSurface.withValues(alpha: 0.11);
    final activeBg = _periodStarted
        ? const Color(0xFFD94F6E).withValues(alpha: 0.14)
        : (prominent
            ? const Color(0xFFD94F6E).withValues(alpha: 0.08)
            : colors.surface.withValues(alpha: 0.42));
    return GestureDetector(
      onTap: () => _handleStartToggle(decision, colors),
      behavior: HitTestBehavior.opaque,
      child: AnimatedContainer(
        duration: LunaMotion.duration(context, LunaMotion.fast),
        curve: LunaMotion.easeOut,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: BoxDecoration(
          color: activeBg,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: _periodStarted
                ? const Color(0xFFD94F6E).withValues(alpha: 0.48)
                : activeBorder,
            width: 1.2,
          ),
        ),
        child: Row(
          children: [
            const Text('🩸', style: TextStyle(fontSize: 15)),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                _periodStarted
                    ? (decision.isToday
                        ? 'Period started today'
                        : 'Period started on this day')
                    : (overrideUncheckedLabel ?? decision.startActionLabel),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: LunaTypography.label(
                  _periodStarted
                      ? const Color(0xFFFF8FA3)
                      : colors.onSurface.withValues(alpha: 0.86),
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            const SizedBox(width: 8),
            AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              width: 20,
              height: 20,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: _periodStarted
                    ? const Color(0xFFD94F6E)
                    : Colors.transparent,
                border: Border.all(
                  color: _periodStarted
                      ? const Color(0xFFD94F6E)
                      : colors.onSurface.withValues(alpha: 0.25),
                  width: 1.5,
                ),
              ),
              child: _periodStarted
                  ? const Icon(Icons.check, size: 13, color: Colors.white)
                  : null,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPeriodDatesSection(
    PeriodActionDecision decision,
    PhaseColors colors,
  ) {
    final canOfferExplicitFlowCorrection = !decision.showRoutineFlowOnMain &&
        !_explicitFlowCorrection &&
        decision.matchingPeriod != null &&
        decision.daysSinceStart != null &&
        decision.daysSinceStart! >= 0 &&
        decision.daysSinceStart! < 14;

    return Container(
      decoration: BoxDecoration(
        color: colors.surface.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: colors.onSurface.withValues(alpha: 0.08)),
      ),
      child: Column(
        children: [
          GestureDetector(
            onTap: () =>
                setState(() => _periodDatesExpanded = !_periodDatesExpanded),
            behavior: HitTestBehavior.opaque,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              child: Row(
                children: [
                  Icon(
                    Icons.calendar_today_rounded,
                    size: 15,
                    color: colors.onSurface.withValues(alpha: 0.52),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Period dates',
                      style: LunaTypography.label(
                        colors.onSurface.withValues(alpha: 0.8),
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (_periodStarted && !_periodDatesExpanded)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: Text(
                        'Start selected',
                        style: LunaTypography.label(
                          const Color(0xFFFF8FA3),
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  Icon(
                    _periodDatesExpanded
                        ? Icons.expand_less_rounded
                        : Icons.expand_more_rounded,
                    size: 18,
                    color: colors.onSurface.withValues(alpha: 0.45),
                  ),
                ],
              ),
            ),
          ),
          if (_periodDatesExpanded)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _buildStartToggleCard(
                    decision: decision,
                    colors: colors,
                    prominent: false,
                    overrideUncheckedLabel: 'Record period start',
                  ),
                  if (canOfferExplicitFlowCorrection) ...[
                    const SizedBox(height: 8),
                    GestureDetector(
                      onTap: () =>
                          setState(() => _explicitFlowCorrection = true),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 4, vertical: 4),
                        child: Text(
                          'Correct or log bleeding flow for this day',
                          style: LunaTypography.label(
                            colors.accent.withValues(alpha: 0.82),
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _LogActionPill extends StatelessWidget {
  final String label;
  final PhaseColors colors;
  final VoidCallback onTap;
  final bool highlighted;

  const _LogActionPill({
    required this.label,
    required this.colors,
    required this.onTap,
    this.highlighted = false,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: highlighted
              ? const Color(0xFFD94F6E).withValues(alpha: 0.2)
              : colors.surface.withValues(alpha: 0.6),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: highlighted
                ? const Color(0xFFD94F6E).withValues(alpha: 0.45)
                : colors.onSurface.withValues(alpha: 0.14),
          ),
        ),
        child: Text(
          label,
          style: LunaTypography.label(
            highlighted
                ? const Color(0xFFFF8FA3)
                : colors.onSurface.withValues(alpha: 0.8),
            fontSize: 11,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }
}

class _SheetSectionLabel extends StatelessWidget {
  final String label;
  final PhaseColors colors;
  const _SheetSectionLabel({required this.label, required this.colors});

  @override
  Widget build(BuildContext context) {
    return Text(
      label.toUpperCase(),
      style: GoogleFonts.dmSans(
        fontSize: 10,
        fontWeight: FontWeight.w700,
        color: colors.onSurface.withValues(alpha: 0.4),
        letterSpacing: 1.1,
      ),
    );
  }
}

/// Clean, minimal energy slider with cycle-intelligent dynamic baseline.
/// Pinned zero-drift readout, continuous non-jumping interpolation, sharp architectural thumb.
class _EnergySection extends StatelessWidget {
  final int? energy;
  final int suggestedEnergy;
  final bool isPersonalized;
  final bool hasCycleBaseline;
  final PhaseColors colors;
  final ValueChanged<int?> onChanged;

  const _EnergySection({
    required this.energy,
    required this.suggestedEnergy,
    this.isPersonalized = false,
    this.hasCycleBaseline = true,
    required this.colors,
    required this.onChanged,
  });

  static const List<String> _words = [
    'Drained',
    'Low',
    'Steady',
    'High',
    'Peak',
  ];

  static const List<String> _subs = [
    'Running on empty · gentle rest',
    'Low reserves · moving slowly',
    'Steady · balanced & present',
    'Good momentum · energized',
    'Radiant · peak physical vitality',
  ];

  @override
  Widget build(BuildContext context) {
    final hasValue = energy != null;
    final currentVal = (energy ?? suggestedEnergy).clamp(1, 5).toDouble();

    return TweenAnimationBuilder<double>(
      tween: Tween<double>(end: hasValue ? 1.0 : 0.0),
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
      builder: (context, activeProgress, child) {
        final activeTrackColor = Color.lerp(
          colors.primary.withValues(alpha: 0.18),
          colors.primary.withValues(alpha: 0.45),
          activeProgress,
        )!;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Top row: Section title & pinned status readout (zero horizontal drift)
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Text(
                  'ENERGY',
                  style: GoogleFonts.dmSans(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 1.1,
                    color: colors.onSurface.withValues(alpha: 0.35),
                  ),
                ),
                const SizedBox(width: 8),
                // Pinned right-aligned container with zero lateral drift or floating
                Expanded(
                  child: SizedBox(
                    height: 24,
                    child: Stack(
                      alignment: Alignment.centerRight,
                      children: [
                        // Predicted / Baseline readout
                        AnimatedOpacity(
                          opacity: hasValue ? 0.0 : 1.0,
                          duration: const Duration(milliseconds: 180),
                          curve: Curves.easeOut,
                          child: IgnorePointer(
                            ignoring: hasValue,
                            child: GestureDetector(
                              onTap: () => onChanged(suggestedEnergy),
                              behavior: HitTestBehavior.opaque,
                              child: Padding(
                                padding: const EdgeInsets.symmetric(vertical: 2),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    if (isPersonalized || hasCycleBaseline) ...[
                                      Container(
                                        width: 5,
                                        height: 5,
                                        decoration: BoxDecoration(
                                          shape: BoxShape.circle,
                                          color: colors.accent.withValues(alpha: 0.70),
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                    ],
                                    Flexible(
                                      child: Text(
                                        isPersonalized
                                            ? 'Your usual · ${_words[suggestedEnergy - 1]}'
                                            : (hasCycleBaseline
                                                ? 'Predicted · ${_words[suggestedEnergy - 1]}'
                                                : 'Tap slider to log'),
                                        overflow: TextOverflow.ellipsis,
                                        style: GoogleFonts.dmSans(
                                          fontSize: 13,
                                          fontWeight: FontWeight.w500,
                                          color: (isPersonalized || hasCycleBaseline)
                                              ? colors.accent.withValues(alpha: 0.72)
                                              : colors.onSurface.withValues(alpha: 0.45),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),

                        // Confirmed user readout (pinned to exact same right margin)
                        AnimatedOpacity(
                          opacity: hasValue ? 1.0 : 0.0,
                          duration: const Duration(milliseconds: 180),
                          curve: Curves.easeOut,
                          child: IgnorePointer(
                            ignoring: !hasValue,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Flexible(
                                  child: Text(
                                    _words[(energy ?? suggestedEnergy).clamp(1, 5) - 1],
                                    overflow: TextOverflow.ellipsis,
                                    style: GoogleFonts.dmSans(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w600,
                                      color: colors.accent,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 6),
                                GestureDetector(
                                  onTap: () => onChanged(null),
                                  behavior: HitTestBehavior.opaque,
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                                    child: Icon(
                                      Icons.close_rounded,
                                      size: 13,
                                      color: colors.onSurface.withValues(alpha: 0.35),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),

            const SizedBox(height: 14),

            // Clean, non-jumping slider with sharp, architectural glowing thumb
            GestureDetector(
              behavior: HitTestBehavior.translucent,
              onTap: () {
                if (!hasValue) {
                  onChanged(suggestedEnergy);
                }
              },
              child: SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  trackHeight: 6,
                  activeTrackColor: activeTrackColor,
                  inactiveTrackColor: colors.onSurface.withValues(alpha: 0.06),
                  thumbShape: _LunaSliderThumbShape(
                    radius: 10.0 + 1.5 * activeProgress,
                    activeProgress: activeProgress,
                    primaryColor: colors.primary,
                    accentColor: colors.accent,
                    surfaceColor: colors.surface,
                    onSurfaceColor: colors.onSurface,
                  ),
                  tickMarkShape: SliderTickMarkShape.noTickMark,
                  overlayShape: SliderComponentShape.noOverlay,
                  trackShape: const RoundedRectSliderTrackShape(),
                ),
                child: Slider(
                  value: currentVal,
                  min: 1,
                  max: 5,
                  divisions: 4,
                  onChanged: (v) => onChanged(v.round()),
                ),
              ),
            ),

            const SizedBox(height: 6),

            // Bottom anchor hints & subtle feedback
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Row(
                children: [
                  Text(
                    'Drained',
                    style: GoogleFonts.dmSans(
                      fontSize: 10,
                      color: colors.onSurface.withValues(
                        alpha: (hasValue && energy == 1) ? 0.65 : 0.22,
                      ),
                      fontWeight: (hasValue && energy == 1) ? FontWeight.w600 : FontWeight.w400,
                    ),
                  ),
                  Expanded(
                    child: Text(
                      hasValue
                          ? _subs[(energy ?? suggestedEnergy).clamp(1, 5) - 1]
                          : (isPersonalized
                              ? 'Matches your cycle pattern'
                              : 'Slide or tap to record rhythm'),
                      textAlign: TextAlign.center,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.dmSans(
                        fontSize: 11,
                        color: colors.onSurface.withValues(
                          alpha: hasValue ? 0.45 : 0.25,
                        ),
                        fontStyle: hasValue ? FontStyle.normal : FontStyle.italic,
                      ),
                    ),
                  ),
                  Text(
                    'Peak',
                    style: GoogleFonts.dmSans(
                      fontSize: 10,
                      color: colors.onSurface.withValues(
                        alpha: (hasValue && energy == 5) ? 0.65 : 0.22,
                      ),
                      fontWeight: (hasValue && energy == 5) ? FontWeight.w600 : FontWeight.w400,
                    ),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    ).lunaEntrance(
      context,
      play: !LunaMotion.isReduced(context),
    );
  }
}

/// Custom slider thumb that preserves sharp, elegant architectural character in both states.
/// Deep obsidian body, crisp precision rim, and blooming celestial jewel pip.
class _LunaSliderThumbShape extends SliderComponentShape {
  final double radius;
  final double activeProgress; // 0.0 (unconfirmed baseline) to 1.0 (confirmed)
  final Color primaryColor;
  final Color accentColor;
  final Color surfaceColor;
  final Color onSurfaceColor;

  const _LunaSliderThumbShape({
    required this.radius,
    required this.activeProgress,
    required this.primaryColor,
    required this.accentColor,
    required this.surfaceColor,
    required this.onSurfaceColor,
  });

  @override
  Size getPreferredSize(bool isEnabled, bool isDiscrete) => Size.fromRadius(radius + 3);

  @override
  void paint(
    PaintingContext context,
    Offset center, {
    required Animation<double> activationAnimation,
    required Animation<double> enableAnimation,
    required bool isDiscrete,
    required TextPainter labelPainter,
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required TextDirection textDirection,
    required double value,
    required double textScaleFactor,
    required Size sizeWithOverflow,
  }) {
    final canvas = context.canvas;

    // 1. Crisp, subtle drop shadow (no loud blurry halo)
    final shadowPaint = Paint()
      ..color = Colors.black.withValues(alpha: 0.38)
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4);
    canvas.drawCircle(center.translate(0, 1.5), radius, shadowPaint);

    // 2. Base body: stays dark, grounded, and sophisticated in both states
    final bodyColor = Color.lerp(
      surfaceColor,
      Color.lerp(surfaceColor, primaryColor, 0.22)!,
      activeProgress,
    )!;
    final bodyPaint = Paint()
      ..color = bodyColor
      ..style = PaintingStyle.fill;
    canvas.drawCircle(center, radius, bodyPaint);

    // 3. Crisp outer precision rim (1.5px) in accent color
    final ringColor = Color.lerp(
      accentColor.withValues(alpha: 0.55),
      accentColor.withValues(alpha: 0.92),
      activeProgress,
    )!;
    final ringPaint = Paint()
      ..color = ringColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    canvas.drawCircle(center, radius, ringPaint);

    // 4. Center jewel pip: blooms confidently from delicate dot to rich jewel core
    final pipRadius = radius * (0.30 + 0.16 * activeProgress);
    final pipColor = Color.lerp(
      accentColor.withValues(alpha: 0.85),
      accentColor,
      activeProgress,
    )!;
    final pipPaint = Paint()
      ..color = pipColor
      ..style = PaintingStyle.fill;
    canvas.drawCircle(center, pipRadius, pipPaint);

    // 5. Subtle specular highlight on the jewel when active for sharp character
    if (activeProgress > 0.25) {
      final specAlpha = 0.52 * activeProgress;
      final specPaint = Paint()
        ..color = Colors.white.withValues(alpha: specAlpha)
        ..style = PaintingStyle.fill;
      canvas.drawCircle(
        center.translate(-pipRadius * 0.25, -pipRadius * 0.25),
        pipRadius * 0.32,
        specPaint,
      );
    }
  }
}
