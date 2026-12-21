import 'dart:async';

import 'package:evyahe/core/theme/app_motion.dart';
import 'package:evyahe/core/widgets/basics.dart';
import 'package:evyahe/data/models.dart';
import 'package:evyahe/data/remote/remote_store.dart';
import 'package:evyahe/features/auth/auth_screen.dart';
import 'package:evyahe/features/community/community_detail_screen.dart';
import 'package:evyahe/features/engagement/voice_screens.dart';
import 'package:evyahe/features/events/event_detail_screen.dart';
import 'package:evyahe/features/home/search_screen.dart';
import 'package:evyahe/features/profile/profile_screen.dart';
import 'package:evyahe/features/shared/shared_widgets.dart';
import 'package:evyahe/state/app_state.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

class _PendingProviders extends AppState {
  final response = Completer<Set<String>>();

  @override
  Future<Set<String>> oauthProviders() => response.future;
}

class _PendingSignIn extends AppState {
  final response = Completer<void>();
  int requests = 0;

  @override
  Future<void> signInWithPassword(String email, String password) {
    requests++;
    return response.future;
  }
}

AppState _member() {
  final state = AppState();
  state.signIn(state.demoAccounts.first);
  return state;
}

Widget _app(AppState state, Widget home, {bool reduced = false}) {
  return ChangeNotifierProvider(
    create: (_) => state,
    child: MaterialApp(
      builder: (context, navigator) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: reduced),
        child: navigator!,
      ),
      home: home,
    ),
  );
}

void main() {
  const mobile = TargetPlatformVariant({
    TargetPlatform.android,
    TargetPlatform.iOS,
  });

  testWidgets(
    'later rows are immediately tappable and keep their state when reordered',
    (tester) async {
      var taps = 0;
      Widget list(List<int> ids) => MaterialApp(
        home: Column(
          children: [
            for (final (index, id) in ids.indexed)
              FadeIn.list(
                key: ValueKey(id),
                index: index,
                child: GestureDetector(
                  onTap: () => taps++,
                  child: Text('Row $id'),
                ),
              ),
          ],
        ),
      );
      await tester.pumpWidget(list([1, 2, 3, 4, 5]));
      expect(find.byType(AppFade), findsNWidgets(4));
      final row = find.text('Row 5');
      final original = tester.element(row);
      await tester.tap(row);
      expect(taps, 1);
      await tester.pumpAndSettle();
      await tester.pumpWidget(list([5, 1, 2, 3, 4]));
      expect(tester.element(row), same(original));
      expect(row.hitTestable(), findsOneWidget);
    },
  );

  testWidgets(
    'search distinguishes same-named events without staggering matches',
    (tester) async {
      final state = _member();
      for (final event in state.upcomingEvents.take(2)) {
        event.title = 'Weekend meet';
      }
      await tester.pumpWidget(_app(state, const SearchScreen()));
      await tester.enterText(find.byType(TextField), 'Weekend meet');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      final matches = find.descendant(
        of: find.byType(AppCard),
        matching: find.text('Weekend meet'),
      );
      expect(matches.hitTestable(), findsNWidgets(2));
      await tester.enterText(find.byType(TextField), 'Weekend');
      await tester.pump();
      expect(matches.hitTestable(), findsNWidgets(2));
    },
  );

  testWidgets(
    'concern details stay mounted through a reversal and stop accepting input on close',
    (tester) async {
      final state = _member();
      final concern = state.concerns.firstWhere((item) => item.id == 'k3');
      await tester.pumpWidget(
        _app(
          state,
          Scaffold(
            body: ListView(children: [ConcernCard(concern: concern)]),
          ),
        ),
      );
      final title = find.text(concern.title);
      final details = find.text(concern.details);
      final card = find.byType(ConcernCard);
      final collapsed = tester.getSize(card).height;
      await tester.tap(title);
      await tester.pumpAndSettle();
      final expanded = tester.getSize(card).height;
      final original = tester.element(details);
      expect(expanded, greaterThan(collapsed));
      await tester.tap(title);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 55));
      expect(
        tester.getSize(card).height,
        inExclusiveRange(collapsed, expanded),
      );
      expect(details.hitTestable(), findsNothing);
      expect(find.semantics.byLabel('Report this concern'), findsNothing);
      await tester.tap(title);
      await tester.pumpAndSettle();
      expect(tester.element(details), same(original));
      expect(tester.getSize(card).height, expanded);
      await tester.tap(find.text('Support'));
      await tester.pumpAndSettle();
      expect(concern.supporters, contains(state.me.id));
      expect(find.text('+${concern.supporters.length}'), findsOneWidget);
      expect(details, findsOneWidget);
      await tester.tap(title);
      await tester.pumpAndSettle();
      expect(details, findsNothing);
      expect(tester.getSize(card).height, collapsed);
    },
    variant: mobile,
  );

  testWidgets('reduced motion opens and closes without intermediate frames', (
    tester,
  ) async {
    final state = _member();
    final item = state.concerns.last;
    await tester.pumpWidget(
      _app(state, Scaffold(body: ConcernCard(concern: item)), reduced: true),
    );
    await tester.tap(find.text(item.title));
    await tester.pump();
    expect(find.text(item.details).hitTestable(), findsOneWidget);
    await tester.tap(find.text(item.title));
    await tester.pump();
    expect(find.text(item.details), findsNothing);
  });

  testWidgets(
    'enabling reduced motion finishes an expansion without replaying it',
    (tester) async {
      final state = _member();
      Widget panel({required bool expanded, bool reduced = false}) => _app(
        state,
        Scaffold(
          body: Column(
            children: [
              AppReveal(
                expanded: expanded,
                builder: (_) => const SizedBox(height: 100),
              ),
            ],
          ),
        ),
        reduced: reduced,
      );
      double height() => tester.getSize(find.byType(AppReveal)).height;
      await tester.pumpWidget(panel(expanded: false));
      await tester.pumpWidget(panel(expanded: true));
      await tester.pump(AppMotion.standard ~/ 2);
      expect(height(), inExclusiveRange(0, 100));
      await tester.pumpWidget(panel(expanded: true, reduced: true));
      expect(height(), 100);
      expect(tester.binding.transientCallbackCount, 0);
      await tester.pumpWidget(panel(expanded: true));
      expect(height(), 100);
    },
  );

  testWidgets(
    'registration retains the chosen role and typed name across form switches',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(800, 1100));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(_app(AppState(), const AuthScreen()));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, 'Test member');
      await tester.tap(find.text('Change'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Service provider'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
      Finder tab(String label) => find.descendant(
        of: find.byType(SegmentedTabs),
        matching: find.text(label),
      );
      await tester.tap(tab('Sign in'));
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsNWidgets(2));
      await tester.tap(tab('Create account'));
      await tester.pumpAndSettle();
      expect(find.text('Test member'), findsOneWidget);
      expect(find.text('Service provider'), findsOneWidget);
    },
  );

  testWidgets('quick helpful vote changes follow the latest count', (
    tester,
  ) async {
    final state = _member();
    final votes = <String>{};
    await tester.pumpWidget(
      _app(
        state,
        Scaffold(
          body: HelpfulButton(votes: votes, type: 'review', id: 'test'),
        ),
      ),
    );
    for (var i = 0; i < 3; i++) {
      await tester.tap(find.byType(HelpfulButton));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 35));
    }
    await tester.pumpAndSettle();
    expect(votes, {state.me.id});
    expect(find.text('Helpful · 1'), findsOneWidget);
    expect(find.text('Helpful · 0'), findsNothing);
  });

  testWidgets('RSVP action and attendance update together without stale taps', (
    tester,
  ) async {
    final state = _member();
    final event = state.events.firstWhere((e) => e.id == 'e2');
    await tester.pumpWidget(_app(state, EventDetailScreen(eventId: event.id)));
    await tester.pumpAndSettle();
    expect(find.text('RSVP').hitTestable(), findsOneWidget);
    state.rsvp(event, 75);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.text('RSVP'), findsOneWidget);
    expect(find.text('RSVP').hitTestable(), findsNothing);
    expect(find.text('Cancel RSVP').hitTestable(), findsOneWidget);
    await tester.pumpAndSettle();
    expect(
      find.text('${event.attendeeCount} of ${event.capacity} places taken'),
      findsOneWidget,
    );
    state.cancelRsvp(event);
    await tester.pumpAndSettle();
    expect(find.text('RSVP').hitTestable(), findsOneWidget);
    expect(find.text('Cancel RSVP'), findsNothing);
  });

  testWidgets(
    'quorum progress animates while the actual vote total updates immediately',
    (tester) async {
      final state = _member();
      final proposal = state.proposals.firstWhere((p) => p.id == 'pr1');
      await tester.pumpWidget(
        _app(
          state,
          CommunityDetailScreen(
            communityId: proposal.communityId,
            initialTab: 'Polls',
          ),
        ),
      );
      await tester.pumpAndSettle();
      LinearProgressIndicator bar() => tester.widget(
        find.descendant(
          of: find.byKey(ValueKey(proposal.id)),
          matching: find.byType(LinearProgressIndicator),
        ),
      );
      expect(bar().value, 0.8);
      state.castVote(proposal, [0]);
      await tester.pump();
      await tester.pump(AppMotion.standard ~/ 2);
      expect(bar().value, inExclusiveRange(0.8, 1));
      expect(bar().semanticsValue, '100%');
      expect(find.text('5 votes of 5 needed for quorum'), findsOneWidget);
      await tester.pumpAndSettle();
      expect(bar().value, 1);
    },
  );

  for (final reduced in [false, true]) {
    testWidgets(
      'delayed sign-in options preserve entered email, reduced: $reduced',
      (tester) async {
        final state = _PendingProviders();
        await tester.pumpWidget(
          _app(
            state,
            const AuthScreen(startWithSignIn: true),
            reduced: reduced,
          ),
        );
        await tester.pumpAndSettle();
        final email = find.byType(TextField).first;
        await tester.enterText(email, 'driver@example.invalid');
        final before = tester.getTopLeft(email).dy;
        state.response.complete({'apple', 'google'});
        await tester.pump();
        await tester.pump();
        final firstFrame = tester.getTopLeft(email).dy;
        await tester.pumpAndSettle();
        final after = tester.getTopLeft(email).dy;
        expect(after, greaterThan(before));
        expect(firstFrame, reduced ? after : before);
        expect(find.text('Continue with Apple'), findsOneWidget);
        expect(find.text('Continue with Google'), findsOneWidget);
        expect(find.text('driver@example.invalid'), findsOneWidget);
      },
      variant: mobile,
    );

    testWidgets('profile completion removes the notice, reduced: $reduced', (
      tester,
    ) async {
      final state = _member();
      state.me.verification = VerificationStatus.none;
      await tester.pumpWidget(
        _app(state, const ProfileScreen(), reduced: reduced),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('Finish your profile'), findsOneWidget);
      final edit = find.text('Edit profile');
      final before = tester.getTopLeft(edit).dy;
      state.submitVerification();
      await tester.pump();
      final firstFrame = tester.getTopLeft(edit).dy;
      await tester.pumpAndSettle();
      final after = tester.getTopLeft(edit).dy;
      expect(after, lessThan(before));
      expect(firstFrame, reduced ? after : before);
      expect(find.textContaining('Finish your profile'), findsNothing);
      expect(edit.hitTestable(), findsOneWidget);
    }, variant: mobile);

    testWidgets(
      'sign-in waits for the request and recovers from failure, reduced: $reduced',
      (tester) async {
        final state = _PendingSignIn();
        await tester.pumpWidget(
          _app(
            state,
            const AuthScreen(startWithSignIn: true),
            reduced: reduced,
          ),
        );
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byType(TextField).first,
          'member@example.org',
        );
        await tester.enterText(find.byType(TextField).last, 'Sample1234');
        await tester.pumpAndSettle();
        final submit = find.byType(AppButton);
        final size = tester.getSize(submit);
        await tester.tap(submit);
        await tester.pump();
        await tester.pump(const Duration(seconds: 2));
        expect(find.text('Please wait'), findsOneWidget);
        expect(
          find.byType(CircularProgressIndicator),
          reduced ? findsNothing : findsOneWidget,
        );
        expect(tester.getSize(submit), size);
        await tester.tap(submit);
        expect(state.requests, 1);
        state.response.completeError(RemoteException('Try again'));
        await tester.pumpAndSettle();
        expect(find.byType(AppLoadingIndicator), findsNothing);
        expect(find.text('Try again'), findsOneWidget);
        expect(tester.widget<AppButton>(submit).onTap, isNotNull);
      },
      variant: mobile,
    );
  }
}
