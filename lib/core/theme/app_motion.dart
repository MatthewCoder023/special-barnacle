import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';

/// Motion values from `docs/ui-rules.md`.
///
/// Standard durations are 150–250 ms, entrances ease out, moving objects ease
/// in and out, and exits run about 20% faster than entrances. Nothing bounces.
class AppMotion {
  AppMotion._();

  static const press = Duration(milliseconds: 80);
  static const release = Duration(milliseconds: 40);
  static const fast = Duration(milliseconds: 150);
  static const menu = Duration(milliseconds: 180);
  static const standard = Duration(milliseconds: 200);
  static const slow = Duration(milliseconds: 250);
  static const successPulse = Duration(milliseconds: 320);
  static const stagger = Duration(milliseconds: 30);
  static const entranceRows = 4;

  static const pressedScale = 0.97;
  static const overlayScale = 0.95;

  /// Later rows enter together so long lists don't keep users waiting.
  static Duration staggerFor(int index) =>
      stagger * index.clamp(0, entranceRows - 1);

  static const enter = Curves.easeOut;
  static const move = Curves.easeInOut;
  static const leave = Curves.easeIn;

  /// Exit duration for a given entrance duration (about 20% faster).
  static Duration exitOf(Duration entrance) =>
      Duration(milliseconds: (entrance.inMilliseconds * 0.8).round());

  /// iOS reports Reduce Motion separately from Android's Remove animations.
  static bool reduced(BuildContext context) =>
      (MediaQuery.maybeDisableAnimationsOf(context) ?? false) ||
      (MediaQuery.maybeReduceMotionOf(context) ?? false);

  /// Returns [d], or zero when reduced motion is on.
  static Duration of(BuildContext context, Duration d) =>
      reduced(context) ? Duration.zero : d;

  static AnimationStyle overlayStyle(BuildContext context) => reduced(context)
      ? AnimationStyle.noAnimation
      : AnimationStyle(duration: slow, reverseDuration: exitOf(slow));
}

/// Shared images follow the user's back gesture as well as ordinary pops.
class AppHero extends StatelessWidget {
  const AppHero({super.key, required this.tag, required this.child});

  final Object tag;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return HeroMode(
      enabled: !AppMotion.reduced(context),
      child: Hero(tag: tag, transitionOnUserGestures: true, child: child),
    );
  }
}

/// Keep Cupertino's edge gesture even when automatic transitions are instant.
class _ReducedCupertinoRoute<T> extends CupertinoPageRoute<T> {
  _ReducedCupertinoRoute({required super.builder});

  @override
  Duration get transitionDuration => Duration.zero;
}

/// Pushes a native iOS route or a short fade and lift on other platforms.
Future<T?> pushScreen<T>(BuildContext context, Widget screen) {
  final navigator = Navigator.of(context);
  final reduced = AppMotion.reduced(context);
  if (Theme.of(context).platform == TargetPlatform.iOS) {
    return navigator.push<T>(
      reduced
          ? _ReducedCupertinoRoute<T>(builder: (_) => screen)
          : CupertinoPageRoute<T>(builder: (_) => screen),
    );
  }
  final duration = reduced ? Duration.zero : AppMotion.standard;
  return navigator.push<T>(
    PageRouteBuilder<T>(
      transitionDuration: duration,
      reverseTransitionDuration: AppMotion.exitOf(duration),
      pageBuilder: (_, _, _) => screen,
      transitionsBuilder: (_, animation, _, child) {
        if (reduced) return child;
        // Retrace the same curve when a push is interrupted by a pop.
        final progress = animation.drive(CurveTween(curve: AppMotion.enter));
        return SlideTransition(
          position: Tween(
            begin: const Offset(0, 0.02),
            end: Offset.zero,
          ).animate(progress),
          child: FadeTransition(opacity: progress, child: child),
        );
      },
    ),
  );
}
