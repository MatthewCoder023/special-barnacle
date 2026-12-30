import 'dart:async';

import 'package:evyahe/core/widgets/basics.dart';
import 'package:evyahe/data/models.dart';
import 'package:evyahe/data/petition.dart';
import 'package:evyahe/data/remote/remote_store.dart';
import 'package:evyahe/data/remote/row_mapping.dart';
import 'package:evyahe/features/chat/group_chat_screen.dart';
import 'package:evyahe/features/community/communities_screen.dart';
import 'package:evyahe/features/petitions/group_petitions_screen.dart';
import 'package:evyahe/features/petitions/public_petition_screen.dart';
import 'package:evyahe/features/petitions/public_petitions_screen.dart';
import 'package:evyahe/state/app_state.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'backend_test.dart' show FakeStore;

class _Clock extends AppState {
  DateTime? clock;
  @override
  DateTime get now => clock ?? super.now;
}

const _title = 'Accessible charging in Laguna';
const _content = PetitionDraft(
  title: _title,
  objective: 'Open public bays',
  background: 'Long queues',
  arguments: 'Safer trips',
);
final _denied = throwsA(isA<RemoteException>());
const _origin = 'c1';

void main() {
  late _Clock app;
  late Petitions petitions;
  void login(String id) => app.signIn(app.userById(id)!);
  setUp(() {
    app = _Clock()..clock = DateTime.now();
    addTearDown(app.dispose);
    petitions = app.petitions;
    login('u1');
  });

  Future<Petition> private(int id) async =>
      (await petitions.page(_origin, target: id)).items.single;
  Future<PublicPetition> read(int id) async =>
      (await petitions.directory(target: id)).single;
  Future<Petition> approve({bool reject = false}) async {
    login('u1');
    final id = await petitions.change(
      _origin,
      PetitionAction.create,
      draft: _content,
    );
    await petitions.change(
      _origin,
      PetitionAction.submit,
      item: await private(id),
    );
    login('u2');
    await petitions.change(
      _origin,
      PetitionAction.comment,
      item: await private(id),
      comment: 'Private minutes',
    );
    await petitions.change(
      _origin,
      PetitionAction.start,
      item: await private(id),
      quorum: 1,
    );
    await petitions.change(
      _origin,
      PetitionAction.vote,
      item: await private(id),
      approve: !reject,
    );
    app.clock = app.now.add(const Duration(days: 7));
    return private(id);
  }

  Future<PublicPetition> publish() async =>
      read(await petitions.publish(await approve()));

  test(
    'only the current leader can publish approved text, once per petition',
    () async {
      final rejected = await approve(reject: true);
      await expectLater(petitions.publish(rejected), _denied);
      final item = await approve();
      expect(await petitions.directory(), isEmpty);
      for (final uid in ['u1', 'u4', 'u3', 'u6']) {
        login(uid);
        await expectLater(petitions.publish(item), _denied);
      }
      login('u2');
      final id = await petitions.publish(item);
      expect(await petitions.publish(item), id);
      expect((await private(item.id)).publicationId, id);
      expect((await private(item.id)).status, PetitionStatus.approved);
      expect((await private(item.id)).stageLabel, 'Published');
      expect((await petitions.directory()).single.title, _title);
      await expectLater(
        petitions.change(
          _origin,
          PetitionAction.edit,
          item: item,
          draft: _content,
        ),
        _denied,
      );
      login('u3');
      final itemView = await read(id);
      expect(itemView.background, _content.background);
      expect(itemView.supporters, 0);
      await expectLater(petitions.page(_origin, target: item.id), _denied);
      app.communityById(_origin)!.status = ApprovalStatus.pending;
      expect(await petitions.directory(), isEmpty);
      await expectLater(
        petitions.respond(itemView, PublicPetitionAction.support),
        _denied,
      );
    },
  );

  test(
    'personal support and delegated group access remain independent',
    () async {
      final p = await publish();
      await expectLater(
        petitions.respond(p, PublicPetitionAction.endorse, groupId: _origin),
        _denied,
      );
      for (final uid in ['u6', 'u7']) {
        login(uid);
        expect((await read(p.id)).title, _title);
        await expectLater(
          petitions.respond(p, PublicPetitionAction.support),
          _denied,
        );
      }
      login('u1');
      await expectLater(
        petitions.respond(p, PublicPetitionAction.endorse, groupId: 'c2'),
        _denied,
      );
      for (int i = 0; i < 2; i++) {
        await petitions.respond(p, PublicPetitionAction.support);
      }
      expect((await read(p.id)).supporters, 1);
      login('u3');
      expect((await read(p.id)).supported, isFalse);
      for (int i = 0; i < 2; i++) {
        await petitions.respond(p, PublicPetitionAction.endorse, groupId: 'c2');
      }
      final endorsed = await read(p.id);
      expect(endorsed.endorsements, 1);
      expect(endorsed.myEndorsements, {'c2'});
      expect(endorsed.supporters, 1);
      app.communityById('c2')!.members['u3'] = GroupRole.officer;
      await expectLater(
        petitions.respond(p, PublicPetitionAction.revoke, groupId: 'c2'),
        _denied,
      );
      app.communityById('c2')!.members['u3'] = GroupRole.leader;
      await petitions.respond(p, PublicPetitionAction.revoke, groupId: 'c2');
      expect((await read(p.id)).endorsements, 0);
      login('u1');
      expect((await read(p.id)).supported, isTrue);
      await petitions.respond(p, PublicPetitionAction.withdraw);
      expect((await read(p.id)).supporters, 0);
    },
  );

  test('only the origin leader closes, and stale objects cannot change final totals', () async {
    final p = await publish();
    login('u3');
    await petitions.respond(p, PublicPetitionAction.endorse, groupId: 'c2');
    await expectLater(
      petitions.respond(p, PublicPetitionAction.close, outcome: 'Done'),
      _denied,
    );
    login('u2');
    await expectLater(
      petitions.respond(p, PublicPetitionAction.close, outcome: '   '),
      _denied,
    );
    await petitions.respond(
      p,
      PublicPetitionAction.close,
      outcome: ' Access restored ',
    );
    final closed = await read(p.id);
    expect(closed.closed, isTrue);
    expect(closed.outcome, 'Access restored');
    expect((await petitions.page(_origin)).items.single.stageLabel, 'Closed');
    await expectLater(
      petitions.respond(p, PublicPetitionAction.close, outcome: 'Edit'),
      _denied,
    );
    login('u3');
    await expectLater(
      petitions.respond(p, PublicPetitionAction.support),
      _denied,
    );
    await expectLater(
      petitions.respond(p, PublicPetitionAction.revoke, groupId: 'c2'),
      _denied,
    );
    app.communityById('c2')!.status = ApprovalStatus.pending;
    expect((await read(p.id)).endorsements, 1);
  });

  test(
    'directory pages by publication order, with exact sharing references',
    () async {
      final older = await approve();
      final newer = await approve();
      final a = await petitions.publish(newer);
      final b = await petitions.publish(older);
      expect((await petitions.directory(beforeId: b)).single.id, a);
      expect((await petitions.directory(search: 'metro ev')).first.id, b);
      expect((await petitions.directory(search: '#$a')).single.id, a);
      expect(await petitions.directory(search: 'private minutes'), isEmpty);
      expect((await petitions.directory()).first.background, isNull);
      expect(PublicPetition.referenceId((await read(a)).reference), a);
      for (final text in [
        '#1',
        'EVyahe petition #0\nTitle',
        'See EVyahe petition #1\nTitle',
        null,
      ]) {
        expect(PublicPetition.referenceId(text), isNull);
      }
      app.signOut();
      await expectLater(petitions.directory(), _denied);
    },
  );

  test(
    'RPC mapping, pending writes, rejected updates and account changes',
    () async {
      final store = FakeStore()..isSignedIn = true;
      final remote = AppState.remote(store);
      addTearDown(remote.dispose);
      await remote.restoreSession();
      final p = publicPetitionFromRow({
        'id': 45,
        'community_id': 'c2',
        'group_name': 'EV drivers',
        'title': 'Title',
        'objective': 'Improve',
        'published_at': '2026-12-29T14:00:00Z',
        'approved_at': '2026-12-28T00:00:00Z',
        'supporters': 23,
        'endorsements': 2,
        'my_endorsements': <String>[],
        'supported': false,
      });
      expect(p.endorsements, 2);
      expect(remoteTables.any((s) => s.contains('petition')), isFalse);
      final saved = Completer<void>();
      store.writeDelay = saved;
      final first = remote.petitions.respond(p, PublicPetitionAction.support);
      await expectLater(
        remote.petitions.respond(p, PublicPetitionAction.support),
        _denied,
      );
      saved.complete();
      await first;
      expect(store.writes.single, (
        'support',
        'public_petitions',
        store.writes.single.$3,
      ));
      expect(store.writes.single.$3, {
        'target': 45,
        'cid': null,
        'expected': null,
        'outcome': null,
      });
      store.rejectTable = 'public_petitions';
      await expectLater(
        remote.petitions.respond(p, PublicPetitionAction.withdraw),
        _denied,
      );
      final lateResult = Completer<List<PublicPetition>>();
      store.publicPages['45'] = lateResult.future;
      final pending = remote.petitions.directory(target: 45);
      remote.signOut();
      lateResult.complete([p]);
      await expectLater(pending, _denied);
    },
  );

  Future<void> open(
    WidgetTester tester,
    Widget home, {
    double scale = 1,
    AppState? state,
  }) async {
    await tester.pumpWidget(
      ChangeNotifierProvider<AppState>.value(
        value: state ?? app,
        child: MaterialApp(
          theme: ThemeData(
            snackBarTheme: const SnackBarThemeData(
              behavior: SnackBarBehavior.floating,
            ),
          ),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              disableAnimations: true,
              textScaler: TextScaler.linear(scale),
            ),
            child: child!,
          ),
          home: Scaffold(body: home),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder icon(String label) =>
      find.byWidgetPredicate((w) => w is IconSquare && w.label == label);
  Future<void> tap(WidgetTester tester, Finder f) async {
    if (f.evaluate().isEmpty &&
        find.byType(PublicPetitionScreen).evaluate().isNotEmpty) {
      await tester.scrollUntilVisible(
        f,
        250,
        scrollable: find
            .descendant(
              of: find.byType(PublicPetitionScreen),
              matching: find.byType(Scrollable),
            )
            .first,
        maxScrolls: 8,
      );
    }
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.tap(f);
    await tester.pumpAndSettle();
  }

  testWidgets('only the open petition announces supporter updates', (
    tester,
  ) async {
    await publish();
    await open(tester, const CommunitiesScreen());
    await tap(tester, find.text('Petitions'));
    Finder counts() => find
        .descendant(
          of: find.byType(PetitionCounts),
          matching: find.byType(Semantics),
        )
        .first;
    expect(tester.widget<Semantics>(counts()).properties.liveRegion, isFalse);
    await tap(tester, find.text(_title));
    expect(tester.widget<Semantics>(counts()).properties.liveRegion, isTrue);
  });

  testWidgets('publish from Voice, close and retain private review on return', (
    tester,
  ) async {
    final p = await approve();
    await open(
      tester,
      GroupPetitionsScreen(communityId: _origin, target: p.id),
    );
    await tap(tester, find.text('Publish petition'));
    await tap(tester, find.text('Publish'));
    expect(find.text('Published'), findsOneWidget);
    expect(find.text('Private minutes'), findsNothing);
    await tap(tester, find.text('Close petition'));
    await tester.enterText(
      find.byType(TextField),
      'Operator signed the agreement',
    );
    await tap(tester, find.text('Review closure'));
    await tap(tester, find.text('Close petition').last);
    expect(find.text('Operator signed the agreement'), findsOneWidget);
    expect(find.text('Support petition'), findsNothing);
    await tap(tester, icon('Back'));
    expect(find.text('Closed'), findsOneWidget);
    expect(find.text('View public petition'), findsOneWidget);
  });

  testWidgets(
    'discover, support and endorse on a narrow screen with large text',
    (tester) async {
      final pub = await publish();
      login('u3');
      tester.view.physicalSize = const Size(360, 780);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await open(tester, const CommunitiesScreen(), scale: 1.45);
      await tap(tester, find.text('Petitions'));
      await tester.enterText(find.byType(TextField), '#${pub.id}');
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      await tap(tester, find.text(_title));
      await tap(tester, find.text('Support petition'));
      await tap(tester, find.text('Support'));
      expect(find.text('Withdraw support'), findsOneWidget);
      await tap(tester, find.text('Group endorsements'));
      await tap(tester, find.text('Atto 3 Drivers PH'));
      await tap(tester, find.text('Endorse'));
      expect(find.text('1 supporter · 1 group endorsement'), findsOneWidget);
      await tap(tester, icon('Back'));
      expect(find.text('Supported'), findsOneWidget);
      expect(find.text('1 supporter · 1 group endorsement'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'sharing to one joined chat opens current text without exposing votes',
    (tester) async {
      final p = await publish();
      login('u1');
      await open(tester, PublicPetitionScreen(id: p.id));
      await tap(tester, icon('Share petition'));
      await tap(tester, find.text('Send to group chat'));
      await tap(tester, find.text('Atto 3 Drivers PH'));
      await tap(tester, find.text('Send'));
      final group = app.communityById('c2')!;
      final history = await app.groupChats.history(group);
      expect(history.single.body, p.reference);
      expect(await app.groupChats.history(app.communityById('c1')!), isEmpty);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await open(tester, const GroupChatScreen(communityId: 'c2'));
      await tap(tester, find.text('View petition'));
      expect(find.text(_title), findsOneWidget);
      expect(find.text('Private minutes'), findsNothing);
      expect(find.text('Close petition'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('read-only guest views a petition and loses access on sign-out', (
    tester,
  ) async {
    final p = await publish();
    login('u6');
    await open(tester, PublicPetitionScreen(id: p.id));
    expect(find.text(_title), findsOneWidget);
    expect(find.text('Support petition'), findsNothing);
    expect(find.text('Close petition'), findsNothing);
    app.signOut();
    await tester.pumpAndSettle();
    expect(find.text(_title), findsNothing);
  });

  testWidgets(
    'a confirmed support survives refresh failure and retry only reads',
    (tester) async {
      final p = await publish();
      final store = FakeStore()..isSignedIn = true;
      final remote = AppState.remote(store);
      addTearDown(remote.dispose);
      await remote.restoreSession();
      final key = p.id.toString();
      store.publicPages[key] = Future.value([p]);
      await open(tester, PublicPetitionScreen(id: p.id), state: remote);
      await tap(tester, find.text('Support petition'));
      final reload = Completer<List<PublicPetition>>();
      store.publicPages[key] = reload.future;
      await tester.tap(find.text('Support'));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 500));
      expect(store.writes.single.$1, 'support');
      reload.completeError(RemoteException('Offline'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      expect(find.text('Support recorded'), findsOneWidget);
      expect(
        find.textContaining('Could not refresh this petition'),
        findsOneWidget,
      );
      store.publicPages[key] = Future.value([p]);
      await tap(tester, find.text('Retry'));
      expect(find.text(_title), findsOneWidget);
      expect(store.writes, hasLength(1));
    },
  );

  testWidgets('a slow failed search cannot replace newer results', (
    tester,
  ) async {
    final store = FakeStore()..isSignedIn = true;
    final remote = AppState.remote(store);
    addTearDown(remote.dispose);
    await remote.restoreSession();
    final old = Completer<List<PublicPetition>>();
    store.publicPages['lag'] = old.future;
    store.publicPages['ncr'] = Future.value([await publish()]);
    await open(
      tester,
      const PublicPetitionsScreen(tabs: SizedBox()),
      state: remote,
    );
    await tester.enterText(find.byType(TextField), 'lag');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.enterText(find.byType(TextField), 'ncr');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    old.completeError(RemoteException('Old error'));
    await tester.pumpAndSettle();
    expect(find.text(_title), findsOneWidget);
    expect(find.text('Old error'), findsNothing);
  });
}
