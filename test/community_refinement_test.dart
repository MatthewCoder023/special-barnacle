import 'dart:async';

import 'package:evyahe/core/theme/app_motion.dart';
import 'package:evyahe/core/widgets/basics.dart';
import 'package:evyahe/data/models.dart';
import 'package:evyahe/features/community/communities_screen.dart';
import 'package:evyahe/features/community/community_detail_screen.dart';
import 'package:evyahe/features/engagement/discussion_screens.dart';
import 'package:evyahe/features/engagement/proposal_screens.dart';
import 'package:evyahe/features/shared/shared_widgets.dart';
import 'package:evyahe/state/app_state.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'backend_test.dart' show FakeStore;

void main() {
  late AppState state;
  setUp(() {
    state = AppState();
    state.signIn(state.userById('u1')!);
    addTearDown(state.dispose);
  });

  Future<void> open(
    WidgetTester tester,
    Widget child, {
    bool reduced = false,
    double scale = 1,
    Size size = const Size(360, 720),
    AppState? remote,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ChangeNotifierProvider<AppState>.value(
        value: remote ?? state,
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
          home: child,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder target) async {
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  for (final reduced in [true, false]) {
    testWidgets(
      'shortcuts reveal selected sections without moving the header, reduced $reduced',
      (tester) async {
        final requests = ValueNotifier<String?>(null);
        addTearDown(requests.dispose);
        await open(
          tester,
          Scaffold(body: CommunitiesScreen(viewRequest: requests)),
          reduced: reduced,
          scale: 1.9,
          size: const Size(320, 740),
        );
        final header = find.text('Community');
        final top = tester.getTopLeft(header).dy;
        expect(tester.getSemantics(header), isSemantics(isHeader: true));
        expect(find.text('Events').hitTestable(), findsNothing);
        for (final name in [
          'Events',
          'Petitions',
          'Forums',
          'Chats',
          'My groups',
        ]) {
          requests.value = name;
          await tester.pump();
          if (reduced) {
            await tester.pump();
          } else {
            await tester.pumpAndSettle();
          }
          final active = find.text(name).hitTestable();
          expect(active, findsOneWidget);
          expect(
            tester.getSemantics(active),
            isSemantics(isSelected: true, hasTapAction: true),
          );
          expect(tester.getTopLeft(header).dy, top);
          expect(tester.takeException(), isNull);
        }
      },
    );
  }

  testWidgets(
    'a group shortcut to Members keeps the selected tab visible on resize',
    (tester) async {
      await open(
        tester,
        const CommunityDetailScreen(communityId: 'c1', initialTab: 'Members'),
        size: const Size(410, 1040),
        scale: 1.5,
      );
      final active = find
          .descendant(of: find.byType(PillRow), matching: find.text('Members'))
          .hitTestable();
      expect(active, findsOneWidget);
      tester.view.physicalSize = const Size(320, 1040);
      await tester.pumpAndSettle();
      expect(active, findsOneWidget);
      expect(tester.getSemantics(active), isSemantics(isSelected: true));
      expect(tester.takeException(), isNull);
    },
  );

  for (final reduced in [false, true]) {
    testWidgets(
      'group description expands in place, reduced motion $reduced',
      (tester) async {
        final group = state.communityById('c1')!;
        group.description = 'Group drives and charging stops in Laguna. ' * 4;
        await open(
          tester,
          Scaffold(
            body: ListView(children: [CommunityCard(community: group)]),
          ),
          reduced: reduced,
          scale: 1.5,
          size: const Size(320, 800),
        );
        final card = find.byType(CommunityCard);
        final initial = tester.getSize(card).height;
        await tester.tap(find.text('Read more'));
        await tester.pump();
        await tester.pump(AppMotion.standard ~/ 2);
        final middle = tester.getSize(card).height;
        await tester.pumpAndSettle();
        final end = tester.getSize(card).height;
        expect(end, greaterThan(initial));
        expect(middle, reduced ? equals(end) : inExclusiveRange(initial, end));
        expect(find.byType(CommunityDetailScreen), findsNothing);
        await tap(tester, find.text('Show less'));
        expect(tester.getSize(card).height, initial);
        await tap(tester, find.text(group.name));
        expect(find.byType(CommunityDetailScreen), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant({
        TargetPlatform.iOS,
        TargetPlatform.android,
      }),
    );
  }

  testWidgets('discussion topics update cards and show a real empty state', (
    tester,
  ) async {
    await open(
      tester,
      const CommunityDetailScreen(communityId: 'c1'),
      size: const Size(430, 1200),
    );
    Finder topic(String name) =>
        find.descendant(of: find.byType(PillRow), matching: find.text(name));
    await tap(tester, topic('Charging'));
    expect(
      tester
          .widget<DiscussionCard>(find.byType(DiscussionCard))
          .discussion
          .topic,
      'Charging',
    );
    await tap(tester, topic('Maintenance'));
    expect(find.byType(DiscussionCard), findsNothing);
    expect(find.text('No discussions here yet'), findsOneWidget);
    await tap(tester, topic('All'));
    expect(find.byType(DiscussionCard), findsWidgets);
  });

  testWidgets(
    'long threads build replies lazily and keep helpful votes and reply posting',
    (tester) async {
      final discussion = state.discussions.firstWhere((d) => d.id == 'd1');
      discussion.replies.clear();
      for (var i = 0; i < 150; i++) {
        discussion.replies.add(
          Reply(
            id: 'response$i',
            authorId: 'u2',
            body: 'Charging update $i',
            createdAt: DateTime(2026, 1, 1, 1, i),
          ),
        );
      }
      await open(
        tester,
        DiscussionDetailScreen(discussionId: discussion.id),
        size: const Size(320, 740),
        scale: 1.4,
      );
      expect(find.text('Charging update 149'), findsNothing);
      expect(find.byType(HelpfulButton).evaluate().length, lessThan(10));
      await tap(tester, find.byType(HelpfulButton).first);
      expect(discussion.helpful, contains('u1'));
      await tester.enterText(find.byType(TextField), 'More details');
      await tester.pump();
      await tester.tap(find.text('Reply'));
      await tester.pumpAndSettle();
      expect(discussion.replies.last.body, 'More details');
      expect(find.text('151 replies'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  for (final reject in [true, false]) {
    testWidgets('server confirmation controls vote feedback, reject $reject', (
      tester,
    ) async {
      final store = FakeStore()..isSignedIn = true;
      final app = AppState.remote(store);
      addTearDown(app.dispose);
      await app.restoreSession();
      final gate = store.writeDelay = Completer<void>();
      if (reject) store.rejectTable = 'votes';
      await open(
        tester,
        ProposalDetailScreen(proposalId: app.proposals.single.id),
        remote: app,
        reduced: true,
        size: const Size(410, 1200),
      );
      await tap(tester, find.text('A').first);
      await tester.tap(find.text('Submit vote'));
      await tester.pump();
      expect(find.text('Your vote is recorded.'), findsNothing);
      expect(find.text('You voted'), findsNothing);
      gate.complete();
      await tester.pumpAndSettle();
      expect(find.text('You voted'), reject ? findsNothing : findsOneWidget);
      expect(
        find.text('Your vote is recorded.'),
        reject ? findsNothing : findsOneWidget,
      );
      if (!reject) {
        expect(
          tester
              .widget<LinearProgressIndicator>(
                find.descendant(
                  of: find.byType(QuorumProgress),
                  matching: find.byType(LinearProgressIndicator),
                ),
              )
              .value,
          1,
        );
      }
    });
  }
}
