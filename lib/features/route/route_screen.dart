import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/config/mapbox_config.dart';
import '../../core/location/device_location.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_motion.dart';
import '../../core/utils/format.dart';
import '../../core/widgets/basics.dart';
import '../../core/widgets/glass.dart';
import '../../core/widgets/overlays.dart';
import '../../data/battery_readings.dart';
import '../../data/models.dart';
import '../../data/place_search.dart';
import '../../domain/charging_rules.dart';
import '../../domain/route_comparison.dart';
import '../../domain/route_guidance.dart';
import '../../domain/route_planner.dart';
import '../../domain/trip_plan.dart';
import '../../state/app_state.dart';
import '../../state/navigation_session.dart';
import '../../state/navigation_voice.dart';
import '../charging/station_detail_screen.dart';
import '../charging/tools_screens.dart';
import '../shared/shared_widgets.dart';
import '../shell/app_shell.dart';
import '../shell/module_shortcuts.dart';
import 'battery_summary.dart';
import 'charging_stop_sheet.dart';
import 'destination_search.dart';
import 'ev_map.dart';
import 'route_option_tile.dart';
import 'stations_list.dart';

/// Route planning: a full-screen map with floating controls and a bottom
/// panel. Three states share the screen: browsing, route preview, and the
/// navigation view.
///
/// What is real and what is estimated or simulated:
/// - Real: station data, compatibility, status and live queue (refreshed
///   every minute), battery and range checks, the charging-stop rules, the
///   device location (in Luzon) and, with a Mapbox token, the map itself.
/// - Road data: signed in, distances, traffic-aware times, route lines and
///   turn instructions come from Mapbox (`RouteOption.estimated` is false).
///   Otherwise they are estimates, and the screen says so.
/// - Only explicit simulations advance on a timer. Live drives wait for GPS.
class RouteScreen extends StatefulWidget {
  const RouteScreen({super.key});

  @override
  State<RouteScreen> createState() => _RouteScreenState();
}

enum _CameraMove { fit, recenter, follow }

enum _Panel { browse, loading, error, preview, navigation, picking }

enum _Endpoint { origin, destination }

class _RouteScreenState extends State<RouteScreen>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  final _map = GlobalKey<EvMapViewState>();

  late final NavigationSession _session;
  TripPhase _previousPhase = TripPhase.idle;
  Place? get _origin => _session.customOrigin;
  int get _selected => _session.selected;
  bool get _navigating => _session.navigating;
  bool _compatibleOnly = true;

  final _recent = <PlaceHit>[];
  _Endpoint? _picking;
  Place? _pin;
  bool _returnToPlanner = false;
  bool _centerWhenLive = true;
  bool _requestedCenter = false;
  bool _following = true;
  int? _mapPointer;
  Offset _mapTouch = Offset.zero;
  bool get _liveDrive =>
      _session.phase == TripPhase.live || _session.phase == TripPhase.paused;

  void _resumeFollowing() {
    setState(() {
      _following = true;
      _pendingCamera = _CameraMove.follow;
    });
  }

  void _releaseMap(PointerEvent event) {
    if (event.pointer != _mapPointer) return;
    _mapPointer = null;
    if (_liveDrive && _following) _resumeFollowing();
  }

  /// Measure the space left for the map after the overlays settle.
  final _topKey = GlobalKey();
  final _details = ScrollController(keepScrollOffset: false);
  double _topHeight = 90;
  final _panelKey = GlobalKey();
  final _headerKey = GlobalKey<_PanelSectionState>();
  final _bodyKey = GlobalKey<_PanelSectionState>();
  double _panelHeight = 260;
  (Size, EdgeInsets, TextScaler)? _viewport;
  _CameraMove? _pendingCamera;
  bool _fitWhenReady = false;
  Animation<double>? _cover;

  void _coverChanged(AnimationStatus status) {
    if (status == AnimationStatus.dismissed && _pendingCamera != null) {
      setState(() {});
    }
  }

  void _takeCameraControl() {
    _centerWhenLive = false;
    _requestedCenter = false;
    _fitWhenReady = false;
    _pendingCamera = null;
  }

  void _measurePanel(bool landscape) {
    // A plan can finish behind the planner, search sheet or another tab.
    // Keep its camera request until the map can actually display the result.
    if (!mounted ||
        !TickerMode.valuesOf(context).enabled ||
        ModalRoute.of(context)?.isCurrent == false ||
        (_cover != null && !_cover!.isDismissed)) {
      return;
    }
    // The glass follows the animated height. Frame the map once using the
    // final height, so intermediate layouts never restart the camera.
    final panel = _panelKey.currentContext?.findRenderObject() as RenderBox?;
    final top = _topKey.currentContext?.size;
    if (panel == null || top == null || !panel.hasSize) return;
    var height = panel.size.height;
    if (!landscape && _details.hasClients) {
      // Extra content scrolls inside the panel, never over the map controls.
      final change =
          _headerKey.currentState!.heightDelta +
          _bodyKey.currentState!.heightDelta +
          _details.position.maxScrollExtent;
      height = panel.constraints.constrainHeight(height + change);
    }
    if ((height - _panelHeight).abs() > 0.5 ||
        (top.height - _topHeight).abs() > 0.5) {
      setState(() {
        _panelHeight = height;
        _topHeight = top.height;
      });
      return;
    }
    if (_centerWhenLive && context.read<AppState>().locationIsLive) {
      _centerWhenLive = false;
      if (_requestedCenter || (_session.plan == null && _picking == null)) {
        // A route selected while the first fix was pending takes priority.
        _pendingCamera ??= _CameraMove.recenter;
      }
      _requestedCenter = false;
    }
    final move = _pendingCamera;
    _pendingCamera = null;
    final options = _session.options;
    if (_picking != null && move == _CameraMove.fit) return;
    if (move == _CameraMove.follow && _liveDrive && _following) {
      if (_mapPointer != null) return;
      final guidance = _session.guidance;
      final nextKm = guidance.arrived || guidance.atCharger != null
          ? 0.0
          : math.min(
              guidance.maneuver?.km ?? double.infinity,
              guidance.next.km,
            );
      _map.currentState?.follow(_session.offRoute ? null : nextKm);
    } else if (move == _CameraMove.recenter) {
      _map.currentState?.recenter();
    } else if (move == _CameraMove.fit && _selected < options.length) {
      final route = options[_selected];
      _map.currentState?.fitTo([
        ...route.points,
        // Road geometry can end at the nearest drivable point to a pin.
        ?_origin,
        for (final stop in route.stops) stop.place,
        ?_session.plan?.destination,
      ]);
    }
  }

  /// Drives the simulated movement along the route.
  late final AnimationController _drive = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 26),
    // Reduced motion pauses the simulation rather than speeding up the trip.
    animationBehavior: AnimationBehavior.preserve,
  );

  /// Refreshes station status and queues while this tab is on screen.
  Timer? _queueTimer;

  void _refreshPilot() {
    if (!mounted ||
        !TickerMode.valuesOf(context).enabled ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return;
    }
    unawaited(context.read<AppState>().teslaPilot?.refresh());
  }

  @override
  void initState() {
    super.initState();
    _session = context.read<AppState>().navigation;
    _previousPhase = _session.phase;
    _fitWhenReady = _session.phase == TripPhase.loading;
    _session.addListener(_sessionChanged);
    WidgetsBinding.instance.addObserver(this);
    _queueTimer = Timer.periodic(const Duration(seconds: 60), (_) {
      // Hidden tabs have tickers switched off by the shell.
      if (mounted &&
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
          TickerMode.valuesOf(context).enabled) {
        context.read<AppState>().refreshStationActivity();
        _refreshPilot();
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // During a Cupertino pop the map is current before it is fully visible.
    // A native camera animation started during that slide can be cancelled.
    final cover = ModalRoute.of(context)?.secondaryAnimation;
    if (_cover != cover) {
      _cover?.removeStatusListener(_coverChanged);
      _cover = cover?..addStatusListener(_coverChanged);
    }
    final viewport = (
      MediaQuery.sizeOf(context),
      MediaQuery.paddingOf(context),
      MediaQuery.textScalerOf(context),
    );
    if (_liveDrive && _following) {
      _pendingCamera = _CameraMove.follow;
    } else if (!_liveDrive &&
        _viewport != viewport &&
        _session.options.isNotEmpty) {
      _pendingCamera ??= _CameraMove.fit;
    }
    _viewport = viewport;
    _syncSimulation();
    // The shell builds every tab at launch but switches tickers on only for
    // the visible one, so ask for location the first time Route is opened,
    // not when the app starts.
    if (TickerMode.valuesOf(context).enabled) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) context.read<AppState>().useDeviceLocation();
        _refreshPilot();
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final app = context.read<AppState>();
    final resumed = state == AppLifecycleState.resumed;
    // The location stream may briefly reset while permission is rechecked.
    if (resumed) {
      app.resumeDeviceLocation();
      _refreshPilot();
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      app.suspendLocationChecks();
    }
  }

  @override
  void dispose() {
    _cover?.removeStatusListener(_coverChanged);
    WidgetsBinding.instance.removeObserver(this);
    _session.removeListener(_sessionChanged);
    _queueTimer?.cancel();
    _details.dispose();
    _drive.dispose();
    super.dispose();
  }

  void _sessionChanged() {
    final phase = _session.phase;
    if (phase != _previousPhase) {
      // Keep the current reading position while GPS is recovering.
      final wasLive =
          _previousPhase == TripPhase.live ||
          _previousPhase == TripPhase.paused;
      if (!(wasLive && _liveDrive) &&
          _details.hasClients &&
          _details.offset != 0) {
        _details.jumpTo(0);
      }
      if (phase == TripPhase.loading) {
        _pendingCamera = null;
        _requestedCenter = false;
        _fitWhenReady = true;
      } else if (phase == TripPhase.idle) {
        _pendingCamera = _CameraMove.recenter;
      } else if (phase == TripPhase.preview) {
        if (_previousPhase != TripPhase.loading || _fitWhenReady) {
          _pendingCamera = _CameraMove.fit;
        }
        _fitWhenReady = false;
      } else if (_previousPhase == TripPhase.preview && _navigating) {
        _following = true;
        _pendingCamera = _liveDrive ? _CameraMove.follow : _CameraMove.fit;
      }
      _previousPhase = phase;
      if (phase == TripPhase.simulation) {
        _drive.reset();
        _syncSimulation();
      } else {
        _drive.stop();
      }
    }
    if (_liveDrive && _following) _pendingCamera = _CameraMove.follow;
    setState(() {});
  }

  void _syncSimulation() {
    if (_session.phase != TripPhase.simulation) return;
    // A zero-length trip is already complete, even when motion is paused.
    // A loop can have identical endpoints and still have distance to travel.
    if (_session.option?.km == 0) {
      if (!_drive.isCompleted) _drive.value = 1;
      return;
    }
    if (AppMotion.reduced(context) || !TickerMode.valuesOf(context).enabled) {
      _drive.stop();
    } else if (!_drive.isAnimating && !_drive.isCompleted) {
      _drive.forward();
    }
  }

  void _plan(Place destination, {Place? origin, String? detail}) {
    setState(() {
      _picking = null;
      _pin = null;
      final index = _recent.indexWhere(
        (r) => sameDestination(r.place, destination),
      );
      final previous = index < 0 ? null : _recent.removeAt(index);
      _recent.insert(
        0,
        PlaceHit(place: destination, detail: detail ?? previous?.detail ?? ''),
      );
      if (_recent.length > 6) _recent.removeLast();
    });
    _session.open(destination, origin: origin);
  }

  void _selectOption(int index) {
    if (_session.phase != TripPhase.preview ||
        _picking != null ||
        index < 0 ||
        index >= _session.options.length) {
      return;
    }
    _pendingCamera = _CameraMove.fit;
    _session.select(index);
  }

  void _editBattery() {
    showAppSheet<void>(
      context,
      title: 'Battery level',
      builder: (_) => const _BatterySheet(),
    );
  }

  Future<void> _showPlanner() async {
    if (!mounted || _navigating || _picking != null) return;
    final pick = await pushScreen<_Endpoint>(
      context,
      TripCheckScreen(
        onChangeOrigin: () => _search(_Endpoint.origin, true),
        onChangeDestination: () => _search(_Endpoint.destination, true),
        onBattery: _editBattery,
        onSelect: _selectOption,
      ),
    );
    if (!mounted || _navigating) return;
    if (pick != null) {
      _returnToPlanner = true;
      _beginPick(pick);
    } else if (_session.plan == null) {
      // An abandoned start must not affect the next quick search.
      _session.setOrigin(null);
    }
  }

  Future<void> _search([
    _Endpoint endpoint = _Endpoint.destination,
    bool fromPlanner = false,
  ]) async {
    final starting = endpoint == _Endpoint.origin;
    final destination = _session.plan?.destination;
    final here = context.read<AppState>().location;
    final choice = await showAppSheet<PlaceChoice>(
      context,
      title: starting ? 'Starting point' : 'Where to?',
      fillHeight: true,
      builder: (_) => DestinationSearch(
        currentLocation: starting ? here : null,
        near: starting ? null : _origin,
        recent: _recent,
        clearRecent: () {
          if (mounted) setState(_recent.clear);
        },
      ),
    );
    if (!mounted ||
        choice == null ||
        _navigating ||
        destination != _session.plan?.destination) {
      return;
    }
    final place = choice.hit?.place;
    if (place == null) {
      if (fromPlanner) {
        Navigator.of(context).pop(endpoint);
      } else {
        _beginPick(endpoint);
      }
    } else if (starting) {
      _session.setOrigin(identical(place, here) ? null : place);
    } else {
      _plan(place, origin: _origin, detail: choice.hit?.detail);
    }
  }

  void _beginPick(_Endpoint endpoint) {
    if (_navigating) return;
    _takeCameraControl();
    setState(() {
      _picking = endpoint;
      _pin = null;
    });
  }

  void _pickPoint(Place place) {
    if (!mounted || _navigating || !TickerMode.valuesOf(context).enabled) {
      return;
    }
    if (!MapboxConfig.inLuzon(place.lat, place.lng)) {
      if (_pin != null) setState(() => _pin = null);
      showToast(context, 'Choose a point within Luzon.', success: false);
      return;
    }
    final label = place.name.isEmpty
        ? 'Map pin · ${place.lat.toStringAsFixed(5)}, ${place.lng.toStringAsFixed(5)}'
        : place.name;
    setState(() {
      _picking ??= _Endpoint.destination;
      _pin = Place(label, place.lat, place.lng);
    });
  }

  void _cancelPick() {
    setState(() {
      _pin = null;
      _picking = null;
      if (_session.options.isNotEmpty) _pendingCamera = _CameraMove.fit;
    });
    if (_returnToPlanner) {
      _returnToPlanner = false;
      // Allow confirmation to update the shared plan before reopening it.
      WidgetsBinding.instance.addPostFrameCallback((_) => _showPlanner());
    }
  }

  void _confirmPick() {
    final pin = _pin;
    final endpoint = _picking;
    if (pin == null || endpoint == null || _navigating) return;
    _cancelPick();
    if (endpoint == _Endpoint.origin) {
      _session.setOrigin(pin);
    } else {
      _plan(pin, origin: _origin);
    }
  }

  void _station(Station station) {
    final stop = _session.chargingStop;
    if (_session.canUpdateStop && stop?.station.id == station.id) {
      showChargingStop(context, _session, stop!);
    } else if (_picking == null) {
      pushScreen(context, StationDetailScreen(stationId: station.id));
    } else {
      _pickPoint(Place(station.name, station.lat, station.lng));
    }
  }

  void _recenter() {
    _takeCameraControl();
    final state = context.read<AppState>();
    if (!state.locationIsLive) {
      _centerWhenLive = true;
      _requestedCenter = true;
      state.retryDeviceLocation();
    }
    // Keep the displayed position reachable even in an offline preview.
    _map.currentState?.recenter();
  }

  void _chargeNow() {
    final state = context.read<AppState>();
    final rec = state.recommendation;
    final option = rec?.options.firstOrNull ?? rec?.fallback;
    if (option == null) {
      showToast(
        context,
        state.me.vehicle == null
            ? 'Add a vehicle in Profile to get a recommended station.'
            : 'No suitable charger found while keeping your ${state.me.reservePct}% reserve.',
        success: false,
      );
      return;
    }
    final s = option.station;
    _plan(Place(s.name, s.lat, s.lng));
  }

  void _nearestService() {
    final state = context.read<AppState>();
    final here = state.location;
    final list = [...state.directory]
      ..sort(
        (a, b) => Geo.haversineKm(
          here.lat,
          here.lng,
          a.lat,
          a.lng,
        ).compareTo(Geo.haversineKm(here.lat, here.lng, b.lat, b.lng)),
      );
    if (list.isEmpty) {
      showToast(context, 'No service providers listed yet.', success: false);
      return;
    }
    _plan(Place(list.first.name, list.first.lat, list.first.lng));
  }

  Future<void> _report() async {
    final state = context.read<AppState>();
    final here = state.location;
    final nearest = [...state.stations]
      ..sort(
        (a, b) => Geo.haversineKm(
          here.lat,
          here.lng,
          a.lat,
          a.lng,
        ).compareTo(Geo.haversineKm(here.lat, here.lng, b.lat, b.lng)),
      );
    final picked = await pickOption<Station>(
      context,
      title: 'Report on which station?',
      options: nearest.take(6).toList(),
      label: (s) => s.name,
      subtitle: (s) =>
          '${s.city} · ${ChargingRules.condition(s, state.now).label.toLowerCase()}',
    );
    if (picked != null && mounted) {
      pushScreen(context, StationDetailScreen(stationId: picked.id));
    }
  }

  @override
  Widget build(BuildContext context) {
    final picking = _picking != null && TickerMode.valuesOf(context).enabled;
    return PopScope(
      canPop: !picking,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && picking) _cancelPick();
      },
      child: _routeView(context),
    );
  }

  Widget _routeView(BuildContext context) {
    // "Route here" from a station or provider.
    if (context.select<AppState, Place?>((s) => s.routeRequest) != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (!mounted) return;
        final request = context.read<AppState>().takeRouteRequest();
        if (request == null) return;
        if (_navigating) {
          final drive = _session.plan;
          final replace = await confirmAction(
            context,
            title: 'Replace active route?',
            message:
                'End guidance to ${drive!.destination.name} and plan a route to ${request.name}?',
            confirmLabel: 'Replace',
          );
          if (!mounted || !replace || !_navigating || _session.plan != drive) {
            return;
          }
          _session.clear();
        }
        _returnToPlanner = false;
        _plan(request);
      });
    }
    final state = context.watch<AppState>();
    final vehicle = state.me.vehicle;
    final battery = state.batteryFor();
    final now = state.now;
    final pad = MediaQuery.paddingOf(context);
    final plan = _session.plan;
    final destination = plan?.destination;
    final options = _session.options;
    final option = _session.option;
    final phase = _session.phase;
    final simulated = phase == TripPhase.simulation;
    final paused = phase == TripPhase.paused;

    final picking = _picking != null;
    final markers = <MapMarker>[
      for (final s in state.stations)
        if (!(option?.stops.any((x) => x.station.id == s.id) ?? false) &&
            (vehicle == null ||
                !_compatibleOnly ||
                ChargingRules.compatible(vehicle, s)))
          MapMarker(
            place: Place(s.name, s.lat, s.lng),
            kind: MarkerKind.station,
            stationId: s.id,
            tone: conditionTone(ChargingRules.condition(s, now)),
            dim: vehicle != null && !ChargingRules.compatible(vehicle, s),
            badge: switch (ChargingRules.waitingCount(s, now)) {
              0 => null,
              final n => '$n',
            },
            onTap: () => _station(s),
          ),
      for (final stop in option?.stops ?? const <ChargingStop>[])
        MapMarker(
          place: stop.place,
          kind: MarkerKind.stop,
          tone: _session.chargerUnavailable && _session.chargingStop == stop
              ? Tone.danger
              : Tone.teal,
          stationId: stop.station.id,
          onTap: () => _station(stop.station),
        ),
      if (_origin != null &&
          destination != null &&
          _picking != _Endpoint.origin)
        MapMarker(
          place: _origin!,
          kind: MarkerKind.destination,
          tone: Tone.neutral,
        ),
      if (_pin != null) MapMarker(place: _pin!, kind: MarkerKind.destination),
      if (destination != null && _picking != _Endpoint.destination)
        MapMarker(
          place: destination,
          kind: MarkerKind.destination,
          tone: Tone.cyan,
        ),
    ];

    final showHeader = destination != null && !_navigating && !picking;
    final panel = picking
        ? _Panel.picking
        : _navigating
        ? _Panel.navigation
        : destination == null
        ? _Panel.browse
        : phase == TripPhase.loading
        ? _Panel.loading
        : options.isEmpty
        ? _Panel.error
        : _Panel.preview;
    final size = MediaQuery.sizeOf(context);
    final safeWidth = size.width - pad.horizontal;
    final landscape = size.width > size.height && safeWidth >= 480;
    final sideWidth = landscape ? math.min(420.0, safeWidth * 0.49) : 0.0;
    final showProfile = AppShell.hasHeaderShortcuts(context) &&
        !picking && safeWidth - sideWidth >= 270;
    final available = math.max(0.0, size.height - pad.vertical - 18);
    final topLimit = available * (landscape ? 0.46 : 0.32);
    final compact =
        landscape ||
        available < 540 ||
        MediaQuery.textScalerOf(context).scale(14) > 19;
    if (TickerMode.valuesOf(context).enabled &&
        ModalRoute.isCurrentOf(context) != false) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _measurePanel(landscape),
      );
    }
    final routes = [
      for (final (i, o) in options.indexed)
        if (_navigating && i != _selected) const <Place>[] else o.points,
    ];
    RouteGuidance? snapshot;
    RouteGuidance guidanceAt(double t) {
      if (snapshot?.progress != t) {
        snapshot = simulated
            ? RouteGuidance(option!, t, plan!.batteryPct)
            : _session.guidance;
      }
      return snapshot!;
    }

    // Only the map and the two navigation readouts need simulation ticks.
    Widget tracking(Widget Function(double) builder) => AnimatedBuilder(
      animation: _drive,
      builder: (_, _) => builder(simulated ? _drive.value : _session.progress),
    );

    final top = AppValueTransition(
      value: _navigating,
      alignment: Alignment.topCenter,
      useIncomingHeight: true,
      child: _navigating && option != null
          ? tracking(
              (t) => paused
                  ? _PausedGuidance(session: _session)
                  : _NavBanner(
                      maxHeight: topLimit,
                      guidance: guidanceAt(t),
                      destination: destination!,
                      simulated: simulated,
                      voice: _liveDrive && state.navigationVoice.supported
                          ? state.navigationVoice
                          : null,
                    ),
            )
          : Row(
              children: [
                Builder(
                  builder: (anchor) => IconSquare(
                    icon: 'sliders',
                    label: 'Map options',
                    onTap: () => _openMenu(anchor),
                  ),
                ),
                const SizedBox(width: 8),
                IconSquare(
                  icon: 'pin',
                  label: 'Back to my position',
                  onTap: _recenter,
                ),
                if (vehicle != null) ...[
                  const SizedBox(width: 8),
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: _BatteryChip(
                        pct: battery.percent,
                        rangeKm: ChargingRules.remainingRangeKm(
                          vehicle,
                          battery.percent,
                        ).round(),
                        onTap: _editBattery,
                      ),
                    ),
                  ),
                ] else if (showProfile) const Spacer(),
                if (showProfile) ...[
                  const SizedBox(width: 8),
                  const ProfileShortcut(),
                ],
              ],
            ),
    );
    final status = Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        if (_liveDrive && state.navigationVoice.supported)
          _VoiceControl(voice: state.navigationVoice),
        if (_liveDrive && !_following) ...[
          if (state.navigationVoice.supported) const SizedBox(width: 8),
          IconSquare(
            icon: 'pin',
            label: 'Resume following',
            onTap: _resumeFollowing,
          ),
        ],
        if (_liveDrive) const SizedBox(width: 10),
        Expanded(
          child: Align(
            alignment: Alignment.centerRight,
            child: _LocationStatus(state: state),
          ),
        ),
      ],
    );
    // One scroll position for the endpoints, options and messages. The
    // driving actions stay outside it, including during a reroute.
    final actions = _navigating
        ? _DriveActions(
            stop: _session.canUpdateStop ? _session.chargingStop : null,
            session: _session,
            onEnd: _session.end,
          )
        : panel == _Panel.preview
        ? _PreviewActions(
            action: _primaryAction(state),
            onDetails: _showPlanner,
          )
        : null;
    final sheet = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Flexible(
          child: Glass(
            radius: 30,
            opacity: 0.74,
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 14),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Flexible(
                  child: SingleChildScrollView(
                    controller: _details,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        // Keep the destination and Clear action visible while the
                        // results below them replace the loading indicator.
                        _PanelSection(
                          key: _headerKey,
                          value: showHeader,
                          child: showHeader
                              ? _PreviewHeader(
                                  origin:
                                      _origin ??
                                      (plan!.source == TripOrigin.fallback
                                          ? plan.origin
                                          : null),
                                  destination: destination,
                                  onChangeOrigin: () =>
                                      _search(_Endpoint.origin),
                                  onChangeDestination: _search,
                                  onClose: _session.clear,
                                )
                              : const SizedBox.shrink(),
                        ),
                        _PanelSection(
                          key: _bodyKey,
                          value: panel,
                          child: picking
                              ? _MapPickerPanel(
                                  origin: _picking == _Endpoint.origin,
                                  pin: _pin,
                                  onConfirm: _confirmPick,
                                  onCancel: _cancelPick,
                                )
                              : _navigating && option != null
                              ? tracking(
                                  (t) => _NavPanel(
                                    guidance: guidanceAt(t),
                                    session: _session,
                                    reserve: plan!.reservePct,
                                    paused: paused,
                                    simulated: simulated,
                                  ),
                                )
                              : destination == null
                              ? _IdlePanel(
                                  recent: _recent,
                                  onSearch: _search,
                                  onPlan: _showPlanner,
                                  onPick: _plan,
                                )
                              : _PreviewPanel(
                                  comparison: _session.comparison,
                                  phase: phase,
                                  selected: _selected,
                                  onRetry: _session.retry,
                                  onSelect: _selectOption,
                                ),
                        ),
                      ],
                    ),
                  ),
                ),
                ?actions,
              ],
            ),
          ),
        ),
      ],
    );
    final overlays = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ConstrainedBox(
          key: _topKey,
          constraints: BoxConstraints(maxHeight: topLimit),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 2),
            child: SingleChildScrollView(
              primary: false,
              hitTestBehavior: HitTestBehavior.deferToChild,
              child: top,
            ),
          ),
        ),
        // Reserve a tappable patch of road even on short phones.
        if (!landscape)
          SizedBox(
            height: available * (compact ? (_navigating ? 0.16 : 0.20) : 0.22),
          ),
        Flexible(
          child: Align(
            alignment: Alignment.bottomCenter,
            child: Column(
              key: _panelKey,
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                status,
                if (!landscape) ...[
                  const SizedBox(height: 8),
                  Flexible(child: sheet),
                ],
              ],
            ),
          ),
        ),
      ],
    );

    return Stack(
      children: [
        Positioned.fill(
          child: Listener(
            onPointerDown: (event) {
              if (_liveDrive && _following && _mapPointer != null) {
                // A pinch gives control to the driver just like a pan.
                setState(() => _following = false);
              }
              _mapPointer = event.pointer;
              _mapTouch = event.position;
              _takeCameraControl();
            },
            onPointerUp: _releaseMap,
            onPointerCancel: _releaseMap,
            onPointerMove: (event) {
              if (_liveDrive &&
                  _following &&
                  (event.position - _mapTouch).distance > 6) {
                setState(() {
                  _following = false;
                  _pendingCamera = null;
                });
              }
            },
            child: tracking(
              (t) => EvMapView(
                key: _map,
                origin: _liveDrive ? _session.driveOrigin! : state.location,
                driverLocation: _liveDrive ? _session.driverPosition : null,
                signalLost: _liveDrive && !state.locationIsLive,
                markers: markers,
                onPick: picking ? _pickPoint : null,
                onLongPress: !picking && destination == null
                    ? _pickPoint
                    : null,
                onFallback: () => setState(() {
                  if (options.isNotEmpty) {
                    _pendingCamera = _liveDrive && _following
                        ? _CameraMove.follow
                        : _CameraMove.fit;
                  }
                }),
                routes: routes,
                selectedRoute: _selected,
                onSelectRoute: panel == _Panel.preview && routes.length > 1
                    ? _selectOption
                    : null,
                progress: _navigating ? t : null,
                insets: EdgeInsets.fromLTRB(
                  pad.left,
                  pad.top + 10 + _topHeight,
                  pad.right + (landscape ? sideWidth + 12 : 0),
                  pad.bottom + 8 + _panelHeight,
                ),
              ),
            ),
          ),
        ),

        // A keyboard on the search sheet can shrink the Scaffold behind
        // it. Keep the underlying controls in their original positions.
        Positioned(
          left: pad.left + 12,
          right: pad.right + 12,
          top: pad.top + 10,
          height: available,
          child: landscape
              ? Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Expanded(child: overlays),
                    const SizedBox(width: 12),
                    SizedBox(width: sideWidth, child: sheet),
                  ],
                )
              : overlays,
        ),
      ],
    );
  }

  /// The primary action only starts live guidance or resolves a prerequisite.
  /// Recheck after a route or location update, even before the next frame.
  (String, VoidCallback?) _primaryAction(AppState state) {
    final route = _session.option!;
    final action = _PreviewAction.forTrip(state);
    void activate() {
      if (!mounted ||
          _picking != null ||
          _session.phase != TripPhase.preview ||
          !identical(route, _session.option) ||
          _PreviewAction.forTrip(state) != action) {
        return;
      }
      switch (action) {
        case _PreviewAction.start:
          _session.start(simulate: false);
        case _PreviewAction.refresh || _PreviewAction.retryRoute:
          _session.retry();
        case _PreviewAction.useLocation:
          _session.setOrigin(null);
        case _PreviewAction.enableGps ||
            _PreviewAction.enableLocation ||
            _PreviewAction.retryLocation:
          state.recoverLocation();
        case _PreviewAction.waiting ||
            _PreviewAction.preview ||
            _PreviewAction.range:
          return;
      }
    }

    return (action.label, action.enabled ? activate : null);
  }

  bool get _canSimulate =>
      _picking == null && _session.canStart && !_session.needsRefresh;

  Future<void> _openMenu(BuildContext anchor) async {
    final state = context.read<AppState>();
    final preview = _session.option;
    final hasVehicle = state.me.vehicle != null;
    final browsing = _session.plan == null && _picking == null;
    final picked = await showAppMenu<String>(anchor, [
      if (_session.options.isNotEmpty && _picking == null)
        const AppMenuItem('fit', 'Show entire route', icon: 'route'),
      if (_canSimulate)
        const AppMenuItem('simulate', 'Simulate drive', icon: 'route'),
      if (preview?.estimated == true &&
          state.isRemote &&
          _picking == null &&
          _PreviewAction.forTrip(state) != _PreviewAction.retryRoute)
        const AppMenuItem('retry', 'Retry Route', icon: 'route'),
      if (browsing && hasVehicle)
        const AppMenuItem('charge', 'Charge now', icon: 'charging'),
      const AppMenuItem('stations', 'Station list', icon: 'map'),
      if (hasVehicle)
        AppMenuItem(
          'filter',
          _compatibleOnly ? 'Show all stations' : 'Compatible stations only',
          icon: 'sliders',
        ),
      if (state.canParticipate)
        const AppMenuItem('report', 'Report station', icon: 'alert'),
      if (browsing)
        const AppMenuItem('service', 'Nearest service', icon: 'wrench'),
      if (hasVehicle)
        const AppMenuItem('range', 'Round-trip range check', icon: 'battery'),
      if (hasVehicle && _session.plan != null && _picking == null)
        const AppMenuItem('trip', 'Trip check (list view)', icon: 'list'),
    ]);
    if (!mounted || _navigating || picked == null) return;
    switch (picked) {
      case 'simulate':
        if (_canSimulate && identical(preview, _session.option)) {
          _session.start(simulate: true);
        }
      case 'retry':
        if (_picking == null && identical(preview, _session.option)) {
          _session.retry();
        }
      case 'fit':
        _pendingCamera = _CameraMove.fit;
        setState(() {});
      case 'filter':
        setState(() => _compatibleOnly = !_compatibleOnly);
      case 'range':
        if (state.me.vehicle != null) {
          pushScreen(context, const RangeCheckScreen());
        }
      case 'trip':
        _showPlanner();
      case 'charge':
        if (_session.plan == null && _picking == null) _chargeNow();
      case 'service':
        if (_session.plan == null && _picking == null) _nearestService();
      case 'report':
        if (state.canParticipate) _report();
      case 'stations':
        showAppSheet<void>(
          context,
          title: 'Charging stations',
          builder: (_) => const StationsList(),
        );
    }
  }
}

// ───────────────────────────── Floating pieces ─────────────────────────────

class _LocationStatus extends StatelessWidget {
  const _LocationStatus({required this.state});

  final AppState state;

  @override
  Widget build(BuildContext context) {
    final note = state.locationNote;
    if (note == null && EvMapView.usesMapbox && state.locationIsLive) {
      return const SizedBox.shrink();
    }
    final text =
        note ??
        (EvMapView.usesMapbox
            ? 'Mapbox'
            : 'Map preview · Mapbox not connected');
    final badge = Glass(
      radius: 14,
      blur: 12,
      shadow: false,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      child: Text(
        text,
        maxLines: MediaQuery.textScalerOf(context).scale(11) > 16
            ? (note == null ? 1 : 2)
            : 4,
        overflow: TextOverflow.ellipsis,
        textAlign: TextAlign.right,
        style: const TextStyle(fontSize: 11, color: AppColors.inkSoft),
      ),
    );
    if (note == null) return badge;
    return Tooltip(
      message: note,
      excludeFromSemantics: true,
      child: Pressable(
        label: 'Retry location',
        onTap: state.recoverLocation,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: Align(alignment: Alignment.centerRight, child: badge),
        ),
      ),
    );
  }
}

class _BatteryChip extends StatelessWidget {
  const _BatteryChip({
    required this.pct,
    required this.rangeKm,
    required this.onTap,
  });

  final double pct;
  final int rangeKm;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final scale = MediaQuery.textScalerOf(context).scale(14);
        final showRange = constraints.maxWidth >= 54 + scale * 8;
        return Pressable(
          onTap: onTap,
          label:
              'Battery ${pct.round()} percent. About $rangeKm kilometers of range. Change battery level',
          child: ExcludeSemantics(
            child: Glass(
              radius: 18,
              blur: 14,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 24),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (constraints.maxWidth >= 50 + scale * 3) ...[
                      AppIcon(
                        'battery',
                        size: 18,
                        color: pct < 20 ? AppColors.danger : AppColors.ink,
                      ),
                      const SizedBox(width: 6),
                    ],
                    Flexible(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          '${pct.round()}%${showRange ? ' · $rangeKm km' : ''}',
                          style: const TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 14,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _BatterySheet extends StatelessWidget {
  const _BatterySheet();

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final me = state.me;
    final v = me.vehicle;
    if (v == null) return const SizedBox.shrink();
    final battery = state.batteryFor();
    final updated = battery.updatedAt?.toLocal();
    final range = ChargingRules.remainingRangeKm(v, battery.percent);
    final usable = ChargingRules.usableRangeKm(
      v,
      battery.percent,
      me.reservePct.toDouble(),
    );
    final status = switch (battery.charging) {
      ChargingState.unknown => null,
      ChargingState.disconnected => 'Disconnected',
      ChargingState.pluggedIn => 'Plugged in',
      ChargingState.charging => 'Charging',
      ChargingState.paused => 'Charging paused',
      ChargingState.completed => 'Charging complete',
      ChargingState.interrupted => 'Charging interrupted',
    };
    final small = Theme.of(context).textTheme.bodySmall;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        BatterySummary(
          vehicle: v,
          percent: battery.percent.round(),
          rangeKm: range.round(),
          chargingUntil: state.chargingLightUntil(battery),
        ),
        // The thumb follows the finger directly; values update as it moves.
        Slider(
          value: battery.percent,
          min: 0,
          max: 100,
          divisions: 100,
          semanticFormatterCallback: (v) => '${v.round()} percent battery',
          onChanged: state.setBattery,
        ),
        // Keep the sheet and slider still as the first edit replaces the
        // default prompt with the (usually shorter) local timestamp.
        IndexedStack(
          index: updated == null ? 0 : 1,
          children: [
            Text(
              'Default level. Enter the percentage shown on your vehicle.',
              style: small,
            ),
            if (updated != null)
              Text(
                '${battery.source == BatterySource.vehicle ? 'Last measured' : 'Last entered'} ${fmtDate(updated)} at ${fmtTime(updated)}',
                style: small,
              ),
          ],
        ),
        if (status != null) Text(status, style: small),
        Text(
          'Range is estimated from battery size and rated energy use. Traffic and temperature can affect it.',
          style: small,
        ),
        const SizedBox(height: 18),
        FieldLabel(
          'Safety reserve: ${me.reservePct}% · plan with about ${usable.round()} km',
        ),
        Slider(
          value: me.reservePct.toDouble(),
          min: 0,
          max: 30,
          divisions: 6,
          semanticFormatterCallback: (v) => '${v.round()} percent reserve',
          onChanged: (v) => state.setChargingPrefs(reservePct: v.round()),
        ),
        Text(
          'Routes keep at least this much battery on reaching every stop and the destination.',
          style: small,
        ),
        const SizedBox(height: 18),
        FieldLabel('Charge to ${me.chargeToPct}% at each stop'),
        Slider(
          value: me.chargeToPct.toDouble(),
          min: 50,
          max: 100,
          divisions: 10,
          semanticFormatterCallback: (v) => 'Charge to ${v.round()} percent',
          onChanged: (v) => state.setChargingPrefs(chargeToPct: v.round()),
        ),
      ],
    );
  }
}

// ─────────────────────────────── Idle panel ───────────────────────────────

class _IdlePanel extends StatelessWidget {
  const _IdlePanel({
    required this.recent,
    required this.onSearch,
    required this.onPlan,
    required this.onPick,
  });

  final List<PlaceHit> recent;
  final VoidCallback onSearch;
  final VoidCallback onPlan;
  final ValueChanged<Place> onPick;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Center(child: _Handle()),
        LayoutBuilder(
          builder: (context, constraints) {
            final search = Pressable(
              onTap: onSearch,
              label: 'Search for a destination',
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 15,
                ),
                decoration: BoxDecoration(
                  color: AppColors.white.withValues(alpha: 0.85),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: AppColors.white),
                ),
                child: const Row(
                  children: [
                    AppIcon('search', size: 20, color: AppColors.inkSoft),
                    SizedBox(width: 12),
                    Flexible(
                      child: Text(
                        'Where to?',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 16,
                          color: AppColors.inkSoft,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            );
            final plan = AppButton(
              label: 'Plan trip',
              kind: AppButtonKind.soft,
              onTap: onPlan,
            );
            if (constraints.maxWidth <
                108 + MediaQuery.textScalerOf(context).scale(15) * 10) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [search, const SizedBox(height: 8), plan],
              );
            }
            return Row(
              children: [
                Expanded(child: search),
                const SizedBox(width: 8),
                plan,
              ],
            );
          },
        ),
        // Additional recent destinations and Clear recent live in search.
        for (final p in recent.take(1))
          Pressable(
            onTap: () => onPick(p.place),
            child: Padding(
              padding: const EdgeInsets.only(top: 12, left: 4, bottom: 10),
              child: Row(
                children: [
                  const AppIcon('clock', size: 16, color: AppColors.inkSoft),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      p.detail.isNotEmpty &&
                              recent.any(
                                (other) =>
                                    other != p &&
                                    other.place.name == p.place.name,
                              )
                          ? '${p.place.name} · ${p.detail}'
                          : p.place.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w500),
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

class _Handle extends StatelessWidget {
  const _Handle();

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 38,
      height: 4,
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: AppColors.ink.withValues(alpha: 0.18),
        borderRadius: BorderRadius.circular(2),
      ),
    );
  }
}

class _MapPickerPanel extends StatelessWidget {
  const _MapPickerPanel({
    required this.origin,
    required this.pin,
    required this.onConfirm,
    required this.onCancel,
  });
  final bool origin;
  final Place? pin;
  final VoidCallback onConfirm;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final point = origin ? 'starting point' : 'destination';
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          pin?.name ?? 'Tap the map to choose a $point.',
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.titleMedium,
        ),
        const SizedBox(height: 10),
        LayoutBuilder(
          builder: (context, constraints) {
            final cancel = TextButton(
              onPressed: onCancel,
              child: const Text('Cancel'),
            );
            final confirm = AppButton(
              label: 'Set $point',
              onTap: pin == null ? null : onConfirm,
              expand: true,
            );
            if (constraints.maxWidth <
                64 + MediaQuery.textScalerOf(context).scale(15) * 14) {
              return Column(children: [confirm, cancel]);
            }
            return Row(
              children: [
                cancel,
                const SizedBox(width: 8),
                Expanded(child: confirm),
              ],
            );
          },
        ),
      ],
    );
  }
}

// ────────────────────────────── Route preview ──────────────────────────────

class _PanelSection extends StatefulWidget {
  const _PanelSection({super.key, required this.value, required this.child});

  final Object value;
  final Widget child;

  @override
  State<_PanelSection> createState() => _PanelSectionState();
}

class _PanelSectionState extends State<_PanelSection> {
  final _target = GlobalKey();

  // Queried after layout, never on individual animation ticks.
  double get heightDelta =>
      _target.currentContext!.size!.height - context.size!.height;

  @override
  Widget build(BuildContext context) => AppAnimatedSize(
    duration: AppMotion.slow,
    alignment: Alignment.bottomCenter,
    child: AppValueTransition(
      key: _target,
      value: widget.value,
      duration: AppMotion.fast,
      alignment: Alignment.bottomCenter,
      useIncomingHeight: true,
      child: widget.child,
    ),
  );
}

class _PreviewHeader extends StatelessWidget {
  const _PreviewHeader({
    required this.origin,
    required this.onChangeOrigin,
    required this.onChangeDestination,
    required this.destination,
    required this.onClose,
  });

  final Place? origin;
  final VoidCallback onChangeOrigin;
  final VoidCallback onChangeDestination;
  final Place destination;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    Widget endpoint(
      String label,
      String name,
      TextStyle? style,
      VoidCallback change,
    ) {
      return Pressable(
        label: label,
        onTap: change,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: Row(
            children: [
              Flexible(
                child: Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: style,
                ),
              ),
              const SizedBox(width: 6),
              const AppIcon('edit', size: 13, color: AppColors.tealDeep),
            ],
          ),
        ),
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Start and destination joined by a short line, like a route.
            const Padding(
              padding: EdgeInsets.only(top: 16),
              child: Column(
                children: [
                  _EndDot(filled: false),
                  SizedBox(
                    height: 32,
                    child: VerticalDivider(
                      width: 12,
                      thickness: 1.5,
                      color: AppColors.inkFaint,
                    ),
                  ),
                  _EndDot(filled: true),
                ],
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  endpoint(
                    'Change starting point',
                    origin?.name ?? 'Your location',
                    const TextStyle(fontSize: 14, color: AppColors.inkSoft),
                    onChangeOrigin,
                  ),
                  endpoint(
                    'Change destination',
                    destination.name,
                    text.titleMedium,
                    onChangeDestination,
                  ),
                ],
              ),
            ),
            Pressable(
              onTap: onClose,
              label: 'Clear route',
              child: Padding(
                padding: const EdgeInsets.all(5),
                child: Container(
                  width: 34,
                  height: 34,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: AppColors.white.withValues(alpha: 0.8),
                    shape: BoxShape.circle,
                  ),
                  child: const AppIcon('close', size: 16),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
      ],
    );
  }
}

class _PreviewPanel extends StatefulWidget {
  const _PreviewPanel({
    required this.comparison,
    required this.selected,
    required this.phase,
    required this.onRetry,
    required this.onSelect,
  });

  final RouteComparison? comparison;
  List<RouteOption> get options => comparison?.options ?? const [];
  final int selected;
  final TripPhase phase;
  final VoidCallback onRetry;
  final ValueChanged<int> onSelect;

  @override
  State<_PreviewPanel> createState() => _PreviewPanelState();
}

class _PreviewPanelState extends State<_PreviewPanel> {
  final _tiles = <int, GlobalKey>{};
  Size? _viewport;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final viewport = MediaQuery.sizeOf(context);
    if (_viewport != viewport) {
      _viewport = viewport;
      _revealSelection();
    }
  }

  @override
  void didUpdateWidget(_PreviewPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selected != widget.selected ||
        oldWidget.options != widget.options) {
      _revealSelection();
    }
  }

  // A choice made in the list review may be below the map's visible options.
  void _revealSelection() {
    if (widget.options.isEmpty) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final tile = _tiles[widget.selected]?.currentContext;
      if (tile == null) return;
      final position = Scrollable.of(tile).position;
      if (widget.selected == 0) {
        // Keep both endpoints visible when showing the first option.
        if (position.pixels > 0) position.jumpTo(0);
      } else {
        position.ensureVisible(tile.findRenderObject()!);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final list = widget.options;
    final selected = widget.selected;
    final phase = widget.phase;
    final option = list.isEmpty ? null : list[selected];
    final text = Theme.of(context).textTheme;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (phase == TripPhase.loading)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 22),
            child: Center(child: AppLoadingIndicator(label: 'Finding routes')),
          )
        else if (list.isEmpty) ...[
          Text(
            phase == TripPhase.empty
                ? 'No routes found for this trip.'
                : 'Could not load routes. Check your connection and try again.',
          ),
          const SizedBox(height: 10),
          AppButton(label: 'Retry', onTap: widget.onRetry, expand: true),
        ] else ...[
          for (final (i, o) in list.indexed)
            RouteOptionTile(
              key: _tiles.putIfAbsent(i, () => GlobalKey()),
              option: o,
              selected: i == selected,
              comparison: widget.comparison!,
              onTap: () => widget.onSelect(i),
            ),
          if (option != null && option.estimated)
            Padding(
              padding: const EdgeInsets.only(top: 2, bottom: 8),
              child: Text(
                context.read<AppState>().isRemote
                    ? 'Road routing is unavailable right now, so distances and times are straight-line estimates.'
                    : 'Sample mode: distances and times are straight-line estimates.',
                style: text.bodySmall?.copyWith(fontSize: 11.5),
              ),
            ),
        ],
      ],
    );
  }
}

enum _PreviewAction {
  start('Start Navigation'),
  waiting('Getting location…', enabled: false),
  enableLocation('Enable Location'),
  enableGps('Enable GPS'),
  retryLocation('Retry location'),
  useLocation('Use Current Location'),
  refresh('Refresh route'),
  retryRoute('Retry Route'),
  preview('Preview only', enabled: false),
  range('Insufficient range', enabled: false);

  const _PreviewAction(this.label, {this.enabled = true});
  final String label;
  final bool enabled;

  static _PreviewAction forTrip(AppState state) {
    final trip = state.navigation;
    if (trip.needsRefresh) return refresh;
    if (state.locationIsLive && trip.customOrigin != null) return useLocation;
    if (!trip.canStart) return range;
    if (trip.liveAvailable) return start;
    if (!state.locationIsLive) {
      if (state.locationNeedsRetry) return retryLocation;
      return switch (state.locationAccess) {
        LocationAccess.denied => enableLocation,
        LocationAccess.off => enableGps,
        _ => waiting,
      };
    }
    return state.isRemote ? retryRoute : preview;
  }
}

class _PreviewActions extends StatelessWidget {
  const _PreviewActions({required this.action, required this.onDetails});

  final (String, VoidCallback?) action;
  final VoidCallback onDetails;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final compact =
          constraints.maxWidth <
          80 + MediaQuery.textScalerOf(context).scale(15) * 14;
      return Row(
        children: [
          if (compact)
            IconSquare(
              icon: 'list',
              label: 'Trip details',
              filled: true,
              onTap: onDetails,
            )
          else
            AppButton(
              label: 'Trip details',
              kind: AppButtonKind.soft,
              small: true,
              onTap: onDetails,
            ),
          const SizedBox(width: 8),
          Expanded(
            child: AppButton(
              label: action.$1,
              fitLabel: true,
              icon: compact ? null : 'route',
              expand: true,
              onTap: action.$2,
            ),
          ),
        ],
      );
    },
  );
}

class _EndDot extends StatelessWidget {
  const _EndDot({required this.filled});

  final bool filled;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 10,
      height: 10,
      decoration: BoxDecoration(
        color: filled ? AppColors.teal : AppColors.white,
        shape: BoxShape.circle,
        border: Border.all(
          color: filled ? AppColors.teal : AppColors.inkFaint,
          width: 2,
        ),
      ),
    );
  }
}

// ─────────────────────────────── Navigation ───────────────────────────────

class _VoiceControl extends StatelessWidget {
  const _VoiceControl({required this.voice});

  final NavigationVoice voice;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: voice,
    builder: (_, _) {
      final label = voice.unavailable
          ? 'Voice unavailable. Retry voice guidance'
          : voice.muted
          ? 'Unmute voice guidance'
          : 'Mute voice guidance';
      return Tooltip(
        message: label,
        excludeFromSemantics: true,
        child: Pressable(
          label: label,
          onTap: voice.toggle,
          child: Glass(
            radius: 16,
            blur: 14,
            opacity: 0.6,
            child: SizedBox.square(
              dimension: 44,
              child: Icon(
                voice.unavailable
                    ? Icons.speaker_notes_off_rounded
                    : voice.muted
                    ? Icons.volume_off_rounded
                    : Icons.volume_up_rounded,
                size: 22,
                color: voice.unavailable ? AppColors.danger : AppColors.ink,
              ),
            ),
          ),
        ),
      );
    },
  );
}

class _PausedGuidance extends StatelessWidget {
  const _PausedGuidance({required this.session});

  final NavigationSession session;

  @override
  Widget build(BuildContext context) {
    const style = TextStyle(color: AppColors.white);
    return Glass(
      radius: 24,
      tint: AppColors.ink,
      opacity: 0.82,
      padding: const EdgeInsets.all(14),
      child: switch (session.reroute) {
        RerouteStatus.finding => AppLoadingIndicator(
          label: session.updatingTrip ? 'Updating trip…' : 'Rerouting…',
          textStyle: style,
        ),
        RerouteStatus.unavailable => Row(
          children: [
            Expanded(
              child: Semantics(
                liveRegion: true,
                child: Text(
                  session.rangeShortfall
                      ? 'No route found within your battery reserve'
                      : session.updatingTrip
                      ? 'Trip update unavailable · Guidance paused'
                      : 'Rerouting unavailable · Return to the route',
                  style: style,
                ),
              ),
            ),
            TextButton(
              onPressed: session.retryReroute,
              style: TextButton.styleFrom(foregroundColor: AppColors.white),
              child: const Text('Retry'),
            ),
          ],
        ),
        RerouteStatus.idle => Text(
          session.offRoute
              ? 'Guidance paused · Return to the route'
              : 'Guidance paused · Waiting for location',
          style: style,
        ),
      },
    );
  }
}

/// Top banner in the navigation view. Real turn-by-turn steps come from the
/// routing service; until then it names the next point on the route.
class _NavBanner extends StatelessWidget {
  const _NavBanner({
    required this.maxHeight,
    required this.voice,
    required this.guidance,
    required this.destination,
    required this.simulated,
  });

  final double maxHeight;
  final NavigationVoice? voice;
  final RouteGuidance guidance;
  final Place destination;
  final bool simulated;

  Widget _icon(
    RouteStep? step, {
    required bool arrived,
    required bool charging,
  }) {
    if (arrived) return const AppIcon('check');
    // An arrival modifier describes the side of the road, not a turn.
    if (step == null || step.type == 'arrive') {
      return AppIcon(charging ? 'charging' : 'flag');
    }
    final side = step.modifier?.split(' ').last;
    final direction = switch ((step.type, side)) {
      ('merge', _) => Icons.merge_rounded,
      ('fork', 'left') => Icons.fork_left_rounded,
      ('fork', 'right') => Icons.fork_right_rounded,
      ('on ramp' || 'off ramp', 'left') => Icons.ramp_left_rounded,
      ('on ramp' || 'off ramp', 'right') => Icons.ramp_right_rounded,
      ('roundabout' || 'rotary' || 'roundabout turn', 'left') =>
        Icons.roundabout_left_rounded,
      ('roundabout' || 'rotary' || 'roundabout turn', _) =>
        Icons.roundabout_right_rounded,
      _ => switch (step.modifier) {
        'left' => Icons.turn_left_rounded,
        'right' => Icons.turn_right_rounded,
        'slight left' => Icons.turn_slight_left_rounded,
        'slight right' => Icons.turn_slight_right_rounded,
        'sharp left' => Icons.turn_sharp_left_rounded,
        'sharp right' => Icons.turn_sharp_right_rounded,
        'straight' => Icons.straight_rounded,
        'uturn' => Icons.u_turn_left_rounded,
        _ => null,
      },
    };
    if (direction == null) return const AppIcon('map');
    return Icon(direction, size: 22, color: AppColors.ink);
  }

  @override
  Widget build(BuildContext context) {
    final next = guidance.next;
    final distance = navigationDistance(next.km);
    final charging = guidance.atCharger;
    final stop = charging ?? next.stop;
    final arrived = guidance.arrived;
    final step = charging == null ? guidance.maneuver : null;
    final headline = arrived
        ? 'You have arrived'
        : charging != null
        ? 'Charging stop · ${charging.station.name}'
        : step != null
        ? '${navigationDistance(step.km)} · ${step.step.text.trim()}'
        : stop != null
        ? 'Charging stop in $distance'
        : '$distance to go';
    final detail = guidance.chargerUnavailable
        ? 'Charger unavailable · Review stop'
        : charging != null
        ? 'Planned charge to ${charging.chargeToPct.round()}% · ${minutes(charging.chargeMinutes)}'
        : step != null && !arrived
        ? stop != null
              ? 'Charging stop in $distance · ${stop.station.name}'
              : '$distance to ${destination.name}'
        : stop?.station.name ?? destination.name;
    // The surrounding scroll view gives its child unbounded height. Budget
    // for two lines of guidance and one detail line inside the visible map.
    final scaler = MediaQuery.textScalerOf(context);
    const detailSize = 13.0;
    const padding = EdgeInsets.all(14);
    const compactPadding = EdgeInsets.symmetric(horizontal: 10, vertical: 8);
    final textHeight = maxHeight - 4; // Allow for line-height rounding.
    final compact =
        scaler.scale(14) > 19 ||
        (scaler.scale(18) * 2 + scaler.scale(detailSize)) * 1.45 >
            textHeight - padding.vertical;
    const lineHeight = 1.16;
    const compactTitle = 16.0;
    const compactLines = (compactTitle * 2 + detailSize) * lineHeight;
    // Keep system scaling until the three lines, padding and rounding
    // allowance would exceed the viewport. Leave the rest of the UI alone.
    final cueScaler = compact
        ? scaler.clamp(
            maxScaleFactor: math.max(
              1.0,
              (textHeight - compactPadding.vertical) / compactLines,
            ),
          )
        : scaler;
    final cueStyle = TextStyle(
      color: AppColors.white,
      fontSize: compact || step != null && !arrived ? compactTitle : 18,
      height: compact ? lineHeight : null,
      fontWeight: FontWeight.w700,
    );
    final shortStop =
        compact && !arrived && charging == null && step == null && stop != null;
    final banner = Glass(
      radius: 24,
      tint: AppColors.ink,
      opacity: 0.82,
      padding: compact ? compactPadding : padding,
      child: LayoutBuilder(
        builder: (context, constraints) {
          // Keep the simulation disclosure beside the cue. Stacking it
          // above the instruction can scroll the distance out of view.
          final stackTag =
              simulated && constraints.maxWidth < 90 + scaler.scale(14) * 17;
          const tag = FittedBox(
            fit: BoxFit.scaleDown,
            child: Tag('Simulated', tone: Tone.warning),
          );
          final icon = Container(
            width: 46,
            height: 46,
            alignment: Alignment.center,
            decoration: const BoxDecoration(
              gradient: AppColors.brandGradient,
              shape: BoxShape.circle,
            ),
            // Replace the old direction immediately. Only the new cue settles,
            // and distance ticks within the same step never replay it.
            child: TweenAnimationBuilder<double>(
              key: ValueKey((step?.step, arrived, stop != null)),
              tween: Tween(begin: AppMotion.overlayScale, end: 1),
              duration: AppMotion.of(context, AppMotion.fast),
              curve: AppMotion.enter,
              builder: (_, scale, child) =>
                  Transform.scale(scale: scale, child: child),
              child: _icon(
                step?.step,
                arrived: arrived,
                charging: stop != null,
              ),
            ),
          );
          return Row(
            children: [
              if (stackTag)
                SizedBox(
                  width: (constraints.maxWidth * 0.3).clamp(72.0, 98.0),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [icon, const SizedBox(height: 4), tag],
                  ),
                )
              else
                icon,
              SizedBox(width: compact ? 8 : 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (shortStop)
                      // Keep the number and unit together even on short phones.
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          '$distance\nto charger',
                          semanticsLabel: headline,
                          textScaler: cueScaler,
                          style: cueStyle,
                        ),
                      )
                    else
                      Text(
                        headline,
                        textScaler: cueScaler,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: cueStyle,
                      ),
                    Text(
                      detail,
                      textScaler: cueScaler,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: AppColors.white.withValues(alpha: 0.85),
                        fontSize: detailSize,
                        height: compact ? lineHeight : null,
                      ),
                    ),
                  ],
                ),
              ),
              if (simulated && !stackTag) ...[const SizedBox(width: 8), tag],
            ],
          );
        },
      ),
    );
    final speaker = voice;
    if (speaker == null) return banner;
    return ListenableBuilder(
      listenable: speaker,
      child: banner,
      builder: (_, child) => speaker.muted || speaker.unavailable
          ? child!
          : Pressable(
              label: 'Repeat instruction',
              onTap: speaker.repeat,
              child: child!,
            ),
    );
  }
}

class _NavPanel extends StatelessWidget {
  const _NavPanel({
    required this.session,
    required this.guidance,
    required this.reserve,
    required this.paused,
    required this.simulated,
  });

  final NavigationSession session;
  final RouteGuidance guidance;
  final int reserve;
  final bool paused;
  final bool simulated;

  @override
  Widget build(BuildContext context) {
    final battery = simulated ? guidance.battery : session.liveBattery;
    final energy = paused || session.updatingTrip || guidance.arrived
        ? null
        : guidance.energy;
    final belowReserve = energy != null && energy.nextArrivalPct < reserve;
    final warning = belowReserve ? 'Below reserve' : 'Charger unavailable';
    final checking = session.journeyCheck == RerouteStatus.finding;
    final compact = MediaQuery.textScalerOf(context).scale(14) > 19;
    final eta = DateTime.now().add(
      Duration(minutes: guidance.remainingMinutes.round()),
    );
    final facts = [
      _NavFact(
        value: paused || session.updatingTrip ? '—' : fmtTime(eta),
        label: 'arrival',
        description: 'Estimated arrival',
      ),
      _NavFact(
        value: navigationDistance(guidance.remainingKm),
        label: 'remaining',
        description: 'Remaining distance',
      ),
      if (battery != null)
        _NavFact(
          value: '${battery.floor()}%',
          label: 'est. battery',
          description: 'Estimated battery',
          warn: battery < math.max(reserve, 15) || belowReserve,
          hint: energy == null
              ? null
              : 'Estimated ${drivingEnergy(energy.remainingKwh)} '
                    'to drive the remaining distance on electricity.'
                    '${belowReserve ? ' Below reserve on this leg.' : ''}',
        ),
    ];
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Center(child: _Handle()),
        if (!simulated &&
            !paused &&
            session.journeyCheck != RerouteStatus.idle) ...[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Semantics(
                  liveRegion: true,
                  child: Text(
                    checking
                        ? 'Checking remaining range'
                        : compact
                        ? warning
                        : '$warning · No alternative found',
                    semanticsLabel: compact && !checking
                        ? '$warning · No alternative found'
                        : null,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
              ),
              if (session.journeyCheck == RerouteStatus.unavailable)
                TextButton(
                  onPressed: session.retryJourneyCheck,
                  child: const Text('Retry'),
                ),
            ],
          ),
          const SizedBox(height: 8),
        ],
        LayoutBuilder(
          builder: (context, constraints) {
            final minimum = MediaQuery.textScalerOf(context).scale(20) * 4;
            if (constraints.maxWidth < minimum * facts.length) {
              return Wrap(spacing: 16, runSpacing: 8, children: facts);
            }
            return Row(
              children: [for (final fact in facts) Expanded(child: fact)],
            );
          },
        ),
        const SizedBox(height: 12),
        ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: LinearProgressIndicator(
            semanticsLabel: simulated
                ? 'Simulated trip progress'
                : 'Trip progress',
            value: guidance.progress,
            minHeight: 6,
            backgroundColor: AppColors.white.withValues(alpha: 0.7),
            color: AppColors.teal,
          ),
        ),
        if (simulated) ...[
          const SizedBox(height: 8),
          Text(
            guidance.route.estimated
                ? 'Simulated drive on an estimated route. Turn-by-turn directions return when road routing is available.'
                : 'Simulated drive. Progress follows the preview route independently of GPS.',
            style: Theme.of(context).textTheme.bodySmall
                ?.copyWith(fontSize: 11.5),
          ),
        ],
        const SizedBox(height: 10),
        if (session.updatingTrip && !paused) ...[
          const AppLoadingIndicator(label: 'Checking remaining range'),
          const SizedBox(height: 8),
        ],
      ],
    );
  }
}

class _DriveActions extends StatelessWidget {
  const _DriveActions({
    required this.stop,
    required this.session,
    required this.onEnd,
  });

  final ChargingStop? stop;
  final NavigationSession session;
  final VoidCallback onEnd;

  @override
  Widget build(BuildContext context) {
    final largeText = MediaQuery.textScalerOf(context).scale(15) > 22;
    final end = AppButton(
      label: 'End route',
      small: largeText,
      kind: AppButtonKind.danger,
      expand: true,
      onTap: onEnd,
    );
    final current = stop;
    if (current == null ||
        (session.updatingTrip &&
            !session.atChargingStop &&
            !session.canKeepStop)) {
      return end;
    }
    final review = AppButton(
      small: largeText,
      label: session.canKeepStop || session.chargerUnavailable
          ? 'Review stop'
          : session.atChargingStop
          ? 'Continue trip'
          : 'Stop details',
      kind: session.atChargingStop ? AppButtonKind.primary : AppButtonKind.soft,
      expand: true,
      onTap: () => showChargingStop(context, session, current),
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth <
            MediaQuery.textScalerOf(context).scale(15) * 20) {
          return Column(children: [review, const SizedBox(height: 8), end]);
        }
        return Row(
          children: [
            Expanded(child: review),
            const SizedBox(width: 8),
            Expanded(child: end),
          ],
        );
      },
    );
  }
}

class _NavFact extends StatelessWidget {
  const _NavFact({
    required this.value,
    required this.label,
    required this.description,
    this.hint,
    this.warn = false,
  });

  final String value;
  final String label;
  final String description;
  final String? hint;
  final bool warn;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      container: true,
      excludeSemantics: true,
      label: '$description ${value == '—' ? 'unavailable' : value}',
      hint: hint,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            value,
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w700,
              color: warn ? AppColors.danger : AppColors.ink,
            ),
          ),
          Text(
            label,
            style: const TextStyle(fontSize: 11.5, color: AppColors.inkSoft),
          ),
        ],
      ),
    );
  }
}
