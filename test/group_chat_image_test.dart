import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:evyahe/core/widgets/basics.dart';
import 'package:evyahe/data/group_chat.dart';
import 'package:evyahe/data/remote/remote_store.dart';
import 'package:evyahe/data/remote/row_mapping.dart';
import 'package:evyahe/data/remote/supabase_store.dart';
import 'package:evyahe/features/chat/chat_photo.dart';
import 'package:evyahe/features/chat/group_chat_screen.dart';
import 'package:evyahe/state/app_state.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart'
    show Supabase, GotrueAsyncStorage, FlutterAuthClientOptions;

import 'backend_test.dart' show FakeStore;

// The request test has no account session or platform storage.
class _UnusedAuthStorage extends Fake implements GotrueAsyncStorage {}

class _PhotoStore extends FakeStore {
  bool loseReceipt = false;
  bool offline = false;
  int checks = 0;

  @override
  Future<GroupChatMessage> sendChatImage(
    String communityId,
    String imageId,
    String caption,
  ) async {
    final message = await super.sendChatImage(communityId, imageId, caption);
    if (loseReceipt) throw RemoteException('Lost response');
    return message;
  }

  @override
  Future<List<GroupChatMessage>> loadGroupChatMessages(
    String communityId, {
    int? beforeId,
    String? imageId,
  }) {
    if (imageId != null) {
      checks++;
      if (offline) throw RemoteException('Offline');
    }
    return super.loadGroupChatMessages(
      communityId,
      beforeId: beforeId,
      imageId: imageId,
    );
  }
}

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

  test(
    'Supabase photo lookup is scoped, read-only and independent of paging',
    () async {
      final requests = <http.Request>[];
      final client = await Supabase.initialize(
        url: 'https://chat.invalid',
        publishableKey: 'test',
        authOptions: FlutterAuthClientOptions(
          pkceAsyncStorage: _UnusedAuthStorage(),
          persistSession: false,
          detectSessionInUri: false,
        ),
        accessToken: () async => null,
        httpClient: MockClient((request) async {
          requests.add(request);
          return http.Response(
            '[]',
            200,
            request: request,
            headers: {'content-type': 'application/json'},
          );
        }),
      );
      addTearDown(client.dispose);
      final store = await SupabaseStore.connect();
      await store.loadGroupChatMessages('club', imageId: 'upload');
      await store.loadGroupChatMessages('club', beforeId: 75);
      expect(requests, hasLength(2));
      for (final request in requests) {
        expect(request.method, 'GET');
        expect(request.url.path, '/rest/v1/group_chat_messages');
        expect(request.url.queryParameters['community_id'], 'eq.club');
      }
      final check = requests.first.url.queryParameters;
      expect(check['image_id'], 'eq.upload');
      expect(check['limit'], '1');
      expect(check, isNot(contains('id')));
      final history = requests.last.url.queryParameters;
      expect(history, isNot(contains('image_id')));
      expect(history['id'], 'lt.75');
      expect(history['limit'], GroupChatMessage.pageSize.toString());
    },
  );

  group('remote photo', () {
    late AppState state;
    late _PhotoStore store;
    setUp(() async {
      store = _PhotoStore()..isSignedIn = true;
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
        expect(store.checks, 0);
        expect(find.bySemanticsLabel('Photo sent'), findsOneWidget);
        expect(find.byType(ChatPhoto), findsOneWidget);
        expect(button('Send message'), findsOneWidget);
      },
      variant: TargetPlatformVariant({
        TargetPlatform.iOS,
        TargetPlatform.android,
      }),
    );

    testWidgets(
      'a lost receipt confirms the original photo even after realtime refresh',
      (tester) async {
        await open(tester);
        store.loseReceipt = true;
        await tap(tester, 'Attach photo');
        await tap(tester, 'Send message');
        expect(store.checks, 1);
        expect(store.photos.keys.single, store.messages.single.imagePath);
        expect(find.bySemanticsLabel('Photo sent'), findsOneWidget);
        store.chatChanges.add(GroupChatChange.message);
        await tester.pumpAndSettle();
        expect(find.byType(ChatPhoto), findsOneWidget);
        expect(button('Remove photo'), findsNothing);
      },
    );

    testWidgets(
      'offline checks never send a duplicate and can recover later',
      (tester) async {
        await open(tester, reduced: true);
        store
          ..loseReceipt = true
          ..offline = true;
        await tester.enterText(find.byType(TextField), 'Charging here');
        await tap(tester, 'Attach photo');
        await tap(tester, 'Send message');
        expect(find.bySemanticsLabel('Photo sent'), findsNothing);
        expect(button('Send message'), findsNothing);
        expect(
          tester.widget<TextField>(find.byType(TextField)).readOnly,
          isTrue,
        );
        await tap(tester, 'Check photo status');
        expect(store.checks, 2);
        expect(store.messages.single.body, 'Charging here');
        expect(store.photos, hasLength(1));
        store.offline = false;
        final gate = store.chatDelay = Completer<void>();
        await tester.tap(button('Check photo status'));
        await tester.pumpAndSettle();
        expect(find.text('Checking photo…'), findsOneWidget);
        gate.complete();
        await tester.pumpAndSettle();
        expect(store.checks, 3);
        expect(find.bySemanticsLabel('Photo sent'), findsOneWidget);
        expect(button('Send message'), findsOneWidget);
        expect(store.messages, hasLength(1));
        expect(store.photos.keys.single, store.messages.single.imagePath);
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant({
        TargetPlatform.iOS,
        TargetPlatform.android,
      }),
    );

    testWidgets(
      'live history confirms only the pending upload and restores the composer',
      (tester) async {
        await open(tester);
        store
          ..loseReceipt = true
          ..offline = true;
        await tester.enterText(find.byType(TextField), 'Station');
        await tap(tester, 'Attach photo');
        await tap(tester, 'Send message');
        final sent = store.messages.removeAt(0);
        store.messages.add(
          GroupChatMessage(
            id: sent.id + 1,
            senderId: sent.senderId,
            communityId: sent.communityId,
            createdAt: sent.createdAt,
            body: sent.body,
            imageId: 'another-upload',
          ),
        );
        store.chatChanges.add(GroupChatChange.message);
        await tester.pumpAndSettle();
        expect(button('Check photo status'), findsOneWidget);
        expect(find.bySemanticsLabel('Photo sent'), findsNothing);
        store.messages.add(sent);
        store.chatChanges.add(GroupChatChange.connected);
        await tester.pumpAndSettle();
        expect(button('Send message'), findsOneWidget);
        expect(button('Remove photo'), findsNothing);
        expect(
          tester.widget<TextField>(find.byType(TextField)).controller!.text,
          isEmpty,
        );
        expect(find.bySemanticsLabel('Photo sent'), findsOneWidget);
        expect(store.checks, 1);
        expect(store.photos.keys.single, sent.imagePath);
      },
    );

    testWidgets(
      'a revoked membership cannot turn a hidden photo into a resend prompt',
      (tester) async {
        await open(tester);
        store
          ..loseReceipt = true
          ..offline = true;
        await tap(tester, 'Attach photo');
        await tap(tester, 'Send message');
        // A read after server-side revocation returns no visible rows.
        store.messages.clear();
        store
          ..chatJoinedAt = null
          ..offline = false;
        await tap(tester, 'Check photo status');
        expect(store.photos, hasLength(1));
        expect(button('Send message'), findsNothing);
        expect(find.text('Chat access changed.'), findsOneWidget);
        expect(find.bySemanticsLabel('Photo sent'), findsNothing);
      },
    );

    testWidgets(
      'a confirmed missing upload is cleaned up before manual resend',
      (tester) async {
        await open(tester);
        store
          ..rejectTable = 'group_chat_messages'
          ..offline = true;
        await tester.enterText(find.byType(TextField), 'My station');
        await tap(tester, 'Attach photo');
        await tap(tester, 'Send message');
        expect(store.photos, hasLength(1));
        store
          ..rejectTable = null
          ..offline = false;
        await tap(tester, 'Check photo status');
        expect(store.photos, isEmpty);
        expect(store.messages, isEmpty);
        expect(find.text('My station'), findsOneWidget);
        expect(
          tester.widget<TextField>(find.byType(TextField)).readOnly,
          isFalse,
        );
        await tap(tester, 'Send message');
        expect(store.messages.single.body, 'My station');
        expect(store.photos.keys.single, store.messages.single.imagePath);
      },
    );

    test(
      'late or repeated confirmations cannot cross a membership change',
      () async {
        final group = state.myGroups.single;
        store
          ..loseReceipt = true
          ..offline = true;
        late PhotoConfirmationPending pending;
        try {
          await state.groupChats.send(group, 'Photo', image: png);
          fail('Missing receipt must not be reported as sent');
        } on PhotoConfirmationPending catch (error) {
          pending = error;
        }
        store.offline = false;
        final gate = store.chatDelay = Completer<void>();
        final response = state.groupChats.checkPhoto(group, pending);
        group.joinedAt[state.me.id] = group.joinedAt[state.me.id]!.add(
          const Duration(hours: 1),
        );
        gate.complete();
        await expectLater(response, throwsA(isA<RemoteException>()));
        await expectLater(
          state.groupChats.checkPhoto(group, pending),
          throwsA(isA<RemoteException>()),
        );
        expect(store.checks, 2);
        expect(store.photos.keys.single, store.messages.single.imagePath);
      },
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
