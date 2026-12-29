import 'dart:math' as math;

import '../data/models.dart';
import 'charging_rules.dart';
import 'route_planner.dart';

/// The first duration begins partway down the first leg. A charging-stop
/// departure or reroute creates a new route and discards this snapshot.
typedef TrafficTiming = ({double fromKm, List<double> minutes});

/// One snapshot for the maneuver banner and trip panel. A charging waypoint
/// marks a planned energy change, not a reading from the car.
class RouteGuidance {
  RouteGuidance(
    this.route,
    double progress,
    this.startPct, {
    this.liveVehicle,
    this.extraKm = 0,
    this.batteryDeficitPct = 0,
    this.chargerUnavailable = false,
    this.traffic,
  }) : progress = progress.clamp(0.0, 1.0);

  final RouteOption route;
  final double progress;
  final double startPct;

  /// Only a live drive needs to withhold planned energy until confirmation.
  /// A confirmed departure always starts a fresh route from the measured level.
  final Vehicle? liveVehicle;

  /// Confirmed travel outside the route that isn't covered by map progress.
  final double extraKm;

  /// A measured shortfall on this leg, separate from distance driven.
  final double batteryDeficitPct;
  final bool chargerUnavailable;
  final TrafficTiming? traffic;

  static const departureKm = 0.05;
  bool get passedCharger =>
      liveVehicle != null &&
      route.stops.isNotEmpty &&
      traveledKm > route.stops.first.kmFromPrevious + departureKm;

  bool get arrived => progress >= 1;
  double get traveledKm => route.km * progress;
  double get remainingKm => math.max(0, route.km - traveledKm);
  late final next = route.nextAt(progress);
  late final maneuver = route.nextStepAt(progress);

  /// Keep arrival charge and the planned stop visible at the waypoint.
  /// A turn immediately before the charger still takes priority.
  late final ChargingStop? atCharger = _currentStop();

  /// The same next instruction for CarPlay and the phone's lock screen.
  ({String instruction, String type, String modifier, double km}) get cue {
    final charging = atCharger;
    final step = charging == null ? maneuver : null;
    final stop = charging ?? next.stop;
    final unavailable = chargerUnavailable && step == null;
    final km = charging != null ? 0.0 : step?.km ?? next.km;
    final instruction = unavailable
        ? 'Charger unavailable'
        : step?.step.text.trim() ??
              (stop == null
                  ? 'Destination'
                  : 'Charging stop · ${stop.station.name}');
    return (
      instruction: instruction,
      type: step?.step.type ?? (stop == null ? 'arrive' : 'charge'),
      modifier: step?.step.modifier ?? '',
      km: km,
    );
  }

  ChargingStop? _currentStop() {
    if (arrived) return null;
    var mark = 0.0;
    for (final stop in route.stops) {
      mark += stop.kmFromPrevious;
      final distance = mark - traveledKm;
      // Give a stopped driver room for GPS drift around the entrance.
      if (distance > 0.015 ||
          distance < -(liveVehicle == null ? 0.015 : departureKm)) {
        continue;
      }
      if (distance > 0 && maneuver != null) return null;
      // Show a nearby turn on departure, without crediting the planned
      // energy or skipping the stop while still at its exact waypoint.
      if (distance < -1e-6 && maneuver != null && maneuver!.km < 0.03) {
        return null;
      }
      return stop;
    }
    return null;
  }

  double? get _onRouteBattery {
    final vehicle = liveVehicle;
    if (vehicle != null && route.stops.isNotEmpty) {
      final first = route.stops.first;
      if (atCharger == first) return first.arriveBattery;
      final beyond = traveledKm - first.kmFromPrevious;
      if (beyond >= 0) {
        return ChargingRules.pctAfter(vehicle, first.arriveBattery, beyond);
      }
    }
    return atCharger?.arriveBattery ?? route.batteryAt(progress, startPct);
  }

  late final double? battery = _currentBattery();

  double? _currentBattery() {
    final vehicle = liveVehicle;
    final pct = _onRouteBattery;
    if (vehicle == null || pct == null) return pct;
    if (extraKm <= 0 && batteryDeficitPct <= 0) return pct;
    return ChargingRules.pctAfter(vehicle, pct - batteryDeficitPct, extraKm);
  }

  /// Energy demand covers all remaining roads. Compare the battery only
  /// with the next leg, since later legs can rely on a planned top-up.
  /// Keep negative projections until the reserve check, including at 0%.
  ({double remainingKwh, double nextArrivalPct})? get energy {
    final vehicle = liveVehicle ?? route.vehicle;
    final pct = battery;
    if (vehicle == null || pct == null) return null;
    final legKm = atCharger != null ? 0.0 : next.km;
    return (
      remainingKwh: ChargingRules.energyKwh(vehicle, remainingKm),
      nextArrivalPct: ChargingRules.arrivalPct(vehicle, pct, legKm),
    );
  }

  /// Detours and lower readings increase the energy needed at the first stop.
  /// Later legs still depart at their original targets.
  double chargeMinutesAt(ChargingStop stop) {
    final vehicle = liveVehicle;
    if (vehicle == null ||
        (extraKm <= 0 && batteryDeficitPct <= 0) ||
        stop != route.stops.firstOrNull) {
      return stop.chargeMinutes;
    }
    final arrival = ChargingRules.pctAfter(
      vehicle,
      stop.arriveBattery - batteryDeficitPct,
      extraKm,
    );
    return stop.chargeMinutes +
        EstimatedRouteService.chargeMinutesFor(
          vehicle,
          stop.station,
          arrival,
          stop.arriveBattery,
        );
  }

  /// Prorate the refreshed duration from its request position. A late
  /// response must never charge the driver twice for the distance covered.
  double get remainingDriveMinutes {
    if (arrived) return 0;
    var minutes = 0.0, start = 0.0;
    final timed = route.legDriveMinutes.length == route.stops.length + 1;
    for (var i = 0; i <= route.stops.length; i++) {
      final distance = route.legKm(i);
      final end = start + distance;
      if (distance > 0 && end > traveledKm) {
        final drive =
            traffic?.minutes[i] ??
            (timed
                ? route.legDriveMinutes[i]
                : route.driveMinutes * distance / route.km);
        final covered = i == 0 ? traffic?.fromKm ?? 0 : 0;
        minutes +=
            drive * ((end - traveledKm) / (distance - covered)).clamp(0.0, 1.0);
      }
      start = end;
    }
    return minutes;
  }

  /// A driving time update leaves every pending charging dwell intact.
  double get remainingMinutes {
    if (arrived) return 0;
    var minutes = remainingDriveMinutes;
    var end = 0.0;
    for (final stop in route.stops) {
      end += stop.kmFromPrevious;
      if (end > traveledKm || stop == atCharger) {
        minutes += chargeMinutesAt(stop);
      }
    }
    return minutes;
  }
}
