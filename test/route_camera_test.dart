import 'dart:math' as math;
import 'dart:ui';

import 'package:evyahe/core/location/device_location.dart';
import 'package:evyahe/data/models.dart';
import 'package:evyahe/features/route/route_camera.dart';
import 'package:flutter_test/flutter_test.dart';

const makati = Place('Makati CBD', 14.5547, 121.0244);
const alabang = Place('Alabang', 14.423, 121.031);
const batangas = Place('Batangas City', 13.7563, 121.0583);
const baguio = Place('Baguio', 16.4023, 120.596);

// Project the actual requested camera back to a flat, north-up Mapbox view.
// A fit must leave room for the pin, not just put its anchor on the edge.
Offset screen(Place p, RouteCamera camera, Size size) {
  double mercator(double lat) => math.log(math.tan((90 + lat) * math.pi / 360));
  final world = 512 * math.pow(2, camera.zoom);
  return size.center(Offset.zero) +
      Offset(
        world * (p.lng - camera.center.lng) / 360,
        world * (mercator(camera.center.lat) - mercator(p.lat)) / (2 * math.pi),
      );
}

void main() {
  test(
    'following widens with speed and closes in on the next turn or stop',
    () {
      const view = Rect.fromLTWH(20, 110, 330, 380);
      FollowFrame frame(double speed, double? nextKm, {double? heading = 90}) =>
          FollowFrame(
            DriverFix(
              makati.lat,
              makati.lng,
              DateTime.utc(2026),
              course: heading,
              speed: speed,
            ),
            nextKm,
          );

      final slow = frame(5, 2);
      final road = frame(28, 2);
      final near = frame(28, 0.06);
      expect(road.zoom, lessThan(slow.zoom));
      expect(road.anchor(view).dy, greaterThan(slow.anchor(view).dy));
      expect(near.zoom, greaterThan(road.zoom));
      expect(near.anchor(view).dy, lessThan(road.anchor(view).dy));
      expect(frame(28, 0).anchor(view), view.center);
      expect(frame(28, null).zoom, road.zoom);
      expect(frame(0, 1, heading: null).anchor(view), view.center);
      expect(FollowFrame(makati, null).bearing, 0);
      expect(FollowFrame(makati, null).anchor(view), view.center);
      const narrow = Rect.fromLTWH(0, 140, 360, 48);
      expect(road.anchor(narrow), narrow.center);
      expect(DriverFix.turn(359, 1), 2);
      expect(DriverFix.turn(1, 359), -2);
    },
  );

  test(
    'rotated live camera keeps the driver clear of panels at the map boundary',
    () {
      final edge = Place('', RouteCamera.region.top, RouteCamera.region.right);
      for (final (size, view) in const [
        (Size(390, 844), Rect.fromLTRB(0, 195, 390, 530)),
        (Size(914, 412), Rect.fromLTRB(32, 126, 442, 260)),
      ]) {
        for (final bearing in [0.0, 45.0, 90.0, 180.0, 270.0, 359.0]) {
          final fix = DriverFix(
            edge.lat,
            edge.lng,
            DateTime.utc(2026),
            course: bearing,
            speed: 20,
          );
          final follow = FollowFrame(fix, 1);
          final camera = RouteCamera.fit([fix], size, view, follow: follow)!;
          expect(camera.bearing, bearing);
          final center = size.center(Offset.zero);
          final unrotated = screen(fix, camera, size) - center;
          final radians = bearing * math.pi / 180;
          final c = math.cos(radians), s = math.sin(radians);
          final actual =
              center +
              Offset(
                c * unrotated.dx + s * unrotated.dy,
                c * unrotated.dy - s * unrotated.dx,
              );
          expect((actual - follow.anchor(view)).distance, lessThan(0.001));
          expect(view.deflate(24).contains(actual), isTrue);
          expect(actual.dy, greaterThan(view.center.dy));
          final overlay = RouteCamera.screenPoint(
            fix,
            camera.center,
            camera.zoom,
            camera.bearing,
            center,
          );
          expect((overlay - actual).distance, lessThan(0.001));
          final bounds = camera.bounds;
          final se = screen(Place('', bounds.top, bounds.right), camera, size);
          expect(
            se.dx - center.dx,
            greaterThanOrEqualTo(c.abs() * center.dx + s.abs() * center.dy),
          );
          expect(
            se.dy - center.dy,
            greaterThanOrEqualTo(s.abs() * center.dx + c.abs() * center.dy),
          );
          expect(RouteCamera.fit([fix, alabang], size, view)!.bearing, 0);
        }
      }
    },
  );

  test('a point east of the driver is above the pin when heading east', () {
    const p = Offset(110, 200);
    const east = Place('', 14.5547, 121.0254);
    final screenPoint = RouteCamera.screenPoint(east, makati, 16, 90, p);
    expect(screenPoint.dx, closeTo(p.dx, 0.001));
    expect(screenPoint.dy, closeTo(p.dy - 93.207, 0.001));
  });

  test(
    'portrait, landscape and restored portrait frame all route vertices',
    () {
      const portrait = Size(412, 914);
      const views = [
        (portrait, Rect.fromLTRB(0, 162, 412, 302)),
        (Size(914, 412), Rect.fromLTRB(32, 126, 442, 260)),
        (portrait, Rect.fromLTRB(0, 140, 412, 576)),
      ];
      for (final (size, view) in views) {
        for (final route in const [
          [makati, alabang, batangas],
          [makati, baguio],
          [batangas, Place('Detour', 14.0, 119.7), makati],
        ]) {
          final camera = RouteCamera.fit(route, size, view)!;
          for (final p in route) {
            final pixel = screen(p, camera, size);
            expect(
              view.deflate(30).contains(pixel),
              isTrue,
              reason: '${p.name} at $pixel in $view',
            );
          }
          // Native bounds must also allow the map behind the sheet.
          final bounds = camera.bounds;
          final nw = screen(
            Place('', bounds.bottom, bounds.left),
            camera,
            size,
          );
          final se = screen(Place('', bounds.top, bounds.right), camera, size);
          expect(nw.dx, lessThanOrEqualTo(0));
          expect(nw.dy, lessThanOrEqualTo(0));
          expect(se.dx, greaterThanOrEqualTo(size.width));
          expect(se.dy, greaterThanOrEqualTo(size.height));
        }
      }
    },
  );

  test('a live fix restores normal bounds and centers within the free map', () {
    const size = Size(390, 844);
    const visible = Rect.fromLTRB(0, 200, 390, 400);
    final trip = RouteCamera.fit([makati, batangas], size, visible)!;
    expect(trip.bounds.top, lessThan(RouteCamera.region.top));
    final fix = RouteCamera.fit([makati], size, visible)!;
    expect(fix.bounds, RouteCamera.region);
    expect(fix.zoom, closeTo(16, 0.001));
    expect(
      (screen(makati, fix, size) - visible.center).distance,
      lessThan(0.001),
    );
    expect(RouteCamera.fit([makati, makati], size, visible)!.zoom, fix.zoom);
    expect(RouteCamera.fit([], size, visible), isNull);
    expect(RouteCamera.fit([makati], Size.zero, visible), isNull);
  });
}
