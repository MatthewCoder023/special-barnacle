import 'package:evyahe/core/widgets/app_tab_bar.dart';
import 'package:evyahe/data/models.dart';
import 'package:evyahe/features/home/home_screen.dart';
import 'package:evyahe/features/home/news_widgets.dart';
import 'package:evyahe/state/app_state.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

NewsArticle story(int id, {bool link = true, bool local = true}) => NewsArticle(
  id: '$id',
  title: 'Headline $id',
  summary: 'Story summary $id',
  source: 'Publisher $id',
  publishedAt: DateTime(2026),
  url: link ? 'https://example.org/$id' : null,
  philippines: local,
);

Future<void> showFeed(WidgetTester tester, {double scale = 1}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(390, 844);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final state = AppState();
  state.signIn(state.demoAccounts.first);
  state.news
    ..clear()
    ..addAll([
      story(0),
      story(1),
      story(2, link: false),
      story(3, local: false),
    ]);
  await tester.pumpWidget(
    ChangeNotifierProvider(
      create: (_) => state,
      child: MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(scale),
            disableAnimations: scale > 1,
          ),
          child: child!,
        ),
        home: Scaffold(
          extendBody: true,
          body: const HomeScreen(),
          bottomNavigationBar: AppTabBar(
            tabs: const [
              AppTab('route', 'Route'),
              AppTab('home', 'Home', prominent: true),
              AppTab('profile', 'Profile'),
            ],
            index: 1,
            onChanged: (_) {},
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  const mobile = TargetPlatformVariant({
    TargetPlatform.android,
    TargetPlatform.iOS,
  });

  testWidgets('one swipe changes the whole story and its publisher actions', (
    tester,
  ) async {
    await showFeed(tester);
    final bar = tester.getRect(find.byType(AppTabBar));
    final pages = find.byType(PageView);
    final search = find.bySemanticsLabel('Search');
    final anchor = tester.getCenter(search);
    expect(tester.getSize(pages), const Size(390, 844));
    expect(tester.widget<PageView>(pages).scrollDirection, Axis.vertical);
    void checkPage(int id, {bool link = true}) {
      expect(find.text('Headline $id').hitTestable(), findsOneWidget);
      expect(tester.getCenter(search), anchor);
      expect(tester.getRect(find.byType(AppTabBar)), bar);
      final actions = tester.widgetList<ArticleLinkButton>(
        find.byType(ArticleLinkButton),
      );
      expect(actions, hasLength(link ? 2 : 0));
      for (final action in actions) {
        expect(action.url, 'https://example.org/$id');
      }
    }

    checkPage(0);
    for (final i in [1, 2]) {
      await tester.fling(pages, const Offset(0, -450), 1000);
      await tester.pumpAndSettle();
      checkPage(i, link: i != 2);
    }
    // Begin on the bottom edge of the transparent header gradient.
    await tester.flingFrom(const Offset(160, 123), const Offset(0, 450), 1000);
    await tester.pumpAndSettle();
    checkPage(1);
    await tester.tap(find.text('World'));
    await tester.pumpAndSettle();
    checkPage(3);
    await tester.tap(find.text('Philippines'));
    await tester.pumpAndSettle();
    checkPage(0);
  }, variant: mobile);

  testWidgets('large text and reduced motion keep feed actions reachable', (
    tester,
  ) async {
    await showFeed(tester, scale: 2);
    for (final size in [const Size(320, 568), const Size(740, 320)]) {
      tester.view.physicalSize = size;
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Headline 0').hitTestable(), findsOneWidget);
      expect(find.byTooltip('Copy link').hitTestable(), findsOneWidget);
      expect(find.byTooltip('Read full article').hitTestable(), findsOneWidget);
      expect(
        find.bySemanticsLabel('Notifications').hitTestable(),
        findsOneWidget,
      );
    }
  }, variant: mobile);
}
