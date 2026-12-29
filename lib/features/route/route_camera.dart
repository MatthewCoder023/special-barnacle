import 'dart:math' as math;
import 'dart:ui';

import '../../core/config/mapbox_config.dart';
import '../../core/location/device_location.dart';
import '../../data/models.dart';

/// Live framing shared by both maps. A route preview always stays north-up.
class FollowFrame {
  const FollowFrame._(this.bearing, this.zoom, this._ahead);

  factory FollowFrame(Place fix, double? nextKm) {
    if (fix is! DriverFix) return const FollowFrame._(0, 16, 0);
    // Widen gradually above city speeds, then tighten approaching a turn
    // or stop. Keep the driver centered until direction is known.
    final fast = (((fix.speed ?? 0) - 8) / 20).clamp(0.0, 1.0);
    final approach = (1 - (nextKm ?? 1) / 0.25).clamp(0.0, 1.0);
    final zoom = lerpDouble(16 - 1.4 * fast, 16.4, approach)!;
    final ahead = fix.course == null
        ? 0.0
        : (0.12 + 0.08 * fast) * (1 - approach);
    return FollowFrame._(fix.course ?? 0, zoom, ahead);
  }

  final double bearing;
  final double zoom;
  final double _ahead;

  Offset anchor(Rect visible) {
    final room = math.max(0.0, visible.height / 2 - 28);
    return visible.center + Offset(0, math.min(room, visible.height * _ahead));
  }
}

/// Clockwise rotation in screen coordinates (east, south).
Offset rotateOffset(Offset point, double degrees) {
  if (degrees == 0) return point;
  final radians = degrees * math.pi / 180;
  final c = math.cos(radians), s = math.sin(radians);
  return Offset(point.dx * c - point.dy * s, point.dx * s + point.dy * c);
}

/// A flat Mapbox camera, measured in logical pixels. The native view fills
/// the screen, but the route belongs in the rectangle left by Flutter's panels.
class RouteCamera {
  const RouteCamera._(
    this.center,
    this.zoom,
    this.bearing,
    this.bounds,
    this.northWest,
    this.southEast,
  );

  final Place center;
  final double zoom;
  final double bearing;

  // Checking these two corners covers every vertex without passing the
  // entire polyline back to the platform after fitting.
  final Place northWest;
  final Place southEast;

  /// Longitude and latitude limits, south at the minimum y.
  final Rect bounds;
  static const region = Rect.fromLTRB(
    MapboxConfig.luzonWest,
    MapboxConfig.luzonSouth,
    MapboxConfig.luzonEast,
    MapboxConfig.luzonNorth,
  );

  // Web Mercator coordinates in a 512-point world at zoom zero.
  static Offset _project(Place point) {
    final s = math.sin(point.lat.clamp(-85.0, 85.0) * math.pi / 180);
    return Offset(
      (point.lng + 180) / 360 * 512,
      (0.5 - math.log((1 + s) / (1 - s)) / (4 * math.pi)) * 512,
    );
  }

  static Place _unproject(Offset point) {
    final y = (1 - 2 * point.dy / 512) * math.pi;
    return Place(
      '',
      math.atan((math.exp(y) - math.exp(-y)) / 2) * 180 / math.pi,
      point.dx * 360 / 512 - 180,
    );
  }

  /// Project the live arrow using the actual camera, including during a
  /// gesture or native easing, without sending marker frames to the SDK.
  static Offset screenPoint(
    Place point,
    Place center,
    double zoom,
    double bearing,
    Offset pixelCenter,
  ) {
    final delta =
        (_project(point) - _project(center)) * math.pow(2, zoom).toDouble();
    return pixelCenter + rotateOffset(delta, -bearing);
  }

  static RouteCamera? fit(
    List<Place> points,
    Size size,
    Rect visible, {
    FollowFrame? follow,
  }) {
    if (points.isEmpty || size.isEmpty || visible.isEmpty) return null;
    assert(follow == null || points.length == 1);
    final first = _project(points.first);
    var extent = Rect.fromPoints(first, first);
    for (final point in points.skip(1)) {
      final p = _project(point);
      extent = extent.expandToInclude(Rect.fromPoints(p, p));
    }
    // Leave room for the pin above its coordinate and the label below it.
    final width = visible.width - 2 * math.min(44.0, visible.width / 4);
    final height = visible.height - 2 * math.min(42.0, visible.height / 4);
    final scale = follow != null
        ? math.pow(2, follow.zoom).toDouble()
        : math.min(
            65536.0, // Zoom 16 for a single fix or a very short route.
            math.min(width / extent.width, height / extent.height),
          );
    // Apply the offset once, without leaving native camera padding from the
    // previous orientation on the map during a resize.
    final bearing = follow?.bearing ?? 0;
    final offset =
        size.center(Offset.zero) - (follow?.anchor(visible) ?? visible.center);
    final center = extent.center + rotateOffset(offset, bearing) / scale;
    // The SDK can constrain the whole map, including the part behind the
    // sheet. Allow only the additional space needed for this particular fit.
    final axis = rotateOffset(const Offset(1, 0), bearing);
    final c = axis.dx.abs(), s = axis.dy.abs();
    final half =
        Offset(
          (c * size.width + s * size.height) / 2 + 1,
          (s * size.width + c * size.height) / 2 + 1,
        ) /
        scale;
    final nw = _unproject(center - half);
    final se = _unproject(center + half);
    return RouteCamera._(
      _unproject(center),
      math.log(scale) / math.ln2,
      bearing,
      region.expandToInclude(Rect.fromLTRB(nw.lng, se.lat, se.lng, nw.lat)),
      _unproject(extent.topLeft),
      _unproject(extent.bottomRight),
    );
  }
}
