import 'dart:async';

import 'package:evyahe/core/theme/app_motion.dart';
import 'package:evyahe/core/widgets/app_tab_bar.dart';
import 'package:evyahe/core/widgets/basics.dart';
import 'package:evyahe/core/widgets/overlays.dart';
import 'package:evyahe/data/group_chat.dart';
import 'package:evyahe/features/chat/group_chat_screen.dart';
import 'package:evyahe/features/chat/group_chats_screen.dart';
import 'package:evyahe/features/community/community_detail_screen.dart';
import 'package:evyahe/features/shell/app_shell.dart';
import 'package:evyahe/state/app_state.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'backend_test.dart' show FakeStore;

void main() {
  late AppState state;
  late FakeStore store;
  late String id;

  setUp(() async {
    store = FakeStore()..isSignedIn = true;
    state = AppState.remote(store);
    await state.restoreSession();
    id = state.myGroups.single.id;
    addTearDown(store.chatChanges.close);
    addTearDown(state.dispose);
  });

  GroupChatMessage received(int number, {bool removed = false}) =>
      GroupChatMessage(
        id: number,
        communityId: id,
        senderId: state.users.last.id,
        createdAt: DateTime(2027).add(Duration(minutes: number)),
        body: removed ? null : 'Update $number',
        removedAt: removed ? DateTime(2027, 2) : null,
      );

  Future<void> open(
    WidgetTester tester, {
    AppState? sample,
    Widget? home,
    double scale = 1,
  }) async {
    await tester.pumpWidget(
      ChangeNotifierProvider<AppState>.value(
        value: sample ?? state,
        child: MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              disableAnimations: true,
              textScaler: TextScaler.linear(scale),
            ),
            child: child!,
          ),
          home: home ?? GroupChatScreen(communityId: id),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder button(String label) => find.byWidgetPredicate(
    (widget) => widget is IconSquare && widget.label == label,
  );

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  Future<void> signal(WidgetTester tester, GroupChatChange event) async {
    store.chatChanges.add(event);
    await tester.pump();
    await tester.pumpAndSettle();
  }

  testWidgets('switching conversations drops the old history and draft', (
    tester,
  ) async {
    final sample = AppState();
    addTearDown(sample.dispose);
    sample.signIn(sample.userById('u1')!);
    await sample.groupChats.send(sample.communityById('c1')!, 'First room');
    await sample.groupChats.send(sample.communityById('c2')!, 'Second room');
    await open(
      tester,
      sample: sample,
      home: const GroupChatScreen(communityId: 'c1'),
    );
    await tester.enterText(find.byType(TextField), 'Private draft');
    await open(
      tester,
      sample: sample,
      home: const GroupChatScreen(communityId: 'c2'),
    );
    expect(find.text('First room'), findsNothing);
    expect(find.text('Private draft'), findsNothing);
    expect(find.text('Second room'), findsOneWidget);
  });

  testWidgets(
    'a new live message enters once without replaying existing history',
    (tester) async {
      store.messages.add(received(1));
      await tester.pumpWidget(
        ChangeNotifierProvider<AppState>.value(
          value: state,
          child: MaterialApp(home: GroupChatScreen(communityId: id)),
        ),
      );
      await tester.pumpAndSettle();
      Finder fade(int number) => find.ancestor(
        of: find.text('Update $number'),
        matching: find.byType(AppFade),
      );
      expect(fade(1), findsNothing);
      store.messages.insert(0, received(2));
      store.chatChanges.add(GroupChatChange.message);
      await tester.pump();
      await tester.pump();
      await tester.pump(AppMotion.standard ~/ 2);
      expect(
        tester.widget<AppFade>(fade(2)).opacity.value,
        inExclusiveRange(0, 1),
      );
      expect(fade(1), findsNothing);
      await signal(tester, GroupChatChange.message);
      expect(tester.widget<AppFade>(fade(2)).opacity.value, 1);
    },
  );

  testWidgets('the Community inbox subscribes only while visible', (
    tester,
  ) async {
    store.inbox.add(GroupChatSummary(communityId: id));
    await open(tester, home: const AppShell());
    expect(store.inboxLoads, 0);
    expect(store.chatChanges.hasListener, isFalse);
    Finder tab(String name) => find.descendant(
      of: find.byType(AppTabBar),
      matching: find.bySemanticsLabel(name),
    );
    expect(tab('Chats'), findsNothing);
    await tap(tester, find.text('Chats'));
    final bar = tester.widget<AppTabBar>(find.byType(AppTabBar));
    expect(bar.tabs[bar.index].label, 'Community');
    expect(store.chatChanges.hasListener, isTrue);
    expect(find.text('No messages yet'), findsOneWidget);
    store.inbox[0] = GroupChatSummary(
      communityId: id,
      latestMessage: received(1),
      unreadCount: 1,
    );
    await signal(tester, GroupChatChange.message);
    expect(find.text('Rafael Cruz: Update 1'), findsOneWidget);
    expect(find.text('1 unread'), findsOneWidget);
    expect(store.loads, 1);
    await tap(tester, tab('Analytics'));
    expect(store.chatChanges.hasListener, isFalse);
    expect(
      find.text('Rafael Cruz: Update 1', skipOffstage: false),
      findsNothing,
    );
    await tap(tester, tab('Community'));
    expect(store.chatChanges.hasListener, isTrue);
    expect(find.text('Rafael Cruz: Update 1'), findsOneWidget);
    await tap(tester, find.text('My groups'));
    expect(store.chatChanges.hasListener, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'Community inbox and the group page open the same conversation',
    (tester) async {
      final sample = AppState();
      addTearDown(sample.dispose);
      sample.signIn(sample.userById('u1')!);
      final group = sample.communityById('c1')!;
      await open(tester, sample: sample, home: const AppShell());
      await tap(tester, find.text('Chats'));
      await tap(tester, find.text(group.name).hitTestable());
      await tester.enterText(find.byType(TextField), 'Northbound stop');
      await tester.pump();
      await tap(tester, button('Send message'));
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('You: Northbound stop'), findsOneWidget);
      await tap(tester, find.text('My groups'));
      await tap(tester, find.text(group.name).hitTestable());
      await tap(tester, button('Open group chat'));
      expect(find.text('Northbound stop'), findsOneWidget);
      expect((await sample.groupChats.history(group)), hasLength(1));
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.iOS,
      TargetPlatform.android,
    }),
  );

  testWidgets('empty Community and Chats both lead to group discovery', (
    tester,
  ) async {
    final group = state.myGroups.single;
    group.members.remove(state.me.id);
    group.joinedAt.remove(state.me.id);
    await open(tester, home: const AppShell());
    expect(find.text('No communities yet'), findsOneWidget);
    await tap(tester, find.text('Discover EV groups'));
    expect(find.text('Search EV groups'), findsOneWidget);
    await tap(tester, find.text('Chats'));
    expect(find.text('No group chats yet'), findsOneWidget);
    await tap(tester, find.text('Discover EV groups'));
    expect(find.text('Search EV groups'), findsOneWidget);
    expect(store.chatChanges.hasListener, isFalse);
    expect(store.writes, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('recycling or reconnecting does not replay a message arrival', (
    tester,
  ) async {
    store.messages.addAll(List.generate(40, (i) => received(120 - 2 * i)));
    await tester.pumpWidget(
      ChangeNotifierProvider<AppState>.value(
        value: state,
        child: MaterialApp(home: GroupChatScreen(communityId: id)),
      ),
    );
    await tester.pumpAndSettle();
    store.messages.insert(0, received(125));
    await signal(tester, GroupChatChange.message);
    final list = tester.widget<ListView>(find.byType(ListView));
    final rows = list.childrenDelegate as SliverChildBuilderDelegate;
    expect(rows.findIndexByKey(const ValueKey(125)), 0);
    expect(rows.findIndexByKey(const ValueKey(120)), 1);
    expect(rows.findIndexByKey(const ValueKey(119)), isNull);
    expect(rows.findIndexByKey(const ValueKey(42)), 40);
    expect(rows.findIndexByKey(const ValueKey(41)), isNull);
    final scroll = list.controller!;
    scroll.jumpTo(2400);
    await tester.pumpAndSettle();
    expect(find.text('Update 125'), findsNothing);
    scroll.jumpTo(0);
    await tester.pump();
    expect(find.text('Update 125'), findsOneWidget);
    expect(
      find.ancestor(
        of: find.text('Update 125'),
        matching: find.byType(AppFade),
      ),
      findsNothing,
    );
    await signal(tester, GroupChatChange.connected);
    expect(find.text('Update 125'), findsOneWidget);
    expect(store.loads, 1);
  });

  testWidgets('landscape keyboard keeps draft, error and retry accessible', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(660, 340);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetViewInsets);
    await open(tester, scale: 1.8);
    await tester.enterText(find.byType(TextField), 'Meet at the charger');
    tester.view.viewInsets = const FakeViewPadding(bottom: 190);
    await tester.pumpAndSettle();
    store.rejectTable = 'group_chat_messages';
    await tap(tester, button('Send message'));
    expect(tester.takeException(), isNull);
    expect(find.text('Meet at the charger'), findsOneWidget);
    expect(find.textContaining('permission'), findsOneWidget);
    expect(button('Send message').hitTestable(), findsOneWidget);
    store.rejectTable = null;
    await tap(tester, button('Send message'));
    tester.view.resetViewInsets();
    await tester.pumpAndSettle();
    expect(find.text('Meet at the charger'), findsOneWidget);
    expect(store.messages, hasLength(1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('enter through the group, send once, read, mute and unmute', (
    tester,
  ) async {
    final sample = AppState();
    addTearDown(sample.dispose);
    sample.signIn(sample.userById('u2')!);
    final group = sample.communityById('c1')!;
    await sample.groupChats.send(group, 'Meet at the chargers');
    sample.signIn(sample.userById('u1')!);
    await open(
      tester,
      sample: sample,
      home: CommunityDetailScreen(communityId: group.id),
    );
    await tap(tester, button('Open group chat'));
    expect(find.text('Meet at the chargers'), findsOneWidget);
    expect(button('Message options'), findsNothing);
    await tester.enterText(find.byType(TextField), '  On my way  ');
    await tester.pump();
    await tap(tester, button('Send message'));
    expect(find.text('On my way'), findsOneWidget);
    expect((await sample.groupChats.inbox()).first.unreadCount, 0);
    await tap(tester, button('Group details'));
    await tap(tester, find.text('Members'));
    expect(find.byType(CommunityDetailScreen), findsOneWidget);
    await tap(tester, button('Open group chat'));
    expect(find.byType(GroupChatScreen, skipOffstage: false), findsOneWidget);
    expect(find.text('On my way'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await open(
      tester,
      sample: sample,
      home: const Scaffold(body: GroupChatsScreen()),
    );
    expect(find.text('You: On my way'), findsOneWidget);
    for (final muted in [true, false]) {
      await tap(tester, button('Chat options for ${group.name}'));
      await tap(tester, find.text(muted ? 'Mute chat' : 'Unmute chat'));
      expect((await sample.groupChats.inbox()).first.muted, muted);
      expect(find.text('Muted'), muted ? findsOneWidget : findsNothing);
    }
  });

  testWidgets('redaction is confirmed by a Co-Leader and clears the message', (
    tester,
  ) async {
    final sample = AppState();
    addTearDown(sample.dispose);
    sample.signIn(sample.userById('u1')!);
    final group = sample.communityById('c1')!;
    await sample.groupChats.send(group, 'Remove this');
    sample.signIn(sample.userById('u4')!);
    await open(
      tester,
      sample: sample,
      home: GroupChatScreen(communityId: group.id),
    );
    await tap(tester, button('Message options'));
    await tap(tester, find.text('Remove message'));
    await tap(tester, find.text('Remove'));
    expect(find.text('Remove this'), findsNothing);
    expect(find.text('Message removed'), findsOneWidget);
    expect(button('Message options'), findsNothing);
  });

  testWidgets('failed draft survives and a pending retry cannot double-send', (
    tester,
  ) async {
    await open(tester);
    expect(find.text('Start the conversation'), findsOneWidget);
    store.rejectTable = 'group_chat_messages';
    await tester.enterText(find.byType(TextField), 'Keep this draft');
    await tester.pump();
    await tap(tester, button('Send message'));
    expect(find.text('Keep this draft'), findsOneWidget);
    expect(find.textContaining('permission'), findsOneWidget);
    store.rejectTable = null;
    final gate = store.writeDelay = Completer<void>();
    await tester.tap(button('Send message'));
    await tester.pump();
    expect(button('Send message'), findsNothing);
    gate.complete();
    await tester.pumpAndSettle();
    expect(store.messages, hasLength(1));
    await signal(tester, GroupChatChange.message);
    expect(find.text('Keep this draft'), findsOneWidget);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      isEmpty,
    );
  });

  testWidgets('live catch-up, redaction, offline retry and backgrounding', (
    tester,
  ) async {
    await open(tester);
    store.messages.add(received(1));
    await signal(tester, GroupChatChange.connected);
    expect(find.text('Update 1'), findsOneWidget);
    expect(store.writes.last.$3['read_through'], 1);
    await signal(tester, GroupChatChange.offline);
    expect(find.textContaining('Live updates paused'), findsOneWidget);
    store.messages[0] = received(1, removed: true);
    await signal(tester, GroupChatChange.connected);
    expect(find.text('Update 1'), findsNothing);
    expect(find.text('Message removed'), findsOneWidget);
    expect(find.textContaining('Live updates paused'), findsNothing);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    expect(store.chatChanges.hasListener, isFalse);
    store.messages.insert(0, received(2));
    await signal(tester, GroupChatChange.message);
    expect(find.text('Update 2'), findsNothing);
    expect(store.writes.last.$3['read_through'], 1);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.text('Update 2'), findsOneWidget);
    expect(store.writes.last.$3['read_through'], 2);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(store.chatChanges.hasListener, isFalse);
  });

  testWidgets(
    'a burst during a fetch is coalesced and sign-out discards a late page',
    (tester) async {
      await open(tester);
      final initial = store.chatReads.length;
      final gate = store.chatDelay = Completer<void>();
      for (var i = 0; i < 6; i++) {
        store.chatChanges.add(GroupChatChange.message);
      }
      await tester.pump();
      expect(store.chatReads, hasLength(initial + 1));
      store.messages.add(received(1));
      gate.complete();
      await tester.pumpAndSettle();
      expect(store.chatReads, hasLength(initial + 2));
      expect(find.text('Update 1'), findsOneWidget);
      final late = store.chatDelay = Completer<void>();
      final pendingMessage = received(2);
      store.chatChanges.add(GroupChatChange.message);
      await tester.pump();
      state.signOut();
      await tester.pump();
      expect(state.users, isEmpty);
      store.messages.insert(0, pendingMessage);
      late.complete();
      await tester.pumpAndSettle();
      expect(store.chatChanges.hasListener, isFalse);
      expect(find.text('Update 1'), findsNothing);
      expect(find.text('Update 2'), findsNothing);
      expect(find.text('Chat unavailable'), findsOneWidget);
    },
  );

  testWidgets('a disabled group has no inbox entry or group shortcut', (
    tester,
  ) async {
    final sample = AppState();
    addTearDown(sample.dispose);
    sample.signIn(sample.userById('u2')!);
    final group = sample.communityById('c1')!;
    await open(
      tester,
      sample: sample,
      home: CommunityDetailScreen(communityId: group.id),
    );
    await tap(tester, button('More options'));
    await tap(tester, find.text('Membership and voting rules'));
    final toggle = find.descendant(
      of: find.widgetWithText(ToggleRow, 'Group chat'),
      matching: find.byType(Switch),
    );
    await tester.ensureVisible(toggle);
    await tester.pumpAndSettle();
    await tap(tester, toggle);
    expect(group.chatEnabled, isFalse);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(button('Open group chat'), findsNothing);
    await open(
      tester,
      sample: sample,
      home: const Scaffold(body: GroupChatsScreen()),
    );
    expect(find.text(group.name), findsNothing);
  });

  testWidgets('access signal hides history and rejects a different admission', (
    tester,
  ) async {
    store.messages.add(received(1));
    await open(tester);
    await tester.enterText(find.byType(TextField), 'My draft');
    store.chatJoinedAt = DateTime(2027, 2);
    await signal(tester, GroupChatChange.access);
    expect(find.text('My draft'), findsNothing);
    expect(find.text('Update 1'), findsNothing);
    expect(find.text('Chat unavailable'), findsOneWidget);
    expect(button('Send message'), findsNothing);
  });

  testWidgets('scrolling back keeps new messages unread until returning', (
    tester,
  ) async {
    store.messages.addAll(List.generate(20, (n) => received(20 - n)));
    await open(tester);
    await tester.drag(find.byType(ListView), const Offset(0, 410));
    await tester.pumpAndSettle();
    store.messages.insert(0, received(21));
    await signal(tester, GroupChatChange.message);
    expect(store.writes.last.$3['read_through'], 20);
    await tap(tester, find.text('New messages'));
    expect(store.writes.last.$3['read_through'], 21);
  });

  testWidgets(
    'large type on a compact screen supports paging and membership loss',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 600);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final sample = AppState();
      addTearDown(sample.dispose);
      sample.signIn(sample.userById('u1')!);
      final group = sample.communityById('c1')!;
      for (var i = 1; i <= 42; i++) {
        await sample.groupChats.send(group, 'Trip $i');
      }
      await open(
        tester,
        sample: sample,
        scale: 1.8,
        home: GroupChatScreen(communityId: group.id),
      );
      expect(find.text('Trip 42'), findsOneWidget);
      final list = tester.widget<ListView>(find.byType(ListView));
      for (var i = 0; i < 4; i++) {
        list.controller!.jumpTo(list.controller!.position.maxScrollExtent);
        await tester.pumpAndSettle();
      }
      await tap(tester, find.text('Earlier messages'));
      list.controller!.jumpTo(list.controller!.position.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(find.text('Trip 1'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await sample.leave(group);
      await tester.pumpAndSettle();
      expect(find.text('Trip 1'), findsNothing);
      expect(find.text('Chat unavailable'), findsOneWidget);
    },
  );
}
