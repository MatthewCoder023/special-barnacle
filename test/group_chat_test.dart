import 'dart:async';

import 'package:evyahe/data/group_chat.dart';
import 'package:evyahe/data/models.dart';
import 'package:evyahe/data/remote/remote_store.dart';
import 'package:evyahe/data/remote/row_mapping.dart';
import 'package:evyahe/state/app_state.dart';
import 'package:flutter_test/flutter_test.dart';

import 'backend_test.dart' show FakeStore;

void main() {
  final unavailable = throwsA(isA<RemoteException>());

  group('group chat membership', () {
    late AppState state;
    late GroupChats chats;
    late Community circle, tribe, owners;

    void asUser(String id) => state.signIn(state.userById(id)!);

    Future<GroupChatSummary> summary(Community c) async =>
        (await chats.inbox()).singleWhere((s) => s.communityId == c.id);

    setUp(() {
      state = AppState();
      addTearDown(state.dispose);
      chats = state.groupChats;
      circle = state.communityById('c1')!;
      tribe = state.communityById('t1')!;
      owners = state.communityById('c2')!;
      asUser('u1');
    });

    test(
      'empty conversations follow active membership, including Tribes',
      () async {
        final inbox = await chats.inbox();
        expect(
          inbox.map((s) => s.communityId),
          unorderedEquals(state.myGroups.map((g) => g.id)),
        );
        expect(
          inbox.every((s) => s.unreadCount == 0 && s.latestMessage == null),
          isTrue,
        );
        expect(chats.canAccess(tribe), isTrue);
        expect(chats.canAccess(state.communityById('t2')!), isFalse);
        expect(chats.canModerate(circle), isFalse);
        circle.status = ApprovalStatus.pending;
        expect(chats.canAccess(tribe), isFalse);
        expect(chats.canAccess(circle), isFalse);
        expect((await chats.inbox()).single.communityId, owners.id);
        expect(chats.history(tribe), unavailable);
      },
    );

    test(
      'no private chat for guests, providers or pending group creators',
      () async {
        asUser('u6');
        expect(await state.join(circle), isTrue);
        expect(state.isMemberOf(circle), isTrue);
        for (final id in ['u6', 'u7']) {
          asUser(id);
          expect(await chats.inbox(), isEmpty);
          await expectLater(chats.send(circle, 'hello'), unavailable);
          await expectLater(chats.setMuted(circle, true), unavailable);
          await expectLater(chats.history(circle), unavailable);
        }
        asUser('u11');
        expect(chats.canAccess(state.myPendingCommunities.single), isFalse);
        state.signOut();
        expect(await chats.inbox(), isEmpty);
        await expectLater(chats.send(circle, 'hello'), unavailable);
      },
    );

    test(
      'approval, leave and rejoin do not restore old messages or preferences',
      () async {
        asUser('u2');
        expect(await state.join(owners), isTrue);
        expect(chats.canAccess(owners), isFalse);
        await expectLater(chats.history(owners), unavailable);
        asUser('u3');
        await chats.send(owners, 'Before admission');
        expect(await state.decideRequest(owners, 'u2', approve: true), isTrue);
        await chats.send(owners, 'After admission');
        asUser('u2');
        expect((await chats.history(owners)).single.body, 'After admission');
        expect((await summary(owners)).unreadCount, 1);
        await chats.setMuted(owners, true);
        expect(await state.leave(owners), isTrue);
        await expectLater(chats.send(owners, 'Left'), unavailable);
        asUser('u3');
        await chats.send(owners, 'While absent');
        asUser('u2');
        expect(await state.join(owners), isTrue);
        asUser('u3');
        expect(await state.decideRequest(owners, 'u2', approve: true), isTrue);
        asUser('u2');
        expect(await chats.history(owners), isEmpty);
        expect((await summary(owners)).muted, isFalse);
        expect((await summary(owners)).latestMessage, isNull);
      },
    );

    test(
      'parent removal revokes both chats and preserves shared history',
      () async {
        await chats.send(tribe, 'Meet at noon');
        asUser('u2');
        expect(await state.removeMember(circle, 'u1'), isTrue);
        expect((await chats.history(tribe)).single.body, 'Meet at noon');
        asUser('u1');
        expect(chats.canAccess(circle), isFalse);
        expect(chats.canAccess(tribe), isFalse);
        await expectLater(chats.history(tribe), unavailable);
        expect(await state.join(circle), isTrue);
        expect(chats.canAccess(circle), isTrue);
        expect(chats.canAccess(tribe), isFalse);
      },
    );

    test('only the group Leader can change chat availability', () async {
      final sent = await chats.send(circle, 'Charging info');
      expect(await chats.setEnabled(circle, false), isFalse);
      asUser('u4');
      expect(chats.canModerate(circle), isTrue);
      expect(await chats.setEnabled(circle, false), isFalse);
      asUser('u2');
      expect(await chats.setEnabled(circle, false), isTrue);
      await expectLater(chats.history(circle), unavailable);
      await expectLater(chats.send(circle, 'No'), unavailable);
      await expectLater(chats.removeMessage(circle, sent.id), unavailable);
      expect(chats.canAccess(tribe), isTrue);
      expect(state.canManage(circle), isTrue);
      expect(await chats.setEnabled(circle, true), isTrue);
      expect((await chats.history(circle)).single.id, sent.id);
      final disabled = (await state.createCommunity(
        name: 'Trip planning',
        type: CommunityType.interest,
        description: 'Trips',
        rules: '',
        parent: circle,
        joinPolicy: JoinPolicy.open,
        requiresVerification: false,
        chatEnabled: false,
      ))!;
      expect(Rows.community(disabled)['chat_enabled'], isFalse);
      expect(Rows.communitySettings(disabled), isNot(contains('chat_enabled')));
      expect(chats.canAccess(disabled), isFalse);
      expect(state.isLeaderOf(disabled), isTrue);
    });

    test(
      'read positions only advance, stay private and exclude own messages',
      () async {
        final first = await chats.send(circle, '  Hello  ');
        final second = await chats.send(circle, 'Find a charger');
        final elsewhere = await chats.send(tribe, 'Other chat');
        expect(first.body, 'Hello');
        expect(first.senderId, 'u1');
        expect((await summary(circle)).unreadCount, 0);
        asUser('u2');
        expect((await chats.inbox()).first.communityId, tribe.id);
        expect((await summary(circle)).unreadCount, 2);
        await chats.setMuted(circle, true);
        await chats.markRead(circle, second.id);
        await chats.markRead(circle, first.id);
        await expectLater(chats.markRead(circle, elsewhere.id), unavailable);
        final entry = await summary(circle);
        expect(entry.lastReadId, second.id);
        expect(entry.unreadCount, 0);
        expect(entry.muted, isTrue);
        expect((await summary(tribe)).muted, isFalse);
        asUser('u1');
        expect((await summary(circle)).lastReadId, 0);
        expect((await summary(circle)).muted, isFalse);
        await chats.send(circle, 'Update');
        asUser('u2');
        expect((await summary(circle)).unreadCount, 1);
      },
    );

    test(
      'moderation stays in scope and redacts previews and unread counts',
      () async {
        final first = await chats.send(circle, 'Station');
        final second = await chats.send(circle, 'Remove this');
        final child = await chats.send(tribe, 'Separate');
        await expectLater(chats.removeMessage(circle, first.id), unavailable);
        asUser('u4');
        await expectLater(chats.removeMessage(tribe, child.id), unavailable);
        await expectLater(chats.removeMessage(circle, child.id), unavailable);
        await chats.removeMessage(circle, second.id);
        final history = await chats.history(circle);
        expect(history.first.isRemoved, isTrue);
        expect(history.first.body, isNull);
        expect((await summary(circle)).latestMessage!.id, first.id);
        expect((await summary(circle)).unreadCount, 1);
        asUser('u2');
        expect(await state.setRole(circle, 'u4', GroupRole.member), isTrue);
        asUser('u4');
        await expectLater(chats.removeMessage(circle, first.id), unavailable);
      },
    );

    test('bounded paging is stable while new messages arrive', () async {
      for (var i = 0; i < GroupChatMessage.pageSize + 3; i++) {
        await chats.send(circle, 'Message $i');
      }
      final first = await chats.history(circle);
      expect(first, hasLength(GroupChatMessage.pageSize));
      await chats.send(circle, 'Arrived later');
      final older = await chats.history(circle, beforeId: first.last.id);
      expect(older.map((m) => m.id), [3, 2, 1]);
      expect(await chats.history(circle, beforeId: older.last.id), isEmpty);
    });

    test(
      'invalid messages are rejected and the length limit counts Unicode',
      () async {
        for (final invalid in [' \t\n', 'a\u0000b', '⚡' * 2001]) {
          await expectLater(chats.send(circle, invalid), unavailable);
        }
        expect(await chats.history(circle), isEmpty);
        final message = await chats.send(circle, '🚙' * 2000);
        expect(message.body!.runes.length, 2000);
      },
    );
  });

  group('remote group chat', () {
    late FakeStore store;
    late AppState state;
    late Community group;
    late GroupChats chats;

    setUp(() async {
      store = FakeStore()..isSignedIn = true;
      state = AppState.remote(store);
      addTearDown(state.dispose);
      await state.restoreSession();
      chats = state.groupChats;
      group = state.myGroups.single;
    });

    test(
      'chat stays out of global loads and missing settings fail closed',
      () async {
        expect(remoteTables, isNot(contains('group_chat_messages')));
        expect(remoteTables, isNot(contains('group_chat_preferences')));
        expect(remoteFunctions, isNot(contains('group_chat_inbox')));
        expect(store.inboxLoads, 0);
        expect(store.chatReads, isEmpty);
        expect(group.chatEnabled, isTrue);
        expect(state.communities.last.chatEnabled, isFalse);
        expect(chats.canAccess(state.communities.last), isFalse);
        final sent = await chats.send(group, '  Meet here  ');
        expect(store.writes.single.$3, {
          'community_id': group.id,
          'body': 'Meet here',
        });
        expect(sent.senderId, state.me.id);
        expect((await chats.history(group)).single.id, sent.id);
        await chats.markRead(group, sent.id);
        await chats.setMuted(group, true);
        expect(store.writes.last.$3, {'community_id': group.id, 'mute': true});
        expect(store.loads, 1);
      },
    );

    test(
      'stale and cross-group rows never enter the requested page or inbox',
      () async {
        final sent = await chats.send(group, 'Now');
        final other = GroupChatMessage(
          id: 2,
          communityId: 'other',
          senderId: state.me.id,
          body: 'Other',
          createdAt: state.now,
        );
        final old = GroupChatMessage(
          id: 3,
          communityId: group.id,
          senderId: state.me.id,
          body: 'Earlier',
          createdAt: DateTime.utc(2000),
        );
        store.messages.addAll([other, old]);
        store.inbox.addAll([
          const GroupChatSummary(communityId: 'other'),
          GroupChatSummary(communityId: group.id, latestMessage: other),
          GroupChatSummary(communityId: group.id, latestMessage: old),
        ]);
        expect(await chats.inbox(), isEmpty);
        expect((await chats.history(group, beforeId: 4)).single.id, sent.id);
        expect(store.chatReads.single, (group.id, 4));
      },
    );

    test('sign-out discards in-flight messages and previews', () async {
      final sent = await chats.send(group, 'Private');
      store.inbox.add(
        GroupChatSummary(communityId: group.id, latestMessage: sent),
      );
      final gate = store.chatDelay = Completer<void>();
      final inbox = chats.inbox();
      final history = chats.history(group);
      state.signOut();
      gate.complete();
      await expectLater(history, unavailable);
      expect(await inbox, isEmpty);
      expect(await chats.inbox(), isEmpty);
      expect(store.inboxLoads, 1);
    });

    test(
      'snapshot replacement invalidates private reads and stale handles',
      () async {
        final gate = store.chatDelay = Completer<void>();
        final history = chats.history(group);
        await state.refresh();
        gate.complete();
        await expectLater(history, unavailable);
        expect(chats.canAccess(group), isFalse);
        await expectLater(chats.send(group, 'Stale'), unavailable);
        expect(store.writes, isEmpty);
      },
    );

    test(
      'no optimistic messages on error or after an account switch',
      () async {
        store.rejectTable = 'group_chat_messages';
        await expectLater(chats.send(group, 'Rejected'), unavailable);
        expect(await chats.history(group), isEmpty);
        store.rejectTable = null;
        final gate = store.writeDelay = Completer<void>();
        final sending = chats.send(group, 'First account');
        store.user = 'different';
        gate.complete();
        await expectLater(sending, unavailable);
        expect(chats.canAccess(group), isFalse);
      },
    );
  });

  test('chat mapping preserves server timestamps and drops removed text', () {
    final row = <String, dynamic>{
      'id': 51,
      'community_id': 'club',
      'sender_id': 'driver',
      'created_at': '2026-12-28T09:00:00+08:00',
      'body': 'Hello',
    };
    final item = groupChatSummaryFromRow({
      'community_id': 'club',
      'latest_message': row,
      'last_read_id': 50,
      'unread_count': 1,
      'muted': true,
    });
    expect(
      item.latestMessage!.createdAt.toUtc(),
      DateTime.utc(2026, 12, 28, 1),
    );
    expect(item.muted, isTrue);
    expect(item.unreadCount, 1);
    final hidden = groupChatMessageFromRow({
      ...row,
      'removed_at': '2026-12-28T02:00:00Z',
    });
    expect(hidden.body, isNull);
    expect(hidden.isRemoved, isTrue);
  });
}
