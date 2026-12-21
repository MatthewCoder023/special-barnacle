import 'dart:async';

import 'package:evyahe/core/theme/app_motion.dart';
import 'package:evyahe/core/widgets/basics.dart';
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
}) => RouteOption(
  label: label,
  points: const [_origin, _destination],
  km: 5,
  driveMinutes: 15,
  feasible: feasible,
  estimated: estimated,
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

Future<void> _preview(
  WidgetTester tester,
  _State state, {
  bool reduced = false,
  bool live = false,
}) async {
  if (live) state.position(_origin.lng);
  state.requestRoute(_destination);
  await tester.pumpWidget(_app(state, reduced: reduced));
  state.routeService.requests.single.complete([
    _option('Direct', estimated: !live),
  ]);
  await tester.pumpAndSettle();
}

void main() {
  const mobile = TargetPlatformVariant({
    TargetPlatform.android,
    TargetPlatform.iOS,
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
    expect(find.text('Now charging').hitTestable(), findsOneWidget);
    await tester.tap(find.text('Now charging'));
    await tester.pumpAndSettle();
    expect(state.myCheckIn(station)?.charging, isTrue);
    expect(find.text('Now charging'), findsNothing);
    await tester.tap(find.text('Check out'));
    await tester.pumpAndSettle();
    expect(state.myCheckIn(station), isNull);
    expect(find.text('I am waiting').hitTestable(), findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
  });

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
