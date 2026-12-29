import '../../data/models.dart';

/// A validated GPS sample. The camera can hold a course at a stop, but only
/// a recent moving observation is evidence for choosing a road segment.
class DriverFix extends Place {
  const DriverFix(
    double lat,
    double lng,
    this.time, {
    this.course,
    this.speed,
    this.accuracyMeters = 10,
    this.freshCourse = true,
  }) : super('Your location', lat, lng);

  static const maxMetersPerSecond = 70.0;
  final DateTime time;
  final double? course; // Clockwise degrees from true north.
  final double? speed; // Metres per second.
  final double accuracyMeters;
  final bool freshCourse;

  double? get movingCourse => freshCourse && (speed ?? 0) >= 2 ? course : null;

  static double turn(double from, double to) => (to - from + 180) % 360 - 180;

  DriverFix at(double lat, double lng) => DriverFix(
    lat,
    lng,
    time,
    course: course,
    speed: speed,
    accuracyMeters: accuracyMeters,
    freshCourse: freshCourse,
  );
}
