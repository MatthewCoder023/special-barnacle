import '../core/location/driver_fix.dart';
import '../data/models.dart';
import 'charging_rules.dart';
import 'route_comparison.dart';
import 'route_guidance.dart';
import 'route_planner.dart';
import 'trip_plan.dart';

/// Evidence and estimated travel since leaving a live route. A stationary
/// phone, duplicate fix or app rebuild must not confirm a departure.
class RouteDeviation {
  RouteDeviation(this._previous);

  static const corridorKm = 0.06;
  Place _previous;
  Place? _first;
  int _fixes = 0;
  double _km = 0;
  bool _confirmed = false;
  Place? _failedAt;
  bool _retried = false;

  /// Only count evidence strong enough to request a reroute. A single
  /// misplaced GPS point must not consume battery.
  double get confirmedKm => _confirmed ? _km : 0;
  double distanceToRejoin(Place fix) =>
      _confirmed ? _km + _distance(_previous, fix) : 0;

  static double _distance(Place a, Place b) =>
      Geo.haversineKm(a.lat, a.lng, b.lat, b.lng);

  bool record(Place fix) {
    if (fix is DriverFix && (fix.speed ?? double.infinity) < 1) return false;
    final distance = _distance(_previous, fix);
    if (_fixes > 0 && distance < 0.005) return false;
    _first ??= fix;
    _km += distance;
    _previous = fix;
    _fixes++;
    // Alternating jitter between two nearby positions is not forward travel.
    final confirmed = _fixes >= 3 && _distance(_first!, fix) >= 0.01;
    if (confirmed) _confirmed = true;
    return confirmed;
  }

  void failedAt(Place? fix) => _failedAt = fix;

  /// A replacement road may miss a driver who moved while it was loading.
  /// Allow one automatic retry per deviation, only after further movement
  /// and the session's existing cooldown. Manual retry remains available.
  bool takeRetry(Place fix) {
    final failed = _failedAt;
    if (_retried || failed == null || _distance(failed, fix) < 0.05) {
      return false;
    }
    _retried = true;
    return true;
  }

  /// Use only eligible road routes that still cover the driver's latest
  /// position. Prefer the selected itinerary's remaining chargers when the
  /// planner can verify them again. Otherwise use the ranked road options.
  static RouteOption? choose({
    required RouteComparison comparison,
    required RouteGuidance guidance,
    required TripPlan request,
    required Place fix,
    required Set<String> excluded,
  }) {
    final remaining = guidance.route.stops;
    final next = guidance.atCharger ?? guidance.next.stop;
    final upcoming = next == null
        ? const <ChargingStop>[]
        : remaining
              .skip(remaining.indexOf(next))
              .where((s) => !excluded.contains(s.station.id))
              .toList();
    RouteOption? best;
    for (final candidate in comparison.eligible) {
      if (candidate.estimated ||
          candidate.stops.any((s) => excluded.contains(s.station.id)) ||
          !candidate.km.isFinite ||
          candidate.km <= 0 ||
          candidate.points.length < 2 ||
          _distance(candidate.points.first, request.origin) > corridorKm ||
          (_distance(candidate.points.last, request.destination) > 0.1 &&
              _distance(candidate.points.last, guidance.route.points.last) >
                  0.1)) {
        continue;
      }
      final match = candidate.corridor.matchDrive(
        fix,
        previousFix: request.origin,
        maxOffset: corridorKm,
        previousKm: 0,
      );
      if (match == null ||
          (match.along >= candidate.km &&
              _distance(fix, candidate.points.last) > 0.02)) {
        continue;
      }
      best ??= candidate;
      if (upcoming.isEmpty) break;
      if (candidate.stops.length == upcoming.length &&
          upcoming.indexed.every(
            (entry) =>
                candidate.stops[entry.$1].station.id == entry.$2.station.id,
          )) {
        return candidate;
      }
    }
    return best;
  }
}
