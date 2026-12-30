import 'dart:async';

import 'package:evyahe/core/widgets/basics.dart';
import 'package:evyahe/data/forum.dart';
import 'package:evyahe/data/models.dart';
import 'package:evyahe/data/remote/remote_store.dart';
import 'package:evyahe/data/remote/row_mapping.dart';
import 'package:evyahe/features/community/communities_screen.dart';
import 'package:evyahe/features/forums/forum_post_card.dart';
import 'package:evyahe/features/forums/forum_thread_screen.dart';
import 'package:evyahe/features/profile/profile_settings_screens.dart';
import 'package:evyahe/state/app_state.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'backend_test.dart' show FakeStore;

void main() {
  late AppState state;
  final denied = throwsA(isA<RemoteException>());

  void login(String id) => state.signIn(state.userById(id)!);
  Future<ForumPost> question([String title = 'Which SLEX stops?']) =>
      state.forums.publish(
        title: title,
        body: 'Looking for a charger at 50% SOC',
        category: ForumCategory.charging,
        isQuestion: true,
      );

  setUp(() {
    state = AppState();
    addTearDown(state.dispose);
    login('u1');
  });

  Future<FakeStore> useRemote() async {
    final store = FakeStore()..isSignedIn = true;
    state = AppState.remote(store);
    addTearDown(state.dispose);
    await state.restoreSession();
    return store;
  }

  test('readable across groups, verified members only, with existing group permissions unchanged', () async {
    final post = await question();
    expect(state.discussions.any((d) => d.id == post.id), isFalse);
    for (final id in ['u5', 'u6', 'u7']) {
      login(id);
      expect((await state.forums.feed(search: ' sLeX ')).single.id, post.id);
      expect((await state.forums.thread(post.id))!.replies, isEmpty);
      await expectLater(question(), denied);
      await expectLater(state.forums.reply(post.id, 'text'), denied);
    }
    login('u5');
    final group = state.communityById('c1')!;
    state.postDiscussion(
      group,
      title: 'Private memo',
      body: 'Members only',
      topic: 'Charging',
      isQuestion: false,
    );
    expect(state.discussions.last.title, 'Private memo');
    expect(await state.forums.feed(search: 'Private memo'), isEmpty);
    state.signOut();
    await expectLater(state.forums.feed(), denied);
    await expectLater(state.forums.thread(post.id), denied);
  });

  test('verified owner can reply across groups, and unanswered means questions without a reply', () async {
    final post = await question('   SLEX   ');
    expect(post.title, 'SLEX');
    await state.forums.publish(
      title: 'Road trip',
      body: 'SLEX',
      category: ForumCategory.trips,
    );
    expect((await state.forums.feed(unanswered: true)).single.id, post.id);
    expect(
      (await state.forums.feed(
        category: ForumCategory.charging,
        search: '50%',
      )).single.id,
      post.id,
    );
    expect(
      await state.forums.feed(category: ForumCategory.trips, unanswered: true),
      isEmpty,
    );
    login('u3');
    final reply = await state.forums.reply(post.id, '  Check the map  ');
    expect(reply.body, 'Check the map');
    expect((await state.forums.thread(post.id))!.replies.single.authorId, 'u3');
    expect(await state.forums.feed(unanswered: true), isEmpty);
    expect(
      (await state.forums.feed(category: ForumCategory.charging))
          .single
          .replyCount,
      1,
    );
    expect(await state.forums.thread('gone'), isNull);
    await expectLater(state.forums.reply('gone', 'missing'), denied);
  });

  test(
    'length checks use Unicode code points and reject blank content',
    () async {
      await expectLater(question('  '), denied);
      await expectLater(question('🚙' * 141), denied);
      await expectLater(
        state.forums.publish(
          title: 'EV',
          body: 'x' * 5001,
          category: ForumCategory.general,
        ),
        denied,
      );
      final post = await question('🚙' * 140);
      await expectLater(state.forums.reply(post.id, '\n'), denied);
      await expectLater(state.forums.reply(post.id, 'x' * 2001), denied);
      expect((await state.forums.thread(post.id))!.replies, isEmpty);
    },
  );

  test(
    'feed and thread use exclusive cursors with one look-ahead row',
    () async {
      final posts = [for (var i = 0; i < 23; i++) await question('Post $i')];
      final first = await state.forums.feed();
      expect(first, hasLength(21));
      final next = await state.forums.feed(before: first[19]);
      expect(
        next.map((p) => p.id),
        posts.take(3).toList().reversed.map((p) => p.id),
      );
      for (var i = 0; i < 23; i++) {
        await state.forums.reply(posts.first.id, 'Reply $i');
      }
      final page = await state.forums.thread(posts.first.id);
      expect(page!.post.replyCount, 23);
      final last = await state.forums.thread(
        posts.first.id,
        before: page.replies[19],
      );
      expect(last!.replies.map((r) => r.body), [
        'Reply 2',
        'Reply 1',
        'Reply 0',
      ]);
    },
  );

  test(
    'server fields are mapped without carrying replies from another thread',
    () {
      final record = {
        'id': 'p',
        'title': 'Top up',
        'body': 'Can I charge?',
        'category': 'charging',
        'author_id': 'u1',
        'is_question': true,
        'created_at': '2026-12-30T07:30:00.123456Z',
      };
      final thread = forumThreadFromRow({
        'post': {...record, 'reply_count': 1},
        'replies': [
          {...record, 'id': 'r', 'post_id': 'p'},
          {...record, 'id': 'bad', 'post_id': 'other'},
        ],
      });
      expect(thread.post.category, ForumCategory.charging);
      expect(thread.post.createdAt.microsecond, 456);
      expect(thread.replies.single.id, 'r');
      expect(forumPostFromRow(record).replyCount, 0);
      expect(remoteTables.where((t) => t.startsWith('forum_')), isEmpty);
    },
  );

  test('remote publishing is on demand, honors revocation and ignores stale sessions', () async {
    final store = await useRemote();
    expect(store.forumSearches, isEmpty);
    final post = await question();
    expect(post.id, 'server');
    expect(
      store.writes.single.$3.keys,
      unorderedEquals(['title', 'body', 'category', 'is_question']),
    );
    state.me.verification = VerificationStatus.rejected;
    await expectLater(state.forums.reply(post.id, 'denied'), denied);
    expect(store.writes, hasLength(1));
    final result = Completer<List<ForumPost>>();
    store.forumResults['late'] = result.future;
    final request = state.forums.feed(search: 'late');
    state.signOut();
    result.complete([post]);
    await expectLater(request, denied);
  });

  Future<void> open(
    WidgetTester tester, {
    double scale = 1,
    bool reduced = true,
  }) async {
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
            data: MediaQuery.of(context).copyWith(
              disableAnimations: reduced,
              textScaler: TextScaler.linear(scale),
            ),
            child: child!,
          ),
          home: const Scaffold(body: CommunitiesScreen()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tap(tester, find.text('Forums'));
  }

  testWidgets(
    'scrolling back never replays forum entrances or retains all posts',
    (tester) async {
      for (var i = 0; i < 24; i++) {
        await question('Charging stop $i');
      }
      await open(tester, reduced: false);
      final position = tester
          .state<ScrollableState>(
            find.byWidgetPredicate(
              (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
            ),
          )
          .position;
      final first = find.text('Charging stop 23');
      final fade = find.ancestor(of: first, matching: find.byType(AppFade));
      final initial = tester.widget<AppFade>(fade).opacity;
      position.jumpTo(2500);
      await tester.pumpAndSettle();
      expect(
        find.byType(ForumPostCard, skipOffstage: false).evaluate().length,
        lessThan(16),
      );
      position.jumpTo(0);
      await tester.pump();
      expect(tester.widget<AppFade>(fade).opacity, same(initial));
      expect(initial.value, 1);
      expect(first.hitTestable(), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'Charging stop 11');
      await tester.pump(const Duration(milliseconds: 450));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(ForumPostCard),
          matching: find.text('Charging stop 11'),
        ),
        findsOneWidget,
      );
      expect(find.text('Charging stop 23', skipOffstage: false), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('whitespace edits keep forum results without another read', (
    tester,
  ) async {
    final post = await question();
    final store = await useRemote();
    store.forumResults['ev'] = Future.value([post]);
    await open(tester, reduced: false);
    await tester.enterText(find.byType(TextField), 'ev');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    final count = store.forumSearches.length;
    expect(find.text(post.title), findsOneWidget);
    await tester.enterText(find.byType(TextField), ' ev ');
    await tester.pump();
    expect(find.text(post.title), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 300));
    expect(store.forumSearches, hasLength(count));
    await tester.enterText(find.byType(TextField), ' ');
    await tester.pumpAndSettle();
    expect(store.forumSearches.last.search, isEmpty);
    expect(find.text(post.title), findsNothing);
  });

  for (final (width, scale) in [(390.0, 1.0), (320.0, 1.6)]) {
    testWidgets(
      'long topics keep the forum controls in place at width $width',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(width, 760);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await open(tester, scale: scale, reduced: false);
        final topic = find.widgetWithText(AppButton, 'All topics');
        final original = tester.getRect(topic);
        final unanswered = tester.getRect(find.text('Unanswered'));
        await tester.tap(topic);
        await tester.pumpAndSettle();
        await tap(tester, find.text('Government policy').last);
        expect(
          tester.getRect(find.widgetWithText(AppButton, 'Government policy')),
          original,
        );
        expect(tester.getRect(find.text('Unanswered')), unanswered);
        await tap(tester, find.text('Unanswered'));
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('clearing a combined filter makes one unfiltered request', (
    tester,
  ) async {
    final store = await useRemote();
    await open(tester);
    await tap(tester, find.text('All topics'));
    await tap(tester, find.text('Charging').last);
    await tap(tester, find.text('Unanswered'));
    await tester.enterText(find.byType(TextField), 'pasig');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    final before = store.forumSearches.length;
    expect(store.forumSearches.last, (
      search: 'pasig',
      category: ForumCategory.charging,
      unanswered: true,
    ));
    await tap(tester, find.text('Clear filters'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(store.forumSearches, hasLength(before + 1));
    expect(store.forumSearches.last, (
      search: '',
      category: null,
      unanswered: false,
    ));
    expect(find.text('All topics'), findsOneWidget);
    expect(find.text('Clear filters'), findsNothing);
  });

  testWidgets('publish a question, reply, return and switch back to groups', (
    tester,
  ) async {
    await open(tester, reduced: false);
    expect(find.text('No forum posts yet'), findsOneWidget);
    await tap(tester, button('New forum post'));
    await tester.enterText(find.byType(TextField).at(1), 'Home charging');
    await tester.enterText(
      find.byType(TextField).last,
      'How do I get started?',
    );
    await tap(tester, find.text('Charging'));
    await tap(tester, find.byType(Switch));
    await tap(tester, find.text('Publish'));
    expect(find.byType(ForumThreadScreen), findsOneWidget);
    expect(find.text('Verified owner'), findsOneWidget);
    expect(
      (await state.forums.feed(unanswered: true)).single.category,
      ForumCategory.charging,
    );
    await tester.enterText(find.byType(TextField), 'Reply here');
    await tester.pump();
    await tap(tester, find.text('Reply'));
    expect(find.text('Reply here'), findsOneWidget);
    await tap(tester, button('Back'));
    expect(find.text('1 reply'), findsOneWidget);
    await tap(tester, find.text('Unanswered'));
    expect(find.text('No matching posts'), findsOneWidget);
    await tap(tester, find.text('My groups'));
    expect(find.byType(CommunityCard), findsWidgets);
  });

  testWidgets(
    'read-only visitors can search and browse without seeing publishing actions',
    (tester) async {
      await question();
      await state.forums.publish(
        title: 'Local road trip',
        body: 'Day out',
        category: ForumCategory.trips,
      );
      login('u6');
      await open(tester);
      expect(button('New forum post'), findsNothing);
      await tap(tester, find.text('All topics'));
      await tap(tester, find.text('Charging').last);
      expect(find.text('Local road trip'), findsNothing);
      await tester.enterText(find.byType(TextField), 'absent');
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pumpAndSettle();
      expect(find.text('No matching posts'), findsOneWidget);
      await tap(tester, find.byTooltip('Clear search'));
      await tap(tester, find.text('Which SLEX stops?'));
      expect(find.byType(TextField), findsNothing);
      expect(find.text('Reply'), findsNothing);
      await tap(tester, button('Back'));
      login('u5');
      await tester.pumpAndSettle();
      await tap(tester, find.text('View verification status'));
      expect(find.byType(VehicleScreen), findsOneWidget);
    },
  );

  testWidgets(
    'search debounce discards late results, and retry recovers from a failed read',
    (tester) async {
      final older = await question('Old result');
      final latest = await question('New result');
      final store = await useRemote();
      final slow = Completer<List<ForumPost>>();
      store.forumResults['old'] = slow.future;
      store.forumResults['new'] = Future.value([latest]);
      await open(tester);
      for (final value in ['old', 'new']) {
        await tester.enterText(find.byType(TextField), value);
        await tester.pump(const Duration(milliseconds: 250));
        await tester.pumpAndSettle();
      }
      slow.complete([older]);
      await tester.pumpAndSettle();
      expect(find.text('New result'), findsOneWidget);
      expect(find.text('Old result'), findsNothing);
      final failure = Completer<List<ForumPost>>();
      store.forumResults['failed'] = failure.future;
      await tester.enterText(find.byType(TextField), 'failed');
      await tester.pump(const Duration(milliseconds: 250));
      failure.completeError(RemoteException('No connection'));
      await tester.pumpAndSettle();
      expect(find.text('No connection'), findsOneWidget);
      store.forumResults['failed'] = Future.value([latest]);
      await tap(tester, find.text('Retry'));
      expect(find.byType(ForumPostCard), findsOneWidget);
    },
  );

  testWidgets(
    'draft survives rejection, double tap publishes once and verification loss blocks the form',
    (tester) async {
      final store = await useRemote();
      await open(tester);
      store.rejectTable = 'forum_posts';
      await tap(tester, button('New forum post'));
      await tester.enterText(find.byType(TextField).at(1), 'Draft');
      await tester.enterText(find.byType(TextField).last, 'Details here');
      await tap(tester, find.text('Publish'));
      expect(find.text('Draft'), findsOneWidget);
      expect(store.writes, isEmpty);
      store.rejectTable = null;
      store.writeDelay = Completer<void>();
      await tester.ensureVisible(find.text('Publish'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Publish'));
      await tester.tap(find.text('Publish'));
      await tester.pump();
      store.writeDelay!.complete();
      await tester.pumpAndSettle();
      expect(store.writes, hasLength(1));
      expect(find.text('Post unavailable'), findsOneWidget);
      await tap(tester, button('Back'));
      await tap(tester, button('New forum post'));
      state.me.verification = VerificationStatus.pending;
      state.setPreferences(notifyEvents: false);
      await tester.pumpAndSettle();
      expect(find.text('Publish'), findsNothing);
      expect(find.text('Verified members can post and reply.'), findsOneWidget);
    },
  );

  testWidgets(
    'failed reply stays editable and only confirmed replies change the feed',
    (tester) async {
      final post = await question();
      final store = await useRemote();
      store.forumResults[''] = Future.value([post]);
      store.forumThread = (post: post, replies: <ForumReply>[]);
      store.rejectTable = 'forum_replies';
      await open(tester);
      await tap(tester, find.text('Which SLEX stops?'));
      await tester.enterText(find.byType(TextField), 'Original draft');
      await tester.pump();
      await tap(tester, find.text('Reply'));
      expect(find.text('Original draft'), findsOneWidget);
      expect(find.text('No replies yet'), findsOneWidget);
      expect(store.writes, isEmpty);
      store.rejectTable = null;
      await tester.enterText(find.byType(TextField), 'Updated reply');
      await tester.pump();
      await tap(tester, find.text('Reply'));
      expect(store.writes.single.$3, {
        'post_id': post.id,
        'body': 'Updated reply',
      });
      expect(find.text('1 reply'), findsOneWidget);
      await tap(tester, button('Back'));
      expect(find.text('1 reply'), findsOneWidget);
    },
  );

  testWidgets(
    'narrow layout with large text supports reading and replying with reduced motion',
    (tester) async {
      tester.view.physicalSize = const Size(340, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await state.forums.publish(
        title: 'Long vehicle comparison',
        body: 'Details about several models',
        category: ForumCategory.recommendations,
      );
      await open(tester, scale: 1.6);
      await tap(tester, find.text('Long vehicle comparison'));
      await tester.enterText(find.byType(TextField), 'A useful detail');
      await tester.pump();
      await tap(tester, find.text('Reply'));
      expect((await state.forums.feed()).single.replyCount, 1);
      expect(tester.takeException(), isNull);
    },
  );
}

Finder button(String label) =>
    find.byWidgetPredicate((w) => w is IconSquare && w.label == label);
Future<void> tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}
