import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../core/location/driver_fix.dart';
import '../data/battery_readings.dart';
import '../data/models.dart';
import '../domain/charging_rules.dart';
import '../domain/route_comparison.dart';
import '../domain/route_deviation.dart';
import '../domain/route_guidance.dart';
import '../domain/route_planner.dart';
import '../domain/trip_plan.dart';

abstract interface class NavigationSource implements Listenable {
  Place get location;
  bool get locationIsLive;
  RouteService get routeService;
  DateTime get now;
  Station? stationById(String? id);
  BatteryReading? liveReading(Vehicle vehicle);
  void setBattery(double pct, {Vehicle? vehicle});
  TripPlan tripPlan(Place destination, Place? customOrigin);
}

enum TripPhase {
  idle,
  loading,
  preview,
  empty,
  failed,
  live,
  paused,
  simulation,
}

enum RerouteStatus { idle, finding, unavailable }

/// An explicit stop decision or a pass without a confirmed charge. Retain the
/// actual departure reading across failures, deducting travel before a retry.
class _StopDeparture {
  _StopDeparture(this.stop, this.fix, this.battery, {required this.passed});
  final ChargingStop stop;
  final bool passed;
  Place fix;
  double battery;

  void move(Place next, Vehicle vehicle) {
    final km = Geo.haversineKm(fix.lat, fix.lng, next.lat, next.lng);
    if (km < 0.005) return;
    battery = ChargingRules.pctAfter(vehicle, battery, km);
    fix = next;
  }
}

/// Owns one journey independently of the map, panel animations and tab visibility.
class NavigationSession extends ChangeNotifier {
  NavigationSession(this._source) {
    _source.addListener(_refresh);
  }

  final NavigationSource _source;
  TripPhase _phase = TripPhase.idle;
  TripPlan? _plan;
  Place? _draftOrigin;
  RouteComparison? _comparison;
  RouteOption? _manualChoice;
  int _selected = 0;
  double _progress = 0;
  double _extraKm = 0;
  double _batteryDeficitPct = 0;
  DateTime? _batteryBaseline;
  double _beforeSignalLossKm = 0;
  Place? _lastFix;
  Place? _matchedFix;
  Place? _roadPosition;
  RouteDeviation? _deviation;
  RerouteStatus _reroute = RerouteStatus.idle;
  RerouteStatus _journeyCheck = RerouteStatus.idle;
  Timer? _cooldown;
  bool _guidanceEnabled = true;
  TrafficTiming? _traffic;
  ({DateTime time, double minutes})? _trafficBaseline;
  Object? _trafficRequest;
  final _excludedStations = <String>{};
  _StopDeparture? _departure;
  bool _rangeShortfall = false;
  bool _chargerUnavailable = false;

  bool get updatingTrip => _departure != null && _progress < 1;
  String get pauseMessage => switch (_reroute) {
    RerouteStatus.finding => updatingTrip ? 'Updating trip' : 'Rerouting',
    RerouteStatus.unavailable => 'Guidance paused',
    RerouteStatus.idle => offRoute ? 'Checking route' : 'Locating',
  };
  bool get rangeShortfall => _rangeShortfall;
  RouteGuidance get guidance => RouteGuidance(
    option!,
    _progress,
    _plan!.batteryPct,
    liveVehicle: _plan!.vehicle,
    extraKm: _extraKm + _beforeSignalLossKm + (_deviation?.confirmedKm ?? 0),
    batteryDeficitPct: _batteryDeficitPct,
    chargerUnavailable: chargerUnavailable,
    traffic: _traffic,
  );
  double? get liveBattery => _departure?.battery ?? guidance.battery;

  /// The first unresolved stop stays actionable through GPS jitter. Once it
  /// is resolved a new itinerary replaces the old one, including its stops.
  ChargingStop? get chargingStop {
    if (!navigating ||
        _phase == TripPhase.simulation ||
        _progress >= 1 ||
        _plan!.vehicle == null) {
      return null;
    }
    return _departure?.stop ?? option!.stops.firstOrNull;
  }

  bool get atChargingStop {
    final stop = chargingStop;
    if (stop == null) return false;
    final g = guidance;
    final beyond = g.traveledKm - stop.kmFromPrevious;
    return g.atCharger == stop ||
        (beyond >= 0 && beyond <= RouteGuidance.departureKm);
  }

  bool get chargerUnavailable =>
      _chargerUnavailable && !updatingTrip && _progress < 1;

  bool _unavailable(ChargingStop stop) {
    final station = _source.stationById(stop.station.id);
    final vehicle = _plan!.vehicle;
    return station == null ||
        vehicle == null ||
        ChargingRules.tripConnector(vehicle, station) == null ||
        ChargingRules.condition(station, _source.now) ==
            StationCondition.notWorking;
  }

  bool _refreshCharger() {
    final stop = chargingStop;
    final unavailable = stop != null && _unavailable(stop);
    if (unavailable == _chargerUnavailable) return false;
    _chargerUnavailable = unavailable;
    return true;
  }

  // A failed attempt to skip an upcoming, working stop shouldn't strand the
  // driver. Never restore a charger behind the driver or undo a charge.
  bool get canKeepStop =>
      updatingTrip &&
      canUpdateStop &&
      !_chargerUnavailable &&
      guidance.traveledKm + 0.015 < _departure!.stop.kmFromPrevious;

  bool keepStop(ChargingStop stop) {
    if (!canKeepStop || chargingStop != stop) return false;
    _excludedStations.remove(stop.station.id);
    _departure = null;
    _rangeShortfall = false;
    _cancelDeviation();
    _track(_source.location);
    notifyListeners();
    return true;
  }

  bool get canUpdateStop =>
      chargingStop != null &&
      _source.locationIsLive &&
      !offRoute &&
      _reroute != RerouteStatus.finding &&
      (_phase == TripPhase.live || updatingTrip);

  /// Omit the reading to skip a stop. Neither GPS arrival nor a community
  /// check-in is evidence that the planned energy was delivered.
  bool continueTrip(ChargingStop stop, {double? batteryPct}) {
    if (!canUpdateStop || chargingStop != stop) return false;
    if (batteryPct != null &&
        (!atChargingStop ||
            !batteryPct.isFinite ||
            batteryPct < 0 ||
            batteryPct > 100)) {
      return false;
    }
    // The profile vehicle may have changed since this drive started.
    final vehicle = _plan!.vehicle;
    _beginDeparture(stop, batteryPct: batteryPct);
    if (batteryPct != null) _source.setBattery(batteryPct, vehicle: vehicle);
    notifyListeners();
    return true;
  }

  void _beginDeparture(
    ChargingStop stop, {
    double? batteryPct,
    bool passed = false,
  }) {
    _excludedStations.add(stop.station.id);
    _departure = _StopDeparture(
      stop,
      _lastFix!,
      batteryPct ?? liveBattery ?? _plan!.batteryPct,
      passed: passed,
    );
    if (!passed) _phase = TripPhase.paused;
    _requestReroute();
  }

  // Keep the original review intact while automatic replacements update the
  // active trip. End route returns to the same selection and battery inputs.
  ({TripPlan plan, RouteComparison comparison, int selected})? _preview;
  Place? get driveOrigin => _preview?.plan.origin ?? _plan?.origin;
  RerouteStatus get reroute => _reroute;
  RerouteStatus get journeyCheck => _journeyCheck;

  /// Keep the last real position on signal loss, never the browsing fallback.
  Place? get lastFix => _lastFix;

  /// Shared phone and CarPlay marker. Route requests, charging decisions
  /// and detour distances always use the unmodified device position.
  Place? get driverPosition => _roadPosition ?? _lastFix;
  bool get offRoute => _deviation != null;
  Timer? _debounce;
  Timer? _deadline;
  int _revision = 0;

  TripPhase get phase => _phase;
  TripPlan? get plan => _plan;
  Place? get customOrigin => _plan?.customOrigin ?? _draftOrigin;
  RouteComparison? get comparison => _comparison;
  List<RouteOption> get options => _comparison?.options ?? const [];
  int get selected => _selected;
  RouteOption? get option => options.isEmpty ? null : options[_selected];
  double get progress => _progress;
  bool get navigating => switch (_phase) {
    TripPhase.live || TripPhase.paused || TripPhase.simulation => true,
    _ => false,
  };

  bool get canStart =>
      _phase == TripPhase.preview &&
      (option!.feasible || (_plan!.vehicle?.hasEngine ?? true));

  bool get liveAvailable =>
      option?.estimated == false &&
      option!.points.length >= 2 &&
      _plan?.customOrigin == null &&
      _source.locationIsLive &&
      !needsRefresh;

  // Don't spend a Directions request for every position update. If a driver
  // moved substantially while reviewing the trip, require a fresh preview.
  bool get needsRefresh {
    final p = _plan;
    if (p == null || p.customOrigin != null || !_source.locationIsLive) {
      return false;
    }
    final here = _source.location;
    return Geo.haversineKm(p.origin.lat, p.origin.lng, here.lat, here.lng) >
        0.1;
  }

  /// A start can be chosen before a destination. Only complete trips need
  /// a route request. A null start follows the device again.
  void setOrigin(Place? origin) {
    if (navigating) return;
    final destination = _plan?.destination;
    if (destination != null) {
      open(destination, origin: origin);
    } else if (_draftOrigin != origin) {
      _draftOrigin = origin;
      notifyListeners();
    }
  }

  void open(Place destination, {Place? origin}) {
    if (navigating) return;
    final next = _source.tripPlan(destination, origin);
    final p = _plan;
    if (p != null &&
        (_phase == TripPhase.loading || _phase == TripPhase.preview) &&
        TripPlan.samePlace(p.destination, destination) &&
        TripPlan.samePlace(p.origin, next.origin) &&
        p.source == next.source &&
        p.sameSettings(next)) {
      return;
    }
    _load(next);
  }

  void retry() {
    final p = _plan;
    if (p != null && !navigating && _phase != TripPhase.loading) {
      _load(_source.tripPlan(p.destination, p.customOrigin));
    }
  }

  void _refresh() {
    final p = _plan;
    if (p == null || _phase == TripPhase.simulation) return;
    if (navigating) {
      if (_progress >= 1) return;
      if (!_source.locationIsLive) {
        _trafficRequest = null;
        _cancelJourneyCheck();
        if (_phase != TripPhase.paused ||
            offRoute ||
            _reroute != RerouteStatus.idle) {
          _phase = TripPhase.paused;
          _beforeSignalLossKm += _deviation?.confirmedKm ?? 0;
          _cancelDeviation();
          notifyListeners();
        }
        return;
      }
      // Profile and station updates also notify the source. Match only
      // new GPS fixes, or a recovered signal at the previous position.
      if ((_phase == TripPhase.live ||
              offRoute ||
              _reroute != RerouteStatus.idle) &&
          identical(_lastFix, _source.location)) {
        final changed = _refreshCharger();
        if (_checkJourney() || changed) notifyListeners();
        return;
      }
      final previous = _progress;
      _track(_source.location);
      _checkJourney(advanced: _progress > previous);
      _checkTraffic();
      notifyListeners();
      return;
    }

    final next = _source.tripPlan(p.destination, p.customOrigin);
    final acquiredFix =
        p.source == TripOrigin.fallback && next.source == TripOrigin.device;
    if (!p.sameSettings(next)) {
      _load(next, debounce: true);
    } else if (acquiredFix) {
      if (p.origin.lat != next.origin.lat || p.origin.lng != next.origin.lng) {
        _load(next);
      } else {
        _plan = next;
        notifyListeners();
      }
    }
  }

  void setGuidanceEnabled(bool active) {
    _guidanceEnabled = active;
    if (!active) {
      _trafficRequest = null;
      _cancelJourneyCheck();
    }
  }

  // Apply each observation once, from the position at which it was received.
  // A higher reading never silently credits a planned charge or skips a stop.
  bool _applyReading(Vehicle vehicle) {
    final reading = _source.liveReading(vehicle);
    if (reading == null || !reading.updatedAt.isAfter(_batteryBaseline!)) {
      return false;
    }
    _batteryBaseline = reading.updatedAt;
    final charge = liveBattery;
    if (charge == null || reading.percent >= charge) return false;
    _batteryDeficitPct += charge - reading.percent;
    return true;
  }

  // A BEV must reach the next waypoint with its original reserve. A plug-in
  // hybrid keeps its electric-range warning without forcing a charging stop.
  bool get _belowReserve {
    if (_plan!.vehicle!.hasEngine) return false;
    final energy = guidance.energy;
    return energy != null && energy.nextArrivalPct < _plan!.reservePct;
  }

  /// Keep turns active while looking for a replacement. An outage can be
  /// reviewed at rest. Check automatically if the driver continues towards it.
  bool _checkJourney({bool advanced = false, bool retry = false}) {
    final vehicle = _plan!.vehicle;
    if (!_guidanceEnabled ||
        vehicle == null ||
        _progress >= 1 ||
        updatingTrip ||
        atChargingStop) {
      return _cancelJourneyCheck();
    }
    final corrected = _applyReading(vehicle);
    if (_phase != TripPhase.live ||
        _roadPosition == null ||
        _reroute != RerouteStatus.idle) {
      return _cancelJourneyCheck() || corrected;
    }
    final shortfall = (_extraKm > 0 || _batteryDeficitPct > 0) && _belowReserve;
    if (!shortfall && !option!.stops.any(_unavailable)) {
      return _cancelJourneyCheck() || corrected;
    }
    if (retry ||
        (_journeyCheck == RerouteStatus.idle && (shortfall || advanced))) {
      _requestReroute(journeyCheck: true);
      return true;
    }
    return corrected;
  }

  bool _cancelJourneyCheck() {
    if (_journeyCheck == RerouteStatus.idle) return false;
    if (_journeyCheck == RerouteStatus.finding) {
      _revision++;
      _deadline?.cancel();
    }
    _journeyCheck = RerouteStatus.idle;
    return true;
  }

  void retryJourneyCheck() {
    if (_journeyCheck != RerouteStatus.unavailable || !_source.locationIsLive) {
      return;
    }
    if (_checkJourney(retry: true)) notifyListeners();
  }

  bool get _canRefreshTraffic =>
      _guidanceEnabled &&
      _phase == TripPhase.live &&
      _source.locationIsLive &&
      _roadPosition != null &&
      _reroute == RerouteStatus.idle &&
      _journeyCheck != RerouteStatus.finding &&
      !updatingTrip &&
      !chargerUnavailable &&
      option!.legKm(0) - _progress * option!.km > 0.1;

  // Only accepted live fixes trigger traffic checks. No polling
  // timer, route replacement or replay of the current voice instruction.
  void _checkTraffic() {
    if (!_canRefreshTraffic) {
      _trafficRequest = null;
      return;
    }
    if (_trafficRequest != null) return;
    final now = _source.now;
    final baseline = _trafficBaseline ??= (
      time: _plan!.now,
      minutes: guidance.remainingDriveMinutes,
    );
    final elapsed = now.difference(baseline.time);
    if (elapsed < const Duration(minutes: 3)) return;
    final snapshot = guidance;
    final remaining = snapshot.remainingDriveMinutes;
    final delay = elapsed.inSeconds - (baseline.minutes - remaining) * 60;
    if (elapsed < const Duration(minutes: 5) && delay < 90) return;
    final service = _source.routeService;
    if (service is! TrafficService) return;
    _trafficBaseline = (time: now, minutes: remaining);
    final request = _trafficRequest = Object();
    unawaited(_refreshTraffic(service, snapshot, request));
  }

  Future<void> _refreshTraffic(
    TrafficService service,
    RouteGuidance snapshot,
    Object request,
  ) async {
    try {
      final times = await service
          .remainingLegMinutes(
            route: snapshot.route,
            origin: _lastFix!,
            destination: _plan!.destination,
            traveledKm: snapshot.traveledKm,
          )
          .timeout(const Duration(seconds: 12));
      if (_trafficRequest != request ||
          !_canRefreshTraffic ||
          option != snapshot.route ||
          times == null ||
          times.length != snapshot.route.stops.length + 1 ||
          times.any((t) => !t.isFinite || t <= 0)) {
        return;
      }
      _traffic = (
        fromKm: snapshot.traveledKm,
        minutes: List.unmodifiable(times),
      );
      _trafficBaseline = (
        time: _source.now,
        minutes: guidance.remainingDriveMinutes,
      );
      notifyListeners();
    } catch (_) {
      // Network, timeout and quota failures leave the last usable ETA in place.
    } finally {
      if (_trafficRequest == request) _trafficRequest = null;
    }
  }

  void _track(Place fix) {
    final previous = _lastFix;
    final wasLive = _phase == TripPhase.live;
    _lastFix = fix;
    _phase = TripPhase.live;
    _refreshCharger();
    final route = option!;
    final departure = _departure;
    if (departure != null) {
      departure.move(fix, _plan!.vehicle!);
      // On GPS recovery, don't apply the old response or spend another
      // Directions request without the driver's retry.
      if (_reroute == RerouteStatus.idle) _reroute = RerouteStatus.unavailable;
    }
    final anchor = _matchedFix;
    final match = route.corridor.matchDrive(
      fix,
      previousFix: anchor ?? _plan!.origin,
      maxOffset: RouteDeviation.corridorKm,
      previousKm: _progress * route.km,
    );
    // A stationary phone can drift through a turn or across the arrival
    // radius. Keep the last confirmed position until there is real travel.
    if (wasLive &&
        departure == null &&
        match != null &&
        anchor != null &&
        fix is DriverFix &&
        (fix.speed ?? double.infinity) < 1 &&
        Geo.haversineKm(anchor.lat, anchor.lng, fix.lat, fix.lng) * 1000 <=
            fix.accuracyMeters.clamp(5, 12)) {
      return;
    }
    _roadPosition = null;
    // A fix straight beyond a missed corner projects onto the vertex.
    // Don't consume the turn (or declare arrival just around it) until
    // there is evidence of travel onto the outgoing road.
    if (match != null &&
        departure == null &&
        !offRoute &&
        match.along < route.km &&
        (match.offset > 0.018 || (match.atVertex && match.offset > 0.002))) {
      final pending = route.nextStepAt(_progress)?.step;
      if (pending != null && pending.type != 'arrive') {
        final past = match.along - pending.atKm;
        // A nearby vertex well into the new road can also be a valid
        // match, particularly when Directions returns dense geometry.
        if (past >= -1e-6 && past <= (match.offset > 0.018 ? 0.025 : 0.003)) {
          return;
        }
      }
    }
    final end = route.points.last;
    final toEnd = Geo.haversineKm(fix.lat, fix.lng, end.lat, end.lng);
    // Require both endpoint proximity and route progress. On a loop the
    // driver may be beside the destination long before the last turn.
    final radius = math.min(0.02, route.km * 0.25);
    if (toEnd <= radius &&
        (route.km == 0 ||
            (match != null && route.km - match.along <= radius))) {
      // The destination may be just around a corner. Keep that final
      // maneuver visible until the driver has actually reached it.
      final pending = route.km == 0
          ? null
          : route.nextStepAt(match!.along / route.km)?.step;
      if (pending == null ||
          pending.type == 'arrive' ||
          pending.atKm >= route.km) {
        _advance(fix, 1);
        return;
      }
    }
    if (departure != null) {
      // While checking a drive-by, keep upcoming road turns visible. Once
      // stopped or if the request fails, do not direct the driver onward.
      if (match != null &&
          match.along < route.km &&
          match.along >= _progress * route.km - 0.1) {
        _progress = math.max(_progress, match.along / route.km);
        if (departure.passed && _reroute == RerouteStatus.finding) return;
      }
      _phase = TripPhase.paused;
      return;
    }
    // A station's parking bays can lie off the road snapped by Directions.
    // Require a recent approach on this leg as well as physical proximity.
    final stop = chargingStop;
    if (stop != null &&
        (match == null || atChargingStop) &&
        (stop.kmFromPrevious - _progress * route.km).abs() <= 0.15 &&
        Geo.haversineKm(fix.lat, fix.lng, stop.station.lat, stop.station.lng) <=
            0.045 &&
        stop.kmFromPrevious < route.km) {
      _advance(fix, stop.kmFromPrevious / route.km);
      return;
    }
    // A distant point can project onto the last vertex. Never let it finish
    // a drive or advance maneuvers until the phone returns to the road.
    // Moving substantially back along the same road also puts old cues
    // out of sequence. Small backward fixes still leave progress unchanged.
    if (match == null ||
        match.along >= route.km ||
        match.along < _progress * route.km - 0.1) {
      _phase = TripPhase.paused;
      final deviation = _deviation ??= RouteDeviation(previous ?? fix);
      if (deviation.record(fix) &&
          _guidanceEnabled &&
          _cooldown == null &&
          (_reroute == RerouteStatus.idle ||
              (_reroute == RerouteStatus.unavailable &&
                  deviation.takeRetry(fix)))) {
        _requestReroute();
      }
      return;
    }
    _roadPosition = match.position;
    _advance(fix, match.along / route.km);
    if (route.stops.isNotEmpty && guidance.passedCharger) {
      _beginDeparture(route.stops.first, passed: true);
    }
  }

  void _advance(Place fix, double progress) {
    _matchedFix = fix;
    final next = math.max(_progress, progress);
    // The rejoined stretch already consumes energy through route progress.
    // Only carry the additional distance. Do not extrapolate across GPS loss.
    final driven =
        _beforeSignalLossKm + (_deviation?.distanceToRejoin(fix) ?? 0);
    if (driven > 0) {
      _extraKm += math.max(0.0, driven - (next - _progress) * option!.km);
      _beforeSignalLossKm = 0;
    }
    _cancelDeviation();
    _progress = next;
  }

  void _cancelDeviation() {
    if (_reroute == RerouteStatus.finding) {
      _revision++;
      _deadline?.cancel();
    }
    _deviation = null;
    _reroute = RerouteStatus.idle;
  }

  void retryReroute() {
    if (_reroute != RerouteStatus.unavailable ||
        (!offRoute && !updatingTrip) ||
        !_source.locationIsLive) {
      return;
    }
    _requestReroute();
    notifyListeners();
  }

  // Reuse the existing planner, without replacing the displayed route or
  // entering preview/loading. Rejoining, losing GPS or ending invalidates
  // the reply even when the network request cannot be stopped.
  Future<void> _requestReroute({bool journeyCheck = false}) async {
    _cancelJourneyCheck();
    _trafficRequest = null;
    final active = _plan!;
    final snapshot = guidance;
    final request = active.remaining(
      _source.tripPlan(active.destination, null),
      _departure?.battery ?? snapshot.battery ?? active.batteryPct,
      _excludedStations,
    );
    _rangeShortfall = false;
    final revision = ++_revision;
    if (journeyCheck) {
      _journeyCheck = RerouteStatus.finding;
    } else {
      _reroute = RerouteStatus.finding;
    }
    // Suppress automatic request loops near a road boundary. Only new GPS
    // evidence can start another attempt after the cooldown.
    if (!journeyCheck && !updatingTrip) {
      _cooldown?.cancel();
      _cooldown = Timer(const Duration(seconds: 30), () => _cooldown = null);
    }
    void failed({required bool transient}) {
      if (revision != _revision) return;
      _revision++;
      _deadline?.cancel();
      if (journeyCheck) {
        _journeyCheck = RerouteStatus.unavailable;
        notifyListeners();
        return;
      }
      _reroute = RerouteStatus.unavailable;
      _deviation?.failedAt(transient ? _lastFix : null);
      _phase = TripPhase.paused;
      notifyListeners();
    }

    _deadline = Timer(
      const Duration(seconds: 20),
      () => failed(transient: true),
    );
    try {
      final result = await request.calculate(_source.routeService);
      if (revision != _revision) return;
      // Coalesce measurements received in flight. Never adopt a route that
      // was calculated with more energy than the latest observation allows.
      if (snapshot.batteryDeficitPct != _batteryDeficitPct) {
        _deadline?.cancel();
        unawaited(_requestReroute(journeyCheck: journeyCheck));
        return;
      }
      final fix = _lastFix!;
      final comparison = RouteComparison(
        List.unmodifiable(
          result.where((road) => !road.stops.any(_unavailable)),
        ),
        _source.now,
      );
      final choice = RouteDeviation.choose(
        comparison: comparison,
        guidance: snapshot,
        excluded: _excludedStations,
        request: request,
        fix: fix,
      );
      if (choice == null) {
        _rangeShortfall =
            updatingTrip &&
            comparison.options.any((o) => !o.estimated && !o.feasible);
        // A network fallback or an outdated start may recover with a new
        // position. A rejected itinerary still requires an explicit retry.
        final moved = Geo.haversineKm(
          request.origin.lat,
          request.origin.lng,
          fix.lat,
          fix.lng,
        );
        failed(
          transient:
              (result.isNotEmpty && result.every((road) => road.estimated)) ||
              (comparison.eligible.any((road) => !road.estimated) &&
                  moved > RouteDeviation.corridorKm),
        );
        return;
      }
      _cancelDeviation();
      _cancelJourneyCheck();
      _departure = null;
      _preview ??= (
        plan: active,
        comparison: _comparison!,
        selected: _selected,
      );
      _plan = request;
      _batteryBaseline = request.now;
      _comparison = comparison;
      _selected = comparison.options.indexOf(choice);
      // The new starting charge already includes the previous detour.
      _resetProgress();
      _track(fix);
      _checkTraffic();
      notifyListeners();
    } catch (_) {
      failed(transient: true);
    }
  }

  void _resetProgress() {
    _trafficRequest = null;
    _traffic = null;
    _trafficBaseline = null;
    _matchedFix = null;
    _roadPosition = null;
    _progress = 0;
    _extraKm = 0;
    _batteryDeficitPct = 0;
    _beforeSignalLossKm = 0;
  }

  void _finishDrive() {
    _cancelDeviation();
    _cancelJourneyCheck();
    _batteryBaseline = null;
    _cooldown?.cancel();
    _cooldown = null;
    _preview = null;
    _departure = null;
    _rangeShortfall = false;
    _excludedStations.clear();
    _chargerUnavailable = false;
    _lastFix = null;
    _resetProgress();
  }

  void _invalidate() {
    _draftOrigin = null;
    _revision++;
    _debounce?.cancel();
    _deadline?.cancel();
    _comparison = null;
    _selected = 0;
    _finishDrive();
  }

  void _load(TripPlan next, {bool debounce = false}) {
    final previous = _plan;
    if (previous == null ||
        previous.source != next.source ||
        !TripPlan.samePlace(previous.origin, next.origin) ||
        !TripPlan.samePlace(previous.destination, next.destination)) {
      _manualChoice = null;
    }
    _invalidate();
    final revision = _revision;
    _plan = next;
    _phase = TripPhase.loading;
    notifyListeners();
    if (revision != _revision) return;
    if (debounce) {
      _debounce = Timer(
        const Duration(milliseconds: 350),
        () => _calculate(next, revision),
      );
    } else {
      _calculate(next, revision);
    }
  }

  Future<void> _calculate(TripPlan p, int revision) async {
    // A late success must not replace the retry action or a newer journey.
    _deadline = Timer(const Duration(seconds: 20), () {
      if (_revision != revision) return;
      _revision++;
      _phase = TripPhase.failed;
      notifyListeners();
    });
    try {
      final result = await p.calculate(_source.routeService);
      if (_revision != revision) return;
      final comparison = RouteComparison(
        List.unmodifiable(result),
        p.now,
        vehicle: p.vehicle,
        destination: p.destination,
        stations: p.stations,
        reservePct: p.reservePct.toDouble(),
      );
      _comparison = comparison;
      final preferred = _manualChoice;
      if (preferred != null) {
        _manualChoice = comparison.eligible
            .where(preferred.samePath)
            .firstOrNull;
      }
      final choice = _manualChoice ?? comparison.recommended;
      _selected = choice == null
          ? math.max(0, result.indexWhere((o) => o.feasible))
          : result.indexOf(choice);
      _phase = result.isEmpty ? TripPhase.empty : TripPhase.preview;
    } catch (_) {
      if (_revision != revision) return;
      _phase = TripPhase.failed;
    }
    _deadline?.cancel();
    notifyListeners();
  }

  void select(int index) {
    if (_phase != TripPhase.preview || index < 0 || index >= options.length) {
      return;
    }
    _selected = index;
    _manualChoice = option;
    notifyListeners();
  }

  /// A tap on a stale live button must never start a simulation or vice versa.
  void start({required bool simulate}) {
    if (!canStart) return;
    if (needsRefresh) {
      retry();
      return;
    }
    if (!simulate && !liveAvailable) return;
    if (simulate) {
      _phase = TripPhase.simulation;
    } else {
      _batteryBaseline = _source.now;
      _track(_source.location);
      _checkTraffic();
    }
    notifyListeners();
  }

  void end() {
    if (!navigating) return;
    _phase = TripPhase.preview;
    final preview = _preview;
    if (preview != null) {
      _plan = preview.plan;
      _comparison = preview.comparison;
      _selected = preview.selected;
    }
    _finishDrive();
    _refresh();
    notifyListeners();
  }

  void clear() {
    _invalidate();
    _plan = null;
    _manualChoice = null;
    _phase = TripPhase.idle;
    notifyListeners();
  }

  @override
  void dispose() {
    _source.removeListener(_refresh);
    _invalidate();
    super.dispose();
  }
}
