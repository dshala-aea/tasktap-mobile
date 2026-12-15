import 'package:flutter/widgets.dart';

/// Motion tokens — see `docs/design/motion-system.md` (EPIC 33 M1).
///
/// Use [duration] and [curve] at call sites, not the raw constants, wherever the value will
/// actually animate: they collapse to zero/linear when the OS asks for reduced motion.
/// A timer, polling interval or retention window is **not** motion and must not use these.
abstract final class AppMotion {
  static const Duration fast = Duration(milliseconds: 120);
  static const Duration base = Duration(milliseconds: 200);
  static const Duration slow = Duration(milliseconds: 320);
  static const Duration deliberate = Duration(milliseconds: 480);

  static const Curve standard = Cubic(0.2, 0, 0, 1);
  static const Curve exit = Cubic(0.4, 0, 1, 1);

  /// True when the platform asks for less movement.
  static bool reduced(BuildContext context) =>
      MediaQuery.disableAnimationsOf(context) ||
      MediaQuery.accessibleNavigationOf(context);

  /// The token itself, or [Duration.zero] under reduced motion. Content still appears.
  static Duration duration(BuildContext context, Duration token) =>
      reduced(context) ? Duration.zero : token;

  /// The token itself, or [Curves.linear] under reduced motion.
  static Curve curve(BuildContext context, Curve token) =>
      reduced(context) ? Curves.linear : token;
}
