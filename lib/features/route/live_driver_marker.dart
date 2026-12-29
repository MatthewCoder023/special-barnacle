import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../core/location/device_location.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_motion.dart';
import '../../core/widgets/basics.dart';
import '../../data/models.dart';
import '../../domain/charging_rules.dart' show Geo;

/// Paint only between measured fixes. This widget never feeds a position
/// back to the session, route line, battery estimates or voice guidance.
class LiveDriverMarker extends StatefulWidget {
  const LiveDriverMarker({
    super.key,
    required this.fix,
    required this.signalLost,
    required this.mapBearing,
    required this.project,
    this.size = 46,
  });

  final Place fix;
  final bool signalLost;
  final double mapBearing;
  final Offset Function(Place) project;
  final double size;

  @override
  State<LiveDriverMarker> createState() => _LiveDriverMarkerState();
}

class _LiveDriverMarkerState extends State<LiveDriverMarker>
    with SingleTickerProviderStateMixin {
  late final _move = AnimationController(
    vsync: this,
    duration: AppMotion.slow,
    value: 1,
  );
  bool _animate = false;
  late Place _from = widget.fix;
  double? _fromCourse;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _animate =
        !AppMotion.reduced(context) && TickerMode.valuesOf(context).enabled;
    if (!_animate && _move.isAnimating) _move.value = 1;
  }

  static double? _course(Place fix) => fix is DriverFix ? fix.course : null;

  (Place, double?) _pose(Place to) {
    final course = _course(to);
    if (_move.isCompleted) return (to, course);
    final t = AppMotion.move.transform(_move.value);
    final point = Place(
      '',
      _from.lat + (to.lat - _from.lat) * t,
      _from.lng + (to.lng - _from.lng) * t,
    );
    final start = _fromCourse;
    if (start == null || course == null) return (point, course);
    return (point, start + DriverFix.turn(start, course) * t);
  }

  @override
  void didUpdateWidget(LiveDriverMarker oldWidget) {
    super.didUpdateWidget(oldWidget);
    final from = oldWidget.fix, to = widget.fix;
    if (widget.signalLost || oldWidget.signalLost || !_animate) {
      if (_move.isAnimating) _move.value = 1;
      return;
    }
    if (identical(from, to)) return; // A camera frame, not a new fix.
    if ((from is DriverFix &&
            to is DriverFix &&
            to.time.difference(from.time) > const Duration(seconds: 5)) ||
        Geo.haversineKm(from.lat, from.lng, to.lat, to.lng) > 0.1) {
      _move.value = 1;
      return;
    }
    // Retarget from the visible pose when a second update arrives mid-move.
    final (point, course) = _pose(from);
    _from = point;
    _fromCourse = course;
    _move.forward(from: 0);
  }

  @override
  void dispose() {
    _move.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _move,
    builder: (context, _) {
      final (point, course) = _pose(widget.fix);
      final at = widget.project(point);
      return Positioned(
        left: at.dx - widget.size / 2,
        top: at.dy - widget.size / 2,
        width: widget.size,
        height: widget.size,
        child: IgnorePointer(
          child: DriverMarker(
            direction: course == null ? null : course - widget.mapBearing,
          ),
        ),
      );
    },
  );
}

/// The driver's position: an arrow in a ringed disc.
class DriverMarker extends StatelessWidget {
  const DriverMarker({super.key, this.direction = 0});

  final double? direction;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: 'Your position',
      child: Container(
        decoration: BoxDecoration(
          color: AppColors.cyan.withValues(alpha: 0.35),
          shape: BoxShape.circle,
        ),
        padding: const EdgeInsets.all(7),
        child: Container(
          decoration: BoxDecoration(
            color: AppColors.ink,
            shape: BoxShape.circle,
            border: Border.all(color: AppColors.white, width: 2.5),
          ),
          alignment: Alignment.center,
          // The asset points northeast at zero rotation.
          child: direction == null
              ? null
              : Transform.rotate(
                  angle: (direction! - 45) * math.pi / 180,
                  child: const AppIcon(
                    'route',
                    size: 14,
                    color: AppColors.white,
                  ),
                ),
        ),
      ),
    );
  }
}
