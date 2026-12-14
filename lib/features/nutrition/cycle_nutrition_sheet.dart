import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/constants/phase_constants.dart';
import '../../core/providers/cycle_provider.dart';
import '../../core/providers/theme_provider.dart';
import '../../core/services/deepseek_service.dart';
import '../../core/services/storage_service.dart';
import '../../core/services/cloud_ground_truth_service.dart';
import '../../core/theme/luna_tokens.dart';

class CycleNutritionSheet extends ConsumerStatefulWidget {
  const CycleNutritionSheet({super.key});

  static Future<void> show(BuildContext context) {
    return showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => const CycleNutritionSheet(),
    );
  }

  @override
  ConsumerState<CycleNutritionSheet> createState() =>
      _CycleNutritionSheetState();
}

class _CycleNutritionSheetState extends ConsumerState<CycleNutritionSheet> {
  late String _selectedDiet;
  String _selectedCraving = 'fast_food';
  bool _isLoading = false;
  NutritionPrescription? _prescription;

  int _loadingMsgIndex = 0;
  int _variation = 0;
  int? _expandedMealIndex;
  Timer? _loadingTimer;

  static const _loadingMessages = [
    'Matching your craving...',
    'Checking your dietary preference...',
    'Picking balanced meal ideas...',
    'Pulling ingredients together...',
  ];

  static const List<Map<String, dynamic>> _diets = [
    {'id': 'veg', 'label': 'Pure Veg', 'icon': Icons.eco_outlined},
    {'id': 'vegan', 'label': 'Vegan', 'icon': Icons.spa_outlined},
    {'id': 'egg', 'label': 'Eggetarian', 'icon': Icons.egg_outlined},
    {'id': 'non_veg', 'label': 'Non-Veg', 'icon': Icons.set_meal_outlined},
  ];

  static const List<Map<String, dynamic>> _cravings = [
    {'id': 'fast_food', 'label': 'Fast Food', 'icon': Icons.fastfood_outlined, 'desc': 'Burgers, fries, pizza'},
    {'id': 'warm_soupy', 'label': 'Warm & Soupy', 'icon': Icons.soup_kitchen_outlined, 'desc': 'Ramen, stews, warm dal'},
    {'id': 'fresh_salad', 'label': 'Fresh & Crisp', 'icon': Icons.eco_outlined, 'desc': 'Bowls, wraps, salads'},
    {'id': 'sweet_treat', 'label': 'Sweet Tooth', 'icon': Icons.cookie_outlined, 'desc': 'Chocolate, desserts'},
    {'id': 'home_cooked', 'label': 'Home-Cooked', 'icon': Icons.dinner_dining_outlined, 'desc': 'Hearty balanced meal'},
    {'id': 'quick_snack', 'label': 'Quick & Lazy', 'icon': Icons.bolt_rounded, 'desc': 'Under 5 min prep'},
  ];

  @override
  void initState() {
    super.initState();
    _selectedDiet = StorageService.dietPreference;
  }

  @override
  void dispose() {
    _loadingTimer?.cancel();
    super.dispose();
  }

  Future<void> _fetchAdvice({bool resetVariation = false}) async {
    if (resetVariation) {
      _variation = 0;
    }
    setState(() {
      _isLoading = true;
      _loadingMsgIndex = 0;
      _expandedMealIndex = null;
    });

    _loadingTimer?.cancel();
    _loadingTimer = Timer.periodic(const Duration(milliseconds: 1400), (timer) {
      if (!mounted) return;
      setState(() {
        _loadingMsgIndex = (_loadingMsgIndex + 1) % _loadingMessages.length;
      });
    });

    final profile = ref.read(profileProvider);
    final cycleState = ref.read(cycleStateProvider);
    final hasAnchor = ref.read(hasCycleAnchorProvider);
    final todayLog = ref.read(todayLogProvider);
    final currentPhase = ref.read(currentPhaseProvider);
    final patternProfile = ref.read(patternProfileProvider);

    final isCalibrating = cycleState?.isPhaseCalibrating ?? false;
    final hasCycleAnchor =
        hasAnchor && (cycleState?.isAnchored ?? false) && (cycleState?.dayOfCycle ?? 0) > 0;

    final generation = StorageService.storageGeneration;
    final requestedDiet = _selectedDiet;
    final variation = _variation;
    final advice = await DeepSeekService.getCycleNutritionAdvice(
      userName: profile?.name ?? 'Beautiful',
      hasCycleAnchor: hasCycleAnchor,
      phase: currentPhase,
      dayOfCycle: cycleState?.dayOfCycle ?? 0,
      cycleLength: profile?.averageCycleLength ?? 28,
      dietType: _selectedDiet,
      cravingVibe: _selectedCraving,
      mood: todayLog?.mood,
      symptoms: todayLog?.symptoms,
      patternProfile: patternProfile,
      isPhaseCalibrating: isCalibrating,
      variation: _variation,
    );

    if (generation != StorageService.storageGeneration ||
        _selectedDiet != requestedDiet ||
        _variation != variation) {
      return;
    }
    _loadingTimer?.cancel();

    if (mounted) {
      setState(() {
        _isLoading = false;
        _prescription = advice;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = ref.watch(phaseColorsProvider);
    final cycleState = ref.watch(cycleStateProvider);
    final hasAnchor = ref.watch(hasCycleAnchorProvider);
    final isCalibrating = cycleState?.isPhaseCalibrating ?? false;
    final hasCycleAnchor =
        hasAnchor && (cycleState?.isAnchored ?? false) && (cycleState?.dayOfCycle ?? 0) > 0;

    final compact = LunaTokens.isCompactWidth(context);
    final maxH = MediaQuery.sizeOf(context).height * (compact ? 0.92 : 0.88);
    return Container(
      height: maxH,
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(LunaTokens.radiusHero)),
        border: Border.all(color: colors.primary.withValues(alpha: 0.22), width: 1.2),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.45),
            blurRadius: 28,
            spreadRadius: 8,
          ),
        ],
      ),
      child: SafeArea(
        top: false,
        child: Column(
          children: [
            // Drag handle
            Center(
              child: Container(
                margin: const EdgeInsets.only(top: 12, bottom: 6),
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: colors.onSurface.withValues(alpha: 0.22),
                  borderRadius: BorderRadius.circular(LunaTokens.radiusPill),
                ),
              ),
            ),

            // Header
            Padding(
              padding: EdgeInsets.fromLTRB(
                LunaTokens.pageGutter(context),
                6,
                LunaTokens.pageGutter(context) - 8,
                10,
              ),
              child: Row(
                children: [
                  Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: colors.primary.withValues(alpha: 0.16),
                      shape: BoxShape.circle,
                      border: Border.all(color: colors.primary.withValues(alpha: 0.25)),
                    ),
                    child: Icon(
                      Icons.restaurant_menu_rounded,
                      color: colors.accent,
                      size: 19,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'What Should I Eat Today?',
                          style: LunaTypography.cardTitle(
                            colors.onSurface,
                            fontSize: compact ? 20 : 22,
                          ),
                        ),
                        const SizedBox(height: 1),
                        Text(
                          !hasCycleAnchor
                              ? 'Cycle Blueprint · Nutritional Alignment'
                              : isCalibrating
                                  ? 'Day ${cycleState?.dayOfCycle ?? ''} · Baseline Calibrating'
                                  : 'Day ${cycleState?.dayOfCycle ?? ''} · Metabolic Sync',
                          style: LunaTypography.label(
                            colors.accent,
                            fontSize: 11.5,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    icon: Icon(
                      Icons.close_rounded,
                      color: colors.onSurface.withValues(alpha: 0.5),
                      size: 21,
                    ),
                    tooltip: 'Close',
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),

            Divider(height: 1, thickness: 1, color: colors.onSurface.withValues(alpha: 0.08)),

            // Body
            Expanded(
              child: _isLoading
                  ? _buildLoadingState(colors)
                  : _prescription != null
                      ? _buildResultsState(colors)
                      : _buildSelectorState(colors),
            ),
          ],
        ),
      ),
    );
  }

  // ── Step 1: Diet and Craving Selection ─────────────────────────────────────────
  Widget _buildSelectorState(PhaseColors colors) {
    final gutter = LunaTokens.pageGutter(context);
    final compact = LunaTokens.isCompactWidth(context);
    final largeText = LunaTokens.isLargeText(context);
    final singleCol = MediaQuery.sizeOf(context).width < 340 || largeText;

    return Column(
      children: [
        Expanded(
          child: ListView(
            key: const ValueKey('nutrition-selector-list'),
            padding: EdgeInsets.fromLTRB(gutter, 16, gutter, 16),
            children: [
        // Intro banner
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: colors.primary.withValues(alpha: 0.1),
            borderRadius: BorderRadius.circular(LunaTokens.radiusInset),
            border: Border.all(color: colors.primary.withValues(alpha: 0.22)),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: colors.primary.withValues(alpha: 0.16),
                ),
                child: Icon(Icons.biotech_rounded, color: colors.accent, size: 18),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  'Luna pairs what you are craving with satisfying, cycle-aware meals tailored to your diet.',
                  style: LunaTypography.body(
                    colors.onSurface.withValues(alpha: 0.82),
                    fontSize: 12.5,
                    height: 1.45,
                  ),
                ),
              ),
            ],
          ),
        ),

        const SizedBox(height: 20),

        // Section 1: Dietary Preference
        Text(
          'YOUR DIETARY PREFERENCE',
          style: LunaTypography.eyebrow(colors.accent, fontSize: 10.5),
        ),
        const SizedBox(height: 10),
        if (singleCol)
          Column(
            children: [
              for (int i = 0; i < _diets.length; i++) ...[
                _buildDietOption(_diets[i], colors, expanded: false),
                if (i < _diets.length - 1) const SizedBox(height: 8),
              ],
            ],
          )
        else
          Column(
            children: [
              Row(
                children: [
                  _buildDietOption(_diets[0], colors),
                  const SizedBox(width: 10),
                  _buildDietOption(_diets[1], colors),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  _buildDietOption(_diets[2], colors),
                  const SizedBox(width: 10),
                  _buildDietOption(_diets[3], colors),
                ],
              ),
            ],
          ),

        const SizedBox(height: 22),

        // Section 2: What are you in the mood for?
        Text(
          'WHAT DO YOU FEEL LIKE HAVING?',
          style: LunaTypography.eyebrow(colors.accent, fontSize: 10.5),
        ),
        const SizedBox(height: 12),

        // Adaptive intrinsic craving cards (zero aspect-ratio clipping on 1.5x or 320dp)
        if (singleCol)
          Column(
            children: [
              for (int i = 0; i < _cravings.length; i++) ...[
                _buildCravingTile(_cravings[i], colors, compact),
                if (i < _cravings.length - 1) const SizedBox(height: 10),
              ],
            ],
          )
        else
          Column(
            children: [
              for (int i = 0; i < _cravings.length; i += 2) ...[
                IntrinsicHeight(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(child: _buildCravingTile(_cravings[i], colors, compact)),
                      const SizedBox(width: 10),
                      if (i + 1 < _cravings.length)
                        Expanded(child: _buildCravingTile(_cravings[i + 1], colors, compact))
                      else
                        const Spacer(),
                    ],
                  ),
                ),
                if (i + 2 < _cravings.length) const SizedBox(height: 10),
              ],
            ],
          ),
            ],
          ),
        ),
        Container(
          width: double.infinity,
          padding: EdgeInsets.fromLTRB(gutter, 10, gutter, 14),
          decoration: BoxDecoration(
            color: colors.surface,
            border: Border(
              top: BorderSide(color: colors.onSurface.withValues(alpha: 0.08)),
            ),
          ),
          child: ElevatedButton(
            onPressed: _fetchAdvice,
            style: ElevatedButton.styleFrom(
              backgroundColor: colors.primary,
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 15),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(LunaTokens.radiusButton),
              ),
              elevation: 0,
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Icon(Icons.auto_awesome_rounded, size: 18),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    'Ask Luna What To Eat ✨',
                    textAlign: TextAlign.center,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: LunaTypography.body(
                      Colors.white,
                      fontSize: 14.5,
                      fontWeight: FontWeight.w600,
                      height: 1.25,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildCravingTile(
    Map<String, dynamic> item,
    PhaseColors colors,
    bool compact,
  ) {
    final id = item['id'] as String;
    final isSelected = _selectedCraving == id;
    final icon = item['icon'] as IconData;

    return Material(
      color: Colors.transparent,
      child: Semantics(
        button: true,
        selected: isSelected,
        label: item['label'] as String,
        child: InkWell(
          onTap: () => setState(() {
            _selectedCraving = id;
            _variation = 0;
          }),
          borderRadius: BorderRadius.circular(LunaTokens.radiusInset),
          child: AnimatedContainer(
            duration: LunaMotion.duration(context, LunaMotion.fast),
            padding: EdgeInsets.symmetric(
              horizontal: compact ? 11 : 13,
              vertical: 12,
            ),
            decoration: BoxDecoration(
              color: isSelected
                  ? colors.primary.withValues(alpha: 0.2)
                  : colors.background.withValues(alpha: 0.45),
              borderRadius: BorderRadius.circular(LunaTokens.radiusInset),
              border: Border.all(
                color: isSelected
                    ? colors.accent
                    : colors.onSurface.withValues(alpha: 0.08),
                width: 1.5,
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: isSelected
                        ? colors.primary.withValues(alpha: 0.24)
                        : colors.onSurface.withValues(alpha: 0.06),
                  ),
                  child: Icon(
                    icon,
                    size: 18,
                    color: isSelected
                        ? colors.accent
                        : colors.onSurface.withValues(alpha: 0.72),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        item['label'] as String,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: LunaTypography.body(
                          isSelected
                              ? colors.onSurface
                              : colors.onSurface.withValues(alpha: 0.86),
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          height: 1.25,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        item['desc'] as String,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: LunaTypography.label(
                          colors.onSurface.withValues(alpha: 0.56),
                          fontSize: 11,
                          fontWeight: FontWeight.w400,
                          height: 1.3,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildDietOption(
    Map<String, dynamic> diet,
    PhaseColors colors, {
    bool expanded = true,
  }) {
    final id = diet['id'] as String;
    final label = diet['label'] as String;
    final icon = diet['icon'] as IconData;
    final isSelected = _selectedDiet == id;

    final tile = Semantics(
      button: true,
      selected: isSelected,
      label: label,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: () {
            setState(() {
              _selectedDiet = id;
              _variation = 0;
            });
            StorageService.setDietPreference(id);
            CloudGroundTruthService.syncIfConnected();
          },
          borderRadius: BorderRadius.circular(14),
          child: AnimatedContainer(
            duration: LunaMotion.duration(context, LunaMotion.fast),
            width: expanded ? null : double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
            decoration: BoxDecoration(
              color: isSelected
                  ? colors.primary.withValues(alpha: 0.2)
                  : colors.background.withValues(alpha: 0.45),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: isSelected ? colors.accent : colors.onSurface.withValues(alpha: 0.08),
                width: 1.5,
              ),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  icon,
                  size: 16,
                  color: isSelected ? colors.accent : colors.onSurface.withValues(alpha: 0.65),
                ),
                const SizedBox(width: 7),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: LunaTypography.label(
                      isSelected ? colors.accent : colors.onSurface.withValues(alpha: 0.78),
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    return expanded ? Expanded(child: tile) : tile;
  }

  // ── Loading Animation ─────────────────────────────────────────────────────────
  Widget _buildLoadingState(PhaseColors colors) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 68,
              height: 68,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: RadialGradient(
                  colors: [colors.primary.withValues(alpha: 0.36), Colors.transparent],
                ),
              ),
              child: Center(
                child: SizedBox(
                  width: 36,
                  height: 36,
                  child: CircularProgressIndicator(
                    strokeWidth: 2.6,
                    valueColor: AlwaysStoppedAnimation<Color>(colors.accent),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 22),
            Text(
              "Consulting Luna's Kitchen",
              textAlign: TextAlign.center,
              style: LunaTypography.cardTitle(colors.onSurface, fontSize: 21),
            ),
            const SizedBox(height: 8),
            AnimatedSwitcher(
              duration: LunaMotion.duration(context, LunaMotion.gentle),
              child: Text(
                _loadingMessages[_loadingMsgIndex],
                key: ValueKey(_loadingMsgIndex),
                textAlign: TextAlign.center,
                style: LunaTypography.body(
                  colors.accent,
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _dietBadgeLabel(String id) {
    for (final d in _diets) {
      if (d['id'] == id) return (d['label'] as String).toUpperCase();
    }
    return id.toUpperCase().replaceAll('_', ' ');
  }

  // ── Step 2: Scannable, Appetizing Meal Ideas ──────────────────────────────
  Widget _buildResultsState(PhaseColors colors) {
    final p = _prescription!;
    final gutter = LunaTokens.pageGutter(context);
    final cardPad = LunaTokens.cardPadding(context);
    final cravingLabel = _cravings.firstWhere(
      (c) => c['id'] == _selectedCraving,
      orElse: () => {'label': _selectedCraving},
    )['label'] as String;
    final meals = p.meals;
    final primaryMeal = p.primaryMeal;
    final alternatives = p.alternatives;

    return ListView(
      key: ValueKey('nutrition-results-list-$_selectedDiet-$_selectedCraving-$_variation'),
      padding: EdgeInsets.fromLTRB(gutter, 14, gutter, 32),
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4.5),
              decoration: BoxDecoration(
                color: colors.accent.withValues(alpha: 0.16),
                borderRadius: BorderRadius.circular(LunaTokens.radiusPill),
              ),
              child: Text(
                _dietBadgeLabel(_selectedDiet),
                style: LunaTypography.eyebrow(colors.accent, fontSize: 10),
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4.5),
              decoration: BoxDecoration(
                color: colors.background.withValues(alpha: 0.45),
                borderRadius: BorderRadius.circular(LunaTokens.radiusPill),
                border: Border.all(color: colors.onSurface.withValues(alpha: 0.08)),
              ),
              child: Text(
                cravingLabel,
                style: LunaTypography.label(
                  colors.onSurface.withValues(alpha: 0.8),
                  fontSize: 11,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ],
        ),
        if (p.headlineNote.isNotEmpty) ...[
          const SizedBox(height: 12),
          Text(
            p.headlineNote,
            style: LunaTypography.body(
              colors.onSurface.withValues(alpha: 0.82),
              fontSize: 13.5,
              height: 1.45,
            ),
          ),
        ],
        const SizedBox(height: 16),

        if (primaryMeal != null)
          _buildMealIdeaCard(
            index: 0,
            meal: primaryMeal,
            isHero: true,
            colors: colors,
            cardPad: cardPad,
          ).lunaEntrance(
            context,
            play: !LunaMotion.isReduced(context),
          )
        else if (meals.isEmpty)
          Container(
            padding: EdgeInsets.all(cardPad),
            decoration: LunaTokens.cardSurface(colors),
            child: Text(
              'Tap Try another idea or pick a different craving to load meal ideas.',
              style: LunaTypography.body(
                colors.onSurface.withValues(alpha: 0.72),
                fontSize: 13,
              ),
            ),
          ),

        if (alternatives.isNotEmpty) ...[
          const SizedBox(height: 18),
          Text(
            'OTHER DISTINCT IDEAS',
            style: LunaTypography.eyebrow(
              colors.onSurface.withValues(alpha: 0.56),
              fontSize: 10,
              letterSpacing: 0.9,
            ),
          ),
          const SizedBox(height: 10),
          for (int i = 0; i < alternatives.length; i++) ...[
            _buildMealIdeaCard(
              index: i + 1,
              meal: alternatives[i],
              isHero: false,
              colors: colors,
              cardPad: cardPad - 2,
            ),
            if (i < alternatives.length - 1) const SizedBox(height: 10),
          ],
        ],

        const SizedBox(height: 20),

        ElevatedButton.icon(
          onPressed: _isLoading
              ? null
              : () {
                  setState(() => _variation++);
                  _fetchAdvice();
                },
          icon: const Icon(Icons.auto_awesome_rounded, size: 17),
          label: const Text('Try another idea'),
          style: ElevatedButton.styleFrom(
            backgroundColor: colors.primary,
            foregroundColor: Colors.white,
            elevation: 0,
            minimumSize: const Size(double.infinity, 48),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(LunaTokens.radiusButton),
            ),
          ),
        ),
        const SizedBox(height: 8),

        Center(
          child: TextButton.icon(
            onPressed: _isLoading
                ? null
                : () => setState(() {
                      _prescription = null;
                      _expandedMealIndex = null;
                    }),
            icon: Icon(Icons.tune_rounded, size: 15, color: colors.accent),
            label: Text(
              'Explore Another Craving',
              style: LunaTypography.label(
                colors.accent,
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildMealIdeaCard({
    required int index,
    required NutritionMealIdea meal,
    required bool isHero,
    required PhaseColors colors,
    required double cardPad,
  }) {
    final isExpanded = _expandedMealIndex == index;
    final hasDetails = meal.ingredients.isNotEmpty ||
        meal.prepSteps.isNotEmpty ||
        meal.deeperNote.isNotEmpty;

    return Semantics(
      button: hasDetails,
      expanded: isExpanded,
      label: meal.name,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(isHero ? 20 : 18),
          onTap: !hasDetails
              ? null
              : () => setState(() {
                    _expandedMealIndex = isExpanded ? null : index;
                  }),
          child: AnimatedSize(
            duration: LunaMotion.duration(context, LunaMotion.standard),
            curve: LunaMotion.easeOut,
            alignment: Alignment.topCenter,
            child: Container(
              padding: EdgeInsets.all(cardPad),
              decoration: isHero
                  ? BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [
                          colors.primary.withValues(alpha: 0.2),
                          colors.background.withValues(alpha: 0.65),
                        ],
                      ),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(
                        color: colors.primary.withValues(alpha: 0.28),
                        width: 1.25,
                      ),
                    )
                  : BoxDecoration(
                      color: colors.background.withValues(alpha: 0.45),
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(
                        color: colors.onSurface.withValues(alpha: 0.08),
                        width: 1.25,
                      ),
                    ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (isHero) ...[
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: colors.primary.withValues(alpha: 0.22),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        'TOP PICK',
                        style: LunaTypography.eyebrow(
                          colors.accent,
                          fontSize: 9.5,
                          letterSpacing: 0.8,
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                  ],
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              meal.name,
                              style: isHero
                                  ? LunaTypography.cardTitle(
                                      colors.onSurface,
                                      fontSize: 19,
                                      height: 1.24,
                                    )
                                  : LunaTypography.label(
                                      colors.onSurface,
                                      fontSize: 14.5,
                                      fontWeight: FontWeight.w600,
                                      height: 1.3,
                                    ),
                            ),
                            if (meal.fitReason.isNotEmpty) ...[
                              const SizedBox(height: 6),
                              Text(
                                meal.fitReason,
                                style: LunaTypography.body(
                                  colors.onSurface.withValues(alpha: 0.74),
                                  fontSize: isHero ? 13 : 12.5,
                                  height: 1.45,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      if (hasDetails) ...[
                        const SizedBox(width: 8),
                        Icon(
                          isExpanded
                              ? Icons.keyboard_arrow_up_rounded
                              : Icons.keyboard_arrow_down_rounded,
                          size: 20,
                          color: colors.accent.withValues(alpha: 0.85),
                        ),
                      ],
                    ],
                  ),
                  if (hasDetails && !isExpanded) ...[
                    const SizedBox(height: 8),
                    Text(
                      'Ingredients & quick prep',
                      style: LunaTypography.label(
                        colors.accent.withValues(alpha: 0.85),
                        fontSize: 11.5,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                  if (isExpanded && hasDetails) ...[
                    const SizedBox(height: 12),
                    Divider(height: 1, color: colors.onSurface.withValues(alpha: 0.08)),
                    if (meal.ingredients.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: meal.ingredients
                            .map((ing) => Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 9, vertical: 4),
                                  decoration: BoxDecoration(
                                    color: colors.onSurface.withValues(alpha: 0.06),
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                  child: Text(
                                    ing,
                                    style: LunaTypography.label(
                                      colors.onSurface.withValues(alpha: 0.82),
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                ))
                            .toList(),
                      ),
                    ],
                    if (meal.prepSteps.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      Text(
                        meal.prepSteps,
                        style: LunaTypography.body(
                          colors.onSurface.withValues(alpha: 0.86),
                          fontSize: 12.5,
                          height: 1.48,
                        ),
                      ),
                    ],
                    if (meal.deeperNote.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Text(
                        meal.deeperNote,
                        style: LunaTypography.body(
                          colors.accent.withValues(alpha: 0.85),
                          fontSize: 12,
                          height: 1.45,
                        ),
                      ),
                    ],
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
