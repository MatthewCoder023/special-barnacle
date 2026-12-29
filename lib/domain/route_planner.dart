import 'dart:math' as math;

import '../data/models.dart';
import 'charging_rules.dart';
import 'route_corridor.dart';

/// One charging stop on a route.
class ChargingStop {
  ChargingStop({
    required this.station,
    required this.kmFromPrevious,
    required this.arriveBattery,
    required this.chargeToPct,
    required this.chargeMinutes,
  });

  factory ChargingStop.planned(
    Vehicle vehicle,
    Station station,
    double legKm,
    double arrival,
    double target,
  ) {
    final from = arrival.clamp(0.0, 100.0);
    final to = math.max(from, target);
    return ChargingStop(
      station: station,
      kmFromPrevious: legKm,
      arriveBattery: from,
      chargeToPct: to,
      chargeMinutes: EstimatedRouteService.chargeMinutesFor(
        vehicle,
        station,
        from,
        to,
      ),
    );
  }

  final Station station;

  /// Road distance from the previous point (the start, or the stop before).
  final double kmFromPrevious;

  /// Battery level on reaching the stop, and the level charged to there.
  final double arriveBattery;
  final double chargeToPct;

  /// Estimated time on the charger.
  final double chargeMinutes;

  Place get place => Place(station.name, station.lat, station.lng);
}

/// One turn instruction from the routing service.
class RouteStep {
  const RouteStep({
    required this.text,
    required this.atKm,
    this.type = '',
    this.modifier,
  });

  /// Instruction to show, such as "Turn left onto EDSA".
  final String text;

  /// Distance from the start of the route where the maneuver happens.
  final double atKm;

  /// Mapbox maneuver type and direction, such as "turn" and "left".
  final String type;
  final String? modifier;
}

/// One way to reach a destination.
class RouteOption {
  RouteOption({
    required this.label,
    required this.points,
    required this.km,
    required this.driveMinutes,
    required this.feasible,
    this.stops = const [],
    this.vehicle,
    this.batteryOnArrival,
    this.detourKm = 0,
    this.note,
    this.roadSummary,
    this.estimated = true,
    this.steps = const [],
    this.legDriveMinutes = const [],
  });

  /// Direct, an alternative road, or an itinerary with charging stops.
  final String label;

  /// Points of the route line: start, each stop, destination. A real
  /// routing service returns the full road polyline here.
  final List<Place> points;
  final double km;
  final double driveMinutes;

  /// False when the vehicle cannot complete this route while keeping the
  /// safety reserve.
  final bool feasible;
  final List<ChargingStop> stops;

  /// Keep the consumption rate that was used to calculate this option.
  /// A later profile change must not change an active drive or simulation.
  final Vehicle? vehicle;

  /// Battery level on arrival. Null when the user has no vehicle.
  final double? batteryOnArrival;

  /// Extra distance compared with driving direct.
  final double detourKm;

  /// Short explanation, for example why the option is not feasible.
  final String? note;

  /// Major road names supplied for a direct route, when available.
  final String? roadSummary;

  /// True when distances and times are straight-line estimates rather than
  /// road data. Screens label estimated options.
  final bool estimated;

  /// Turn instructions along the route; empty for estimates.
  final List<RouteStep> steps;

  /// Traffic-aware time for each road leg. Offline trips use distance.
  final List<double> legDriveMinutes;

  late final corridor = RouteCorridor(points, km);

  bool sameStops(RouteOption other) {
    if (stops.length != other.stops.length) return false;
    for (var i = 0; i < stops.length; i++) {
      if (stops[i].station.id != other.stops[i].station.id) return false;
    }
    return true;
  }

  /// Reuse a manual choice across refreshes only for the same path and
  /// charging stops. Display names and response ordering can both change.
  bool samePath(RouteOption other) {
    if (estimated != other.estimated ||
        !sameStops(other) ||
        points.length != other.points.length) {
      return false;
    }
    for (var i = 0; i < points.length; i++) {
      if (points[i].lat != other.points[i].lat ||
          points[i].lng != other.points[i].lng) {
        return false;
      }
    }
    return true;
  }

  /// Only show upcoming instructions for the current leg. Mapbox includes
  /// an arrival and a departure at intermediate charging waypoints.
  ({RouteStep step, double km})? nextStepAt(double t) {
    final done = km * t.clamp(0.0, 1.0);
    final next = nextAt(t);
    RouteStep? best;
    RouteStep? arrival;
    for (final step in steps) {
      if (!step.atKm.isFinite ||
          step.atKm < 0 ||
          step.text.trim().isEmpty ||
          step.type == 'depart') {
        continue;
      }
      // A rounded or misplaced arrival must not hide the last real turn.
      // Older responses can contain intermediate arrivals after the stop.
      if (step.type == 'arrive') {
        if (next.stop == null && (step.atKm - km).abs() <= 0.01 && done < km) {
          arrival = step;
        }
        continue;
      }
      if (step.atKm <= done + 1e-6 ||
          step.atKm > km + 1e-6 ||
          (next.stop != null && step.atKm >= done + next.km - 1e-6)) {
        continue;
      }
      if (best == null || step.atKm < best.atKm) best = step;
    }
    if (best != null) return (step: best, km: best.atKm - done);
    return arrival == null ? null : (step: arrival, km: km - done);
  }

  /// Progress from 0 to 1 of the point on the route line nearest [p].
  double progressOf(Place p) {
    if (km <= 0) return 0;
    final match = corridor.project(p.lat, p.lng, maxOffset: double.infinity);
    return ((match?.along ?? 0) / km).clamp(0.0, 1.0);
  }

  double get chargeMinutes =>
      stops.fold<double>(0, (sum, s) => sum + s.chargeMinutes);

  /// Distance to stop [index], or to the destination after the final stop.
  double legKm(int index) => index < stops.length
      ? stops[index].kmFromPrevious
      : math.max(
          0.0,
          km - stops.fold<double>(0, (sum, s) => sum + s.kmFromPrevious),
        );

  /// Driving time plus charging time.
  double get minutes => driveMinutes + chargeMinutes;

  /// The next point ahead at progress [t] (0 to 1 along the route): the next
  /// charging stop, or null when only the destination remains, with the
  /// distance to it.
  ({ChargingStop? stop, double km}) nextAt(double t) {
    final done = km * t.clamp(0.0, 1.0);
    var mark = 0.0;
    for (final s in stops) {
      mark += s.kmFromPrevious;
      if (done < mark) return (stop: s, km: mark - done);
    }
    return (stop: null, km: km - done);
  }

  /// Battery level at progress [t], starting from [startPct]. It falls
  /// along each leg and steps up at each charging stop.
  double? batteryAt(double t, double startPct) {
    final arrival = batteryOnArrival;
    if (arrival == null) return null;
    final done = km * t.clamp(0.0, 1.0);
    var legStart = 0.0;
    var from = startPct;
    final car = vehicle;
    for (final s in stops) {
      final legEnd = legStart + s.kmFromPrevious;
      if (done < legEnd) {
        if (car != null) {
          return ChargingRules.pctAfter(car, from, done - legStart);
        }
        final f = s.kmFromPrevious == 0
            ? 1.0
            : (done - legStart) / s.kmFromPrevious;
        return from + (s.arriveBattery - from) * f;
      }
      legStart = legEnd;
      from = math.max(s.arriveBattery, s.chargeToPct);
    }
    // An arrival displayed as 0% may mean the vehicle runs out well before
    // the destination. Interpolating to zero would stretch its range.
    if (car != null) return ChargingRules.pctAfter(car, from, done - legStart);
    final last = km - legStart;
    final f = last <= 0 ? 1.0 : (done - legStart) / last;
    return from + (arrival - from) * f;
  }
}

/// Plans routes for the Route tab.
///
/// The screens depend only on this interface. [EstimatedRouteService] works
/// offline from straight-line distances. `MapboxRouteService` (in
/// `mapbox_routes.dart`) keeps its stop choices and replaces the distances,
/// times and lines with Mapbox road data, falling back to the estimate when
/// routing is unavailable.
abstract class RouteService {
  /// Whether results are estimates rather than real road data. The screens
  /// label estimated results so users are not misled.
  bool get isEstimate;

  /// Route options from [origin] to [destination].
  ///
  /// [reservePct] is the battery level the driver wants to keep in hand:
  /// the vehicle must reach every stop and the destination at or above it.
  /// [chargeToPct] is the level charged to at each stop.
  Future<List<RouteOption>> plan({
    required Place origin,
    required Place destination,
    required Vehicle? vehicle,
    required double batteryPct,
    required List<Station> stations,
    required DateTime now,
    double chargeToPct = 80,
    double reservePct = 10,
  });
}

/// Optional for a road service. Return only the remaining driving time for
/// each leg of the selected path. A different road is not an ETA update.
abstract interface class TrafficService implements RouteService {
  Future<List<double>?> remainingLegMinutes({
    required RouteOption route,
    required Place origin,
    required Place destination,
    required double traveledKm,
  });
}

/// How the planner chooses between stations that all qualify.
enum _Prefer { progress, power, status }

/// Estimates routes from straight-line distance (see [Geo]). No network.
class EstimatedRouteService implements RouteService {
  const EstimatedRouteService();

  @override
  bool get isEstimate => true;

  /// Most charging stops a route may have. The proposal's stated limit is
  /// one; two is offered here at the team's request, and the paper's
  /// limitation needs updating to match.
  static const maxStops = 2;

  /// Options offered in total, including the direct route.
  static const maxOptions = 3;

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
    final directKm = _road(origin, destination);

    if (vehicle == null) {
      return [
        RouteOption(
          label: 'Direct',
          points: [origin, destination],
          km: directKm,
          driveMinutes: Geo.travelMinutes(directKm),
          feasible: true,
          note: 'Add a vehicle in Profile to check battery and charging stops.',
        ),
      ];
    }

    final arrival = ChargingRules.arrivalPct(vehicle, batteryPct, directKm);
    final directFeasible = arrival >= reservePct;
    final direct = RouteOption(
      label: 'Direct',
      points: [origin, destination],
      km: directKm,
      driveMinutes: Geo.travelMinutes(directKm),
      feasible: directFeasible,
      vehicle: vehicle,
      batteryOnArrival: arrival.clamp(0.0, 100.0),
      note: directFeasible
          ? null
          : arrival >= 0
          ? 'Arrives below your ${reservePct.round()}% safety reserve.'
          : vehicle.hasEngine
          ? 'Beyond electric range; the engine covers the rest.'
          : 'Beyond your remaining range of ${ChargingRules.remainingRangeKm(vehicle, batteryPct).round()} km.',
    );
    final stops = chargingOptions(
      route: direct,
      vehicle: vehicle,
      batteryPct: batteryPct,
      stations: stations,
      now: now,
      chargeToPct: chargeToPct,
      reservePct: reservePct,
    );
    return [if (directFeasible) direct, ...stops, if (!directFeasible) direct];
  }

  /// Estimate an itinerary along a direct road or the offline straight line.
  /// Road candidates still need Directions verification through the stops.
  List<RouteOption> chargingOptions({
    required RouteOption route,
    required Vehicle vehicle,
    required double batteryPct,
    required List<Station> stations,
    required DateTime now,
    required double chargeToPct,
    required double reservePct,
  }) {
    if (route.points.length < 2 ||
        batteryPct < reservePct ||
        chargeToPct <= reservePct) {
      return const [];
    }
    final origin = route.points.first, destination = route.points.last;
    final corridor = RouteCorridor(route.points, route.km);
    // Optional top-ups should not be at the start or destination. If a stop
    // is necessary, allow charging before departure.
    final edge = route.feasible ? math.max(3.0, route.km * 0.1) : 0.0;
    final sites = <_StopSite>[];
    for (final s in stations) {
      final connector = ChargingRules.tripConnector(vehicle, s);
      if (connector == null) continue;
      final position = corridor.locate(s);
      if (position == null ||
          position.along < edge ||
          route.km - position.along < math.max(edge, 1.0)) {
        continue;
      }
      final condition = ChargingRules.condition(s, now);
      if (condition == StationCondition.notWorking) continue;
      final access = position.offset * 1.3;
      final place = Place(s.name, s.lat, s.lng);
      final fromStart = route.estimated
          ? _road(origin, place)
          : position.along + access;
      final remaining = route.estimated
          ? _road(place, destination)
          : route.km - position.along + access;
      if (remaining >= route.km && fromStart > 0) continue;
      sites.add(
        _StopSite(
          s,
          connector,
          condition,
          ChargingRules.waitingCount(s, now),
          position.along,
          access,
          fromStart,
          remaining,
        ),
      );
    }

    double arrive(double start, double km) =>
        ChargingRules.arrivalPct(vehicle, start, km);
    final first = sites.where((site) {
      final pct = arrive(batteryPct, site.fromStart);
      return pct >= reservePct && pct < chargeToPct;
    }).toList();
    final last = sites
        .where((site) => arrive(chargeToPct, site.remaining) >= reservePct)
        .toList();
    if (first.isEmpty || last.isEmpty) return const [];

    // Validate complete paths before picking a winner. A fast or far-away
    // first charger may leave no reachable second charger.
    final single = first
        .where((site) => arrive(chargeToPct, site.remaining) >= reservePct)
        .toList();
    final options = <RouteOption>[];
    void add(_StopSite a, [_StopSite? b, double? between]) {
      if (options.length >= maxOptions - 1 ||
          options.any(
            (o) =>
                o.stops.first.station.id == a.station.id &&
                (o.stops.length == 1 ? null : o.stops.last.station.id) ==
                    b?.station.id,
          )) {
        return;
      }
      final stops = [
        ChargingStop.planned(
          vehicle,
          a.station,
          a.fromStart,
          arrive(batteryPct, a.fromStart),
          chargeToPct,
        ),
        if (b != null)
          ChargingStop.planned(
            vehicle,
            b.station,
            between!,
            arrive(chargeToPct, between),
            chargeToPct,
          ),
      ];
      final finalKm = (b ?? a).remaining;
      final km = stops.fold<double>(
        finalKm,
        (sum, stop) => sum + stop.kmFromPrevious,
      );
      options.add(
        RouteOption(
          label: stops.length == 1
              ? 'Via ${a.station.name}'
              : '${stops.length} stops',
          points: [origin, for (final s in stops) s.place, destination],
          km: km,
          driveMinutes: Geo.travelMinutes(km),
          feasible: true,
          stops: stops,
          vehicle: vehicle,
          batteryOnArrival: arrive(chargeToPct, finalKm),
          detourKm: math.max(0.0, km - route.km),
        ),
      );
    }

    final preferences = route.feasible
        ? [_Prefer.status, _Prefer.power, _Prefer.progress]
        : [_Prefer.progress, _Prefer.status, _Prefer.power];
    for (final prefer in preferences) {
      int compare(_StopSite a, _StopSite b) => a.compare(b, prefer);
      if (single.isNotEmpty) {
        single.sort(compare);
        add(single.first);
      } else if (maxStops >= 2 && !route.feasible) {
        first.sort(compare);
        last.sort(compare);
        search:
        for (final a in first) {
          for (final b in last) {
            if (b.along <= a.along || a.station.id == b.station.id) continue;
            final between = route.estimated
                ? Geo.roadKm(
                    a.station.lat,
                    a.station.lng,
                    b.station.lat,
                    b.station.lng,
                  )
                : b.along - a.along + a.access + b.access;
            if (between <= 0 || arrive(chargeToPct, between) < reservePct) {
              continue;
            }
            add(a, b, between);
            break search;
          }
        }
      }
      if (options.length == maxOptions - 1) break;
    }
    // If every preference picked the same site, retain a distinct backup
    // for a needed stop in case road access to the first one breaks reserve.
    if (!route.feasible && options.length == 1 && single.length > 1) {
      for (final site in single) {
        // Keep departure-area charging as a last resort, not an extra
        // stop suggestion when the driver can reach another charger.
        if (site.fromStart < 3) continue;
        add(site);
        if (options.length == maxOptions - 1) break;
      }
    }
    return options;
  }

  /// Uses 80% of the best compatible connector's rated power.
  static double chargeMinutesFor(
    Vehicle vehicle,
    Station station,
    double fromPct,
    double toPct,
  ) {
    final connector = ChargingRules.tripConnector(vehicle, station);
    if (connector == null || toPct <= fromPct) return 0;
    final kwh = (toPct - fromPct) / 100 * vehicle.batteryKwh;
    return kwh / (connector.powerKw * 0.8) * 60;
  }

  static double _road(Place a, Place b) =>
      Geo.roadKm(a.lat, a.lng, b.lat, b.lng);
}

class _StopSite {
  const _StopSite(
    this.station,
    this.connector,
    this.condition,
    this.waiting,
    this.along,
    this.access,
    this.fromStart,
    this.remaining,
  );

  final Station station;
  final StationConnector connector;
  final StationCondition condition;
  final int waiting;
  final double along, access, fromStart, remaining;

  int compare(_StopSite other, _Prefer prefer) {
    if (prefer == _Prefer.power) {
      final power = other.connector.powerKw.compareTo(connector.powerKw);
      if (power != 0) return power;
    }
    if (prefer == _Prefer.status) {
      final status = condition.index.compareTo(other.condition.index);
      if (status != 0) return status;
      final queue = waiting.compareTo(other.waiting);
      if (queue != 0) return queue;
    }
    final distance = remaining.compareTo(other.remaining);
    return distance != 0 ? distance : station.id.compareTo(other.station.id);
  }
}
