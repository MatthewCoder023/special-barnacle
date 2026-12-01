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
  const BrandLogo({super.key, this.size = 26, this.onDark = false});

  /// Cap height of the type, roughly; the bolt is drawn a little taller.
  final double size;
  final bool onDark;

  @override
  Widget build(BuildContext context) {
    final style = TextStyle(
      fontSize: size,
      fontWeight: FontWeight.w700,
      letterSpacing: -0.4,
      height: 1,
      color: onDark ? AppColors.white : AppColors.navy,
    );
    return Semantics(
      label: 'EVyahe',
      excludeSemantics: true,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          BrandBolt(height: size * 1.2),
          SizedBox(width: size * 0.06),
          ShaderMask(
            blendMode: BlendMode.srcIn,
            shaderCallback: AppColors.brandGradient.createShader,
            child: Text('EV', style: style),
          ),
          Text('yahe', style: style),
        ],
      ),
    );
  }
}
