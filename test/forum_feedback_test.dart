import 'dart:async';

import 'package:evyahe/core/widgets/basics.dart';
import 'package:evyahe/data/forum.dart';
import 'package:evyahe/data/models.dart';
import 'package:evyahe/data/remote/remote_store.dart';
import 'package:evyahe/data/remote/row_mapping.dart';
import 'package:evyahe/features/admin/admin_screen.dart';
import 'package:evyahe/features/community/communities_screen.dart';
import 'package:evyahe/features/shell/app_shell.dart';
import 'package:evyahe/state/app_state.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'backend_test.dart' show FakeStore;

class _ReportStore extends FakeStore {
  bool offline = false;

  @override
  Future<String?> forumReportBody(ContentReport report) async {
    if (offline) throw RemoteException('Connection interrupted.');
    return super.forumReportBody(report);
  }
}

void main() {
  late AppState state;
  late ForumPost post;
  late ForumReply reply;
  final denied = throwsA(isA<RemoteException>());
  void login(String id) => state.signIn(state.userById(id)!);
  Future<ForumThread> current() async => (await state.forums.thread(post.id))!;

  setUp(() async {
    state = AppState();
    addTearDown(state.dispose);
    login('u1');
    post = await state.forums.publish(
      title: 'SLEX stops',
      body: 'Share recent experiences',
      category: ForumCategory.charging,
    );
    login('u2');
    reply = await state.forums.reply(post.id, 'Near the south exit');
    login('u3');
  });

  Future<_ReportStore> remote({bool admin = false}) async {
    final store = _ReportStore()
      ..isSignedIn = true
      ..role = admin ? PlatformRole.admin : PlatformRole.member;
    store.forumResults[''] = Future.value([post]);
    store.forumThread = (post: post, replies: [reply]);
    store.reportedBody = reply.body;
    store.extra['content_reports'] = [
      {
        'id': 'r',
        'content_id': reply.id,
        'content_type': 'forum_reply',
        'content_title': post.title,
        'reporter_id': 'reader',
        'reason': 'Misleading information',
        'status': 'escalated',
        'created_at': '2026-12-29T14:00:00Z',
      },
    ];
    state = AppState.remote(store);
    addTearDown(state.dispose);
    await state.restoreSession();
    return store;
  }

  test('independent signals, idempotent writes and private selections on posts and replies', () async {
    for (final item in [post, reply]) {
      for (final rating in ForumRating.values) {
        await state.forums.rate(item, rating, selected: true);
        await state.forums.rate(item, rating, selected: true);
      }
    }
    final mine = await current();
    expect(mine.post.feedback.myCredible, isTrue);
    expect(mine.replies.single.feedback.myHelpful, isTrue);
    login('u4');
    final visible = (await state.forums.feed()).single.feedback;
    expect(visible.helpful, 1);
    expect(visible.credible, 1);
    expect(visible.myHelpful, isFalse);
    expect(visible.myCredible, isFalse);
    await state.forums.rate(post, ForumRating.credible, selected: true);
    login('u3');
    final changed = await state.forums.rate(
      post,
      ForumRating.helpful,
      selected: false,
    );
    expect(changed.helpful, 0);
    expect(changed.credible, 2);
    expect((await current()).replies.single.feedback.helpful, 1);
    state.me.verification = VerificationStatus.rejected;
    expect((await current()).post.feedback.credible, 1);
    await expectLater(
      state.forums.rate(post, ForumRating.credible, selected: true),
      denied,
    );
  });

  test('self ratings and reports, fake targets and unverified ratings are rejected', () async {
    login('u1');
    await expectLater(
      state.forums.rate(post, ForumRating.credible, selected: true),
      denied,
    );
    await expectLater(state.forums.report(post, 'Off-topic'), denied);
    login('u2');
    await expectLater(
      state.forums.rate(reply, ForumRating.helpful, selected: true),
      denied,
    );
    await expectLater(state.forums.report(reply, 'Off-topic'), denied);
    final forged = ForumReply(
      id: reply.id,
      authorId: 'another',
      body: 'fake',
      createdAt: reply.createdAt,
    );
    await expectLater(
      state.forums.rate(forged, ForumRating.helpful, selected: true),
      denied,
    );
    for (final id in ['u5', 'u6', 'u7']) {
      login(id);
      await expectLater(
        state.forums.rate(post, ForumRating.helpful, selected: true),
        denied,
      );
      await expectLater(
        state.forums.rate(reply, ForumRating.credible, selected: true),
        denied,
      );
    }
    state.signOut();
    await expectLater(state.forums.report(post, 'Off-topic'), denied);
  });

  test('guest reports enter the platform queue once and do not leak across accounts', () async {
    login('u6');
    await expectLater(state.forums.report(post, 'invalid'), denied);
    expect(await state.forums.report(post, 'Misleading information'), isTrue);
    expect(await state.forums.report(post, 'Off-topic'), isFalse);
    final report = state.reports.last;
    expect(report.isForum, isTrue);
    expect(report.communityId, isNull);
    expect(report.status, ReportStatus.escalated);
    expect(report.contentTitle, post.title);
    expect((await current()).post.feedback.reported, isTrue);
    login('u2');
    expect((await current()).post.feedback.reported, isFalse);
    expect(state.reportsForAdmin, isEmpty);
    await expectLater(state.forums.review(report, remove: true), denied);
    expect(
      state.reportsForLeader(state.communityById('c1')!),
      isNot(contains(report)),
    );
    state.decideReport(report, ReportStatus.removed);
    expect(report.status, ReportStatus.escalated);
  });

  test('page mapping keeps feedback on the correct item without public voter lists', () {
    final fields = {
      'id': 'p',
      'title': 'Example',
      'body': 'body',
      'author_id': 'a',
      'created_at': '2026-12-29T15:00:00Z',
      'category': 'trips',
      'is_question': false,
    };
    final thread = forumThreadFromRow({
      'post': {
        ...fields,
        'feedback': {'helpful': 4, 'my_helpful': true},
      },
      'replies': [
        {
          ...fields,
          'post_id': 'p',
          'id': 'r',
          'feedback': {'credible': 3, 'reported': true},
        },
      ],
    });
    expect(thread.post.feedback.helpful, 4);
    expect(thread.post.feedback.myHelpful, isTrue);
    expect(thread.post.feedback.reported, isFalse);
    expect(thread.replies.single.feedback.credible, 3);
    expect(thread.replies.single.feedback.reported, isTrue);
    expect(thread.replies.single.feedback.myHelpful, isFalse);
    expect(forumPostFromRow(fields).feedback.credible, 0);
  });

  test(
    'late server acknowledgement after sign-out cannot update the new viewer',
    () async {
      final store = await remote();
      store.writeDelay = Completer<void>();
      final pending = state.forums.rate(
        post,
        ForumRating.credible,
        selected: true,
      );
      state.signOut();
      store.writeDelay!.complete();
      await expectLater(pending, denied);
      expect(store.writes.single.$3, {
        'kind': 'forum_post',
        'target': post.id,
        'signal': 'credible',
        'selected': true,
      });
    },
  );

  test(
    'only an active admin can decide and only through the forum RPC',
    () async {
      final store = await remote(admin: true);
      final item = state.reportsForAdmin.firstWhere((r) => r.isForum);
      state.decideReport(item, ReportStatus.removed);
      expect(store.writes, isEmpty);
      expect(await state.forums.reportBody(item), reply.body);
      store.rejectTable = 'content_reports';
      await expectLater(state.forums.review(item, remove: true), denied);
      expect(item.status, ReportStatus.escalated);
      store.rejectTable = null;
      await state.forums.review(item, remove: false);
      expect(store.writes.single.$3, {'rid': 'r', 'remove_content': false});
      expect(item.status, ReportStatus.dismissed);
      await expectLater(state.forums.review(item, remove: true), denied);
      state.signOut();
      await expectLater(state.forums.reportBody(item), denied);
    },
  );

  Finder icon(String label) =>
      find.byWidgetPredicate((w) => w is IconSquare && w.label == label);
  Future<void> tap(WidgetTester tester, Finder target) async {
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  Future<void> open(
    WidgetTester tester, {
    bool admin = false,
    bool reduced = true,
    double scale = 1,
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
          home: Scaffold(
            body: admin ? const AdminScreen() : const CommunitiesScreen(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tap(tester, find.text(admin ? 'Moderation' : 'Forums'));
    if (!admin) await tap(tester, find.text(post.title));
  }

  testWidgets('screen readers get one rating action and the confirmed count', (
    tester,
  ) async {
    await open(tester, reduced: false);
    expect(find.bySemanticsLabel('Rate Helpful'), findsNWidgets(2));
    await tap(tester, find.text('Helpful · 0').first);
    expect(
      tester.getSemantics(find.bySemanticsLabel('Withdraw Helpful rating')),
      isSemantics(value: '1 rating', isSelected: true, hasTapAction: true),
    );
    expect(find.bySemanticsLabel('Helpful · 1'), findsNothing);
    expect(find.bySemanticsLabel('Rate Helpful'), findsOneWidget);
  });

  testWidgets('verified readers can rate, withdraw and report from a thread', (
    tester,
  ) async {
    await open(tester, reduced: false);
    await tap(tester, find.text('Helpful · 0').first);
    await tap(tester, find.text('Credible · 0').first);
    await tap(tester, find.text('Helpful · 1'));
    await tap(tester, find.text('Helpful · 0').last);
    await tap(tester, icon('Report forum reply'));
    await tap(tester, find.text('Misleading information'));
    expect(find.text('Reported'), findsOneWidget);
    expect(icon('Report forum reply'), findsNothing);
    expect((await current()).replies.single.feedback.helpful, 1);
    await tap(tester, icon('Back'));
    expect(find.text('1 credible'), findsOneWidget);
    expect(find.text('1 helpful'), findsNothing);
  });

  testWidgets(
    'guests see counts and can report but cannot rate, including at large text',
    (tester) async {
      await state.forums.rate(post, ForumRating.credible, selected: true);
      login('u6');
      tester.view.physicalSize = const Size(340, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await open(tester, scale: 1.6);
      expect(find.text('1 Credible'), findsOneWidget);
      expect(find.textContaining('Helpful ·'), findsNothing);
      await tap(tester, icon('Report forum post'));
      await tap(tester, find.text('Off-topic'));
      expect((await current()).post.feedback.reported, isTrue);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'rating rejection leaves counts unchanged and rapid retries wait for server totals',
    (tester) async {
      final store = await remote();
      await open(tester);
      store.rejectTable = 'forum_ratings';
      await tap(tester, find.text('Helpful · 0').first);
      expect(store.writes, isEmpty);
      expect(find.text('Helpful · 0'), findsNWidgets(2));
      store.rejectTable = null;
      store.feedback = const ForumFeedback(helpful: 5, myHelpful: true);
      store.writeDelay = Completer<void>();
      await tester.tap(find.text('Helpful · 0').first);
      await tester.tap(find.text('Helpful · 0').first);
      await tester.pump();
      expect(find.text('Helpful · 5'), findsNothing);
      expect(find.bySemanticsLabel('Saving Helpful rating'), findsOneWidget);
      expect(find.bySemanticsLabel('Saving Credible rating'), findsNothing);
      store.writeDelay!.complete();
      await tester.pumpAndSettle();
      expect(store.writes, hasLength(1));
      expect(find.text('Helpful · 5'), findsOneWidget);
      expect(find.bySemanticsLabel('Saving Helpful rating'), findsNothing);
    },
  );

  testWidgets('late reply acknowledgement preserves a confirmed rating', (
    tester,
  ) async {
    final store = await remote();
    await open(tester);
    final delay = store.writeDelay = Completer<void>();
    await tester.enterText(find.byType(TextField), 'Next reply');
    await tester.pump();
    await tap(tester, find.text('Reply'));
    store.writeDelay = null;
    store.feedback = const ForumFeedback(helpful: 1, myHelpful: true);
    await tap(tester, find.text('Helpful · 0').first);
    expect(find.text('Helpful · 1'), findsOneWidget);
    delay.complete();
    await tester.pumpAndSettle();
    expect(find.text('Helpful · 1'), findsOneWidget);
    expect(find.text('Next reply'), findsOneWidget);
  });

  testWidgets(
    'demotion closes the Profile console and its open moderation sheet',
    (tester) async {
      final store = await remote(admin: true);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(375, 812);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      await tester.pumpWidget(
        ChangeNotifierProvider<AppState>.value(
          value: state,
          child: const MaterialApp(home: AppShell()),
        ),
      );
      await tester.pumpAndSettle();
      await tap(tester, find.bySemanticsLabel('Profile').hitTestable());
      await tap(tester, find.text('Admin tools'));
      await tap(tester, find.text('Moderation'));
      await tap(tester, find.text('Review reply'));
      expect(find.text(reply.body), findsOneWidget);
      await tap(tester, find.text('Remove content').last);
      expect(find.text('Remove content?'), findsOneWidget);
      store.role = PlatformRole.member;
      await state.refresh();
      await tester.pumpAndSettle();
      expect(find.byType(AdminScreen, skipOffstage: false), findsNothing);
      expect(find.text('Admin tools', skipOffstage: false), findsNothing);
      expect(find.text('Remove content?'), findsNothing);
      expect(find.text(reply.body, skipOffstage: false), findsNothing);
      expect(find.text('My groups').hitTestable(), findsOneWidget);
      expect(store.writes, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );

  testWidgets('retry loads the reported reply without deciding it', (
    tester,
  ) async {
    final store = await remote(admin: true);
    store.offline = true;
    await open(tester, admin: true);
    await tap(tester, find.text('Review reply'));
    expect(find.text(reply.body), findsNothing);
    store.offline = false;
    await tap(tester, find.text('Couldn’t load content. Retry'));
    expect(tester.takeException(), isNull);
    expect(find.text(reply.body), findsOneWidget);
    expect(store.writes, isEmpty);
  });

  testWidgets('admin inspects the reported reply and confirms removal', (
    tester,
  ) async {
    final store = await remote(admin: true);
    await open(tester, admin: true);
    await tap(tester, find.text('Review reply'));
    expect(find.text(reply.body), findsOneWidget);
    await tap(tester, find.text('Remove content').last);
    await tap(tester, find.text('Cancel'));
    expect(store.writes, isEmpty);
    await tap(tester, find.text('Remove content').last);
    await tap(tester, find.text('Remove'));
    expect(store.writes.single.$3, {'rid': 'r', 'remove_content': true});
    expect(find.text('Review reply'), findsNothing);
  });
}
