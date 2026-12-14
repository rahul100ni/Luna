import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/constants/phase_constants.dart';
import '../../../core/models/log_entry.dart';
import '../../../core/models/luna_memory_entry.dart';
import '../../../core/models/period_entry.dart';
import '../../../core/providers/cycle_provider.dart';
import '../../../core/services/cycle_engine.dart';
import '../../../core/services/deepseek_service.dart';
import '../../../core/services/storage_service.dart';
import '../../../core/theme/luna_tokens.dart';

class DailyPrescriptionCard extends ConsumerStatefulWidget {
  final PhaseColors colors;

  const DailyPrescriptionCard({super.key, required this.colors});

  @override
  ConsumerState<DailyPrescriptionCard> createState() =>
      _DailyPrescriptionCardState();
}

class _DailyPrescriptionCardState extends ConsumerState<DailyPrescriptionCard>
    with SingleTickerProviderStateMixin {
  DailyPrescription? _prescription;
  bool _isFetching = false;
  bool _expanded = false;
  String? _loadedKey;
  List<LunaMemoryEntry> _memories = const [];
  late AnimationController _spinController;

  @override
  void initState() {
    super.initState();
    _spinController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
    );
    StorageService.dispatchContextVersion.addListener(_onDispatchContextChanged);
    _loadInitial();
  }

  @override
  void dispose() {
    StorageService.dispatchContextVersion.removeListener(_onDispatchContextChanged);
    _spinController.dispose();
    super.dispose();
  }

  void _onDispatchContextChanged() {
    if (mounted) _loadInitial();
  }

  String _recentTrajectoryDigest(
    List<LogEntry> allLogs,
    List<PeriodEntry> periods,
    DateTime? lastPeriod,
    bool hasAnchor,
  ) {
    final now = CycleEngine.currentNow().toCalendarDate();
    final recentParts = <String>[];
    for (int i = 1; i <= 3; i++) {
      final d = now.addCalendarDays(-i);
      final match = allLogs.where(
        (l) => l.date.year == d.year && l.date.month == d.month && l.date.day == d.day,
      );
      if (match.isNotEmpty) {
        final e = match.first;
        final bits = <String>[];
        if (e.mood != null) bits.add(e.mood!.name);
        if (e.sleepQuality == SleepQuality.poor) {
          bits.add('poorSleep');
        }
        if (e.cramps != null && e.cramps != CrampLevel.none) bits.add('${e.cramps!.name}Cramps');
        if (e.flow != null) bits.add('${e.flow!.name}Flow');
        if (bits.isNotEmpty) recentParts.add('d-$i:${bits.join('+')}');
      }
    }
    if (hasAnchor && lastPeriod != null) {
      final matching = periods.where(
        (p) =>
            p.startDate.year == lastPeriod.year &&
            p.startDate.month == lastPeriod.month &&
            p.startDate.day == lastPeriod.day,
      );
      if (matching.isNotEmpty && matching.first.endDate != null) {
        recentParts.add('ended:${matching.first.bleedDurationDays}d');
      }
    }
    return recentParts.join(';');
  }

  void _loadInitial() {
    final memories = StorageService.cachedMemoriesSync;
    _memories = memories;

    final profile = ref.read(profileProvider);
    final cycleState = ref.read(cycleStateProvider);
    final hasCycleAnchor = ref.read(hasCycleAnchorProvider);
    final phase = ref.read(currentPhaseProvider);
    final gapAnalysis = ref.read(cycleGapAnalysisProvider);
    final todayLog = ref.read(todayLogProvider);
    final allLogs = ref.read(logEntriesProvider);
    final periods = ref.read(periodHistoryProvider);
    final diet = StorageService.dietPreference;
    final isCalibrating = cycleState?.isPhaseCalibrating ?? false;
    final hasAnchor = hasCycleAnchor &&
        (cycleState?.isAnchored ?? false) &&
        (cycleState?.dayOfCycle ?? 0) > 0;
    final effectiveHasPhaseAnchor = hasAnchor && !isCalibrating;
    final day = cycleState?.dayOfCycle ?? 0;
    final trajectory = _recentTrajectoryDigest(
      allLogs,
      periods,
      profile?.lastPeriodStart,
      hasAnchor,
    );

    final key = DeepSeekService.dailyPrescriptionCacheKey(
      hasEffectivePhaseAnchor: effectiveHasPhaseAnchor,
      cycleLength: profile?.averageCycleLength ?? 28,
      dayOfCycle: isCalibrating ? -day : day,
      phase: phase,
      gapAnalysis: gapAnalysis,
      mood: todayLog?.mood,
      energyLevel: todayLog?.energyLevel,
      sleepQuality: todayLog?.sleepQuality,
      cramps: todayLog?.cramps,
      flow: todayLog?.flow,
      symptoms: todayLog?.symptoms,
      notes: todayLog?.notes,
      dietPreference: diet,
      memories: memories,
      trajectoryDigest: trajectory,
    );
    _loadedKey = key;

    final cached = StorageService.getCachedDailyPrescription(key);
    if (cached != null) {
      try {
        final map = jsonDecode(cached) as Map<String, dynamic>;
        final decoded = DailyPrescription.fromMap(map);
        if (!decoded.isFallback) {
          final aligned = DailyPrescription(
            headline: DeepSeekService.alignResponseCycleReferences(
              decoded.headline,
              hasCycleAnchor: hasAnchor,
              dayOfCycle: day,
              phase: phase,
              isCalibrating: isCalibrating,
            ),
            biologicalBrief: DeepSeekService.alignResponseCycleReferences(
              decoded.biologicalBrief,
              hasCycleAnchor: hasAnchor,
              dayOfCycle: day,
              phase: phase,
              isCalibrating: isCalibrating,
            ),
            focusAndPacing: decoded.focusAndPacing,
            movementCue: decoded.movementCue,
            somaticReset: decoded.somaticReset,
            cues: decoded.cues,
            isFallback: false,
          );
          setState(() {
            _prescription = aligned;
            _expanded = false;
          });
          return;
        }
      } catch (_) {}
    }

    setState(() {
      _prescription = DailyPrescription.smartFallback(
        hasCycleAnchor: hasAnchor,
        phase: phase,
        dayOfCycle: day,
        mood: todayLog?.mood,
        energyLevel: todayLog?.energyLevel,
        sleepQuality: todayLog?.sleepQuality,
        cramps: todayLog?.cramps,
        flow: todayLog?.flow,
        symptoms: todayLog?.symptoms,
        dietPreference: diet,
        memories: memories,
        isCalibrating: isCalibrating,
      );
      _expanded = false;
    });

    _fetchPrescription(background: true);
  }

  Future<void> _fetchPrescription({
    bool background = false,
    bool forceRefresh = false,
  }) async {
    if (_isFetching) return;

    final profile = ref.read(profileProvider);
    final cycleState = ref.read(cycleStateProvider);
    final hasCycleAnchor = ref.read(hasCycleAnchorProvider);
    final phase = ref.read(currentPhaseProvider);
    final todayLog = ref.read(todayLogProvider);
    final allLogs = ref.read(logEntriesProvider);
    final periods = ref.read(periodHistoryProvider);
    final patternProfile = ref.read(patternProfileProvider);
    final gapAnalysis = ref.read(cycleGapAnalysisProvider);
    final diet = StorageService.dietPreference;
    final memories = StorageService.cachedMemoriesSync;
    _memories = memories;

    final isCalibrating = cycleState?.isPhaseCalibrating ?? false;
    final hasAnchor = hasCycleAnchor &&
        (cycleState?.isAnchored ?? false) &&
        (cycleState?.dayOfCycle ?? 0) > 0;
    final effectiveHasPhaseAnchor = hasAnchor && !isCalibrating;
    final day = cycleState?.dayOfCycle ?? 0;
    final trajectory = _recentTrajectoryDigest(
      allLogs,
      periods,
      profile?.lastPeriodStart,
      hasAnchor,
    );

    final key = DeepSeekService.dailyPrescriptionCacheKey(
      hasEffectivePhaseAnchor: effectiveHasPhaseAnchor,
      cycleLength: profile?.averageCycleLength ?? 28,
      dayOfCycle: isCalibrating ? -day : day,
      phase: phase,
      gapAnalysis: gapAnalysis,
      mood: todayLog?.mood,
      energyLevel: todayLog?.energyLevel,
      sleepQuality: todayLog?.sleepQuality,
      cramps: todayLog?.cramps,
      flow: todayLog?.flow,
      symptoms: todayLog?.symptoms,
      notes: todayLog?.notes,
      dietPreference: diet,
      memories: memories,
      trajectoryDigest: trajectory,
    );
    _loadedKey = key;

    if (!forceRefresh) {
      final cached = StorageService.getCachedDailyPrescription(key);
      if (cached != null) {
        try {
          final map = jsonDecode(cached) as Map<String, dynamic>;
          final decoded = DailyPrescription.fromMap(map);
          if (!decoded.isFallback) {
            final aligned = DailyPrescription(
              headline: DeepSeekService.alignResponseCycleReferences(
                decoded.headline,
                hasCycleAnchor: hasAnchor,
                dayOfCycle: day,
                phase: phase,
                isCalibrating: isCalibrating,
              ),
              biologicalBrief: DeepSeekService.alignResponseCycleReferences(
                decoded.biologicalBrief,
                hasCycleAnchor: hasAnchor,
                dayOfCycle: day,
                phase: phase,
                isCalibrating: isCalibrating,
              ),
              focusAndPacing: decoded.focusAndPacing,
              movementCue: decoded.movementCue,
              somaticReset: decoded.somaticReset,
              cues: decoded.cues,
              isFallback: false,
            );
            if (mounted) {
              setState(() => _prescription = aligned);
            }
            return;
          }
        } catch (_) {}
      }
    }

    _isFetching = true;
    if (!background) {
      setState(() {});
      _spinController.repeat();
    }

    try {
      final generation = StorageService.storageGeneration;
      final result = await DeepSeekService.getDailyPrescription(
        userName: profile?.name ?? 'Beautiful',
        hasCycleAnchor: hasAnchor,
        phase: phase,
        dayOfCycle: day,
        cycleLength: profile?.averageCycleLength ?? 28,
        mood: todayLog?.mood,
        energyLevel: todayLog?.energyLevel,
        sleepQuality: todayLog?.sleepQuality,
        cramps: todayLog?.cramps,
        flow: todayLog?.flow,
        symptoms: todayLog?.symptoms,
        notes: todayLog?.notes,
        dietPreference: diet,
        memories: memories,
        recentContextDigest: trajectory,
        patternProfile: patternProfile,
        gapAnalysis: gapAnalysis,
        isPhaseCalibrating: isCalibrating,
      );

      if (!mounted || generation != StorageService.storageGeneration) return;
      if (!result.isFallback) {
        await StorageService.cacheDailyPrescription(key, jsonEncode(result.toMap()));
      }

      if (mounted && generation == StorageService.storageGeneration) {
        setState(() => _prescription = result);
      }
    } finally {
      _isFetching = false;
      if (mounted) {
        _spinController.stop();
        _spinController.reset();
        if (!background) {
          setState(() {});
        }
      }
    }
  }

  String _compactSentence(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    final sentenceEnd = trimmed.indexOf(RegExp(r'[.!?](?:\s|$)'));
    final first = sentenceEnd > 12 ? trimmed.substring(0, sentenceEnd + 1) : trimmed;
    if (first.length <= 132) return first;
    final cut = first.substring(0, 129);
    final lastSpace = cut.lastIndexOf(' ');
    return '${(lastSpace > 60 ? cut.substring(0, lastSpace) : cut).trim()}...';
  }

  String _contextTag(
    bool hasAnchor,
    bool isCalibrating,
    CyclePhase phase,
    int day,
    LogEntry? todayLog,
  ) {
    final parts = <String>[];
    if (todayLog?.mood != null) parts.add(todayLog!.mood!.label);
    if (todayLog?.cramps != null && todayLog!.cramps != CrampLevel.none) {
      parts.add('${todayLog.cramps!.name} cramps');
    } else if (todayLog?.sleepQuality == SleepQuality.poor) {
      parts.add('${todayLog!.sleepQuality!.label} sleep');
    }
    if (hasAnchor && day > 0) {
      parts.add(
        isCalibrating
            ? 'Calibrating · Day $day'
            : '${PhaseConstants.getPhaseInfo(phase).name} · Day $day',
      );
    } else if (parts.isEmpty) {
      parts.add('Personal guide');
    }
    return parts.join(' · ');
  }

  (IconData, Color) _cueVisual(String kind, PhaseColors colors) {
    switch (kind) {
      case 'pacing':
        return (Icons.bolt_rounded, const Color(0xFFF2B43A));
      case 'movement':
        return (Icons.directions_walk_rounded, const Color(0xFF4CAF87));
      case 'sleep':
        return (Icons.bedtime_outlined, const Color(0xFF8B9DF2));
      case 'nutrition':
        return (Icons.restaurant_outlined, const Color(0xFFE09F3E));
      case 'pattern':
        return (Icons.auto_awesome_rounded, colors.accent);
      case 'care':
      default:
        return (Icons.spa_rounded, const Color(0xFF9B84D4));
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(currentCalendarDateProvider);
    final profile = ref.watch(profileProvider);
    final cycleState = ref.watch(cycleStateProvider);
    final hasCycleAnchor = ref.watch(hasCycleAnchorProvider);
    final phase = ref.watch(currentPhaseProvider);
    final gapAnalysis = ref.watch(cycleGapAnalysisProvider);
    final todayLog = ref.watch(todayLogProvider);
    final allLogs = ref.watch(logEntriesProvider);
    final periods = ref.watch(periodHistoryProvider);
    final diet = StorageService.dietPreference;
    final isCalibrating = cycleState?.isPhaseCalibrating ?? false;
    final hasAnchor = hasCycleAnchor &&
        (cycleState?.isAnchored ?? false) &&
        (cycleState?.dayOfCycle ?? 0) > 0;
    final effectiveHasPhaseAnchor = hasAnchor && !isCalibrating;
    final day = cycleState?.dayOfCycle ?? 0;
    final trajectory = _recentTrajectoryDigest(
      allLogs,
      periods,
      profile?.lastPeriodStart,
      hasAnchor,
    );

    final currentKey = DeepSeekService.dailyPrescriptionCacheKey(
      hasEffectivePhaseAnchor: effectiveHasPhaseAnchor,
      cycleLength: profile?.averageCycleLength ?? 28,
      dayOfCycle: isCalibrating ? -day : day,
      phase: phase,
      gapAnalysis: gapAnalysis,
      mood: todayLog?.mood,
      energyLevel: todayLog?.energyLevel,
      sleepQuality: todayLog?.sleepQuality,
      cramps: todayLog?.cramps,
      flow: todayLog?.flow,
      symptoms: todayLog?.symptoms,
      notes: todayLog?.notes,
      dietPreference: diet,
      memories: _memories,
      trajectoryDigest: trajectory,
    );
    if (_loadedKey != null && _loadedKey != currentKey && !_isFetching) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _loadInitial();
      });
    }

    final colors = widget.colors;
    final p = _prescription;
    if (p == null) return const SizedBox.shrink();

    final pad = LunaTokens.cardPadding(context);
    final compact = LunaTokens.isCompactWidth(context);
    final normalizedBrief = p.biologicalBrief.trim().toLowerCase();
    final cues = p.effectiveCues.where((c) {
      final norm = c.content.trim().toLowerCase();
      return norm.isNotEmpty &&
          norm != normalizedBrief &&
          !normalizedBrief.contains(norm);
    }).toList();
    final briefPreview = _compactSentence(p.biologicalBrief);
    final briefTruncated = p.biologicalBrief.trim().length > briefPreview.trim().length + 4 ||
        briefPreview.endsWith('...');
    final hasMoreContent = cues.isNotEmpty || briefTruncated;
    final contextMeta = _contextTag(hasAnchor, isCalibrating, phase, day, todayLog);

    return Container(
      padding: EdgeInsets.all(pad),
      decoration: LunaTokens.cardSurface(
        colors,
        elevated: true,
        borderColor: colors.primary.withValues(alpha: 0.24),
        radius: LunaTokens.radiusCard,
      ),
      child: AnimatedSize(
        duration: const Duration(milliseconds: 240),
        curve: Curves.easeOutCubic,
        alignment: Alignment.topCenter,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Flexible(
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4.5),
                    decoration: BoxDecoration(
                      color: colors.primary.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(LunaTokens.radiusPill),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.auto_awesome_rounded, size: 12, color: colors.accent),
                        const SizedBox(width: 5),
                        Flexible(
                          child: Text(
                            'DAILY DISPATCH',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: LunaTypography.eyebrow(
                              colors.accent,
                              fontSize: 10,
                              letterSpacing: 0.85,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Semantics(
                  button: true,
                  label: _isFetching ? 'Updating dispatch' : 'Refresh daily dispatch',
                  child: InkWell(
                    onTap: () => _fetchPrescription(background: false, forceRefresh: true),
                    borderRadius: BorderRadius.circular(12),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                      decoration: BoxDecoration(
                        color: colors.onSurface.withValues(alpha: 0.055),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          RotationTransition(
                            turns: _spinController,
                            child: Icon(
                              Icons.refresh_rounded,
                              size: 13,
                              color: colors.onSurface.withValues(alpha: 0.62),
                            ),
                          ),
                          if(MediaQuery.textScalerOf(context).scale(11)<17)...[
                          const SizedBox(width: 4),
                          Text(
                            _isFetching ? 'Updating...' : 'Refresh',
                            style: LunaTypography.label(
                              colors.onSurface.withValues(alpha: 0.62),
                              fontSize: 11,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),

            const SizedBox(height: 10),

            Text(
              p.headline,
              style: LunaTypography.cardTitle(
                colors.onSurface,
                fontSize: compact ? 18.5 : 20,
                height: 1.22,
              ),
            ),

            if (!_expanded || !hasMoreContent) ...[
              if (briefPreview.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  hasMoreContent ? briefPreview : p.biologicalBrief,
                  maxLines: hasMoreContent ? 2 : 4,
                  overflow: hasMoreContent ? TextOverflow.ellipsis : TextOverflow.visible,
                  style: LunaTypography.body(
                    colors.onSurface.withValues(alpha: 0.68),
                    fontSize: 13,
                    height: 1.44,
                  ),
                ),
              ],
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      contextMeta,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: LunaTypography.label(
                        colors.onSurface.withValues(alpha: 0.45),
                        fontSize: 11.5,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                  if (hasMoreContent) ...[
                    const SizedBox(width: 8),
                    Semantics(
                      button: true,
                      label: 'Show full daily guidance',
                      child: InkWell(
                        onTap: () => setState(() => _expanded = true),
                        borderRadius: BorderRadius.circular(12),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                          decoration: BoxDecoration(
                            color: colors.primary.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: colors.primary.withValues(alpha: 0.25),
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                'Full note',
                                style: LunaTypography.label(
                                  colors.accent,
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(width: 3),
                              Icon(
                                Icons.keyboard_arrow_down_rounded,
                                size: 16,
                                color: colors.accent,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ] else ...[
              if (p.biologicalBrief.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  p.biologicalBrief,
                  style: LunaTypography.body(
                    colors.onSurface.withValues(alpha: 0.7),
                    fontSize: 13,
                    height: 1.48,
                  ),
                ),
              ],
              if (cues.isNotEmpty) ...[
                const SizedBox(height: 12),
                Divider(height: 1, color: colors.onSurface.withValues(alpha: 0.08)),
                for (int i = 0; i < cues.length; i++) ...[
                  const SizedBox(height: 11),
                  Builder(
                    builder: (_) {
                      final vis = _cueVisual(cues[i].kind, colors);
                      return _buildVectorRow(
                        icon: vis.$1,
                        iconColor: vis.$2,
                        label: cues[i].label,
                        content: cues[i].content,
                        colors: colors,
                      );
                    },
                  ),
                ],
              ],
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      contextMeta,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: LunaTypography.label(
                        colors.onSurface.withValues(alpha: 0.45),
                        fontSize: 11.5,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                  Semantics(
                    button: true,
                    label: 'Collapse daily guidance',
                    child: InkWell(
                      onTap: () => setState(() => _expanded = false),
                      borderRadius: BorderRadius.circular(12),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              'Show less',
                              style: LunaTypography.label(
                                colors.accent,
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(width: 2),
                            Icon(
                              Icons.keyboard_arrow_up_rounded,
                              size: 16,
                              color: colors.accent,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildVectorRow({
    required IconData icon,
    required Color iconColor,
    required String label,
    required String content,
    required PhaseColors colors,
  }) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          margin: const EdgeInsets.only(top: 2),
          padding: const EdgeInsets.all(5),
          decoration: BoxDecoration(
            color: iconColor.withValues(alpha: 0.16),
            shape: BoxShape.circle,
          ),
          child: Icon(icon, size: 13, color: iconColor),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: LunaTypography.eyebrow(
                  iconColor,
                  fontSize: 10,
                  letterSpacing: 0.75,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                content,
                style: LunaTypography.body(
                  colors.onSurface.withValues(alpha: 0.8),
                  fontSize: 12.5,
                  height: 1.4,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
