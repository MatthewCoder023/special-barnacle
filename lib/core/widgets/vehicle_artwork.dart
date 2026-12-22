import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/models.dart';
import '../theme/app_colors.dart';
import '../theme/app_motion.dart';

/// Decorative side profile for use alongside the vehicle's name.
class VehicleArtwork extends StatelessWidget {
  const VehicleArtwork({super.key, required this.vehicle, this.charging});

  final Vehicle? vehicle;

  /// Present only for the driver's charging check-in. The level is entered
  /// by the driver and never inferred from the time spent at a station.
  final ({int percent, DateTime until})? charging;

  static const fallbackAsset = 'assets/vehicles/generic.svg';
  static final _separators = RegExp(r'[\s\-\u2010-\u2015]+');

  /// Sample vehicles have no database ID. Match the whole brand and model
  /// so an unfamiliar variant never inherits another vehicle's artwork.
  static String assetFor(Vehicle? vehicle) {
    if (vehicle == null) return fallbackAsset;
    final brand = vehicle.brand.trim().toLowerCase();
    final model = vehicle.model.toLowerCase().replaceAll(_separators, '');
    return switch ((brand, model)) {
      ('byd', 'atto3') => 'assets/vehicles/byd-atto-3.png',
      ('tesla', 'model3') => 'assets/vehicles/tesla-model-3.png',
      ('byd', 'sealion6dmi') => 'assets/vehicles/byd-sealion-6-dmi.png',
      _ => fallbackAsset,
    };
  }

  @override
  Widget build(BuildContext context) {
    final asset = assetFor(vehicle);
    Widget fallback() =>
        SvgPicture.asset(fallbackAsset, excludeFromSemantics: true);

    final image = asset == fallbackAsset
        ? fallback()
        : Image.asset(
            asset,
            fit: BoxFit.contain,
            excludeFromSemantics: true,
            errorBuilder: (_, _, _) => fallback(),
          );
    return AspectRatio(
      aspectRatio: 2,
      child: Stack(
        alignment: Alignment.center,
        fit: StackFit.expand,
        children: [
          if (charging case final charge?)
            _ChargeLight(
              key: ValueKey(charge.until),
              until: charge.until,
              level: charge.percent.clamp(0, 100) / 100,
            ),
          image,
        ],
      ),
    );
  }
}

/// Only the light beneath the wheels repaints. The artwork, surrounding
/// controls and map stay outside the animation's repaint boundary.
class _ChargeLight extends StatefulWidget {
  const _ChargeLight({super.key, required this.until, required this.level});

  final DateTime until;
  final double level;

  @override
  State<_ChargeLight> createState() => _ChargeLightState();
}

class _ChargeLightState extends State<_ChargeLight> {
  late final Timer _expiry;

  @override
  void initState() {
    super.initState();
    // A sheet can stay open past expiry even without a station refresh.
    _expiry = Timer(
      widget.until.difference(DateTime.now()),
      () => setState(() {}),
    );
  }

  @override
  void dispose() {
    _expiry.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_expiry.isActive) return const SizedBox.shrink();
    final animate =
        widget.level > 0 &&
        widget.level < 1 &&
        !AppMotion.reduced(context) &&
        TickerMode.valuesOf(context).enabled &&
        ModalRoute.isCurrentOf(context) != false;
    return IgnorePointer(
      child: RepaintBoundary(
        child: animate
            ? _ChargingFlow(level: widget.level)
            : CustomPaint(painter: _ChargePainter(widget.level)),
      ),
    );
  }
}

class _ChargingFlow extends StatefulWidget {
  const _ChargingFlow({required this.level});

  final double level;

  @override
  State<_ChargingFlow> createState() => _ChargingFlowState();
}

class _ChargingFlowState extends State<_ChargingFlow>
    with SingleTickerProviderStateMixin {
  late final _phase = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 2200),
  )..repeat();

  @override
  void dispose() {
    _phase.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      CustomPaint(painter: _ChargePainter(widget.level, _phase));
}

class _ChargePainter extends CustomPainter {
  _ChargePainter(this.level, [this.phase]) : super(repaint: phase);

  final double level;
  final Animation<double>? phase;

  static final _glow = RadialGradient(
    colors: [
      AppColors.teal.withValues(alpha: .30),
      AppColors.cyan.withValues(alpha: 0),
    ],
  );
  static final _reflection = LinearGradient(
    colors: [
      AppColors.white.withValues(alpha: 0),
      AppColors.white.withValues(alpha: .68),
      AppColors.white.withValues(alpha: 0),
    ],
  );

  @override
  void paint(Canvas canvas, Size size) {
    // The three images and fallback share a wheel baseline at 83% height.
    canvas.save();
    canvas.scale(size.width / 200, size.height / 100);
    const track = Rect.fromLTWH(32, 89, 136, 5);
    const radius = Radius.circular(2.5);
    final fill = Rect.fromLTWH(
      track.left,
      track.top,
      track.width * level,
      track.height,
    );
    final bar = RRect.fromRectAndRadius(fill, radius);
    final paint = Paint();

    // A soft pool of light under the car without a blur or a saveLayer.
    canvas.save();
    canvas.translate(100, 84);
    canvas.scale(1, .18);
    const glow = Rect.fromLTRB(-86, -86, 86, 86);
    paint.shader = _glow.createShader(glow);
    canvas.drawOval(glow, paint);
    if (phase case final animation?) {
      // Let the reflected light travel between the wheels even at low charge.
      final t = animation.value;
      final spot = Rect.fromCircle(
        center: Offset(96 * t - 48, -14),
        radius: 45,
      );
      paint.shader = RadialGradient(
        colors: [
          AppColors.cyan.withValues(alpha: .62 * math.sin(math.pi * t)),
          AppColors.teal.withValues(alpha: 0),
        ],
      ).createShader(spot);
      canvas.drawOval(spot, paint);
    }
    canvas.restore();
    paint.shader = null;
    paint.color = AppColors.cyanLight;
    canvas.drawRRect(RRect.fromRectAndRadius(track, radius), paint);
    if (level > 0) {
      paint.shader = AppColors.brandGradient.createShader(fill);
      canvas.drawRRect(bar, paint);
    }
    // Sweep a reflection across the fixed fill and clear both edges before
    // looping. Only changes to the entered percentage can move the endpoint.
    if (phase case final animation?) {
      final x = fill.left - 26 + (fill.width + 52) * animation.value;
      paint.shader = _reflection.createShader(
        Rect.fromLTRB(x - 26, 89, x + 14, 94),
      );
      canvas.drawRRect(bar, paint);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_ChargePainter oldDelegate) =>
      level != oldDelegate.level || phase != oldDelegate.phase;
}
