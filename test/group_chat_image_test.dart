import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:evyahe/core/widgets/basics.dart';
import 'package:evyahe/data/group_chat.dart';
import 'package:evyahe/data/remote/remote_store.dart';
import 'package:evyahe/data/remote/row_mapping.dart';
import 'package:evyahe/features/chat/chat_photo.dart';
import 'package:evyahe/features/chat/group_chat_screen.dart';
import 'package:evyahe/state/app_state.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'backend_test.dart' show FakeStore;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Uint8List png;
  setUpAll(() async {
    png = await prepareChatPhoto(
      await File('assets/vehicles/byd-atto-3.png').readAsBytes(),
    );
  });

  test(
    'normalization bounds dimensions, rejects malformed or oversized images',
    () {
      expect(validChatImage(png), isTrue);
      final header = ByteData.sublistView(png);
      expect(header.getUint32(16), lessThanOrEqualTo(700));
      expect(header.getUint32(20), lessThanOrEqualTo(700));
      final huge = Uint8List.fromList(png);
      ByteData.sublistView(huge).setUint32(16, 12000);
      expect(validChatImage(huge), isFalse);
      expect(validChatImage(Uint8List(2 * 1024 * 1024 + 1)), isFalse);
      expect(validChatImage(Uint8List(40)), isFalse);
    },
  );

  test(
    'sample images follow membership and disappear immediately on moderation',
    () async {
      final state = AppState();
      addTearDown(state.dispose);
      state.signIn(state.userById('u1')!);
      final group = state.communityById('c1')!;
      final chats = state.groupChats;
      final message = await chats.send(group, '', image: png);
      expect(message.body, 'Photo');
      expect(
        (await chats.inbox()).first.latestMessage!.imageId,
        message.imageId,
      );
      expect(await chats.photo(group, message), png);
      await expectLater(
        chats.photo(state.communityById('c2')!, message),
        throwsA(isA<RemoteException>()),
      );
      expect(await state.leave(group), isTrue);
      await expectLater(
        chats.photo(group, message),
        throwsA(isA<RemoteException>()),
      );
      state.signIn(state.userById('u2')!);
      expect(await chats.photo(group, message), png);
      await chats.removeMessage(group, message.id, original: message);
      await expectLater(
        chats.photo(group, message),
        throwsA(isA<RemoteException>()),
      );
      expect((await chats.history(group)).first.imagePath, isNull);
    },
  );

  test(
    'a redacted remote message never exposes a retained storage identifier',
    () {
      final row = <String, dynamic>{
        'id': 4,
        'sender_id': 'sender',
        'community_id': 'group',
        'image_id': 'photo',
        'body': 'caption',
        'created_at': '2026-11-10T08:00:00Z',
      };
      expect(groupChatMessageFromRow(row).imagePath, 'group/sender/photo.png');
      row['removed_at'] = '2026-11-10T09:00:00Z';
      expect(groupChatMessageFromRow(row).imageId, isNull);
    },
  );

  group('remote photo', () {
    late AppState state;
    late FakeStore store;
    setUp(() async {
      store = FakeStore()..isSignedIn = true;
      state = AppState.remote(store);
      await state.restoreSession();
      addTearDown(state.dispose);
      addTearDown(store.chatChanges.close);
    });

    test('access loss during upload prevents publishing', () async {
      final gate = store.writeDelay = Completer<void>();
      final group = state.myGroups.single;
      final send = state.groupChats.send(group, 'Trip', image: png);
      group.chatEnabled = false;
      gate.complete();
      await expectLater(send, throwsA(isA<RemoteException>()));
      expect(store.messages, isEmpty);
      expect(store.photos, isEmpty);
    });

    test('late download cannot cross sign-out', () async {
      final group = state.myGroups.single;
      final message = await state.groupChats.send(group, 'Trip', image: png);
      final gate = store.chatDelay = Completer<void>();
      final loading = state.groupChats.photo(group, message);
      state.signOut();
      gate.complete();
      await expectLater(loading, throwsA(isA<RemoteException>()));
    });

    Future<void> open(WidgetTester tester, {bool reduced = false}) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 640);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        ChangeNotifierProvider<AppState>.value(
          value: state,
          child: MaterialApp(
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                disableAnimations: reduced,
                textScaler: const TextScaler.linear(1.6),
              ),
              child: child!,
            ),
            home: GroupChatScreen(
              communityId: state.myGroups.first.id,
              pickPhoto: () async => png,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    Finder button(String label) =>
        find.byWidgetPredicate((w) => w is IconSquare && w.label == label);
    Future<void> tap(WidgetTester tester, String label) async {
      await tester.tap(button(label));
      await tester.pumpAndSettle();
    }

    testWidgets(
      'upload, send and receipt reflect separate confirmations',
      (tester) async {
        await open(tester);
        await tap(tester, 'Attach photo');
        final upload = store.writeDelay = Completer<void>();
        await tester.tap(button('Send message'));
        await tester.pump();
        expect(find.text('Uploading photo…'), findsOneWidget);
        expect(find.bySemanticsLabel('Photo sent'), findsNothing);
        expect(button('Send message'), findsNothing);
        final send = store.writeDelay = Completer<void>();
        upload.complete();
        await tester.pumpAndSettle();
        expect(store.photos, hasLength(1));
        expect(store.messages, isEmpty);
        expect(find.text('Sending photo…'), findsOneWidget);
        expect(find.bySemanticsLabel('Photo sent'), findsNothing);
        send.complete();
        await tester.pumpAndSettle();
        expect(store.messages, hasLength(1));
        expect(find.bySemanticsLabel('Photo sent'), findsOneWidget);
        expect(find.byType(ChatPhoto), findsOneWidget);
        expect(button('Send message'), findsOneWidget);
      },
      variant: TargetPlatformVariant({
        TargetPlatform.iOS,
        TargetPlatform.android,
      }),
    );

    testWidgets('retry retrieves a missing photo without resending it', (
      tester,
    ) async {
      final group = state.myGroups.single;
      final message = await state.groupChats.send(group, 'Trip', image: png);
      final path = message.imagePath!;
      store.photos.remove(path);
      await open(tester);
      final retry = find.text('Retry photo');
      expect(retry, findsOneWidget);
      store.photos[path] = png;
      await tester.ensureVisible(retry);
      await tester.pumpAndSettle();
      await tester.tap(retry);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(retry, findsNothing);
      expect(find.byType(Image), findsOneWidget);
      expect(store.messages, hasLength(1));
    });

    testWidgets(
      'preview removal and failed send preserve the caption, retry sends once',
      (tester) async {
        await open(tester);
        await tester.enterText(find.byType(TextField), 'Trip update');
        await tap(tester, 'Attach photo');
        expect(find.byType(Image), findsOneWidget);
        expect(store.photos, isEmpty);
        await tap(tester, 'Remove photo');
        expect(find.byType(Image), findsNothing);
        expect(find.text('Trip update'), findsOneWidget);
        await tap(tester, 'Attach photo');
        store.rejectTable = 'group_chat_messages';
        await tap(tester, 'Send message');
        expect(store.photos, isEmpty);
        expect(find.text('Trip update'), findsOneWidget);
        expect(button('Remove photo'), findsOneWidget);
        store.rejectTable = null;
        await tap(tester, 'Send message');
        expect(store.messages.single.body, 'Trip update');
        expect(store.photos.keys.single, store.messages.single.imagePath);
        expect(find.byType(ChatPhoto), findsOneWidget);
        expect(button('Remove photo'), findsNothing);
        store.chatChanges.add(GroupChatChange.message);
        await tester.pumpAndSettle();
        expect(find.byType(ChatPhoto), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant({
        TargetPlatform.android,
        TargetPlatform.iOS,
      }),
    );

    testWidgets(
      'image-only message and reduced motion with the keyboard open',
      (tester) async {
        await open(tester, reduced: true);
        await tap(tester, 'Attach photo');
        tester.view.viewInsets = const FakeViewPadding(bottom: 320);
        addTearDown(tester.view.resetViewInsets);
        await tester.pump();
        expect(find.bySemanticsLabel('Remove photo'), findsOneWidget);
        tester.view.physicalSize = const Size(720, 360);
        tester.view.viewInsets = const FakeViewPadding(bottom: 214);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await tap(tester, 'Send message');
        expect(store.messages.single.body, 'Photo');
        expect(find.byType(ChatPhoto), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  });
}
