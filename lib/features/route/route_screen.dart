import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_motion.dart';
import '../../core/utils/format.dart';
import '../../core/widgets/basics.dart';
import '../../core/widgets/glass.dart';
import '../../core/widgets/overlays.dart';
import '../../core/widgets/vehicle_artwork.dart';
import '../../data/models.dart';
import '../../data/place_search.dart';
import '../../data/seed_data.dart';
import '../../domain/charging_rules.dart';
import '../../domain/route_planner.dart';
import '../../state/app_state.dart';
import '../charging/station_detail_screen.dart';
import '../charging/tools_screens.dart';
import '../shared/shared_widgets.dart';
import 'ev_map.dart';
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
/// - Navigation follows the device location along a road route. Without a
///   live location or road route the movement is simulated and labelled.
class RouteScreen extends StatefulWidget {
  const RouteScreen({super.key});

  @override
  State<RouteScreen> createState() => _RouteScreenState();
}

enum _CameraMove { fit, recenter }

enum _Panel { browse, loading, preview, navigation }

class _RouteScreenState extends State<RouteScreen>
    with SingleTickerProviderStateMixin {
  final _map = GlobalKey<EvMapViewState>();

  Place? _destination;

  /// Route options for [_destination]; null while they are being planned.
  List<RouteOption>? _options;
  int _selected = 0;
  bool _navigating = false;
  bool _compatibleOnly = true;

  /// Identifies the inputs of the plan in flight, so a slower earlier
  /// request cannot overwrite a newer one.
  String? _planKey;
  int _planRevision = 0;
  final _recent = <Place>[];

  /// Measured height of the bottom panel, so the map can frame the route in
  /// the space above it.
  final _panelKey = GlobalKey();
  final _headerKey = GlobalKey<_PanelSectionState>();
  final _bodyKey = GlobalKey<_PanelSectionState>();
  double _panelHeight = 260;
  Size? _viewport;
  _CameraMove? _pendingCamera;
  bool _fitWhenReady = false;

  void _takeCameraControl() {
    _fitWhenReady = false;
    _pendingCamera = null;
  }

  void _measurePanel() {
    if (!mounted) return;
    // The glass follows the animated height. Frame the map once using the
    // final height, so intermediate layouts never restart the camera.
    final panel = _panelKey.currentContext?.size;
    if (panel == null) return;
    final height =
        panel.height +
        _headerKey.currentState!.heightDelta +
        _bodyKey.currentState!.heightDelta;
    if ((height - _panelHeight).abs() > 0.5) {
      // The map receives its new inset on the next build. Fit only then.
      setState(() => _panelHeight = height);
      return;
    }
    final move = _pendingCamera;
    _pendingCamera = null;
    final options = _options;
    if (move == _CameraMove.recenter) {
      _map.currentState?.recenter();
    } else if (move == _CameraMove.fit &&
        options != null &&
        _selected < options.length) {
      _map.currentState?.fitTo(options[_selected].points);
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

  /// Furthest progress reached from the device location while navigating,
  /// so a GPS jitter never moves the driver backwards.
  double _liveProgress = 0;

  @override
  void initState() {
    super.initState();
    _queueTimer = Timer.periodic(const Duration(seconds: 60), (_) {
      // Hidden tabs have tickers switched off by the shell.
      if (mounted && TickerMode.valuesOf(context).enabled) {
        context.read<AppState>().refreshStationActivity();
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final viewport = MediaQuery.sizeOf(context);
    if (_viewport != viewport && _options != null) {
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
      });
    }
  }

  @override
  void dispose() {
    _queueTimer?.cancel();
    _drive.dispose();
    super.dispose();
  }

  /// True when the navigation view can follow the device along a road
  /// route instead of simulating the drive.
  bool _followsDevice(AppState state, RouteOption? option) =>
      option != null &&
      !option.estimated &&
      state.locationIsLive &&
      _origin == null;

  void _syncSimulation() {
    final reduced = AppMotion.reduced(context);
    final visible = TickerMode.valuesOf(context).enabled;
    if (!_navigating) return;
    if (reduced ||
        !visible ||
        _followsDevice(context.read<AppState>(), _options![_selected])) {
      _drive.stop();
    } else if (!_drive.isAnimating && !_drive.isCompleted) {
      _drive.forward();
    }
  }

  /// Starting point chosen by the user; null means their current location.
  Place? _origin;

  String _keyFor(AppState state, Place destination) => [
    _origin?.name,
    destination.name,
    state.batteryPct.round(),
    state.me.vehicle?.name,
    state.me.chargeToPct,
    state.me.reservePct,
  ].join('|');

  Future<void> _plan(Place destination) async {
    final state = context.read<AppState>();
    final key = _keyFor(state, destination);
    final revision = ++_planRevision;
    _drive.stop();
    setState(() {
      _pendingCamera = null;
      _fitWhenReady = true;
      _destination = destination;
      _options = null;
      _selected = 0;
      _navigating = false;
      _planKey = key;
      _recent
        ..removeWhere((p) => p.name == destination.name)
        ..insert(0, destination);
    });
    final options = await state.routeService.plan(
      origin: _origin ?? state.location,
      destination: destination,
      vehicle: state.me.vehicle,
      batteryPct: state.batteryPct,
      stations: state.stations,
      now: state.now,
      chargeToPct: state.me.chargeToPct.toDouble(),
      reservePct: state.me.reservePct.toDouble(),
    );
    if (!mounted || revision != _planRevision || _planKey != key) return;
    setState(() {
      _options = options;
      if (_fitWhenReady) _pendingCamera = _CameraMove.fit;
      _fitWhenReady = false;
    });
  }

  void _clear() {
    _drive.stop();
    setState(() {
      _destination = null;
      _origin = null;
      _options = null;
      _navigating = false;
      _planKey = null;
      _pendingCamera = _CameraMove.recenter;
    });
  }

  void _start() {
    final options = _options;
    if (options == null || _selected >= options.length) return;
    _drive.reset();
    setState(() {
      _navigating = true;
      _liveProgress = 0;
      _pendingCamera = _CameraMove.fit;
    });
    _syncSimulation();
  }

  void _end() {
    _drive.stop();
    setState(() {
      _navigating = false;
      _pendingCamera = _CameraMove.fit;
    });
  }

  Future<void> _search() async {
    final picked = await showAppSheet<Place>(
      context,
      title: 'Where to?',
      builder: (_) => const _DestinationSearch(),
    );
    if (picked != null && mounted) _plan(picked);
  }

  /// Lets the user start the trip from somewhere other than where they are.
  Future<void> _pickOrigin() async {
    final state = context.read<AppState>();
    final picked = await showAppSheet<Place>(
      context,
      title: 'Starting point',
      builder: (_) => const _DestinationSearch(offerCurrentLocation: true),
    );
    final destination = _destination;
    if (picked == null || !mounted || destination == null) return;
    setState(() => _origin = picked == state.location ? null : picked);
    _plan(destination);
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
            : 'No compatible station is within reach at this battery level.',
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

  Future<void> _report(BuildContext anchor) async {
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
      anchor,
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
    // "Route here" from a station, provider or trip check.
    if (context.select<AppState, Place?>((s) => s.routeRequest) != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final request = context.read<AppState>().takeRouteRequest();
        if (request == null) return;
        if (_navigating) _end();
        _origin = null; // from where the driver is
        _plan(request);
      });
    }
    final state = context.watch<AppState>();
    final vehicle = state.me.vehicle;
    final now = state.now;
    final pad = MediaQuery.paddingOf(context);
    final destination = _destination;
    final options = _options;
    final option = options != null && _selected < options.length
        ? options[_selected]
        : null;

    // Battery or vehicle changed while a route is shown: plan again.
    if (destination != null &&
        !_navigating &&
        _planKey != _keyFor(state, destination)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _destination == destination) _plan(destination);
      });
    }

    final compatibleCount = vehicle == null
        ? 0
        : state.stations
              .where((s) => ChargingRules.compatible(vehicle, s))
              .length;
    final markers = <MapMarker>[
      for (final s in state.stations)
        if (!(option?.stops.any((x) => x.station.id == s.id) ?? false) &&
            (vehicle == null ||
                !_compatibleOnly ||
                ChargingRules.compatible(vehicle, s)))
          MapMarker(
            place: Place(s.name, s.lat, s.lng),
            kind: MarkerKind.station,
            tone: conditionTone(ChargingRules.condition(s, now)),
            dim: vehicle != null && !ChargingRules.compatible(vehicle, s),
            badge: switch (ChargingRules.waitingCount(s, now)) {
              0 => null,
              final n => '$n',
            },
            onTap: () =>
                pushScreen(context, StationDetailScreen(stationId: s.id)),
          ),
      for (final stop in option?.stops ?? const <ChargingStop>[])
        MapMarker(
          place: stop.place,
          kind: MarkerKind.stop,
          tone: Tone.teal,
          onTap: () => pushScreen(
            context,
            StationDetailScreen(stationId: stop.station.id),
          ),
        ),
      if (_origin != null && destination != null)
        MapMarker(
          place: _origin!,
          kind: MarkerKind.destination,
          tone: Tone.neutral,
        ),
      if (destination != null)
        MapMarker(
          place: destination,
          kind: MarkerKind.destination,
          tone: Tone.cyan,
        ),
    ];

    final showHeader = destination != null && !_navigating;
    final panel = _navigating
        ? _Panel.navigation
        : destination == null
        ? _Panel.browse
        : options == null
        ? _Panel.loading
        : _Panel.preview;
    // A new selection replaces any pending camera move.
    WidgetsBinding.instance.addPostFrameCallback((_) => _measurePanel());
    final live = _navigating && _followsDevice(state, option);
    if (live) {
      _liveProgress = math.max(
        _liveProgress,
        option!.progressOf(state.location),
      );
    }
    final routes = [
      if (options != null)
        for (final o in options) o.points,
    ];
    // Only the map and the two navigation readouts need simulation ticks.
    Widget tracking(Widget Function(double) builder) => AnimatedBuilder(
      animation: _drive,
      builder: (_, _) => builder(live ? _liveProgress : _drive.value),
    );

    return Stack(
      children: [
        Positioned.fill(
          child: Listener(
            onPointerDown: (_) => _takeCameraControl(),
            child: tracking(
              (t) => EvMapView(
                key: _map,
                origin: state.location,
                markers: markers,
                routes: routes,
                selectedRoute: _selected,
                progress: _navigating ? t : null,
                bottomInset: _panelHeight + pad.bottom,
              ),
            ),
          ),
        ),

        // ── Top: floating controls, or the navigation banner
        Positioned(
          top: pad.top + 10,
          left: 14,
          right: 14,
          child: AppValueTransition(
            value: _navigating,
            alignment: Alignment.topCenter,
            child: _navigating && option != null
                ? tracking(
                    (t) => _NavBanner(
                      option: option,
                      destination: destination!,
                      t: t,
                      simulated: !live,
                    ),
                  )
                : Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Column(
                        children: [
                          Builder(
                            builder: (anchor) => IconSquare(
                              icon: 'sliders',
                              label: 'Map options',
                              onTap: () => _openMenu(anchor),
                            ),
                          ),
                          const SizedBox(height: 10),
                          IconSquare(
                            icon: 'pin',
                            label: 'Back to my position',
                            onTap: () {
                              _takeCameraControl();
                              _map.currentState?.recenter();
                            },
                          ),
                        ],
                      ),
                      const Spacer(),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          if (vehicle != null)
                            _BatteryChip(
                              pct: state.batteryPct,
                              onTap: () => showAppSheet<void>(
                                context,
                                title: 'Battery level',
                                builder: (_) => const _BatterySheet(),
                              ),
                            ),
                          const SizedBox(height: 10),
                          if (state.canParticipate)
                            Builder(
                              builder: (anchor) => Pressable(
                                onTap: () => _report(anchor),
                                label: 'Report a station\'s status',
                                child: const Glass(
                                  radius: 18,
                                  blur: 14,
                                  tint: AppColors.teal,
                                  opacity: 0.82,
                                  child: SizedBox(
                                    width: 50,
                                    height: 50,
                                    child: Center(
                                      child: AppIcon(
                                        'alert',
                                        size: 22,
                                        color: AppColors.navy,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
          ),
        ),

        // ── Bottom: range, station count, and the panel
        Positioned(
          left: 12,
          right: 12,
          bottom: pad.bottom + 8,
          child: Column(
            key: _panelKey,
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  // Hidden while navigating: the panel shows the live
                  // battery level there instead.
                  if (vehicle != null && !_navigating)
                    _RangeBubble(
                      km: ChargingRules.remainingRangeKm(
                        vehicle,
                        state.batteryPct,
                      ),
                    ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: Glass(
                        radius: 14,
                        blur: 12,
                        shadow: false,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                        child: Text(
                          state.locationNote ??
                              (EvMapView.usesMapbox
                                  ? state.locationIsLive
                                        ? 'Your location · Mapbox'
                                        : 'Mapbox'
                                  : 'Map preview · Mapbox not connected'),
                          textAlign: TextAlign.right,
                          style: const TextStyle(
                            fontSize: 11,
                            color: AppColors.inkSoft,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              if (destination == null) ...[
                Glass(
                  radius: 26,
                  tint: AppColors.ink,
                  opacity: 0.8,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 13,
                  ),
                  child: Row(
                    children: [
                      const AppIcon(
                        'charging',
                        size: 18,
                        color: AppColors.cyanDeep,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          vehicle == null
                              ? '${plural(state.stations.length, 'station')} around you'
                              : '${plural(state.stations.length, 'station')} around you · $compatibleCount fit your connector',
                          style: const TextStyle(
                            color: AppColors.white,
                            fontWeight: FontWeight.w600,
                            fontSize: 13.5,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
              ],
              Glass(
                radius: 30,
                opacity: 0.74,
                padding: const EdgeInsets.fromLTRB(14, 10, 14, 14),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Keep the destination and Clear action visible while the
                    // results below them replace the loading indicator.
                    _PanelSection(
                      key: _headerKey,
                      value: showHeader,
                      child: showHeader
                          ? _PreviewHeader(
                              origin: _origin,
                              destination: destination,
                              onChangeOrigin: _pickOrigin,
                              onClose: _clear,
                            )
                          : const SizedBox.shrink(),
                    ),
                    _PanelSection(
                      key: _bodyKey,
                      value: panel,
                      child: _navigating && option != null
                          ? tracking(
                              (t) => _NavPanel(
                                option: option,
                                vehicle: vehicle,
                                startPct: state.batteryPct,
                                t: t,
                                simulated: !live,
                                onEnd: _end,
                                destination: destination!,
                              ),
                            )
                          : destination == null
                          ? _IdlePanel(
                              recent: _recent,
                              onSearch: _search,
                              onChargeNow: _chargeNow,
                              onStations: () => showAppSheet<void>(
                                context,
                                title: 'Charging stations',
                                builder: (_) => const StationsList(),
                              ),
                              onService: _nearestService,
                              onPick: _plan,
                            )
                          : _PreviewPanel(
                              options: options,
                              selected: _selected,
                              vehicle: vehicle,
                              onSelect: (i) {
                                setState(() {
                                  _selected = i;
                                  _pendingCamera = _CameraMove.fit;
                                });
                              },
                              onStart: _start,
                            ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Future<void> _openMenu(BuildContext anchor) async {
    final hasVehicle = context.read<AppState>().me.vehicle != null;
    final picked = await showAppMenu<String>(anchor, [
      if (hasVehicle)
        AppMenuItem(
          'filter',
          _compatibleOnly ? 'Show all stations' : 'Compatible stations only',
          icon: 'charging',
        ),
      if (hasVehicle)
        const AppMenuItem('range', 'Round-trip range check', icon: 'battery'),
      if (hasVehicle)
        const AppMenuItem('trip', 'Trip check (list view)', icon: 'list'),
      const AppMenuItem('stations', 'Station list', icon: 'map'),
    ]);
    if (!mounted) return;
    switch (picked) {
      case 'filter':
        setState(() => _compatibleOnly = !_compatibleOnly);
      case 'range':
        pushScreen(context, const RangeCheckScreen());
      case 'trip':
        pushScreen(context, const TripCheckScreen());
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

class _BatteryChip extends StatelessWidget {
  const _BatteryChip({required this.pct, required this.onTap});

  final double pct;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Pressable(
      onTap: onTap,
      label: 'Battery ${pct.round()} percent. Change battery level',
      child: Glass(
        radius: 18,
        blur: 14,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            AppIcon(
              'battery',
              size: 18,
              color: pct < 20 ? AppColors.danger : AppColors.ink,
            ),
            const SizedBox(width: 6),
            Text(
              '${pct.round()}%',
              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
            ),
          ],
        ),
      ),
    );
  }
}

/// Remaining range in a round dial, where a navigation app shows speed.
class _RangeBubble extends StatelessWidget {
  const _RangeBubble({required this.km});

  final double km;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: 'About ${km.round()} kilometers of range',
      child: Glass(
        radius: 34,
        blur: 14,
        tint: AppColors.ink,
        opacity: 0.78,
        child: SizedBox(
          width: 68,
          height: 68,
          child: ExcludeSemantics(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                // Follow the battery slider without stacking old readings.
                Text(
                  '${km.round()}',
                  style: const TextStyle(
                    color: AppColors.white,
                    fontSize: 20,
                    height: 1.05,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const Text(
                  'km range',
                  style: TextStyle(color: AppColors.teal, fontSize: 9.5),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _BatterySheet extends StatelessWidget {
  const _BatterySheet();

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final me = state.me;
    final v = me.vehicle!;
    final range = ChargingRules.remainingRangeKm(v, state.batteryPct);
    final usable = ChargingRules.remainingRangeKm(
      v,
      (state.batteryPct - me.reservePct).clamp(0, 100).toDouble(),
    );
    final small = Theme.of(context).textTheme.bodySmall;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _BatterySummary(
          vehicle: v,
          percent: state.batteryPct.round(),
          rangeKm: range.round(),
          chargingUntil: state.chargingUntil,
        ),
        // The thumb follows the finger directly; values update as it moves.
        Slider(
          value: state.batteryPct,
          min: 5,
          max: 100,
          divisions: 95,
          semanticFormatterCallback: (v) => '${v.round()} percent battery',
          onChanged: state.setBattery,
        ),
        Text(
          'Enter the level shown on your vehicle. Range is estimated from the battery size and rated energy use, and does not account for traffic or temperature.',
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

class _BatterySummary extends StatelessWidget {
  const _BatterySummary({
    required this.vehicle,
    required this.percent,
    required this.rangeKm,
    required this.chargingUntil,
  });

  final Vehicle vehicle;
  final int percent;
  final int rangeKm;
  final DateTime? chargingUntil;

  @override
  Widget build(BuildContext context) {
    final readings = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(vehicle.name, style: Theme.of(context).textTheme.bodySmall),
        const SizedBox(height: 4),
        Text(
          '$percent%',
          style: const TextStyle(fontSize: 34, fontWeight: FontWeight.w700),
        ),
        Text(
          'about $rangeKm km${vehicle.hasEngine ? ' electric' : ''}',
          style: const TextStyle(fontSize: 15),
        ),
      ],
    );
    final artwork = VehicleArtwork(
      vehicle: vehicle,
      charging: chargingUntil == null
          ? null
          : (percent: percent, until: chargingUntil!),
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        // Reserve space for the range independently of the slider's value.
        final textWidth = MediaQuery.textScalerOf(context).scale(15) * 11;
        final width = math.min(200.0, constraints.maxWidth - textWidth - 8);
        if (width < 104) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(child: SizedBox(width: 160, child: artwork)),
              readings,
            ],
          );
        }
        return Row(
          children: [
            Expanded(child: readings),
            const SizedBox(width: 8),
            SizedBox(width: width, child: artwork),
          ],
        );
      },
    );
  }
}

// ─────────────────────────────── Idle panel ───────────────────────────────

class _IdlePanel extends StatelessWidget {
  const _IdlePanel({
    required this.recent,
    required this.onSearch,
    required this.onChargeNow,
    required this.onStations,
    required this.onService,
    required this.onPick,
  });

  final List<Place> recent;
  final VoidCallback onSearch;
  final VoidCallback onChargeNow;
  final VoidCallback onStations;
  final VoidCallback onService;
  final ValueChanged<Place> onPick;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Center(child: _Handle()),
        Pressable(
          onTap: onSearch,
          label: 'Search for a destination',
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
            decoration: BoxDecoration(
              color: AppColors.white.withValues(alpha: 0.85),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: AppColors.white),
            ),
            child: const Row(
              children: [
                AppIcon('search', size: 20, color: AppColors.inkSoft),
                SizedBox(width: 12),
                Text(
                  'Where to?',
                  style: TextStyle(fontSize: 16, color: AppColors.inkSoft),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              flex: 6,
              child: _Shortcut(
                icon: 'charging',
                label: 'Charge now',
                onTap: onChargeNow,
                accent: true,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              flex: 5,
              child: _Shortcut(
                icon: 'list',
                label: 'Stations',
                onTap: onStations,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              flex: 5,
              child: _Shortcut(
                icon: 'wrench',
                label: 'Service',
                onTap: onService,
              ),
            ),
          ],
        ),
        for (final p in recent.take(2))
          Pressable(
            onTap: () => onPick(p),
            child: Padding(
              padding: const EdgeInsets.only(top: 12, left: 4),
              child: Row(
                children: [
                  const AppIcon('clock', size: 16, color: AppColors.inkSoft),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      p.name,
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

class _Shortcut extends StatelessWidget {
  const _Shortcut({
    required this.icon,
    required this.label,
    required this.onTap,
    this.accent = false,
  });

  final String icon;
  final String label;
  final VoidCallback onTap;
  final bool accent;

  @override
  Widget build(BuildContext context) {
    return Pressable(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 11),
        decoration: BoxDecoration(
          color: accent
              ? AppColors.teal
              : AppColors.white.withValues(alpha: 0.8),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: accent ? AppColors.teal : AppColors.white),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            AppIcon(
              icon,
              size: 16,
              color: accent ? AppColors.navy : AppColors.cyanDeep,
            ),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontWeight: FontWeight.w600,
                  fontSize: 13.5,
                  color: accent ? AppColors.navy : AppColors.ink,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Destination picker. It searches stations, service providers and preset
/// places on the device, and with a Mapbox token also addresses and places
/// across Luzon (see [PlaceSearch]).
class _DestinationSearch extends StatefulWidget {
  const _DestinationSearch({this.offerCurrentLocation = false});

  /// Adds "Your location" at the top, for choosing a starting point.
  final bool offerCurrentLocation;

  @override
  State<_DestinationSearch> createState() => _DestinationSearchState();
}

class _DestinationSearchState extends State<_DestinationSearch> {
  final _query = TextEditingController();
  final _places = PlaceSearch();
  Timer? _debounce;
  List<PlaceHit> _hits = const [];
  bool _searching = false;

  /// The query the current [_hits] belong to, so slow replies to an older
  /// query are dropped.
  String _hitsFor = '';

  @override
  void dispose() {
    _debounce?.cancel();
    _query.dispose();
    super.dispose();
  }

  void _onChanged(String value) {
    _debounce?.cancel();
    final q = value.trim();
    // A lookup is pending during the debounce too. Avoid flashing an empty
    // result before the network request has even started.
    setState(() {
      _searching = PlaceSearch.isAvailable && q.length >= 3;
      if (!_searching) {
        _hits = const [];
      }
    });
    if (!_searching) return;
    // Search only after typing pauses: one request per search, not per key.
    _debounce = Timer(const Duration(milliseconds: 450), () async {
      final near = context.read<AppState>().location;
      final hits = await _places.search(q, near: near);
      if (!mounted || _query.text.trim() != q) return;
      setState(() {
        _hits = hits;
        _hitsFor = q;
        _searching = false;
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    final state = context.read<AppState>();
    final here = state.location;
    final q = _query.text.trim().toLowerCase();
    final all = <(String icon, String kind, Place place)>[
      if (widget.offerCurrentLocation)
        ('route', 'Your location', state.location),
      for (final p in SeedData.places) ('pin', 'Place', p),
      for (final s in state.stations)
        (
          'charging',
          'Charging station · ${s.city}',
          Place(s.name, s.lat, s.lng),
        ),
      for (final p in state.directory)
        (
          'wrench',
          '${p.category.label} · ${p.city}',
          Place(p.name, p.lat, p.lng),
        ),
    ];
    final results = all
        .where(
          (r) =>
              q.isEmpty ||
              r.$3.name.toLowerCase().contains(q) ||
              r.$2.toLowerCase().contains(q),
        )
        .toList();
    final hits = _hitsFor == _query.text.trim() ? _hits : const <PlaceHit>[];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextField(
          controller: _query,
          autofocus: true,
          onChanged: _onChanged,
          decoration: const InputDecoration(
            hintText: 'Place, address, station or service provider',
            prefixIcon: Padding(
              padding: EdgeInsets.all(13),
              child: AppIcon('search', size: 18, color: AppColors.inkSoft),
            ),
          ),
        ),
        const SizedBox(height: 12),
        if (results.isEmpty && hits.isEmpty)
          AppValueTransition(
            value: _searching,
            duration: AppMotion.fast,
            child: _searching
                ? const Padding(
                    padding: EdgeInsets.all(20),
                    child: Center(
                      child: AppLoadingIndicator(label: 'Searching places'),
                    ),
                  )
                : EmptyState(
                    icon: 'search',
                    title: 'Nothing matches',
                    message: PlaceSearch.isAvailable
                        ? 'Try a street, landmark or city in Luzon.'
                        : 'Only stations, providers and sample places are searchable until Mapbox is connected.',
                  ),
          ),
        for (final r in [
          ...results.take(hits.isEmpty ? 30 : 8),
          for (final h in hits)
            ('pin', h.detail.isEmpty ? 'Place' : h.detail, h.place),
        ])
          Pressable(
            onTap: () => Navigator.of(context).pop(r.$3),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 9),
              child: Row(
                children: [
                  Container(
                    width: 38,
                    height: 38,
                    alignment: Alignment.center,
                    decoration: const BoxDecoration(
                      color: AppColors.cyanSoft,
                      shape: BoxShape.circle,
                    ),
                    child: AppIcon(r.$1, size: 17, color: AppColors.cyanDeep),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          r.$3.name,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        Text(
                          '${r.$2} · about ${km(Geo.roadKm(here.lat, here.lng, r.$3.lat, r.$3.lng))}',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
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
    required this.destination,
    required this.onClose,
  });

  final Place? origin;
  final VoidCallback onChangeOrigin;
  final Place destination;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Start and destination joined by a short line, like a route.
            const Padding(
              padding: EdgeInsets.only(top: 5),
              child: Column(
                children: [
                  _EndDot(filled: false),
                  SizedBox(
                    height: 20,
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
                  Pressable(
                    onTap: onChangeOrigin,
                    label: 'Change starting point',
                    child: Row(
                      children: [
                        Flexible(
                          child: Text(
                            origin?.name ?? 'Your location',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 14,
                              color: AppColors.inkSoft,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        const AppIcon(
                          'edit',
                          size: 13,
                          color: AppColors.tealDeep,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 9),
                  Text(
                    destination.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: text.titleMedium,
                  ),
                ],
              ),
            ),
            Pressable(
              onTap: onClose,
              label: 'Clear route',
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
          ],
        ),
        const SizedBox(height: 12),
      ],
    );
  }
}

class _PreviewPanel extends StatelessWidget {
  const _PreviewPanel({
    required this.options,
    required this.selected,
    required this.vehicle,
    required this.onSelect,
    required this.onStart,
  });

  final List<RouteOption>? options;
  final int selected;
  final Vehicle? vehicle;
  final ValueChanged<int> onSelect;
  final VoidCallback onStart;

  @override
  Widget build(BuildContext context) {
    final list = options;
    final option = list != null && selected < list.length
        ? list[selected]
        : null;
    // A plug-in hybrid can finish on its engine, so it may still start.
    final canStart =
        option != null && (option.feasible || (vehicle?.hasEngine ?? true));
    final firstFeasible = list?.indexWhere((o) => o.feasible) ?? -1;
    final text = Theme.of(context).textTheme;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (list == null)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 22),
            child: Center(child: AppLoadingIndicator(label: 'Finding routes')),
          )
        else ...[
          // The panel fades in as one unit with the Start button.
          for (final (i, o) in list.indexed)
            _OptionTile(
              option: o,
              selected: i == selected,
              recommended: i == firstFeasible,
              onTap: () => onSelect(i),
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
          AppButton(
            label: 'Start',
            icon: 'route',
            expand: true,
            onTap: canStart ? onStart : null,
          ),
        ],
      ],
    );
  }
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

class _OptionTile extends StatelessWidget {
  const _OptionTile({
    required this.option,
    required this.selected,
    required this.recommended,
    required this.onTap,
  });

  final RouteOption option;
  final bool selected;
  final bool recommended;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final o = option;
    final arrival = o.batteryOnArrival;
    final small = Theme.of(context).textTheme.bodySmall;
    return Pressable(
      onTap: onTap,
      child: Semantics(
        selected: selected,
        child: AnimatedContainer(
          duration: AppMotion.of(context, AppMotion.fast),
          curve: AppMotion.move,
          margin: const EdgeInsets.only(bottom: 8),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
          decoration: BoxDecoration(
            color: AppColors.white.withValues(alpha: selected ? 0.95 : 0.6),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: selected ? AppColors.teal : AppColors.white,
              width: selected ? 1.6 : 1,
            ),
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            o.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                        ),
                        if (recommended) ...[
                          const SizedBox(width: 6),
                          const Tag('Recommended', tone: Tone.teal),
                        ],
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      [
                        minutes(o.minutes),
                        km(o.km),
                        if (o.stops.isNotEmpty)
                          'charging ${minutes(o.chargeMinutes)}',
                        if (o.detourKm >= 1) '+${km(o.detourKm)} detour',
                      ].join(' · '),
                      style: small,
                    ),
                    // With several stops the label only gives the count, so
                    // name them here with the level on reaching each.
                    if (o.stops.length > 1 || selected)
                      for (final s in o.stops)
                        Padding(
                          padding: const EdgeInsets.only(top: 3),
                          child: Row(
                            children: [
                              const AppIcon(
                                'charging',
                                size: 12,
                                color: AppColors.tealDeep,
                              ),
                              const SizedBox(width: 5),
                              Flexible(
                                child: Text(
                                  '${s.station.name} · arrive ${s.arriveBattery.round()}%, charge to ${s.chargeToPct.round()}%',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: small?.copyWith(fontSize: 11.5),
                                ),
                              ),
                            ],
                          ),
                        ),
                    if (o.note != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 3),
                        child: Text(
                          o.note!,
                          style: TextStyle(
                            fontSize: 12,
                            color: o.feasible
                                ? AppColors.inkSoft
                                : AppColors.danger,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              if (arrival != null) ...[
                const SizedBox(width: 10),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      // Rounded down, so a level just under the reserve
                      // never reads as the reserve itself.
                      '${arrival.floor()}%',
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                        color: o.feasible ? AppColors.ink : AppColors.danger,
                      ),
                    ),
                    const Text(
                      'on arrival',
                      style: TextStyle(
                        fontSize: 10.5,
                        color: AppColors.inkSoft,
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

// ─────────────────────────────── Navigation ───────────────────────────────

/// Top banner in the navigation view. Real turn-by-turn steps come from the
/// routing service; until then it names the next point on the route.
class _NavBanner extends StatelessWidget {
  const _NavBanner({
    required this.option,
    required this.destination,
    required this.t,
    required this.simulated,
  });

  final RouteOption option;
  final Place destination;
  final double t;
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
    final direction = switch (step.modifier) {
      'left' => Icons.turn_left_rounded,
      'right' => Icons.turn_right_rounded,
      'slight left' => Icons.turn_slight_left_rounded,
      'slight right' => Icons.turn_slight_right_rounded,
      'sharp left' => Icons.turn_sharp_left_rounded,
      'sharp right' => Icons.turn_sharp_right_rounded,
      'straight' => Icons.straight_rounded,
      'uturn' => Icons.u_turn_left_rounded,
      _ => null,
    };
    if (direction == null) return const AppIcon('map');
    return Icon(direction, size: 22, color: AppColors.ink);
  }

  @override
  Widget build(BuildContext context) {
    final next = option.nextAt(t);
    final distance = navigationDistance(next.km);
    final stop = next.stop;
    final arrived = t >= 0.995;
    // The road route's next maneuver, when there is one.
    final step = option.nextStepAt(t);
    return Glass(
      radius: 24,
      tint: AppColors.ink,
      opacity: 0.82,
      padding: const EdgeInsets.all(14),
      child: Row(
        children: [
          Container(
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
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  arrived
                      ? 'You have arrived'
                      : step != null
                      ? '${navigationDistance(step.km)} · ${step.step.text}'
                      : stop != null
                      ? 'Charging stop in $distance'
                      : '$distance to go',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: AppColors.white,
                    fontSize: step != null && !arrived ? 16 : 18,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                Text(
                  step != null && !arrived
                      ? stop != null
                            ? 'Charging stop in $distance · ${stop.station.name}'
                            : '$distance to ${destination.name}'
                      : stop?.station.name ?? destination.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: AppColors.white.withValues(alpha: 0.85),
                    fontSize: 13,
                  ),
                ),
              ],
            ),
          ),
          if (simulated) ...[
            const SizedBox(width: 8),
            const Tag('Simulated', tone: Tone.warning),
          ],
        ],
      ),
    );
  }
}

class _NavPanel extends StatelessWidget {
  const _NavPanel({
    required this.option,
    required this.vehicle,
    required this.startPct,
    required this.t,
    required this.simulated,
    required this.onEnd,
    required this.destination,
  });

  final RouteOption option;
  final Vehicle? vehicle;
  final double startPct;
  final double t;
  final bool simulated;
  final VoidCallback onEnd;
  final Place destination;

  @override
  Widget build(BuildContext context) {
    final o = option;
    final battery = o.batteryAt(t, startPct);
    final remainingMin = o.minutes * (1 - t);
    final eta = DateTime.now().add(Duration(minutes: remainingMin.round()));
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Center(child: _Handle()),
        Row(
          children: [
            _NavFact(value: fmtTime(eta), label: 'arrival'),
            _NavFact(
              value: navigationDistance(o.km * (1 - t)),
              label: 'remaining',
            ),
            if (battery != null)
              _NavFact(
                value: '${battery.round()}%',
                label: 'battery',
                warn: battery < 15,
              ),
          ],
        ),
        const SizedBox(height: 12),
        ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: LinearProgressIndicator(
            value: t,
            minHeight: 6,
            backgroundColor: AppColors.white.withValues(alpha: 0.7),
            color: AppColors.teal,
          ),
        ),
        if (simulated) ...[
          const SizedBox(height: 8),
          Text(
            option.estimated
                ? 'Simulated drive on an estimated route. Turn-by-turn directions return when road routing is available.'
                : 'Simulated drive: your live location is not available or you started from another place.',
            style: Theme.of(context).textTheme.bodySmall
                ?.copyWith(fontSize: 11.5),
          ),
        ],
        const SizedBox(height: 10),
        AppButton(
          label: 'End route',
          kind: AppButtonKind.danger,
          expand: true,
          onTap: onEnd,
        ),
      ],
    );
  }
}

class _NavFact extends StatelessWidget {
  const _NavFact({required this.value, required this.label, this.warn = false});

  final String value;
  final String label;
  final bool warn;

  @override
  Widget build(BuildContext context) {
    return Expanded(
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
