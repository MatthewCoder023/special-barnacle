import 'package:evyahe/core/widgets/basics.dart';
import 'package:evyahe/data/models.dart';
import 'package:evyahe/features/community/communities_screen.dart';
import 'package:evyahe/features/community/community_detail_screen.dart';
import 'package:evyahe/state/app_state.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

void main() {
  late AppState state;
  late Community circle, owners;

  void asUser(String id) => state.signIn(state.userById(id)!);

  setUp(() {
    state = AppState();
    addTearDown(state.dispose);
    circle = state.communityById('c1')!;
    owners = state.communityById('c2')!;
    asUser('u2');
  });

  Future<void> open(
    WidgetTester tester, {
    bool members = false,
    bool reduced = false,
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
            body: members
                ? CommunityDetailScreen(
                    communityId: circle.id,
                    initialTab: 'Members',
                  )
                : const CommunitiesScreen(),
          ),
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

  Future<void> search(WidgetTester tester, String query) async {
    await tester.enterText(find.byType(TextField), query);
    await tester.pumpAndSettle();
  }

  Finder options() => find.byWidgetPredicate(
    (widget) => widget is Pressable && widget.label == 'Member options',
  );

  test(
    'Co-Leader assignments are local to one group and keep stored role names',
    () async {
      expect(GroupRole.officer.name, 'officer');
      expect(GroupRole.officer.label, 'Co-Leader');
      final joined = circle.joinedAt['u1'];
      expect(await state.setRole(circle, 'u1', GroupRole.officer), isTrue);
      expect(
        state.notifications.last.body,
        'You are now a Co-Leader of ${circle.name}.',
      );
      asUser('u1');
      expect(state.canManage(circle), isTrue);
      expect(state.isLeaderOf(circle), isFalse);
      expect(state.canManage(owners), isFalse);
      expect(state.canManage(state.communityById('t1')!), isFalse);
      expect(state.isAdmin, isFalse);
      asUser('u2');
      expect(await state.setRole(circle, 'u1', GroupRole.member), isTrue);
      expect(
        state.notifications.last.body,
        'You are now a member of ${circle.name}.',
      );
      expect(circle.joinedAt['u1'], joined);
      asUser('u1');
      expect(state.canManage(circle), isFalse);
      expect(state.isMemberOf(circle), isTrue);
    },
  );

  testWidgets('group creation keeps the existing approval process', (
    tester,
  ) async {
    await open(tester);
    await tap(
      tester,
      find.byWidgetPredicate(
        (widget) =>
            widget is IconSquare && widget.label == 'Create an EV group',
      ),
    );
    await tester.enterText(find.byType(TextField).at(0), 'Cavite owners');
    await tester.enterText(
      find.byType(TextField).at(1),
      'EV owners in Cavite.',
    );
    await tap(tester, find.text('Region'));
    await tap(tester, find.text('Submit for approval'));
    final created = state.myPendingCommunities.single;
    expect(created.name, 'Cavite owners');
    expect(created.type, CommunityType.region);
    expect(created.members, {'u2': GroupRole.leader});
    expect(state.canManage(created), isFalse);
    expect(find.text(created.name), findsOneWidget);
    await tap(tester, find.text('Discover'));
    await search(tester, 'Cavite owners');
    expect(find.widgetWithText(CommunityCard, created.name), findsNothing);
    expect(
      find.widgetWithText(CommunityCard, 'South Luzon EV Riders'),
      findsOneWidget,
    );
  });

  testWidgets('open groups admit a guest without management access', (
    tester,
  ) async {
    asUser('u6');
    await open(tester);
    await tap(tester, find.text('Discover'));
    await tap(tester, find.text(circle.name));
    await tap(tester, find.text('Join'));
    expect(state.roleIn(circle), GroupRole.member);
    expect(find.text('You are a member'), findsOneWidget);
    expect(find.text('Announce'), findsNothing);
    expect(find.text('New post'), findsNothing);
    await tap(tester, find.text('Members'));
    expect(options(), findsNothing);
    expect(find.text('Requests'), findsNothing);
  });

  testWidgets(
    'discovery combines public EV criteria and type, excluding pending groups',
    (tester) async {
      await open(tester);
      await tap(tester, find.text('Discover'));
      await search(tester, '  calabarzon  LUZON ');
      expect(find.text('South Luzon EV Riders'), findsOneWidget);
      expect(find.text(owners.name), findsNothing);
      await tap(tester, find.text('Model').first);
      expect(find.text('No matching groups'), findsOneWidget);
      await search(tester, 'Dolphin Club Laguna');
      expect(find.text('No matching groups'), findsOneWidget);
      await search(tester, 'BYD 3');
      expect(find.text(owners.name), findsOneWidget);
      await tap(tester, find.byTooltip('Clear search'));
      expect(find.text(owners.name), findsOneWidget);
      expect(find.text(circle.name), findsNothing);
    },
  );

  testWidgets('Discover clears the type and search in one tap', (tester) async {
    await open(tester, reduced: true);
    await tap(tester, find.text('Discover'));
    await tap(tester, find.text('Model').first);
    await search(tester, 'does not exist');
    await tap(tester, find.text('Clear filters'));
    expect(find.text('Clear filters'), findsNothing);
    expect(find.byTooltip('Clear search'), findsNothing);
    expect(find.text(circle.name), findsOneWidget);
    expect(find.text(owners.name), findsOneWidget);
  });

  testWidgets('revoked Co-Leader cannot submit an open announcement form', (
    tester,
  ) async {
    asUser('u4');
    await open(tester);
    await tap(tester, find.text(circle.name));
    await tap(tester, find.text('Announce'));
    final previous = state.announcements.length;
    await tester.enterText(find.byType(TextField).first, 'New meetup');
    await tester.enterText(find.byType(TextField).last, 'This weekend');
    await tester.pumpAndSettle();
    expect(find.text('Post announcement'), findsOneWidget);
    circle.members['u4'] = GroupRole.member;
    state.signIn(state.me);
    await tester.pumpAndSettle();
    expect(find.text('Post announcement'), findsNothing);
    expect(
      find.text('You no longer have permission to post here.'),
      findsOneWidget,
    );
    expect(state.announcements, hasLength(previous));
  });

  testWidgets(
    'request can be tracked and cancelled without joining the group',
    (tester) async {
      await open(tester);
      await tap(tester, find.text('Discover'));
      await search(tester, 'Atto');
      await tap(tester, find.text(owners.name));
      await tap(tester, find.text('Request to join'));
      expect(state.requestedGroups, [owners]);
      expect(state.myGroups, isNot(contains(owners)));
      expect(find.text('Members'), findsNothing);
      await tap(
        tester,
        find.byWidgetPredicate(
          (widget) => widget is IconSquare && widget.label == 'Back',
        ),
      );
      await tap(tester, find.text('My groups'));
      expect(find.text('Request sent'), findsOneWidget);
      await tap(tester, find.text(owners.name));
      await tap(tester, find.text('Cancel'));
      expect(state.requestedGroups, isEmpty);
      expect(state.isMemberOf(owners), isFalse);
      expect(find.text('Request to join'), findsOneWidget);
    },
  );

  testWidgets(
    'review shortcut and applicant search respect group permissions',
    (tester) async {
      expect(await state.join(owners), isTrue);
      expect(state.requestsToReview(owners), 0);
      asUser('u3');
      await open(tester);
      expect(find.text('2 join requests'), findsOneWidget);
      await tap(tester, find.text(owners.name));
      await tap(tester, find.text('Review 2 requests'));
      await search(tester, 'rafael');
      expect(find.text('Ben Tan'), findsNothing);
      await tap(tester, find.text('Approve'));
      expect(owners.members['u2'], GroupRole.member);
      expect(owners.joinRequests, ['u9']);
      await search(tester, '');
      await tap(tester, find.text('Decline'));
      expect(state.requestsToReview(owners), 0);
      expect(find.text('Requests'), findsNothing);
      expect(find.text('Rafael Cruz'), findsOneWidget);
      expect(find.text('Ben Tan'), findsNothing);
    },
  );

  testWidgets(
    'leader can cancel, confirm and revoke through the existing roster',
    (tester) async {
      await open(tester, members: true);
      await search(tester, 'Mika');
      await tap(tester, options());
      await tap(tester, find.text('Make Co-Leader'));
      expect(find.textContaining('Only the Leader'), findsOneWidget);
      await tap(tester, find.text('Cancel'));
      expect(circle.members['u1'], GroupRole.member);
      await tap(tester, options());
      await tap(tester, find.text('Make Co-Leader'));
      await tap(tester, find.text('Make Co-Leader'));
      expect(circle.members['u1'], GroupRole.officer);
      await tap(tester, find.text('Leadership'));
      expect(find.text('Co-Leader'), findsOneWidget);
      await tap(tester, options());
      await tap(tester, find.text('Remove Co-Leader role'));
      await tap(tester, find.text('Remove role'));
      expect(circle.members['u1'], GroupRole.member);
      expect(find.text('No matches'), findsOneWidget);
    },
  );

  testWidgets('an open confirmation cannot outlive a leadership change', (
    tester,
  ) async {
    await open(tester, members: true);
    await search(tester, 'Mika');
    await tap(tester, options());
    await tap(tester, find.text('Make Co-Leader'));
    circle.members['u2'] = GroupRole.officer;
    await tap(tester, find.text('Make Co-Leader'));
    expect(circle.members['u1'], GroupRole.member);
    expect(find.textContaining('Group access changed'), findsOneWidget);
  });

  testWidgets(
    'Co-Leaders can remove ordinary members only, after confirmation',
    (tester) async {
      await state.setRole(circle, 'u5', GroupRole.officer);
      asUser('u4');
      await open(tester, members: true);
      await tap(tester, find.text('Leadership'));
      expect(options(), findsNothing);
      await tap(tester, find.text('All'));
      await search(tester, 'Mika');
      await tap(tester, options());
      expect(find.text('Make Co-Leader'), findsNothing);
      await tap(tester, find.text('Remove from group'));
      expect(circle.members, contains('u1'));
      await tap(tester, find.text('Remove member'));
      expect(circle.members, isNot(contains('u1')));
      expect(state.communityById('t1')!.members, isNot(contains('u1')));
      expect(owners.members, contains('u1'));
    },
  );

  testWidgets('narrow, large-text roster keeps Co-Leader actions accessible', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(340, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await open(tester, members: true, scale: 1.6, reduced: true);
    await search(tester, 'Jun');
    expect(find.text('Co-Leader'), findsOneWidget);
    await tap(tester, options());
    await tap(tester, find.text('Remove Co-Leader role'));
    await tap(tester, find.text('Cancel'));
    expect(circle.members['u4'], GroupRole.officer);
    expect(tester.takeException(), isNull);
  });

  testWidgets('discovery builds nearby cards and can search the last result', (
    tester,
  ) async {
    for (var i = 0; i < 180; i++) {
      state.communities.add(
        Community(
          id: 'g-$i',
          name: 'Drivers $i',
          type: CommunityType.region,
          description: 'NCR',
          rules: '',
          joinPolicy: JoinPolicy.open,
          createdAt: state.now,
        ),
      );
    }
    await open(tester);
    await tap(tester, find.text('Discover'));
    expect(
      find.byType(CommunityCard, skipOffstage: false).evaluate().length,
      lessThan(15),
    );
    await search(tester, 'Drivers 179');
    expect(find.widgetWithText(CommunityCard, 'Drivers 179'), findsOneWidget);
  });
}
