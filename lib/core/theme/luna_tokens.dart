import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:google_fonts/google_fonts.dart';
import '../constants/phase_constants.dart';

/// Shared typography, spacing, radius, and responsive helpers for Luna.
///
/// Preserves Luna's Cormorant Garamond + DM Sans voice and phase-adaptive
/// palette while eliminating oldstyle numeral quirks (`Day ı`) and token drift.
class LunaTypography {
  LunaTypography._();

  /// Enforces uniform lining + tabular numerals on serif numeric readouts so
  /// Cormorant Garamond digits (e.g. `Day 1`, cycle lengths) align with sans UI.
  static const List<FontFeature> liningDigits = <FontFeature>[
    FontFeature.liningFigures(),
    FontFeature.tabularFigures(),
  ];

  static TextStyle displaySerif(
    Color color, {
    double fontSize = 28,
    FontWeight fontWeight = FontWeight.w700,
    double? height,
    double letterSpacing = -0.3,
    bool useLiningDigits = true,
  }) {
    return GoogleFonts.cormorantGaramond(
      fontSize: fontSize,
      fontWeight: fontWeight,
      color: color,
      height: height,
      letterSpacing: letterSpacing,
    ).copyWith(
      fontFeatures: useLiningDigits ? liningDigits : null,
    );
  }

  static TextStyle cardTitle(
    Color color, {
    double fontSize = 20,
    FontWeight fontWeight = FontWeight.w700,
    double? height,
    double letterSpacing = -0.2,
  }) {
    return GoogleFonts.cormorantGaramond(
      fontSize: fontSize,
      fontWeight: fontWeight,
      color: color,
      height: height,
      letterSpacing: letterSpacing,
    ).copyWith(
      fontFeatures: liningDigits,
    );
  }

  static TextStyle eyebrow(
    Color color, {
    double fontSize = 10.5,
    double letterSpacing = 0.85,
  }) {
    return GoogleFonts.dmSans(
      fontSize: fontSize,
      fontWeight: FontWeight.w700,
      color: color,
      letterSpacing: letterSpacing,
    );
  }

  static TextStyle body(
    Color color, {
    double fontSize = 13.5,
    FontWeight fontWeight = FontWeight.w400,
    double height = 1.45,
  }) {
    return GoogleFonts.dmSans(
      fontSize: fontSize,
      fontWeight: fontWeight,
      color: color,
      height: height,
    );
  }

  static TextStyle label(
    Color color, {
    double fontSize = 12,
    FontWeight fontWeight = FontWeight.w600,
    double? height,
    double? letterSpacing,
  }) {
    return GoogleFonts.dmSans(
      fontSize: fontSize,
      fontWeight: fontWeight,
      color: color,
      height: height,
      letterSpacing: letterSpacing,
    );
  }
}

class LunaTokens {
  LunaTokens._();

  static const double radiusCard = 24.0;
  static const double radiusHero = 28.0;
  static const double radiusInset = 16.0;
  static const double radiusButton = 16.0;
  static const double radiusPill = 999.0;

  static const double spaceXs = 4.0;
  static const double spaceSm = 8.0;
  static const double spaceMd = 12.0;
  static const double spaceLg = 16.0;
  static const double spaceXl = 20.0;
  static const double spaceXxl = 24.0;

  static bool isCompactWidth(BuildContext context) =>
      MediaQuery.sizeOf(context).width < 360;

  static bool isCompactHeight(BuildContext context) =>
      MediaQuery.sizeOf(context).height < 680;

  static bool isLargeText(BuildContext context) =>
      MediaQuery.textScalerOf(context).scale(14) >= 17.5;

  static double pageGutter(BuildContext context) =>
      isCompactWidth(context) ? 16.0 : 20.0;

  static double cardPadding(BuildContext context) =>
      isCompactWidth(context) ? 16.0 : 20.0;

  static double navBottomClearance(BuildContext context) =>
      118.0 + MediaQuery.paddingOf(context).bottom;

  static BoxDecoration cardSurface(
    PhaseColors colors, {
    bool elevated = false,
    Color? borderColor,
    double radius = radiusCard,
  }) {
    return BoxDecoration(
      color: colors.surface.withValues(alpha: elevated ? 0.86 : 0.72),
      borderRadius: BorderRadius.circular(radius),
      border: Border.all(
        color: borderColor ?? colors.onSurface.withValues(alpha: 0.08),
        width: 1,
      ),
    );
  }
}

/// Public semantic release label displayed in Settings, About, and Updates.
const String kLunaAppVersion = 'v1.2.24.1';

/// Restrained, accessible motion tokens and one-shot entrance tracking across Luna.
///
/// Honors system reduced-motion settings (`disableAnimationsOf`) and prevents
/// staggered entrance animations from replaying when returning to visited tabs.
class LunaMotion {
  LunaMotion._();

  static const Duration fast = Duration(milliseconds: 150);
  static const Duration standard = Duration(milliseconds: 220);
  static const Duration gentle = Duration(milliseconds: 260);

  static const Curve easeOut = Curves.easeOutCubic;
  static const Curve easeIn = Curves.easeInCubic;

  static final Set<String> _enteredRoutes = <String>{};

  @visibleForTesting
  static void resetForTest() {
    _enteredRoutes.clear();
    LunaScrollMemory.resetForTest();
  }

  static bool isReduced(BuildContext context) =>
      MediaQuery.disableAnimationsOf(context);

  static Duration duration(BuildContext context, Duration base) =>
      isReduced(context) ? Duration.zero : base;

  /// Returns `true` only during the first build frame cycle of [routeKey] in
  /// the session (and only when animations are enabled), then latches it after
  /// frame completion so tab switches and rebuilds never replay entrances.
  static bool claimFirstEntrance(BuildContext context, String routeKey) {
    if (isReduced(context) || _enteredRoutes.contains(routeKey)) {
      return false;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _enteredRoutes.add(routeKey);
    });
    return true;
  }
}

/// Preserves reading scroll positions across GoRouter tab switches where
/// top-level destinations rebuild cleanly without heavy route transitions.
class LunaScrollMemory {
  LunaScrollMemory._();

  static final Map<String, double> _offsets = <String, double>{};
  static final Expando<Map<String, double>> _navigatorBuckets =
      Expando<Map<String, double>>('luna_scroll_bucket');

  static Map<String, double> _bucketFor(BuildContext? context) {
    if (context == null) return _offsets;
    final rootNav = Navigator.maybeOf(context, rootNavigator: true);
    if (rootNav == null) return _offsets;
    return _navigatorBuckets[rootNav] ??= <String, double>{};
  }

  static double offsetFor(String key, {BuildContext? context}) {
    final bucket = _bucketFor(context);
    return bucket[key] ?? 0.0;
  }

  static void save(String key, double offset, {BuildContext? context}) {
    if (offset >= 0 && offset.isFinite) {
      _bucketFor(context)[key] = offset;
      _offsets[key] = offset;
    }
  }

  static ScrollController attachController(String key, {BuildContext? context}) {
    final controller = ScrollController(
      initialScrollOffset: offsetFor(key, context: context),
    );
    final bucket = _bucketFor(context);
    controller.addListener(() {
      if (controller.hasClients) {
        final off = controller.offset;
        if (off >= 0 && off.isFinite) {
          bucket[key] = off;
          _offsets[key] = off;
        }
      }
    });
    return controller;
  }

  @visibleForTesting
  static void resetForTest() => _offsets.clear();
}

extension LunaWidgetMotionExt on Widget {
  /// Applies a restrained one-shot entrance (subtle opacity + optional tiny shift)
  /// only when [play] is true and reduced motion is off.
  Widget lunaEntrance(
    BuildContext context, {
    required bool play,
    Duration delay = Duration.zero,
    Duration duration = LunaMotion.standard,
    double slideY = 0.0,
  }) {
    if (!play || LunaMotion.isReduced(context)) return this;
    final fx = animate(delay: delay).fadeIn(
      duration: duration,
      curve: LunaMotion.easeOut,
    );
    return slideY > 0
        ? fx.slideY(begin: slideY, curve: LunaMotion.easeOut)
        : fx;
  }
}
