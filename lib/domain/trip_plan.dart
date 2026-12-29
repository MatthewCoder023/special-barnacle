import 'package:flutter/foundation.dart';

import '../data/models.dart';
import 'charging_rules.dart';
import 'route_planner.dart';

enum TripOrigin { device, fallback, custom }

/// The inputs used for one calculation. Keep the actual departure point even
/// while the phone moves, so a preview can be checked again before starting.
class TripPlan {
  TripPlan({
    required this.origin,
    required this.source,
    required this.destination,
    required this.vehicle,
    required this.batteryPct,
    required this.reservePct,
    required this.chargeToPct,
    required List<Station> stations,
    required this.now,
    required this.estimatedOnly,
  }) : stations = List.unmodifiable(stations),
       _stationInputs = [
         if (vehicle != null)
           for (final s in stations)
             if (ChargingRules.tripConnector(vehicle, s) case final connector?)
               (
                 s.id,
                 s.lat,
                 s.lng,
                 connector.type,
                 connector.powerKw,
                 ChargingRules.condition(s, now),
                 ChargingRules.waitingCount(s, now),
               ),
       ];

  final Place origin;
  final TripOrigin source;
  final Place destination;
  final Vehicle? vehicle;
  final double batteryPct;
  final int reservePct;
  final int chargeToPct;
  final List<Station> stations;
  final DateTime now;
  final bool estimatedOnly;

  // Station reports and check-ins can change in place.
  final List<
    (String, double, double, ConnectorType, double, StationCondition, int)
  >
  _stationInputs;

  Place? get customOrigin => source == TripOrigin.custom ? origin : null;

  static bool samePlace(Place a, Place b) =>
      a.name == b.name && a.lat == b.lat && a.lng == b.lng;

  bool sameSettings(TripPlan other) =>
      estimatedOnly == other.estimatedOnly &&
      vehicle?.id == other.vehicle?.id &&
      vehicle?.name == other.vehicle?.name &&
      vehicle?.type == other.vehicle?.type &&
      vehicle?.batteryKwh == other.vehicle?.batteryKwh &&
      vehicle?.kwhPerKm == other.vehicle?.kwhPerKm &&
      listEquals(vehicle?.connectors, other.vehicle?.connectors) &&
      batteryPct == other.batteryPct &&
      reservePct == other.reservePct &&
      chargeToPct == other.chargeToPct &&
      listEquals(_stationInputs, other._stationInputs);

  /// Carry the drive settings forward while refreshing the position, time
  /// and station directory. A resolved stop must not be suggested again.
  TripPlan remaining(TripPlan current, double charge, Set<String> excluded) =>
      TripPlan(
        origin: current.origin,
        destination: destination,
        source: TripOrigin.device,
        vehicle: vehicle,
        batteryPct: charge,
        reservePct: reservePct,
        chargeToPct: chargeToPct,
        stations: current.stations
            .where((s) => !excluded.contains(s.id))
            .toList(),
        now: current.now,
        estimatedOnly: current.estimatedOnly,
      );

  Future<List<RouteOption>> calculate(RouteService service) => service.plan(
    origin: origin,
    destination: destination,
    vehicle: vehicle,
    batteryPct: batteryPct,
    stations: stations,
    now: now,
    reservePct: reservePct.toDouble(),
    chargeToPct: chargeToPct.toDouble(),
  );
}
