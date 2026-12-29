import '../data/models.dart';
import 'charging_rules.dart';
import 'route_planner.dart';

/// An estimate from the destination, starting at the selected itinerary's
/// arrival level. Retrace the distance once, without replaying any top-ups.
class OnwardCheck {
  OnwardCheck({
    required Vehicle vehicle,
    required double arrival,
    required double returnKm,
    required this.reservePct,
    required Place destination,
    required List<Station> nearby,
    required DateTime now,
  }) : returnPct = ChargingRules.arrivalPct(vehicle, arrival, returnKm),
       departurePct = ChargingRules.requiredDeparturePct(
         vehicle,
         returnKm,
         reservePct,
       ),
       hasCandidates = nearby.isNotEmpty {
    if (canReturn) {
      charger = null;
      return;
    }
    final reachable = [
      for (final station in nearby)
        ChargingRules.evaluate(
          vehicle,
          arrival,
          destination.lat,
          destination.lng,
          station,
          now,
          reservePct: reservePct,
        ),
    ]..removeWhere((o) => !o.trip.canReach);
    reachable.sort(ChargingRules.compare);
    charger = reachable.firstOrNull;
  }

  final double returnPct;
  final int departurePct;
  final double reservePct;
  final bool hasCandidates;
  late final StationOption? charger;
  bool get canReturn => returnPct >= reservePct;

  // An empty directory is not evidence that an extra stop is necessary.
  bool get needsEarlierCharge => !canReturn && hasCandidates && charger == null;
}

/// Compare completed itineraries, after road distances and charging times
/// have been applied. Keep the provider order for otherwise identical trips.
class RouteComparison {
  RouteComparison(
    this.options,
    DateTime now, {
    Vehicle? vehicle,
    Place? destination,
    List<Station> stations = const [],
    double reservePct = 0,
  }) {
    List<Station>? nearby;
    final available = <RouteOption>[];
    for (final option in options) {
      if (option.stops.any(
        (s) =>
            ChargingRules.condition(s.station, now) ==
            StationCondition.notWorking,
      )) {
        _reportedDown.add(option);
      } else if (option.feasible) {
        available.add(option);
        final arrival = option.batteryOnArrival;
        if (vehicle != null &&
            destination != null &&
            option.km > 0 &&
            arrival != null &&
            arrival.isFinite &&
            arrival >= reservePct) {
          _onward[option] = OnwardCheck(
            vehicle: vehicle,
            destination: destination,
            arrival: arrival,
            returnKm: option.km,
            reservePct: reservePct,
            nearby: nearby ??= ChargingRules.nearbyChargers(
              vehicle,
              destination.lat,
              destination.lng,
              stations,
              now,
            ),
            now: now,
          );
        }
      }
    }
    // Never prefer a missing battery projection to a known one.
    _compareOnward = _onward.length == available.length;
    final ranked = available.indexed.toList()
      ..sort((a, b) {
        final order = _compare(a.$2, b.$2);
        return order == 0 ? a.$1.compareTo(b.$1) : order;
      });
    eligible = [for (final entry in ranked) entry.$2];
  }

  final List<RouteOption> options;
  final _reportedDown = <RouteOption>{};
  late final bool _compareOnward;
  final _onward = <RouteOption, OnwardCheck>{};
  OnwardCheck? onward(RouteOption option) => _onward[option];
  bool _needsCharge(RouteOption option) =>
      _compareOnward && onward(option)!.needsEarlierCharge;
  late final List<RouteOption> eligible;
  RouteOption? get recommended => eligible.firstOrNull;

  int _compare(RouteOption a, RouteOption b) {
    if (a.estimated != b.estimated) return a.estimated ? 1 : -1;
    if (_needsCharge(a) != _needsCharge(b)) return _needsCharge(a) ? 1 : -1;
    final time = a.minutes.compareTo(b.minutes);
    if (time != 0) return time;
    final stops = a.stops.length.compareTo(b.stops.length);
    if (stops != 0) return stops;
    final distance = a.km.compareTo(b.km);
    if (distance != 0) return distance;
    return (b.batteryOnArrival ?? 0).compareTo(a.batteryOnArrival ?? 0);
  }

  /// Explain a recommendation using only comparable data. An estimate is
  /// never treated as a time saving over a measured road route.
  String? explanation(RouteOption option) {
    if (_reportedDown.contains(option)) return 'Charger reported not working';
    if (option != recommended) return null;
    if (eligible.length == 1) return 'Only eligible route';
    final next = eligible[1];
    if (option.estimated != next.estimated) return 'Road data available';
    if (!_needsCharge(option) &&
        eligible
            .skip(1)
            .any(
              (o) =>
                  o.estimated == option.estimated &&
                  _needsCharge(o) &&
                  o.minutes <= option.minutes,
            )) {
      return onward(option)!.canReturn
          ? 'Keeps the return reserve'
          : 'Keeps a charger within reach';
    }
    if (option.minutes != next.minutes) {
      return option.estimated
          ? 'Shortest estimated time'
          : 'Fastest total time';
    }
    if (option.stops.length != next.stops.length) return 'Fewer charging stops';
    if (option.km != next.km) return 'Shorter distance';
    if ((option.batteryOnArrival ?? 0) > (next.batteryOnArrival ?? 0)) {
      return 'More battery on arrival';
    }
    return 'Equal total time';
  }

  /// Keep the existing three-card limit. When several roads compete with
  /// top-ups, keep a usable charging option as well as the best direct road.
  List<RouteOption> get shortlist {
    const limit = EstimatedRouteService.maxOptions;
    if (options.length <= limit) return options;
    final keep = <RouteOption>{};
    for (final charging in [false, true]) {
      final best = eligible
          .where((o) => o.stops.isNotEmpty == charging)
          .firstOrNull;
      if (best != null) keep.add(best);
    }
    for (final o in [...eligible, ...options]) {
      if (keep.length == limit) break;
      keep.add(o);
    }
    return options.where(keep.contains).toList();
  }
}
