import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../core/constants/phase_constants.dart';
import '../../core/models/log_entry.dart';
import '../../core/providers/cycle_provider.dart';
import '../../core/providers/theme_provider.dart';
import '../../core/services/chat_history_service.dart';
import '../../core/services/cycle_engine.dart';
import '../../core/services/google_vault_service.dart';
import '../../core/services/storage_service.dart';
import '../../core/theme/luna_tokens.dart';
import '../../shared/widgets/bottom_nav.dart';
import '../../shared/widgets/phase_orb.dart';
import '../nutrition/cycle_nutrition_sheet.dart';
import 'widgets/daily_prescription_card.dart';

class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen> {
  ScrollController? _scrollController;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _scrollController ??=
        LunaScrollMemory.attachController('home_scroll', context: context);
  }

  @override
  void dispose() {
    _scrollController?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final profile = ref.watch(profileProvider);
    final cycleState = ref.watch(cycleStateProvider);
    final hasCycleAnchor = ref.watch(hasCycleAnchorProvider);
    final isCycleLengthUnknown = ref.watch(isCycleLengthUnknownProvider);
    final colors = ref.watch(phaseColorsProvider);
    final isComfort = ref.watch(isComfortModeProvider);

    if (profile == null || cycleState == null) {
      final savedAccounts = StorageService.listSavedAccountContainers()
          .where((c) => c.scope != StorageService.activeScope)
          .toList();
      final fallbackScope = savedAccounts.isNotEmpty ? savedAccounts.first : null;
      return Scaffold(
        backgroundColor: const Color(0xFF120D1A),
        body: SafeArea(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 28),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(
                    Icons.nights_stay_outlined,
                    size: 40,
                    color: Color(0xFF9B84D4),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    StorageService.isGoogleVaultEnabled
                        ? 'This Google account has no Luna profile yet'
                        : 'Ready to set up Luna',
                    textAlign: TextAlign.center,
                    style: LunaTypography.displaySerif(
                      Colors.white,
                      fontSize: 22,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    StorageService.isGoogleVaultEnabled
                        ? 'Start fresh on this account, or return to your previous profile.'
                        : 'Complete quick setup to start tracking your cycle.',
                    textAlign: TextAlign.center,
                    style: LunaTypography.body(
                      Colors.white.withValues(alpha: 0.72),
                      fontSize: 14,
                    ),
                  ),
                  const SizedBox(height: 24),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      onPressed: () => context.go('/onboarding'),
                      style: FilledButton.styleFrom(
                        backgroundColor: const Color(0xFF9B84D4),
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                      ),
                      child: const Text('Set up Luna'),
                    ),
                  ),
                  if (fallbackScope != null) ...[
                    const SizedBox(height: 12),
                    SizedBox(
                      width: double.infinity,
                      child: OutlinedButton(
                        onPressed: () async {
                          final container = ProviderScope.containerOf(
                            context,
                            listen: false,
                          );
                          await GoogleVaultService.switchAccountScope(
                            targetScope: fallbackScope.scope,
                            uid: fallbackScope.uid,
                            email: fallbackScope.email,
                            displayName: fallbackScope.displayName,
                          );
                          container.invalidate(profileProvider);
                          container.invalidate(periodHistoryProvider);
                          container.invalidate(logEntriesProvider);
                        },
                        style: OutlinedButton.styleFrom(
                          foregroundColor: Colors.white,
                          side: BorderSide(
                            color: Colors.white.withValues(alpha: 0.28),
                          ),
                          padding: const EdgeInsets.symmetric(vertical: 14),
                        ),
                        child: Text(
                          fallbackScope.displayName?.isNotEmpty == true
                              ? 'Return to ${fallbackScope.displayName}'
                              : 'Return to previous profile',
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      );
    }

    final bool dataIsAssumed =
        !hasCycleAnchor || !cycleState.isAnchored || cycleState.dayOfCycle <= 0;
    final phaseInfo = cycleState.phaseInfo;
    final todayLog = ref.watch(todayLogProvider);
    final greeting = _getGreeting();
    final gutter = LunaTokens.pageGutter(context);
    final topInset = MediaQuery.paddingOf(context).top;
    final playEntrance = LunaMotion.claimFirstEntrance(context, 'home');

    return Scaffold(
      backgroundColor: colors.background,
      body: Stack(
        children: [
          // Ambient lighting
          Positioned(
            top: -120,
            right: -100,
            child: Container(
              width: 340,
              height: 340,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: RadialGradient(colors: [
                  colors.primary.withValues(alpha: 0.14),
                  Colors.transparent,
                ]),
              ),
            ),
          ),
          Positioned(
            bottom: 200,
            left: -120,
            child: Container(
              width: 280,
              height: 280,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: RadialGradient(colors: [
                  colors.secondary.withValues(alpha: 0.1),
                  Colors.transparent,
                ]),
              ),
            ),
          ),

          // Main scroll
          CustomScrollView(
            controller: _scrollController,
            slivers: [
              SliverToBoxAdapter(
                child: SafeArea(
                  bottom: false,
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(gutter, 12, gutter - 4, 0),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                greeting,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: LunaTypography.label(
                                  colors.onSurface.withValues(alpha: 0.56),
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                              const SizedBox(height: 1),
                              Text(
                                _formatDisplayName(profile.name),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: LunaTypography.displaySerif(
                                  colors.onSurface,
                                  fontSize: LunaTokens.isCompactWidth(context) ? 25 : 28,
                                  height: 1.08,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Semantics(
                          button: true,
                          label: 'Settings',
                          child: Material(
                            color: colors.surface.withValues(alpha: 0.72),
                            borderRadius: BorderRadius.circular(14),
                            child: InkWell(
                              onTap: () => context.push('/settings'),
                              borderRadius: BorderRadius.circular(14),
                              child: Container(
                                width: 42,
                                height: 42,
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(14),
                                  border: Border.all(
                                    color: colors.onSurface.withValues(alpha: 0.08),
                                  ),
                                ),
                                child: Icon(
                                  Icons.settings_outlined,
                                  color: colors.onSurface.withValues(alpha: 0.72),
                                  size: 20,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),

              SliverPadding(
                padding: EdgeInsets.fromLTRB(
                  gutter,
                  16,
                  gutter,
                  LunaTokens.navBottomClearance(context),
                ),
                sliver: SliverList(
                  delegate: SliverChildListDelegate([
                    if (dataIsAssumed)
                      _NoCycleHeroCard(colors: colors, userName: profile.name)
                          .lunaEntrance(
                            context,
                            play: playEntrance,
                            duration: LunaMotion.gentle,
                            slideY: 0.03,
                          )
                    else
                      _HeroPhaseCard(
                        cycleState: cycleState,
                        colors: colors,
                        isCycleLengthUnknown: isCycleLengthUnknown,
                      ).lunaEntrance(
                        context,
                        play: playEntrance,
                        duration: LunaMotion.gentle,
                        slideY: 0.03,
                      ),

                    const SizedBox(height: 14),

                    _QuickActionsRow(colors: colors).lunaEntrance(
                      context,
                      play: playEntrance,
                      delay: const Duration(milliseconds: 55),
                    ),

                    const SizedBox(height: 14),

                    ValueListenableBuilder<int>(
                      valueListenable: StorageService.chatSessionVersion,
                      builder: (context, _, __) {
                        if (ChatHistoryService.getResumablePreview(
                              StorageService.getLastChatSession(),
                            ) ==
                            null) {
                          return const SizedBox.shrink();
                        }
                        return _ResumeChatCard(colors: colors).lunaEntrance(
                          context,
                          play: playEntrance,
                          delay: const Duration(milliseconds: 80),
                        );
                      },
                    ),

                    // Concise, context-aware & expandable Daily Dispatch
                    DailyPrescriptionCard(colors: colors).lunaEntrance(
                      context,
                      play: playEntrance,
                      delay: const Duration(milliseconds: 100),
                    ),

                    const SizedBox(height: 14),

                    if (isComfort && !dataIsAssumed) ...[
                      _ComfortBanner(colors: colors).lunaEntrance(
                        context,
                        play: playEntrance,
                        delay: const Duration(milliseconds: 120),
                      ),
                      const SizedBox(height: 14),
                    ],

                    // Accessible, non-duplicative nutrition + phase science entry
                    _NutritionGuideRow(
                      colors: colors,
                      dietPreference: StorageService.dietPreference,
                    ).lunaEntrance(
                      context,
                      play: playEntrance,
                      delay: const Duration(milliseconds: 135),
                    ),

                    if (!dataIsAssumed) ...[
                      const SizedBox(height: 12),
                      _PhaseScienceLink(
                        phaseInfo: phaseInfo,
                        dayOfCycle: cycleState.dayOfCycle,
                        todayLog: todayLog,
                        colors: colors,
                        isCalibrating: cycleState.isPhaseCalibrating,
                      ).lunaEntrance(
                        context,
                        play: playEntrance,
                        delay: const Duration(milliseconds: 150),
                      ),
                    ],
                  ]),
                ),
              ),
            ],
          ),

          // Status-bar readability fade so scrolled text never collides with clock/icons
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

          const Positioned(
            bottom: 0,
            left: 0,
            right: 0,
            child: LunaBottomNav(currentIndex: 0),
          ),
        ],
      ),
    );
  }

  String _getGreeting() {
    final hour = DateTime.now().hour;
    if (hour < 12) return 'Good morning';
    if (hour < 17) return 'Good afternoon';
    return 'Good evening';
  }

  String _formatDisplayName(String raw) {
    final cleaned = raw.replaceAll(r'\', '').trim();
    if (cleaned.isEmpty) return 'Beautiful';
    if (cleaned == cleaned.toLowerCase()) {
      return '${cleaned[0].toUpperCase()}${cleaned.substring(1)}';
    }
    return cleaned;
  }
}

class _NoCycleHeroCard extends StatelessWidget {
  final PhaseColors colors;
  final String userName;
  const _NoCycleHeroCard({required this.colors, required this.userName});

  @override
  Widget build(BuildContext context) {
    final compact = LunaTokens.isCompactWidth(context);
    final pad = compact ? 18.0 : 22.0;

    return Container(
      padding: EdgeInsets.all(pad),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            colors.surface,
            colors.surface.withValues(alpha: 0.58),
          ],
        ),
        borderRadius: BorderRadius.circular(LunaTokens.radiusHero),
        border: Border.all(
          color: colors.primary.withValues(alpha: 0.22),
          width: 1.1,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: compact ? 62 : 70,
                height: compact ? 62 : 70,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(
                    colors: [
                      colors.primary.withValues(alpha: 0.35),
                      colors.surface,
                    ],
                  ),
                  border: Border.all(color: colors.primary.withValues(alpha: 0.3)),
                ),
                child: Icon(
                  Icons.nights_stay_rounded,
                  size: compact ? 28 : 32,
                  color: colors.accent,
                ),
              ),
              SizedBox(width: compact ? 14 : 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(
                        color: colors.primary.withValues(alpha: 0.18),
                        borderRadius: BorderRadius.circular(LunaTokens.radiusPill),
                        border: Border.all(color: colors.primary.withValues(alpha: 0.28)),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.auto_awesome_rounded, size: 11, color: colors.accent),
                          const SizedBox(width: 5),
                          Flexible(
                            child: Text(
                              'LUNA READY',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: LunaTypography.eyebrow(
                                colors.accent,
                                fontSize: 10,
                                letterSpacing: 0.9,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'No cycle logged yet',
                      style: LunaTypography.cardTitle(
                        colors.onSurface,
                        fontSize: compact ? 23 : 26,
                        height: 1.08,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Waiting for your period to start',
                      style: LunaTypography.label(
                        colors.onSurface.withValues(alpha: 0.56),
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Container(height: 1, color: colors.onSurface.withValues(alpha: 0.07)),
          const SizedBox(height: 14),
          Text(
            'Luna learns with you',
            style: LunaTypography.cardTitle(colors.onSurface, fontSize: 20),
          ),
          const SizedBox(height: 6),
          Text(
            'Once you log Day 1, Luna maps your hormonal rhythm, daily insights, and pattern memory.',
            style: LunaTypography.body(
              colors.onSurface.withValues(alpha: 0.66),
              fontSize: 13,
              height: 1.48,
            ),
          ),
          const SizedBox(height: 14),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: () => context.push('/log'),
              icon: const Icon(Icons.water_drop_rounded, size: 16),
              label: Text(
                'Log when period starts',
                style: LunaTypography.label(Colors.white, fontSize: 14, fontWeight: FontWeight.w700),
              ),
              style: FilledButton.styleFrom(
                backgroundColor: colors.primary,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 16),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(LunaTokens.radiusButton),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _HeroPhaseCard extends StatelessWidget {
  final CycleState cycleState;
  final PhaseColors colors;
  final bool isCycleLengthUnknown;

  const _HeroPhaseCard({
    required this.cycleState,
    required this.colors,
    required this.isCycleLengthUnknown,
  });

  @override
  Widget build(BuildContext context) {
    final phaseInfo = cycleState.phaseInfo;
    final isCalibrating = cycleState.isPhaseCalibrating;
    final compact = LunaTokens.isCompactWidth(context);
    final pad = compact ? 18.0 : 22.0;
    final moodChips = isCalibrating
        ? const ['observing', 'calibrating', 'logging']
        : phaseInfo.moodWords;

    return Container(
      padding: EdgeInsets.all(pad),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            colors.surface,
            colors.surface.withValues(alpha: 0.56),
          ],
        ),
        borderRadius: BorderRadius.circular(LunaTokens.radiusHero),
        border: Border.all(
          color: colors.primary.withValues(alpha: 0.22),
          width: 1.1,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              PhaseOrb(
                phase: cycleState.phase,
                dayNumber: cycleState.dayOfCycle,
                size: compact ? 68 : 78,
              ),
              SizedBox(width: compact ? 14 : 18),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(
                        color: colors.primary.withValues(alpha: 0.18),
                        borderRadius: BorderRadius.circular(LunaTokens.radiusPill),
                        border: Border.all(color: colors.primary.withValues(alpha: 0.24)),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            isCalibrating ? Icons.nights_stay_rounded : Icons.water_drop_rounded,
                            size: 11,
                            color: colors.accent,
                          ),
                          const SizedBox(width: 5),
                          Flexible(
                            child: Text(
                              isCalibrating
                                  ? 'CALIBRATING RHYTHM'
                                  : phaseInfo.name.toUpperCase(),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: LunaTypography.eyebrow(
                                colors.accent,
                                fontSize: 10,
                                letterSpacing: 0.9,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Day ${cycleState.dayOfCycle}',
                      style: LunaTypography.displaySerif(
                        colors.onSurface,
                        fontSize: compact ? 30 : 34,
                        height: 1.0,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      cycleState.isEstimate &&
                              cycleState.phase == CyclePhase.menstrual
                          ? (isCycleLengthUnknown
                              ? 'Baseline calibrating · Still bleeding?'
                              : 'Estimated · Still bleeding?')
                          : isCycleLengthUnknown ||
                                  cycleState.nextPeriodDate == null
                              ? 'Baseline calibrating · learning your rhythm'
                              : cycleState.daysUntilNextPeriod > 0
                                  ? cycleState.daysUntilNextPeriod == 1
                                      ? '1 day until next period'
                                      : '${cycleState.daysUntilNextPeriod} days until next period'
                                  : cycleState.daysUntilNextPeriod == 0
                                      ? 'Period expected today'
                                      : (-cycleState.daysUntilNextPeriod <= 5
                                          ? '${-cycleState.daysUntilNextPeriod}d past typical date'
                                          : 'Cycle day ${cycleState.dayOfCycle}'),
                      style: LunaTypography.label(
                        colors.onSurface.withValues(alpha: 0.56),
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),

          const SizedBox(height: 16),
          Container(height: 1, color: colors.onSurface.withValues(alpha: 0.08)),
          const SizedBox(height: 14),

          Text(
            isCalibrating ? 'Learning your unique rhythm' : phaseInfo.tagline,
            style: LunaTypography.cardTitle(
              colors.onSurface,
              fontSize: compact ? 19.5 : 21,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),

          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: moodChips
                .map(
                  (w) => Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: colors.primary.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(LunaTokens.radiusPill),
                    ),
                    child: Text(
                      w,
                      style: LunaTypography.label(
                        colors.accent.withValues(alpha: 0.92),
                        fontSize: 11,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                )
                .toList(),
          ),

          const SizedBox(height: 12),

          Text(
            isCalibrating
                ? 'Log your patterns so Luna can map your real cycle'
                : phaseInfo.greetingPrefix,
            style: LunaTypography.body(
              colors.onSurface.withValues(alpha: 0.54),
              fontSize: 12.5,
              height: 1.35,
            ).copyWith(fontStyle: FontStyle.italic),
          ),
        ],
      ),
    );
  }
}

class _ComfortBanner extends StatelessWidget {
  final PhaseColors colors;
  const _ComfortBanner({required this.colors});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () => context.push('/comfort'),
        borderRadius: BorderRadius.circular(LunaTokens.radiusCard),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: [
                colors.primary.withValues(alpha: 0.2),
                colors.secondary.withValues(alpha: 0.1),
              ],
            ),
            borderRadius: BorderRadius.circular(LunaTokens.radiusCard),
            border: Border.all(color: colors.primary.withValues(alpha: 0.26)),
          ),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: colors.primary.withValues(alpha: 0.18),
                  border: Border.all(color: colors.accent.withValues(alpha: 0.28)),
                ),
                child: Icon(
                  Icons.favorite_outline_rounded,
                  size: 19,
                  color: colors.accent,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Feeling rough today?',
                      style: LunaTypography.label(
                        colors.onSurface,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Open comfort mode for a gentle lift',
                      style: LunaTypography.label(
                        colors.onSurface.withValues(alpha: 0.6),
                        fontSize: 12,
                        fontWeight: FontWeight.w400,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(
                Icons.arrow_forward_ios_rounded,
                size: 13,
                color: colors.onSurface.withValues(alpha: 0.5),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _NutritionGuideRow extends StatelessWidget {
  final PhaseColors colors;
  final String dietPreference;
  const _NutritionGuideRow({
    required this.colors,
    required this.dietPreference,
  });

  String _dietLabel(String pref) {
    switch (pref) {
      case 'veg':
        return 'Veg';
      case 'vegan':
        return 'Vegan';
      case 'egg':
        return 'Eggetarian';
      case 'non_veg':
        return 'Non-Veg';
      default:
        return 'Your diet';
    }
  }

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () => CycleNutritionSheet.show(context),
        borderRadius: BorderRadius.circular(18),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
          decoration: LunaTokens.cardSurface(
            colors,
            borderColor: colors.onSurface.withValues(alpha: 0.06),
            radius: 18,
          ).copyWith(
            color: colors.surface.withValues(alpha: 0.45),
          ),
          child: Row(
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(11),
                  color: colors.primary.withValues(alpha: 0.1),
                  border: Border.all(color: colors.primary.withValues(alpha: 0.16)),
                ),
                child: Icon(
                  Icons.restaurant_menu_rounded,
                  size: 16,
                  color: colors.accent.withValues(alpha: 0.8),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'What should I eat today?',
                      style: LunaTypography.label(
                        colors.onSurface.withValues(alpha: 0.88),
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Craving & meal guide · ${_dietLabel(dietPreference)}',
                      style: LunaTypography.label(
                        colors.onSurface.withValues(alpha: 0.52),
                        fontSize: 11.5,
                        fontWeight: FontWeight.w400,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(
                Icons.arrow_forward_ios_rounded,
                size: 12,
                color: colors.onSurface.withValues(alpha: 0.4),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _QuickActionsRow extends ConsumerWidget {
  final PhaseColors colors;
  const _QuickActionsRow({required this.colors});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final todayLog = ref.watch(todayLogProvider);
    final isLogged = todayLog != null && todayLog.hasBiomarkerData;
    final compact = LunaTokens.isCompactWidth(context);
    final largeText = LunaTokens.isLargeText(context);
    final useStackedRows =
        largeText || MediaQuery.sizeOf(context).width < 310;

    final actions = [
      _ActionItem(
        icon: Icons.auto_awesome_rounded,
        label: 'Talk to Luna',
        sublabel: (compact && !useStackedRows) ? 'Companion' : 'AI companion',
        accentColor: colors.accent,
        isPrimary: true,
        onTap: () => context.push('/luna'),
      ),
      _ActionItem(
        icon: isLogged ? Icons.check_circle_rounded : Icons.edit_note_rounded,
        label: isLogged ? 'Logged' : 'Log Today',
        sublabel: isLogged
            ? 'Done today'
            : ((compact && !useStackedRows) ? 'Check-in' : 'Daily check-in'),
        accentColor: isLogged ? const Color(0xFF4CAF87) : colors.primary,
        isPrimary: false,
        onTap: () => context.push('/log'),
      ),
    ];

    if (useStackedRows) {
      return Column(
        children: [
          for (int i = 0; i < actions.length; i++) ...[
            Material(
              color: Colors.transparent,
              child: InkWell(
                onTap: actions[i].onTap,
                borderRadius: BorderRadius.circular(18),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 12,
                  ),
                  decoration: BoxDecoration(
                    color: actions[i].isPrimary
                        ? colors.primary.withValues(alpha: 0.16)
                        : colors.surface.withValues(alpha: 0.72),
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(
                      color: actions[i].isPrimary
                          ? colors.primary.withValues(alpha: 0.34)
                          : colors.onSurface.withValues(alpha: 0.08),
                      width: 1.1,
                    ),
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 38,
                        height: 38,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: actions[i].accentColor.withValues(alpha: 0.15),
                          border: Border.all(
                            color:
                                actions[i].accentColor.withValues(alpha: 0.28),
                          ),
                        ),
                        child: Icon(
                          actions[i].icon,
                          size: 18,
                          color: actions[i].accentColor,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              actions[i].label,
                              style: LunaTypography.label(
                                colors.onSurface,
                                fontSize: 13.5,
                                fontWeight: FontWeight.w700,
                                height: 1.2,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              actions[i].sublabel,
                              style: LunaTypography.body(
                                colors.onSurface.withValues(alpha: 0.65),
                                fontSize: 12,
                                height: 1.3,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Icon(
                        Icons.chevron_right_rounded,
                        size: 20,
                        color: colors.onSurface.withValues(alpha: 0.42),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (i < actions.length - 1) const SizedBox(height: 8),
          ],
        ],
      );
    }

    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: actions.map((a) {
          return Expanded(
            child: Padding(
              padding: EdgeInsets.only(right: actions.last == a ? 0 : (compact ? 8 : 10)),
              child: Material(
                color: Colors.transparent,
                child: InkWell(
                  onTap: a.onTap,
                  borderRadius: BorderRadius.circular(20),
                  child: Container(
                    constraints: const BoxConstraints(minHeight: 84),
                    padding: EdgeInsets.symmetric(
                      vertical: 12,
                      horizontal: compact ? 6 : 8,
                    ),
                    decoration: BoxDecoration(
                      color: a.isPrimary
                          ? colors.primary.withValues(alpha: 0.16)
                          : colors.surface.withValues(alpha: 0.72),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(
                        color: a.isPrimary
                            ? colors.primary.withValues(alpha: 0.34)
                            : colors.onSurface.withValues(alpha: 0.08),
                        width: 1.1,
                      ),
                    ),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Container(
                          width: 34,
                          height: 34,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: a.accentColor.withValues(alpha: 0.15),
                            border: Border.all(
                              color: a.accentColor.withValues(alpha: 0.28),
                            ),
                          ),
                          child: Icon(a.icon, size: 17, color: a.accentColor),
                        ),
                        const SizedBox(height: 7),
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            a.label,
                            maxLines: 1,
                            textAlign: TextAlign.center,
                            style: LunaTypography.label(
                              colors.onSurface,
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              height: 1.15,
                            ),
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          a.sublabel,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                          style: LunaTypography.label(
                            colors.onSurface.withValues(alpha: 0.56),
                            fontSize: 10.5,
                            fontWeight: FontWeight.w500,
                            height: 1.18,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
        }).toList(),
      ),
    );
  }
}

class _ActionItem {
  final IconData icon;
  final String label;
  final String sublabel;
  final Color accentColor;
  final bool isPrimary;
  final VoidCallback onTap;

  const _ActionItem({
    required this.icon,
    required this.label,
    required this.sublabel,
    required this.accentColor,
    this.isPrimary = false,
    required this.onTap,
  });
}

class _ResumeChatCard extends StatelessWidget {
  final PhaseColors colors;
  const _ResumeChatCard({required this.colors});

  @override
  Widget build(BuildContext context) {
    final preview = ChatHistoryService.getResumablePreview(
      StorageService.getLastChatSession(),
    );
    if (preview == null) return const SizedBox.shrink();

    String lastSnippet = preview.snippet;
    final snippetChars = lastSnippet.characters;
    if (snippetChars.length > 70) {
      lastSnippet = '${snippetChars.take(67)}...';
    }

    final diff = DateTime.now().difference(preview.lastTime);
    String timeLabel;
    if (diff.inMinutes < 60 && diff.inMinutes >= 0) {
      timeLabel = diff.inMinutes <= 1 ? 'Just now' : '${diff.inMinutes}m ago';
    } else if (diff.inHours < 24 && diff.inHours >= 0) {
      timeLabel = '${diff.inHours}h ago';
    } else {
      timeLabel = preview.dateLabel;
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: () => context.push('/luna?resume=true'),
          borderRadius: BorderRadius.circular(20),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
            decoration: LunaTokens.cardSurface(
              colors,
              borderColor: colors.primary.withValues(alpha: 0.22),
              radius: 20,
            ),
            child: Row(
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: RadialGradient(
                      colors: [
                        colors.primary.withValues(alpha: 0.85),
                        colors.secondary.withValues(alpha: 0.45),
                      ],
                    ),
                  ),
                  child: const Icon(
                    Icons.nights_stay_rounded,
                    size: 17,
                    color: Colors.white,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              'Continue conversation',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: LunaTypography.label(
                                colors.onSurface,
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            timeLabel,
                            style: LunaTypography.label(
                              colors.accent.withValues(alpha: 0.82),
                              fontSize: 11,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 3),
                      Text(
                        '"$lastSnippet"',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: LunaTypography.label(
                          colors.onSurface.withValues(alpha: 0.6),
                          fontSize: 12,
                          fontWeight: FontWeight.w400,
                        ).copyWith(fontStyle: FontStyle.italic),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Icon(
                  Icons.arrow_forward_ios_rounded,
                  size: 13,
                  color: colors.onSurface.withValues(alpha: 0.45),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PhaseScienceLink extends StatelessWidget {
  final PhaseInfo phaseInfo;
  final int dayOfCycle;
  final LogEntry? todayLog;
  final PhaseColors colors;
  final bool isCalibrating;
  const _PhaseScienceLink({
    required this.phaseInfo,
    required this.dayOfCycle,
    this.todayLog,
    required this.colors,
    this.isCalibrating = false,
  });

  String _dailyLearnReason() {
    if (isCalibrating) {
      return 'Why Luna waits before calling later phases';
    }
    final log = todayLog;
    if ((log?.cramps != null && log!.cramps != CrampLevel.none) ||
        (log?.symptoms.any((s) => s.toLowerCase().contains('cramp')) ??
            false)) {
      return 'Why cramps peak early and warmth eases them';
    }
    if (log?.sleepQuality == SleepQuality.poor) {
      return 'Why body temperature shifts can lighten sleep';
    }
    if (log?.symptoms.any((s) => s.toLowerCase().contains('headache')) ??
        false) {
      return 'How hormone drops affect cycle headaches';
    }
    switch (phaseInfo.phase) {
      case CyclePhase.menstrual:
        return dayOfCycle > 0
            ? 'Why Day $dayOfCycle energy often drops physically'
            : 'What happens in your body during bleeding';
      case CyclePhase.follicular:
        return 'Why mental clarity often lifts after bleeding';
      case CyclePhase.ovulatory:
        return 'What estrogen and LH actually shift mid-cycle';
      case CyclePhase.earlyLuteal:
        return 'Why warmth and slower digestion follow ovulation';
      case CyclePhase.lateLuteal:
        return 'Why emotional sensitivity sharpens pre-bleed';
    }
  }

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () => context.push('/knowledge'),
        borderRadius: BorderRadius.circular(18),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
          decoration: LunaTokens.cardSurface(
            colors,
            borderColor: colors.accent.withValues(alpha: 0.12),
            radius: 18,
          ).copyWith(
            color: colors.surface.withValues(alpha: 0.45),
          ),
          child: Row(
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(11),
                  color: colors.accent.withValues(alpha: 0.1),
                  border: Border.all(color: colors.accent.withValues(alpha: 0.2)),
                ),
                child: Icon(
                  Icons.science_outlined,
                  size: 16,
                  color: colors.accent,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            isCalibrating
                                ? 'Today in Learn · Calibrating'
                                : 'Body science · ${phaseInfo.name}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: LunaTypography.label(
                              colors.onSurface.withValues(alpha: 0.88),
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      _dailyLearnReason(),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: LunaTypography.label(
                        colors.onSurface.withValues(alpha: 0.56),
                        fontSize: 11.5,
                        fontWeight: FontWeight.w400,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Icon(
                Icons.arrow_forward_ios_rounded,
                size: 12,
                color: colors.onSurface.withValues(alpha: 0.4),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
