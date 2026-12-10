import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../core/providers/theme_provider.dart';
import '../../core/theme/luna_tokens.dart';

class LunaBottomNav extends ConsumerWidget {
  final int currentIndex;
  const LunaBottomNav({super.key, required this.currentIndex});

  static const _items = [
    _NavItem(
      icon: Icons.home_outlined,
      activeIcon: Icons.home_rounded,
      label: 'Home',
      route: '/home',
    ),
    _NavItem(
      icon: Icons.calendar_today_outlined,
      activeIcon: Icons.calendar_today_rounded,
      label: 'Cycle',
      route: '/calendar',
    ),
    _NavItem(
      icon: Icons.nights_stay_outlined,
      activeIcon: Icons.nights_stay_rounded,
      label: 'Luna',
      route: '/luna',
    ),
    _NavItem(
      icon: Icons.menu_book_outlined,
      activeIcon: Icons.menu_book_rounded,
      label: 'Learn',
      route: '/knowledge',
    ),
    _NavItem(
      icon: Icons.insights_outlined,
      activeIcon: Icons.insights_rounded,
      label: 'Insights',
      route: '/insights',
    ),
  ];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = ref.watch(phaseColorsProvider);
    final compact = LunaTokens.isCompactWidth(context);

    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          stops: const [0.0, 0.36, 1.0],
          colors: [
            colors.background.withValues(alpha: 0),
            colors.background.withValues(alpha: 0.92),
            colors.background,
          ],
        ),
      ),
      padding: EdgeInsets.fromLTRB(compact ? 12 : 16, 26, compact ? 12 : 16, 0),
      child: SafeArea(
        top: false,
        child: Container(
          height: 60,
          margin: const EdgeInsets.only(bottom: 10),
          padding: const EdgeInsets.symmetric(horizontal: 6),
          decoration: BoxDecoration(
            color: colors.surface.withValues(alpha: 0.96),
            borderRadius: BorderRadius.circular(30),
            border: Border.all(
              color: colors.onSurface.withValues(alpha: 0.09),
              width: 1,
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.28),
                blurRadius: 24,
                offset: const Offset(0, 8),
              ),
            ],
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: _items.asMap().entries.map((entry) {
              final i = entry.key;
              final item = entry.value;
              final isActive = currentIndex == i;

              return Expanded(
                flex: isActive ? 3 : 1,
                child: Semantics(
                  button: true,
                  selected: isActive,
                  excludeSemantics: true,
                  label: item.label,
                  child: Material(
                    color: Colors.transparent,
                    child: InkWell(
                      onTap: () {
                        if (!isActive) context.go(item.route);
                      },
                      borderRadius: BorderRadius.circular(24),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 220),
                        curve: Curves.easeOutCubic,
                        constraints: BoxConstraints(
                          minWidth: compact ? 36 : 42,
                          minHeight: 44,
                        ),
                        padding: EdgeInsets.symmetric(
                          horizontal: isActive ? (compact ? 8 : 11) : (compact ? 4 : 8),
                          vertical: 9,
                        ),
                        decoration: BoxDecoration(
                          color: isActive
                              ? colors.primary.withValues(alpha: 0.22)
                              : Colors.transparent,
                          borderRadius: BorderRadius.circular(24),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              isActive ? item.activeIcon : item.icon,
                              size: isActive ? 20 : 19,
                              color: isActive
                                  ? colors.accent
                                  : colors.onSurface.withValues(alpha: 0.56),
                            ),
                            if (isActive) ...[
                              const SizedBox(width: 4),
                              Flexible(
                                child: FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: Text(
                                    item.label,
                                    maxLines: 1,
                                    softWrap: false,
                                    style: LunaTypography.label(
                                      colors.accent,
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              );
            }).toList(),
          ),
        ),
      ),
    );
  }
}

class _NavItem {
  final IconData icon;
  final IconData activeIcon;
  final String label;
  final String route;
  const _NavItem({
    required this.icon,
    required this.activeIcon,
    required this.label,
    required this.route,
  });
}
