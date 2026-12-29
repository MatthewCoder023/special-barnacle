import 'dart:async';
import 'dart:convert';

import 'package:evyahe/core/config/mapbox_config.dart';
import 'package:evyahe/data/models.dart';
import 'package:evyahe/data/place_search.dart';
import 'package:evyahe/data/seed_data.dart';
import 'package:evyahe/features/route/destination_search.dart';
import 'package:evyahe/features/route/ev_map.dart';
import 'package:evyahe/features/route/route_screen.dart';
import 'package:evyahe/state/app_state.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

const _near = SeedData.userPlace;

Map<String, Object> _feature(
  String name, {
  double lat = 14.5,
  double lng = 121,
}) => {
  'properties': {'name': name, 'place_formatted': 'Parañaque, Philippines'},
  'geometry': {
    'coordinates': [lng, lat],
  },
};

http.Response _reply(List<Object?> features) =>
    http.Response.bytes(utf8.encode(jsonEncode({'features': features})), 200);

PlaceSearch _service(Future<http.Response> Function(http.Request) call) =>
    PlaceSearch(client: MockClient(call), token: 'pk.test');

class _State extends AppState {
  @override
  Future<void> useDeviceLocation() async {}
}

Future<_State> _open(WidgetTester tester, {PlaceSearch? search}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(390, 844);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final state = _State();
  state.signIn(state.demoAccounts.first);
  addTearDown(state.dispose);
  await tester.pumpWidget(
    ChangeNotifierProvider<AppState>.value(
      value: state,
      child: MaterialApp(
        theme: ThemeData(
          snackBarTheme: const SnackBarThemeData(
            behavior: SnackBarBehavior.floating,
          ),
        ),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: child!,
        ),
        home: Scaffold(
          body: search == null
              ? const RouteScreen()
              : SingleChildScrollView(
                  child: DestinationSearch(
                    recent: const [],
                    clearRecent: () {},
                    search: search,
                  ),
                ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return state;
}

Future<void> _tap(WidgetTester tester, String label) async {
  await tester.tap(find.text(label).hitTestable().first);
  await tester.pumpAndSettle();
}

Future<void> _type(WidgetTester tester, String query) async {
  await tester.enterText(find.byType(TextField), query);
  await tester.pump(const Duration(milliseconds: 451));
  await tester.pump();
}

EvMapView _map(WidgetTester tester) => tester.widget(find.byType(EvMapView));

void main() {
  test('street searches and landmarks use one PH lookup each with correct coordinate order', () async {
    final requests = <Uri>[];
    final service = _service((request) async {
      requests.add(request.url);
      return _reply([
        null,
        {'properties': {}},
        _feature('Outside', lat: 10),
        _feature('Parañaque', lat: 14.47, lng: 121.02),
      ]);
    });
    await service.search('ab', near: _near);
    final result = await service.search('  Ayala Avenue, Makati ', near: _near);
    await service.search('SM North EDSA', near: _near);
    await service.search('Clark International Airport', near: _near);
    expect(requests.map((uri) => uri.path), [
      '/search/geocode/v6/forward',
      '/search/searchbox/v1/forward',
      '/search/searchbox/v1/forward',
    ]);
    for (final uri in requests) {
      expect(uri.queryParameters['country'], 'PH');
      expect(uri.queryParameters['bbox'], MapboxConfig.bbox);
      expect(uri.queryParameters['proximity'], '${_near.lng},${_near.lat}');
    }
    expect(requests.first.queryParameters['q'], 'Ayala Avenue, Makati');
    expect(requests.first.queryParameters['types'], isNull);
    expect(requests.last.queryParameters['types'], contains('poi'));
    expect(result.issue, isNull);
    final hit = result.hits.single;
    expect(hit.place.name, 'Parañaque');
    expect(hit.detail, contains('Parañaque'));
    expect(hit.place.lat, 14.47);
    expect(hit.place.lng, 121.02);
  });

  test(
    'valid empty searches are distinct from network and malformed results',
    () async {
      for (final (reply, issue) in [
        (_reply([]), null),
        (_reply([_feature('Out of bounds', lng: 50)]), null),
        (_reply([null]), SearchIssue.invalid),
        (http.Response('not JSON', 200), SearchIssue.invalid),
        (http.Response('{}', 200), SearchIssue.invalid),
        (http.Response('', 429), SearchIssue.limited),
        (http.Response('', 401), SearchIssue.unavailable),
      ]) {
        final result = await _service((_) async => reply)
            .search('Manila', near: _near);
        expect(result.hits, isEmpty);
        expect(result.issue, issue);
      }
      final offline = _service(
        (_) async => throw http.ClientException('unreachable'),
      );
      expect(
        (await offline.search('Manila', near: _near)).issue,
        SearchIssue.offline,
      );
    },
  );

  testWidgets(
    'debounce, repeated queries and clearing cannot revive older results',
    (tester) async {
      final pending = <Completer<http.Response>>[];
      await _open(
        tester,
        search: _service((_) {
          final reply = Completer<http.Response>();
          pending.add(reply);
          return reply.future;
        }),
      );
      await tester.enterText(find.byType(TextField), 'abc');
      await tester.pump(const Duration(milliseconds: 300));
      expect(pending, isEmpty);
      await _type(tester, 'north');
      await _type(tester, 'south');
      await _type(tester, 'north');
      expect(pending, hasLength(3));
      pending.last.complete(_reply([_feature('Newest')]));
      await tester.pumpAndSettle();
      pending.first.complete(_reply([_feature('Old north')]));
      await tester.pumpAndSettle();
      expect(find.text('Newest'), findsOneWidget);
      expect(find.text('Old north'), findsNothing);
      await tester.tap(find.byTooltip('Clear search'));
      pending[1].complete(_reply([_feature('Old south')]));
      await tester.pumpAndSettle();
      expect(find.text('Newest'), findsNothing);
      expect(find.text('Old south'), findsNothing);
      expect(find.text('Searching places'), findsNothing);
    },
  );

  testWidgets(
    'local results survive a timeout and retry merges matching branches',
    (tester) async {
      var calls = 0;
      final first = Completer<http.Response>();
      await _open(
        tester,
        search: _service((_) async {
          if (++calls == 1) return first.future;
          return _reply([
            _feature('Makati CBD Charging Hub', lat: 14.5547, lng: 121.0244),
            _feature('Makati CBD Charging Hub', lat: 14.65, lng: 121.1),
          ]);
        }),
      );
      await _type(tester, 'makati cbd charging hub');
      expect(find.text('Searching places'), findsOneWidget);
      expect(find.text('Makati CBD Charging Hub'), findsOneWidget);
      await tester.pump(const Duration(seconds: 9));
      await tester.pump();
      expect(find.text('Online search timed out.'), findsOneWidget);
      expect(find.text('Nothing matches'), findsNothing);
      expect(find.text('Makati CBD Charging Hub'), findsOneWidget);
      await tester.tap(find.text('Retry'));
      await tester.pump(const Duration(milliseconds: 451));
      await tester.pumpAndSettle();
      expect(calls, 2);
      expect(find.text('Makati CBD Charging Hub'), findsNWidgets(2));
      expect(find.text('Retry'), findsNothing);
    },
  );

  testWidgets(
    'matches station addresses, operator, provider brands and local aliases offline',
    (tester) async {
      await _open(tester, search: const PlaceSearch(token: ''));
      for (final (query, label) in [
        ('metro charge ayala', 'Makati CBD Charging Hub'),
        ('tesla chino roces', 'Voltworks EV Service Center'),
        ('santa rosa', 'Sta. Rosa, Laguna'),
        ('BGC', 'Bonifacio Global City, Taguig'),
      ]) {
        await _type(tester, query);
        expect(find.text(label), findsOneWidget);
      }
      await _type(tester, 'zzzzzz');
      expect(find.text('Nothing matches'), findsOneWidget);
      expect(find.text('Choose on map'), findsOneWidget);
    },
  );

  testWidgets(
    'confirming a map pin plans the tapped position and cancellation leaves the trip unchanged',
    (tester) async {
      final state = await _open(tester);
      await _tap(tester, 'Where to?');
      await _tap(tester, 'Choose on map');
      expect(state.navigation.plan, isNull);
      final here = tester.getCenter(find.bySemanticsLabel('Your position'));
      await tester.tap(
        find.bySemanticsLabel(RegExp('Ortigas Center Charging Point')),
      );
      await tester.pumpAndSettle();
      expect(find.text('Ortigas Center Charging Point'), findsOneWidget);
      await tester.tapAt(here + const Offset(-78, -52));
      await tester.pumpAndSettle();
      expect(state.navigation.plan, isNull);
      await _tap(tester, 'Set destination');
      final trip = state.navigation.plan!;
      expect(trip.destination.lat, closeTo(_near.lat + 2 / 110.57, 0.00001));
      expect(trip.destination.lng, closeTo(_near.lng - 0.02785, 0.0001));
      await tester.tap(find.bySemanticsLabel(RegExp('Change starting point')));
      await tester.pumpAndSettle();
      await _tap(tester, 'Choose on map');
      await tester.tapAt(const Offset(100, 240));
      await tester.pumpAndSettle();
      await _tap(tester, 'Cancel');
      expect(state.navigation.plan, same(trip));
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );

  testWidgets(
    'a custom mapped start survives a destination change and recent places can be cleared',
    (tester) async {
      final state = await _open(tester);
      await _tap(tester, 'Where to?');
      await _type(tester, 'BGC');
      await _tap(tester, 'Bonifacio Global City, Taguig');
      await tester.tap(find.bySemanticsLabel(RegExp('Change starting point')));
      await tester.pumpAndSettle();
      await _tap(tester, 'Choose on map');
      await tester.tapAt(const Offset(87, 200));
      await tester.pumpAndSettle();
      await _tap(tester, 'Set starting point');
      final origin = state.navigation.plan!.customOrigin;
      expect(origin, isNotNull);
      await tester.tap(find.bySemanticsLabel(RegExp('Change destination')));
      await tester.pumpAndSettle();
      await _type(tester, 'makati cbd');
      await _tap(tester, 'Makati CBD');
      expect(state.navigation.plan!.customOrigin, same(origin));
      expect(state.navigation.plan!.destination.name, 'Makati CBD');
      await tester.tap(find.bySemanticsLabel('Clear route'));
      await tester.pumpAndSettle();
      expect(find.text('Makati CBD'), findsOneWidget);
      await _tap(tester, 'Where to?');
      await _tap(tester, 'Clear recent');
      await tester.tap(find.bySemanticsLabel('Close'));
      await tester.pumpAndSettle();
      expect(find.text('Makati CBD'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('clearing and empty results preserve the search field position', (
    tester,
  ) async {
    await _open(tester);
    await _tap(tester, 'Where to?');
    final field = find.byType(TextField);
    final initial = tester.getTopLeft(field);
    await _type(tester, 'zzzzzzz');
    await tester.pumpAndSettle();
    expect(find.text('Nothing matches'), findsOneWidget);
    expect(tester.getTopLeft(field), initial);
    await tester.tap(find.byTooltip('Clear search'));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(field), initial);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'route overview after a pan keeps the preview and selected route',
    (tester) async {
      final state = await _open(tester);
      state.requestRoute(SeedData.places.first);
      await tester.pumpAndSettle();
      final trip = state.navigation.plan;
      final position = find.bySemanticsLabel('Your position');
      final initial = tester.getCenter(position);
      await tester.dragFrom(const Offset(150, 260), const Offset(60, 0));
      await tester.pumpAndSettle();
      expect(tester.getCenter(position), isNot(initial));
      await tester.tap(find.bySemanticsLabel('Map options'));
      await tester.pumpAndSettle();
      await _tap(tester, 'Show entire route');
      expect(tester.getCenter(position).dx, closeTo(initial.dx, 0.1));
      expect(state.navigation.plan, same(trip));
      expect(state.navigation.navigating, isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('recenter returns to the displayed position without a GPS fix', (
    tester,
  ) async {
    await _open(tester);
    final position = find.bySemanticsLabel('Your position');
    final initial = tester.getCenter(position);
    await tester.dragFrom(const Offset(150, 260), const Offset(60, 0));
    await tester.pumpAndSettle();
    expect(tester.getCenter(position), isNot(initial));
    await tester.tap(find.bySemanticsLabel('Back to my position'));
    await tester.pumpAndSettle();
    expect(tester.getCenter(position).dx, closeTo(initial.dx, 0.1));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'long press requires confirmation and active navigation ignores map selection',
    (tester) async {
      final state = await _open(tester);
      await tester.longPressAt(const Offset(100, 200));
      await tester.pumpAndSettle();
      expect(state.navigation.plan, isNull);
      expect(find.text('Set destination'), findsOneWidget);
      _map(tester).onPick!(const Place('', 7, 121));
      await tester.pumpAndSettle();
      expect(find.text('Choose a point within Luzon.'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Where to?'), findsOneWidget);
      state.requestRoute(SeedData.places.first);
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('Map options'));
      await tester.pumpAndSettle();
      await _tap(tester, 'Simulate drive');
      expect(_map(tester).onPick, isNull);
      expect(_map(tester).onLongPress, isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
