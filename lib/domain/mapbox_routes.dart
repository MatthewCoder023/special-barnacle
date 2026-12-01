import 'dart:math' as math;

import '../data/models.dart';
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
class MapboxRouteService implements RouteService {
  const MapboxRouteService(
    this._call, {
    this.estimator = const EstimatedRouteService(),
  });

  final CallFunction _call;
  final EstimatedRouteService estimator;

  static const function = 'mapbox-directions';

  @override
  bool get isEstimate => false;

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

    List<dynamic> routes;
    try {
      final reply = await _call(function, {
        'routes': [
          for (final o in estimates)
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
      routes = reply['routes'] as List? ?? const [];
    } catch (_) {
      return estimates;
    }
    if (routes.length != estimates.length) return estimates;

    // Detours are measured against the real direct route when it was asked
    // for; otherwise the estimate's own figure stands.
    final directIndex = estimates.indexWhere((o) => o.stops.isEmpty);
    final directRoute = directIndex < 0 ? null : routes[directIndex];
    final directKm = directRoute is Map && directRoute['km'] is num
        ? (directRoute['km'] as num).toDouble()
        : null;

    return [
      for (var i = 0; i < estimates.length; i++)
        _withRoad(
          estimates[i],
          routes[i],
          vehicle: vehicle,
          batteryPct: batteryPct,
          chargeToPct: chargeToPct,
          reservePct: reservePct,
          directKm: directKm,
        ),
    ];
  }

  /// [option] recomputed with the road route [road], or [option] unchanged
  /// when [road] is an error.
  RouteOption _withRoad(
    RouteOption option,
    Object? road, {
    required Vehicle? vehicle,
    required double batteryPct,
    required double chargeToPct,
    required double reservePct,
    required double? directKm,
  }) {
    if (road is! Map || road['error'] != null) return option;
    final legs = [
      for (final l in road['legs'] as List? ?? const [])
        (
          km: ((l as Map)['km'] as num).toDouble(),
          minutes: (l['minutes'] as num).toDouble(),
        ),
    ];
    if (legs.length != option.stops.length + 1) return option;
    final line = decodePolyline(road['geometry'] as String? ?? '');
    if (line.length < 2) return option;
    final km = (road['km'] as num).toDouble();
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

    if (vehicle == null) {
      return RouteOption(
        label: option.label,
        points: line,
        km: km,
        driveMinutes: driveMinutes,
        feasible: true,
        note: option.note,
        estimated: false,
        steps: steps,
      );
    }

    // Walk the legs with the road distances.
    var battery = batteryPct;
    var lowest = double.infinity;
    final stops = <ChargingStop>[];
    for (var i = 0; i < option.stops.length; i++) {
      final s = option.stops[i].station;
      final arrive = _pctAfter(vehicle, battery, legs[i].km);
      lowest = math.min(lowest, arrive);
      final target = math.max(arrive, chargeToPct);
      stops.add(
        ChargingStop(
          station: s,
          kmFromPrevious: legs[i].km,
          arriveBattery: arrive.clamp(0.0, 100.0),
          chargeToPct: target,
          chargeMinutes: EstimatedRouteService.chargeMinutesFor(
            vehicle,
            s,
            arrive.clamp(0.0, 100.0),
            target,
          ),
        ),
      );
      battery = target;
    }
    final arrival = _pctAfter(vehicle, battery, legs.last.km);
    lowest = math.min(lowest, arrival);
    final feasible = lowest >= reservePct;
    return RouteOption(
      label: option.label,
      points: line,
      km: km,
      driveMinutes: driveMinutes,
      feasible: feasible,
      stops: stops,
      batteryOnArrival: arrival.clamp(0.0, 100.0),
      detourKm: directKm == null
          ? option.detourKm
          : math.max(0.0, km - directKm),
      note: feasible
          ? (option.stops.isEmpty ? null : option.note)
          : lowest > 0
          ? 'On these roads you would drop below your ${reservePct.round()}% safety reserve.'
          : vehicle.hasEngine
          ? 'Beyond electric range on these roads; the engine covers the rest.'
          : 'Beyond your remaining range on these roads.',
      estimated: false,
      steps: steps,
    );
  }

  /// Battery after [km], like `ChargingRules.pctAfter` but not clamped, so
  /// a shortfall shows as a negative level.
  static double _pctAfter(Vehicle v, double pct, double km) =>
      pct - km * v.kwhPerKm / v.batteryKwh * 100;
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
      result |= (b & 0x1f) << shift;
      shift += 5;
    } while (b >= 0x20);
    return (result & 1) != 0 ? ~(result >> 1) : result >> 1;
  }

  try {
    while (index < encoded.length) {
      lat += next();
      lng += next();
      out.add(Place('', lat / factor, lng / factor));
    }
  } on FormatException {
    return const [];
  }
  return out;
}
