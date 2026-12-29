import 'package:evyahe/core/location/driver_fix.dart';
import 'package:evyahe/data/models.dart';
import 'package:evyahe/domain/route_corridor.dart';
import 'package:evyahe/domain/route_deviation.dart';
import 'package:flutter_test/flutter_test.dart';

// Approximate metre offsets from a Luzon origin, for readable road shapes.
Place point(double east, [double north = 0]) =>
    Place('', 14.55 + north / 111200, 121 + east / 107640);

DriverFix gps(
  double east,
  double north,
  int seconds, {
  double? course,
  double speed = 10,
  bool fresh = true,
}) {
  final p = point(east, north);
  return DriverFix(
    p.lat,
    p.lng,
    DateTime.utc(2026).add(Duration(seconds: seconds)),
    speed: speed,
    course: course,
    freshCourse: fresh,
  );
}

RoadMatch? match(
  RouteCorridor road,
  Place fix,
  Place previous,
  double meters,
) => road.matchDrive(
  fix,
  previousFix: previous,
  previousKm: meters / 1000,
  maxOffset: RouteDeviation.corridorKm,
);

void main() {
  test('a pre-drive heading at a shared endpoint cannot skip a short loop', () {
    final road = RouteCorridor([point(0), point(20), point(0)], 0.04);
    final start = gps(0, 0, 0, course: 270);
    expect(match(road, start, start, 0)!.along, 0);
    final outbound = gps(18, 0, 2, course: 90);
    expect(match(road, outbound, start, 0)!.along, closeTo(0.018, 0.0001));
    expect(
      match(road, gps(0, 0, 5, course: 270), outbound, 18)!.along,
      closeTo(0.04, 0.0001),
    );
  });

  test('parallel return lane cannot skip the outward leg or change charger projections', () {
    final road = RouteCorridor([
      point(0),
      point(200),
      point(200, 12),
      point(0, 12),
    ], 0.412);
    final fix = gps(120, 9, 2, course: 90);
    final drive = match(road, fix, gps(100, 0, 0), 100)!;
    expect(drive.along, closeTo(0.120, 0.001));
    expect(drive.position.lat, closeTo(point(120).lat, 1e-8));
    expect(drive.position.lng, fix.lng);
    expect((drive.position as DriverFix).time, fix.time);
    expect(fix.lat, point(120, 9).lat);
    final nearest = road.project(fix.lat, fix.lng, maxOffset: 0.06)!;
    expect(nearest.along, closeTo(0.292, 0.001));
    final returning = match(
      road,
      gps(120, 3, 4, course: 270),
      gps(140, 12, 2),
      272,
    )!;
    expect(returning.along, closeTo(0.292, 0.001));
  });

  test(
    'continuity resolves a noisy crossing even without speed or direction',
    () {
      final road = RouteCorridor([
        point(0),
        point(200),
        point(200, 100),
        point(100, 100),
        point(100, -100),
      ], 0.6);
      final fix = point(101, 9);
      expect(match(road, fix, point(90), 90)!.along, closeTo(0.101, 0.001));
      expect(
        match(road, point(109, 1), point(100, 20), 480)!.along,
        closeTo(0.499, 0.001),
      );
    },
  );

  test('fresh course resolves an unsampled U-turn, held headings do not', () {
    final road = RouteCorridor([
      point(0),
      point(100),
      point(100),
      point(0),
    ], 0.2);
    final previous = gps(95, 0, 0);
    double progress(DriverFix fix) => match(road, fix, previous, 95)!.along;
    expect(progress(gps(90, 0, 2, course: 270)), closeTo(0.110, 0.001));
    expect(
      progress(gps(90, 0, 2, course: 270, fresh: false)),
      closeTo(0.090, 0.001),
    );
    expect(
      progress(gps(90, 0, 2, course: 270, speed: 0)),
      closeTo(0.090, 0.001),
    );
    expect(progress(gps(90, 0, 2, course: 90)), closeTo(0.090, 0.001));
    expect(
      match(road, point(90), point(100), 100)!.along,
      closeTo(0.110, 0.001),
    );
  });

  test('a quick hop across a long loop cannot finish a drive, recovery can rejoin later', () {
    final road = RouteCorridor([
      point(0),
      point(600),
      point(600, 70),
      point(0, 70),
    ], 1.27);
    final previous = gps(10, 0, 0);
    expect(match(road, gps(10, 70, 1), previous, 10), isNull);
    expect(
      match(road, gps(10, 70, 50), previous, 10)!.along,
      closeTo(1.26, 0.001),
    );
    expect(
      match(road, gps(10, 0, 1), previous, 10)!.along,
      closeTo(0.01, 0.001),
    );
  });

  test('only close, aligned fixes move the marker to the road', () {
    final road = RouteCorridor([point(0), point(100)], 0.1);
    final previous = gps(10, 0, 0);
    for (final fix in [gps(30, 24, 2), gps(30, 6, 2, course: 270)]) {
      expect(match(road, fix, previous, 10)!.position, same(fix));
    }
    final aligned = gps(30, 6, 2, course: 90);
    final marker = match(road, aligned, previous, 10)!.position as DriverFix;
    expect(marker.lat, point(30).lat);
    expect(marker.course, aligned.course);
    expect(marker.speed, aligned.speed);
    expect(match(road, gps(30, 75, 2), previous, 10), isNull);
    expect(
      match(RouteCorridor([point(0), point(0)], 0), aligned, previous, 0),
      isNull,
    );
  });
}
