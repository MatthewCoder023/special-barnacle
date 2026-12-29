import 'dart:async';

import 'package:evyahe/core/location/device_location.dart';
import 'package:evyahe/core/theme/app_motion.dart';
import 'package:evyahe/core/utils/format.dart';
import 'package:evyahe/core/widgets/basics.dart';
import 'package:evyahe/core/widgets/vehicle_artwork.dart';
import 'package:evyahe/data/battery_readings.dart';
import 'package:evyahe/data/models.dart';
import 'package:evyahe/data/seed_data.dart';
import 'package:evyahe/domain/charging_rules.dart';
import 'package:evyahe/domain/mapbox_routes.dart';
import 'package:evyahe/domain/route_planner.dart';
import 'package:evyahe/features/charging/station_detail_screen.dart';
import 'package:evyahe/features/charging/tools_screens.dart';
import 'package:evyahe/features/route/ev_map.dart';
import 'package:evyahe/features/route/live_driver_marker.dart';
import 'package:evyahe/features/route/route_screen.dart';
import 'package:evyahe/features/route/stations_list.dart';
import 'package:evyahe/state/app_state.dart';
import 'package:evyahe/state/carplay_navigation.dart';
import 'package:evyahe/state/navigation_session.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

const _origin = Place('Start point', 14.55, 121);
const _destination = Place('Destination', 14.55, 121.05);

RouteOption _option(
  String label, {
  bool estimated = true,
  double driveMinutes = 15,
  List<Place> points = const [_origin, _destination],
  bool feasible = true,
  List<RouteStep> steps = const [],
  List<ChargingStop> stops = const [],
}) => RouteOption(
  label: label,
  points: points,
  km: 5,
  driveMinutes: driveMinutes,
  feasible: feasible,
  estimated: estimated,
  steps: steps,
  stops: stops,
  batteryOnArrival: feasible ? 50 : 0,
);

class _Planner implements RouteService {
  final requests = <Completer<List<RouteOption>>>[];
  final origins = <Place>[];
  final destinations = <Place>[];
  final settings = <(Vehicle?, double, double)>[];
  final batteryLevels = <double>[];
  final stationIds = <List<String>>[];

  @override
  bool get isEstimate => true;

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
  }) {
    final request = Completer<List<RouteOption>>();
    requests.add(request);
    origins.add(origin);
    destinations.add(destination);
    settings.add((vehicle, reservePct, chargeToPct));
    batteryLevels.add(batteryPct);
    stationIds.add([for (final s in stations) s.id]);
    return request.future;
  }
}

class _LocationModes extends DeviceLocation {
  final settings = <LocationAccess>[];
  bool settingsAvailable = true;

  @override
  Future<bool> openSettings(LocationAccess access) async {
    settings.add(access);
    return settingsAvailable;
  }

  final modes = <bool>[];
  final positions = StreamController<Place>.broadcast();
  int prompts = 0;

  @override
  Future<LocationAccess> request() async {
    prompts++;
    return LocationAccess.granted;
  }

  @override
  Stream<Place> watch({bool guidance = false}) {
    modes.add(guidance);
    return positions.stream;
  }
}

class _State extends AppState {
  _State() {
    signIn(demoAccounts.first);
    location = _origin;
  }

  @override
  final _Planner routeService = _Planner();

  DateTime? testTime;
  @override
  DateTime get now => testTime ?? super.now;

  @override
  Future<void> useDeviceLocation() async {}

  void loseSignal() {
    locationIsLive = false;
    notifyListeners();
  }

  void position(double lng) => fix(Place('GPS', 14.55, lng));

  void fix(Place value) {
    locationIsLive = true;
    location = value;
    notifyListeners();
  }
}

class _OfflineRoadState extends AppState {
  int attempts = 0;

  @override
  bool get isRemote => true;

  @override
  Future<void> useDeviceLocation() async {}

  @override
  RouteService get routeService => MapboxRouteService((_, _) async {
    attempts++;
    throw TimeoutException('offline');
  });
}

Widget _app(
  AppState state, {
  Widget screen = const RouteScreen(),
  bool reduced = false,
  bool visible = true,
}) => ChangeNotifierProvider<AppState>.value(
  value: state,
  child: MaterialApp(
    theme: ThemeData(
      snackBarTheme: const SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
      ),
    ),
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(disableAnimations: reduced),
      child: child!,
    ),
    home: Scaffold(
      body: TickerMode(enabled: visible, child: screen),
    ),
  ),
);

Future<_State> _setup(WidgetTester tester) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(600, 1100);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final state = _State();
  addTearDown(state.dispose);
  return state;
}

EvMapView _map(WidgetTester tester) => tester.widget(find.byType(EvMapView));

Finder _cue(String name) => find.byWidgetPredicate(
  (widget) => widget is AppIcon && widget.name == name && widget.size == 22,
);

Future<void> _preview(
  WidgetTester tester,
  _State state, {
  bool reduced = false,
  bool live = false,
  List<RouteStep> steps = const [],
}) async {
  if (live) state.position(_origin.lng);
  state.requestRoute(_destination);
  await tester.pumpWidget(_app(state, reduced: reduced));
  state.routeService.requests.single.complete([
    _option('Direct', estimated: !live, steps: steps),
  ]);
  await tester.pumpAndSettle();
}

void main() {
  Future<void> tapSimulation(WidgetTester tester, {bool settle = false}) async {
    expect(find.text('Simulate drive'), findsNothing);
    await tester.tap(find.bySemanticsLabel('Map options'));
    await tester.pumpAndSettle();
    final simulate = find.text('Simulate drive');
    await tester.ensureVisible(simulate);
    await tester.pumpAndSettle();
    await tester.tap(simulate);
    if (settle) await tester.pumpAndSettle();
  }

  Future<void> tapAndSettle(WidgetTester tester, Finder target) async {
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  const mobile = TargetPlatformVariant({
    TargetPlatform.android,
    TargetPlatform.iOS,
  });

  // Match the space occupied by the floating tab bar in the app shell.
  Widget routeWithInsets(_State state, {bool reduced = true}) => _app(
    state,
    reduced: reduced,
    screen: Builder(
      builder: (context) {
        final media = MediaQuery.of(context);
        return MediaQuery(
          data: media.copyWith(
            padding: media.orientation == Orientation.landscape
                ? const EdgeInsets.fromLTRB(36, 0, 36, 84)
                : const EdgeInsets.fromLTRB(0, 32, 0, 84),
          ),
          child: const RouteScreen(),
        );
      },
    ),
  );

  group('adaptive navigation', () {
    testWidgets(
      'a late recenter cannot replace a planner fit on return or rotation',
      (tester) async {
        final state = await _setup(tester);
        tester.view.physicalSize = const Size(390, 844);
        await tester.pumpWidget(routeWithInsets(state, reduced: false));
        await tester.pumpAndSettle();
        await tapAndSettle(
          tester,
          find.bySemanticsLabel('Back to my position'),
        );
        await tapAndSettle(tester, find.text('Plan trip'));
        state.position(_origin.lng);
        const destination = Place('Northern destination', 16.41, 120.59);
        state.navigation.open(destination);
        state.routeService.requests.single.complete([
          _option('North', points: const [_origin, destination]),
        ]);
        await tester.pumpAndSettle();
        await tapAndSettle(tester, find.text('View on map'));

        void expectVisible() {
          final map = find.byType(EvMapView);
          final visible = _map(tester).visibleMap(tester.getSize(map));
          for (final name in ['Your position', destination.name]) {
            final marker = find.descendant(
              of: map,
              matching: find.bySemanticsLabel(name),
            );
            expect(
              visible.contains(tester.getCenter(marker)),
              isTrue,
              reason: name,
            );
          }
        }

        expectVisible();
        tester.view.physicalSize = const Size(844, 390);
        await tester.pumpAndSettle();
        expectVisible();
        tester.view.physicalSize = const Size(390, 844);
        await tester.pumpAndSettle();
        expectVisible();
        expect(state.routeService.requests, hasLength(1));
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: mobile,
    );

    testWidgets(
      'retry, clear and progress have accessible controls and labels',
      (tester) async {
        final state = await _setup(tester);
        state.locationAccess = LocationAccess.off;
        await _preview(tester, state, reduced: true);
        final retry = find.bySemanticsLabel(RegExp('Retry location'));
        expect(tester.getSize(retry).height, greaterThanOrEqualTo(44));
        expect(tester.getSemantics(retry).label, contains(state.locationNote!));
        final clear = find.bySemanticsLabel('Clear route');
        expect(tester.getSize(clear).shortestSide, greaterThanOrEqualTo(44));
        for (final label in ['Change starting point', 'Change destination']) {
          final edit = find.bySemanticsLabel(RegExp(label)).hitTestable();
          expect(tester.getSize(edit).height, greaterThanOrEqualTo(44));
        }
        await tapSimulation(tester, settle: true);
        expect(
          find.bySemanticsLabel('Simulated trip progress'),
          findsOneWidget,
        );
        expect(
          find.bySemanticsLabel(RegExp('Estimated battery [0-9]+%')),
          findsOneWidget,
        );
        expect(
          find.bySemanticsLabel(RegExp('Remaining distance 5.0 km')),
          findsOneWidget,
        );
        await tapAndSettle(tester, find.text('End route'));
        await tapAndSettle(tester, clear);
        expect(state.navigation.phase, TripPhase.idle);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: mobile,
    );

    testWidgets(
      'landscape map picking works with cutouts, a keyboard and enlarged text',
      (tester) async {
        final state = await _setup(tester);
        tester.view.physicalSize = const Size(568, 320);
        tester.platformDispatcher.textScaleFactorTestValue = 1.6;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await tester.pumpWidget(routeWithInsets(state));
        await tester.pumpAndSettle();
        await tapAndSettle(tester, find.text('Where to?'));
        tester.view.viewInsets = const FakeViewPadding(bottom: 184);
        addTearDown(tester.view.resetViewInsets);
        await tester.pumpAndSettle();
        expect(find.byType(TextField).hitTestable(), findsOneWidget);
        tester.view.resetViewInsets();
        await tester.pumpAndSettle();
        await tapAndSettle(tester, find.text('Choose on map'));
        final rect = _map(tester)
            .visibleMap(tester.getSize(find.byType(EvMapView)));
        expect(rect.height, greaterThanOrEqualTo(48));
        expect(rect.left, greaterThanOrEqualTo(36));
        expect(rect.right, lessThan(320));
        await tester.tapAt(rect.center + const Offset(48, 0));
        await tester.pumpAndSettle();
        expect(find.textContaining('Map pin'), findsOneWidget);
        await tester.ensureVisible(find.text('Set destination'));
        await tapAndSettle(tester, find.text('Set destination'));
        expect(state.routeService.requests, hasLength(1));
        state.routeService.requests.single.complete([]);
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('Retry'));
        await tapAndSettle(tester, find.text('Retry'));
        expect(state.routeService.requests, hasLength(2));
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: mobile,
    );

    testWidgets(
      'switching to reduced motion during a landscape fit respects the next drag',
      (tester) async {
        final state = await _setup(tester);
        tester.view.physicalSize = const Size(760, 360);
        state.position(_origin.lng);
        state.requestRoute(_destination);
        await tester.pumpWidget(routeWithInsets(state, reduced: false));
        await tester.pump();
        state.routeService.requests.single.complete([
          _option('Road', estimated: false),
        ]);
        await tester.pump();
        await tester.pump();
        await tester.pump(AppMotion.slow ~/ 2);
        await tester.pumpWidget(routeWithInsets(state));
        await tester.pump();
        expect(find.semantics.byLabel('Finding routes'), findsNothing);
        final driver = find.bySemanticsLabel('Your position');
        final rect = _map(tester)
            .visibleMap(tester.getSize(find.byType(EvMapView)));
        final settled = tester.getCenter(driver);
        expect(rect.contains(settled), isTrue);
        await tester.pump(AppMotion.slow);
        expect(tester.getCenter(driver), settled);
        await tester.dragFrom(rect.center, const Offset(60, 0));
        await tester.pump();
        final panned = tester.getCenter(driver);
        expect(panned.dx, greaterThan(settled.dx));
        await tester.pumpWidget(routeWithInsets(state, reduced: false));
        await tester.pumpAndSettle();
        expect(tester.getCenter(driver), panned);
        expect(state.routeService.requests, hasLength(1));
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: mobile,
    );

    testWidgets(
      'rotation preserves the map, the selected road and reachable actions',
      (tester) async {
        final state = await _setup(tester);
        state.position(_origin.lng);
        state.requestRoute(_destination);
        tester.view.physicalSize = const Size(360, 740);
        await tester.pumpWidget(routeWithInsets(state, reduced: false));
        state.routeService.requests.single.complete([
          _option('First road', estimated: false),
          _option('Second road', estimated: false, driveMinutes: 20),
        ]);
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('Second road'));
        await tester.pumpAndSettle();
        await tapAndSettle(tester, find.text('Second road'));
        final map = tester.state<EvMapViewState>(find.byType(EvMapView));
        tester.view.physicalSize = const Size(740, 360);
        await tester.pumpAndSettle();
        expect(tester.state<EvMapViewState>(find.byType(EvMapView)), same(map));
        expect(_map(tester).selectedRoute, 1);
        expect(
          find.bySemanticsLabel('Map options').hitTestable(),
          findsOneWidget,
        );
        expect(find.text('Second road').hitTestable(), findsOneWidget);
        expect(find.text('Start Navigation').hitTestable(), findsOneWidget);
        final driver = find.bySemanticsLabel('Your position');
        expect(tester.getCenter(driver).dy, inInclusiveRange(54, 245));
        await tapAndSettle(tester, find.text('Start Navigation'));
        expect(state.navigation.phase, TripPhase.live);
        expect(tester.getCenter(driver).dx, lessThan(370));
        expect(find.text('End route').hitTestable(), findsOneWidget);
        tester.view.physicalSize = const Size(360, 740);
        await tester.pumpAndSettle();
        expect(tester.getCenter(driver).dx, closeTo(180, 1));
        expect(state.routeService.requests, hasLength(1));
        await tapAndSettle(tester, find.text('End route'));
        expect(_map(tester).selectedRoute, 1);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: mobile,
    );

    testWidgets(
      'large charging cues and the simulation label fit the visible banner after rotation',
      (tester) async {
        final state = await _setup(tester);
        tester.view.physicalSize = const Size(844, 390);
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        state.requestRoute(_destination);
        await tester.pumpWidget(routeWithInsets(state));
        final station = state.stations.first;
        state.routeService.requests.single.complete([
          _option(
            'Via charger',
            stops: [
              ChargingStop(
                station: station,
                kmFromPrevious: 1.2,
                arriveBattery: 30,
                chargeToPct: 80,
                chargeMinutes: 20,
              ),
            ],
          ),
        ]);
        await tester.pumpAndSettle();
        await tapSimulation(tester, settle: true);
        for (final size in [
          const Size(844, 390),
          const Size(320, 568),
          const Size(568, 320),
        ]) {
          tester.view.physicalSize = size;
          await tester.pumpAndSettle();
          final cue = find.text('1.2 km\nto charger');
          final viewport = find
              .ancestor(of: cue, matching: find.byType(SingleChildScrollView))
              .first;
          final bounds = tester.getRect(viewport);
          for (final text in [
            cue,
            find.text('Simulated'),
            find.text(station.name),
          ]) {
            final rect = tester.getRect(text);
            expect(rect.top, greaterThanOrEqualTo(bounds.top));
            expect(rect.bottom, lessThanOrEqualTo(bounds.bottom));
          }
          expect(
            tester
                .renderObject<RenderParagraph>(
                  find.descendant(of: cue, matching: find.byType(RichText)),
                )
                .didExceedMaxLines,
            isFalse,
            reason: '$size',
          );
          expect(
            find.bySemanticsLabel('Charging stop in 1.2 km'),
            findsOneWidget,
          );
          expect(find.text('End route').hitTestable(), findsOneWidget);
        }
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: mobile,
    );

    testWidgets('large live maneuver and its detail fit above the map', (
      tester,
    ) async {
      final state = await _setup(tester);
      tester.view.physicalSize = const Size(844, 390);
      tester.platformDispatcher.textScaleFactorTestValue = 2.5;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      state.position(_origin.lng);
      state.requestRoute(_destination);
      await tester.pumpWidget(routeWithInsets(state));
      state.routeService.requests.single.complete([
        _option(
          'Direct',
          estimated: false,
          steps: const [
            RouteStep(text: 'Right', atKm: 0.04, modifier: 'right'),
            RouteStep(
              text: 'Turn left onto President Sergio Osmeña Highway',
              atKm: 0.6,
              modifier: 'left',
            ),
          ],
        ),
      ]);
      await tester.pumpAndSettle();
      await tapAndSettle(tester, find.text('Start Navigation'));
      final cue = find.text('40 m · Right');
      expect(
        tester
            .renderObject<RenderParagraph>(
              find.descendant(of: cue, matching: find.byType(RichText)),
            )
            .didExceedMaxLines,
        isFalse,
      );
      expect(find.byIcon(Icons.turn_right_rounded), findsOneWidget);
      final detail = find.text('5.0 km to Destination');
      expect(
        tester.getBottomLeft(detail).dy,
        lessThanOrEqualTo(_map(tester).insets.top),
      );
      state.position(121.001);
      await tester.pumpAndSettle();
      final longTurn = find.text(
        '500 m · Turn left onto President Sergio Osmeña Highway',
      );
      expect(find.byIcon(Icons.turn_left_rounded), findsOneWidget);
      expect(tester.getTopLeft(longTurn).dy, greaterThanOrEqualTo(10));
      expect(
        tester.getBottomLeft(longTurn).dy,
        lessThanOrEqualTo(_map(tester).insets.top),
      );
      expect(
        tester.getSemantics(longTurn).label,
        contains('President Sergio Osmeña Highway'),
      );
      expect(find.text('End route').hitTestable(), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    }, variant: mobile);

    testWidgets(
      'short portrait with large text keeps map controls and simulation accessible',
      (tester) async {
        final state = await _setup(tester);
        tester.view.physicalSize = const Size(320, 568);
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        state.locationAccess = LocationAccess.denied;
        await tester.pumpWidget(routeWithInsets(state));
        await tester.pumpAndSettle();
        expect(
          find.bySemanticsLabel('Map options').hitTestable(),
          findsOneWidget,
        );
        expect(find.text('Where to?').hitTestable(), findsOneWidget);
        expect(find.text('Plan trip').hitTestable(), findsOneWidget);
        state.requestRoute(_destination);
        await tester.pump();
        state.routeService.requests.single.complete([
          _option('Direct'),
          _option('Alternative road', driveMinutes: 18),
        ]);
        await tester.pumpAndSettle();
        expect(
          find.bySemanticsLabel('Back to my position').hitTestable(),
          findsOneWidget,
        );
        expect(
          find.bySemanticsLabel('Trip details').hitTestable(),
          findsOneWidget,
        );
        expect(find.text('Enable Location').hitTestable(), findsOneWidget);
        expect(
          tester.getCenter(find.bySemanticsLabel('Your position')).dy,
          greaterThan(140),
        );
        await tapSimulation(tester, settle: true);
        expect(find.text('Simulated'), findsOneWidget);
        expect(_map(tester).progress, 0);
        expect(find.text('End route').hitTestable(), findsOneWidget);
        await tapAndSettle(tester, find.text('End route'));
        expect(state.navigation.phase, TripPhase.preview);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: mobile,
    );
  });

  testWidgets(
    'late GPS replaces the fallback plan and stale replies are ignored',
    (tester) async {
      final state = await _setup(tester);
      state.requestRoute(_destination);
      await tester.pumpWidget(_app(state, reduced: true));
      final service = state.routeService;
      state.position(121.01);
      await tester.pump();
      expect(service.origins.last.lng, 121.01);
      expect(service.requests, hasLength(2));
      service.requests.last.complete([_option('From GPS', estimated: false)]);
      service.requests.first.complete([_option('From fallback')]);
      await tester.pumpAndSettle();
      expect(find.text('From fallback'), findsNothing);
      expect(find.text('From GPS'), findsOneWidget);
      expect(find.text('Start Navigation'), findsOneWidget);
      state.position(121.0102);
      await tester.pump();
      expect(find.text('Start Navigation'), findsOneWidget);
      state.position(121.02);
      await tester.pump();
      expect(service.requests, hasLength(2));
      expect(find.text('Start Navigation'), findsNothing);
      await tester.tap(find.text('Refresh route'));
      await tester.pump();
      expect(service.origins.last.lng, 121.02);
      expect(state.navigation.navigating, isFalse);
      service.requests.last.complete([_option('Updated', estimated: false)]);
      await tester.pumpAndSettle();
      expect(find.text('Start Navigation'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'off-route fixes pause the current step and rejoining resumes without a request',
    (tester) async {
      final state = await _setup(tester);
      await _preview(
        tester,
        state,
        live: true,
        reduced: true,
        steps: const [
          RouteStep(
            text: 'Keep left',
            type: 'fork',
            modifier: 'slight left',
            atKm: 3,
          ),
        ],
      );
      await tapAndSettle(tester, find.text('Start Navigation'));
      state.position(121.01);
      await tester.pump();
      expect(find.byIcon(Icons.fork_left_rounded), findsOneWidget);
      final before = _map(tester).progress;
      state.fix(const Place('Away', 14.57, 121.05));
      await tester.pump();
      expect(state.navigation.offRoute, isTrue);
      expect(_map(tester).progress, before);
      expect(_map(tester).driverLocation!.lat, 14.57);
      expect(find.textContaining('Return to the route'), findsOneWidget);
      expect(find.text('You have arrived'), findsNothing);
      expect(find.textContaining('Keep left'), findsNothing);
      state.position(121.02);
      await tester.pump();
      expect(find.text('1.0 km · Keep left'), findsOneWidget);
      expect(state.navigation.phase, TripPhase.live);
      expect(state.routeService.requests, hasLength(1));
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: mobile,
  );

  const away = Place('Away', 14.552, 121.01);
  void leaveRoute(_State state) {
    state.fix(const Place('Away', 14.551, 121.01));
    state.fix(const Place('Away', 14.5515, 121.01));
    state.fix(away);
  }

  RouteOption replacement({
    Place start = away,
    List<ChargingStop> stops = const [],
  }) => _option(
    'New road',
    estimated: false,
    points: [start, _destination],
    stops: stops,
    steps: const [
      RouteStep(text: 'Turn right', atKm: 0.5, type: 'turn', modifier: 'right'),
    ],
  );

  Future<_State> driving(
    WidgetTester tester, {
    List<ChargingStop> stops = const [],
  }) async {
    final state = await _setup(tester);
    state.position(121);
    state.navigation.open(_destination);
    state.routeService.requests.first.complete([
      _option('Original', estimated: false, stops: stops),
    ]);
    await tester.pump();
    state.navigation.start(simulate: false);
    state.position(121.01);
    return state;
  }

  group('live trip consumption', () {
    testWidgets(
      'higher readings never credit an unconfirmed charge during guidance',
      (tester) async {
        final state = await driving(tester);
        final session = state.navigation;
        final original = session.plan;
        final estimate = session.liveBattery;
        final time = state.now;
        expect(
          state.acceptVehicleUpdate(
            VehicleBatteryUpdate(
              key: batteryKey(state.me)!,
              observedAt: time,
              validUntil: time.add(const Duration(minutes: 1)),
              percent: 67,
              charging: ChargingState.disconnected,
            ),
          ),
          isTrue,
        );
        await tester.pump(const Duration(seconds: 1));
        expect(state.batteryPct, 67);
        expect(session.liveBattery, estimate);
        expect(session.plan, same(original));
        expect(session.phase, TripPhase.live);
        expect(state.routeService.requests, hasLength(1));
        state.signOut();
      },
    );

    test('tiny remaining distances do not read as zero energy', () {
      expect(drivingEnergy(0), '0.0 kWh');
      expect(drivingEnergy(0.004), 'under 0.1 kWh');
      expect(drivingEnergy(0.1), '0.1 kWh');
    });

    testWidgets('only a confirmed detour carries over after rejoining', (
      tester,
    ) async {
      final state = await driving(tester);
      final session = state.navigation;
      final service = state.routeService;
      final before = session.liveBattery!;
      // A later profile edit must stay separate from the active drive.
      state.setBattery(78);
      final saved = state.batteryPct;
      final updated = state.batteryUpdatedAt;
      expect(updated, isNotNull);
      state.fix(away);
      state.position(121.01);
      expect(session.liveBattery, before);
      expect(service.requests, hasLength(1));

      leaveRoute(state);
      final outward = Geo.haversineKm(14.55, 121.01, away.lat, away.lng);
      expect(session.liveBattery, service.batteryLevels.last);
      expect(session.guidance.extraKm, closeTo(outward, 1e-8));
      state.position(121.01);
      service.requests.last.complete([replacement()]);
      await tester.pump();
      expect(session.option!.label, 'Original');
      expect(session.guidance.extraKm, closeTo(2 * outward, 1e-8));
      expect(
        session.liveBattery,
        closeTo(
          ChargingRules.pctAfter(state.me.vehicle!, before, 2 * outward),
          1e-8,
        ),
      );
      state.position(121.02);
      expect(session.guidance.extraKm, closeTo(2 * outward, 1e-8));
      expect(state.batteryPct, saved);
      expect(state.batteryUpdatedAt, updated);
      session.end();
      // Ending the drive refreshes the preview from the newer manual reading.
      expect(session.phase, TripPhase.loading);
      await tester.pump(const Duration(milliseconds: 351));
      expect(service.batteryLevels.last, saved);
      service.requests.last.complete([replacement(start: state.location)]);
      await tester.pump();
      expect(session.phase, TripPhase.preview);
      expect(session.guidance.extraKm, 0);
      expect(session.liveBattery, saved);
    });

    testWidgets(
      'forward progress counts only once on rejoining farther ahead',
      (tester) async {
        final state = await driving(tester);
        final session = state.navigation;
        final before = session.guidance.traveledKm;
        leaveRoute(state);
        final driven =
            session.guidance.extraKm +
            Geo.haversineKm(away.lat, away.lng, 14.55, 121.012);
        state.position(121.012);
        final after = session.guidance;
        expect(after.traveledKm, greaterThan(before));
        expect(
          after.extraKm + after.traveledKm - before,
          closeTo(driven, 1e-8),
        );
        session.end();
      },
    );

    testWidgets('GPS loss freezes confirmed travel until recovery', (
      tester,
    ) async {
      final state = await driving(tester);
      final session = state.navigation;
      leaveRoute(state);
      final estimate = session.liveBattery;
      state.loseSignal();
      state.loseSignal();
      expect(session.liveBattery, estimate);
      state.position(121.01);
      expect(session.liveBattery, estimate);
      session.end();
    });

    testWidgets(
      'the reserve warning follows the next leg and pauses with GPS',
      (tester) async {
        final state = await _setup(tester);
        state.setChargingPrefs(reservePct: 10);
        state.position(121);
        final car = state.me.vehicle!;
        final session = state.navigation;
        session.open(_destination);
        state.routeService.requests.single.complete([
          RouteOption(
            label: 'At reserve',
            points: const [_origin, _destination],
            km: ChargingRules.usableRangeKm(car, state.batteryPct, 10),
            driveMinutes: 180,
            estimated: false,
            feasible: true,
            vehicle: car,
            batteryOnArrival: 10,
          ),
        ]);
        await tester.pump();
        session.start(simulate: false);
        state.position(121.01);
        await tester.pumpWidget(routeWithInsets(state));
        await tester.pumpAndSettle();
        final fact = find.bySemanticsLabel(RegExp('Estimated battery [0-9]+%'));
        expect(
          tester.getSemantics(fact).hint,
          isNot(contains('Below reserve')),
        );
        leaveRoute(state);
        state.position(121.01);
        await tester.pumpAndSettle();
        expect(session.liveBattery, greaterThan(15));
        expect(session.journeyCheck, RerouteStatus.finding);
        expect(state.routeService.batteryLevels.last, session.liveBattery);
        expect(state.routeService.origins.last, state.location);
        expect(tester.getSemantics(fact).hint, contains('Below reserve'));
        state.loseSignal();
        await tester.pumpAndSettle();
        expect(session.journeyCheck, RerouteStatus.idle);
        expect(tester.getSemantics(fact).hint, isEmpty);
        session.end();
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: mobile,
    );

    testWidgets('a replacement route already includes the detour', (
      tester,
    ) async {
      final state = await driving(tester);
      final session = state.navigation;
      leaveRoute(state);
      final start = session.liveBattery;
      state.routeService.requests.last.complete([replacement()]);
      await tester.pump();
      expect(session.option!.label, 'New road');
      expect(session.guidance.extraKm, 0);
      expect(session.liveBattery, start);
      session.end();
    });
  });

  group('EV-aware journey recalculation', () {
    bool observe(_State state, double percent, {Duration age = Duration.zero}) {
      state.testTime = state.now.add(const Duration(seconds: 1));
      return state.acceptVehicleUpdate(
        VehicleBatteryUpdate(
          key: batteryKey(state.me)!,
          observedAt: state.now.subtract(age),
          validUntil: state.now.add(const Duration(minutes: 1)),
          percent: percent,
        ),
      );
    }

    RouteOption road(_State state, {double? stopKm, int station = 0}) {
      final service = state.routeService;
      final car = service.settings.last.$1!;
      final start = service.batteryLevels.last;
      final km = service.requests.length == 1 ? 100.0 : 80.0;
      final stops = [
        if (stopKm != null)
          ChargingStop.planned(
            car,
            state.stations[station],
            stopKm,
            ChargingRules.pctAfter(car, start, stopKm),
            80,
          ),
      ];
      return RouteOption(
        label: 'Road ${service.requests.length}',
        points: [service.origins.last, _destination],
        km: km,
        driveMinutes: km,
        estimated: false,
        feasible: true,
        vehicle: car,
        stops: stops,
        batteryOnArrival: ChargingRules.pctAfter(
          car,
          stops.isEmpty ? start : 80,
          km - (stopKm ?? 0),
        ),
      );
    }

    Future<_State> drive(
      WidgetTester tester, {
      double? stopKm,
      bool simulate = false,
      bool hybrid = false,
    }) async {
      final state = await _setup(tester);
      state.testTime = state.now;
      if (hybrid) {
        state.setVehicle(state.vehicleCatalog.firstWhere((v) => v.hasEngine));
      }
      state.position(121);
      state.navigation.open(_destination);
      state.routeService.requests.single.complete([
        road(state, stopKm: stopKm),
      ]);
      await tester.pump();
      state.navigation.start(simulate: simulate);
      state.position(121.01);
      return state;
    }

    testWidgets(
      'lower readings carry forward once and only extend the first dwell',
      (tester) async {
        final state = await drive(tester, stopKm: 50);
        final trip = state.navigation;
        final before = trip.guidance;
        expect(observe(state, 40), isTrue);
        expect(trip.liveBattery, closeTo(40, 1e-7));
        expect(
          trip.guidance.remainingMinutes,
          greaterThan(before.remainingMinutes),
        );
        expect(
          trip.guidance.remainingDriveMinutes,
          before.remainingDriveMinutes,
        );
        expect(trip.guidance.extraKm, 0);
        expect(trip.guidance.energy!.nextArrivalPct, greaterThan(10));
        // The full remaining 80 km would breach reserve. Only 30 km precede the stop.
        expect(state.routeService.requests, hasLength(1));
        state.position(121.015);
        final after = ChargingRules.pctAfter(state.me.vehicle!, 40, 10);
        expect(trip.liveBattery, closeTo(after, 1e-7));
        expect(observe(state, 90), isTrue);
        expect(trip.liveBattery, closeTo(after, 1e-7));
        state.position(121.025);
        expect(trip.atChargingStop, isTrue);
        final arrival = trip.liveBattery;
        observe(state, 80);
        expect(trip.liveBattery, arrival);
        expect(state.routeService.requests, hasLength(1));
        trip.end();
      },
    );

    testWidgets(
      'reserve breach replans once from GPS and keeps the original drive settings',
      (tester) async {
        final state = await drive(tester);
        final trip = state.navigation;
        final original = trip.option;
        final service = state.routeService;
        state.setChargingPrefs(reservePct: 18, chargeToPct: 95);
        expect(observe(state, 25), isTrue);
        expect(trip.journeyCheck, RerouteStatus.finding);
        expect(trip.phase, TripPhase.live);
        expect(trip.option, same(original));
        expect(service.batteryLevels.last, closeTo(25, 1e-7));
        expect(service.settings.last, service.settings.first);
        expect(service.origins.last, state.location);
        expect(service.destinations.last, _destination);
        state.position(121.011);
        final charge = trip.liveBattery!;
        expect(charge, lessThan(25));
        expect(service.requests, hasLength(2));
        final updated = road(state, stopKm: 30);
        service.requests.last.complete([updated]);
        await tester.pump();
        expect(trip.option, same(updated));
        expect(trip.progress, greaterThan(0));
        expect(trip.liveBattery, closeTo(charge, 1e-7));
        expect(trip.chargingStop, updated.stops.single);
        expect(trip.guidance.batteryDeficitPct, 0);
        expect(trip.guidance.energy!.nextArrivalPct, greaterThan(10));
        expect(trip.journeyCheck, RerouteStatus.idle);
        expect(state.batteryPct, 25);
        trip.end();
      },
    );

    testWidgets(
      'newer shortfalls supersede a pending result without parallel requests',
      (tester) async {
        final state = await drive(tester);
        final trip = state.navigation;
        final service = state.routeService;
        observe(state, 25);
        final obsolete = road(state, stopKm: 45);
        observe(state, 21);
        observe(state, 18);
        expect(service.requests, hasLength(2));
        service.requests.last.complete([obsolete]);
        await tester.pump();
        expect(trip.option!.label, 'Road 1');
        expect(service.requests, hasLength(3));
        expect(service.batteryLevels.last, closeTo(18, 1e-7));
        final valid = road(state, stopKm: 15);
        service.requests.last.complete([valid]);
        await tester.pump();
        expect(trip.option, valid);
        expect(trip.liveBattery, closeTo(18, 1e-7));
        trip.end();
      },
    );

    testWidgets(
      'outages wait for movement, cancel on recovery and reject down stops',
      (tester) async {
        final state = await drive(tester, stopKm: 50);
        final service = state.routeService;
        final trip = state.navigation;
        final station = state.stations.first;
        state.reportStatus(station, working: false);
        expect(trip.chargerUnavailable, isTrue);
        expect(service.requests, hasLength(1));
        state.position(121.011);
        expect(trip.journeyCheck, RerouteStatus.finding);
        final stale = road(state);
        state.testTime = state.now.add(const Duration(seconds: 1));
        state.reportStatus(station, working: true);
        service.requests.last.complete([stale]);
        await tester.pump();
        expect(trip.journeyCheck, RerouteStatus.idle);
        expect(trip.option!.label, 'Road 1');
        state.testTime = state.now.add(const Duration(seconds: 1));
        state.reportStatus(station, working: false);
        state.position(121.012);
        final alternative = road(state, stopKm: 20, station: 1);
        service.requests.last.complete([road(state, stopKm: 20), alternative]);
        await tester.pump();
        expect(trip.option, same(alternative));
        expect(trip.chargerUnavailable, isFalse);
        trip.end();
      },
    );

    testWidgets(
      'an explicit skip supersedes a pending check and stays excluded',
      (tester) async {
        final state = await drive(tester, stopKm: 50);
        final trip = state.navigation;
        final service = state.routeService;
        final stop = trip.chargingStop!;
        state.reportStatus(stop.station, working: false);
        state.position(121.011);
        final automatic = service.requests.last;
        final previous = road(state);
        expect(trip.journeyCheck, RerouteStatus.finding);
        expect(trip.continueTrip(stop), isTrue);
        expect(service.stationIds.last, isNot(contains(stop.station.id)));
        automatic.complete([previous]);
        await tester.pump();
        expect(trip.updatingTrip, isTrue);
        expect(trip.journeyCheck, RerouteStatus.idle);
        expect(trip.phase, TripPhase.paused);
        service.requests.last.complete([road(state)]);
        await tester.pump();
        expect(trip.phase, TripPhase.live);
        observe(state, 20);
        expect(trip.journeyCheck, RerouteStatus.finding);
        expect(service.stationIds.last, isNot(contains(stop.station.id)));
        final valid = road(state, stopKm: 15, station: 1);
        service.requests.last.complete([road(state, stopKm: 10), valid]);
        await tester.pump();
        expect(trip.option, valid);
        trip.end();
      },
    );

    testWidgets(
      'a suspended drive ignores expired data and a stopped drive ignores late replies',
      (tester) async {
        final state = await drive(tester);
        final trip = state.navigation;
        final service = state.routeService;
        final before = trip.liveBattery;
        trip.setGuidanceEnabled(false);
        observe(state, 20);
        state.testTime = state.now.add(const Duration(minutes: 2));
        trip.setGuidanceEnabled(true);
        state.position(121.01);
        expect(trip.liveBattery, before);
        expect(service.requests, hasLength(1));
        observe(state, 19);
        expect(trip.journeyCheck, RerouteStatus.finding);
        final pending = service.requests.last;
        final stale = road(state, stopKm: 10);
        trip.end();
        pending.complete([stale]);
        await tester.pump();
        expect(trip.navigating, isFalse);
        expect(trip.option, isNot(stale));
        expect(trip.journeyCheck, RerouteStatus.idle);
        trip.clear();
      },
    );

    testWidgets(
      'no viable road keeps guidance and offers retry from the latest fix',
      (tester) async {
        final state = await drive(tester);
        final trip = state.navigation;
        final service = state.routeService;
        await tester.pumpWidget(routeWithInsets(state));
        observe(state, 25);
        await tester.pumpAndSettle();
        expect(find.text('Checking remaining range'), findsOneWidget);
        service.requests.last.complete([
          _option('Fallback', points: [state.location, _destination]),
          _option(
            'Too far',
            points: [state.location, _destination],
            estimated: false,
            feasible: false,
          ),
        ]);
        await tester.pumpAndSettle();
        expect(trip.phase, TripPhase.live);
        expect(trip.journeyCheck, RerouteStatus.unavailable);
        expect(
          find.text('Below reserve · No alternative found'),
          findsOneWidget,
        );
        state.position(121.011);
        state.position(121.012);
        expect(service.requests, hasLength(2));
        tester.view.physicalSize = const Size(320, 568);
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await tester.pumpAndSettle();
        expect(find.text('End route').hitTestable(), findsOneWidget);
        expect(find.text('Below reserve').hitTestable(), findsOneWidget);
        expect(find.text('Retry').hitTestable(), findsOneWidget);
        expect(
          find.bySemanticsLabel('Below reserve · No alternative found'),
          findsOneWidget,
        );
        await tester.tap(find.text('Retry'));
        await tester.pump();
        expect(service.requests, hasLength(3));
        expect(service.origins.last, state.location);
        expect(service.batteryLevels.last, trip.liveBattery);
        service.requests.last.complete([road(state, stopKm: 20)]);
        await tester.pumpAndSettle();
        expect(trip.option!.label, 'Road 3');
        expect(find.text('Retry'), findsNothing);
        await tester.pumpWidget(const SizedBox.shrink());
        trip.end();
      },
      variant: mobile,
    );

    testWidgets(
      'GPS loss, off-route travel, timeout and sign-out discard obsolete checks',
      (tester) async {
        final state = await drive(tester);
        final trip = state.navigation;
        final service = state.routeService;
        observe(state, 25);
        final gps = service.requests.last;
        state.loseSignal();
        gps.complete([road(state, stopKm: 15)]);
        await tester.pump();
        expect(trip.phase, TripPhase.paused);
        expect(trip.journeyCheck, RerouteStatus.idle);
        state.position(121.01);
        final stale = service.requests.last;
        leaveRoute(state);
        expect(trip.reroute, RerouteStatus.finding);
        expect(trip.journeyCheck, RerouteStatus.idle);
        stale.complete([road(state, stopKm: 15)]);
        await tester.pump();
        expect(trip.option!.label, 'Road 1');
        state.position(121.01);
        final timedOut = service.requests.last;
        await tester.pump(const Duration(seconds: 21));
        expect(trip.journeyCheck, RerouteStatus.unavailable);
        timedOut.complete([road(state, stopKm: 15)]);
        await tester.pump();
        expect(trip.option!.label, 'Road 1');
        trip.retryJourneyCheck();
        state.signOut();
        service.requests.last.complete([road(state, stopKm: 15)]);
        await tester.pump();
        expect(trip.phase, TripPhase.idle);
        expect(trip.option, isNull);
      },
    );

    testWidgets(
      'simulation, pre-drive data, profile edits and other vehicles cannot redirect a drive',
      (tester) async {
        final state = await drive(tester);
        final trip = state.navigation;
        final charge = trip.liveBattery;
        expect(observe(state, 5, age: const Duration(seconds: 10)), isTrue);
        state.setBattery(4);
        state.setVehicle(state.vehicleCatalog[1]);
        expect(observe(state, 3), isTrue);
        expect(trip.liveBattery, charge);
        expect(state.routeService.requests, hasLength(1));
        state.signIn(state.demoAccounts[1]);
        expect(trip.phase, TripPhase.idle);

        final simulation = await drive(tester, simulate: true);
        observe(simulation, 3);
        expect(simulation.navigation.phase, TripPhase.simulation);
        expect(simulation.routeService.requests, hasLength(1));
        simulation.navigation.end();

        final hybrid = await drive(tester, hybrid: true);
        observe(hybrid, 3);
        expect(hybrid.navigation.liveBattery, closeTo(3, 1e-7));
        expect(hybrid.routeService.requests, hasLength(1));
        hybrid.navigation.end();
      },
    );
  });

  group('live charging stops', () {
    final stations = SeedData(DateTime.now()).stations;
    ChargingStop stopAt(double km, {int index = 0}) => ChargingStop(
      station: stations[index],
      kmFromPrevious: km,
      arriveBattery: 25,
      chargeToPct: 80,
      chargeMinutes: 20,
    );

    testWidgets(
      'large text keeps charging and end controls reachable through GPS loss and rotation',
      (tester) async {
        final state = await driving(tester, stops: [stopAt(1)]);
        tester.view.physicalSize = const Size(320, 568);
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await tester.pumpWidget(routeWithInsets(state));
        await tester.pumpAndSettle();
        final driver = find.bySemanticsLabel('Your position');
        expect(find.text('End route').hitTestable(), findsOneWidget);
        expect(find.text('Continue trip').hitTestable(), findsOneWidget);
        final initialView = _map(tester)
            .visibleMap(tester.getSize(find.byType(EvMapView)));
        expect(tester.getCenter(driver), initialView.center);
        await tester.dragFrom(initialView.center, const Offset(60, 0));
        await tester.pumpAndSettle();
        expect(find.bySemanticsLabel('Resume following'), findsOneWidget);
        state.loseSignal();
        await tester.pumpAndSettle();
        expect(find.textContaining('Guidance paused'), findsOneWidget);
        tester.view.physicalSize = const Size(568, 320);
        await tester.pumpAndSettle();
        state.position(121.01);
        await tester.pumpAndSettle();
        await tapAndSettle(tester, find.bySemanticsLabel('Resume following'));
        final rect = _map(tester)
            .visibleMap(tester.getSize(find.byType(EvMapView)));
        expect(rect.right, lessThan(320));
        expect(tester.getCenter(driver), rect.center);
        await tapAndSettle(tester, find.text('Continue trip'));
        await tapAndSettle(tester, find.bySemanticsLabel('Close'));
        await tapAndSettle(tester, find.text('End route'));
        expect(state.navigation.phase, TripPhase.preview);
        expect(state.routeService.requests, hasLength(1));
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: mobile,
    );

    testWidgets(
      'arrival opens the station queue and confirms only the entered charge',
      (tester) async {
        final stop = stopAt(1);
        final state = await driving(tester, stops: [stop]);
        final session = state.navigation;
        final service = state.routeService;
        final oldCharge = state.batteryPct;
        final station = state.stations.first;
        tester.view.physicalSize = const Size(360, 740);
        await tester.pumpWidget(_app(state, reduced: true));
        await tester.pumpAndSettle();
        expect(session.atChargingStop, isTrue);
        expect(find.text('25%'), findsOneWidget);
        await tapAndSettle(tester, find.text('Continue trip'));
        expect(find.text('Confirm 25% and continue'), findsOneWidget);
        expect(
          tester.widget<VehicleArtwork>(find.byType(VehicleArtwork)).charging,
          isNull,
        );
        await tapAndSettle(tester, find.text('Station details and queue'));
        expect(find.byType(StationDetailScreen), findsOneWidget);
        expect(find.text('Route here'), findsNothing);
        await tester.scrollUntilVisible(
          find.text('I am charging'),
          280,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.ensureVisible(find.text('I am charging'));
        await tester.pumpAndSettle();
        await tapAndSettle(tester, find.text('I am charging'));
        await tapAndSettle(tester, find.text('Back to trip'));
        expect(state.myCheckIn(station)?.charging, isTrue);
        expect(
          tester
              .widget<VehicleArtwork>(find.byType(VehicleArtwork))
              .charging
              ?.percent,
          25,
        );
        tester.widget<Slider>(find.byType(Slider)).onChanged!(66);
        await tester.pumpAndSettle();
        expect(state.batteryPct, oldCharge);
        await tapAndSettle(tester, find.bySemanticsLabel('Close'));
        expect(state.batteryPct, oldCharge);
        expect(state.batteryUpdatedAt, isNull);
        expect(service.requests, hasLength(1));
        await tapAndSettle(tester, find.text('Continue trip'));
        tester.widget<Slider>(find.byType(Slider)).onChanged!(71);
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('Confirm 71% and continue'));
        await tester.pumpAndSettle();
        await tapAndSettle(tester, find.text('Confirm 71% and continue'));
        expect(find.text('Updating trip…'), findsOneWidget);
        expect(state.batteryPct, 71);
        expect(state.batteryUpdatedAt, isNotNull);
        expect(state.myCheckIn(station)?.charging, isTrue);
        expect(service.requests, hasLength(2));
        expect(service.batteryLevels.last, 71);
        expect(service.origins.last, same(state.location));
        expect(service.destinations.last, same(_destination));
        expect(service.settings.last, service.settings.first);
        expect(service.stationIds.last, isNot(contains(station.id)));
        expect(session.continueTrip(stop, batteryPct: 99), isFalse);
        service.requests.last.complete([replacement(start: state.location)]);
        await tester.pumpAndSettle();
        expect(session.phase, TripPhase.live);
        expect(session.plan!.destination, same(_destination));
        expect(session.plan!.batteryPct, 71);
        expect(find.text('500 m · Turn right'), findsOneWidget);
        expect(find.text('Continue trip'), findsNothing);
        state.fix(_destination);
        await tester.pumpAndSettle();
        expect(find.text('You have arrived'), findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: mobile,
    );

    testWidgets(
      'charge confirmation stays with the vehicle that started the trip',
      (tester) async {
        final stop = stopAt(1);
        final state = await driving(tester, stops: [stop]);
        final original = state.me.vehicle!;
        state.setVehicle(SeedData.vehicles[3]);
        state.setBattery(40);
        final entered = state.batteryUpdatedAt;
        final station = state.stations.first;
        state.checkIn(station, charging: true);
        await tester.pumpWidget(
          _app(
            state,
            screen: StationDetailScreen(stationId: station.id, fromTrip: true),
            reduced: true,
          ),
        );
        await tester.pumpAndSettle();
        final art = tester.widget<VehicleArtwork>(find.byType(VehicleArtwork));
        expect(art.vehicle, original);
        expect(art.charging?.percent, 25);
        await tester.pumpWidget(const SizedBox.shrink());
        expect(state.navigation.continueTrip(stop, batteryPct: 75), isTrue);
        expect(state.batteryPct, 40);
        expect(state.batteryUpdatedAt, entered);
        expect(state.routeService.batteryLevels.last, 75);
        state.setVehicle(original);
        expect(state.batteryPct, 75);
        expect(state.batteryUpdatedAt, isNotNull);
        state.routeService.requests.last.complete([
          replacement(start: state.location),
        ]);
        await tester.pump();
        expect(state.navigation.phase, TripPhase.live);
      },
    );

    testWidgets(
      'review a new outage, cancel skipping, then replace the charger',
      (tester) async {
        final stop = stopAt(3);
        final state = await driving(tester, stops: [stop]);
        final session = state.navigation;
        final service = state.routeService;
        final before = session.liveBattery;
        final start = state.batteryPct;
        expect(session.continueTrip(stop, batteryPct: 75), isFalse);
        tester.view.physicalSize = const Size(320, 640);
        await tester.pumpWidget(_app(state, reduced: true));
        await tester.pumpAndSettle();
        expect(find.text('Stop details'), findsOneWidget);
        state.reportStatus(state.stations.first, working: false);
        await tester.pumpAndSettle();
        expect(find.text('Charger unavailable · Review stop'), findsOneWidget);
        await tapAndSettle(tester, find.text('Review stop'));
        expect(find.byType(Slider), findsNothing);
        await tapAndSettle(tester, find.text('Find another route'));
        await tapAndSettle(tester, find.text('Cancel'));
        expect(service.requests, hasLength(1));
        await tapAndSettle(tester, find.text('Find another route'));
        await tapAndSettle(tester, find.text('Skip stop'));
        expect(service.requests, hasLength(2));
        expect(service.batteryLevels.last, before);
        expect(state.batteryPct, start);
        expect(service.stationIds.last, isNot(contains(stop.station.id)));
        final other = stopAt(2, index: 1);
        service.requests.last.complete([
          replacement(start: state.location, stops: [stop]),
          replacement(start: state.location, stops: [other]),
        ]);
        await tester.pumpAndSettle();
        expect(session.chargingStop, same(other));
        expect(session.phase, TripPhase.live);
        expect(session.continueTrip(stop), isFalse);
        expect(find.text('Stop details'), findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: mobile,
    );

    testWidgets('a failed skip can restore a working stop, not an outage', (
      tester,
    ) async {
      final first = stopAt(3);
      final state = await driving(tester, stops: [first]);
      final session = state.navigation;
      final original = session.option;
      final service = state.routeService;
      expect(session.continueTrip(first), isTrue);
      expect(session.keepStop(first), isFalse);
      service.requests.last.complete([]);
      await tester.pump();
      expect(session.canKeepStop, isTrue);
      expect(session.keepStop(first), isTrue);
      expect(session.phase, TripPhase.live);
      expect(session.option, same(original));
      expect(session.reroute, RerouteStatus.idle);
      expect(session.continueTrip(first), isTrue);
      state.reportStatus(state.stations.first, working: false);
      service.requests.last.complete([]);
      await tester.pump();
      expect(session.keepStop(first), isFalse);
      expect(session.phase, TripPhase.paused);
    });

    testWidgets('a replacement reported down while routing is discarded', (
      tester,
    ) async {
      final first = stopAt(1), alternate = stopAt(2, index: 1);
      final state = await driving(tester, stops: [first]);
      final session = state.navigation;
      expect(session.continueTrip(first), isTrue);
      state.reportStatus(state.stations[1], working: false);
      state.routeService.requests.last.complete([
        replacement(start: state.location, stops: [alternate]),
      ]);
      await tester.pump();
      expect(session.phase, TripPhase.paused);
      expect(session.reroute, RerouteStatus.unavailable);
      expect(session.option!.stops.single, same(first));
    });

    testWidgets(
      'a charging bay off the road needs a recent approach on the same leg',
      (tester) async {
        final stop = stopAt(2.44);
        final state = await driving(tester, stops: [stop]);
        final session = state.navigation;
        state.fix(stop.place);
        expect(session.atChargingStop, isFalse);
        expect(session.offRoute, isTrue);
        state.position(121.0238);
        state.fix(stop.place);
        expect(session.atChargingStop, isTrue);
        expect(session.offRoute, isFalse);
        expect(session.liveBattery, 25);
        expect(state.routeService.requests, hasLength(1));
      },
    );

    testWidgets(
      'an estimated simulation never offers battery confirmation or replans',
      (tester) async {
        final first = stopAt(1);
        final state = await _setup(tester);
        state.requestRoute(_destination);
        await tester.pumpWidget(_app(state));
        state.routeService.requests.single.complete([
          _option('Simulated trip', stops: [first]),
        ]);
        await tester.pumpAndSettle();
        await tapSimulation(tester);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 5200));
        expect(find.text('Continue trip'), findsNothing);
        expect(state.navigation.continueTrip(first, batteryPct: 90), isFalse);
        await tester.pump(const Duration(seconds: 2));
        expect(state.routeService.requests, hasLength(1));
        expect(state.batteryPct, 62);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'passing a waypoint never adds energy and requests only one range check',
      (tester) async {
        final first = stopAt(1);
        final state = await driving(tester, stops: [first]);
        final session = state.navigation;
        final service = state.routeService;
        final before = state.batteryPct;
        state.position(121.0102);
        expect(service.requests, hasLength(1));
        expect(session.liveBattery, 25);
        state.position(121.011);
        expect(session.updatingTrip, isTrue);
        expect(service.batteryLevels.last, inExclusiveRange(24, 25));
        expect(service.stationIds.last, isNot(contains(first.station.id)));
        final origin = state.location;
        state.position(121.012);
        state.position(121.013);
        expect(service.requests, hasLength(2));
        expect(session.liveBattery, lessThan(25));
        service.requests.last.complete([replacement(start: origin)]);
        await tester.pump();
        expect(session.phase, TripPhase.live);
        expect(session.updatingTrip, isFalse);
        expect(session.progress, greaterThan(0));
        expect(session.plan!.batteryPct, lessThan(25));
        expect(state.batteryPct, before);
      },
    );

    testWidgets(
      'insufficient charge keeps the stop actionable, including after offline retry',
      (tester) async {
        final first = stopAt(1);
        final state = await driving(tester, stops: [first]);
        final session = state.navigation;
        final service = state.routeService;
        final original = session.option;
        for (final invalid in [-1.0, 101.0, double.nan, double.infinity]) {
          expect(session.continueTrip(first, batteryPct: invalid), isFalse);
        }
        expect(session.continueTrip(first, batteryPct: 8), isTrue);
        service.requests.last.complete([
          _option('Too far', estimated: false, feasible: false),
        ]);
        await tester.pump();
        expect(session.phase, TripPhase.paused);
        expect(session.option, same(original));
        expect(session.rangeShortfall, isTrue);
        expect(session.liveBattery, 8);
        expect(session.continueTrip(first, batteryPct: 67), isTrue);
        service.requests.last.complete([_option('Offline estimate')]);
        await tester.pump();
        expect(session.reroute, RerouteStatus.unavailable);
        expect(session.option, same(original));
        expect(session.rangeShortfall, isFalse);
        session.retryReroute();
        expect(service.batteryLevels.last, 67);
        service.requests.last.complete([replacement(start: state.location)]);
        await tester.pump();
        expect(session.phase, TripPhase.live);
        expect(session.updatingTrip, isFalse);
      },
    );

    testWidgets(
      'completed stops stay excluded through multiple legs and a new trip resets them',
      (tester) async {
        final first = stopAt(1), second = stopAt(2, index: 1);
        final state = await driving(tester, stops: [first, second]);
        final session = state.navigation;
        final service = state.routeService;
        session.continueTrip(first, batteryPct: 60);
        final updated = replacement(start: state.location, stops: [second]);
        service.requests.last.complete([
          replacement(start: state.location),
          updated,
        ]);
        await tester.pump();
        expect(session.option, same(updated));
        state.position(121.026);
        expect(session.atChargingStop, isTrue);
        session.continueTrip(second, batteryPct: 55);
        expect(service.stationIds.last, isNot(contains(first.station.id)));
        expect(service.stationIds.last, isNot(contains(second.station.id)));
        final late = service.requests.last;
        session.clear();
        session.open(_destination);
        expect(
          service.stationIds.last,
          containsAll([first.station.id, second.station.id]),
        );
        late.complete([replacement(start: state.location)]);
        service.requests.last.complete([_option('Fresh')]);
        await tester.pump();
        expect(session.option!.label, 'Fresh');
        expect(session.phase, TripPhase.preview);
      },
    );

    testWidgets(
      'GPS loss and timeout invalidate late updates, then retry from the latest position',
      (tester) async {
        final stop = stopAt(1);
        final state = await driving(tester, stops: [stop]);
        final service = state.routeService;
        final session = state.navigation;
        session.continueTrip(stop, batteryPct: 61);
        final late = service.requests.last;
        state.loseSignal();
        late.complete([replacement(start: state.location)]);
        await tester.pump();
        session.retryReroute();
        expect(service.requests, hasLength(2));
        expect(session.phase, TripPhase.paused);
        state.position(121.011);
        session.retryReroute();
        expect(service.batteryLevels.last, lessThan(61));
        expect(service.origins.last, same(state.location));
        final expired = service.requests.last;
        await tester.pump(const Duration(seconds: 21));
        expect(session.reroute, RerouteStatus.unavailable);
        session.retryReroute();
        expired.complete([replacement(start: state.location)]);
        await tester.pump();
        expect(session.reroute, RerouteStatus.finding);
        session.end();
        service.requests.last.complete([replacement(start: state.location)]);
        await tester.pump(const Duration(seconds: 1));
        expect(session.navigating, isFalse);
        expect(session.updatingTrip, isFalse);
      },
    );
  });

  const channel = MethodChannel('ph.evyahe/navigation_voice');

  List<String> captureSpeech(
    WidgetTester tester, {
    Future<bool> Function()? answer,
  }) {
    final events = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      if (call.method == 'stop') {
        events.add('<stop>');
        return null;
      }
      expectSync(call.method, 'speak');
      events.add(call.arguments as String);
      return answer == null ? true : await answer();
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );
    return events;
  }

  group('CarPlay navigation', () {
    const car = MethodChannel('ph.evyahe/carplay_navigation');
    const ios = TargetPlatformVariant({TargetPlatform.iOS});
    List<Map<Object?, Object?>> listen(WidgetTester tester, _State state) {
      final updates = <Map<Object?, Object?>>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(car, (call) async {
        if (call.method == 'update') {
          updates.add(call.arguments as Map<Object?, Object?>);
        }
        return null;
      });
      final link = CarPlayNavigation(state)..attach();
      addTearDown(() {
        link.dispose();
        messenger.setMockMethodCallHandler(car, null);
      });
      return updates;
    }

    Future<bool> action(WidgetTester tester, String method, Object? arg) async {
      final result = await tester.binding.defaultBinaryMessenger
          .handlePlatformMessage(
            car.name,
            car.codec.encodeMethodCall(MethodCall(method, arg)),
            null,
          );
      return car.codec.decodeEnvelope(result!) as bool;
    }

    testWidgets(
      'keeps previews, estimates, simulated progress and account data off the display',
      (tester) async {
        final state = await _setup(tester);
        final updates = listen(tester, state);
        state.navigation.open(_destination);
        state.routeService.requests.single.complete([_option('Estimate')]);
        await tester.pump();
        expect(updates, isEmpty);
        await action(tester, 'connected', true);
        expect(updates.single, {'phase': 'idle'});
        state.navigation.start(simulate: true);
        expect(updates.last, {'phase': 'idle'});
        expect(await action(tester, 'end', 1), isFalse);
        expect(state.navigation.phase, TripPhase.simulation);
        state.position(121.01);
        expect(updates.last, {
          'phase': 'idle',
          'position': [14.55, 121.01],
        });
        state.signOut();
        expect(updates.last, {'phase': 'idle'});
      },
      variant: ios,
    );

    testWidgets(
      'CarPlay and the phone share the road marker while routing keeps the GPS sample',
      (tester) async {
        captureSpeech(tester);
        final state = await _setup(tester);
        final updates = listen(tester, state);
        await _preview(
          tester,
          state,
          live: true,
          reduced: true,
          steps: const [RouteStep(text: 'Turn left', atKm: 0.2, type: 'turn')],
        );
        await tapAndSettle(tester, find.text('Start Navigation'));
        expect(await action(tester, 'connected', true), isTrue);
        final close = DriverFix(
          14.55005,
          121.001,
          DateTime.utc(2026),
          course: 90,
          speed: 12,
        );
        state.fix(close);
        await tester.pumpAndSettle();
        expect(state.navigation.lastFix, same(close));
        expect(state.location, same(close));
        expect(_map(tester).driverLocation!.lat, 14.55);
        expect(updates.last['position'], [14.55, 121.001]);
        expect(updates.last['instruction'], 'Turn left');
        expect(updates.last['cueMeters'], closeTo(100, 0.01));
        expect(find.text('100 m · Turn left'), findsOneWidget);
        final away = DriverFix(
          14.5508,
          121.001,
          DateTime.utc(2026, 1, 1, 0, 0, 3),
        );
        state.fix(away);
        await tester.pumpAndSettle();
        expect(_map(tester).driverLocation, same(away));
        expect(updates.last['position'], [away.lat, away.lng]);
        expect(updates.last['phase'], 'paused');
        expect(updates.last.containsKey('instruction'), isFalse);
        await tapAndSettle(tester, find.text('End route'));
        expect(state.navigation.driverPosition, isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: ios,
    );

    testWidgets(
      'hands off live guidance, pauses on GPS loss and rejects stale controls',
      (tester) async {
        captureSpeech(tester);
        final state = await _setup(tester);
        final updates = listen(tester, state);
        state.position(121);
        state.navigation.open(_destination);
        state.routeService.requests.single.complete([
          _option(
            'Road',
            estimated: false,
            steps: const [
              RouteStep(
                text: 'Turn left',
                atKm: 2,
                type: 'turn',
                modifier: 'left',
              ),
            ],
          ),
        ]);
        await tester.pump();
        state.navigation.start(simulate: false);
        expect(updates, isEmpty);
        await action(tester, 'connected', true);
        final first = updates.single;
        final id = first['revision'];
        expect(first['phase'], 'live');
        expect(first['destination'], _destination.name);
        expect(first['path'], [
          [14.55, 121.0],
          [14.55, 121.05],
        ]);
        expect(first['instruction'], 'Turn left');
        expect(first['modifier'], 'left');
        expect(first['cueMeters'], 2000);
        expect(first['cueSeconds'], closeTo(360, 0.01));
        expect(first['seconds'], 900);
        state.position(121.01);
        expect(updates.last.containsKey('path'), isFalse);
        expect(updates.last['cueMeters'], closeTo(1000, 0.01));
        expect(updates.last['meters'], closeTo(4000, 0.01));
        expect(updates.last['seconds'], closeTo(720, 0.01));
        expect(await action(tester, 'voice', id), isTrue);
        expect(state.navigationVoice.muted, isTrue);
        expect(updates.last['muted'], isTrue);
        state.loseSignal();
        expect(updates.last['phase'], 'paused');
        expect(updates.last.containsKey('instruction'), isFalse);
        expect(updates.last.containsKey('seconds'), isFalse);
        state.position(121.012);
        expect(updates.last['phase'], 'live');
        await action(tester, 'connected', false);
        final count = updates.length;
        state.position(121.013);
        expect(updates, hasLength(count));
        expect(state.navigation.phase, TripPhase.live);
        await action(tester, 'connected', true);
        expect(updates.last['path'], first['path']);
        expect(await action(tester, 'end', id), isFalse);
        expect(state.navigation.phase, TripPhase.live);
        expect(await action(tester, 'end', updates.last['revision']), isTrue);
        expect(state.navigation.phase, TripPhase.preview);
        expect(updates.last['phase'], 'idle');
        expect(state.routeService.requests, hasLength(1));
      },
      variant: ios,
    );

    testWidgets(
      'replaces stale road geometry on reroute and clears it at arrival',
      (tester) async {
        captureSpeech(tester);
        final state = await driving(tester);
        final updates = listen(tester, state);
        await action(tester, 'connected', true);
        final old = updates.last['revision'];
        leaveRoute(state);
        expect(updates.last['phase'], 'paused');
        expect(updates.last['pause'], 'Rerouting');
        state.routeService.requests.last.complete([replacement()]);
        await tester.pump();
        expect(updates.last['phase'], 'live');
        expect(updates.last['path'], [
          [away.lat, away.lng],
          [_destination.lat, _destination.lng],
        ]);
        expect(updates.last['instruction'], 'Turn right');
        expect(await action(tester, 'end', old), isFalse);
        state.fix(_destination);
        expect(updates.last['phase'], 'arrived');
        expect(updates.last.containsKey('instruction'), isFalse);
        expect(state.navigation.guidance.arrived, isTrue);
      },
      variant: ios,
    );

    testWidgets(
      'shows the next charging stop with driving time separate from dwell',
      (tester) async {
        captureSpeech(tester);
        final station = SeedData(DateTime.now()).stations.first;
        final state = await driving(
          tester,
          stops: [
            ChargingStop(
              station: station,
              kmFromPrevious: 2,
              arriveBattery: 25,
              chargeToPct: 80,
              chargeMinutes: 20,
            ),
          ],
        );
        final updates = listen(tester, state);
        await action(tester, 'connected', true);
        expect(updates.last['stops'], [
          [station.lat, station.lng],
        ]);
        expect(updates.last['instruction'], 'Charging stop · ${station.name}');
        expect(updates.last['type'], 'charge');
        expect(updates.last['cueSeconds'], closeTo(180, 0.01));
        expect(updates.last['seconds'], closeTo(1920, 0.01));
        leaveRoute(state);
        state.position(121.01);
        expect(updates.last['seconds'], greaterThan(1920));
        expect(updates.last['cueSeconds'], closeTo(180, 0.01));
        state.reportStatus(state.stations.first, working: false);
        expect(updates.last['instruction'], 'Charger unavailable');
        state.signOut();
        expect(updates.last, {'phase': 'idle'});
      },
      variant: ios,
    );
  });

  testWidgets(
    'stationary drift cannot skip a close turn, move the marker or advance speech',
    (tester) async {
      final events = captureSpeech(tester);
      final state = await _setup(tester);
      await _preview(
        tester,
        state,
        live: true,
        reduced: true,
        steps: const [
          RouteStep(text: 'Turn left', atKm: 0.1, type: 'turn'),
          RouteStep(text: 'Turn right', atKm: 0.112, type: 'turn'),
        ],
      );
      await tapAndSettle(tester, find.text('Start Navigation'));
      DriverFix fix(double lng, int second, double speed) => DriverFix(
        14.55,
        lng,
        DateTime.utc(2026, 1, 1, 0, 0, second),
        speed: speed,
        course: 90,
      );
      state.fix(fix(121.00096, 7, 5));
      await tester.pumpAndSettle();
      final road = state.navigation.driverPosition;
      final progress = state.navigation.progress;
      final battery = state.navigation.liveBattery;
      final spoken = List.of(events);
      expect(find.text('4 m · Turn left'), findsOneWidget);
      final drift = fix(121.00102, 8, 0);
      state.fix(drift);
      await tester.pumpAndSettle();
      expect(state.navigation.lastFix, same(drift));
      expect(_map(tester).driverLocation, same(road));
      expect(state.navigation.progress, progress);
      expect(state.navigation.liveBattery, battery);
      expect(events, spoken);
      expect(find.text('4 m · Turn left'), findsOneWidget);
      state.fix(fix(121.00105, 10, 5));
      await tester.pumpAndSettle();
      expect(find.text('7 m · Turn right'), findsOneWidget);
      expect(events.last, 'Turn right');
      expect(events.length, spoken.length + 1);
      expect(state.routeService.requests, hasLength(1));
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: mobile,
  );

  testWidgets(
    'live voice gives two approach cues, supports repeat and mute, and stops at end',
    (tester) async {
      final events = captureSpeech(tester);
      final state = await _setup(tester);
      tester.view.physicalSize = const Size(360, 720);
      await _preview(
        tester,
        state,
        live: true,
        reduced: true,
        steps: const [
          RouteStep(text: 'Turn left', atKm: 1, type: 'turn'),
          RouteStep(text: 'Turn left', atKm: 1.012, type: 'turn'),
          RouteStep(text: 'Arrive', atKm: 5, type: 'arrive'),
        ],
      );
      expect(events, isEmpty);
      await tapAndSettle(tester, find.text('Start Navigation'));
      expect(events, ['In 1 kilometer, Turn left']);
      state.position(121.004);
      state.position(121.005);
      state.position(121.0051);
      state.position(121.0092);
      state.position(121.0093);
      await tester.pumpAndSettle();
      expect(events, [
        'In 1 kilometer, Turn left',
        'In 500 meters, Turn left',
        'In 80 meters, Turn left',
      ]);
      await tapAndSettle(tester, find.text('70 m · Turn left'));
      expect(events.last, 'In 70 meters, Turn left');
      state.position(121.01);
      await tester.pumpAndSettle();
      expect(events.last, 'Turn left');
      await tapAndSettle(tester, find.bySemanticsLabel('Mute voice guidance'));
      expect(events.last, '<stop>');
      final count = events.length;
      state.position(121.02);
      await tester.pumpAndSettle();
      expect(events, hasLength(count));
      expect(find.text('3.0 km · Arrive'), findsOneWidget);
      await tapAndSettle(
        tester,
        find.bySemanticsLabel('Unmute voice guidance'),
      );
      expect(events.last, 'Your destination in 3 kilometers.');
      state.position(121.0495);
      state.fix(_destination);
      state.loseSignal();
      await tester.pumpAndSettle();
      expect(events.where((s) => s.contains('arrived')), [
        'You have arrived at your destination.',
      ]);
      await tapAndSettle(tester, find.text('End route'));
      expect(events.last, '<stop>');
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: mobile,
  );

  testWidgets('voice stays silent for simulated trips even after GPS returns', (
    tester,
  ) async {
    final events = captureSpeech(tester);
    final state = await _setup(tester);
    await _preview(tester, state, reduced: true);
    await tapSimulation(tester, settle: true);
    state.position(121.02);
    await tester.pump();
    expect(find.byIcon(Icons.volume_up_rounded), findsNothing);
    expect(events, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: mobile);

  testWidgets(
    'voice announces a newly unavailable stop once, then the trip update',
    (tester) async {
      final events = captureSpeech(tester);
      final station = SeedData(DateTime.now()).stations.first;
      final stop = ChargingStop(
        station: station,
        kmFromPrevious: 2,
        arriveBattery: 25,
        chargeToPct: 80,
        chargeMinutes: 20,
      );
      final state = await driving(tester, stops: [stop]);
      state.reportStatus(state.stations.first, working: false);
      state.position(121.011);
      state.position(121.012);
      expect(
        events.where((e) => e.contains('charger unavailable')),
        hasLength(1),
      );
      expect(state.navigation.continueTrip(stop), isTrue);
      expect(events.last, 'Updating trip.');
      state.routeService.requests.last.complete([
        replacement(start: state.location),
      ]);
      await tester.pump();
      expect(events.last, 'Route updated. In 500 meters, Turn right');
    },
  );

  testWidgets(
    'voice announces a charger before the next road and suppresses repeated fixes',
    (tester) async {
      final events = captureSpeech(tester);
      final station = SeedData(DateTime.now()).stations.first;
      final state = await driving(
        tester,
        stops: [
          ChargingStop(
            station: station,
            kmFromPrevious: 2,
            arriveBattery: 26,
            chargeToPct: 80,
            chargeMinutes: 20,
          ),
        ],
      );
      state.position(121.0195);
      state.position(121.02);
      state.position(121.02001);
      state.position(121.021);
      expect(events, [
        'Charging stop at ${station.name} in 2 kilometers.',
        'Charging stop at ${station.name} in 50 meters.',
        'Charging stop. ${station.name}. Planned charge to 80 percent.',
        'Your destination in 2.9 kilometers.',
      ]);
    },
  );

  testWidgets(
    'voice cancels obsolete directions and announces GPS recovery and reroute outcomes',
    (tester) async {
      final events = captureSpeech(tester);
      final state = await driving(tester);
      state.loseSignal();
      state.loseSignal();
      state.position(121.01);
      leaveRoute(state);
      state.routeService.requests.last.complete([]);
      await tester.pump();
      expect(state.navigation.reroute, RerouteStatus.unavailable);
      expect(state.navigationVoice.supported, isTrue);
      expect(state.navigationVoice.unavailable, isFalse);
      expect(events.last, 'Rerouting unavailable. Guidance paused.');
      state.navigation.retryReroute();
      state.routeService.requests.last.complete([replacement()]);
      await tester.pump();
      state.signOut();
      expect(events, [
        'Your destination in 5 kilometers.',
        'Location lost. Guidance paused.',
        'Guidance resumed. Your destination in 4 kilometers.',
        '<stop>',
        'Rerouting.',
        'Rerouting unavailable. Guidance paused.',
        'Rerouting.',
        'Route updated. In 500 meters, Turn right',
        '<stop>',
      ]);
    },
  );

  testWidgets(
    'a failed voice service leaves visual navigation active and can be retried',
    (tester) async {
      var failed = true;
      final events = captureSpeech(
        tester,
        answer: () async {
          if (failed) throw PlatformException(code: 'no_voice');
          return true;
        },
      );
      final state = await _setup(tester);
      await _preview(tester, state, live: true, reduced: true);
      await tapAndSettle(tester, find.text('Start Navigation'));
      state.position(121.045);
      await tester.pumpAndSettle();
      expect(events, hasLength(1));
      expect(state.navigation.phase, TripPhase.live);
      expect(find.text('500 m to go'), findsOneWidget);
      failed = false;
      await tapAndSettle(
        tester,
        find.bySemanticsLabel('Voice unavailable. Retry voice guidance'),
      );
      expect(events.last, 'Your destination in 500 meters.');
      expect(find.bySemanticsLabel('Mute voice guidance'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: mobile,
  );

  testWidgets(
    'a delayed failure cannot disable a new drive or play an old cue',
    (tester) async {
      final pending = Completer<bool>();
      var calls = 0;
      final events = captureSpeech(
        tester,
        answer: () async => calls++ == 0 ? pending.future : true,
      );
      final state = await driving(tester);
      state.navigation.end();
      state.position(121);
      state.navigation.start(simulate: false);
      pending.complete(false);
      await tester.pump();
      expect(state.navigationVoice.unavailable, isFalse);
      expect(events, [
        'Your destination in 5 kilometers.',
        '<stop>',
        'Your destination in 5 kilometers.',
      ]);
      state.navigationVoice.setForeground(false);
      state.position(121.046);
      expect(events.last, '<stop>');
      state.navigationVoice.setForeground(true);
      expect(events.last, '<stop>');
      state.position(121.047);
      expect(events.last, 'Your destination in 300 meters.');
    },
  );

  testWidgets(
    'a confirmed departure replaces only the active road and resumes guidance',
    (tester) async {
      final state = await _setup(tester);
      await _preview(tester, state, live: true, reduced: true);
      await tapAndSettle(tester, find.text('Start Navigation'));
      final session = state.navigation;
      final service = state.routeService;
      final original = session.plan!;
      final before = session.option!;
      state.position(121.01);
      await tester.pump();
      final progress = session.progress;
      final battery = before.batteryAt(progress, state.batteryPct)!;
      final batteryFact = find.bySemanticsLabel(
        RegExp('Estimated battery [0-9]+%'),
      );
      expect(tester.getSemantics(batteryFact).hint, contains('kWh'));
      state.fix(const Place('Away', 14.551, 121.01));
      state.fix(Place('Repeat', 14.551, 121.01));
      state.fix(const Place('Near repeat', 14.55101, 121.01));
      state.fix(const Place('Away', 14.5515, 121.01));
      await tester.pump();
      expect(service.requests, hasLength(1));
      state.fix(away);
      await tester.pump();
      expect(find.text('Rerouting…'), findsOneWidget);
      expect(find.text('End route'), findsOneWidget);
      expect(find.text('—'), findsOneWidget);
      expect(_map(tester).progress, progress);
      expect(session.option, same(before));
      expect(service.origins.last, same(away));
      expect(service.destinations.last, same(_destination));
      expect(
        service.batteryLevels.last,
        inInclusiveRange(battery - 1, battery),
      );
      expect(service.batteryLevels.last, lessThan(battery));
      expect(service.settings.last, service.settings.first);
      // A fresh position along the replacement arrives before Directions.
      const latest = Place('GPS', 14.5519, 121.012);
      state.fix(latest);
      state.fix(Place('Repeat', latest.lat, latest.lng));
      await tester.pump();
      expect(service.requests, hasLength(2));
      final road = replacement();
      service.requests.last.complete([
        _option('Estimate', points: [away, _destination]),
        _option(
          'Over range',
          estimated: false,
          feasible: false,
          points: [away, _destination],
        ),
        road,
      ]);
      await tester.pumpAndSettle();
      expect(session.phase, TripPhase.live);
      expect(session.reroute, RerouteStatus.idle);
      expect(session.offRoute, isFalse);
      expect(session.option, same(road));
      expect(session.plan!.origin, same(away));
      expect(session.plan!.batteryPct, service.batteryLevels.last);
      expect(state.batteryPct, original.batteryPct);
      expect(_map(tester).routes[session.selected], same(road.points));
      expect(_map(tester).driverLocation!.lng, latest.lng);
      expect(session.progress, closeTo(0.05, 0.001));
      expect(find.text('250 m · Turn right'), findsOneWidget);
      expect(find.text('Rerouting…'), findsNothing);
      expect(find.text('Start Navigation'), findsNothing);
      await tapAndSettle(tester, find.text('End route'));
      expect(session.plan, same(original));
      expect(session.option, same(before));
      expect(session.phase, TripPhase.preview);
      expect(service.requests, hasLength(2));
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: mobile,
  );

  testWidgets('a reroute respects a manual pan until following resumes', (
    tester,
  ) async {
    final state = await _setup(tester);
    await _preview(tester, state, live: true);
    await tapAndSettle(tester, find.text('Start Navigation'));
    final driver = find.bySemanticsLabel('Your position');
    final center = tester.getCenter(driver);
    await tester.dragFrom(const Offset(140, 300), const Offset(65, 0));
    await tester.pumpAndSettle();
    // Keep the driver near the map center for the entire gesture.
    for (final lat in [14.5507, 14.5508, 14.5509]) {
      state.fix(Place('GPS', lat, 121));
    }
    await tester.pump();
    expect(find.text('Rerouting…'), findsOneWidget);
    final panned = tester.getCenter(driver);
    state.routeService.requests.last.complete([
      replacement(start: state.location),
    ]);
    await tester.pumpAndSettle();
    expect(state.navigation.phase, TripPhase.live);
    expect(tester.getCenter(driver).dx, closeTo(panned.dx, 0.1));
    expect(tester.getCenter(driver).dy, closeTo(panned.dy, 0.1));
    await tapAndSettle(tester, find.bySemanticsLabel('Resume following'));
    expect(tester.getCenter(driver).dx, closeTo(center.dx, 0.1));
    expect(tester.getCenter(driver).dy, closeTo(center.dy, 0.1));
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: mobile);

  testWidgets(
    'failed rerouting keeps the drive and retries from the latest fix',
    (tester) async {
      final state = await _setup(tester);
      tester.view.physicalSize = const Size(320, 640);
      await _preview(tester, state, live: true, reduced: true);
      await tapAndSettle(tester, find.text('Start Navigation'));
      final service = state.routeService;
      final session = state.navigation;
      final road = session.option;
      leaveRoute(state);
      await tester.pump();
      service.requests.last.complete([
        _option('Estimate', points: [away, _destination]),
        _option(
          'Infeasible',
          estimated: false,
          feasible: false,
          points: [away, _destination],
        ),
        _option('Wrong start', estimated: false),
      ]);
      await tester.pumpAndSettle();
      expect(find.textContaining('Rerouting unavailable'), findsOneWidget);
      expect(session.option, same(road));
      expect(session.phase, TripPhase.paused);
      expect(find.text('Simulated'), findsNothing);
      await tester.pump(const Duration(seconds: 35));
      const latest = Place('GPS', 14.553, 121.01);
      state.fix(latest);
      await tester.pump();
      expect(service.requests, hasLength(2));
      await tester.tap(find.text('Retry'));
      session.retryReroute();
      await tester.pump();
      expect(service.requests, hasLength(3));
      expect(service.origins.last, same(latest));
      service.requests.last.complete([replacement(start: latest)]);
      await tester.pumpAndSettle();
      expect(session.phase, TripPhase.live);
      expect(find.text('500 m · Turn right'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: mobile,
  );

  testWidgets(
    'only a verified road through the selected upcoming charger takes priority',
    (tester) async {
      final stop = ChargingStop(
        station: SeedData(DateTime.now()).stations.first,
        kmFromPrevious: 3,
        arriveBattery: 35,
        chargeToPct: 80,
        chargeMinutes: 20,
      );
      final state = await driving(tester, stops: [stop]);
      leaveRoute(state);
      final via = replacement(stops: [stop]);
      state.routeService.requests.last.complete([replacement(), via]);
      await tester.pump();
      expect(state.navigation.option, same(via));
      expect(state.navigation.phase, TripPhase.live);
    },
  );

  testWidgets(
    'rejoining invalidates an outstanding request and limits automatic retries',
    (tester) async {
      final state = await driving(tester);
      final session = state.navigation;
      final original = session.option;
      leaveRoute(state);
      final late = state.routeService.requests.last;
      state.position(121.012);
      expect(session.phase, TripPhase.live);
      leaveRoute(state);
      late.complete([replacement()]);
      await tester.pump();
      expect(state.routeService.requests, hasLength(2));
      expect(session.option, same(original));
      await tester.pump(const Duration(seconds: 31));
      expect(state.routeService.requests, hasLength(2));
      state.fix(const Place('Latest', 14.553, 121.01));
      expect(state.routeService.requests, hasLength(3));
      state.routeService.requests.last.completeError(
        TimeoutException('offline'),
      );
      await tester.pump();
      expect(session.reroute, RerouteStatus.unavailable);
      state.position(121.02);
      expect(session.reroute, RerouteStatus.idle);
      expect(session.phase, TripPhase.live);
      expect(session.progress, closeTo(0.4, 0.001));
    },
  );

  testWidgets(
    'a temporary failure retries once after cooldown and further movement',
    (tester) async {
      final state = await driving(tester);
      final session = state.navigation;
      final service = state.routeService;
      leaveRoute(state);
      await tester.pump(const Duration(seconds: 21));
      expect(session.reroute, RerouteStatus.unavailable);
      state.fix(const Place('Early', 14.553, 121.01));
      expect(service.requests, hasLength(2));
      await tester.pump(const Duration(seconds: 10));
      state.fix(const Place('Nearby', 14.5521, 121.01));
      expect(service.requests, hasLength(2));
      const latest = Place('Moved', 14.5535, 121.01);
      state.fix(latest);
      expect(service.requests, hasLength(3));
      expect(service.origins.last, same(latest));
      expect(session.reroute, RerouteStatus.finding);
      service.requests.last.completeError(TimeoutException('offline'));
      await tester.pump(const Duration(seconds: 35));
      const finalPosition = Place('Farther', 14.555, 121.01);
      state.fix(finalPosition);
      expect(service.requests, hasLength(3));
      expect(session.reroute, RerouteStatus.unavailable);
      session.retryReroute();
      expect(service.requests, hasLength(4));
      service.requests.last.complete([replacement(start: finalPosition)]);
      await tester.pump();
      expect(session.phase, TripPhase.live);
      expect(session.reroute, RerouteStatus.idle);
    },
  );

  testWidgets(
    'a stationary device cannot trigger rerouting through GPS drift',
    (tester) async {
      final state = await driving(tester);
      final before = state.navigation.progress;
      for (var i = 1; i <= 5; i++) {
        state.fix(
          DriverFix(
            14.551 + 0.00008 * i,
            121.01,
            DateTime.utc(2026, 1, 1, 0, 0, i),
            speed: 0,
            accuracyMeters: 24,
          ),
        );
      }
      expect(state.navigation.phase, TripPhase.paused);
      expect(state.navigation.reroute, RerouteStatus.idle);
      expect(state.navigation.progress, before);
      expect(state.routeService.requests, hasLength(1));
      leaveRoute(state);
      expect(state.navigation.reroute, RerouteStatus.finding);
    },
  );

  testWidgets(
    'a timeout or a road missing the latest fix cannot replace live guidance',
    (tester) async {
      final state = await driving(tester);
      final session = state.navigation;
      final original = session.option;
      leaveRoute(state);
      final late = state.routeService.requests.last;
      await tester.pump(const Duration(seconds: 21));
      expect(session.reroute, RerouteStatus.unavailable);
      session.retryReroute();
      late.complete([replacement()]);
      await tester.pump();
      expect(session.reroute, RerouteStatus.finding);
      expect(session.option, same(original));
      state.fix(const Place('Moved', 14.56, 121.01));
      state.routeService.requests.last.complete([replacement()]);
      await tester.pump();
      expect(session.option, same(original));
      expect(session.reroute, RerouteStatus.unavailable);
      session.retryReroute();
      state.routeService.requests.last.complete([]);
      await tester.pump();
      expect(session.reroute, RerouteStatus.unavailable);
    },
  );

  for (final action in ['GPS loss', 'end', 'sign out', 'arrival']) {
    testWidgets('$action discards a pending reroute', (tester) async {
      final state = await driving(tester);
      final session = state.navigation;
      leaveRoute(state);
      expect(session.reroute, RerouteStatus.finding);
      final pending = state.routeService.requests.last;
      switch (action) {
        case 'GPS loss':
          state.loseSignal();
        case 'end':
          session.end();
        case 'sign out':
          state.signOut();
        case 'arrival':
          state.fix(_destination);
      }
      final phase = session.phase;
      final option = session.option;
      pending.complete([replacement()]);
      await tester.pump();
      expect(session.phase, phase);
      expect(session.option, same(option));
      expect(session.offRoute, isFalse);
      expect(session.reroute, RerouteStatus.idle);
      expect(state.routeService.requests, hasLength(2));
      if (action == 'arrival') expect(session.progress, 1);
    });
  }

  testWidgets('oscillating GPS and interrupted evidence do not reroute', (
    tester,
  ) async {
    final state = await driving(tester);
    const drift = Place('Drift', 14.55206, 121.01);
    for (final fix in [away, drift, away, drift, away]) {
      state.fix(fix);
    }
    state.loseSignal();
    state.fix(away);
    state.fix(const Place('GPS', 14.553, 121.01));
    state.position(121.012);
    expect(state.routeService.requests, hasLength(1));
    expect(state.navigation.phase, TripPhase.live);
  });

  testWidgets(
    'sustained backtracking reroutes but small GPS reversals do not',
    (tester) async {
      final state = await driving(tester);
      state.position(121.0098);
      expect(state.navigation.phase, TripPhase.live);
      for (final lng in [121.008, 121.007, 121.006]) {
        state.position(lng);
      }
      expect(state.routeService.requests, hasLength(2));
      expect(state.navigation.progress, closeTo(0.2, 0.001));
      expect(state.navigation.reroute, RerouteStatus.finding);
    },
  );

  testWidgets(
    'a missed corner keeps the pending turn until the new road is confirmed',
    (tester) async {
      final state = await _setup(tester);
      const corner = Place('Corner', 14.55, 121.01);
      const end = Place('End', 14.56, 121.01);
      final first = Geo.haversineKm(
        _origin.lat,
        _origin.lng,
        corner.lat,
        corner.lng,
      );
      final total =
          first + Geo.haversineKm(corner.lat, corner.lng, end.lat, end.lng);
      state.position(121);
      final drive = state.navigation;
      drive.open(end);
      state.routeService.requests.single.complete([
        RouteOption(
          label: 'Corner',
          points: const [_origin, corner, end],
          km: total,
          driveMinutes: 5,
          feasible: true,
          estimated: false,
          steps: [
            RouteStep(text: 'Turn left', type: 'turn', atKm: first),
            RouteStep(text: 'Next turn', type: 'turn', atKm: first + 0.1),
          ],
        ),
      ]);
      await tester.pump();
      drive.start(simulate: false);
      state.position(121.0099);
      final before = drive.progress;
      final justPast = DriverFix(
        14.55,
        121.01006,
        DateTime.utc(2026),
        course: 90,
        speed: 12,
      );
      state.fix(justPast);
      expect(drive.guidance.maneuver!.step.text, 'Turn left');
      expect(drive.driverPosition, same(justPast));
      final missed = DriverFix(
        14.55,
        121.0103,
        DateTime.utc(2026, 1, 1, 0, 0, 2),
        course: 90,
        speed: 12,
      );
      state.fix(missed);
      expect(drive.progress, before);
      expect(drive.guidance.maneuver!.step.text, 'Turn left');
      expect(drive.driverPosition, same(missed));
      state.fix(
        DriverFix(
          14.5502,
          121.01,
          DateTime.utc(2026, 1, 1, 0, 0, 4),
          course: 0,
          speed: 5,
        ),
      );
      expect(drive.guidance.maneuver!.step.text, 'Next turn');
      expect(drive.guidance.maneuver!.km, closeTo(0.078, 0.001));
      expect(state.routeService.requests, hasLength(1));
    },
  );

  testWidgets('the last turn stays visible inside the arrival radius', (
    tester,
  ) async {
    final state = await _setup(tester);
    await _preview(
      tester,
      state,
      live: true,
      reduced: true,
      steps: const [
        RouteStep(
          text: 'Turn into driveway',
          atKm: 4.995,
          type: 'turn',
          modifier: 'left',
        ),
        RouteStep(text: 'Destination', atKm: 5, type: 'arrive'),
      ],
    );
    await tapAndSettle(tester, find.text('Start Navigation'));
    state.position(121.0499);
    await tester.pump();
    expect(find.text('5 m · Turn into driveway'), findsOneWidget);
    expect(find.text('You have arrived'), findsNothing);
    state.position(_destination.lng);
    await tester.pump();
    expect(find.text('You have arrived'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('arrival uses metres at the endpoint and survives signal loss', (
    tester,
  ) async {
    final state = await _setup(tester);
    state.position(121);
    const far = Place('Far', 14.55, 122);
    state.requestRoute(far);
    await tester.pumpWidget(_app(state, reduced: true));
    state.routeService.requests.single.complete([
      RouteOption(
        label: 'Long trip',
        points: const [_origin, far],
        km: 110,
        driveMinutes: 90,
        feasible: true,
        estimated: false,
      ),
    ]);
    await tester.pumpAndSettle();
    await tapAndSettle(tester, find.text('Start Navigation'));
    state.position(121.998);
    await tester.pump();
    expect(find.text('You have arrived'), findsNothing);
    expect(find.text('220 m'), findsOneWidget);
    state.fix(const Place('Beside endpoint', 14.5504, 122));
    await tester.pump();
    expect(state.navigation.progress, lessThan(1));
    state.position(121.9999);
    await tester.pump();
    expect(find.text('You have arrived'), findsOneWidget);
    expect(_map(tester).progress, 1);
    state.loseSignal();
    await tester.pump();
    expect(find.text('You have arrived'), findsOneWidget);
    await tapAndSettle(tester, find.text('End route'));
    expect(state.navigation.progress, 0);
    expect(state.navigation.lastFix, isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('GPS and new tap handlers leave Mapbox marker data unchanged', () {
    EvMapView view(Place driver, {String? badge, String id = 'station'}) =>
        EvMapView(
          origin: _origin,
          driverLocation: driver,
          markers: [
            MapMarker(
              place: Place('Charger', 14.55, 121.02),
              kind: MarkerKind.station,
              stationId: id,
              badge: badge,
              onTap: () {},
            ),
          ],
        );
    final first = view(_origin);
    expect(first.sameMarkerData(view(_destination)), isTrue);
    expect(first.sameMarkerData(view(_destination, badge: '2')), isFalse);
    expect(first.sameMarkerData(view(_destination, id: 'other')), isFalse);
  });

  testWidgets(
    'reduced motion updates live heading and turn framing without delaying progress',
    (tester) async {
      final state = await _setup(tester);
      await _preview(
        tester,
        state,
        live: true,
        reduced: true,
        steps: const [
          RouteStep(text: 'Turn left', atKm: 3, type: 'turn', modifier: 'left'),
        ],
      );
      await tapAndSettle(tester, find.text('Start Navigation'));
      Future<double> update(double lng, double course, int seconds) async {
        state.fix(
          DriverFix(
            14.55,
            lng,
            DateTime.utc(2026).add(Duration(seconds: seconds)),
            course: course,
            speed: 24,
          ),
        );
        await tester.pump();
        expect(_map(tester).progress, closeTo((lng - 121) / 0.05, 0.0001));
        // The recovered banner changes the map insets. Allow its layout
        // pass and the camera command without advancing the animation clock.
        await tester.pump();
        await tester.pump();
        expect(
          tester
              .widget<LiveDriverMarker>(find.byType(LiveDriverMarker))
              .mapBearing,
          course,
        );
        final view = _map(tester)
            .visibleMap(tester.getSize(find.byType(EvMapView)));
        final point = tester.getCenter(find.bySemanticsLabel('Your position'));
        expect(point.dx, closeTo(view.center.dx, 0.01));
        return (point.dy - view.center.dy) / view.height;
      }

      final far = await update(121.026, 90, 110);
      final near = await update(121.0295, 85, 126);
      expect(far, greaterThan(0.1));
      expect(near, inExclusiveRange(0, far));
      expect(state.navigation.guidance.maneuver?.km, closeTo(0.05, 0.001));
      state.loseSignal();
      await tester.pumpAndSettle();
      expect(state.navigation.phase, TripPhase.paused);
      expect(_map(tester).signalLost, isTrue);
      expect(await update(121.031, 15, 134), closeTo(far, 0.001));
      expect(_map(tester).signalLost, isFalse);
      expect(state.navigation.phase, TripPhase.live);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: mobile,
  );

  testWidgets(
    'live driving rotates the map, lets the driver pan and resumes at the latest fix',
    (tester) async {
      final state = await _setup(tester);
      await _preview(tester, state, live: true);
      await tapAndSettle(tester, find.text('Start Navigation'));
      DriverFix east(int second) => DriverFix(
        14.55,
        121 + second * 0.0002,
        DateTime.utc(2026, 1, 1, 0, 0, second),
        course: 90,
        speed: 21,
      );
      final driver = find.bySemanticsLabel('Your position');
      Offset position() => tester.getCenter(driver);
      Rect viewport() =>
          _map(tester).visibleMap(tester.getSize(find.byType(EvMapView)));
      double bearing() => tester
          .widget<LiveDriverMarker>(find.byType(LiveDriverMarker))
          .mapBearing;
      final touch = await tester.startGesture(const Offset(140, 300));
      state.fix(east(1));
      await tester.pumpAndSettle();
      expect(bearing(), 0);
      expect(_map(tester).progress, closeTo(0.004, 0.0001));
      await touch.up();
      await tester.pumpAndSettle();
      expect(bearing(), 90);
      expect(position().dx, closeTo(viewport().center.dx, 0.01));
      expect(position().dy, greaterThan(viewport().center.dy));
      expect(viewport().deflate(24).contains(position()), isTrue);
      await tester.dragFrom(const Offset(140, 300), const Offset(65, 0));
      await tester.pumpAndSettle();
      final panned = position();
      expect(panned.dx, greaterThan(viewport().center.dx));

      final next = east(2);
      state.fix(next);
      await tester.pump();
      expect(_map(tester).driverLocation, same(next));
      expect(_map(tester).progress, closeTo(0.008, 0.0001));
      expect((position() - panned).distance, lessThan(0.01));
      await tester.pump(const Duration(milliseconds: 125));
      final mid = position();
      await tester.pumpAndSettle();
      expect(position().dx, closeTo(panned.dx, 0.01));
      expect(position().dy, lessThan(mid.dy));
      expect(mid.dy, lessThan(panned.dy));
      expect(bearing(), 90);
      state.fix(
        DriverFix(
          14.55,
          121.0006,
          DateTime.utc(2026, 1, 1, 0, 0, 3),
          course: 120,
          speed: 12,
        ),
      );
      await tester.pumpAndSettle();
      expect(bearing(), 90);
      expect(
        tester.widget<DriverMarker>(find.byType(DriverMarker)).direction,
        30,
      );
      await tapAndSettle(tester, find.bySemanticsLabel('Resume following'));
      expect(bearing(), 120);
      expect(position().dx, closeTo(viewport().center.dx, 0.01));
      expect(
        tester.widget<DriverMarker>(find.byType(DriverMarker)).direction,
        0,
      );
      expect(state.routeService.requests, hasLength(1));
      await tapAndSettle(tester, find.text('End route'));
      expect(find.byType(LiveDriverMarker), findsNothing);
      expect(state.navigation.phase, TripPhase.preview);
      final destination = tester.getCenter(
        find.bySemanticsLabel(_destination.name),
      );
      expect(destination.dx, greaterThan(position().dx));
      expect(destination.dy, closeTo(position().dy, 1));
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: mobile,
  );

  testWidgets(
    'following tracks live fixes, respects a drag and resumes on demand',
    (tester) async {
      final state = await _setup(tester);
      await _preview(tester, state, live: true, reduced: true);
      await tapAndSettle(tester, find.text('Start Navigation'));
      double x() => tester.getCenter(find.bySemanticsLabel('Your position')).dx;
      final center = x();
      state.position(121.005);
      await tester.pumpAndSettle();
      expect(x(), closeTo(center, 0.1));
      await tester.dragFrom(const Offset(140, 300), const Offset(65, 0));
      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel('Resume following'), findsOneWidget);
      final panned = x();
      state.position(121.006);
      await tester.pumpAndSettle();
      expect(x(), greaterThan(panned));
      await tapAndSettle(tester, find.bySemanticsLabel('Resume following'));
      expect(x(), closeTo(center, 0.1));
      expect(find.bySemanticsLabel('Resume following'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: mobile,
  );

  testWidgets(
    'a route request during guidance needs confirmation and can be canceled',
    (tester) async {
      final state = await _setup(tester);
      await _preview(tester, state, live: true, reduced: true);
      await tapAndSettle(tester, find.text('Start Navigation'));
      final current = state.navigation.plan;
      state.requestRoute(SeedData.places.first);
      await tester.pumpAndSettle();
      expect(find.text('Replace active route?'), findsOneWidget);
      await tapAndSettle(tester, find.text('Cancel'));
      expect(state.navigation.plan, same(current));
      expect(state.navigation.phase, TripPhase.live);
      expect(state.routeService.requests, hasLength(1));
      state.requestRoute(SeedData.places.first);
      await tester.pumpAndSettle();
      await tapAndSettle(tester, find.text('Replace'));
      expect(state.routeService.requests, hasLength(2));
      expect(state.navigation.phase, TripPhase.loading);
      state.routeService.requests.last.complete([_option('Replacement')]);
      await tester.pumpAndSettle();
      expect(state.navigation.phase, TripPhase.preview);
      expect(state.navigation.option!.label, 'Replacement');
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'guidance shows a charging arrival before the following ramp and merge',
    (tester) async {
      final state = await _setup(tester);
      state.position(121);
      state.requestRoute(_destination);
      await tester.pumpWidget(_app(state, reduced: true));
      state.routeService.requests.single.complete([
        _option(
          'Via charger',
          estimated: false,
          stops: [
            ChargingStop(
              station: state.stations.first,
              kmFromPrevious: 1,
              arriveBattery: 25,
              chargeToPct: 80,
              chargeMinutes: 20,
            ),
          ],
          steps: const [
            RouteStep(
              text: 'Take ramp',
              atKm: 1.5,
              type: 'on ramp',
              modifier: 'right',
            ),
            RouteStep(text: 'Merge', atKm: 2, type: 'merge'),
            RouteStep(
              text: 'Roundabout',
              atKm: 3,
              type: 'roundabout',
              modifier: 'left',
            ),
          ],
        ),
      ]);
      await tester.pumpAndSettle();
      await tapAndSettle(tester, find.text('Start Navigation'));
      expect(find.text('Charging stop in 1.0 km'), findsOneWidget);
      expect(find.textContaining('Take ramp'), findsNothing);
      state.position(121.01);
      await tester.pump();
      expect(find.text('Planned charge to 80% · 20 min'), findsOneWidget);
      expect(find.text('25%'), findsOneWidget);
      state.position(121.011);
      await tester.pump();
      expect(find.byIcon(Icons.ramp_right_rounded), findsOneWidget);
      state.position(121.016);
      await tester.pump();
      expect(find.byIcon(Icons.merge_rounded), findsOneWidget);
      state.position(121.022);
      await tester.pump();
      expect(find.byIcon(Icons.roundabout_left_rounded), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  test(
    'live drives alone request finer GPS and closing restores browsing once',
    () async {
      final state = _State();
      final gps = _LocationModes();
      addTearDown(gps.positions.close);
      addTearDown(state.dispose);
      state.deviceLocation = gps;
      await state.retryDeviceLocation();
      gps.positions.add(_origin);
      await pumpEventQueue();
      expect(state.locationIsLive, isTrue);
      final session = state.navigation;
      session.open(_destination);
      state.routeService.requests.single.complete([
        _option('Road', estimated: false),
      ]);
      await pumpEventQueue();
      expect(session.phase, TripPhase.preview);
      session.start(simulate: true);
      expect(session.phase, TripPhase.simulation);
      session.end();
      expect(gps.modes, [false]);
      expect(session.liveAvailable, isTrue);
      session.start(simulate: false);
      expect(session.phase, TripPhase.live);
      await pumpEventQueue();
      expect(gps.modes, [false, true]);
      gps.positions.add(const Place('GPS', 14.55, 121.025));
      await pumpEventQueue();
      expect(session.progress, closeTo(0.5, 0.001));
      gps.positions.addError(StateError('weak GPS'));
      await pumpEventQueue();
      expect(session.phase, TripPhase.paused);
      gps.positions.add(const Place('GPS', 14.55, 121.03));
      await pumpEventQueue();
      expect(session.phase, TripPhase.live);
      session.end();
      await pumpEventQueue();
      expect(gps.modes, [false, true, false]);
      expect(gps.prompts, 1);
      expect(state.locationIsLive, isTrue);
      state.signOut();
      expect(gps.positions.hasListener, isFalse);
    },
  );

  testWidgets(
    'GPS loss freezes guidance and recovery resumes without simulation',
    (tester) async {
      final state = await _setup(tester);
      await _preview(tester, state, live: true);
      await tester.tap(find.text('Start Navigation'));
      await tester.pumpAndSettle();
      state.position(121.02);
      await tester.pump();
      final progress = _map(tester).progress!;
      state.loseSignal();
      await tester.pump();
      await tester.pump(const Duration(seconds: 30));
      expect(find.textContaining('Guidance paused'), findsOneWidget);
      expect(find.text('Simulated'), findsNothing);
      expect(_map(tester).progress, progress);
      state.position(121.03);
      await tester.pumpAndSettle();
      expect(_map(tester).progress, greaterThan(progress));
      expect(find.textContaining('Guidance paused'), findsNothing);
      expect(state.routeService.requests, hasLength(1));
      await tester.pumpWidget(const SizedBox.shrink());
      state.position(121.04);
      await tester.pumpWidget(_app(state));
      await tester.pumpAndSettle();
      expect(_map(tester).progress, closeTo(0.8, 0.001));
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: mobile,
  );

  testWidgets(
    'permission, GPS and signal recovery never start a simulated drive',
    (tester) async {
      final state = await _setup(tester);
      final gps = _LocationModes();
      addTearDown(gps.positions.close);
      state.deviceLocation = gps;
      state.locationAccess = LocationAccess.denied;
      state.navigation.open(_destination);
      state.routeService.requests.single.complete([
        _option('Road', estimated: false),
      ]);
      await tester.pumpWidget(_app(state, reduced: true));
      await tester.pumpAndSettle();
      expect(find.text('Simulate drive'), findsNothing);
      await tapAndSettle(tester, find.text('Enable Location'));
      expect(gps.settings, [LocationAccess.denied]);
      expect(gps.prompts, 0);
      state.locationAccess = LocationAccess.off;
      state.loseSignal();
      await tester.pumpAndSettle();
      gps.settingsAvailable = false;
      await tapAndSettle(tester, find.text('Enable GPS'));
      expect(gps.settings.last, LocationAccess.off);
      expect(gps.prompts, 1);
      final waiting = find.widgetWithText(AppButton, 'Getting location…');
      expect(tester.widget<AppButton>(waiting).onTap, isNull);
      expect(state.navigation.phase, TripPhase.preview);
      gps.positions.addError(StateError('lost signal'));
      await tester.pumpAndSettle();
      await tapAndSettle(tester, find.text('Retry location'));
      // Wait for cancellation of the previous broadcast subscription.
      await tester.runAsync(() => pumpEventQueue());
      await tester.pumpAndSettle();
      expect(gps.prompts, 2);
      gps.positions.add(_origin);
      await tester.pumpAndSettle();
      final start = tester.widget<AppButton>(
        find.widgetWithText(AppButton, 'Start Navigation'),
      );
      gps.positions.add(const Place('Outside Luzon', 7, 121));
      await tester.pumpAndSettle();
      start.onTap!();
      expect(state.navigation.phase, TripPhase.preview);
      expect(find.text('Retry location'), findsOneWidget);
      expect(find.text('Start Navigation'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: mobile,
  );

  testWidgets('a custom origin must replan from GPS before live guidance', (
    tester,
  ) async {
    final state = await _setup(tester);
    state.fix(_origin);
    state.navigation.open(
      _destination,
      origin: const Place('Saved', 14.56, 121),
    );
    state.routeService.requests.single.complete([
      _option('Saved road', estimated: false),
    ]);
    await tester.pumpWidget(_app(state, reduced: true));
    await tester.pumpAndSettle();
    expect(find.text('Start Navigation'), findsNothing);
    await tester.tap(find.text('Use Current Location'));
    await tester.pump();
    expect(state.routeService.origins.last, _origin);
    expect(state.routeService.destinations.last, _destination);
    expect(state.navigation.phase, TripPhase.loading);
    state.routeService.requests.last.complete([
      _option('Road', estimated: false),
    ]);
    await tester.pumpAndSettle();
    await tapAndSettle(tester, find.text('Start Navigation'));
    expect(state.navigation.phase, TripPhase.live);
    expect(find.text('Simulated'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('simulation is explicit even with GPS and rejects a stale menu', (
    tester,
  ) async {
    final state = await _setup(tester);
    await _preview(tester, state, live: true, reduced: true);
    await tapAndSettle(tester, find.bySemanticsLabel('Map options'));
    state.navigation.retry();
    state.routeService.requests.last.complete([
      _option('Replacement', estimated: false),
    ]);
    await tester.pumpAndSettle();
    await tapAndSettle(tester, find.text('Simulate drive'));
    expect(state.navigation.phase, TripPhase.preview);
    await tapSimulation(tester, settle: true);
    expect(state.navigation.phase, TripPhase.simulation);
    expect(find.text('Simulated'), findsOneWidget);
    expect(find.text('Start Navigation'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('GPS alone cannot enable guidance on a sample estimate', (
    tester,
  ) async {
    final state = await _setup(tester);
    state.fix(_origin);
    await _preview(tester, state, reduced: true);
    final preview = find.widgetWithText(AppButton, 'Preview only');
    expect(tester.widget<AppButton>(preview).onTap, isNull);
    expect(find.text('Start Navigation'), findsNothing);
    state.navigation.start(simulate: false);
    expect(state.navigation.phase, TripPhase.preview);
    await tapSimulation(tester, settle: true);
    expect(state.navigation.phase, TripPhase.simulation);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'an explicit simulation stays simulated when GPS becomes available',
    (tester) async {
      final state = await _setup(tester);
      state.navigation.open(_destination);
      state.routeService.requests.single.complete([
        _option('Road', estimated: false),
      ]);
      await tester.pumpWidget(_app(state, reduced: true));
      await tester.pumpAndSettle();
      expect(find.text('Start Navigation'), findsNothing);
      state.navigation.start(simulate: false);
      expect(state.navigation.navigating, isFalse);
      await tapSimulation(tester);
      await tester.pumpAndSettle();
      state.position(121.03);
      await tester.pumpAndSettle();
      expect(find.text('Simulated'), findsOneWidget);
      expect(_map(tester).progress, 0);
      await tester.tap(find.text('End route'));
      await tester.pump();
      expect(state.routeService.origins.last.lng, 121.03);
      state.routeService.requests.last.complete([
        _option('Updated', estimated: false),
      ]);
      await tester.pumpAndSettle();
      expect(find.text('Start Navigation'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'failed, empty and timed out trips retain the destination for retry',
    (tester) async {
      final state = await _setup(tester);
      state.requestRoute(_destination);
      await tester.pumpWidget(_app(state, reduced: true));
      final requests = state.routeService.requests;
      requests.single.completeError(StateError('internal details'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Could not load routes'), findsOneWidget);
      expect(find.textContaining('internal details'), findsNothing);
      await tester.tap(find.text('Retry'));
      await tester.pump();
      requests.last.complete([]);
      await tester.pumpAndSettle();
      expect(find.textContaining('No routes found'), findsOneWidget);
      await tester.tap(find.text('Retry'));
      await tester.pump();
      final timedOut = requests.last;
      await tester.pump(const Duration(seconds: 21));
      expect(find.text('Retry'), findsOneWidget);
      await tester.tap(find.text('Retry'));
      await tester.pump();
      timedOut.complete([_option('Stale')]);
      await tester.pump();
      expect(find.text('Finding routes'), findsOneWidget);
      requests.last.complete([_option('Fresh')]);
      await tester.pumpAndSettle();
      expect(find.text('Fresh'), findsOneWidget);
      expect(find.text('Stale'), findsNothing);
      expect(state.navigation.plan!.destination, same(_destination));
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'coalesces settings changes and distinguishes same-named destinations',
    (tester) async {
      final state = await _setup(tester);
      final session = state.navigation;
      final service = state.routeService;
      session.open(_destination);
      session.open(const Place('Destination', 14.55, 121.05));
      expect(service.requests, hasLength(1));
      session.open(const Place('Destination', 14.55, 121.06));
      expect(service.requests, hasLength(2));
      state.setBattery(55);
      await tester.pump(const Duration(milliseconds: 200));
      state.setChargingPrefs(reservePct: 14);
      state.setBattery(53);
      service.requests.last.complete([_option('Stale')]);
      await tester.pump(const Duration(milliseconds: 300));
      expect(session.phase, TripPhase.loading);
      expect(service.requests, hasLength(2));
      await tester.pump(const Duration(milliseconds: 100));
      expect(service.requests, hasLength(3));
      expect(service.batteryLevels.last, 53);
      expect(session.plan!.reservePct, 14);
      service.requests.last.complete([
        _option('Too far', feasible: false),
        _option('Viable'),
      ]);
      await tester.pump();
      expect(session.selected, 1);
      session.select(0);
      session.start(simulate: true);
      expect(session.navigating, isFalse);
      session.retry();
      state.signOut();
      service.requests.last.complete([_option('Old account')]);
      await tester.pump();
      expect(session.phase, TripPhase.idle);
      expect(session.plan, isNull);
    },
  );

  testWidgets(
    'a custom origin never follows the phone or permits live guidance',
    (tester) async {
      final state = await _setup(tester);
      state.position(121);
      final session = state.navigation;
      session.open(_destination, origin: _origin);
      state.routeService.requests.single.complete([
        _option('Custom', estimated: false),
      ]);
      await tester.pump();
      state.position(121.04);
      session.start(simulate: false);
      expect(session.phase, TripPhase.preview);
      expect(session.needsRefresh, isFalse);
      expect(session.plan!.customOrigin, same(_origin));
      expect(state.routeService.requests, hasLength(1));
      session.start(simulate: true);
      expect(session.phase, TripPhase.simulation);
    },
  );

  testWidgets(
    'road service fallback offers retry and explicit simulation only',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(375, 667);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final state = _OfflineRoadState();
      addTearDown(state.dispose);
      state.signIn(state.demoAccounts.first);
      state.locationIsLive = true;
      state.requestRoute(SeedData.places[10]);
      await tester.pumpWidget(_app(state, reduced: true));
      await tester.pumpAndSettle();
      expect(state.attempts, 1);
      expect(find.text('Start Navigation'), findsNothing);
      expect(find.text('Simulate drive'), findsNothing);
      await tester.tap(find.text('Retry Route'));
      await tester.pumpAndSettle();
      expect(state.attempts, 2);
      expect(state.navigation.phase, TripPhase.preview);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'planning from a custom start shares the selected itinerary with the map and guidance',
    (tester) async {
      final state = await _setup(tester);
      state.position(121);
      tester.view.physicalSize = const Size(390, 844);
      await tester.pumpWidget(_app(state, reduced: true));
      await tester.pumpAndSettle();
      await tapAndSettle(tester, find.text('Plan trip'));
      await tapAndSettle(
        tester,
        find.bySemanticsLabel(RegExp('Change starting point')),
      );
      await tapAndSettle(tester, find.text('Makati CBD'));
      expect(state.routeService.requests, isEmpty);
      await tapAndSettle(
        tester,
        find.bySemanticsLabel(RegExp('Change destination')),
      );
      await tapAndSettle(tester, find.text('Quezon Memorial Circle'));
      expect(state.routeService.origins.single.name, 'Makati CBD');
      expect(state.navigation.plan!.destination.name, 'Quezon Memorial Circle');
      expect(find.text('Finding routes'), findsOneWidget);
      expect(find.text('View on map'), findsNothing);
      final charger = _option(
        'Top up',
        estimated: false,
        stops: [
          ChargingStop(
            station: state.stations.first,
            kmFromPrevious: 0.25,
            arriveBattery: 30,
            chargeToPct: 80,
            chargeMinutes: 20,
          ),
        ],
      );
      state.routeService.requests.single.complete([
        _option('Direct', estimated: false),
        charger,
      ]);
      await tester.pumpAndSettle();
      await tapAndSettle(tester, find.text('Top up'));
      expect(find.text('15 min driving · 20 min charging'), findsOneWidget);
      expect(find.text('5.0 km by road · 35 min total'), findsOneWidget);
      expect(find.textContaining('250 m from the start'), findsOneWidget);
      expect(
        find.textContaining('4.8 km from the previous stop'),
        findsOneWidget,
      );
      await tester.ensureVisible(find.text('Hide'));
      await tester.pumpAndSettle();
      await tapAndSettle(tester, find.text('Hide'));
      expect(find.textContaining('250 m from the start'), findsNothing);
      await tapAndSettle(tester, find.text('Show'));
      expect(find.text('Suggested charging stop'), findsOneWidget);
      await tapAndSettle(tester, find.text('View on map'));
      expect(_map(tester).selectedRoute, 1);
      expect(state.navigation.option, same(charger));
      expect(find.text('Use Current Location'), findsOneWidget);
      expect(find.text('Start Navigation'), findsNothing);
      await tapAndSettle(tester, find.text('Trip details'));
      expect(find.text('Suggested charging stop'), findsOneWidget);
      expect(state.routeService.requests, hasLength(1));
      await tapAndSettle(tester, find.text('Use current location'));
      expect(state.routeService.origins.last, same(state.location));
      expect(state.navigation.plan!.customOrigin, isNull);
      expect(state.routeService.requests, hasLength(2));
      state.routeService.requests.last.complete([
        _option('From here', estimated: false),
      ]);
      await tester.pumpAndSettle();
      await tapAndSettle(tester, find.text('View on map'));
      expect(state.navigation.phase, TripPhase.preview);
      await tapAndSettle(tester, find.text('Start Navigation'));
      expect(state.navigation.phase, TripPhase.live);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: mobile,
  );

  testWidgets('map picking returns to the planner on confirm and cancel', (
    tester,
  ) async {
    final state = await _setup(tester);
    await tester.pumpWidget(_app(state));
    await tester.pumpAndSettle();
    await tapAndSettle(tester, find.text('Plan trip'));
    await tapAndSettle(
      tester,
      find.bySemanticsLabel(RegExp('Change starting point')),
    );
    await tapAndSettle(tester, find.text('Choose on map'));
    const pin = Place('Departure pin', 14.56, 121.06);
    _map(tester).onPick!(pin);
    await tester.pumpAndSettle();
    await tapAndSettle(tester, find.text('Set starting point'));
    expect(find.text('Departure pin'), findsOneWidget);
    expect(state.routeService.requests, isEmpty);
    await tapAndSettle(
      tester,
      find.bySemanticsLabel(RegExp('Change destination')),
    );
    await tapAndSettle(tester, find.text('Choose on map'));
    _map(tester).onPick!(_destination);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Set destination'));
    await tester.pump();
    state.routeService.requests.single.complete([_option('Via pin')]);
    await tester.pumpAndSettle();
    expect(find.text('View on map'), findsOneWidget);
    expect(state.navigation.plan!.origin.lat, pin.lat);
    expect(state.navigation.plan!.destination.lng, _destination.lng);
    final plan = state.navigation.plan;
    await tapAndSettle(
      tester,
      find.bySemanticsLabel(RegExp('Change starting point')),
    );
    await tapAndSettle(tester, find.text('Choose on map'));
    await tapAndSettle(tester, find.text('Cancel'));
    expect(find.text('View on map'), findsOneWidget);
    expect(state.navigation.plan, same(plan));
    expect(state.routeService.requests, hasLength(1));
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: mobile);

  testWidgets('abandoning a draft does not change the next quick route', (
    tester,
  ) async {
    final state = await _setup(tester);
    await tester.pumpWidget(_app(state, reduced: true));
    await tester.pumpAndSettle();
    await tapAndSettle(tester, find.text('Plan trip'));
    await tapAndSettle(
      tester,
      find.bySemanticsLabel(RegExp('Change starting point')),
    );
    await tapAndSettle(tester, find.text('Makati CBD'));
    expect(state.navigation.customOrigin!.name, 'Makati CBD');
    await tapAndSettle(tester, find.bySemanticsLabel('Back'));
    expect(state.navigation.customOrigin, isNull);
    await tapAndSettle(tester, find.text('Where to?'));
    await tapAndSettle(tester, find.text('Quezon Memorial Circle'));
    expect(state.routeService.origins.single, _origin);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'battery edits recalculate the same trip and returning never resubmits',
    (tester) async {
      final state = await _setup(tester);
      await _preview(tester, state, reduced: true);
      await tapAndSettle(tester, find.text('Trip details'));
      await tapAndSettle(tester, find.text('Edit battery'));
      expect(find.byType(Slider), findsNWidgets(3));
      tester.widget<Slider>(find.byType(Slider).first).onChanged!(42);
      tester.widget<Slider>(find.byType(Slider).at(1)).onChanged!(15);
      await tester.pump(const Duration(milliseconds: 400));
      await tapAndSettle(tester, find.bySemanticsLabel('Close'));
      expect(state.routeService.batteryLevels.last, 42);
      expect(state.navigation.plan!.reservePct, 15);
      expect(state.navigation.plan!.destination, _destination);
      expect(find.text('View on map'), findsNothing);
      state.routeService.requests.last.complete([_option('Revised')]);
      await tester.pumpAndSettle();
      await tapAndSettle(tester, find.text('View on map'));
      expect(find.text('Revised'), findsOneWidget);
      expect(state.routeService.requests, hasLength(2));
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'a compact map opens trip details without a vehicle or a GPS fix',
    (tester) async {
      final state = await _setup(tester);
      tester.view.physicalSize = const Size(320, 640);
      final user = state.me;
      final previous = user.vehicle;
      addTearDown(() => user.vehicle = previous);
      user.vehicle = null;
      await _preview(tester, state, reduced: true);
      await tapAndSettle(tester, find.bySemanticsLabel('Trip details'));
      expect(find.text('Trip overview'), findsOneWidget);
      expect(find.textContaining('Using a reference point'), findsOneWidget);
      expect(find.text('Edit battery'), findsNothing);
      expect(find.textContaining('left on arrival'), findsNothing);
      expect(find.textContaining('Feasible'), findsNothing);
      expect(find.textContaining('5.0 km (estimated)'), findsOneWidget);
      await tapAndSettle(tester, find.text('View on map'));
      expect(find.text('Getting location…'), findsOneWidget);
      expect(state.routeService.requests, hasLength(1));
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'the list menu reviews the map selection and respects a moved GPS start',
    (tester) async {
      final state = await _setup(tester);
      state.position(121);
      state.requestRoute(_destination);
      await tester.pumpWidget(_app(state, reduced: true));
      state.routeService.requests.single.complete([
        _option('First', estimated: false),
        _option('Second', estimated: false, feasible: false),
      ]);
      await tester.pumpAndSettle();
      await tapAndSettle(tester, find.text('Second'));
      await tapAndSettle(tester, find.bySemanticsLabel('Map options'));
      await tapAndSettle(tester, find.text('Trip check (list view)'));
      expect(
        find.text('Outside your battery or reserve limits'),
        findsOneWidget,
      );
      expect(find.text('Feasible without charging'), findsNothing);
      expect(state.routeService.requests, hasLength(1));
      state.position(121.04);
      await tester.pumpAndSettle();
      expect(find.text('View on map'), findsNothing);
      await tapAndSettle(tester, find.text('Refresh route'));
      expect(state.routeService.origins.last.lng, 121.04);
      state.routeService.requests.last.complete([]);
      await tester.pumpAndSettle();
      expect(find.text('No routes found for this trip.'), findsOneWidget);
      await tapAndSettle(tester, find.text('Retry'));
      state.routeService.requests.last.complete([
        _option('Updated', estimated: false),
      ]);
      await tester.pumpAndSettle();
      await tapAndSettle(tester, find.text('View on map'));
      expect(state.routeService.requests, hasLength(3));
      expect(find.text('Updated'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'compact route preview keeps endpoints and trip review reachable with three options',
    (tester) async {
      final state = await _setup(tester);
      tester.view.physicalSize = const Size(320, 640);
      state.requestRoute(_destination);
      await tester.pumpWidget(_app(state, reduced: true));
      state.routeService.requests.single.complete([
        for (var i = 0; i < 3; i++)
          _option(
            'Option ${i + 1}',
            stops: [
              for (var j = 0; j < 2; j++)
                ChargingStop(
                  station: state.stations[i + j],
                  kmFromPrevious: 1.5,
                  arriveBattery: 35,
                  chargeToPct: 80,
                  chargeMinutes: 15,
                ),
            ],
          ),
      ]);
      await tester.pumpAndSettle();
      expect(
        find.bySemanticsLabel('Clear route').hitTestable(),
        findsOneWidget,
      );
      await tapAndSettle(tester, find.bySemanticsLabel('Trip details'));
      await tester.scrollUntilVisible(find.text('Option 3'), 240);
      await tester.pumpAndSettle();
      await tapAndSettle(tester, find.text('Option 3'));
      expect(find.text('Charging stop 2 of 2'), findsOneWidget);
      expect(
        find.textContaining('2.0 km from the previous stop'),
        findsOneWidget,
      );
      await tapAndSettle(tester, find.text('View on map'));
      expect(_map(tester).selectedRoute, 2);
      expect(find.text('Option 3').hitTestable(), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'station suggestions respect reserve, outages and the selected vehicle plug',
    (tester) async {
      final state = await _setup(tester);
      state.position(121);
      state.setVehicle(
        state.vehicleCatalog.firstWhere((v) => v.model == 'Sealion 6 DM-i'),
      );
      state.setBattery(14);
      state.setChargingPrefs(reservePct: 10);
      state.stations.retainWhere((s) => s.id == 's1');
      final station = state.stations.single;
      await tester.pumpWidget(
        _app(
          state,
          reduced: true,
          screen: const SingleChildScrollView(child: StationsList()),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('Charge before returning'), findsOneWidget);
      expect(find.text('22 kW'), findsOneWidget);
      expect(find.text('60 kW'), findsNothing);
      state.setBattery(10);
      await tester.pumpAndSettle();
      expect(find.textContaining('keeping your 10% reserve'), findsOneWidget);
      state.setBattery(22);
      await tester.pumpAndSettle();
      expect(state.recommendation!.options.single.station, station);
      state.reportStatus(station, working: false);
      await tester.pumpAndSettle();
      expect(find.text(station.name), findsNothing);
      await tapAndSettle(tester, find.text('All stations'));
      expect(find.text(station.name), findsOneWidget);
      expect(find.textContaining('Reported not working'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: mobile,
  );

  testWidgets(
    'round trip labels a reserve shortfall separately from electric exhaustion',
    (tester) async {
      final state = await _setup(tester);
      state.position(121);
      state.setVehicle(
        state.vehicleCatalog.firstWhere((v) => v.model == 'Sealion 6 DM-i'),
      );
      state.setBattery(14);
      state.setChargingPrefs(reservePct: 10);
      await tester.pumpWidget(
        _app(state, reduced: true, screen: const RangeCheckScreen()),
      );
      await tester.pumpAndSettle();
      await tapAndSettle(tester, find.text('Choose a destination'));
      await tapAndSettle(tester, find.text('Makati CBD'));
      expect(find.text('Round trip would use your reserve'), findsOneWidget);
      state.setBattery(4);
      await tester.pumpAndSettle();
      expect(find.text('Not on electricity alone'), findsOneWidget);
      state.setBattery(22);
      await tester.pumpAndSettle();
      expect(find.text('You can get there and back'), findsOneWidget);
      expect(state.routeService.requests, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: mobile,
  );

  testWidgets(
    'onward advice follows the selected route without changing a manual choice',
    (tester) async {
      final state = await _setup(tester);
      state.position(121);
      state.setVehicle(
        const Vehicle(
          brand: 'Test',
          model: 'Electric',
          type: VehicleType.bev,
          connectors: [ConnectorType.type2],
          batteryKwh: 20,
          kwhPerKm: 0.2,
        ),
      );
      state.setChargingPrefs(reservePct: 10);
      state.setBattery(51);
      state.stations.retainWhere((s) => s.id == 's1');
      final station = state.stations.single;
      final direct = RouteOption(
        label: 'Direct',
        points: const [_origin, _destination],
        estimated: false,
        km: 40,
        driveMinutes: 45,
        feasible: true,
        batteryOnArrival: 11,
      );
      final via = RouteOption(
        label: 'Top up',
        points: const [_origin, _destination],
        estimated: false,
        km: 40,
        driveMinutes: 48,
        feasible: true,
        stops: [ChargingStop.planned(state.me.vehicle!, station, 30, 21, 80)],
        batteryOnArrival: 70,
      );
      state.requestRoute(_destination);
      await tester.pumpWidget(_app(state, reduced: true));
      state.routeService.requests.single.complete([direct, via]);
      await tester.pumpAndSettle();
      expect(_map(tester).selectedRoute, 1);
      expect(find.text('Keeps the return reserve'), findsOneWidget);
      await tapAndSettle(tester, find.text('Trip details'));
      expect(
        find.textContaining('30% left after the same distance back'),
        findsOneWidget,
      );
      await tapAndSettle(tester, find.text('Direct'));
      expect(
        find.textContaining('leave the destination with at least 50%'),
        findsOneWidget,
      );
      expect(
        find.textContaining('No listed compatible charger'),
        findsOneWidget,
      );
      await tapAndSettle(tester, find.text('View on map'));
      expect(_map(tester).selectedRoute, 0);
      expect(
        find.textContaining('Consider charging before arrival'),
        findsOneWidget,
      );
      expect(state.navigation.canStart, isTrue);
      expect(state.navigation.comparison!.recommended, via);
      expect(state.routeService.requests, hasLength(1));
      await tapAndSettle(tester, find.text('Start Navigation'));
      expect(state.navigation.option, direct);
      expect(state.batteryPct, 51);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: mobile,
  );

  testWidgets(
    'map, list and live guidance agree on the recommended road and a manual selection',
    (tester) async {
      final state = await _setup(tester);
      state.position(_origin.lng);
      state.requestRoute(_destination);
      await tester.pumpWidget(_app(state, reduced: true));
      final direct = _option(
        'Direct',
        estimated: false,
        steps: const [
          RouteStep(text: 'Take the main road', atKm: 1, type: 'turn'),
        ],
      );
      final faster = _option(
        'Alternative 1',
        estimated: false,
        driveMinutes: 12,
        points: const [_origin, Place('', 14.57, 121.02), _destination],
      );
      state.routeService.requests.single.complete([direct, faster]);
      await tester.pumpAndSettle();
      expect(_map(tester).selectedRoute, 1);
      expect(find.text('Fastest total time'), findsOneWidget);
      expect(find.textContaining('+3 min vs recommended'), findsOneWidget);
      expect(find.text('Recommended'), findsOneWidget);
      await tapAndSettle(tester, find.text('Trip details'));
      expect(find.text('Fastest total time'), findsOneWidget);
      await tapAndSettle(tester, find.text('Direct'));
      await tapAndSettle(tester, find.text('View on map'));
      expect(_map(tester).selectedRoute, 0);
      expect(state.navigation.comparison!.recommended, faster);
      expect(_map(tester).onSelectRoute, isNotNull);
      final staleTap = _map(tester).onSelectRoute!;
      await tapAndSettle(tester, find.text('Start Navigation'));
      expect(_map(tester).onSelectRoute, isNull);
      staleTap(1);
      await tester.pump();
      expect(state.navigation.option, direct);
      expect(find.text('1.0 km · Take the main road'), findsOneWidget);
      expect(state.routeService.requests, hasLength(1));
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: mobile,
  );

  testWidgets(
    'manual route follows its geometry after reordering and resets if infeasible',
    (tester) async {
      final state = await _setup(tester);
      final session = state.navigation;
      const bend = [_origin, Place('', 14.57, 121.02), _destination];
      final direct = _option('Direct', estimated: false);
      session.open(_destination);
      state.routeService.requests.single.complete([
        direct,
        _option(
          'Alternative 1',
          estimated: false,
          driveMinutes: 18,
          points: bend,
        ),
      ]);
      await tester.pump();
      session.select(1);
      state.setBattery(52);
      state.setBattery(51);
      await tester.pump(const Duration(milliseconds: 400));
      final renamed = _option(
        'Alternative 2',
        estimated: false,
        driveMinutes: 22,
        points: bend,
      );
      state.routeService.requests.last.complete([renamed, direct]);
      await tester.pump();
      expect(session.option, renamed);
      expect(session.comparison!.recommended, direct);
      session.retry();
      state.routeService.requests.last.complete([
        _option(
          'Alternative 2',
          estimated: false,
          feasible: false,
          points: bend,
        ),
        direct,
      ]);
      await tester.pump();
      expect(session.option, direct);
      expect(session.selected, 1);
    },
  );

  testWidgets(
    'schematic lines select only a distinct alternative and pins take priority',
    (tester) async {
      final state = await _setup(tester);
      final hits = <int>[];
      final pins = <Place>[];
      Widget map({bool picking = false}) => _app(
        state,
        reduced: true,
        screen: EvMapView(
          origin: _origin,
          markers: const [],
          routes: const [
            [_origin, _destination],
            [_origin, Place('', 14.57, 121.025), _destination],
          ],
          onSelectRoute: hits.add,
          onPick: picking ? pins.add : null,
        ),
      );
      await tester.pumpWidget(map());
      final here = tester.getCenter(
        find.byWidgetPredicate(
          (w) => w is Semantics && w.properties.label == 'Your position',
        ),
      );
      final alternative = here + const Offset(70, -57);
      await tester.tapAt(here + const Offset(70, 0));
      await tester.tapAt(here + const Offset(0, 90));
      expect(hits, isEmpty);
      await tester.tapAt(alternative);
      expect(hits, [1]);
      await tester.pumpWidget(map(picking: true));
      await tester.tapAt(alternative);
      expect(hits, [1]);
      expect(pins.single.lat, closeTo(14.57, 0.001));
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'trip review shows compatible AC power, usable range and next-leg target',
    (tester) async {
      final state = await _setup(tester);
      tester.view.physicalSize = const Size(390, 844);
      final vehicle = state.vehicleCatalog.firstWhere(
        (v) => v.name == 'BYD Sealion 6 DM-i',
      );
      state.setVehicle(vehicle);
      state.setBattery(55);
      state.setChargingPrefs(reservePct: 10);
      state.requestRoute(_destination);
      await tester.pumpWidget(_app(state, reduced: true));
      final station = state.stations.firstWhere((s) => s.id == 's2');
      state.routeService.requests.single.complete([
        RouteOption(
          label: 'Via BGC',
          points: const [_origin, _destination],
          km: 60,
          driveMinutes: 90,
          feasible: true,
          stops: [ChargingStop.planned(vehicle, station, 20, 34.2, 80)],
          batteryOnArrival: 38.46,
        ),
      ]);
      await tester.pumpAndSettle();
      await tapAndSettle(tester, find.text('Trip details'));
      expect(
        find.textContaining('43 km before the 10% reserve'),
        findsOneWidget,
      );
      expect(find.textContaining('Type 2 · 7 kW'), findsOneWidget);
      expect(find.textContaining('Queue time excluded'), findsOneWidget);
      expect(find.textContaining('120 kW'), findsNothing);
      expect(find.textContaining('Leave with at least 52%'), findsOneWidget);
      expect(find.textContaining('38% left on arrival'), findsOneWidget);
      expect(find.textContaining('Electric return estimate'), findsOneWidget);
      expect(find.textContaining('from the destination ·'), findsOneWidget);
      expect(
        find.textContaining('11.4 kWh estimated for driving'),
        findsOneWidget,
      );
      await tapAndSettle(tester, find.text('View on map'));
      expect(state.routeService.requests, hasLength(1));
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: mobile,
  );

  testWidgets(
    'trip review rounds up a shortfall and keeps an unsafe BEV start disabled',
    (tester) async {
      final state = await _setup(tester);
      state.setVehicle(
        state.vehicleCatalog.firstWhere((v) => v.name == 'BYD Atto 3'),
      );
      state.setBattery(30);
      state.setChargingPrefs(reservePct: 10);
      state.requestRoute(_destination);
      await tester.pumpWidget(_app(state, reduced: true));
      state.routeService.requests.single.complete([
        RouteOption(
          label: 'Direct',
          points: const [_origin, _destination],
          km: 80,
          driveMinutes: 90,
          feasible: false,
          batteryOnArrival: 9.37,
        ),
      ]);
      await tester.pumpAndSettle();
      await tapAndSettle(tester, find.text('Trip details'));
      expect(find.textContaining('Start with at least 31%'), findsOneWidget);
      expect(find.textContaining('Return estimate'), findsNothing);
      await tapAndSettle(tester, find.text('View on map'));
      final button = find.widgetWithText(AppButton, 'Insufficient range');
      expect(tester.widget<AppButton>(button).onTap, isNull);
      await tapAndSettle(tester, find.bySemanticsLabel('Map options'));
      expect(find.text('Simulate drive'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('Trip Check retries independently of a live route', (
    tester,
  ) async {
    final state = await _setup(tester);
    state.position(121);
    state.navigation.open(_destination);
    state.routeService.requests.single.complete([
      _option('Live', estimated: false),
    ]);
    await tester.pump();
    state.navigation.start(simulate: false);
    await tester.pumpWidget(
      _app(state, screen: const TripCheckScreen(), reduced: true),
    );
    await tester.tap(find.text('Choose a destination').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text(SeedData.places.first.name));
    await tester.pumpAndSettle();
    state.routeService.requests.last.completeError(
      StateError('routing failed'),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Retry'));
    await tester.pump();
    state.routeService.requests.last.complete([_option('Recovered')]);
    await tester.pumpAndSettle();
    expect(find.text('Feasible without charging'), findsOneWidget);
    expect(state.navigation.option!.label, 'Live');
    expect(state.navigation.phase, TripPhase.live);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('navigation distances use meters below 1 km and keep longer units', () {
    expect(navigationDistance(0), '0 m');
    expect(navigationDistance(0.0003), '<1 m');
    expect(navigationDistance(0.04), '40 m');
    expect(navigationDistance(0.15), '150 m');
    expect(navigationDistance(0.999), '999 m');
    expect(navigationDistance(0.9999), '1.0 km');
    expect(navigationDistance(1), '1.0 km');
    expect(navigationDistance(12.7), '13 km');
  });

  testWidgets(
    'the map keeps one set of shortcuts and selects a charger or service on demand',
    (tester) async {
      final state = await _setup(tester);
      tester.view.physicalSize = const Size(390, 844);
      await tester.pumpWidget(routeWithInsets(state, reduced: false));
      await tester.pumpAndSettle();
      final menu = find.bySemanticsLabel('Map options');
      expect(find.text('Where to?').hitTestable(), findsOneWidget);
      expect(find.text('Plan trip').hitTestable(), findsOneWidget);
      expect(find.text('Charge now'), findsNothing);
      expect(find.textContaining('fit your connector'), findsNothing);
      expect(find.text('km range'), findsNothing);
      expect(find.textContaining('% · '), findsOneWidget);
      expect(tester.getSize(menu).shortestSide, greaterThanOrEqualTo(44));
      expect(
        _map(tester).visibleMap(tester.getSize(find.byType(EvMapView))).height,
        greaterThan(400),
      );
      await tapAndSettle(tester, menu);
      for (final label in [
        'Charge now',
        'Station list',
        'Nearest service',
        'Report station',
        'Round-trip range check',
        'Show all stations',
      ]) {
        expect(find.text(label).hitTestable(), findsOneWidget);
      }
      await tapAndSettle(tester, find.text('Station list'));
      expect(find.text('Charging stations'), findsOneWidget);
      expect(find.textContaining('fit your connector'), findsOneWidget);
      await tapAndSettle(tester, find.bySemanticsLabel('Close'));
      await tapAndSettle(tester, menu);
      await tapAndSettle(tester, find.text('Report station'));
      expect(find.text('Report on which station?'), findsOneWidget);
      await tapAndSettle(tester, find.bySemanticsLabel('Close'));
      expect(state.routeService.requests, isEmpty);
      await tapAndSettle(tester, menu);
      await tester.tap(find.text('Charge now'));
      await tester.pump();
      expect(
        state.routeService.destinations.single.name,
        state.recommendation!.options.first.station.name,
      );
      state.routeService.requests.single.complete([_option('Direct')]);
      await tester.pumpAndSettle();
      await tapAndSettle(tester, find.bySemanticsLabel('Clear route'));
      await tapAndSettle(tester, menu);
      await tester.tap(find.text('Nearest service'));
      await tester.pump();
      expect(state.routeService.requests, hasLength(2));
      expect(
        state.directory.map((p) => p.name),
        contains(state.routeService.destinations.last.name),
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: mobile,
  );

  testWidgets(
    'guests without a vehicle can browse stations without member or vehicle actions',
    (tester) async {
      final state = await _setup(tester);
      state.signIn(
        state.demoAccounts.firstWhere(
          (user) => user.role == PlatformRole.guest,
        ),
      );
      tester.view.physicalSize = const Size(320, 568);
      await tester.pumpWidget(routeWithInsets(state));
      await tester.pumpAndSettle();
      expect(
        find.bySemanticsLabel(RegExp('Change battery level')),
        findsNothing,
      );
      expect(find.text('Where to?').hitTestable(), findsOneWidget);
      expect(find.text('Plan trip').hitTestable(), findsOneWidget);
      await tapAndSettle(tester, find.bySemanticsLabel('Map options'));
      expect(find.text('Report station'), findsNothing);
      expect(find.text('Charge now'), findsNothing);
      expect(find.text('Round-trip range check'), findsNothing);
      expect(find.text('Show all stations'), findsNothing);
      expect(find.text('Nearest service').hitTestable(), findsOneWidget);
      await tapAndSettle(tester, find.text('Station list'));
      expect(find.byType(StationsList), findsOneWidget);
      expect(find.textContaining('Add a vehicle in Profile'), findsOneWidget);
      expect(state.routeService.requests, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: mobile,
  );

  testWidgets(
    'the compact glass menu scrolls with large text and reduced motion',
    (tester) async {
      final state = await _setup(tester);
      tester.view.physicalSize = const Size(568, 320);
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpWidget(routeWithInsets(state));
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('Map options'));
      await tester.pump();
      final range = find.text('Round-trip range check');
      await tester.ensureVisible(range);
      await tester.pumpAndSettle();
      expect(range.hitTestable(), findsOneWidget);
      await tapAndSettle(tester, range);
      expect(find.byType(RangeCheckScreen), findsOneWidget);
      expect(state.routeService.requests, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: mobile,
  );

  testWidgets('map options stay visible and actionable at the left edge', (
    tester,
  ) async {
    final state = await _setup(tester);
    tester.view.physicalSize = const Size(375, 812);
    await tester.pumpWidget(_app(state));
    await tester.tap(find.bySemanticsLabel('Map options'));
    await tester.pumpAndSettle();
    expect(find.text('Station list').hitTestable(), findsOneWidget);
    await tester.tap(find.text('Show all stations'));
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('Map options'));
    await tester.pumpAndSettle();
    expect(find.text('Compatible stations only').hitTestable(), findsOneWidget);
    await tester.tapAt(const Offset(360, 410));
    await tester.pumpAndSettle();
    expect(find.text('Station list'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: mobile);

  testWidgets(
    'navigation follows each maneuver and shows meters up to arrival',
    (tester) async {
      final state = await _setup(tester);
      const turns = {
        'left': Icons.turn_left_rounded,
        'right': Icons.turn_right_rounded,
        'slight left': Icons.turn_slight_left_rounded,
        'slight right': Icons.turn_slight_right_rounded,
        'sharp left': Icons.turn_sharp_left_rounded,
        'sharp right': Icons.turn_sharp_right_rounded,
        'straight': Icons.straight_rounded,
        'uturn': Icons.u_turn_left_rounded,
      };
      await _preview(
        tester,
        state,
        live: true,
        reduced: true,
        steps: [
          for (final (i, modifier) in turns.keys.indexed)
            RouteStep(
              text: modifier,
              atKm: i * 0.1 + 0.04,
              type: 'turn',
              modifier: modifier,
            ),
          const RouteStep(text: 'Continue', atKm: 1.2),
          const RouteStep(
            text: 'Destination',
            atKm: 5,
            type: 'arrive',
            modifier: 'left',
          ),
        ],
      );
      await tester.tap(find.text('Start Navigation'));
      await tester.pumpAndSettle();
      for (final (i, turn) in turns.entries.indexed) {
        state.position(_origin.lng + i * 0.001);
        await tester.pump();
        expect(find.text('40 m · ${turn.key}'), findsOneWidget);
        expect(find.byIcon(turn.value), findsOneWidget);
      }
      state.position(121.008);
      await tester.pump();
      expect(find.text('400 m · Continue'), findsOneWidget);
      expect(find.byIcon(Icons.u_turn_left_rounded), findsNothing);
      expect(_cue('map'), findsOneWidget);
      state.position(121.0496);
      await tester.pump();
      expect(find.text('40 m · Destination'), findsOneWidget);
      expect(find.text('40 m'), findsOneWidget);
      expect(find.byIcon(Icons.turn_left_rounded), findsNothing);
      expect(_cue('flag'), findsOneWidget);
      state.position(_destination.lng);
      await tester.pump();
      expect(find.text('You have arrived'), findsOneWidget);
      expect(_cue('check'), findsOneWidget);
      expect(find.text('0 m'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: mobile,
  );

  testWidgets('a turn before a charger takes priority until the stop is next', (
    tester,
  ) async {
    final state = await _setup(tester);
    state.position(_origin.lng);
    state.requestRoute(_destination);
    await tester.pumpWidget(_app(state));
    state.routeService.requests.single.complete([
      _option(
        'Via charger',
        estimated: false,
        steps: const [
          RouteStep(text: 'Turn left', atKm: 0.04, modifier: 'left'),
        ],
        stops: [
          ChargingStop(
            station: state.stations.first,
            kmFromPrevious: 0.25,
            arriveBattery: 30,
            chargeToPct: 80,
            chargeMinutes: 20,
          ),
        ],
      ),
    ]);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Start Navigation'));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.turn_left_rounded), findsOneWidget);
    expect(find.textContaining('Charging stop in 250 m'), findsOneWidget);
    state.position(121.001);
    await tester.pumpAndSettle();
    expect(find.text('Charging stop in 150 m'), findsOneWidget);
    expect(_cue('charging'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'latest route wins when the same trip is reopened during loading',
    (tester) async {
      final state = await _setup(tester);
      state.requestRoute(_destination);
      await tester.pumpWidget(_app(state, reduced: true));
      await tester.pumpAndSettle();
      expect(find.text('Finding routes'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      final map = tester.state<EvMapViewState>(find.byType(EvMapView));
      await tester.tap(find.bySemanticsLabel('Clear route'));
      await tester.pumpAndSettle();
      expect(find.text('Where to?'), findsOneWidget);
      state.requestRoute(_destination);
      await tester.pumpAndSettle();
      final requests = state.routeService.requests;
      expect(requests, hasLength(2));
      requests.last.complete([_option('Direct'), _option('Alternative')]);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Alternative'));
      await tester.pumpAndSettle();
      requests.first.complete([_option('Old route')]);
      await tester.pumpAndSettle();
      expect(_map(tester).selectedRoute, 1);
      expect(_map(tester).routes, hasLength(2));
      expect(find.text('Old route'), findsNothing);
      expect(tester.state<EvMapViewState>(find.byType(EvMapView)), same(map));
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'zero-distance simulation arrives on its first frame with or without motion',
    (tester) async {
      final state = await _setup(tester);
      state.requestRoute(_origin);
      await tester.pumpWidget(_app(state));
      state.routeService.requests.single.complete([
        RouteOption(
          label: 'Already here',
          points: const [_origin, _origin],
          km: 0,
          driveMinutes: 0,
          feasible: true,
          batteryOnArrival: state.routeService.batteryLevels.single,
        ),
      ]);
      await tester.pumpAndSettle();
      for (final reduced in [false, true]) {
        await tester.pumpWidget(_app(state, reduced: reduced));
        await tapSimulation(tester);
        await tester.pump();
        expect(_map(tester).progress, 1);
        await tester.pumpAndSettle();
        expect(find.text('You have arrived'), findsOneWidget);
        expect(find.text('Simulated'), findsOneWidget);
        expect(find.text('0 m'), findsOneWidget);
        expect(
          tester
              .widget<LinearProgressIndicator>(
                find.byType(LinearProgressIndicator),
              )
              .value,
          1,
        );
        await tapAndSettle(tester, find.text('End route'));
        expect(state.navigation.phase, TripPhase.preview);
        expect(_map(tester).progress, isNull);
      }
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: mobile,
  );

  testWidgets(
    'simulation follows a positive-distance loop back to its origin',
    (tester) async {
      final state = await _setup(tester);
      state.requestRoute(_origin);
      await tester.pumpWidget(_app(state));
      state.routeService.requests.single.complete([
        _option('Loop', points: const [_origin, _destination, _origin]),
      ]);
      await tester.pumpAndSettle();
      await tapSimulation(tester);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(_map(tester).progress, closeTo(1 / 26, 0.001));
      expect(find.text('You have arrived'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'simulation pauses offscreen and with reduced motion, and restarts at zero',
    (tester) async {
      final state = await _setup(tester);
      await _preview(tester, state);
      final previewInset = _map(tester).bottomInset;
      await tapSimulation(tester);
      await tester.pump();
      await tester.pump(const Duration(seconds: 4));
      await tester.pump();
      final progress = _map(tester).progress!;
      expect(progress, closeTo(4 / 26, 0.01));
      expect(_map(tester).bottomInset, isNot(previewInset));
      expect(find.text('Simulated'), findsOneWidget);
      await tester.pumpWidget(_app(state, visible: false));
      await tester.pump(const Duration(seconds: 30));
      await tester.pumpWidget(_app(state));
      expect(_map(tester).progress, progress);
      await tester.pump(const Duration(seconds: 1));
      final resumed = _map(tester).progress!;
      expect(resumed, greaterThan(progress));
      await tester.pumpWidget(_app(state, reduced: true));
      await tester.pump(const Duration(seconds: 30));
      expect(_map(tester).progress, resumed);
      await tester.tap(find.text('End route'));
      await tester.pumpAndSettle();
      expect(_map(tester).progress, isNull);
      await tapSimulation(tester);
      await tester.pumpAndSettle();
      expect(_map(tester).progress, 0);
      expect(find.text('You have arrived'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: mobile,
  );

  testWidgets('iOS Reduce Motion alone pauses and resumes a simulated drive', (
    tester,
  ) async {
    final dispatcher = tester.platformDispatcher;
    addTearDown(dispatcher.clearAccessibilityFeaturesTestValue);
    dispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(
      reduceMotion: true,
    );
    final state = await _setup(tester);
    await _preview(tester, state);
    await tapSimulation(tester);
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    expect(_map(tester).progress, 0);

    dispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures();
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    final progress = _map(tester).progress!;
    expect(progress, greaterThan(0));

    dispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(
      reduceMotion: true,
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 30));
    expect(_map(tester).progress, progress);
    await tester.tap(find.text('End route'));
    await tester.pumpAndSettle();
    expect(_map(tester).progress, isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: const TargetPlatformVariant({TargetPlatform.iOS}));

  testWidgets(
    'live progress follows GPS immediately even with reduced motion',
    (tester) async {
      final state = await _setup(tester);
      await _preview(tester, state, live: true, reduced: true);
      await tester.tap(find.text('Start Navigation'));
      await tester.pumpAndSettle();
      expect(find.text('Simulated'), findsNothing);
      state.position(121.025);
      await tester.pump();
      expect(_map(tester).progress, closeTo(0.5, 0.001));
      state.position(121.02);
      await tester.pump(const Duration(seconds: 3));
      expect(_map(tester).progress, closeTo(0.5, 0.001));
      state.position(_destination.lng);
      await tester.pump();
      expect(find.text('You have arrived'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'rapid route selection cannot activate an infeasible electric trip',
    (tester) async {
      final state = await _setup(tester);
      state.requestRoute(_destination);
      await tester.pumpWidget(_app(state));
      state.routeService.requests.single.complete([
        _option('Feasible'),
        _option('Too far', feasible: false),
      ]);
      await tester.pumpAndSettle();
      for (final label in ['Too far', 'Feasible', 'Too far']) {
        await tester.tap(find.text(label));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 30));
      }
      expect(_map(tester).selectedRoute, 1);
      final start = find.widgetWithText(AppButton, 'Insufficient range');
      expect(tester.widget<AppButton>(start).onTap, isNull);
      await tester.tap(start);
      await tester.pumpAndSettle();
      expect(_map(tester).progress, isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'route results fit the final panel and Start works during expansion',
    (tester) async {
      final state = await _setup(tester);
      state.position(_origin.lng);
      state.requestRoute(_destination);
      await tester.pumpWidget(_app(state));
      await tester.pump();
      // Settle the panel without waiting for the indeterminate spinner.
      await tester.pump(AppMotion.slow);
      await tester.pump();
      final loading = _map(tester).bottomInset;
      final map = tester.state<EvMapViewState>(find.byType(EvMapView));
      final clear = find.bySemanticsLabel('Clear route');
      final button = tester.element(clear);
      final initialY = tester.getCenter(clear).dy;
      state.routeService.requests.single.complete([
        _option('Direct', estimated: false),
      ]);
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      final target = _map(tester).bottomInset;
      expect(target, greaterThan(loading));
      expect(tester.element(clear.hitTestable()), same(button));
      expect(
        initialY - tester.getCenter(clear).dy,
        inExclusiveRange(0, target - loading),
      );
      expect(find.text('Finding routes'), findsOneWidget);
      expect(find.semantics.byLabel('Finding routes'), findsNothing);
      expect(find.text('Start Navigation').hitTestable(), findsOneWidget);
      await tester.tap(find.text('Start Navigation'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));
      expect(_map(tester).progress, isNotNull);
      expect(find.text('Start Navigation').hitTestable(), findsNothing);
      expect(find.text('End route').hitTestable(), findsOneWidget);
      await tester.tap(find.text('End route'));
      await tester.pumpAndSettle();
      expect(_map(tester).bottomInset, closeTo(target, 0.5));
      expect(find.text('Start Navigation'), findsOneWidget);
      expect(find.text('Finding routes'), findsNothing);
      expect(tester.state<EvMapViewState>(find.byType(EvMapView)), same(map));
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: mobile,
  );

  testWidgets(
    'panning during loading overrides the pending automatic camera fit',
    (tester) async {
      final state = await _setup(tester);
      state.requestRoute(_destination);
      await tester.pumpWidget(_app(state, reduced: true));
      await tester.pumpAndSettle();
      double x() => tester.getCenter(find.bySemanticsLabel('Your position')).dx;
      final initial = x();
      await tester.dragFrom(const Offset(160, 260), const Offset(100, 0));
      await tester.pumpAndSettle();
      final panned = x();
      expect(panned, greaterThan(initial));
      state.routeService.requests.single.complete([
        _option('Direct'),
        _option('Alternative'),
      ]);
      await tester.pumpAndSettle();
      expect(x(), closeTo(panned, 0.1));
      await tester.tap(find.text('Alternative'));
      await tester.pumpAndSettle();
      expect(x(), lessThan(initial));
      expect(_map(tester).selectedRoute, 1);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: mobile,
  );

  testWidgets(
    'a preview respects manual panning and refits when the screen narrows',
    (tester) async {
      final state = await _setup(tester);
      await _preview(tester, state);
      Offset position() =>
          tester.getCenter(find.bySemanticsLabel('Your position'));
      final initial = position();
      await tester.dragFrom(const Offset(200, 260), const Offset(100, 0));
      await tester.pumpAndSettle();
      final panned = position();
      expect(panned.dx, greaterThan(initial.dx));
      state.position(_origin.lng);
      await tester.pumpAndSettle();
      expect(position(), panned);
      tester.view.physicalSize = const Size(440, 1100);
      await tester.pumpAndSettle();
      expect(position().dx, closeTo(initial.dx, 0.1));
      expect(state.routeService.requests, hasLength(1));
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'a drag interrupts schematic camera motion without snapping back',
    (tester) async {
      final state = await _setup(tester);
      const map = EvMapView(origin: _origin, markers: []);
      await tester.pumpWidget(_app(state, screen: map));
      final camera = tester.state<EvMapViewState>(find.byType(EvMapView));
      Offset position() =>
          tester.getCenter(find.bySemanticsLabel('Your position'));
      final initial = position();
      camera.fitTo(const [_origin, _destination]);
      await tester.pump();
      await tester.pump(AppMotion.slow ~/ 2);
      expect(position().dx, lessThan(initial.dx));
      await tester.dragFrom(const Offset(220, 260), const Offset(70, 80));
      await tester.pump();
      final afterDrag = position();
      await tester.pump(AppMotion.slow);
      expect(position(), afterDrag);
      camera.recenter();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 45));
      await tester.pumpWidget(_app(state, screen: map, reduced: true));
      expect(position(), initial);
      await tester.pump(AppMotion.slow);
      expect(position(), initial);
    },
    variant: mobile,
  );

  testWidgets(
    'battery artwork follows the vehicle and keeps all sliders usable',
    (tester) async {
      final state = await _setup(tester);
      tester.view.physicalSize = const Size(390, 844);
      await tester.pumpWidget(_app(state));
      await tester.pumpAndSettle();
      final art = find.byType(VehicleArtwork);
      expect(art, findsNothing);
      await tester.tap(find.bySemanticsLabel(RegExp('Change battery level')));
      await tester.pumpAndSettle();
      expect(find.text('Battery level'), findsOneWidget);
      expect(find.textContaining('Default level'), findsOneWidget);
      expect(find.textContaining('Last entered'), findsNothing);
      final sliders = find.byType(Slider);
      expect(sliders, findsNWidgets(3));
      for (final name in [
        'BYD Atto 3',
        'Tesla Model 3',
        'BYD Sealion 6 DM-i',
        'Nissan Leaf',
      ]) {
        final vehicle = state.vehicleCatalog.singleWhere((v) => v.name == name);
        state.setVehicle(vehicle);
        await tester.pumpAndSettle();
        expect(tester.widget<VehicleArtwork>(art).vehicle, vehicle);
        expect(find.text(name), findsOneWidget);
        expect(
          find.textContaining('km electric'),
          vehicle.hasEngine ? findsOneWidget : findsNothing,
        );
        expect(
          tester.getBottomLeft(art).dy,
          lessThanOrEqualTo(tester.getTopLeft(sliders.first).dy),
        );
      }
      final before = state.batteryPct;
      final frame = tester.getRect(art);
      await tester.drag(sliders.first, const Offset(80, 0));
      await tester.pumpAndSettle();
      expect(state.batteryPct, greaterThan(before));
      final entered = state.batteryUpdatedAt!.toLocal();
      expect(
        find.text('Last entered ${fmtDate(entered)} at ${fmtTime(entered)}'),
        findsOneWidget,
      );
      expect(find.textContaining('Default level'), findsNothing);
      expect(tester.getRect(art), frame);
      expect(tester.widget<Slider>(sliders.at(1)).value, state.me.reservePct);
      expect(tester.widget<Slider>(sliders.last).value, state.me.chargeToPct);
      await tester.tap(find.bySemanticsLabel('Close'));
      await tester.pumpAndSettle();
      expect(art, findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: mobile,
  );

  testWidgets('large text leaves room for the vehicle and charge controls', (
    tester,
  ) async {
    final state = await _setup(tester);
    state.setVehicle(state.vehicleCatalog.firstWhere((v) => v.hasEngine));
    tester.view.physicalSize = const Size(360, 740);
    tester.platformDispatcher.textScaleFactorTestValue = 1.4;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(_app(state, reduced: true));
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel(RegExp('Change battery level')));
    await tester.pumpAndSettle();
    expect(
      tester.getBottomLeft(find.byType(VehicleArtwork)).dy,
      lessThanOrEqualTo(
        tester.getTopLeft(find.text(state.me.vehicle!.name)).dy,
      ),
    );
    final target = find.byType(Slider).last;
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    expect(target.hitTestable(), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('only my active charging check-in shows my vehicle', (
    tester,
  ) async {
    final state = await _setup(tester);
    final station = state.stations.first;
    station.checkIns
      ..clear()
      ..add(
        CheckIn(
          userId: state.demoAccounts[1].id,
          charging: true,
          createdAt: state.now,
        ),
      );
    await tester.pumpWidget(
      _app(
        state,
        screen: StationDetailScreen(stationId: station.id),
        reduced: true,
      ),
    );
    await tester.pumpAndSettle();
    final art = find.byType(VehicleArtwork);
    await tester.ensureVisible(find.text('I am charging'));
    await tester.pumpAndSettle();
    expect(art, findsNothing);
    await tester.tap(find.text('I am charging'));
    await tester.pumpAndSettle();
    expect(tester.widget<VehicleArtwork>(art).vehicle, state.me.vehicle);
    expect(
      tester.widget<VehicleArtwork>(art).charging?.percent,
      state.batteryPct,
    );
    state.setVehicle(
      state.vehicleCatalog.singleWhere((v) => v.name == 'Nissan Leaf'),
    );
    await tester.pumpAndSettle();
    expect(tester.widget<VehicleArtwork>(art).vehicle, state.me.vehicle);
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Check out'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Check out'));
    await tester.pumpAndSettle();
    expect(art, findsNothing);
    expect(station.checkIns, hasLength(1));
  });

  testWidgets('station status and queue keep only current actions active', (
    tester,
  ) async {
    final state = await _setup(tester);
    final station = state.stations.first;
    station.checkIns.clear();
    await tester.pumpWidget(
      _app(state, screen: StationDetailScreen(stationId: station.id)),
    );
    await tester.pumpAndSettle();
    state.reportStatus(station, working: true, note: 'New update');
    await tester.pumpAndSettle();
    expect(find.textContaining('New update'), findsOneWidget);
    await tester.ensureVisible(find.text('I am waiting'));
    await tester.pumpAndSettle();
    state.checkIn(station, charging: false);
    await tester.pump();
    await tester.ensureVisible(find.text('Now charging'));
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('I am waiting').hitTestable(), findsNothing);
    expect(find.byType(VehicleArtwork), findsNothing);
    expect(find.text('Now charging').hitTestable(), findsOneWidget);
    await tester.tap(find.text('Now charging'));
    await tester.pump();
    await tester.pump(AppMotion.standard);
    expect(state.myCheckIn(station)?.charging, isTrue);
    expect(find.byType(VehicleArtwork), findsOneWidget);
    expect(
      tester
          .widget<VehicleArtwork>(find.byType(VehicleArtwork))
          .charging
          ?.until,
      state.chargingUntil,
    );
    expect(find.text('Now charging'), findsNothing);
    await tester.tap(find.text('Check out'));
    await tester.pumpAndSettle();
    expect(state.myCheckIn(station), isNull);
    expect(find.byType(VehicleArtwork), findsNothing);
    expect(find.text('I am waiting').hitTestable(), findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
  });

  testWidgets(
    'the sheet reflects confirmed charging, pause and completion without starting a route',
    (tester) async {
      final state = await _setup(tester);
      await tester.pumpWidget(_app(state, reduced: true));
      await tester.pumpAndSettle();
      await tapAndSettle(
        tester,
        find.bySemanticsLabel(RegExp('Change battery level')),
      );
      final time = state.now.subtract(const Duration(minutes: 1));
      Future<void> update(
        int second,
        ChargingState status, [
        double? pct,
      ]) async {
        expect(
          state.acceptVehicleUpdate(
            VehicleBatteryUpdate(
              key: batteryKey(state.me)!,
              observedAt: time.add(Duration(seconds: second)),
              validUntil: time.add(const Duration(minutes: 5)),
              charging: status,
              percent: pct,
            ),
          ),
          isTrue,
        );
        await tester.pumpAndSettle();
      }

      VehicleArtwork art() => tester.widget(find.byType(VehicleArtwork));
      await update(0, ChargingState.charging, 45);
      expect(find.textContaining('Last measured'), findsOneWidget);
      expect(art().charging?.percent, 45);
      await update(1, ChargingState.paused);
      expect(find.text('Charging paused'), findsOneWidget);
      expect(art().charging, isNull);
      expect(state.batteryPct, 45);
      await update(2, ChargingState.completed, 82);
      expect(find.text('Charging complete'), findsOneWidget);
      expect(art().charging, isNull);
      expect(state.batteryPct, 82);
      expect(state.routeService.requests, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
      state.signOut();
    },
    variant: mobile,
  );

  testWidgets(
    'battery light follows only my charging check-in and manual level',
    (tester) async {
      final state = await _setup(tester);
      final station = state.stations.first;
      station.checkIns.add(
        CheckIn(
          userId: state.me.id,
          charging: true,
          createdAt: state.now.subtract(const Duration(days: 1)),
        ),
      );
      await tester.pumpWidget(_app(state));
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel(RegExp('Change battery level')));
      await tester.pumpAndSettle();
      VehicleArtwork art() => tester.widget(find.byType(VehicleArtwork));
      expect(art().charging, isNull);
      state.checkIn(station, charging: false);
      await tester.pumpAndSettle();
      expect(art().charging, isNull);
      state.checkIn(station, charging: true);
      await tester.pump();
      final original = state.batteryPct;
      await tester.pump(const Duration(seconds: 6));
      expect(state.batteryPct, original);
      expect(art().charging?.percent, original);
      await tester.drag(find.byType(Slider).first, const Offset(-90, 0));
      await tester.pump();
      expect(state.batteryPct, lessThan(original));
      expect(art().charging?.percent, state.batteryPct);
      state.checkOut(station);
      await tester.pumpAndSettle();
      expect(art().charging, isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('cost bars track the slider without lag', (tester) async {
    final state = await _setup(tester);
    state.setVehicle(state.vehicleCatalog.firstWhere((v) => v.hasEngine));
    const screen = CostComparisonScreen();
    await tester.pumpWidget(_app(state, screen: screen));
    await tester.pumpAndSettle();
    final bars = find.byType(AnimatedFractionallySizedBox);
    AnimatedFractionallySizedBox firstBar() => tester.widget(bars.first);
    expect(bars, findsNWidgets(3));
    final initial = firstBar().widthFactor;
    final slider = find.byType(Slider).last;
    final drag = await tester.startGesture(tester.getCenter(slider));
    await drag.moveBy(const Offset(130, 0));
    await tester.pump();
    expect(firstBar().duration, Duration.zero);
    expect(firstBar().widthFactor, isNot(initial));
    await drag.up();
    await tester.pumpAndSettle();
    expect(firstBar().duration, AppMotion.fast);
    await tester.pumpWidget(_app(state, screen: screen, reduced: true));
    expect(firstBar().duration, Duration.zero);
  });

  testWidgets(
    'trip check shows a static waiting state until the result arrives',
    (tester) async {
      final state = await _setup(tester);
      await tester.pumpWidget(
        _app(state, screen: const TripCheckScreen(), reduced: true),
      );
      await tester.tap(find.text('Choose a destination').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text(SeedData.places.first.name));
      await tester.pumpAndSettle();
      expect(find.text('Finding routes'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      state.routeService.requests.single.complete([_option('Direct')]);
      await tester.pumpAndSettle();
      expect(find.text('Feasible without charging'), findsOneWidget);
      expect(find.byType(AppLoadingIndicator), findsNothing);
    },
  );
}
