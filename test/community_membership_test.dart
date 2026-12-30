import 'package:evyahe/core/widgets/basics.dart';
import 'package:evyahe/core/widgets/overlays.dart' as overlays;
import 'package:evyahe/data/models.dart';
import 'package:evyahe/features/community/community_detail_screen.dart';
import 'package:evyahe/state/app_state.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

void main() {
  late AppState state;
  late Community circle, owners, convoy, phev;

  void asUser(String id) => state.signIn(state.userById(id)!);

  Future<Community?> create({Community? parent}) => state.createCommunity(
    name: 'NCR drivers',
    type: CommunityType.region,
    description: 'Meetups',
    rules: 'Be kind',
    joinPolicy: JoinPolicy.open,
    requiresVerification: false,
    parent: parent,
  );

  setUp(() {
    state = AppState();
    addTearDown(state.dispose);
    circle = state.communityById('c1')!;
    owners = state.communityById('c2')!;
    convoy = state.communityById('t1')!;
    phev = state.communityById('t2')!;
  });

  test(
    'pending creators can see their application without gaining powers',
    () async {
      asUser('u1');
      final created = (await create())!;
      expect(state.myPendingCommunities, contains(created));
      expect(state.managedGroups, isNot(contains(created)));
      expect(state.canManage(created), isFalse);
      expect(await create(parent: created), isNull);
      expect(await create(parent: circle), isNull);
      asUser('u2');
      expect(await state.join(created), isFalse);
      expect(state.myPendingCommunities, isNot(contains(created)));
      final child = (await create(parent: circle))!;
      expect(state.isLeaderOf(child), isTrue);
      expect(await create(parent: child), isNull);
      created.status = ApprovalStatus.rejected;
      expect(await state.join(created), isFalse);
    },
  );

  test('signed-out and detached groups never authorize writes', () async {
    asUser('u2');
    final stale = circle;
    state.communities.remove(stale);
    expect(state.canManage(stale), isFalse);
    expect(await state.removeMember(stale, 'u1'), isFalse);
    state.communities.add(stale);
    state.signOut();
    expect(state.roleIn(circle), isNull);
    expect(await state.leave(circle), isFalse);
    expect(await state.join(owners), isFalse);
    expect(await state.setRole(circle, 'u1', GroupRole.officer), isFalse);
    expect(await create(), isNull);
    expect(circle.members['u1'], GroupRole.member);
    expect(circle.members['u2'], GroupRole.leader);
  });

  test('guest access is open-only and never grants moderation', () async {
    asUser('u6');
    expect(await state.join(convoy), isFalse);
    expect(await state.join(circle), isTrue);
    expect(await state.join(circle), isFalse);
    expect(await state.join(convoy), isTrue);
    expect(await state.join(owners), isFalse);
    expect(await create(), isNull);
    asUser('u2');
    expect(await state.setRole(circle, 'u6', GroupRole.officer), isFalse);
    circle.members['u6'] = GroupRole.officer;
    asUser('u6');
    expect(state.canManage(circle), isFalse);
    expect(state.managedGroups, isEmpty);
    asUser('u7');
    expect(await state.join(circle), isFalse);
    expect(await create(), isNull);
  });

  test(
    'approval rechecks eligibility, requires a request and notifies once',
    () async {
      asUser('u2');
      expect(await state.join(owners), isTrue);
      expect(state.hasRequested(owners), isTrue);
      expect(await state.join(owners), isFalse);
      expect(await state.cancelRequest(owners), isTrue);
      expect(await state.cancelRequest(owners), isFalse);
      asUser('u3');
      expect(await state.decideRequest(owners, 'u2', approve: true), isFalse);
      asUser('u2');
      expect(await state.join(owners), isTrue);
      state.me.verification = VerificationStatus.pending;
      asUser('u3');
      expect(await state.decideRequest(owners, 'u2', approve: true), isFalse);
      expect(owners.joinRequests, contains('u2'));
      expect(owners.members, isNot(contains('u2')));
      state.userById('u2')!.verification = VerificationStatus.verified;
      final before = state.notifications.length;
      expect(await state.decideRequest(owners, 'u2', approve: true), isTrue);
      expect(await state.decideRequest(owners, 'u2', approve: false), isFalse);
      expect(owners.joinRequests, isNot(contains('u2')));
      expect(owners.members['u2'], GroupRole.member);
      expect(owners.joinedAt, contains('u2'));
      expect(state.notifications.length, before + 1);
      expect(state.notifications.last.title, 'Request approved');
    },
  );

  test(
    'officers review members but cannot edit rules or manage peers',
    () async {
      asUser('u2');
      expect(await state.setRole(circle, 'u5', GroupRole.officer), isTrue);
      expect(await state.setRole(circle, 'u5', GroupRole.officer), isFalse);
      expect(await state.setRole(circle, 'u5', GroupRole.leader), isFalse);
      state.updateGroupSettings(
        circle,
        joinPolicy: JoinPolicy.approval,
        rules: 'Original',
      );
      asUser('u3');
      expect(await state.join(circle), isTrue);
      asUser('u4');
      state.updateGroupSettings(circle, rules: 'Changed');
      expect(circle.rules, 'Original');
      expect(await state.setRole(circle, 'u5', GroupRole.member), isFalse);
      expect(await state.removeMember(circle, 'u5'), isFalse);
      expect(await state.removeMember(circle, 'u2'), isFalse);
      expect(await state.removeMember(circle, 'u4'), isFalse);
      expect(await state.decideRequest(circle, 'u3', approve: true), isTrue);
      expect(await state.removeMember(circle, 'u3'), isTrue);
      asUser('u2');
      expect(await state.removeMember(circle, 'u5'), isTrue);
      expect(await state.leave(circle), isFalse);
      expect(await state.removeMember(circle, 'u4'), isFalse);
      asUser('u4');
      expect(await state.leave(circle), isFalse);
      expect(state.isLeaderOf(phev), isTrue);
    },
  );

  test(
    'parent exit clears tribe memberships, dates and outstanding requests',
    () async {
      phev.joinPolicy = JoinPolicy.approval;
      asUser('u1');
      expect(await state.join(phev), isTrue);
      expect(await state.leave(circle), isTrue);
      for (final group in [circle, convoy, phev]) {
        expect(group.members, isNot(contains('u1')));
        expect(group.joinedAt, isNot(contains('u1')));
        expect(group.joinRequests, isNot(contains('u1')));
      }
      expect(state.isMemberOf(owners), isTrue);
      expect(await state.join(circle), isTrue);
      expect(state.isMemberOf(convoy), isFalse);
      asUser('u2');
      expect(await state.removeMember(circle, 'u9'), isTrue);
      expect(convoy.members, isNot(contains('u9')));
      expect(convoy.joinedAt, isNot(contains('u9')));
    },
  );

  test(
    'missing parent membership blocks stale tribe authority and requests',
    () async {
      asUser('u4');
      circle.members.remove('u4');
      expect(state.canManage(phev), isFalse);
      expect(state.isMemberOf(convoy), isFalse);
      convoy.joinRequests.add('u3');
      asUser('u2');
      expect(await state.decideRequest(convoy, 'u3', approve: true), isFalse);
      expect(await state.decideRequest(convoy, 'u3', approve: false), isTrue);
      state.communities.remove(circle);
      expect(state.canManage(convoy), isFalse);
    },
  );

  test(
    'moderation and participation stop when the role or membership ends',
    () async {
      asUser('u2');
      state.postAnnouncement(circle, 'Meetup', 'Saturday', pinned: false);
      final notice = state.announcements.last;
      asUser('u4');
      state.togglePin(notice);
      expect(notice.pinned, isTrue);
      asUser('u1');
      state.togglePin(notice);
      expect(notice.pinned, isTrue);
      state.postDiscussion(
        circle,
        title: 'Trip',
        body: 'Hi',
        topic: 'EVs',
        isQuestion: false,
      );
      final post = state.discussions.last;
      state.addReply(post, 'Before leaving');
      expect(await state.leave(circle), isTrue);
      state.addReply(post, 'After leaving');
      expect(post.replies, hasLength(1));
      final event = state.events.first;
      expect(
        state.createEvent(
          community: circle,
          title: 'Meetup',
          type: event.type,
          description: '',
          start: event.start,
          venue: event.venue,
          capacity: 10,
          visibility: event.visibility,
        ),
        isNull,
      );
    },
  );

  Future<void> openMembers(WidgetTester tester, Community c) async {
    await tester.pumpWidget(
      ChangeNotifierProvider<AppState>.value(
        value: state,
        child: MaterialApp(
          home: Scaffold(
            body: CommunityDetailScreen(
              communityId: c.id,
              initialTab: 'Members',
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('group actions follow the active role on an open screen', (
    tester,
  ) async {
    asUser('u2');
    await openMembers(tester, circle);
    final menu = find.byType(overlays.MenuButton<String>);
    List<String> actions() => tester
        .widget<overlays.MenuButton<String>>(menu)
        .items
        .map((item) => item.value)
        .toList();
    expect(actions(), ['tribe', 'insights', 'settings']);
    asUser('u4');
    await tester.pumpAndSettle();
    expect(actions(), ['tribe', 'insights', 'leave']);
    asUser('u1');
    await tester.pumpAndSettle();
    expect(actions(), ['leave']);
    asUser('u6');
    await tester.pumpAndSettle();
    expect(menu, findsNothing);
  });

  testWidgets('open groups expose counts but hide the roster after leaving', (
    tester,
  ) async {
    asUser('u1');
    await openMembers(tester, circle);
    expect(find.text('Rafael Cruz'), findsOneWidget);
    await state.leave(circle);
    await tester.pumpAndSettle();
    expect(find.text('Rafael Cruz'), findsNothing);
    expect(find.text('${circle.memberCount} members'), findsOneWidget);
  });

  testWidgets('approval stays disabled until verification is restored', (
    tester,
  ) async {
    asUser('u3');
    await openMembers(tester, owners);
    AppButton button(String label) =>
        tester.widget<AppButton>(find.widgetWithText(AppButton, label));
    expect(button('Approve').onTap, isNull);
    expect(button('Decline').onTap, isNotNull);
    state.userById('u9')!.verification = VerificationStatus.verified;
    state.signIn(state.me);
    await tester.pumpAndSettle();
    expect(button('Approve').onTap, isNotNull);
  });
}
