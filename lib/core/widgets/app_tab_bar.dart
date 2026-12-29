import 'dart:async';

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
/// A single glass highlight follows the selected icon. Home uses the brand
/// gradient inside its ring instead.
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
  static const _highlightHeight = 44.0;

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
        blur: 18,
        tint: AppColors.cyanMist,
        opacity: 0.74,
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
                      key: ValueKey(duration == Duration.zero),
                      offset: Offset(direction * index, 0),
                      duration: duration,
                      curve: AppMotion.move,
                      child: Center(
                        child: SizedBox(
                          width: (slot - 6).clamp(0.0, 60.0),
                          height: _highlightHeight,
                          child: AnimatedOpacity(
                            // Home shows its own active state.
                            opacity: onProminent ? 0 : 1,
                            duration: duration,
                            curve: AppMotion.move,
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  begin: Alignment.topLeft,
                                  end: Alignment.bottomRight,
                                  colors: [
                                    AppColors.cyan.withValues(alpha: 0.17),
                                    AppColors.cyan.withValues(alpha: 0.36),
                                  ],
                                ),
                                borderRadius: BorderRadius.circular(
                                  _highlightHeight / 2,
                                ),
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
                  // Fill the bar so each icon centres on its highlight and the
                  // whole slot is tappable.
                  Positioned.fill(
                    child: Row(
                      children: [
                        for (var i = 0; i < tabs.length; i++)
                          Expanded(
                            child: _TabButton(
                              tab: tabs[i],
                              active: i == index,
                              duration: duration,
                              onTap: () => onChanged(i),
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

/// Scale the artwork only. The hit target and highlight stay in their slot.
class _TabButton extends StatefulWidget {
  const _TabButton({
    required this.tab,
    required this.active,
    required this.duration,
    required this.onTap,
  });

  final AppTab tab;
  final bool active;
  final Duration duration;
  final VoidCallback onTap;

  @override
  State<_TabButton> createState() => _TabButtonState();
}

class _TabButtonState extends State<_TabButton> {
  Timer? _idle;
  bool _expanded = false;

  void _settle() {
    _idle?.cancel();
    if (_expanded) setState(() => _expanded = false);
  }

  void _emphasize() {
    if (widget.duration == Duration.zero) return;
    _idle?.cancel();
    if (!_expanded) setState(() => _expanded = true);
    _idle = Timer(const Duration(milliseconds: 650), _settle);
  }

  @override
  void didUpdateWidget(_TabButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.duration == Duration.zero ||
        oldWidget.active && !widget.active) {
      _settle();
    } else if (!oldWidget.active && widget.active && !_expanded) {
      // A shortcut or route request can also select this tab.
      _emphasize();
    }
  }

  @override
  void dispose() {
    _idle?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tab = widget.tab;
    final active = widget.active;
    final scale = switch ((_expanded, active, tab.prominent)) {
      (true, _, true) => 1.06,
      (true, _, false) => 1.12,
      (false, true, true) => 1.01,
      (false, true, false) => 1.04,
      _ => 0.96,
    };
    final inactive = MediaQuery.highContrastOf(context)
        ? AppColors.navy
        : Color.lerp(AppColors.inkSoft, AppColors.navy, 0.38);
    return Semantics(
      button: true,
      selected: active,
      label: tab.label,
      child: Tooltip(
        message: tab.label,
        excludeFromSemantics: true,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (_) => _emphasize(),
          onTapCancel: _settle,
          onTap: () {
            // Accessibility activation may arrive without a pointer down.
            if (!_expanded) _emphasize();
            widget.onTap();
          },
          child: ExcludeSemantics(
            child: Center(
              child: AnimatedScale(
                key: ValueKey(widget.duration == Duration.zero),
                scale: scale,
                duration: widget.duration,
                // Keep the curve stable when a fast switch reverses the tween.
                curve: AppMotion.move,
                child: tab.prominent
                    ? _ProminentIcon(
                        icon: tab.icon,
                        active: active,
                        duration: widget.duration,
                      )
                    : TweenAnimationBuilder<Color?>(
                        tween: ColorTween(
                          end: active ? AppColors.navy : inactive,
                        ),
                        duration: widget.duration,
                        curve: AppMotion.move,
                        builder: (_, color, _) =>
                            AppIcon(tab.icon, size: 23, color: color),
                      ),
              ),
            ),
          ),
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
    return Stack(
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
                  color: AppColors.cyan.withValues(alpha: 0.18),
                  blurRadius: 9,
                  offset: const Offset(0, 2),
                ),
              ],
            ),
          ),
        ),
        AppIcon(icon, size: 28, color: AppColors.navy),
      ],
    );
  }
}
