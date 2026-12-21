import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/app_colors.dart';

/// The EVyahe thunderbolt from the brand guide (`assets/brand/bolt.svg`),
/// in its own teal-to-blue facets.
class BrandBolt extends StatelessWidget {
  const BrandBolt({super.key, this.height = 28});

  final double height;

  /// The bolt's width-to-height ratio in the SVG.
  static const aspect = 508 / 862;

  @override
  Widget build(BuildContext context) {
    return SvgPicture.asset(
      'assets/brand/bolt.svg',
      height: height,
      width: height * aspect,
      excludeFromSemantics: true,
    );
  }
}

/// The EVyahe wordmark: the bolt, "EV" in the teal-to-cyan sweep and "yahe"
/// in Midnight Navy, as in the brand guide. [onDark] switches "yahe" to
/// white for navy backgrounds.
class BrandLogo extends StatelessWidget {
  const BrandLogo({
    super.key,
    this.size = 26,
    this.onDark = false,
    this.reveal,
  });

  /// Cap height of the type, roughly; the bolt is drawn a little taller.
  final double size;
  final bool onDark;

  /// Only the startup screens opt into the one-time wordmark entrance.
  final Animation<double>? reveal;

  @override
  Widget build(BuildContext context) {
    final style = TextStyle(
      fontSize: size,
      fontWeight: FontWeight.w700,
      letterSpacing: -0.4,
      height: 1,
      color: onDark ? AppColors.white : AppColors.navy,
    );
    final wordmark = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        ShaderMask(
          blendMode: BlendMode.srcIn,
          shaderCallback: AppColors.brandGradient.createShader,
          child: Text('EV', style: style),
        ),
        Text('yahe', style: style),
      ],
    );
    final progress = reveal;
    return Semantics(
      label: 'EVyahe',
      excludeSemantics: true,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          BrandBolt(height: size * 1.2),
          SizedBox(width: size * 0.06),
          if (progress == null)
            wordmark
          else
            FadeTransition(
              opacity: progress,
              child: SlideTransition(
                position: Tween(
                  begin: const Offset(0.04, 0),
                  end: Offset.zero,
                ).animate(progress),
                child: wordmark,
              ),
            ),
        ],
      ),
    );
  }
}
