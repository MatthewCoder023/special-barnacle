import 'dart:math' as math;

import '../core/location/driver_fix.dart';
import '../data/models.dart';
import 'charging_rules.dart';

typedef _Projection = ({
  Place a,
  Place b,
  double fraction,
  double along,
  double offset,
});

/// Distances use route kilometres. Only the marker uses [position].
typedef RoadMatch = ({
  double along,
  double offset,
  bool atVertex,
  Place position,
});

/// Projects chargers and GPS fixes onto a road line in driving order. Build the
/// segment lengths once per route, not once for every station in the directory.
class RouteCorridor {
  RouteCorridor(List<Place> points, this.km) {
    for (var i = 1; i < points.length; i++) {
      final a = points[i - 1], b = points[i];
      final length = Geo.haversineKm(a.lat, a.lng, b.lat, b.lng);
      if (length == 0) continue;
      _segments.add((a: a, b: b, start: _length, length: length));
      _length += length;
    }
  }

  final double km;
  final _segments = <({Place a, Place b, double start, double length})>[];
  double _length = 0;

  /// Distance along the route and lateral distance from it, in km. Mapbox
  /// leg distances are authoritative once a waypoint route has been checked.
  ({double along, double offset})? locate(Station station) => project(
    station.lat,
    station.lng,
    maxOffset: ChargingRules.stopCorridorKm,
  );

  /// At a crossing, prefer the equally close segment nearest the driver's
  /// previous progress. Ignore remote segments before doing any projections.
  ({double along, double offset})? project(
    double lat,
    double lng, {
    required double maxOffset,
    double? previousKm,
  }) {
    double? along;
    var closest = maxOffset;
    for (final p in _projections(lat, lng, maxOffset)) {
      final candidate = p.along, distance = p.offset;
      if (along != null) {
        if (previousKm != null &&
            (distance - closest).abs() <= 0.003 &&
            ((candidate - along).abs() > 0.05 ||
                (distance - closest).abs() < 1e-9)) {
          final delta =
              (candidate - previousKm).abs() - (along - previousKm).abs();
          if (delta > 1e-6 || (delta.abs() <= 1e-6 && candidate < along)) {
            continue;
          }
        } else if (distance >= closest) {
          continue;
        }
      }
      closest = distance;
      along = candidate;
    }
    return along == null ? null : (along: along, offset: closest);
  }

  /// Compare nearby roads in driving order. A crossing may be a much
  /// later part of this same route, even when its line is a few metres closer.
  RoadMatch? matchDrive(
    Place fix, {
    required Place previousFix,
    required double previousKm,
    required double maxOffset,
  }) {
    if (km <= 0 || _length == 0) return null;
    final moved = Geo.haversineKm(
      previousFix.lat,
      previousFix.lng,
      fix.lat,
      fix.lng,
    );
    // On an out-and-back trip the start and finish can be the very same
    // point. A course recorded before starting isn't evidence of a return.
    final atStart = previousKm == 0 && moved < 0.005;
    final course = !atStart && fix is DriverFix ? fix.movingCourse : null;
    final jumpPenalty = atStart ? maxOffset : 0.035;
    // A short GPS interval also bounds travel *along* the line. The straight
    // distance check alone cannot catch a jump around a loop or across a bridge.
    var maxTravel = double.infinity;
    if (fix is DriverFix && previousFix is DriverFix) {
      final elapsed = fix.time.difference(previousFix.time);
      if (elapsed > Duration.zero && elapsed <= const Duration(seconds: 30)) {
        maxTravel =
            (DriverFix.maxMetersPerSecond * elapsed.inMilliseconds / 1000 +
                previousFix.accuracyMeters +
                fix.accuracyMeters +
                10) /
            1000;
      }
    }
    _Projection? best;
    var bestScore = double.infinity;
    var bestTurn = 0.0;
    for (final p in _projections(fix.lat, fix.lng, maxOffset)) {
      final travel = (p.along - previousKm) * _length / km;
      if (travel > maxTravel) continue;
      // Prefer a continuous path through a junction. Allow bends and sparse
      // fixes, and let a clearly closer road win after a signal gap.
      final remote = travel.abs() > 2 * moved + 0.05;
      var score = p.offset + (remote ? jumpPenalty : 0);
      var turn = 0.0;
      if (course != null) {
        final east = (p.b.lng - p.a.lng) * math.cos(fix.lat * math.pi / 180);
        final bearing = math.atan2(east, p.b.lat - p.a.lat) * 180 / math.pi;
        turn = DriverFix.turn(course, bearing).abs();
        // Direction can break a close tie, but cannot pin the phone to a
        // distant parallel road when the driver turns.
        score += 0.018 * (turn / 180);
      }
      if (best != null && (score - bestScore).abs() < 1e-6) {
        final delta =
            (p.along - previousKm).abs() - (best.along - previousKm).abs();
        if (delta > 1e-6 || (delta.abs() <= 1e-6 && p.along < best.along)) {
          continue;
        }
      } else if (score >= bestScore) {
        continue;
      }
      best = p;
      bestScore = score;
      bestTurn = turn;
    }
    if (best == null) return null;
    Place position = fix;
    if (fix is DriverFix &&
        best.offset > 1e-6 &&
        best.offset * 1000 <= (fix.accuracyMeters + 4).clamp(8, 18) &&
        bestTurn <= 60) {
      position = fix.at(
        best.a.lat + (best.b.lat - best.a.lat) * best.fraction,
        best.a.lng + (best.b.lng - best.a.lng) * best.fraction,
      );
    }
    return (
      along: best.along,
      offset: best.offset,
      atVertex: best.fraction == 0 || best.fraction == 1,
      position: position,
    );
  }

  Iterable<_Projection> _projections(
    double lat,
    double lng,
    double maxOffset,
  ) sync* {
    final pad = maxOffset / 100;
    for (final segment in _segments) {
      final a = segment.a, b = segment.b;
      // Skip distant segments before doing a projection. At Luzon latitudes
      // one degree in either direction spans more than 100 km.
      if (lat < math.min(a.lat, b.lat) - pad ||
          lat > math.max(a.lat, b.lat) + pad ||
          lng < math.min(a.lng, b.lng) - pad ||
          lng > math.max(a.lng, b.lng) + pad) {
        continue;
      }
      final projection = Geo.projectToSegment(
        lat,
        lng,
        a.lat,
        a.lng,
        b.lat,
        b.lng,
      );
      final distance = projection.distance;
      if (!distance.isFinite || distance > maxOffset) continue;
      final candidate =
          (segment.start + projection.fraction * segment.length) / _length * km;
      yield (
        a: a,
        b: b,
        fraction: projection.fraction,
        along: candidate,
        offset: distance,
      );
    }
  }
}
