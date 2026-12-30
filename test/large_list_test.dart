import 'package:evyahe/core/widgets/basics.dart';
import 'package:evyahe/data/models.dart';
import 'package:evyahe/features/charging/provider_detail_screen.dart';
import 'package:evyahe/features/charging/services_screen.dart';
import 'package:evyahe/features/community/communities_screen.dart';
import 'package:evyahe/features/community/community_detail_screen.dart';
import 'package:evyahe/features/engagement/discussion_screens.dart';
import 'package:evyahe/features/events/event_detail_screen.dart';
import 'package:evyahe/features/events/events_screen.dart';
import 'package:evyahe/features/home/home_screen.dart';
import 'package:evyahe/features/home/news_widgets.dart';
import 'package:evyahe/state/app_state.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

class _RefreshingFeed extends AppState {
  @override
  bool get isRemote => true;

  @override
  Future<void> refresh() async {
    news.clear();
    notifyListeners();
  }
}

Widget _app(AppState state, Widget body, {bool reduced = false}) =>
    ChangeNotifierProvider<AppState>(
      create: (_) => state,
      child: MaterialApp(
        theme: ThemeData(
          snackBarTheme: const SnackBarThemeData(
            behavior: SnackBarBehavior.floating,
          ),
        ),
        home: Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: reduced),
            child: Scaffold(body: body),
          ),
        ),
      ),
    );

ScrollPosition _position(WidgetTester tester) => tester
    .state<ScrollableState>(
      find.byWidgetPredicate(
        (widget) =>
            widget is Scrollable && widget.axisDirection == AxisDirection.down,
      ),
    )
    .position;

// SliverList estimates the remaining extent until it builds the last row.
Future<void> _scrollToEnd(WidgetTester tester) async {
  final position = _position(tester);
  for (var i = 0; i < 5; i++) {
    position.jumpTo(position.maxScrollExtent);
    await tester.pumpAndSettle();
    if (position.extentAfter < 1) break;
  }
  expect(position.extentAfter, lessThan(1));
}

void main() {
  const mobile = TargetPlatformVariant({
    TargetPlatform.android,
    TargetPlatform.iOS,
  });

  testWidgets(
    'Marketplace builds nearby cards, keeps distance order and the footer',
    (tester) async {
      final app = AppState()..providers.clear();
      app.signIn(app.userById('u1')!);
      for (var i = 199; i >= 0; i--) {
        app.providers.add(
          ServiceProvider(
            id: 'service-$i',
            ownerId: 'u2',
            name: 'Service $i',
            category: i.isEven
                ? ProviderCategory.service
                : ProviderCategory.parts,
            description: 'EV service',
            brands: ['BYD'],
            services: ['Service'],
            address: 'Main road',
            city: 'Manila',
            lat: app.location.lat + i * 0.005,
            lng: app.location.lng,
            contact: '',
          ),
        );
      }
      await tester.pumpWidget(
        _app(app, const ServicesScreen(marketplace: true)),
      );
      await tester.pumpAndSettle();
      expect(find.byType(ProviderCard).evaluate().length, lessThan(15));
      expect(find.text('Service 0'), findsOneWidget);
      expect(find.text('Service 199'), findsNothing);
      await tester.tap(find.text('Service center'));
      await tester.pumpAndSettle();
      expect(find.text('Service 1'), findsNothing);
      await _scrollToEnd(tester);
      expect(find.textContaining('does not process bookings'), findsOneWidget);
      await tester.tap(find.text('Service 198'));
      await tester.pumpAndSettle();
      expect(find.byType(ProviderDetailScreen), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
    variant: mobile,
  );

  for (final inGroup in [false, true]) {
    testWidgets('lazy events reach the last meetup, inside group $inGroup', (
      tester,
    ) async {
      final app = AppState()..events.clear();
      app.signIn(app.userById('u1')!);
      final start = app.now.add(const Duration(days: 1));
      for (var i = 0; i < 200; i++) {
        app.events.add(
          CommunityEvent(
            id: 'meet-$i',
            communityId: 'c1',
            creatorId: 'u1',
            title: 'Meetup $i',
            type: EventType.meetup,
            description: 'Battery maintenance',
            start: start.add(Duration(days: i)),
            venue: const Place('Manila', 14.59, 120.98),
            capacity: 30,
            visibility: EventVisibility.public,
          ),
        );
      }
      await tester.pumpWidget(
        _app(
          app,
          inGroup
              ? const CommunityDetailScreen(
                  communityId: 'c1',
                  initialTab: 'Events',
                )
              : const CommunitiesScreen(),
          reduced: inGroup,
        ),
      );
      await tester.pumpAndSettle();
      if (!inGroup) {
        await tester.tap(find.text('Events'));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('Going'));
        await tester.tap(find.text('Going'));
        await tester.pumpAndSettle();
        expect(find.text('No upcoming RSVPs'), findsOneWidget);
        await tester.tap(find.text('All'));
        await tester.pumpAndSettle();
      }
      expect(find.byType(EventCard).evaluate().length, lessThan(15));
      expect(find.text('Meetup 199'), findsNothing);
      await _scrollToEnd(tester);
      await tester.tap(find.text('Meetup 199'));
      await tester.pumpAndSettle();
      expect(find.byType(EventDetailScreen), findsOneWidget);
      expect(tester.takeException(), isNull);
    }, variant: mobile);
  }

  testWidgets(
    'large discussion feeds filter the lazy rows as well as the header',
    (tester) async {
      final app = AppState()..discussions.clear();
      app.signIn(app.userById('u1')!);
      final now = app.now;
      for (var i = 0; i < 200; i++) {
        app.discussions.add(
          Discussion(
            id: 'topic-$i',
            communityId: 'c1',
            authorId: 'u2',
            title: 'Topic $i',
            body: 'EV owners',
            topic: i.isEven ? 'Charging' : 'Maintenance',
            createdAt: now.subtract(Duration(minutes: i)),
          ),
        );
      }
      await tester.pumpWidget(
        _app(app, const CommunityDetailScreen(communityId: 'c1')),
      );
      await tester.pumpAndSettle();
      expect(find.byType(DiscussionCard).evaluate().length, lessThan(15));
      final charging = find.descendant(
        of: find.byType(PillRow),
        matching: find.text('Charging'),
      );
      await tester.ensureVisible(charging);
      await tester.pumpAndSettle();
      await tester.tap(charging);
      await tester.pumpAndSettle();
      expect(find.text('Topic 1'), findsNothing);
      await _scrollToEnd(tester);
      expect(find.text('Topic 199'), findsNothing);
      await tester.tap(find.text('Topic 198'));
      await tester.pumpAndSettle();
      expect(find.byType(DiscussionDetailScreen), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'large regional feeds build only nearby stories during reversals',
    (tester) async {
      final state = AppState();
      state.signIn(state.demoAccounts.first);
      state.news.clear();
      for (var i = 0; i < 200; i++) {
        state.news.add(
          NewsArticle(
            id: 'article-$i',
            title: 'Story $i',
            source: 'EV news',
            summary: 'News summary',
            publishedAt: state.now,
            philippines: i.isEven,
          ),
        );
      }
      await tester.pumpWidget(_app(state, const HomeScreen()));
      await tester.pumpAndSettle();
      // Include pages cached before and after the active story.
      int mountedStories() =>
          find.byType(NewsPage, skipOffstage: false).evaluate().length;
      expect(mountedStories(), inInclusiveRange(1, 3));
      expect(find.text('Story 198'), findsNothing);
      for (final filter in ['World', 'Philippines', 'World']) {
        await tester.tap(find.text(filter));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 65));
        expect(mountedStories(), lessThanOrEqualTo(6));
      }
      await tester.pumpAndSettle();
      final pages = tester.element(find.byType(PageView));
      expect(find.text('Story 1').hitTestable(), findsOneWidget);
      await _scrollToEnd(tester);
      expect(find.text('Story 199').hitTestable(), findsOneWidget);
      expect(mountedStories(), lessThanOrEqualTo(3));
      expect(
        tester
            .widgetList<NewsPage>(find.byType(NewsPage))
            .every((row) => !row.article.philippines),
        isTrue,
      );
      _position(tester).jumpTo(0);
      await tester.pump();
      expect(tester.element(find.byType(PageView)), same(pages));
      expect(find.text('Story 1').hitTestable(), findsOneWidget);
      expect(find.text('Story 199', skipOffstage: false), findsNothing);
      await _scrollToEnd(tester);
      final navigator = Navigator.of(tester.element(find.text('Story 199')));
      await tester.tap(find.text('Story 199'));
      expect(navigator.canPop(), isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: mobile,
  );

  testWidgets('pull-to-refresh can replace a short feed with the empty state', (
    tester,
  ) async {
    final state = _RefreshingFeed();
    state.signIn(state.demoAccounts.first);
    state.news
      ..clear()
      ..add(
        NewsArticle(
          id: 'short',
          title: 'Only story',
          source: 'EV news',
          summary: '',
          publishedAt: state.now,
        ),
      );
    await tester.pumpWidget(_app(state, const HomeScreen()));
    await tester.pumpAndSettle();
    expect(find.byType(NewsPage), findsOneWidget);
    await tester.dragFrom(const Offset(260, 210), const Offset(0, 400));
    await tester.pumpAndSettle();
    expect(find.text('No articles yet'), findsOneWidget);
    expect(find.byType(NewsPage), findsNothing);
    expect(_position(tester).pixels, 0);
  }, variant: mobile);

  testWidgets('a leader can manage a member at the end of a large roster', (
    tester,
  ) async {
    final state = AppState();
    state.signIn(state.userById('u2')!);
    final group = state.communityById('c1')!;
    group.joinRequests.clear();
    for (var i = 0; i < 250; i++) {
      final user = AppUser(
        id: 'driver-$i',
        name: 'Driver $i',
        role: PlatformRole.member,
        region: 'Manila',
      );
      state.users.add(user);
      group.members[user.id] = GroupRole.member;
    }
    final sorted = group.members.entries.toList()
      ..sort((a, b) => a.value.index.compareTo(b.value.index));
    final last = sorted.last.key;
    final name = state.userById(last)!.name;
    await tester.pumpWidget(
      _app(
        state,
        CommunityDetailScreen(communityId: group.id, initialTab: 'Members'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(name), findsNothing);
    final drivers = find.textContaining('Driver ', skipOffstage: false);
    expect(drivers.evaluate().length, lessThan(25));
    await _scrollToEnd(tester);
    expect(find.text(name).hitTestable(), findsOneWidget);
    expect(drivers.evaluate().length, lessThan(30));
    final row = find
        .ancestor(of: find.text(name), matching: find.byType(Row))
        .first;
    await tester.tap(
      find.descendant(
        of: row,
        matching: find.byWidgetPredicate(
          (widget) => widget is Pressable && widget.label == 'Member options',
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Make Co-Leader'));
    await tester.pumpAndSettle();
    expect(group.members[last], GroupRole.member);
    await tester.tap(find.text('Make Co-Leader'));
    await tester.pumpAndSettle();
    expect(group.members[last], GroupRole.officer);
    _position(tester).jumpTo(0);
    await tester.pumpAndSettle();
    expect(find.text(name), findsOneWidget);
    await tester.ensureVisible(find.text('About'));
    await tester.tap(find.text('About'));
    await tester.pumpAndSettle();
    expect(find.text(name), findsNothing);
    await tester.tap(find.text('Members'));
    await tester.pumpAndSettle();
    expect(find.text(name), findsOneWidget);
  }, variant: mobile);

  testWidgets('long join queues stay actionable with reduced motion', (
    tester,
  ) async {
    final state = AppState();
    state.signIn(state.userById('u2')!);
    final group = state.communityById('c1')!;
    group.joinRequests.clear();
    for (var i = 0; i < 35; i++) {
      final user = AppUser(
        id: 'request-$i',
        name: 'Applicant $i',
        role: PlatformRole.member,
        region: 'Manila',
      );
      state.users.add(user);
      group.joinRequests.add(user.id);
    }
    await tester.pumpWidget(
      _app(
        state,
        CommunityDetailScreen(communityId: group.id, initialTab: 'Members'),
        reduced: true,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Applicant 20'), findsNothing);
    await tester.scrollUntilVisible(
      find.text('Applicant 20'),
      480,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    final card = find.ancestor(
      of: find.text('Applicant 20'),
      matching: find.byType(AppCard),
    );
    final approve = find.descendant(of: card, matching: find.text('Approve'));
    await tester.ensureVisible(approve);
    await tester.tap(approve);
    await tester.pumpAndSettle();
    expect(group.joinRequests, isNot(contains('request-20')));
    expect(group.members['request-20'], GroupRole.member);
    expect(find.text('Applicant 21'), findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
  });
}
