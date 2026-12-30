import 'package:evyahe/core/widgets/app_tab_bar.dart';
import 'package:evyahe/data/models.dart';
import 'package:evyahe/data/remote/row_mapping.dart';
import 'package:evyahe/domain/station_coverage.dart';
import 'package:evyahe/features/admin/insights_screen.dart';
import 'package:evyahe/features/analytics/analytics_screen.dart';
import 'package:evyahe/features/charging/station_detail_screen.dart';
import 'package:evyahe/features/charging/tools_screens.dart';
import 'package:evyahe/features/home/home_screen.dart';
import 'package:evyahe/features/home/notifications_screen.dart';
import 'package:evyahe/features/home/search_screen.dart';
import 'package:evyahe/features/profile/profile_screen.dart';
import 'package:evyahe/features/route/route_screen.dart';
import 'package:evyahe/features/shell/app_shell.dart';
import 'package:evyahe/state/app_state.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'backend_test.dart' show FakeStore;

class _App extends AppState {
  int locationRequests = 0;
  @override
  Future<void> useDeviceLocation() async {
    locationRequests++;
  }
}

Station _station(
  String name,
  String city,
  ConnectorType type, {
  List<StatusReport>? reports,
}) {
  return Station(
    id: name,
    name: name,
    operator: 'Operator',
    address: 'Main road',
    city: city,
    lat: 14.58,
    lng: 121.05,
    connectors: [StationConnector(type, 22)],
    fee: 'Unknown',
    feeDate: DateTime.utc(2026),
    hours: '',
    parking: '',
    source: 'Fixture',
    sourceDate: DateTime.utc(2026),
    reports: reports,
  );
}

void main() {
  const platforms = TargetPlatformVariant({
    TargetPlatform.android,
    TargetPlatform.iOS,
  });
  late _App app;
  setUp(() {
    app = _App();
    addTearDown(app.dispose);
    app.signIn(app.userById('u1')!);
    app.stations
      ..clear()
      ..addAll([
        _station('Central charger', 'Makati', ConnectorType.type2),
        _station('West charger', 'Pasig', ConnectorType.chademo),
      ]);
  });

  test('latest report per station, 24-hour boundary, and 90-day history are separate', () {
    final now = DateTime.utc(2026, 12, 30);
    StatusReport report(Duration age, bool working) => StatusReport(
      userId: 'u1',
      working: working,
      createdAt: now.subtract(age),
    );
    final stations = [
      _station(
        'Central',
        'Pasig',
        ConnectorType.type2,
        reports: [
          report(const Duration(hours: 3), false),
          report(const Duration(hours: 4), true),
          report(const Duration(days: 91), true),
        ],
      ),
      _station(
        'North',
        'Makati',
        ConnectorType.ccs2,
        reports: [report(const Duration(hours: 24), true)],
      ),
      _station(
        'West',
        'Makati',
        ConnectorType.chademo,
        reports: [report(const Duration(minutes: 1), true)],
      ),
      _station('East', '  ', ConnectorType.chademo),
    ];
    final all = StationCoverage.from(
      stations,
      now,
      reportWindow: statusReportWindow,
    );
    expect(all.total, 4);
    expect([all.working, all.down, all.unknown], [1, 1, 2]);
    expect([all.workingReports, all.reports], [3, 4]);
    expect(all.byCity.first.key, 'Makati');
    expect(all.byCity.first.value, 2);
    final filtered = StationCoverage.from(
      stations,
      now,
      reportWindow: statusReportWindow,
      compatibleWith: app.me.vehicle,
    );
    expect(filtered.byCity.map((c) => c.key), ['Makati', 'Pasig']);
    expect([filtered.working, filtered.down, filtered.unknown], [0, 1, 1]);
    expect([filtered.workingReports, filtered.reports], [2, 3]);
    expect(
      StationCoverage.from([], now, reportWindow: statusReportWindow).total,
      0,
    );
  });

  Future<void> open(
    WidgetTester tester, {
    AppState? state,
    double scale = 1,
    double width = 390,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = Size(width, 844);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(
      ChangeNotifierProvider<AppState>.value(
        value: state ?? app,
        child: MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              disableAnimations: true,
              textScaler: TextScaler.linear(scale),
            ),
            child: child!,
          ),
          home: const AppShell(),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder tab(String name) => find.descendant(
    of: find.byType(AppTabBar),
    matching: find.bySemanticsLabel(name),
  );
  String selected(WidgetTester t) {
    final bar = t.widget<AppTabBar>(find.byType(AppTabBar));
    return bar.tabs[bar.index].label;
  }

  Future<void> tap(WidgetTester tester, Finder f) async {
    await tester.tap(f.hitTestable());
    await tester.pumpAndSettle();
  }

  Future<void> back(WidgetTester tester) async {
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
  }

  Finder analytics(String text) => find.descendant(
    of: find.byType(AnalyticsScreen),
    matching: find.text(text),
  );

  testWidgets(
    'an empty connector filter is announced and All stations restores results',
    (tester) async {
      app.stations.removeAt(0);
      await open(tester);
      await tap(tester, tab('Analytics'));
      await tap(tester, analytics('My connector'));
      final empty = analytics('No matching connectors');
      expect(empty, findsOneWidget);
      expect(
        find.ancestor(
          of: empty,
          matching: find.byWidgetPredicate(
            (w) => w is Semantics && w.properties.liveRegion == true,
          ),
        ),
        findsOneWidget,
      );
      await tap(tester, analytics('All stations'));
      expect(empty, findsNothing);
      expect(analytics('1 station · Last 24 hours'), findsOneWidget);
    },
    variant: platforms,
  );

  testWidgets(
    'station chart reads each condition and its updated count together',
    (tester) async {
      await open(tester, scale: 1.5, width: 350);
      await tap(tester, tab('Analytics'));
      final row = analytics('No recent report');
      await tester.ensureVisible(row);
      await tester.pumpAndSettle();
      expect(tester.getSemantics(row).label, 'No recent report\n2');
      await tester.ensureVisible(analytics('My connector'));
      await tester.pumpAndSettle();
      await tap(tester, analytics('My connector'));
      await tester.ensureVisible(row);
      await tester.pumpAndSettle();
      expect(tester.getSemantics(row).label, 'No recent report\n1');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: platforms,
  );

  testWidgets(
    'member module order, Community start, header access and back behavior',
    (tester) async {
      await open(tester);
      final bar = tester.widget<AppTabBar>(find.byType(AppTabBar));
      expect(bar.tabs.map((t) => t.label), [
        'Route',
        'Marketplace',
        'Community',
        'Analytics',
      ]);
      expect(selected(tester), 'Community');
      expect(app.locationRequests, 0);
      for (final name in ['Community', 'Marketplace', 'Analytics', 'Route']) {
        await tap(tester, tab(name));
        await tap(tester, find.bySemanticsLabel('Profile'));
        expect(find.text('Edit profile').hitTestable(), findsOneWidget);
        expect(selected(tester), name);
        await back(tester);
        expect(find.text('Edit profile').hitTestable(), findsNothing);
        expect(selected(tester), name);
        expect(find.bySemanticsLabel('Profile').hitTestable(), findsOneWidget);
        if (name != 'Route') expect(app.locationRequests, 0);
      }
      expect(app.locationRequests, greaterThan(0));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: platforms,
  );

  testWidgets(
    'Community subviews keep News and notification access at large text',
    (tester) async {
      await open(tester, width: 340, scale: 1.5);
      for (final name in [
        'Chats',
        'Discover',
        'Forums',
        'Petitions',
        'Events',
      ]) {
        final section = find.text(name).first;
        // Scroll the horizontal strip without pinning it above its header.
        await Scrollable.ensureVisible(
          tester.element(section),
          alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
        );
        await tester.pumpAndSettle();
        await tap(tester, section);
        await tap(tester, find.bySemanticsLabel('News'));
        expect(
          TickerMode.valuesOf(tester.element(find.byType(HomeScreen))).enabled,
          isTrue,
        );
        expect(find.byType(AppTabBar), findsOneWidget);
        await tap(tester, find.bySemanticsLabel('Back'));
        expect(
          TickerMode.valuesOf(tester.element(find.byType(HomeScreen))).enabled,
          isFalse,
        );
        expect(
          find.bySemanticsLabel('Notifications').hitTestable(),
          findsOneWidget,
        );
      }
      await tap(tester, find.bySemanticsLabel('Notifications'));
      expect(find.byType(NotificationsScreen), findsOneWidget);
      await back(tester);
      expect(selected(tester), 'Community');
      expect(tester.takeException(), isNull);
    },
    variant: platforms,
  );

  testWidgets(
    'Marketplace search and both cost shortcuts reach the existing screens',
    (tester) async {
      await open(tester);
      AppShell.goTo(tester.element(find.byType(RouteScreen)), 'Services');
      await tester.pumpAndSettle();
      expect(selected(tester), 'Marketplace');
      await tap(tester, find.bySemanticsLabel('Search'));
      expect(find.byType(SearchScreen), findsOneWidget);
      await back(tester);
      for (final name in ['Marketplace', 'Analytics']) {
        await tap(tester, tab(name));
        await tap(tester, find.text('Cost comparison'));
        expect(find.byType(CostComparisonScreen), findsOneWidget);
        expect(find.text('Estimated cost per month'), findsOneWidget);
        await back(tester);
        expect(selected(tester), name);
      }
      expect(app.locationRequests, 0);
    },
    variant: platforms,
  );

  testWidgets(
    'connector filter follows the selected vehicle and Route here reuses the map',
    (tester) async {
      await open(tester);
      final map = tester.element(find.byType(RouteScreen));
      await tap(tester, tab('Analytics'));
      expect(analytics('Community insights'), findsNothing);
      expect(analytics('2 stations · Last 24 hours'), findsOneWidget);
      await tap(tester, analytics('My connector'));
      expect(analytics('1 station · Last 24 hours'), findsOneWidget);
      expect(
        find.bySemanticsLabel(
          RegExp(r'My connector\. 0 of 1 station reported working.*1 unknown'),
        ),
        findsOneWidget,
      );
      expect(
        find.bySemanticsLabel(RegExp(r'All stations\. 0 of 2')),
        findsNothing,
      );
      expect(analytics('Pasig'), findsNothing);
      await tap(tester, tab('Marketplace'));
      await tap(tester, tab('Analytics'));
      expect(analytics('1 station · Last 24 hours'), findsOneWidget);
      await tap(tester, analytics('Makati'));
      await tap(tester, find.text('Central charger'));
      expect(find.byType(StationDetailScreen), findsOneWidget);
      await tap(tester, find.text('Route here'));
      expect(selected(tester), 'Route');
      expect(app.routeRequest, isNull);
      expect(tester.element(find.byType(RouteScreen)), same(map));
      expect(find.byType(StationDetailScreen), findsNothing);
      expect(tester.takeException(), isNull);
    },
    variant: platforms,
  );

  testWidgets('leader insights always recheck current group authority', (
    tester,
  ) async {
    app.signIn(app.userById('u2')!);
    await open(tester);
    await tap(tester, tab('Analytics'));
    await tap(tester, analytics('Community insights'));
    final group = app.communityById('c1')!;
    await tap(tester, find.text(group.name));
    expect(find.byType(InsightsScreen), findsOneWidget);
    expect(find.text('Membership growth'), findsOneWidget);
    group.members[app.me.id] = GroupRole.member;
    app.signIn(app.me);
    await tester.pumpAndSettle();
    expect(find.text('Membership growth'), findsNothing);
    expect(find.text('This community is not available'), findsOneWidget);
  });

  testWidgets(
    'read-only Analytics uses the signed-in snapshot without additional requests',
    (tester) async {
      final store = FakeStore()..isSignedIn = true;
      final remote = AppState.remote(store);
      addTearDown(remote.dispose);
      await remote.restoreSession();
      final loads = store.loads;
      await open(tester, state: remote);
      await tap(tester, tab('Analytics'));
      expect(analytics('1 station · Last 24 hours'), findsOneWidget);
      expect(store.loads, loads);
      expect(store.writes, isEmpty);
      expect(store.calls, isEmpty);
      expect(store.inboxLoads, 0);
      expect(store.chatChanges.hasListener, isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'a route request clears a secondary profile and preserves the role-specific bar',
    (tester) async {
      await open(tester);
      await tap(tester, find.bySemanticsLabel('Profile'));
      expect(
        TickerMode.valuesOf(tester.element(find.byType(ProfileScreen))).enabled,
        isTrue,
      );
      app.requestRoute(const Place('Test stop', 14.55, 121.04));
      await tester.pumpAndSettle();
      expect(selected(tester), 'Route');
      expect(
        TickerMode.valuesOf(tester.element(find.byType(ProfileScreen))).enabled,
        isFalse,
      );
      expect(app.routeRequest, isNull);
      expect(tester.takeException(), isNull);
    },
  );
}
