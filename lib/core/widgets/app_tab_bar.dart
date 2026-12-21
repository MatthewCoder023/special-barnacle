import 'package:material_ui/material_ui.dart';

import '../theme/app_colors.dart';
import '../theme/app_motion.dart';
import 'basics.dart';
import 'glass.dart';

class AppTab {
  const AppTab(this.icon, this.label, {this.prominent = false});

  final String icon;

  /// Not shown, but read by screen readers and used to find a tab by name.
  final String label;

  /// Drawn larger than the others, in its own ringed button (Home).
  final bool prominent;
}

/// Floating glass tab bar with icons only. Content scrolls underneath and
/// shows through the blur.
///
/// A cyan disc slides behind the active icon with an ease-in-out move, the
/// active icon darkens and grows slightly, and a small accent dot sits under
/// it. The prominent tab (Home) is larger and always sits in its own round
/// button with a thin cyan ring; when active, the button fills with the
/// brand's teal-to-cyan sweep instead of showing the disc.
class AppTabBar extends StatelessWidget {
  const AppTabBar({
    super.key,
    required this.tabs,
    required this.index,
    required this.onChanged,
  });

  final List<AppTab> tabs;
  final int index;
  final ValueChanged<int> onChanged;

  static const height = 64.0;
  static const _disc = 46.0;

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    final duration = AppMotion.of(context, AppMotion.standard);
    final onProminent = tabs[index].prominent;
    final direction = Directionality.of(context) == TextDirection.rtl
        ? -1.0
        : 1.0;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        24,
        0,
        24,
        bottomInset > 0 ? bottomInset : 14,
      ),
      child: Glass(
        radius: height / 2,
        blur: 22,
        opacity: 0.62,
        child: SizedBox(
          height: height,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final slot = constraints.maxWidth / tabs.length;
              return Stack(
                children: [
                  // Translate a single slot at paint time. Its width adapts
                  // to rotation without animating the bar's layout.
                  PositionedDirectional(
                    start: 0,
                    top: 0,
                    width: slot,
                    height: height,
                    child: AnimatedSlide(
                      offset: Offset(direction * index, 0),
                      duration: duration,
                      curve: AppMotion.move,
                      child: Center(
                        child: SizedBox.square(
                          dimension: _disc,
                          child: AnimatedOpacity(
                            // Home shows its own active state.
                            opacity: onProminent ? 0 : 1,
                            duration: duration,
                            curve: AppMotion.move,
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                color: AppColors.cyan.withValues(alpha: 0.28),
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: AppColors.white.withValues(
                                    alpha: 0.85,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  // Fill the bar so each icon centres on its disc and the
                  // whole slot is tappable.
                  Positioned.fill(
                    child: Row(
                      children: [
                        for (var i = 0; i < tabs.length; i++)
                          Expanded(
                            child: Semantics(
                              button: true,
                              selected: i == index,
                              label: tabs[i].label,
                              child: Tooltip(
                                message: tabs[i].label,
                                excludeFromSemantics: true,
                                child: GestureDetector(
                                  behavior: HitTestBehavior.opaque,
                                  onTap: () => onChanged(i),
                                  child: tabs[i].prominent
                                      ? _ProminentIcon(
                                          icon: tabs[i].icon,
                                          active: i == index,
                                          duration: duration,
                                        )
                                      : _TabIcon(
                                          icon: tabs[i].icon,
                                          active: i == index,
                                          duration: duration,
                                        ),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

class _TabIcon extends StatelessWidget {
  const _TabIcon({
    required this.icon,
    required this.active,
    required this.duration,
  });

  final String icon;
  final bool active;
  final Duration duration;

  @override
  Widget build(BuildContext context) {
    return ExcludeSemantics(
      child: SizedBox.expand(
        child: Stack(
          alignment: Alignment.center,
          children: [
            AnimatedScale(
              scale: active ? 1.08 : 1,
              duration: duration,
              curve: AppMotion.move,
              child: TweenAnimationBuilder<Color?>(
                tween: ColorTween(
                  end: active ? AppColors.navy : AppColors.inkSoft,
                ),
                duration: duration,
                curve: AppMotion.move,
                builder: (_, color, _) => AppIcon(icon, size: 23, color: color),
              ),
            ),
            // Accent dot under the active icon, so the state does not rely on
            // the disc's color alone.
            Positioned(
              bottom: 11,
              child: AnimatedOpacity(
                opacity: active ? 1 : 0,
                duration: duration,
                curve: AppMotion.move,
                child: Container(
                  width: 4,
                  height: 4,
                  decoration: const BoxDecoration(
                    color: AppColors.navy,
                    shape: BoxShape.circle,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The larger Home button: a 54 pt circle with a thin cyan ring, filled
/// with the brand sweep while active.
class _ProminentIcon extends StatelessWidget {
  const _ProminentIcon({
    required this.icon,
    required this.active,
    required this.duration,
  });

  final String icon;
  final bool active;
  final Duration duration;

  static const _size = 54.0;

  @override
  Widget build(BuildContext context) {
    return ExcludeSemantics(
      child: Center(
        child: AnimatedScale(
          scale: active ? 1.04 : 1,
          duration: duration,
          curve: AppMotion.move,
          child: Stack(
            alignment: Alignment.center,
            children: [
              // Resting state: white with a cyan ring.
              Container(
                width: _size,
                height: _size,
                decoration: BoxDecoration(
                  color: AppColors.white.withValues(alpha: 0.92),
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: AppColors.cyan.withValues(alpha: 0.55),
                    width: 1.5,
                  ),
                ),
              ),
              // Active state: the gradient fades in over it.
              AnimatedOpacity(
                opacity: active ? 1 : 0,
                duration: duration,
                curve: AppMotion.move,
                child: Container(
                  width: _size,
                  height: _size,
                  decoration: BoxDecoration(
                    gradient: AppColors.brandGradient,
                    shape: BoxShape.circle,
                    border: Border.all(color: AppColors.white, width: 2),
                    boxShadow: [
                      BoxShadow(
                        color: AppColors.cyan.withValues(alpha: 0.35),
                        blurRadius: 14,
                        offset: const Offset(0, 4),
                      ),
                    ],
                  ),
                ),
              ),
              const AppIcon('home', size: 28, color: AppColors.navy),
            ],
          ),
        ),
      ),
    );
  }
}
