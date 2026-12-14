import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:uuid/uuid.dart';
import '../../core/constants/phase_constants.dart';
import '../../core/providers/cycle_provider.dart';
import '../../core/providers/theme_provider.dart';
import '../../core/services/cycle_engine.dart';
import '../../core/services/deepseek_service.dart';
import '../../core/services/science_library_service.dart';
import '../../core/services/storage_service.dart';
import '../../core/theme/luna_tokens.dart';
import '../../shared/widgets/bottom_nav.dart';
import '../../shared/widgets/phase_orb.dart';

class KnowledgeScreen extends ConsumerStatefulWidget {
  const KnowledgeScreen({super.key});

  @override
  ConsumerState<KnowledgeScreen> createState() => _KnowledgeScreenState();
}

class _KnowledgeScreenState extends ConsumerState<KnowledgeScreen>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late TabController _tabController;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _tabController = TabController(length: 2, vsync: this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _tabController.dispose();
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
    final gutter = LunaTokens.pageGutter(context);
    final compactW = LunaTokens.isCompactWidth(context);
    final topInset = MediaQuery.paddingOf(context).top;

    return Scaffold(
      backgroundColor: colors.background,
      body: Stack(
        children: [
          // Ambient glow
          Positioned(
            top: -100, right: -80,
            child: Container(
              width: 300, height: 300,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: RadialGradient(colors: [colors.primary.withValues(alpha: 0.13), Colors.transparent]),
              ),
            ),
          ),

          SafeArea(
            bottom: false,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Header
                Padding(
                  padding: EdgeInsets.fromLTRB(gutter, 14, gutter, 0),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Know Your Body',
                        style: LunaTypography.displaySerif(
                          colors.onSurface,
                          fontSize: compactW ? 25 : 28,
                          height: 1.08,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        'Everything you should have been taught.',
                        style: LunaTypography.label(
                          colors.onSurface.withValues(alpha: 0.56),
                          fontSize: 12.5,
                          fontWeight: FontWeight.w400,
                        ),
                      ),
                    ],
                  ),
                ),

                const SizedBox(height: 14),

                // Custom tab bar
                Padding(
                  padding: EdgeInsets.symmetric(horizontal: gutter),
                  child: Container(
                    padding: const EdgeInsets.all(4),
                    decoration: LunaTokens.cardSurface(
                      colors,
                      radius: LunaTokens.radiusInset,
                    ),
                    child: TabBar(
                      controller: _tabController,
                      indicator: BoxDecoration(
                        color: colors.primary.withValues(alpha: 0.28),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      indicatorSize: TabBarIndicatorSize.tab,
                      indicatorPadding: EdgeInsets.zero,
                      dividerColor: Colors.transparent,
                      labelColor: colors.accent,
                      unselectedLabelColor: colors.onSurface.withValues(alpha: 0.52),
                      labelStyle: LunaTypography.label(
                        colors.accent,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                      unselectedLabelStyle: LunaTypography.label(
                        colors.onSurface,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                      tabs: const [
                        Tab(text: 'Your Phase'),
                        Tab(text: 'The Science'),
                      ],
                    ),
                  ),
                ),

                const SizedBox(height: 4),

                Expanded(
                  child: TabBarView(
                    controller: _tabController,
                    children: [
                      _PhaseDeepDive(colors: colors),
                      _AllPhasesView(colors: colors),
                    ],
                  ),
                ),
              ],
            ),
          ),

          if (topInset > 0)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              height: topInset + 18,
              child: IgnorePointer(
                child: Container(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      stops: const [0.0, 0.72, 1.0],
                      colors: [
                        colors.background,
                        colors.background.withValues(alpha: 0.7),
                        Colors.transparent,
                      ],
                    ),
                  ),
                ),
              ),
            ),

          const Positioned(
            bottom: 0, left: 0, right: 0,
            child: LunaBottomNav(currentIndex: 3),
          ),
        ],
      ),
    );
  }
}

class _PhaseDeepDive extends ConsumerStatefulWidget {
  final PhaseColors colors;
  const _PhaseDeepDive({required this.colors});

  @override
  ConsumerState<_PhaseDeepDive> createState() => _PhaseDeepDiveState();
}

class _PhaseDeepDiveState extends ConsumerState<_PhaseDeepDive> {
  CyclePhase? _overridePhase;
  late final ScrollController _scrollController =
      LunaScrollMemory.attachController('knowledge_phase_scroll', context: context);

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final profile = ref.watch(profileProvider);
    final cycleState = ref.watch(cycleStateProvider);
    final hasPeriod = ref.watch(hasCycleAnchorProvider);
    final isCalibrating = cycleState?.isPhaseCalibrating ?? false;
    final hasKnownPhase = hasPeriod && cycleState != null && !isCalibrating;
    final cycleLen = profile?.averageCycleLength ?? 28;
    final periodLen = profile == null
        ? 5
        : CycleEngine.findCycleContext(ref.watch(currentCalendarDateProvider),
                    profile, ref.watch(periodHistoryProvider))
                ?.periodLength ??
            profile.averagePeriodLength;

    final CyclePhase? selectedPhase =
        _overridePhase ?? (hasKnownPhase ? cycleState.phase : null);

    final allPhases = [
      CyclePhase.menstrual,
      CyclePhase.follicular,
      CyclePhase.ovulatory,
      CyclePhase.earlyLuteal,
      CyclePhase.lateLuteal,
    ];

    final gutter = LunaTokens.pageGutter(context);

    return ListView(
      controller: _scrollController,
      padding: EdgeInsets.fromLTRB(
        gutter,
        14,
        gutter,
        LunaTokens.navBottomClearance(context),
      ),
      children: [
        // ── Phase Selector Chips (grows naturally at large text scales) ──
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: List.generate(allPhases.length, (index) {
              final p = allPhases[index];
              final pInfo = PhaseConstants.getPhaseInfo(p);
              final isSelected = p == selectedPhase;
              final isCurrent = hasKnownPhase && p == cycleState.phase;

              return Padding(
                padding: EdgeInsets.only(right: index < allPhases.length - 1 ? 8 : 0),
                child: Semantics(
                  button: true,
                  selected: isSelected,
                  label: pInfo.name,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(LunaTokens.radiusPill),
                    onTap: () => setState(() {
                      if (!hasKnownPhase && _overridePhase == p) {
                        _overridePhase = null;
                      } else {
                        _overridePhase = p;
                      }
                    }),
                    child: AnimatedContainer(
                      duration: LunaMotion.duration(context, LunaMotion.fast),
                      padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 8),
                      decoration: BoxDecoration(
                        color: isSelected
                            ? pInfo.colors.primary.withValues(alpha: 0.24)
                            : widget.colors.surface.withValues(alpha: 0.72),
                        borderRadius: BorderRadius.circular(LunaTokens.radiusPill),
                        border: Border.all(
                          color: isSelected
                              ? pInfo.colors.accent.withValues(alpha: 0.8)
                              : widget.colors.onSurface.withValues(alpha: 0.08),
                          width: 1.3,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 8,
                            height: 8,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: isSelected ? pInfo.colors.accent : pInfo.colors.primary,
                              boxShadow: isCurrent
                                  ? [
                                      BoxShadow(
                                        color: pInfo.colors.accent.withValues(alpha: 0.7),
                                        blurRadius: 6,
                                      ),
                                    ]
                                  : null,
                            ),
                          ),
                          const SizedBox(width: 7),
                          Text(
                            pInfo.name,
                            style: LunaTypography.label(
                              isSelected
                                  ? Colors.white
                                  : widget.colors.onSurface.withValues(alpha: 0.72),
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            }),
          ),
        ),

        const SizedBox(height: 16),

        if (selectedPhase == null) ...[
          _buildNoPhaseYetView(
            context,
            hasPeriod: hasPeriod,
            dayOfCycle: cycleState?.dayOfCycle ?? 0,
            isCalibrating: isCalibrating,
          ),
        ] else ...[
          ..._buildPhaseDetails(
            context: context,
            phaseInfo: PhaseConstants.getPhaseInfo(selectedPhase),
            cycleState: cycleState,
            hasKnownPhase: hasKnownPhase,
            cycleLen: cycleLen,
            periodLen: periodLen,
          ),
        ],
      ],
    );
  }

  Widget _buildNoPhaseYetView(
    BuildContext context, {
    required bool hasPeriod,
    required int dayOfCycle,
    required bool isCalibrating,
  }) {
    final nc = widget.colors;
    final cardPad = LunaTokens.cardPadding(context);
    final compactW = LunaTokens.isCompactWidth(context);
    final badgeLabel =
        isCalibrating ? 'CALIBRATING RHYTHM' : 'NO CYCLE DATA YET';
    final headline = isCalibrating ? 'Learning Your Cycle' : 'Cycle Library';
    final body = isCalibrating
        ? 'Cycle Day $dayOfCycle · Luna is waiting for your real cycle length history before calling your current phase. Tap any phase chip above to read the hormone science.'
        : 'Luna does not guess your phase before you log a period start date. Tap any phase chip above to explore how each phase works, or log your cycle anytime.';

    final playEntrance =
        LunaMotion.claimFirstEntrance(context, 'knowledge_phase');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: double.infinity,
          padding: EdgeInsets.all(cardPad),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [nc.surface, nc.background],
            ),
            borderRadius: BorderRadius.circular(LunaTokens.radiusHero),
            border: Border.all(
              color: nc.primary.withValues(alpha: 0.25),
              width: 1.2,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: nc.primary.withValues(alpha: 0.18),
                  borderRadius: BorderRadius.circular(LunaTokens.radiusPill),
                  border: Border.all(color: nc.primary.withValues(alpha: 0.35)),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.nightlight_round, size: 12, color: nc.accent),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        badgeLabel,
                        style: LunaTypography.eyebrow(
                          nc.accent,
                          fontSize: 10,
                          letterSpacing: 0.75,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              Text(
                headline,
                style: LunaTypography.displaySerif(
                  nc.onSurface,
                  fontSize: compactW ? 26 : 30,
                  height: 1.1,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                body,
                style: LunaTypography.body(
                  nc.onSurface.withValues(alpha: 0.74),
                  fontSize: 13.5,
                  height: 1.5,
                ),
              ),
              if (!hasPeriod) ...[
                const SizedBox(height: 18),
                InkWell(
                  onTap: () => context.push('/log'),
                  borderRadius: BorderRadius.circular(LunaTokens.radiusButton),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 14, vertical: 9),
                    decoration: BoxDecoration(
                      color: nc.primary.withValues(alpha: 0.18),
                      borderRadius: BorderRadius.circular(LunaTokens.radiusButton),
                      border:
                          Border.all(color: nc.primary.withValues(alpha: 0.35)),
                    ),
                    child: Text(
                      'Log period start →',
                      style: LunaTypography.label(
                        nc.accent,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ).lunaEntrance(context, play: playEntrance),
      ],
    );
  }

  List<Widget> _buildPhaseDetails({
    required BuildContext context,
    required PhaseInfo phaseInfo,
    required CycleState? cycleState,
    required bool hasKnownPhase,
    required int cycleLen,
    required int periodLen,
  }) {
    final dayRangeLabel = _getDayRange(phaseInfo.phase, cycleLen, periodLen);
    final isLiveActivePhase =
        hasKnownPhase && cycleState != null && phaseInfo.phase == cycleState.phase;
    final compactW = LunaTokens.isCompactWidth(context);
    final largeText = LunaTokens.isLargeText(context);
    final playEntrance =
        LunaMotion.claimFirstEntrance(context, 'knowledge_phase');
    final cardPad = LunaTokens.cardPadding(context);

    return [
        // ── Balanced Phase Hero Card (prevents mid-word breaks on 320dp) ──
        Container(
          padding: EdgeInsets.all(cardPad),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                phaseInfo.colors.surface,
                phaseInfo.colors.background,
              ],
            ),
            borderRadius: BorderRadius.circular(LunaTokens.radiusHero),
            border: Border.all(
              color: phaseInfo.colors.primary.withValues(alpha: 0.25),
              width: 1.2,
            ),
            boxShadow: [
              BoxShadow(
                color: phaseInfo.colors.primary.withValues(alpha: 0.1),
                blurRadius: 20,
                offset: const Offset(0, 8),
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                          decoration: BoxDecoration(
                            color: phaseInfo.colors.primary.withValues(alpha: 0.2),
                            borderRadius: BorderRadius.circular(LunaTokens.radiusPill),
                            border: Border.all(color: phaseInfo.colors.primary.withValues(alpha: 0.35)),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(
                                width: 7,
                                height: 7,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: phaseInfo.colors.accent,
                                ),
                              ),
                              const SizedBox(width: 6),
                              Flexible(
                                child: Text(
                                  isLiveActivePhase
                                      ? 'CURRENT PHASE · ${dayRangeLabel.toUpperCase()}'
                                      : 'PHASE ${_getPhaseNumber(phaseInfo.phase)} · ${dayRangeLabel.toUpperCase()}',
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: LunaTypography.eyebrow(
                                    phaseInfo.colors.accent,
                                    fontSize: compactW ? 9.5 : 10,
                                    letterSpacing: 0.65,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 12),
                        Text(
                          phaseInfo.name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: LunaTypography.displaySerif(
                            Colors.white,
                            fontSize: (compactW || largeText) ? 26 : 32,
                            height: 1.08,
                          ),
                        ),
                        const SizedBox(height: 5),
                        Text(
                          phaseInfo.tagline,
                          style: LunaTypography.body(
                            Colors.white70,
                            fontSize: 13.5,
                            height: 1.35,
                          ).copyWith(fontStyle: FontStyle.italic),
                        ),
                      ],
                    ),
                  ),
                  SizedBox(width: compactW ? 10 : 14),
                  PhaseOrb(
                    phase: phaseInfo.phase,
                    dayNumber: isLiveActivePhase ? cycleState.dayOfCycle : 0,
                    size: compactW ? 58 : (largeText ? 64 : 76),
                  ),
                ],
              ),

              const SizedBox(height: 18),
              Container(height: 1, color: Colors.white.withValues(alpha: 0.08)),
              const SizedBox(height: 14),

              // Vibe row
              Row(
                children: [
                  Icon(Icons.auto_awesome, size: 14, color: phaseInfo.colors.accent),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      phaseInfo.vibe,
                      style: LunaTypography.label(
                        phaseInfo.colors.accent,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),

              // Mood chips
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: phaseInfo.moodWords.map((w) => Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: phaseInfo.colors.primary.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(LunaTokens.radiusPill),
                    border: Border.all(color: phaseInfo.colors.primary.withValues(alpha: 0.2)),
                  ),
                  child: Text(
                    w,
                    style: LunaTypography.label(
                      Colors.white.withValues(alpha: 0.85),
                      fontSize: 11,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                )).toList(),
              ),
            ],
          ),
        ).lunaEntrance(context, play: playEntrance),

        const SizedBox(height: 16),

        ...ScienceLibraryService.lessonsForPhase(phaseInfo.phase).asMap().entries.map(
              (entry) => Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: _PhaseLessonCard(
                  lesson: entry.value,
                  phaseColors: phaseInfo.colors,
                  surfaceColors: widget.colors,
                ).lunaEntrance(
                  context,
                  play: playEntrance,
                  delay: Duration(milliseconds: 50 + entry.key * 45),
                ),
              ),
            ),

        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: widget.colors.onSurface.withValues(alpha: 0.03),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: widget.colors.onSurface.withValues(alpha: 0.06)),
          ),
          child: Text(
            'Cycle phase windows describe typical hormonal rhythms and vary naturally between people and cycles.',
            style: LunaTypography.body(
              widget.colors.onSurface.withValues(alpha: 0.56),
              fontSize: 11.5,
              height: 1.45,
            ),
          ),
        ),
      ];
  }

  String _getPhaseNumber(CyclePhase phase) {
    switch (phase) {
      case CyclePhase.menstrual: return '1 OF 5';
      case CyclePhase.follicular: return '2 OF 5';
      case CyclePhase.ovulatory: return '3 OF 5';
      case CyclePhase.earlyLuteal: return '4 OF 5';
      case CyclePhase.lateLuteal: return '5 OF 5';
    }
  }

  String _getDayRange(CyclePhase phase, int cycleLength, int periodLength) {
    final ranges = PhaseConstants.phaseRanges(cycleLength, periodLength: periodLength);
    final r = ranges[phase];
    if (r == null) return 'Cycle adaptive';
    return r.$1 == r.$2 ? 'Day ${r.$1}' : 'Days ${r.$1}-${r.$2}';
  }
}

class _PhaseLessonCard extends StatefulWidget {
  final PhaseLessonCardData lesson;
  final PhaseColors phaseColors;
  final PhaseColors surfaceColors;

  const _PhaseLessonCard({
    required this.lesson,
    required this.phaseColors,
    required this.surfaceColors,
  });

  @override
  State<_PhaseLessonCard> createState() => _PhaseLessonCardState();
}

class _PhaseLessonCardState extends State<_PhaseLessonCard> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final pad = LunaTokens.cardPadding(context) - 2;
    return GestureDetector(
      onTap: () => setState(() => _expanded = !_expanded),
      child: Container(
        padding: EdgeInsets.all(pad),
        decoration: BoxDecoration(
          color: widget.surfaceColors.surface.withValues(alpha: 0.72),
          borderRadius: BorderRadius.circular(LunaTokens.radiusCard),
          border: Border.all(
            color: _expanded
                ? widget.phaseColors.primary.withValues(alpha: 0.28)
                : widget.surfaceColors.onSurface.withValues(alpha: 0.07),
            width: 1.0,
          ),
        ),
        child: AnimatedSize(
          duration: LunaMotion.duration(context, LunaMotion.standard),
          curve: LunaMotion.easeOut,
          alignment: Alignment.topCenter,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Text(
                      widget.lesson.question,
                      style: LunaTypography.cardTitle(
                        widget.surfaceColors.onSurface,
                        fontSize: 18,
                        height: 1.24,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Icon(
                    _expanded
                        ? Icons.keyboard_arrow_up_rounded
                        : Icons.keyboard_arrow_down_rounded,
                    size: 20,
                    color: widget.phaseColors.accent,
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                widget.lesson.mechanism,
                style: LunaTypography.body(
                  widget.surfaceColors.onSurface.withValues(alpha: 0.8),
                  fontSize: 13,
                  height: 1.5,
                ),
              ),
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
                decoration: BoxDecoration(
                  color: widget.surfaceColors.background.withValues(alpha: 0.45),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.lightbulb_outline_rounded, size: 14, color: widget.phaseColors.accent),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        widget.lesson.example,
                        style: LunaTypography.body(
                          widget.surfaceColors.onSurface.withValues(alpha: 0.72),
                          fontSize: 12.5,
                          height: 1.45,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              if (_expanded) ...[
                const SizedBox(height: 12),
                Divider(height: 1, color: widget.surfaceColors.onSurface.withValues(alpha: 0.08)),
                const SizedBox(height: 10),
                Text(
                  widget.lesson.deeperDetail,
                  style: LunaTypography.body(
                    widget.surfaceColors.onSurface.withValues(alpha: 0.78),
                    fontSize: 12.5,
                    height: 1.52,
                  ),
                ),
                if (widget.lesson.sourceNote.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(
                    'Source: ${widget.lesson.sourceNote}',
                    style: LunaTypography.label(
                      widget.phaseColors.accent.withValues(alpha: 0.85),
                      fontSize: 11,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ] else ...[
                const SizedBox(height: 8),
                Text(
                  'Tap for deeper biology & source',
                  style: LunaTypography.label(
                    widget.phaseColors.accent.withValues(alpha: 0.8),
                    fontSize: 11.5,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

enum _ScienceSaveStatus {
  added,
  alreadyInTopics,
  privateOnly,
  saveFailed,
}

class _AllPhasesView extends StatefulWidget {
  final PhaseColors colors;
  const _AllPhasesView({required this.colors});

  @override
  State<_AllPhasesView> createState() => _AllPhasesViewState();
}

class _AllPhasesViewState extends State<_AllPhasesView> {
  final TextEditingController _askController = TextEditingController();
  late final ScrollController _scrollController =
      LunaScrollMemory.attachController('knowledge_science_scroll', context: context);
  final List<ScienceExchange> _recentHistory = [];
  final Map<String, GlobalKey> _topicKeys = {};
  bool _askOpen = false;
  bool _asking = false;
  ScienceQuestionReply? _lastReply;
  String? _lastAskedText;
  String? _replyTurnId;
  _ScienceSaveStatus? _saveStatus;
  String? _matchedTopicTitle;
  String? _expandedTopicTitle;

  @override
  void dispose() {
    _scrollController.dispose();
    _askController.dispose();
    super.dispose();
  }

  Future<void> _submitScienceQuestion() async {
    final q = _askController.text.trim();
    if (q.isEmpty || _asking) return;
    setState(() {
      _asking = true;
      _lastAskedText = q;
      _lastReply = null;
      _replyTurnId = null;
      _saveStatus = null;
      _matchedTopicTitle = null;
    });

    final gen = StorageService.storageGeneration;
    final existingCustom = StorageService.getCustomScienceTiles();
    final reply = await DeepSeekService.answerScienceQuestion(
      q,
      existingCustom: existingCustom,
      recentContext: List<ScienceExchange>.of(_recentHistory),
    );

    if (!mounted || gen != StorageService.storageGeneration) {
      if (mounted) setState(() => _asking = false);
      return;
    }
    _ScienceSaveStatus status = _ScienceSaveStatus.privateOnly;
    String? matchedTitle = reply.duplicateOfTitle;

    if (reply.eligibleTile != null) {
      try {
        final added = await StorageService.addCustomScienceTile(reply.eligibleTile!);
        if (added) {
          status = _ScienceSaveStatus.added;
          matchedTitle = reply.eligibleTile!.question;
        } else {
          status = _ScienceSaveStatus.alreadyInTopics;
          matchedTitle = ScienceLibraryService.findDuplicateTopicTitle(
                reply.eligibleTile!.question,
                existingCustom: StorageService.getCustomScienceTiles(),
              ) ??
              reply.eligibleTile!.question;
        }
      } catch (_) {
        status = _ScienceSaveStatus.saveFailed;
        matchedTitle = null;
      }
    } else if (reply.duplicateOfTitle != null) {
      status = _ScienceSaveStatus.alreadyInTopics;
      matchedTitle = reply.duplicateOfTitle;
    }

    _recentHistory.add(
      ScienceExchange(
        question: q,
        answer: reply.answer,
        neutralTitle: reply.eligibleTile?.question ?? matchedTitle,
      ),
    );
    if (_recentHistory.length > 4) {
      _recentHistory.removeAt(0);
    }

    if (!mounted) return;
    setState(() {
      _asking = false;
      _lastReply = reply;
      _saveStatus = status;
      _matchedTopicTitle = matchedTitle;
      _replyTurnId = const Uuid().v4();
      if (status == _ScienceSaveStatus.added) {
        _askController.clear();
      }
    });
  }

  void _openMatchedTopic(String title) {
    setState(() => _expandedTopicTitle = title);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = _topicKeys[title]?.currentContext;
      if (ctx != null) {
        Scrollable.ensureVisible(
          ctx,
          duration: LunaMotion.duration(context, LunaMotion.gentle),
          curve: LunaMotion.easeOut,
          alignment: 0.15,
        );
      }
    });
  }

  Future<void> _openScienceReplyInChat() async {
    final question = _lastAskedText?.trim();
    final reply = _lastReply;
    final turnId = _replyTurnId;
    if (question == null || question.isEmpty || reply == null || turnId == null) {
      return;
    }
    await StorageService.seedScienceExchangeInChat(
      turnId: turnId,
      question: question,
      answer: reply.answer,
    );
    if (!mounted) return;
    context.push('/luna?resume=true');
  }

  @override
  Widget build(BuildContext context) {
    final gutter = LunaTokens.pageGutter(context);
    final colors = widget.colors;

    return ValueListenableBuilder<int>(
      valueListenable: StorageService.customScienceVersion,
      builder: (context, _, __) {
        final customTiles = StorageService.getCustomScienceTiles();

        return ListView(
          controller: _scrollController,
          padding: EdgeInsets.fromLTRB(
            gutter,
            14,
            gutter,
            LunaTokens.navBottomClearance(context),
          ),
          children: [
            Text(
              'The science, simplified',
              style: LunaTypography.cardTitle(
                colors.onSurface,
                fontSize: 22,
              ),
            ),
            const SizedBox(height: 12),

            // Sleek, non-intrusive "Ask Luna" launcher & private/public classification card
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
              decoration: LunaTokens.cardSurface(
                colors,
                borderColor: _askOpen
                    ? colors.accent.withValues(alpha: 0.35)
                    : colors.onSurface.withValues(alpha: 0.08),
              ),
              child: AnimatedSize(
                duration: LunaMotion.duration(context, LunaMotion.standard),
                curve: LunaMotion.easeOut,
                alignment: Alignment.topCenter,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Semantics(
                      button: true,
                      expanded: _askOpen,
                      label: 'Ask Luna a science question',
                      child: InkWell(
                        borderRadius: BorderRadius.circular(12),
                        onTap: () => setState(() => _askOpen = !_askOpen),
                        child: Row(
                          children: [
                            Icon(Icons.auto_awesome_outlined, size: 17, color: colors.accent),
                            const SizedBox(width: 9),
                            Expanded(
                              child: Text(
                                _askOpen
                                    ? 'Ask a general cycle science question'
                                    : 'Got a question? Ask Luna',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: LunaTypography.label(
                                  colors.onSurface.withValues(alpha: 0.9),
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            Icon(
                              _askOpen
                                  ? Icons.keyboard_arrow_up_rounded
                                  : Icons.arrow_forward_ios_rounded,
                              size: _askOpen ? 20 : 12,
                              color: colors.accent,
                            ),
                          ],
                        ),
                      ),
                    ),
                    if (_askOpen) ...[
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _askController,
                              minLines: 1,
                              maxLines: 2,
                              textInputAction: TextInputAction.send,
                              onSubmitted: (_) => _submitScienceQuestion(),
                              style: LunaTypography.body(colors.onSurface, fontSize: 13.5),
                              decoration: InputDecoration(
                                hintText: 'e.g. What causes period cramps?',
                                hintStyle: TextStyle(
                                  color: colors.onSurface.withValues(alpha: 0.38),
                                  fontSize: 13,
                                ),
                                isDense: true,
                                filled: true,
                                fillColor: colors.background.withValues(alpha: 0.5),
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(14),
                                  borderSide: BorderSide.none,
                                ),
                                contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 10,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          ElevatedButton(
                            onPressed: _asking ? null : _submitScienceQuestion,
                            style: ElevatedButton.styleFrom(
                              backgroundColor: colors.primary,
                              foregroundColor: Colors.white,
                              minimumSize: const Size(56, 40),
                              padding: const EdgeInsets.symmetric(horizontal: 14),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                            ),
                            child: _asking
                                ? const SizedBox(
                                    width: 15,
                                    height: 15,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      valueColor: AlwaysStoppedAnimation<Color>(Colors.white),
                                    ),
                                  )
                                : const Text('Ask'),
                          ),
                        ],
                      ),
                      if (_lastReply != null) ...[
                        const SizedBox(height: 12),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: colors.background.withValues(alpha: 0.45),
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                              color: colors.primary.withValues(alpha: 0.18),
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (_lastAskedText != null &&
                                  _saveStatus != _ScienceSaveStatus.added)
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 4),
                                  child: Text(
                                    _lastAskedText!,
                                    style: LunaTypography.label(
                                      colors.accent,
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              Text(
                                _lastReply!.answer,
                                style: LunaTypography.body(
                                  colors.onSurface.withValues(alpha: 0.86),
                                  fontSize: 12.5,
                                  height: 1.5,
                                ),
                              ),
                              const SizedBox(height: 8),
                              Wrap(
                                spacing: 10,
                                runSpacing: 6,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  if (_saveStatus == _ScienceSaveStatus.added)
                                    Text(
                                      'Added to your Science topics below.',
                                      style: LunaTypography.label(
                                        colors.accent,
                                        fontSize: 11,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    )
                                  else if (_saveStatus == _ScienceSaveStatus.alreadyInTopics &&
                                      _matchedTopicTitle != null)
                                    InkWell(
                                      borderRadius: BorderRadius.circular(6),
                                      onTap: () => _openMatchedTopic(_matchedTopicTitle!),
                                      child: Text(
                                        'Already in your topics · View "${_matchedTopicTitle!}"',
                                        style: LunaTypography.label(
                                          colors.accent,
                                          fontSize: 11,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    )
                                  else if (_saveStatus == _ScienceSaveStatus.saveFailed)
                                    Text(
                                      'Answered, but couldn\'t save to your topics right now.',
                                      style: LunaTypography.label(
                                        const Color(0xFFE07D7D),
                                        fontSize: 11,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    )
                                  else
                                    Text(
                                      'Kept private · not added to general Science topics.',
                                      style: LunaTypography.label(
                                        colors.onSurface.withValues(alpha: 0.56),
                                        fontSize: 11,
                                        fontWeight: FontWeight.w500,
                                      ),
                                    ),
                                  InkWell(
                                    borderRadius: BorderRadius.circular(6),
                                    onTap: _openScienceReplyInChat,
                                    child: Text(
                                      'Talk in chat →',
                                      style: LunaTypography.label(
                                        colors.accent,
                                        fontSize: 11,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ],
                    ],
                  ],
                ),
              ),
            ),

            const SizedBox(height: 14),

            if (customTiles.isNotEmpty) ...[
              ...customTiles.map(
                (topic) => Padding(
                  key: _topicKeys.putIfAbsent(topic.question, GlobalKey.new),
                  padding: const EdgeInsets.only(bottom: 12),
                  child: _ExpandableKnowledgeCard(
                    key: ValueKey('custom_${topic.id}'),
                    topic: topic,
                    colors: colors,
                    forceExpanded: _expandedTopicTitle == topic.question,
                    onDelete: () => StorageService.deleteCustomScienceTile(topic.id),
                  ),
                ),
              ),
            ],

            ...ScienceLibraryService.builtInTopics.asMap().entries.map((entry) {
              final topic = entry.value;
              return Padding(
                key: _topicKeys.putIfAbsent(topic.question, GlobalKey.new),
                padding: const EdgeInsets.only(bottom: 12),
                child: _ExpandableKnowledgeCard(
                  key: ValueKey(topic.id),
                  topic: topic,
                  colors: colors,
                  forceExpanded: _expandedTopicTitle == topic.question,
                ).lunaEntrance(
                  context,
                  play: LunaMotion.claimFirstEntrance(
                      context, 'knowledge_science'),
                  delay: Duration(milliseconds: (entry.key % 6) * 35),
                ),
              );
            }),
          ],
        );
      },
    );
  }
}

class _ExpandableKnowledgeCard extends StatefulWidget {
  final ScienceTopicCardData topic;
  final PhaseColors colors;
  final VoidCallback? onDelete;
  final bool forceExpanded;

  const _ExpandableKnowledgeCard({
    super.key,
    required this.topic,
    required this.colors,
    this.onDelete,
    this.forceExpanded = false,
  });

  @override
  State<_ExpandableKnowledgeCard> createState() => _ExpandableKnowledgeCardState();
}

class _ExpandableKnowledgeCardState extends State<_ExpandableKnowledgeCard> {
  bool _expanded = false;

  @override
  void initState() {
    super.initState();
    _expanded = widget.forceExpanded;
  }

  @override
  void didUpdateWidget(covariant _ExpandableKnowledgeCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!oldWidget.forceExpanded && widget.forceExpanded && !_expanded) {
      setState(() => _expanded = true);
    }
  }

  IconData _iconForTag(String tag) {
    switch (tag.toLowerCase()) {
      case 'nutrition':
        return Icons.restaurant_menu_rounded;
      case 'hormones':
        return Icons.waves_rounded;
      case 'biology':
        return Icons.science_outlined;
      case 'mental health':
        return Icons.psychology_alt_outlined;
      case 'sleep':
        return Icons.bedtime_outlined;
      case 'fitness':
        return Icons.directions_run_rounded;
      case 'brain':
        return Icons.auto_awesome_outlined;
      default:
        return Icons.favorite_outline_rounded;
    }
  }

  @override
  Widget build(BuildContext context) {
    final pad = LunaTokens.cardPadding(context) - 2;
    final t = widget.topic;
    return GestureDetector(
      onTap: () => setState(() => _expanded = !_expanded),
      child: Container(
        padding: EdgeInsets.all(pad),
        decoration: BoxDecoration(
          color: widget.colors.surface.withValues(alpha: 0.72),
          borderRadius: BorderRadius.circular(LunaTokens.radiusCard),
          border: Border.all(
            color: _expanded
                ? widget.colors.primary.withValues(alpha: 0.28)
                : widget.colors.onSurface.withValues(alpha: 0.06),
            width: 1.0,
          ),
        ),
        child: AnimatedSize(
          duration: LunaMotion.duration(context, LunaMotion.standard),
          curve: LunaMotion.easeOut,
          alignment: Alignment.topCenter,
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: widget.colors.primary.withValues(alpha: 0.14),
                  border: Border.all(
                    color: widget.colors.primary.withValues(alpha: 0.25),
                    width: 1.0,
                  ),
                ),
                child: Icon(
                  _iconForTag(t.tag),
                  size: 18,
                  color: widget.colors.accent,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(
                    t.question,
                    style: LunaTypography.label(
                      widget.colors.onSurface,
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      height: 1.3,
                    ),
                  ),
                  const SizedBox(height: 5),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: BoxDecoration(
                      color: widget.colors.primary.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      t.tag,
                      style: LunaTypography.label(
                        widget.colors.accent,
                        fontSize: 10.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ]),
              ),
              if (t.isCustom && widget.onDelete != null) ...[
                Semantics(
                  button: true,
                  label: 'Options for ${t.question}',
                  child: PopupMenuButton<String>(
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                    icon: Icon(
                      Icons.more_horiz_rounded,
                      color: widget.colors.onSurface.withValues(alpha: 0.42),
                      size: 18,
                    ),
                    color: widget.colors.surface,
                    onSelected: (value) {
                      if (value == 'delete') {
                        widget.onDelete!();
                      }
                    },
                    itemBuilder: (_) => [
                      PopupMenuItem<String>(
                        value: 'delete',
                        child: Text(
                          'Remove topic',
                          style: LunaTypography.label(
                            widget.colors.onSurface,
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(width: 4),
              Icon(
                _expanded ? Icons.keyboard_arrow_up_rounded : Icons.keyboard_arrow_down_rounded,
                color: widget.colors.onSurface.withValues(alpha: 0.4),
                size: 20,
              ),
            ]),
            if (_expanded) ...[
              const SizedBox(height: 12),
              Container(height: 1, color: widget.colors.onSurface.withValues(alpha: 0.08)),
              const SizedBox(height: 10),
              Text(
                t.summary,
                style: LunaTypography.body(
                  widget.colors.onSurface.withValues(alpha: 0.82),
                  fontSize: 13,
                  height: 1.55,
                ),
              ),
              if (t.mechanism.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  t.mechanism,
                  style: LunaTypography.body(
                    widget.colors.onSurface.withValues(alpha: 0.72),
                    fontSize: 12.5,
                    height: 1.52,
                  ),
                ),
              ],
              if (t.example.isNotEmpty) ...[
                const SizedBox(height: 8),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                  decoration: BoxDecoration(
                    color: widget.colors.background.withValues(alpha: 0.42),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    t.example,
                    style: LunaTypography.body(
                      widget.colors.onSurface.withValues(alpha: 0.7),
                      fontSize: 12,
                      height: 1.45,
                    ),
                  ),
                ),
              ],
              if (t.sourceNote.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  'Source: ${t.sourceNote}',
                  style: LunaTypography.label(
                    widget.colors.accent.withValues(alpha: 0.8),
                    fontSize: 11,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ],
          ]),
        ),
      ),
    );
  }
}
