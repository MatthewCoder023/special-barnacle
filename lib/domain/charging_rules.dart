import 'dart:math' as math;

import '../data/models.dart';

/// Distance helpers.
///
/// [roadKm] and [travelMinutes] estimate road distance and time from the
/// straight-line distance. They are used for ranking stations, choosing
/// charging stops and in sample mode; signed-in route options are measured
/// on real roads by `MapboxRouteService`, and screens label estimates.
class Geo {
  Geo._();

  static const _earthKm = 6371.0;

  /// Straight-line distance by the haversine formula.
  static double haversineKm(
    double lat1,
    double lng1,
    double lat2,
    double lng2,
  ) {
    final dLat = _rad(lat2 - lat1);
    final dLng = _rad(lng2 - lng1);
    final a =
        math.pow(math.sin(dLat / 2), 2) +
        math.cos(_rad(lat1)) *
            math.cos(_rad(lat2)) *
            math.pow(math.sin(dLng / 2), 2);
    return 2 * _earthKm * math.asin(math.sqrt(a));
  }

  /// Estimated road distance: straight line times a detour factor.
  static double roadKm(double lat1, double lng1, double lat2, double lng2) =>
      haversineKm(lat1, lng1, lat2, lng2) * 1.3;

  /// Estimated travel time at an average of 35 km/h.
  static double travelMinutes(double roadKm) => roadKm / 35 * 60;

  /// Shortest distance from a point to the straight segment A–B, in km.
  static double distanceToSegmentKm(
    double lat,
    double lng,
    double aLat,
    double aLng,
    double bLat,
    double bLng,
  ) => projectToSegment(lat, lng, aLat, aLng, bLat, bLng).distance;

  static ({double distance, double fraction}) projectToSegment(
    double lat,
    double lng,
    double aLat,
    double aLng,
    double bLat,
    double bLng,
  ) {
    // Local flat projection is accurate enough over these distances.
    final kx = 111.32 * math.cos(_rad((aLat + bLat) / 2));
    const ky = 110.57;
    final px = (lng - aLng) * kx, py = (lat - aLat) * ky;
    final bx = (bLng - aLng) * kx, by = (bLat - aLat) * ky;
    final len2 = bx * bx + by * by;
    final t = len2 == 0 ? 0.0 : ((px * bx + py * by) / len2).clamp(0.0, 1.0);
    final dx = px - bx * t, dy = py - by * t;
    return (distance: math.sqrt(dx * dx + dy * dy), fraction: t);
  }

  static double _rad(double deg) => deg * math.pi / 180;
}

/// Latest status of a station, from reports in the last 24 hours.
enum StationCondition {
  working('Reported working'),
  unknown('No recent report'),
  notWorking('Reported not working');

  const StationCondition(this.label);
  final String label;
}

/// One station evaluated for the driver's vehicle and battery level.
class StationOption {
  StationOption({
    required this.station,
    required this.trip,
    required this.connector,
    required this.condition,
    required this.waiting,
  });

  final Station station;
  final RangeCheck trip;
  final StationConnector? connector;
  double get roadKm => trip.roadKm;
  double get minutes => Geo.travelMinutes(roadKm);
  bool get passes => trip.passes;
  double get batteryAfterRoundTrip => trip.batteryAfterRoundTrip;
  double get batteryOnArrival => trip.batteryOnArrival;
  final StationCondition condition;
  final int waiting;
}

class Recommendation {
  Recommendation(this.options, {this.fallback});

  /// Up to five stations that pass the round-trip check, best first.
  final List<StationOption> options;

  /// When nothing passes: the nearest compatible station reachable one way.
  final StationOption? fallback;
}

class RangeCheck {
  RangeCheck(Vehicle vehicle, double startPct, this.roadKm, this.reservePct)
    : rangeKm = ChargingRules.remainingRangeKm(vehicle, startPct),
      _arrival = ChargingRules.arrivalPct(vehicle, startPct, roadKm),
      _return = ChargingRules.arrivalPct(vehicle, startPct, roadKm * 2);

  final double roadKm;
  final double rangeKm;
  final double reservePct;
  final double _arrival, _return;

  // A clamped 0% must never turn an overrun into a pass at zero reserve.
  bool get canReach => _arrival >= reservePct;
  bool get withinRange => _return >= 0;
  bool get passes => _return >= reservePct;
  double get batteryOnArrival => _arrival.clamp(0.0, 100.0);
  double get batteryAfterRoundTrip => _return.clamp(0.0, 100.0);
}

/// Rule-based charging recommendations and range checks, as specified in the
/// proposal's design architecture. Trips with charging stops are planned by
/// `RouteService` in `route_planner.dart`. These are plain
/// functions so they can move into a Supabase Edge Function unchanged.
class ChargingRules {
  ChargingRules._();

  /// A queue check-in that is not closed expires after this long.
  static const checkInExpiry = Duration(hours: 2);

  /// A trip stop must lie within this distance of the route.
  static const stopCorridorKm = 2.0;

  /// Electric energy needed for the driving distance, excluding charging
  /// losses. For a plug-in hybrid this is the all-electric equivalent.
  static double energyKwh(Vehicle v, double km) =>
      math.max(0.0, km) * v.kwhPerKm;

  /// Remaining range from the battery level: energy left divided by the
  /// vehicle's energy use per kilometer. No separate safety reserve is taken;
  /// the battery level left after the trip is shown instead.
  static double remainingRangeKm(Vehicle v, double batteryPct) =>
      batteryPct / 100 * v.batteryKwh / v.kwhPerKm;

  /// Distance available for a trip leg before using the driver's reserve.
  static double usableRangeKm(
    Vehicle v,
    double batteryPct,
    double reservePct,
  ) => remainingRangeKm(v, math.max(0.0, batteryPct - reservePct));

  /// Keep a negative value until feasibility has been checked, including
  /// when the driver has set a zero reserve.
  static double arrivalPct(Vehicle v, double batteryPct, double km) {
    final pct = batteryPct - energyKwh(v, km) / v.batteryKwh * 100;
    // Remove floating-point noise at an exact whole-percent boundary.
    return (pct - pct.round()).abs() < 1e-9 ? pct.roundToDouble() : pct;
  }

  /// Round up for departure advice. A value above 100 requires another stop.
  static int requiredDeparturePct(Vehicle v, double km, double reservePct) =>
      (reservePct + energyKwh(v, km) / v.batteryKwh * 100 - 1e-9).ceil();

  /// The station's most powerful plug may be for a different vehicle.
  static StationConnector? tripConnector(Vehicle v, Station station) {
    StationConnector? best;
    for (final c in station.connectors) {
      if (!v.connectors.contains(c.type) ||
          !c.powerKw.isFinite ||
          c.powerKw <= 0) {
        continue;
      }
      if (best == null || c.powerKw > best.powerKw) best = c;
    }
    return best;
  }

  static double pctAfter(Vehicle v, double batteryPct, double km) =>
      arrivalPct(v, batteryPct, km).clamp(0.0, 100.0);

  static bool compatible(Vehicle v, Station s) =>
      s.connectors.any((c) => v.connectors.contains(c.type));

  static StatusReport? latestReport(Station s) {
    if (s.reports.isEmpty) return null;
    return s.reports.reduce((a, b) => a.createdAt.isAfter(b.createdAt) ? a : b);
  }

  static StationCondition condition(Station s, DateTime now) {
    final latest = latestReport(s);
    if (latest == null || now.difference(latest.createdAt).inHours >= 24) {
      return StationCondition.unknown;
    }
    return latest.working
        ? StationCondition.working
        : StationCondition.notWorking;
  }

  static List<CheckIn> activeCheckIns(Station s, DateTime now) => s.checkIns
      .where((c) => now.difference(c.createdAt) < checkInExpiry)
      .toList();

  static int waitingCount(Station s, DateTime now) =>
      activeCheckIns(s, now).where((c) => !c.charging).length;

  static StationOption evaluate(
    Vehicle v,
    double batteryPct,
    double lat,
    double lng,
    Station s,
    DateTime now, {
    double reservePct = 0,
  }) {
    final road = Geo.roadKm(lat, lng, s.lat, s.lng);
    return StationOption(
      station: s,
      trip: RangeCheck(v, batteryPct, road, reservePct),
      connector: tripConnector(v, s),
      condition: condition(s, now),
      waiting: waitingCount(s, now),
    );
  }

  /// Ranking: working stations first, unknown next, not-working last; then
  /// no queue before a queue; then travel time; ties by the more recent
  /// report and then the higher charging power.
  static int compare(StationOption a, StationOption b) {
    final byCondition = a.condition.index.compareTo(b.condition.index);
    if (byCondition != 0) return byCondition;
    final byQueue = (a.waiting > 0 ? 1 : 0).compareTo(b.waiting > 0 ? 1 : 0);
    if (byQueue != 0) return byQueue;
    final byTime = a.minutes.round().compareTo(b.minutes.round());
    if (byTime != 0) return byTime;
    final ra = latestReport(a.station)?.createdAt;
    final rb = latestReport(b.station)?.createdAt;
    if (ra != null && rb != null && ra != rb) return rb.compareTo(ra);
    return (b.connector?.powerKw ?? 0).compareTo(a.connector?.powerKw ?? 0);
  }

  /// Keep the six nearest usable sites for both Charge now and the check
  /// after arrival. Filter before limiting so outages cannot hide a backup.
  static List<Station> nearbyChargers(
    Vehicle vehicle,
    double lat,
    double lng,
    List<Station> stations,
    DateTime now,
  ) {
    final nearest = <({Station station, double km})>[];
    for (final station in stations) {
      if (tripConnector(vehicle, station) == null ||
          condition(station, now) == StationCondition.notWorking) {
        continue;
      }
      final km = Geo.roadKm(lat, lng, station.lat, station.lng);
      if (!km.isFinite || (nearest.length == 6 && km > nearest.last.km)) {
        continue;
      }
      final index = nearest.indexWhere(
        (other) =>
            km < other.km ||
            (km == other.km && station.id.compareTo(other.station.id) < 0),
      );
      nearest.insert(index < 0 ? nearest.length : index, (
        station: station,
        km: km,
      ));
      if (nearest.length > 6) nearest.removeLast();
    }
    return [for (final site in nearest) site.station];
  }

  /// Prefer a round trip retaining the driver's reserve. Keep a reachable
  /// one-way fallback when charging is necessary before returning.
  static Recommendation recommend({
    required Vehicle vehicle,
    required double batteryPct,
    required double lat,
    required double lng,
    required List<Station> stations,
    required DateTime now,
    double reservePct = 0,
  }) {
    final nearest = [
      for (final s in nearbyChargers(vehicle, lat, lng, stations, now))
        evaluate(vehicle, batteryPct, lat, lng, s, now, reservePct: reservePct),
    ];
    final passing = nearest.where((o) => o.passes).toList()..sort(compare);
    if (passing.isNotEmpty) return Recommendation(passing.take(5).toList());
    return Recommendation(
      const [],
      fallback: nearest.where((o) => o.trip.canReach).firstOrNull,
    );
  }

  /// Round-trip range check to any destination.
  static RangeCheck roundTrip({
    required Vehicle vehicle,
    required double batteryPct,
    required double lat,
    required double lng,
    required double destLat,
    required double destLng,
    double reservePct = 0,
  }) {
    final road = Geo.roadKm(lat, lng, destLat, destLng);
    return RangeCheck(vehicle, batteryPct, road, reservePct);
  }
}
