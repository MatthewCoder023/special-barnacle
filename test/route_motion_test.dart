import 'dart:async';

import 'package:evyahe/core/theme/app_motion.dart';
import 'package:evyahe/core/utils/format.dart';
import 'package:evyahe/core/widgets/basics.dart';
import 'package:evyahe/core/widgets/vehicle_artwork.dart';
import 'package:evyahe/data/models.dart';
import 'package:evyahe/data/seed_data.dart';
import 'package:evyahe/domain/route_planner.dart';
import 'package:evyahe/features/charging/station_detail_screen.dart';
import 'package:evyahe/features/charging/tools_screens.dart';
import 'package:evyahe/features/route/ev_map.dart';
import 'package:evyahe/features/route/route_screen.dart';
import 'package:evyahe/state/app_state.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

const _origin = Place('Start point', 14.55, 121);
const _destination = Place('Destination', 14.55, 121.05);

RouteOption _option(
  String label, {
  bool estimated = true,
  bool feasible = true,
  List<RouteStep> steps = const [],
  List<ChargingStop> stops = const [],
}) => RouteOption(
  label: label,
  points: const [_origin, _destination],
  km: 5,
  driveMinutes: 15,
  feasible: feasible,
  estimated: estimated,
  steps: steps,
  stops: stops,
  batteryOnArrival: feasible ? 50 : 0,
);

class _Planner implements RouteService {
  final requests = <Completer<List<RouteOption>>>[];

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
    return request.future;
  }
}

class _State extends AppState {
  _State() {
    signIn(demoAccounts.first);
    location = _origin;
  }

  @override
  final _Planner routeService = _Planner();

  @override
  Future<void> useDeviceLocation() async {}

  void position(double lng) {
    locationIsLive = true;
    location = Place('GPS', 14.55, lng);
    notifyListeners();
  }
}

Widget _app(
  _State state, {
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
  const mobile = TargetPlatformVariant({
    TargetPlatform.android,
    TargetPlatform.iOS,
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
      await tester.tap(find.text('Start'));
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
    await tester.tap(find.text('Start'));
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
    'simulation pauses offscreen and with reduced motion, and restarts at zero',
    (tester) async {
      final state = await _setup(tester);
      await _preview(tester, state);
      final previewInset = _map(tester).bottomInset;
      await tester.tap(find.text('Start'));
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
      await tester.tap(find.text('Start'));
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
    await tester.tap(find.text('Start'));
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
      await tester.tap(find.text('Start'));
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
      final start = find.widgetWithText(AppButton, 'Start');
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
      state.routeService.requests.single.complete([_option('Direct')]);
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
      expect(find.text('Start').hitTestable(), findsOneWidget);
      await tester.tap(find.text('Start'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));
      expect(_map(tester).progress, isNotNull);
      expect(find.text('Start').hitTestable(), findsNothing);
      expect(find.text('End route').hitTestable(), findsOneWidget);
      await tester.tap(find.text('End route'));
      await tester.pumpAndSettle();
      expect(_map(tester).bottomInset, closeTo(target, 0.5));
      expect(find.text('Start'), findsOneWidget);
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
