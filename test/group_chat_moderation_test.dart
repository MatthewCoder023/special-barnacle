import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:evyahe/core/widgets/basics.dart';
import 'package:evyahe/data/group_chat.dart';
import 'package:evyahe/data/models.dart';
import 'package:evyahe/data/remote/remote_store.dart';
import 'package:evyahe/data/remote/row_mapping.dart';
import 'package:evyahe/features/chat/chat_photo.dart';
import 'package:evyahe/features/chat/chat_reports_screen.dart';
import 'package:evyahe/features/chat/group_chat_screen.dart';
import 'package:evyahe/features/home/home_screen.dart';
import 'package:evyahe/features/home/notifications_screen.dart';
import 'package:evyahe/state/app_state.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'backend_test.dart' show FakeStore;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppState state;
  late Community room;
  late GroupChats chats;
  late Uint8List png;
  final denied = throwsA(isA<RemoteException>());
  void login(String id) => state.signIn(state.userById(id)!);

  setUpAll(() async {
    png = await prepareChatPhoto(
      await File('assets/vehicles/byd-atto-3.png').readAsBytes(),
    );
  });

  setUp(() {
    state = AppState();
    addTearDown(state.dispose);
    room = state.communityById('c1')!;
    chats = state.groupChats;
    login('u1');
  });

  test(
    'reports stay within the group and cannot be judged by the sender',
    () async {
      final text = await chats.send(room, 'Meet at noon');
      await expectLater(chats.report(room, text, 'Off-topic'), denied);
      login('u4');
      await expectLater(
        chats.report(room, text, 'Inappropriate image'),
        denied,
      );
      await expectLater(chats.report(room, text, 'unknown'), denied);
      expect(await chats.report(room, text, 'Off-topic'), isTrue);
      expect(await chats.report(room, text, 'Spam or selling'), isFalse);
      final own = await chats.send(room, 'My reply');
      login('u1');
      expect(await chats.report(room, own, 'Off-topic'), isTrue);
      await expectLater(chats.reports(room), denied);
      login('u2');
      final reports = await chats.reports(room);
      expect(reports, hasLength(2));
      expect(
        (await chats.reports(room, beforeId: reports.first.id)).single.id,
        reports.last.id,
      );
      final tribe = state.communityById('t1')!;
      expect(await chats.reports(tribe), isEmpty);
      await expectLater(chats.dismissReport(tribe, reports.first.id), denied);
      login('u4');
      expect((await chats.reports(room)).single.message.id, text.id);
      await expectLater(chats.dismissReport(room, reports.first.id), denied);
      await chats.dismissReport(room, reports.last.id);
      expect((await chats.history(room)).last.body, 'Meet at noon');
      expect(await chats.report(room, text, 'Spam or selling'), isFalse);
      login('u1');
      await expectLater(chats.dismissReport(room, reports.first.id), denied);
    },
  );

  test(
    'redacting a photo clears every open report and revokes download',
    () async {
      final photo = await chats.send(room, '', image: png);
      for (final id in ['u2', 'u4']) {
        login(id);
        expect(await chats.report(room, photo, 'Inappropriate image'), isTrue);
      }
      expect(await chats.reports(room), hasLength(2));
      await chats.removeMessage(room, photo.id, original: photo);
      expect(await chats.reports(room), isEmpty);
      await expectLater(chats.photo(room, photo), denied);
      await expectLater(chats.report(room, photo, 'Off-topic'), denied);
      expect(await chats.alerts(), isEmpty);
    },
  );

  test('community and room controls silence only alerts, without advancing chat cursors', () async {
    login('u2');
    final message = await chats.send(room, 'private');
    expect(await chats.alerts(), isEmpty);
    login('u1');
    final alert = (await chats.alerts()).single;
    expect(alert.unreadCount, 1);
    await chats.setMuted(room, true);
    expect(await chats.isMuted(room), isTrue);
    expect(await chats.alerts(), isEmpty);
    expect((await chats.inbox()).first.unreadCount, 1);
    await chats.setMuted(room, false);
    state.setPreferences(notifyCommunity: false);
    expect(await chats.alerts(), isEmpty);
    state.setPreferences(notifyCommunity: true);
    expect(await chats.alerts(), [alert]);
    await chats.markRead(room, message.id);
    expect(await chats.alerts(), isEmpty);
    room.joinedAt[state.me.id] = alert.joinedAt.add(const Duration(seconds: 1));
    expect(chats.canShowAlert(alert), isFalse);
    login('u6');
    expect(await chats.alerts(), isEmpty);
  });

  test('remote report and alert pages reject stale roles and earlier admission dates', () async {
    final store = FakeStore()..isSignedIn = true;
    final app = AppState.remote(store);
    addTearDown(app.dispose);
    await app.restoreSession();
    final group = app.myGroups.single;
    final viewer = app.me.id;
    final stamp = group.joinedAt[viewer]!.toUtc().toIso8601String();
    final row = groupChatReportFromRow({
      'report_id': 7,
      'reason': 'Inappropriate image',
      'message': {
        'id': 2,
        'community_id': group.id,
        'sender_id': app.users.last.id,
        'created_at': stamp,
        'body': 'Photo',
        'image_id': 'photo',
      },
    });
    store.chatAlerts.add(
      groupChatAlertFromRow({
        'community_id': group.id,
        'joined_at': stamp,
        'unread_count': 2,
      }),
    );
    expect((await app.groupChats.alerts()).single.unreadCount, 2);
    expect(store.inboxLoads, 0);
    expect(await app.groupChats.report(group, row.message, row.reason), isTrue);
    expect(store.writes.last.$3, {
      'community_id': group.id,
      'id': 2,
      'reason': row.reason,
    });
    expect(await app.groupChats.isMuted(group), isFalse);
    group.members[viewer] = GroupRole.officer;
    store.chatReports.add(row);
    expect(
      (await app.groupChats.reports(group)).single.message.imageId,
      'photo',
    );
    await app.groupChats.dismissReport(group, 7);
    expect(store.writes.last.$1, 'dismiss');
    store.chatDelay = Completer<void>();
    final pending = app.groupChats.reports(group);
    final alerts = app.groupChats.alerts();
    group.members[viewer] = GroupRole.member;
    group.joinedAt.remove(viewer);
    store.chatDelay!.complete();
    await expectLater(pending, denied);
    expect(await alerts, isEmpty);
    await expectLater(app.groupChats.dismissReport(group, 7), denied);
  });

  test(
    'review pages have an exclusive cursor and hide earlier admissions',
    () async {
      final messages = [
        for (var i = 0; i <= GroupChatReport.pageSize; i++)
          await chats.send(room, 'Example $i'),
      ];
      login('u2');
      for (final message in messages) {
        await chats.report(room, message, 'Off-topic');
      }
      login('u4');
      final page = await chats.reports(room);
      expect(page, hasLength(GroupChatReport.pageSize));
      expect(page.first.message.id, messages.last.id);
      final last = await chats.reports(room, beforeId: page.last.id);
      expect(last.single.message.id, messages.first.id);
      room.joinedAt[state.me.id] = messages.last.createdAt.add(
        const Duration(seconds: 1),
      );
      expect(await chats.reports(room), isEmpty);
      await expectLater(chats.dismissReport(room, page.first.id), denied);
    },
  );

  Future<void> open(
    WidgetTester tester,
    Widget home, {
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
          home: home,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder button(String label) =>
      find.byWidgetPredicate((w) => w is IconSquare && w.label == label);
  Future<void> tap(WidgetTester tester, Finder target) async {
    await tester.ensureVisible(target);
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  testWidgets(
    'members report from the thread and can mute without leaving it',
    (tester) async {
      login('u2');
      await chats.send(room, 'Example');
      login('u1');
      await open(tester, GroupChatScreen(communityId: room.id));
      await tap(tester, button('Report message'));
      await tap(tester, find.text('Report message'));
      expect(find.text('Inappropriate image'), findsNothing);
      await tap(tester, find.text('Off-topic'));
      await tap(tester, button('Group details'));
      expect(find.text('Reported messages'), findsNothing);
      await tap(tester, find.text('Chat notifications'));
      await tap(tester, find.text('Muted'));
      expect(await chats.isMuted(room), isTrue);
      expect(find.text('Example'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      login('u4');
      expect((await chats.reports(room)).single.reason, 'Off-topic');
    },
  );

  testWidgets(
    'moderation requires confirmation and uses the original private photo on narrow screens',
    (tester) async {
      tester.view.physicalSize = const Size(340, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final message = await chats.send(room, 'EV meet', image: png);
      login('u2');
      await chats.report(room, message, 'Inappropriate image');
      login('u4');
      await open(tester, GroupChatScreen(communityId: room.id), scale: 1.5);
      await tap(tester, button('Group details'));
      await tap(tester, find.text('Reported messages'));
      expect(find.byType(ChatPhoto), findsOneWidget);
      expect(find.text('Inappropriate image'), findsOneWidget);
      await tap(tester, find.text('Remove message'));
      await tap(tester, find.text('Cancel'));
      expect((await chats.history(room)).single.isRemoved, isFalse);
      await tap(tester, find.text('Remove message'));
      await tap(tester, find.text('Remove'));
      expect(find.text('No open reports'), findsOneWidget);
      expect(find.byType(ChatPhoto), findsNothing);
      await tap(tester, button('Back'));
      expect(find.text('Message removed'), findsOneWidget);
    },
  );

  testWidgets(
    'dismissal retains the text, and a user change closes the queue',
    (tester) async {
      final message = await chats.send(room, 'Discussion');
      login('u2');
      await chats.report(room, message, 'Off-topic');
      login('u4');
      await open(
        tester,
        ChatReportsScreen(communityId: room.id),
        reduced: false,
      );
      await tap(tester, find.text('Dismiss report'));
      await tap(tester, find.text('Dismiss'));
      expect(find.text('No open reports'), findsOneWidget);
      expect((await chats.history(room)).single.body, 'Discussion');
      login('u1');
      await tester.pumpAndSettle();
      expect(find.text('Review unavailable'), findsOneWidget);
    },
  );

  testWidgets(
    'Home bell opens grouped alerts with no content and only viewing the chat acknowledges them',
    (tester) async {
      login('u2');
      await chats.send(room, 'Secret text');
      await chats.send(room, 'Another message');
      login('u1');
      state.markNotificationsRead();
      await open(tester, const HomeScreen());
      expect(tester.widget<IconSquare>(button('Notifications')).dot, isTrue);
      await tap(tester, button('Notifications'));
      expect(find.byType(NotificationsScreen), findsOneWidget);
      expect(find.text('2 unread messages'), findsOneWidget);
      expect(find.text('Secret text'), findsNothing);
      expect((await chats.inbox()).first.unreadCount, 2);
      await tap(tester, find.text('2 unread messages'));
      expect(find.text('Secret text'), findsOneWidget);
      await tap(tester, button('Back'));
      expect(find.text('2 unread messages'), findsNothing);
      await tap(tester, button('Back'));
      expect(tester.widget<IconSquare>(button('Notifications')).dot, isFalse);
    },
  );
}
