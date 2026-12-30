import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../theme/app_colors.dart';
import '../theme/app_motion.dart';
import 'basics.dart';
import 'glass.dart';

class AppTab {
  const AppTab(this.icon, this.label);

  final String icon;

  /// Not shown, but read by screen readers and used to find a tab by name.
  final String label;
}

/// Floating glass tab bar with icons only. Content scrolls underneath and
/// shows through the blur.
///
/// One circular highlight tracks the selected module across all tab layouts.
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
  static const _diameter = 54.0;
  static final _indicator = BoxDecoration(
    shape: BoxShape.circle,
    gradient: AppColors.brandGradient,
    border: Border.all(color: AppColors.white, width: 2),
    boxShadow: [
      BoxShadow(
        color: AppColors.cyan.withValues(alpha: 0.18),
        blurRadius: 9,
        offset: const Offset(0, 2),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    final duration = AppMotion.of(context, AppMotion.standard);
    final direction = Directionality.of(context) == TextDirection.rtl
        ? -1.0
        : 1.0;
    return LayoutBuilder(
      builder: (context, constraints) {
        // Give up outer margins before shrinking the 48-point tap targets.
        final width = constraints.maxWidth;
        final margin = ((width - tabs.length * 48) / 2).clamp(0.0, 24.0);
        final slot = (width - 2 * margin) / tabs.length;
        final diameter = (slot - 6).clamp(0.0, _diameter);
        return Padding(
          padding: EdgeInsets.fromLTRB(
            margin,
            0,
            margin,
            bottomInset > 0 ? bottomInset : 14,
          ),
          child: Glass(
            radius: height / 2,
            blur: 18,
            tint: AppColors.cyanMist,
            opacity: 0.74,
            child: SizedBox(
              height: height,
              child: Stack(
                children: [
                  // Slide by whole slots at paint time, keeping the circle
                  // centered on resize without moving the tap targets.
                  PositionedDirectional(
                    start: 0,
                    top: 0,
                    width: slot,
                    height: height,
                    child: AnimatedSlide(
                      key: ValueKey((
                        duration == Duration.zero,
                        direction,
                        tabs.length,
                      )),
                      offset: Offset(direction * index, 0),
                      duration: duration,
                      curve: AppMotion.move,
                      child: Center(
                        child: SizedBox.square(
                          dimension: diameter,
                          child: DecoratedBox(decoration: _indicator),
                        ),
                      ),
                    ),
                  ),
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
              ),
            ),
          ),
        );
      },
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
    final scale = _expanded
        ? 1.12
        : active
        ? 1.04
        : 0.96;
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
                child: TweenAnimationBuilder<Color?>(
                  tween: ColorTween(end: active ? AppColors.navy : inactive),
                  duration: widget.duration,
                  curve: AppMotion.move,
                  builder: (_, color, _) =>
                      AppIcon(tab.icon, size: 26, color: color),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
