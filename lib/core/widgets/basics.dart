import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../theme/app_colors.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import 'glass.dart';

/// Stroke icon from `assets/icons/<name>.svg`, tinted with [color].
class AppIcon extends StatelessWidget {
  const AppIcon(this.name, {super.key, this.size = 22, this.color});

  final String name;
  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return SvgPicture.asset(
      'assets/icons/$name.svg',
      width: size,
      height: size,
      colorFilter: ColorFilter.mode(color ?? AppColors.ink, BlendMode.srcIn),
    );
  }
}

/// Wraps any tappable surface. Scales to 0.97 while pressed and returns
/// straight away on release (UI rule 4).
class Pressable extends StatefulWidget {
  const Pressable({
    super.key,
    required this.child,
    required this.onTap,
    this.label,
  });

  final Widget child;
  final VoidCallback? onTap;
  final String? label;

  @override
  State<Pressable> createState() => _PressableState();
}

class _PressableState extends State<Pressable> {
  bool _down = false;

  @override
  void didUpdateWidget(Pressable oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Removing the gesture recognizer can interrupt a press before onTapUp.
    if (widget.onTap == null) _down = false;
  }

  void _set(bool value) {
    if (_down != value && mounted) setState(() => _down = value);
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null;
    final reduced = AppMotion.reduced(context);
    return Semantics(
      button: true,
      enabled: enabled,
      label: widget.label,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: enabled && !reduced ? (_) => _set(true) : null,
        onTapUp: enabled ? (_) => _set(false) : null,
        onTapCancel: enabled ? () => _set(false) : null,
        onTap: widget.onTap,
        child: AnimatedScale(
          scale: _down && !reduced ? AppMotion.pressedScale : 1,
          duration: AppMotion.of(
            context,
            _down ? AppMotion.press : AppMotion.release,
          ),
          curve: AppMotion.enter,
          child: AnimatedOpacity(
            opacity: enabled ? 1 : 0.5,
            duration: AppMotion.of(context, AppMotion.fast),
            curve: AppMotion.move,
            child: widget.child,
          ),
        ),
      ),
    );
  }
}

/// Status for indeterminate work. Keep the text visible in both modes.
class AppLoadingIndicator extends StatelessWidget {
  const AppLoadingIndicator({
    super.key,
    this.label = 'Loading…',
    this.stacked = false,
    this.textStyle,
  });

  final String label;
  final bool stacked;
  final TextStyle? textStyle;

  @override
  Widget build(BuildContext context) {
    final size = stacked ? 22.0 : 18.0;
    final color = stacked
        ? AppColors.cyan
        : textStyle?.color ?? AppColors.cyanDeep;
    final indicator = SizedBox.square(
      dimension: size,
      child: AppMotion.reduced(context)
          ? AppIcon('clock', size: size, color: color)
          : CircularProgressIndicator(
              strokeWidth: stacked ? 2.5 : 2,
              color: color,
            ),
    );
    return Semantics(
      liveRegion: true,
      label: label,
      excludeSemantics: true,
      child: stacked
          ? Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                indicator,
                const SizedBox(height: 14),
                Text(label, style: textStyle),
              ],
            )
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                indicator,
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    label,
                    style: textStyle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
    );
  }
}

enum AppButtonKind { primary, cyan, soft, ghost, danger }

class AppButton extends StatelessWidget {
  const AppButton({
    super.key,
    required this.label,
    required this.onTap,
    this.icon,
    this.kind = AppButtonKind.primary,
    this.expand = false,
    this.small = false,
    this.busy = false,
    this.fitLabel = false,
  });

  final String label;
  final VoidCallback? onTap;
  final String? icon;
  final AppButtonKind kind;
  final bool expand;
  final bool small;
  final bool busy;
  final bool fitLabel;

  @override
  Widget build(BuildContext context) {
    final (bg, fg) = switch (kind) {
      AppButtonKind.primary => (AppColors.teal, AppColors.navy),
      AppButtonKind.cyan => (AppColors.cyan, AppColors.ink),
      AppButtonKind.soft => (AppColors.cyanSoft, AppColors.ink),
      AppButtonKind.ghost => (Colors.transparent, AppColors.cyanDeep),
      AppButtonKind.danger => (AppColors.dangerSoft, AppColors.danger),
    };
    final style = TextStyle(
      color: fg,
      fontWeight: FontWeight.w600,
      fontSize: small ? 13 : 15,
    );
    return Pressable(
      onTap: busy ? null : onTap,
      child: Container(
        width: expand ? double.infinity : null,
        padding: EdgeInsets.symmetric(
          horizontal: small ? 14 : 20,
          vertical: small ? 9 : 14,
        ),
        decoration: BoxDecoration(
          // Primary buttons carry the logo's teal-to-cyan sweep.
          color: kind == AppButtonKind.primary ? null : bg,
          gradient: kind == AppButtonKind.primary
              ? AppColors.brandGradient
              : null,
          borderRadius: BorderRadius.circular(small ? 12 : 16),
          boxShadow: kind == AppButtonKind.primary && onTap != null && !busy
              ? [
                  BoxShadow(
                    color: AppColors.cyan.withValues(alpha: 0.28),
                    blurRadius: 16,
                    offset: const Offset(0, 6),
                  ),
                ]
              : null,
        ),
        child: Row(
          mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (icon != null && !busy) ...[
              AppIcon(icon!, size: small ? 16 : 18, color: fg),
              const SizedBox(width: 8),
            ],
            Flexible(
              child: busy
                  ? AppLoadingIndicator(label: 'Please wait', textStyle: style)
                  : fitLabel
                  ? FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(label, style: style, maxLines: 1),
                    )
                  : Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: style,
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Square icon button with rounded corners, as in the inspiration headers.
class IconSquare extends StatelessWidget {
  const IconSquare({
    super.key,
    required this.icon,
    required this.onTap,
    required this.label,
    this.filled = false,
    this.dot = false,
  });

  final String icon;
  final VoidCallback? onTap;
  final String label;
  final bool filled;
  final bool dot;

  @override
  Widget build(BuildContext context) {
    return Pressable(
      onTap: onTap,
      label: label,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Glass(
            radius: 16,
            // Impeller cannot inherit Pressable's disabled opacity through
            // a moving backdrop filter. Keep the tint and border while dimmed.
            blur: onTap == null ? 0 : 14,
            tint: filled ? AppColors.cyanLight : AppColors.white,
            opacity: filled ? 0.78 : 0.6,
            child: SizedBox(
              width: 44,
              height: 44,
              child: Center(child: AppIcon(icon, size: 20)),
            ),
          ),
          if (dot)
            Positioned(
              right: 9,
              top: 9,
              child: Container(
                width: 9,
                height: 9,
                decoration: BoxDecoration(
                  color: AppColors.teal,
                  shape: BoxShape.circle,
                  border: Border.all(color: AppColors.white, width: 1.5),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class AppCard extends StatelessWidget {
  const AppCard({
    super.key,
    required this.child,
    this.onTap,
    this.padding = const EdgeInsets.all(16),
    this.color = AppColors.white,
    this.border = true,
  });

  final Widget child;
  final VoidCallback? onTap;
  final EdgeInsets padding;
  final Color color;
  final bool border;

  @override
  Widget build(BuildContext context) {
    final card = Container(
      width: double.infinity,
      padding: padding,
      // Translucent glass surface without blur, so long lists scroll smoothly.
      decoration: glassCard(color: color, radius: AppTheme.radius),
      child: child,
    );
    return onTap == null ? card : Pressable(onTap: onTap, child: card);
  }
}

enum Tone { cyan, teal, success, warning, danger, neutral }

/// Small label pill. The text always carries the meaning; color only supports.
class Tag extends StatelessWidget {
  const Tag(this.label, {super.key, this.tone = Tone.cyan, this.icon});

  final String label;
  final Tone tone;
  final String? icon;

  @override
  Widget build(BuildContext context) {
    final (bg, fg) = switch (tone) {
      Tone.cyan => (AppColors.cyanSoft, AppColors.cyanDeep),
      Tone.teal => (AppColors.tealSoft, AppColors.tealDeep),
      Tone.success => (AppColors.successSoft, AppColors.success),
      Tone.warning => (AppColors.warningSoft, AppColors.warning),
      Tone.danger => (AppColors.dangerSoft, AppColors.danger),
      Tone.neutral => (const Color(0xFFF1F4F7), AppColors.inkSoft),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            AppIcon(icon!, size: 12, color: fg),
            const SizedBox(width: 4),
          ],
          Flexible(
            child: Text(
              label,
              style: TextStyle(
                color: fg,
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Selectable option, used for filters and choices in forms. It has no
/// outline: the selected one gets a soft cyan wash and heavier type.
class ChoicePill extends StatelessWidget {
  const ChoicePill({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final duration = AppMotion.of(context, AppMotion.fast);
    return Pressable(
      onTap: onTap,
      child: Semantics(
        selected: selected,
        child: AnimatedContainer(
          duration: duration,
          curve: AppMotion.move,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: selected
                ? AppColors.cyan.withValues(alpha: 0.2)
                : AppColors.cyan.withValues(alpha: 0),
            borderRadius: BorderRadius.circular(11),
          ),
          child: AnimatedDefaultTextStyle(
            duration: duration,
            style: DefaultTextStyle.of(context).style.copyWith(
              fontSize: 13.5,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
              color: selected ? AppColors.ink : AppColors.inkSoft,
            ),
            child: Text(label),
          ),
        ),
      ),
    );
  }
}

/// Text navigation for a module's functions, scrolling sideways when there
/// are many. The active one is set in heavier, darker type with a short
/// accent line under it; there are no outlines or containers.
class PillRow extends StatelessWidget {
  const PillRow({
    super.key,
    required this.labels,
    required this.index,
    required this.onChanged,
    this.padding = const EdgeInsets.symmetric(horizontal: 20),
  });

  final List<String> labels;
  final int index;
  final ValueChanged<int> onChanged;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: padding,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var i = 0; i < labels.length; i++) ...[
            if (i > 0) const SizedBox(width: 22),
            _TextTab(
              label: labels[i],
              selected: i == index,
              onTap: () => onChanged(i),
            ),
          ],
        ],
      ),
    );
  }
}

class _TextTab extends StatefulWidget {
  const _TextTab({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_TextTab> createState() => _TextTabState();
}

class _TextTabState extends State<_TextTab> {
  // A shortcut can select a tab outside the strip, particularly with large
  // text. Reveal just that axis, leaving the page's vertical position alone.
  void _reveal() {
    if (!widget.selected) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !widget.selected) return;
      final strip = Scrollable.of(context, axis: Axis.horizontal);
      final viewport = strip.context.findRenderObject()! as RenderBox;
      final tab = context.findRenderObject()! as RenderBox;
      if (!tab.hasSize || !viewport.hasSize) return;
      final left = tab.localToGlobal(Offset.zero, ancestor: viewport).dx;
      if (left >= 0 && left + tab.size.width <= viewport.size.width) return;
      strip.position.ensureVisible(
        tab,
        alignment: tab.size.width > viewport.size.width ? 0 : 0.5,
        duration: AppMotion.of(context, AppMotion.fast),
        curve: AppMotion.enter,
      );
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    MediaQuery.maybeSizeOf(context);
    MediaQuery.maybeTextScalerOf(context);
    _reveal();
  }

  @override
  void didUpdateWidget(_TextTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!oldWidget.selected || oldWidget.label != widget.label) _reveal();
  }

  @override
  Widget build(BuildContext context) {
    final selected = widget.selected;
    final duration = AppMotion.of(context, AppMotion.standard);
    return Semantics(
      button: true,
      selected: selected,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: 44),
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              AnimatedDefaultTextStyle(
                duration: duration,
                curve: AppMotion.move,
                style: DefaultTextStyle.of(context).style.copyWith(
                  fontSize: 15,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: selected ? AppColors.ink : AppColors.inkSoft,
                ),
                child: Text(widget.label),
              ),
              const SizedBox(height: 6),
              // The accent line grows out from the left under the active tab.
              AnimatedContainer(
                key: ValueKey(duration == Duration.zero),
                duration: duration,
                curve: AppMotion.move,
                height: 3,
                width: selected ? 22 : 0,
                decoration: BoxDecoration(
                  color: AppColors.teal,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Two- or three-way switch between views, as equal-width text tabs over a
/// hairline. A short accent line slides under the active one.
class SegmentedTabs extends StatelessWidget {
  const SegmentedTabs({
    super.key,
    required this.labels,
    required this.index,
    required this.onChanged,
  });

  final List<String> labels;
  final int index;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    final n = labels.length;
    final duration = AppMotion.of(context, AppMotion.standard);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            for (var i = 0; i < n; i++)
              Expanded(
                child: Semantics(
                  button: true,
                  selected: i == index,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => onChanged(i),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      child: Center(
                        child: AnimatedDefaultTextStyle(
                          duration: duration,
                          curve: AppMotion.move,
                          style: DefaultTextStyle.of(context).style.copyWith(
                            fontSize: 15,
                            fontWeight: i == index
                                ? FontWeight.w700
                                : FontWeight.w500,
                            color: i == index
                                ? AppColors.ink
                                : AppColors.inkSoft,
                          ),
                          child: Text(labels[i]),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
        SizedBox(
          height: 3,
          child: Stack(
            children: [
              Align(
                alignment: Alignment.bottomCenter,
                child: Container(
                  height: 1,
                  color: AppColors.ink.withValues(alpha: 0.08),
                ),
              ),
              AnimatedAlign(
                key: ValueKey(duration == Duration.zero),
                alignment: Alignment(n == 1 ? 0 : -1 + 2 * index / (n - 1), 0),
                duration: duration,
                curve: AppMotion.move,
                child: FractionallySizedBox(
                  widthFactor: 1 / n,
                  child: Center(
                    child: Container(
                      width: 30,
                      height: 3,
                      decoration: BoxDecoration(
                        color: AppColors.teal,
                        borderRadius: BorderRadius.circular(2),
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
  }
}

class Avatar extends StatelessWidget {
  const Avatar(
    this.initials, {
    super.key,
    this.size = 40,
    this.accent = false,
    this.imageUrl,
    this.imageBytes,
  });

  final String initials;
  final double size;
  final bool accent;

  /// Profile photo, from the network or from memory. Initials show while it
  /// loads, when there is none, or when it fails.
  final String? imageUrl;
  final Uint8List? imageBytes;

  @override
  Widget build(BuildContext context) {
    final fallback = Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: accent ? AppColors.tealSoft : AppColors.cyanSoft,
        shape: BoxShape.circle,
      ),
      child: Text(
        initials,
        style: TextStyle(
          fontSize: size * 0.36,
          fontWeight: FontWeight.w700,
          color: accent ? AppColors.tealDeep : AppColors.cyanDeep,
        ),
      ),
    );
    final bytes = imageBytes;
    final url = imageUrl;
    if (bytes == null && url == null) return fallback;
    return ClipOval(
      child: SizedBox(
        width: size,
        height: size,
        child: Stack(
          fit: StackFit.expand,
          children: [
            fallback,
            if (bytes != null)
              Image.memory(bytes, fit: BoxFit.cover, gaplessPlayback: true)
            else
              Image.network(
                url!,
                fit: BoxFit.cover,
                gaplessPlayback: true,
                errorBuilder: (_, _, _) => const SizedBox.shrink(),
              ),
          ],
        ),
      ),
    );
  }
}

class SectionHeader extends StatelessWidget {
  const SectionHeader(this.title, {super.key, this.action, this.onAction});

  final String title;
  final String? action;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 22, bottom: 10),
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              header: true,
              child: Text(
                title,
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
          ),
          if (action != null)
            Pressable(
              onTap: onAction,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Text(
                  action!,
                  style: const TextStyle(
                    color: AppColors.tealDeep,
                    fontWeight: FontWeight.w600,
                    fontSize: 13,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Number tile, as in the "Delivery Status" row of the inspiration.
class StatTile extends StatelessWidget {
  const StatTile({
    super.key,
    required this.icon,
    required this.value,
    required this.label,
    this.onTap,
    this.accent = false,
  });

  final String icon;
  final String value;
  final String label;
  final VoidCallback? onTap;
  final bool accent;

  @override
  Widget build(BuildContext context) {
    return AppCard(
      onTap: onTap,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 14),
      child: Column(
        children: [
          Container(
            width: 34,
            height: 34,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: accent ? AppColors.tealSoft : AppColors.cyanSoft,
              shape: BoxShape.circle,
            ),
            child: AppIcon(
              icon,
              size: 17,
              color: accent ? AppColors.tealDeep : AppColors.cyanDeep,
            ),
          ),
          const SizedBox(height: 8),
          AppValueTransition(
            value: value,
            child: Text(
              value,
              style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
            ),
          ),
          const SizedBox(height: 2),
          Text(
            label,
            textAlign: TextAlign.center,
            maxLines: 2,
            style: Theme.of(context).textTheme.bodySmall
                ?.copyWith(fontSize: 11.5),
          ),
        ],
      ),
    );
  }
}

class EmptyState extends StatelessWidget {
  const EmptyState({
    super.key,
    required this.icon,
    required this.title,
    this.message,
  });

  final String icon;
  final String title;
  final String? message;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 36, horizontal: 24),
      child: Column(
        children: [
          Container(
            width: 56,
            height: 56,
            alignment: Alignment.center,
            decoration: const BoxDecoration(
              color: AppColors.cyanSoft,
              shape: BoxShape.circle,
            ),
            child: AppIcon(icon, size: 24, color: AppColors.cyanDeep),
          ),
          const SizedBox(height: 14),
          Text(
            title,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.titleSmall,
          ),
          if (message != null) ...[
            const SizedBox(height: 6),
            Text(
              message!,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ],
      ),
    );
  }
}

/// Icon and text on one line, used for facts such as venue or fees.
class InfoRow extends StatelessWidget {
  const InfoRow(this.icon, this.text, {super.key, this.color});

  final String icon;
  final String text;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: AppIcon(icon, size: 15, color: color ?? AppColors.inkSoft),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                fontSize: 13.5,
                color: color ?? AppColors.inkSoft,
                height: 1.4,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Banner for notices such as read-only access or estimates.
class NoticeBox extends StatelessWidget {
  const NoticeBox(
    this.text, {
    super.key,
    this.tone = Tone.cyan,
    this.icon = 'info',
  });

  final String text;
  final Tone tone;
  final String icon;

  @override
  Widget build(BuildContext context) {
    final (bg, fg) = switch (tone) {
      Tone.teal => (AppColors.tealSoft, AppColors.tealDeep),
      Tone.success => (AppColors.successSoft, AppColors.success),
      Tone.warning => (AppColors.warningSoft, AppColors.warning),
      Tone.danger => (AppColors.dangerSoft, AppColors.danger),
      _ => (AppColors.cyanSoft, AppColors.cyanDeep),
    };
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: AppIcon(icon, size: 16, color: fg),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              text,
              style: const TextStyle(
                fontSize: 12.5,
                color: AppColors.ink,
                height: 1.4,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// A zero-duration AnimatedSize can request a second layout during layout.
/// Render the target size directly when the user has disabled motion.
class AppAnimatedSize extends StatelessWidget {
  const AppAnimatedSize({
    super.key,
    required this.child,
    this.alignment = Alignment.topCenter,
    this.duration = AppMotion.standard,
  });

  final Widget child;
  final Alignment alignment;
  final Duration duration;

  @override
  Widget build(BuildContext context) {
    if (AppMotion.reduced(context)) return child;
    return AnimatedSize(
      duration: duration,
      curve: AppMotion.move,
      alignment: alignment,
      child: child,
    );
  }
}

/// Reveal details in place. Keep their state through a reversal, but remove
/// their actions as soon as closing starts and unmount once fully closed.
class AppReveal extends StatefulWidget {
  const AppReveal({super.key, required this.expanded, required this.builder});

  final bool expanded;
  final WidgetBuilder builder;

  @override
  State<AppReveal> createState() => _AppRevealState();
}

class _AppRevealState extends State<AppReveal>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(
    vsync: this,
    value: widget.expanded ? 1 : 0,
    duration: AppMotion.standard,
    reverseDuration: AppMotion.exitOf(AppMotion.standard),
  );
  late final _progress = _controller.drive(CurveTween(curve: AppMotion.move));
  late bool _reduced;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = AppMotion.reduced(context);
    if (_reduced) _controller.value = widget.expanded ? 1 : 0;
  }

  @override
  void didUpdateWidget(AppReveal oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.expanded == widget.expanded) return;
    if (_reduced) {
      _controller.value = widget.expanded ? 1 : 0;
    } else if (widget.expanded) {
      _controller.forward();
    } else {
      _controller.reverse();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _progress,
      builder: (_, child) {
        final progress = _progress.value;
        if (progress == 0) return const SizedBox(width: double.infinity);
        return ClipRect(
          clipBehavior: progress == 1 ? Clip.none : Clip.hardEdge,
          child: Align(
            alignment: Alignment.topLeft,
            heightFactor: progress,
            child: Opacity(opacity: progress, child: child),
          ),
        );
      },
      child: IgnorePointer(
        ignoring: !widget.expanded,
        child: ExcludeFocus(
          excluding: !widget.expanded,
          child: ExcludeSemantics(
            excluding: !widget.expanded,
            child: Builder(builder: widget.builder),
          ),
        ),
      ),
    );
  }
}

/// Crossfades discrete values without exposing stale controls or labels.
class AppValueTransition extends StatefulWidget {
  const AppValueTransition({
    super.key,
    required this.value,
    required this.child,
    this.alignment = Alignment.center,
    this.duration = AppMotion.standard,
    this.useIncomingHeight = false,
  });

  final Object value;
  final Widget child;
  final Alignment alignment;
  final Duration duration;

  /// Let a surrounding AnimatedSize start shrinking as soon as the new
  /// content arrives, even while a taller outgoing panel is fading away.
  final bool useIncomingHeight;

  @override
  State<AppValueTransition> createState() => _AppValueTransitionState();
}

class _AppValueTransitionState extends State<AppValueTransition> {
  // AnimatedSwitcher keeps its original controllers while preferences change.
  // Once an exit is hidden it must not reappear when motion is re-enabled.
  Set<Key?> _hidden = const {};
  bool _settled = false;

  @override
  void didUpdateWidget(AppValueTransition oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.value != oldWidget.value) _settled = false;
  }

  @override
  Widget build(BuildContext context) {
    final reduced = AppMotion.reduced(context);
    // An interrupted entrance also stays fully visible until the next value.
    if (reduced) _settled = true;
    final effectiveDuration = reduced ? Duration.zero : widget.duration;
    return AnimatedSwitcher(
      duration: effectiveDuration,
      reverseDuration: AppMotion.exitOf(effectiveDuration),
      switchInCurve: AppMotion.enter,
      switchOutCurve: AppMotion.leave,
      transitionBuilder: _settled
          ? _instant
          : AnimatedSwitcher.defaultTransitionBuilder,
      layoutBuilder: (current, previous) {
        if (previous.isEmpty) {
          _hidden = const {};
        } else if (reduced) {
          _hidden = {for (final entry in previous) entry.key};
        }
        // A → B → A → B can leave two outgoing entries keyed A. Keep
        // only the latest of each panel, with the active one on top.
        final panels = {
          for (final entry in previous)
            if (!_hidden.contains(entry.key)) entry.key: entry,
          current?.key: ?current,
        };
        return Stack(
          alignment: widget.alignment,
          clipBehavior: widget.useIncomingHeight ? Clip.none : Clip.hardEdge,
          children: [
            for (final entry in panels.values)
              Positioned(
                key: entry.key,
                left: widget.useIncomingHeight && entry != current ? 0 : null,
                right: widget.useIncomingHeight && entry != current ? 0 : null,
                child: IgnorePointer(
                  ignoring: entry != current,
                  child: ExcludeFocus(
                    excluding: entry != current,
                    child: ExcludeSemantics(
                      excluding: entry != current,
                      child: HeroMode(enabled: entry == current, child: entry),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
      child: KeyedSubtree(key: ValueKey(widget.value), child: widget.child),
    );
  }

  // A switch already in flight keeps its original controller duration.
  static Widget _instant(Widget child, Animation<double> animation) =>
      AnimatedSwitcher.defaultTransitionBuilder(
        child,
        kAlwaysCompleteAnimation,
      );
}

/// A transparent Flutter FadeTransition normally still accepts taps.
class AppFade extends StatelessWidget {
  const AppFade({super.key, required this.opacity, required this.child});

  final Animation<double> opacity;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: opacity,
      builder: (_, child) =>
          IgnorePointer(ignoring: opacity.value == 0, child: child),
      child: FadeTransition(opacity: opacity, child: child),
    );
  }
}

/// Fades and lifts a child once. The stagger is part of the same timeline
/// so disposing a row or enabling reduced motion also cancels its delay.
class FadeIn extends StatefulWidget {
  const FadeIn({super.key, required this.child, this.index = 0})
    : _list = false,
      keepLeadingRows = false,
      stagger = true;

  /// Animate only the leading rows. Scrolling into a long list should
  /// never reveal a blank row waiting for its entrance.
  const FadeIn.list({
    super.key,
    required this.child,
    required this.index,
    this.stagger = true,
    this.keepLeadingRows = false,
  }) : _list = true;

  /// For paged slivers whose initial rows aren't already in a fixed header.
  /// Keep only the bounded entrance rows. Live chat arrivals are transient.
  final bool keepLeadingRows;
  final Widget child;
  final int index;
  final bool stagger;
  final bool _list;

  @override
  State<FadeIn> createState() => _FadeInState();
}

class _FadeInState extends State<FadeIn>
    with SingleTickerProviderStateMixin, AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive =>
      widget.keepLeadingRows && widget.index < AppMotion.entranceRows;

  @override
  void didUpdateWidget(FadeIn oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.keepLeadingRows || oldWidget.keepLeadingRows) updateKeepAlive();
  }

  // Decide once per keyed row so reordering never remounts its content.
  late final bool _skip =
      widget._list && widget.index >= AppMotion.entranceRows;
  late final AnimationController _controller;
  late final Animation<double> _curve;

  @override
  void initState() {
    super.initState();
    if (_skip) return;
    final delay = widget.stagger
        ? AppMotion.staggerFor(widget.index)
        : Duration.zero;
    final total = delay + AppMotion.standard;
    _controller = AnimationController(vsync: this, duration: total);
    _curve = _controller.drive(
      CurveTween(
        curve: Interval(
          delay.inMilliseconds / total.inMilliseconds,
          1,
          curve: AppMotion.enter,
        ),
      ),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_skip) return;
    if (AppMotion.reduced(context)) {
      _controller.value = 1;
    } else if (_controller.isDismissed) {
      _controller.forward();
    }
  }

  @override
  void dispose() {
    if (!_skip) _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    if (_skip) return widget.child;
    return AppFade(
      opacity: _curve,
      child: SlideTransition(
        position: Tween(
          begin: const Offset(0, 0.04),
          end: Offset.zero,
        ).animate(_curve),
        child: widget.child,
      ),
    );
  }
}

/// Keep the header and the small group of entering rows mounted so scrolling
/// back doesn't replay their entrance. Build the rest in the same viewport.
class AppSectionList extends StatelessWidget {
  const AppSectionList({
    super.key,
    required this.padding,
    required this.header,
    required this.rows,
    this.physics,
  });

  final EdgeInsets padding;
  final List<Widget> header;
  final SliverChildDelegate rows;
  final ScrollPhysics? physics;

  @override
  Widget build(BuildContext context) {
    return CustomScrollView(
      physics: physics,
      slivers: [
        SliverPadding(
          padding: padding.copyWith(bottom: 0),
          sliver: SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: header,
            ),
          ),
        ),
        SliverPadding(
          padding: padding.copyWith(top: 0),
          sliver: SliverList(delegate: rows),
        ),
      ],
    );
  }
}

/// Simple horizontal bars for dashboards and poll results.
class BarList extends StatelessWidget {
  const BarList({super.key, required this.items, this.accentIndex});

  /// Label and value pairs.
  final List<(String, num)> items;

  /// Index of the bar to highlight, if any.
  final int? accentIndex;

  @override
  Widget build(BuildContext context) {
    final max = items.fold<num>(0, (m, e) => e.$2 > m ? e.$2 : m);
    final reduced = AppMotion.reduced(context);
    return Column(
      children: [
        for (var i = 0; i < items.length; i++)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 5),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                MergeSemantics(
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          items[i].$1,
                          style: const TextStyle(fontSize: 13),
                        ),
                      ),
                      Text(
                        items[i].$2 is int
                            ? '${items[i].$2}'
                            : items[i].$2.toStringAsFixed(0),
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 5),
                ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: Container(
                    height: 8,
                    color: AppColors.cyanSoft,
                    alignment: Alignment.centerLeft,
                    child: AnimatedFractionallySizedBox(
                      key: ValueKey(reduced),
                      duration: reduced ? Duration.zero : AppMotion.slow,
                      curve: AppMotion.move,
                      widthFactor: max == 0
                          ? 0
                          : (items[i].$2 / max).clamp(0, 1).toDouble(),
                      heightFactor: 1,
                      child: Container(
                        color: i == accentIndex
                            ? AppColors.teal
                            : AppColors.cyan,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

/// Row of rating stars (read-only when [onChanged] is null).
class Stars extends StatelessWidget {
  const Stars(this.rating, {super.key, this.size = 14, this.onChanged});

  final double rating;
  final double size;
  final ValueChanged<int>? onChanged;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: '${rating.toStringAsFixed(1)} out of 5 stars',
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 1; i <= 5; i++)
            GestureDetector(
              onTap: onChanged == null ? null : () => onChanged!(i),
              child: Padding(
                padding: EdgeInsets.only(right: onChanged == null ? 1 : 6),
                child: AppIcon(
                  'star',
                  size: size,
                  color: i <= rating.round() ? AppColors.teal : AppColors.line,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
