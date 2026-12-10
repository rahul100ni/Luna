import 'dart:math';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../core/constants/phase_constants.dart';
import '../../core/providers/theme_provider.dart';
import '../../core/theme/luna_tokens.dart';

class ComfortScreen extends ConsumerStatefulWidget {
  const ComfortScreen({super.key});

  @override
  ConsumerState<ComfortScreen> createState() => _ComfortScreenState();
}

class _ComfortScreenState extends ConsumerState<ComfortScreen>
    with TickerProviderStateMixin {
  late AnimationController _spinController;
  late AnimationController _resultController;
  late AnimationController _pulseController;
  bool _spinning = false;
  bool _hasResult = false;
  int _resultIndex = 0;
  late String _affirmation;

  static const List<Map<String, dynamic>> _slots = [
    {
      'icon': Icons.cookie_outlined,
      'title': 'Chocolate Therapy',
      'tag': 'Science-backed',
      'color': Color(0xFFC88A65),
      'message':
          'You deserve every bite right now. Dark chocolate is rich in magnesium, which naturally dips before your period, and supports gentle serotonin release. Your body knew what it was asking for.',
    },
    {
      'icon': Icons.favorite_outline_rounded,
      'title': 'A Gentle Reminder',
      'tag': 'Just for you',
      'color': Color(0xFFE08A8A),
      'message':
          'You are showing up for yourself today, and that matters deeply. Getting through a heavy day gently says far more than pushing past empty.',
    },
    {
      'icon': Icons.spa_outlined,
      'title': 'Warm Soak Ritual',
      'tag': 'Self-care ritual',
      'color': Color(0xFF7CA7D9),
      'message':
          'Tonight\'s plan: fill a warm shower or bath at a comfortable temperature. Add something calming to breathe in, cue a soft playlist, and give yourself thirty unhurried minutes.',
    },
    {
      'icon': Icons.movie_outlined,
      'title': 'Comfort Watch Night',
      'tag': 'Unwind',
      'color': Color(0xFF9C86C9),
      'message':
          'Tonight belongs to an easy comfort watch. Skip intense thrillers or heavy endings and let yourself settle into warmth with zero guilt.',
    },
    {
      'icon': Icons.auto_awesome_outlined,
      'title': 'Quiet Strength',
      'tag': 'Affirmation',
      'color': Color(0xFFD6B46A),
      'message':
          'Not every day is high-output, and quiet conservation is still progress. Taking care of yourself on slow days is real resilience.',
    },
    {
      'icon': Icons.local_cafe_outlined,
      'title': 'Warm Nourishment Pass',
      'tag': 'Biological care',
      'color': Color(0xFFD9847A),
      'message':
          'Your brain uses steady carbohydrates to synthesize serotonin when hormones dip. Honoring a warm, comforting meal right now is physiology, not a flaw.',
    },
    {
      'icon': Icons.headphones_outlined,
      'title': 'Sound Sanctuary',
      'tag': 'Nervous system',
      'color': Color(0xFF6CB595),
      'message':
          'Slow soundscapes directly soften sympathetic nervous system arousal. Put on tracks that match your mood or gently steadies your breath, close your eyes, and rest.',
    },
    {
      'icon': Icons.volunteer_activism_outlined,
      'title': 'Soft Landing',
      'tag': 'With care',
      'color': Color(0xFFB394E2),
      'message':
          'You do not have to explain how tired you feel today. Let the edges soften a little, ask less of yourself tonight, and take this hour slowly.',
    },
  ];

  @override
  void initState() {
    super.initState();
    _spinController = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 2500));
    _resultController = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 450));
    _pulseController = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 1500));
    _resultIndex = Random().nextInt(_slots.length);
    _affirmation = PhaseConstants.comfortMessages[
        Random().nextInt(PhaseConstants.comfortMessages.length)];
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (LunaMotion.isReduced(context)) {
      if (_pulseController.isAnimating) {
        _pulseController.stop();
        _pulseController.value = 0.0;
      }
    } else if (!_pulseController.isAnimating) {
      _pulseController.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _spinController.dispose();
    _resultController.dispose();
    _pulseController.dispose();
    super.dispose();
  }

  Future<void> _spin() async {
    if (_spinning) return;
    final reduced = mounted && LunaMotion.isReduced(context);
    setState(() {
      _spinning = !reduced;
      _hasResult = false;
    });
    if (reduced) {
      _resultIndex = Random().nextInt(_slots.length);
      _affirmation = PhaseConstants.comfortMessages[
          Random().nextInt(PhaseConstants.comfortMessages.length)];
      _resultController.value = 1.0;
      if (mounted) {
        setState(() {
          _spinning = false;
          _hasResult = true;
        });
      }
      return;
    }
    _spinController.reset();
    _spinController.forward();
    await Future.delayed(const Duration(milliseconds: 2200));
    _resultIndex = Random().nextInt(_slots.length);
    await Future.delayed(const Duration(milliseconds: 300));
    if (mounted) {
      setState(() {
        _spinning = false;
        _hasResult = true;
        _affirmation = PhaseConstants.comfortMessages[
            Random().nextInt(PhaseConstants.comfortMessages.length)];
      });
      _resultController.reset();
      _resultController.forward();
    }
  }

  @override
  Widget build(BuildContext context) {
    final playEntrance = LunaMotion.claimFirstEntrance(context, 'comfort');
    final colors = ref.watch(phaseColorsProvider);
    final affirmation = _affirmation;

    return Scaffold(
      backgroundColor: colors.background,
      body: Stack(
        children: [
          // Ambient glow
          Positioned(
            top: -80, left: -60,
            child: Container(
              width: 260, height: 260,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: RadialGradient(colors: [colors.primary.withValues(alpha: 0.15), Colors.transparent]),
              ),
            ),
          ),
          Positioned(
            bottom: 120, right: -80,
            child: Container(
              width: 220, height: 220,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: RadialGradient(colors: [colors.secondary.withValues(alpha: 0.12), Colors.transparent]),
              ),
            ),
          ),

          SafeArea(
            child: Column(
              children: [
                // Header
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    LunaTokens.isCompactWidth(context) ? 4 : 8,
                    8,
                    LunaTokens.pageGutter(context),
                    4,
                  ),
                  child: Row(
                    children: [
                      IconButton(
                        icon: Icon(
                          Icons.arrow_back_ios_new_rounded,
                          color: colors.onSurface.withValues(alpha: 0.65),
                          size: 19,
                        ),
                        tooltip: 'Back',
                        onPressed: () {
                          if (context.canPop()) {
                            context.pop();
                          } else {
                            context.go('/home');
                          }
                        },
                      ),
                      Expanded(
                        child: Text(
                          'Comfort Mode',
                          textAlign: TextAlign.center,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: LunaTypography.cardTitle(
                            colors.onSurface,
                            fontSize: LunaTokens.isCompactWidth(context) ? 21 : 23,
                          ),
                        ),
                      ),
                      const SizedBox(width: 44),
                    ],
                  ),
                ),

                Expanded(
                  child: Builder(
                    builder: (context) {
                      final gutter = LunaTokens.pageGutter(context);
                      final pad = LunaTokens.cardPadding(context);
                      final compact = LunaTokens.isCompactWidth(context);
                      return SingleChildScrollView(
                        padding: EdgeInsets.fromLTRB(gutter, 8, gutter, 36),
                        child: Column(
                          children: [
                            // Header card
                            Container(
                              width: double.infinity,
                              padding: EdgeInsets.all(pad),
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  begin: Alignment.topLeft,
                                  end: Alignment.bottomRight,
                                  colors: [
                                    colors.primary.withValues(alpha: 0.16),
                                    colors.surface,
                                  ],
                                ),
                                borderRadius: BorderRadius.circular(LunaTokens.radiusCard),
                                border: Border.all(
                                  color: colors.primary.withValues(alpha: 0.22),
                                ),
                              ),
                              child: Column(
                                children: [
                                  Text(
                                    'When today asks a little more of you',
                                    textAlign: TextAlign.center,
                                    style: LunaTypography.cardTitle(
                                      colors.onSurface,
                                      fontSize: compact ? 19 : 21,
                                    ),
                                  ),
                                  const SizedBox(height: 8),
                                  Text(
                                    'Draw a gentle comfort ritual below to soften the hour and take pressure off today.',
                                    textAlign: TextAlign.center,
                                    style: LunaTypography.body(
                                      colors.onSurface.withValues(alpha: 0.7),
                                      fontSize: 13.5,
                                    ),
                                  ),
                                ],
                              ),
                            ).lunaEntrance(context, play: playEntrance),

                            const SizedBox(height: 20),

                            // 3-tile comfort reel display (adaptive width, no fixed height clip)
                            Container(
                              width: double.infinity,
                              padding: EdgeInsets.symmetric(
                                horizontal: compact ? 12 : 16,
                                vertical: 18,
                              ),
                              decoration: LunaTokens.cardSurface(
                                colors,
                                elevated: true,
                                borderColor: colors.primary.withValues(alpha: 0.24),
                                radius: LunaTokens.radiusHero,
                              ),
                              child: Row(
                                children: List.generate(3, (colIndex) {
                                  return Expanded(
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(horizontal: 5),
                                      child: AnimatedBuilder(
                                        animation: _spinController,
                                        builder: (ctx, child) {
                                          final idx = _spinning
                                              ? ((_spinController.value * _slots.length * 3) +
                                                          colIndex * 0.5)
                                                      .floor() %
                                                  _slots.length
                                              : _resultIndex;
                                          final item = _slots[idx];
                                          final tint = item['color'] as Color;
                                          final icon = item['icon'] as IconData;
                                          final badgeSize = compact ? 52.0 : 58.0;
                                          return Container(
                                            padding: const EdgeInsets.symmetric(vertical: 14),
                                            decoration: BoxDecoration(
                                              color: colors.background.withValues(alpha: 0.45),
                                              borderRadius: BorderRadius.circular(LunaTokens.radiusInset),
                                              border: Border.all(
                                                color: (_hasResult && !_spinning
                                                        ? tint
                                                        : colors.primary)
                                                    .withValues(alpha: 0.22),
                                              ),
                                            ),
                                            child: Center(
                                              child: Container(
                                                width: badgeSize,
                                                height: badgeSize,
                                                decoration: BoxDecoration(
                                                  shape: BoxShape.circle,
                                                  color: tint.withValues(alpha: 0.18),
                                                  border: Border.all(
                                                    color: tint.withValues(alpha: 0.32),
                                                  ),
                                                ),
                                                child: Icon(
                                                  icon,
                                                  size: compact ? 24 : 27,
                                                  color: Color.lerp(tint, Colors.white, 0.35),
                                                ),
                                              ),
                                            ),
                                          );
                                        },
                                      ),
                                    ),
                                  );
                                }),
                              ),
                            ).lunaEntrance(
                              context,
                              play: playEntrance,
                              delay: const Duration(milliseconds: 70),
                            ),

                            const SizedBox(height: 16),

                            // Draw ritual button
                            AnimatedBuilder(
                              animation: _pulseController,
                              builder: (context, child) {
                                return Material(
                                  color: Colors.transparent,
                                  child: InkWell(
                                    onTap: _spinning ? null : _spin,
                                    borderRadius: BorderRadius.circular(LunaTokens.radiusButton),
                                    child: Ink(
                                      width: double.infinity,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 20,
                                        vertical: 16,
                                      ),
                                      decoration: BoxDecoration(
                                        gradient: _spinning
                                            ? LinearGradient(
                                                colors: [colors.surface, colors.surface],
                                              )
                                            : LinearGradient(
                                                colors: [
                                                  colors.primary,
                                                  colors.secondary.withValues(alpha: 0.9),
                                                ],
                                              ),
                                        borderRadius: BorderRadius.circular(LunaTokens.radiusButton),
                                        border: Border.all(
                                          color: _spinning
                                              ? colors.onSurface.withValues(alpha: 0.12)
                                              : colors.primary.withValues(alpha: 0.35),
                                        ),
                                        boxShadow: _spinning
                                            ? const []
                                            : [
                                                BoxShadow(
                                                  color: colors.primary.withValues(
                                                    alpha: 0.25 + _pulseController.value * 0.1,
                                                  ),
                                                  blurRadius: 18 + _pulseController.value * 6,
                                                  offset: const Offset(0, 6),
                                                ),
                                              ],
                                      ),
                                      child: Row(
                                        mainAxisAlignment: MainAxisAlignment.center,
                                        children: [
                                          Icon(
                                            _spinning
                                                ? Icons.hourglass_top_rounded
                                                : Icons.auto_awesome_outlined,
                                            size: 18,
                                            color: _spinning
                                                ? colors.onSurface.withValues(alpha: 0.45)
                                                : Colors.white,
                                          ),
                                          const SizedBox(width: 8),
                                          Flexible(
                                            child: Text(
                                              _spinning
                                                  ? 'Finding a comfort note...'
                                                  : _hasResult
                                                      ? 'Draw another ritual'
                                                      : 'Draw a comfort ritual',
                                              textAlign: TextAlign.center,
                                              maxLines: 2,
                                              overflow: TextOverflow.ellipsis,
                                              style: LunaTypography.body(
                                                _spinning
                                                    ? colors.onSurface.withValues(alpha: 0.45)
                                                    : Colors.white,
                                                fontSize: 15,
                                                fontWeight: FontWeight.w600,
                                                height: 1.25,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                );
                              },
                            ).lunaEntrance(
                              context,
                              play: playEntrance,
                              delay: const Duration(milliseconds: 110),
                            ),

                            const SizedBox(height: 22),

                            // Result card
                            if (_hasResult) ...[
                              AnimatedBuilder(
                                animation: _resultController,
                                builder: (ctx, child) {
                                  final result = _slots[_resultIndex];
                                  final c = result['color'] as Color;
                                  final softAccent = Color.lerp(c, Colors.white, 0.35)!;
                                  return Opacity(
                                    opacity: _resultController.value,
                                    child: Transform.translate(
                                      offset: Offset(0, 20 * (1 - _resultController.value)),
                                      child: Container(
                                        width: double.infinity,
                                        padding: EdgeInsets.all(pad),
                                        decoration: LunaTokens.cardSurface(
                                          colors,
                                          elevated: true,
                                          borderColor: c.withValues(alpha: 0.32),
                                          radius: LunaTokens.radiusCard,
                                        ),
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            Row(
                                              crossAxisAlignment: CrossAxisAlignment.center,
                                              children: [
                                                Container(
                                                  width: 46,
                                                  height: 46,
                                                  decoration: BoxDecoration(
                                                    shape: BoxShape.circle,
                                                    color: c.withValues(alpha: 0.18),
                                                    border: Border.all(
                                                      color: c.withValues(alpha: 0.34),
                                                    ),
                                                  ),
                                                  child: Icon(
                                                    result['icon'] as IconData,
                                                    color: softAccent,
                                                    size: 22,
                                                  ),
                                                ),
                                                const SizedBox(width: 14),
                                                Expanded(
                                                  child: Column(
                                                    crossAxisAlignment: CrossAxisAlignment.start,
                                                    children: [
                                                      Text(
                                                        result['tag'] as String,
                                                        style: LunaTypography.eyebrow(
                                                          softAccent.withValues(alpha: 0.9),
                                                          fontSize: 10.5,
                                                        ),
                                                      ),
                                                      const SizedBox(height: 2),
                                                      Text(
                                                        result['title'] as String,
                                                        style: LunaTypography.cardTitle(
                                                          colors.onSurface,
                                                          fontSize: compact ? 20 : 22,
                                                        ),
                                                      ),
                                                    ],
                                                  ),
                                                ),
                                              ],
                                            ),
                                            const SizedBox(height: 14),
                                            Text(
                                              result['message'] as String,
                                              style: LunaTypography.body(
                                                colors.onSurface.withValues(alpha: 0.84),
                                                fontSize: 14,
                                                height: 1.6,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  );
                                },
                              ),
                              const SizedBox(height: 18),
                            ],

                            // Affirmation
                            Container(
                              width: double.infinity,
                              padding: EdgeInsets.all(pad),
                              decoration: LunaTokens.cardSurface(
                                colors,
                                radius: LunaTokens.radiusCard,
                              ),
                              child: Column(
                                children: [
                                  Container(
                                    width: 38,
                                    height: 38,
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      color: colors.primary.withValues(alpha: 0.14),
                                    ),
                                    child: Icon(
                                      Icons.favorite_outline_rounded,
                                      size: 19,
                                      color: colors.primary,
                                    ),
                                  ),
                                  const SizedBox(height: 12),
                                  Text(
                                    affirmation,
                                    textAlign: TextAlign.center,
                                    style: LunaTypography.displaySerif(
                                      colors.onSurface,
                                      fontSize: compact ? 17 : 18.5,
                                      fontWeight: FontWeight.w500,
                                      height: 1.5,
                                      letterSpacing: 0,
                                    ).copyWith(fontStyle: FontStyle.italic),
                                  ),
                                ],
                              ),
                            ).lunaEntrance(
                              context,
                              play: playEntrance,
                              delay: const Duration(milliseconds: 150),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
