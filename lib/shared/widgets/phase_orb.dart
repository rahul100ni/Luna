import 'package:flutter/material.dart';
import '../../core/constants/phase_constants.dart';
import '../../core/theme/luna_tokens.dart';

class PhaseOrb extends StatefulWidget {
  final CyclePhase phase;
  final int dayNumber;
  final double size;

  const PhaseOrb({
    super.key,
    required this.phase,
    required this.dayNumber,
    this.size = 80,
  });

  @override
  State<PhaseOrb> createState() => _PhaseOrbState();
}

class _PhaseOrbState extends State<PhaseOrb>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  late Animation<double> _pulse;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 3),
    )..repeat(reverse: true);
    _pulse = Tween<double>(begin: 0.95, end: 1.05)
        .animate(CurvedAnimation(parent: _controller, curve: Curves.easeInOut));
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final info = PhaseConstants.getPhaseInfo(widget.phase);
    final colors = info.colors;

    return Semantics(
      label: widget.dayNumber > 0
          ? 'Cycle day ${widget.dayNumber}, ${info.name} phase'
          : '${info.name} phase',
      child: AnimatedBuilder(
        animation: _pulse,
        builder: (context, child) {
          return Transform.scale(
            scale: _pulse.value,
            child: Container(
              width: widget.size,
              height: widget.size,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: RadialGradient(
                  center: const Alignment(-0.3, -0.3),
                  radius: 0.85,
                  colors: [
                    colors.primary.withValues(alpha: 0.92),
                    colors.secondary.withValues(alpha: 0.62),
                    colors.background.withValues(alpha: 0.35),
                  ],
                ),
                boxShadow: [
                  BoxShadow(
                    color: colors.primary.withValues(alpha: 0.38),
                    blurRadius: 18 + (_pulse.value * 10),
                    spreadRadius: 2,
                  ),
                ],
              ),
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.all(6),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        if (widget.dayNumber > 0) ...[
                          Text(
                            '${widget.dayNumber}',
                            style: LunaTypography.displaySerif(
                              Colors.white,
                              fontSize: widget.size * 0.34,
                              fontWeight: FontWeight.w700,
                              height: 0.95,
                            ),
                          ),
                          const SizedBox(height: 1),
                          Text(
                            'day',
                            style: LunaTypography.label(
                              Colors.white.withValues(alpha: 0.72),
                              fontSize: (widget.size * 0.135).clamp(10.0, 14.0),
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ] else ...[
                          Text(
                            info.emoji,
                            style: TextStyle(fontSize: widget.size * 0.38),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
