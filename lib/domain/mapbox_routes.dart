import 'dart:math' as math;

import '../data/models.dart';
import 'charging_rules.dart';
import 'route_comparison.dart';
import 'route_planner.dart';

/// Calls a backend function by name with a JSON body (see
/// `RemoteStore.callFunction`).
typedef CallFunction = Future<Map<String, dynamic>> Function(
  String name,
  Map<String, dynamic> body,
);

/// Road routes from Mapbox Directions, through the `mapbox-directions` Edge
/// Function.
///
/// The EV rules stay in [EstimatedRouteService]: it chooses which charging
/// stops each option uses (compatible connector, within range above the
/// safety reserve, near the route, working and short queue first). This
/// service then asks Mapbox for the road route through those stops and
/// recomputes every leg with the road distance: battery on arrival at each
/// stop, charging time, feasibility, total time with traffic, the line drawn
/// on the map and the turn instructions.
///
/// Anything that goes wrong (signed out, offline, limit reached, routing not
/// set up) returns the estimates instead, which the screens label.
class MapboxRouteService implements TrafficService {
  const MapboxRouteService(
    this._call, {
    this.estimator = const EstimatedRouteService(),
  });

  final CallFunction _call;
  final EstimatedRouteService estimator;

  static const function = 'mapbox-directions';

  @override
  bool get isEstimate => false;

  /// One driving-traffic request for the remaining itinerary. Asking for
  /// direct alternatives allows a manually selected road to match too.
  @override
  Future<List<double>?> remainingLegMinutes({
    required RouteOption route,
    required Place origin,
    required Place destination,
    required double traveledKm,
  }) async {
    if (route.estimated || traveledKm >= route.legKm(0)) return null;
    final reply = await _call(function, {
      'alternatives': route.stops.isEmpty,
      'routes': [
        [
          for (final p in [
            origin,
            for (final s in route.stops) s.place,
            destination,
          ])
            [p.lng, p.lat],
        ],
      ],
    });
    final results = reply['routes'];
    if (results is! List || results.length != 1 || results.first is! Map) {
      return null;
    }
    final primary = results.first as Map;
    final alternatives = primary['alternatives'];
    for (final road in [primary, if (alternatives is List) ...alternatives]) {
      if (road is! Map || road['error'] != null) continue;
      final encoded = road['geometry'], legs = road['legs'];
      if (encoded is! String ||
          legs is! List ||
          legs.length != route.stops.length + 1) {
        continue;
      }
      final line = decodePolyline(encoded);
      // Directions returns full precision-six geometry. Only the new
      // origin may be partway through a segment. Reject alternate streets
      // even when they have the same length and endpoint.
      if (line.length < 2 ||
          line.length > route.points.length + 1 ||
          Geo.haversineKm(
                origin.lat,
                origin.lng,
                line.first.lat,
                line.first.lng,
              ) >
              0.06) {
        continue;
      }
      final offset = route.points.length - line.length;
      bool sameRoad(int i) =>
          line[i].lat == route.points[offset + i].lat &&
          line[i].lng == route.points[offset + i].lng;
      if (!line.skip(1).indexed.every((e) => sameRoad(e.$1 + 1))) continue;
      final times = <double>[];
      for (final (i, leg) in legs.indexed) {
        if (leg is! Map) break;
        final km = leg['km'], minutes = leg['minutes'];
        final expected = route.legKm(i) - (i == 0 ? traveledKm : 0);
        if (km is! num ||
            !km.isFinite ||
            km <= 0 ||
            (km - expected).abs() > (i == 0 ? 0.1 : 0.01) ||
            minutes is! num ||
            !minutes.isFinite ||
            minutes <= 0) {
          break;
        }
        times.add(minutes.toDouble());
      }
      if (times.length == legs.length) return times;
    }
    return null;
  }

  @override
  Future<List<RouteOption>> plan({
    required Place origin,
    required Place destination,
    required Vehicle? vehicle,
    required double batteryPct,
    required List<Station> stations,
    required DateTime now,
    double chargeToPct = 80,
    double reservePct = 10,
  }) async {
    final estimates = await estimator.plan(
      origin: origin,
      destination: destination,
      vehicle: vehicle,
      batteryPct: batteryPct,
      stations: stations,
      now: now,
      chargeToPct: chargeToPct,
      reservePct: reservePct,
    );
    if (estimates.isEmpty) return estimates;

    // When a stop is needed, get the road first so both remaining requests
    // can check actual charger waypoints. Keep the single-batch fast path
    // for in-range trips with optional top-ups.
    final base = estimates.where((o) => o.stops.isEmpty).firstOrNull;
    if (base == null) return estimates;
    final initial = base.feasible ? estimates : [base];
    Future<List<dynamic>?> request(List<RouteOption> candidates) async {
      try {
        final reply = await _call(function, {
          'alternatives': candidates.any((o) => o.stops.isEmpty),
          'routes': [
            for (final o in candidates)
              [
                for (final p in [
                  origin,
                  for (final s in o.stops) s.place,
                  destination,
                ])
                  [p.lng, p.lat],
              ],
          ],
        });
        final results = reply['routes'];
        return results is List && results.length == candidates.length
            ? results
            : null;
      } catch (_) {
        return null;
      }
    }

    final routes = await request(initial);
    if (routes == null) return estimates;

    // Each reply slot still corresponds to one waypoint sequence. Older
    // deployments omit the optional direct-road alternatives entirely.
    final directIndex = initial.indexOf(base);
    double? directKm;
    RouteOption? read(RouteOption base, Object? raw, {String? label}) {
      // Isolate malformed candidates, including missing or mistyped fields.
      try {
        return _withRoad(
          base,
          raw,
          label: label ?? base.label,
          vehicle: vehicle,
          batteryPct: batteryPct,
          chargeToPct: chargeToPct,
          reservePct: reservePct,
          directKm: directKm,
        );
      } on TypeError {
        return null;
      }
    }

    final raw = routes[directIndex];
    final direct = read(base, raw);
    directKm = direct?.km;
    final options = [
      for (final (i, candidate) in initial.indexed)
        (i == directIndex ? direct : read(candidate, routes[i])) ?? candidate,
    ];
    final extra = raw is Map ? raw['alternatives'] : null;
    final seen = <String>{if (direct != null) raw['geometry'] as String};
    var number = 1;
    if (extra is List) {
      for (final road in extra.take(2)) {
        if (road is! Map || seen.contains(road['geometry'])) continue;
        final other = read(base, road, label: 'Alternative $number');
        if (other == null) continue;
        seen.add(road['geometry'] as String);
        if (options[directIndex].estimated) {
          options[directIndex] = other;
          directKm = other.km;
        } else {
          options.add(other);
        }
        number++;
      }
    }
    if (directKm == null && initial.length == 1) return estimates;

    final budget = EstimatedRouteService.maxOptions - initial.length;
    if (vehicle != null &&
        stations.isNotEmpty &&
        budget > 0 &&
        !options.any((o) => o.stops.isNotEmpty && o.feasible && !o.estimated)) {
      final candidates = <RouteOption>[];
      for (final road in options.where(
        (o) => !o.estimated && o.stops.isEmpty,
      )) {
        for (final path in estimator.chargingOptions(
          route: road,
          vehicle: vehicle,
          batteryPct: batteryPct,
          stations: stations,
          now: now,
          chargeToPct: chargeToPct,
          reservePct: reservePct,
        )) {
          if (!initial.any(path.sameStops) && !candidates.any(path.sameStops)) {
            candidates.add(path);
          }
          if (candidates.length == budget) break;
        }
        if (candidates.length == budget) break;
      }
      if (candidates.isNotEmpty) {
        final checked = await request(candidates);
        // Projection is for discovery only. Never represent a projected
        // waypoint as a verified road leg. Preserve offline estimates where
        // the same sequence was independently feasible without Directions.
        for (final (i, candidate) in candidates.indexed) {
          final routed = read(candidate, checked?[i]);
          final fallback = estimates
              .where((o) => o.sameStops(candidate))
              .firstOrNull;
          if (routed != null || fallback != null) {
            options.add(routed ?? fallback!);
          }
        }
      }
    }
    // A shorter road leg may reach an optional charger above the target.
    // Do not suggest a zero-energy detour when a direct road already works.
    if (options.any((o) => !o.estimated && o.stops.isEmpty && o.feasible)) {
      options.removeWhere((o) => o.stops.isNotEmpty && o.chargeMinutes == 0);
    }
    if (options.length <= EstimatedRouteService.maxOptions) return options;
    return RouteComparison(
      options,
      now,
      vehicle: vehicle,
      destination: destination,
      stations: stations,
      reservePct: reservePct,
    ).shortlist;
  }

  RouteOption? _withRoad(
    RouteOption option,
    Object? road, {
    required String label,
    required Vehicle? vehicle,
    required double batteryPct,
    required double chargeToPct,
    required double reservePct,
    required double? directKm,
  }) {
    if (road is! Map || road['error'] != null) return null;
    final legs = [
      for (final l in road['legs'] as List? ?? const [])
        (
          km: ((l as Map)['km'] as num).toDouble(),
          minutes: (l['minutes'] as num).toDouble(),
        ),
    ];
    if (legs.length != option.stops.length + 1 ||
        legs.any(
          (l) =>
              !l.km.isFinite ||
              l.km < 0 ||
              !l.minutes.isFinite ||
              l.minutes < 0,
        )) {
      return null;
    }
    final line = decodePolyline(road['geometry'] as String? ?? '');
    if (line.length < 2) return null;
    final km = (road['km'] as num).toDouble();
    final totalKm = legs.fold<double>(0, (sum, leg) => sum + leg.km);
    if (!km.isFinite || km < 0 || (km - totalKm).abs() > 0.01) return null;
    final steps = [
      for (final s in road['steps'] as List? ?? const [])
        RouteStep(
          text: (s as Map)['text'] as String? ?? '',
          atKm: (s['at_km'] as num?)?.toDouble() ?? 0,
          type: s['type'] as String? ?? '',
          modifier: s['modifier'] as String?,
        ),
    ];
    final driveMinutes = legs.fold<double>(0, (sum, l) => sum + l.minutes);
    if (!driveMinutes.isFinite ||
        steps.any((s) => !s.atKm.isFinite || s.atKm < 0)) {
      return null;
    }

    final summary = road['summary'];
    final roadSummary = summary is String && summary.trim().isNotEmpty
        ? summary.trim()
        : null;
    if (vehicle == null) {
      return RouteOption(
        label: label,
        roadSummary: roadSummary,
        points: line,
        km: km,
        driveMinutes: driveMinutes,
        legDriveMinutes: [for (final leg in legs) leg.minutes],
        feasible: true,
        note: option.note,
        estimated: false,
        steps: steps,
      );
    }

    // Check each leg before crediting the next charge. A later top-up must
    // never hide a breached reserve at an earlier stop.
    var battery = batteryPct;
    String? warning;
    final stops = <ChargingStop>[];
    for (final (i, leg) in legs.indexed) {
      final arrive = ChargingRules.arrivalPct(vehicle, battery, leg.km);
      final station = i < option.stops.length ? option.stops[i].station : null;
      if (arrive < reservePct && warning == null) {
        final at = station?.name ?? 'the destination';
        warning = arrive >= 0
            ? 'Below your ${reservePct.round()}% safety reserve at $at.'
            : vehicle.hasEngine
            ? 'Beyond electric range before $at. The engine covers the rest.'
            : 'Beyond your remaining range before $at.';
      }
      if (station == null) {
        battery = arrive;
      } else {
        final stop = ChargingStop.planned(
          vehicle,
          station,
          leg.km,
          arrive,
          chargeToPct,
        );
        stops.add(stop);
        battery = stop.chargeToPct;
      }
    }
    return RouteOption(
      label: label,
      roadSummary: roadSummary,
      points: line,
      km: km,
      driveMinutes: driveMinutes,
      legDriveMinutes: [for (final leg in legs) leg.minutes],
      feasible: warning == null,
      stops: stops,
      vehicle: vehicle,
      batteryOnArrival: battery.clamp(0.0, 100.0),
      detourKm: option.stops.isEmpty
          ? 0
          : directKm == null
          ? option.detourKm
          : math.max(0.0, km - directKm),
      note: warning,
      steps: steps,
      estimated: false,
    );
  }
}

/// Decodes an encoded polyline (Mapbox uses precision 6).
List<Place> decodePolyline(String encoded, {int precision = 6}) {
  final factor = math.pow(10, precision).toDouble();
  final out = <Place>[];
  var index = 0, lat = 0, lng = 0;
  int next() {
    var result = 0, shift = 0, b = 0;
    do {
      if (index >= encoded.length) throw const FormatException('Bad polyline');
      b = encoded.codeUnitAt(index++) - 63;
      if (b < 0 || b > 63 || shift > 30) {
        throw const FormatException('Bad polyline');
      }
      result |= (b & 0x1f) << shift;
      shift += 5;
    } while (b >= 0x20);
    return (result & 1) != 0 ? ~(result >> 1) : result >> 1;
  }

  try {
    while (index < encoded.length) {
      lat += next();
      lng += next();
      if (lat.abs() > 90 * factor || lng.abs() > 180 * factor) return const [];
      out.add(Place('', lat / factor, lng / factor));
    }
  } on FormatException {
    return const [];
  }
  return out;
}
