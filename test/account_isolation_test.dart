import 'dart:async';
import 'dart:typed_data';

import 'package:evyahe/core/theme/app_motion.dart';
import 'package:evyahe/core/widgets/app_tab_bar.dart';
import 'package:evyahe/data/group_chat.dart';
import 'package:evyahe/data/models.dart';
import 'package:evyahe/features/admin/admin_screen.dart';
import 'package:evyahe/features/analytics/analytics_screen.dart';
import 'package:evyahe/features/charging/services_screen.dart';
import 'package:evyahe/features/chat/group_chat_screen.dart';
import 'package:evyahe/features/chat/group_chats_screen.dart';
import 'package:evyahe/features/community/communities_screen.dart';
import 'package:evyahe/features/home/home_screen.dart';
import 'package:evyahe/features/home/notifications_screen.dart';
import 'package:evyahe/features/profile/profile_screen.dart';
import 'package:evyahe/features/profile/profile_settings_screens.dart';
import 'package:evyahe/features/provider/provider_home_screen.dart';
import 'package:evyahe/features/route/route_screen.dart';
import 'package:evyahe/features/shell/app_shell.dart';
import 'package:evyahe/main.dart';
import 'package:evyahe/state/app_state.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'backend_test.dart' show FakeStore;

class _Store extends FakeStore {
  final auth = StreamController<void>.broadcast(sync: true);
  final activity = Completer<void>();
  final photo = Completer<void>();
  int alertLoads = 0;

  @override
  Future<List<GroupChatAlert>> loadGroupChatAlerts() {
    alertLoads++;
    return super.loadGroupChatAlerts();
  }

  @override
  Stream<void> get sessionChanges => auth.stream;

  @override
  Future<Map<String, List<Map<String, dynamic>>>> loadStationActivity({
    required DateTime reportsSince,
  }) async {
    final rows = await super.loadStationActivity(reportsSince: reportsSince);
    rows['status_reports']!.add({
      ...rows['status_reports']!.single,
      'id': 'previous-session',
    });
    await activity.future;
    return rows;
  }

  @override
  Future<String> uploadAvatar(Uint8List bytes, String contentType) async {
    await photo.future;
    return 'https://example.invalid/first-user';
  }

  @override
  Future<void> removeAvatar() => photo.future;

  void switchTo(String next) {
    user = next;
    auth.add(null);
  }
}

void main() {
  const mobile = TargetPlatformVariant({
    TargetPlatform.android,
    TargetPlatform.iOS,
  });
  late AppState state;
  late _Store store;
  late String member;
  late String leader;

  Future<void> signIn() async {
    store = _Store()..isSignedIn = true;
    state = AppState.remote(store);
    addTearDown(store.auth.close);
    addTearDown(store.chatChanges.close);
    addTearDown(state.dispose);
    await state.restoreSession();
    member = state.me.id;
    leader = state.users.last.id;
  }

  test('sign-out clears the account snapshot before any next login', () async {
    await signIn();
    expect(state.discussions, isNotEmpty);
    expect(state.myGroups, isNotEmpty);
    state.requestRoute(const Place('Private trip', 14.5, 121));
    state.signOut();
    expect(state.currentUser, isNull);
    expect(state.routeRequest, isNull);
    expect(state.users, isEmpty);
    expect(state.communities, isEmpty);
    expect(state.discussions, isEmpty);
    expect(state.proposals, isEmpty);
    expect(state.stations, isEmpty);
    expect(state.notifications, isEmpty);
    expect(state.audit, isEmpty);
    expect(await state.groupChats.inbox(), isEmpty);
  });

  for (final remove in [false, true]) {
    test(
      'delayed avatar change stays with its session, remove $remove',
      () async {
        await signIn();
        final first = state.me..avatarUrl = 'https://example.invalid/before';
        final pending = remove
            ? state.removeAvatar()
            : state.setAvatar(Uint8List(4), contentType: 'image/png');
        store.switchTo(leader);
        await state.refresh();
        expect(state.me.id, leader);
        store.photo.complete();
        await pending;
        await pumpEventQueue();
        expect(store.writes, isEmpty);
        expect(state.me.avatarUrl, isNull);
        expect(first.avatarUrl, 'https://example.invalid/before');
      },
    );
  }

  test(
    'a stale station activity response cannot replace a new account snapshot',
    () async {
      await signIn();
      final pending = state.refreshStationActivity();
      await pumpEventQueue();
      expect(store.activityLoads, 1);
      store.switchTo(leader);
      await state.refresh();
      expect(state.me.id, leader);
      store.activity.complete();
      await pending;
      expect(state.stations.single.reports.map((r) => r.id), ['x']);
    },
  );

  test(
    'manual refresh observes a changed identity before the auth event',
    () async {
      await signIn();
      final revision = state.sessionRevision;
      state.requestRoute(const Place('Private trip', 14.5, 121));
      store.user = leader;
      expect(state.sessionRole, isNull);
      await state.refresh();
      expect(state.me.id, leader);
      expect(state.sessionRevision, greaterThan(revision));
      expect(state.routeRequest, isNull);
    },
  );

  test(
    'an unknown account cannot inherit the previous directory or role',
    () async {
      await signIn();
      store.switchTo('missing');
      await state.refresh();
      expect(state.syncError, 'Your profile was not found.');
      expect(state.sessionRole, isNull);
      expect(state.me.id, isEmpty);
      expect(state.users, isEmpty);
      expect(state.communities, isEmpty);
      expect(state.loading, isFalse);
      store.switchTo(leader);
      await state.refresh();
      expect(state.me.id, leader);
      expect(state.syncError, isNull);
    },
  );

  Future<void> open(WidgetTester tester) async {
    await signIn();
    await tester.pumpWidget(
      ChangeNotifierProvider<AppState>.value(
        value: state,
        child: const SessionScope(child: MaterialApp(home: AppRoot())),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'each login can open only its own modules after rapid role changes',
    (tester) async {
      await open(tester);
      const consumer = ['Route', 'Marketplace', 'Community', 'Analytics'];
      const layouts = {
        PlatformRole.member: consumer,
        PlatformRole.admin: ['Home', 'Community', 'Route', 'Profile'],
        PlatformRole.provider: [
          'Listings',
          'Route',
          'Community',
          'Services',
          'Profile',
        ],
        PlatformRole.guest: consumer,
      };

      const destinations = {
        'Route': RouteScreen,
        'Marketplace': ServicesScreen,
        'Community': CommunitiesScreen,
        'Analytics': AnalyticsScreen,
        'Home': HomeScreen,
        'Profile': ProfileScreen,
        'Listings': ProviderHomeScreen,
        'Services': ServicesScreen,
      };
      void expectActive(Type page) {
        final screen = tester.element(find.byType(page));
        expect(TickerMode.valuesOf(screen).enabled, isTrue, reason: '$page');
        expect(tester.takeException(), isNull);
      }

      final bar = find.byType(AppTabBar);
      for (final role in [...layouts.keys, PlatformRole.member]) {
        store.isSignedIn = false;
        store.auth.add(null);
        store.role = role;
        store.isSignedIn = true;
        store.switchTo(member);
        await tester.pumpAndSettle();
        expect(state.sessionRole, role);
        expect(find.byType(AdminScreen, skipOffstage: false), findsNothing);
        expectActive(CommunitiesScreen);
        expect(
          find.text('Chats'),
          role == PlatformRole.member ? findsOneWidget : findsNothing,
        );
        expect(
          find.byType(GroupChatsScreen, skipOffstage: false),
          findsNothing,
        );
        AppShell.goTo(tester.element(find.byType(CommunitiesScreen)), 'Admin');
        await tester.pumpAndSettle();
        expect(find.byType(AdminScreen, skipOffstage: false), findsNothing);
        expectActive(CommunitiesScreen);
        AppShell.goTo(tester.element(find.byType(CommunitiesScreen)), 'Chats');
        await tester.pumpAndSettle();
        expectActive(CommunitiesScreen);
        if (role == PlatformRole.member) {
          expectActive(GroupChatsScreen);
          await tester.tap(find.text('My groups'));
          await tester.pumpAndSettle();
        } else {
          expect(
            find.byType(GroupChatsScreen, skipOffstage: false),
            findsNothing,
          );
          expect(store.chatChanges.hasListener, isFalse);
        }
        expect(
          tester.widget<AppTabBar>(bar).tabs.map((t) => t.label),
          layouts[role],
        );
        for (final label in layouts[role]!) {
          final tab = find.descendant(
            of: bar,
            matching: find.bySemanticsLabel(label),
          );
          await tester.tap(tab);
          await tester.pumpAndSettle();
          final tabs = tester.widget<AppTabBar>(bar);
          expect(tabs.tabs[tabs.index].label, label);
          expectActive(destinations[label]!);
          if (label == 'Profile') {
            expect(
              find.text('Admin tools'),
              role == PlatformRole.admin ? findsOneWidget : findsNothing,
            );
          }
          if (label == 'Community' && role != PlatformRole.admin) {
            for (final shortcut in [
              'News',
              if (role != PlatformRole.provider) 'Profile',
            ]) {
              await tester.tap(find.bySemanticsLabel(shortcut).hitTestable());
              await tester.pumpAndSettle();
              expectActive(shortcut == 'News' ? HomeScreen : ProfileScreen);
              await tester.tap(tab);
              await tester.pumpAndSettle();
              expectActive(CommunitiesScreen);
            }
          }
        }
      }
      expect(store.writes, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: mobile,
  );

  testWidgets(
    'interruptions preserve each role’s active module and only resume visible chats',
    (tester) async {
      await open(tester);
      final bar = find.byType(AppTabBar);
      store.inbox.add(GroupChatSummary(communityId: state.myGroups.single.id));
      final lifecycle = tester.binding.handleAppLifecycleStateChanged;
      addTearDown(() => lifecycle(AppLifecycleState.resumed));
      for (final role in PlatformRole.values) {
        store.role = role;
        await state.refresh();
        await tester.pumpAndSettle();
        final map = tester.element(find.byType(RouteScreen));
        for (final tab in tester.widget<AppTabBar>(bar).tabs) {
          await tester.tap(
            find.descendant(
              of: bar,
              matching: find.bySemanticsLabel(tab.label),
            ),
          );
          await tester.pumpAndSettle();
          final inbox = tab.label == 'Community' && role == PlatformRole.member;
          if (inbox) {
            await tester.tap(find.text('Chats'));
            await tester.pumpAndSettle();
            expect(find.byType(GroupChatsScreen), findsOneWidget);
          }
          expect(store.chatChanges.hasListener, inbox);
          final loads = store.inboxLoads;
          lifecycle(AppLifecycleState.inactive);
          lifecycle(AppLifecycleState.hidden);
          lifecycle(AppLifecycleState.paused);
          await tester.pump();
          expect(store.chatChanges.hasListener, isFalse);
          lifecycle(AppLifecycleState.hidden);
          lifecycle(AppLifecycleState.inactive);
          lifecycle(AppLifecycleState.resumed);
          await tester.pumpAndSettle();
          final active = tester.widget<AppTabBar>(bar);
          expect(active.tabs[active.index].label, tab.label);
          expect(store.chatChanges.hasListener, inbox);
          expect(store.inboxLoads - loads, inbox ? 1 : 0);
          expect(tester.element(find.byType(RouteScreen)), same(map));
          expect(tester.takeException(), isNull);
        }
      }
      expect(store.writes, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: mobile,
  );

  testWidgets('restoring Community while inactive defers the bell check', (
    tester,
  ) async {
    final lifecycle = tester.binding.handleAppLifecycleStateChanged;
    addTearDown(() => lifecycle(AppLifecycleState.resumed));
    lifecycle(AppLifecycleState.inactive);
    await open(tester);
    expect(store.alertLoads, 0);
    lifecycle(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(store.alertLoads, 1);
    expect(store.chatChanges.hasListener, isFalse);
    expect(store.inboxLoads, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: mobile);

  testWidgets('a chat pushed during an interruption waits for the foreground', (
    tester,
  ) async {
    await open(tester);
    final lifecycle = tester.binding.handleAppLifecycleStateChanged;
    addTearDown(() => lifecycle(AppLifecycleState.resumed));
    lifecycle(AppLifecycleState.inactive);
    final room = state.myGroups.single.id;
    unawaited(
      pushScreen<void>(
        tester.element(find.byType(AppShell)),
        GroupChatScreen(communityId: room),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(store.chatChanges.hasListener, isFalse);
    expect(store.chatReads, isEmpty);
    lifecycle(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(store.chatChanges.hasListener, isTrue);
    expect(store.chatReads, [(room, null)]);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: mobile);

  testWidgets(
    'notifications are acknowledged once after a visible foreground frame',
    (tester) async {
      await open(tester);
      final lifecycle = tester.binding.handleAppLifecycleStateChanged;
      addTearDown(() => lifecycle(AppLifecycleState.resumed));
      state.notifications.add(
        AppNotification(
          userId: member,
          title: 'Club update',
          body: 'Meeting',
          at: state.now,
        ),
      );
      lifecycle(AppLifecycleState.inactive);
      unawaited(
        pushScreen<void>(
          tester.element(find.byType(AppShell)),
          const NotificationsScreen(),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(state.unreadCount, 1);
      expect(store.writes, isEmpty);
      lifecycle(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(state.unreadCount, 0);
      expect(store.writes.single.$2, 'notifications');
      lifecycle(AppLifecycleState.inactive);
      lifecycle(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(store.writes, hasLength(1));
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: mobile,
  );

  testWidgets('auth change drops the old profile editor and its unsaved data', (
    tester,
  ) async {
    await open(tester);
    unawaited(
      pushScreen<void>(
        tester.element(find.byType(AppShell)),
        const EditProfileScreen(),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byType(TextField).first,
      'Unsaved private name',
    );
    // Same-session auth refreshes must leave the editor intact.
    store.auth.add(null);
    await state.refresh();
    await tester.pumpAndSettle();
    expect(find.text('Unsaved private name'), findsOneWidget);
    store.switchTo(leader);
    await tester.pumpAndSettle();
    expect(state.me.id, leader);
    expect(find.byType(EditProfileScreen, skipOffstage: false), findsNothing);
    expect(
      find.text('Unsaved private name', skipOffstage: false),
      findsNothing,
    );
    expect(find.byType(AppTabBar), findsOneWidget);
    expect(store.writes, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: mobile);

  testWidgets(
    'a new login by the same user cannot restore an open chat draft',
    (tester) async {
      await open(tester);
      final room = state.myGroups.single.id;
      unawaited(
        pushScreen<void>(
          tester.element(find.byType(AppShell)),
          GroupChatScreen(communityId: room),
        ),
      );
      await tester.pumpAndSettle();
      expect(store.chatChanges.hasListener, isTrue);
      await tester.enterText(find.byType(TextField).last, 'Old private draft');
      // Both auth events arrive before the next rendered frame.
      store.isSignedIn = false;
      store.auth.add(null);
      store.isSignedIn = true;
      store.switchTo(member);
      await tester.pumpAndSettle();
      expect(find.byType(GroupChatScreen, skipOffstage: false), findsNothing);
      expect(find.text('Old private draft', skipOffstage: false), findsNothing);
      expect(store.chatChanges.hasListener, isFalse);
      expect(state.sessionRole, PlatformRole.member);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: mobile,
  );
}
