import 'dart:async';

import 'package:evyahe/core/widgets/basics.dart';
import 'package:evyahe/data/models.dart';
import 'package:evyahe/data/petition.dart';
import 'package:evyahe/data/remote/remote_store.dart';
import 'package:evyahe/data/remote/row_mapping.dart';
import 'package:evyahe/features/community/community_detail_screen.dart';
import 'package:evyahe/features/petitions/group_petitions_screen.dart';
import 'package:evyahe/state/app_state.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'backend_test.dart' show FakeStore;

class _ClockState extends AppState {
  DateTime? clock;
  @override
  DateTime get now => clock ?? super.now;
}

const draft = PetitionDraft(
  title: ' Open charging bays ',
  objective: 'Improve access',
  background: 'Blocked stalls',
  arguments: 'Shorter waits',
);
const group = 'c1';
final denied = throwsA(isA<RemoteException>());

void main() {
  late _ClockState state;
  late Petitions service;
  void signIn(String id) => state.signIn(state.userById(id)!);
  setUp(() {
    state = _ClockState()..clock = DateTime.utc(2026, 12, 29);
    addTearDown(state.dispose);
    signIn('u1');
    service = state.petitions;
  });

  Future<Petition> read(int id) async =>
      (await service.page(group, target: id)).items.single;
  Future<Petition> create() async =>
      read(await service.change(group, PetitionAction.create, draft: draft));
  Future<Petition> review() async {
    final p = await create();
    await service.change(group, PetitionAction.submit, item: p);
    return read(p.id);
  }

  Future<Petition> voting({int quorum = 2}) async {
    final p = await review();
    signIn('u4');
    await service.change(
      group,
      PetitionAction.comment,
      item: p,
      comment: 'Consider the hours',
    );
    await service.change(
      group,
      PetitionAction.start,
      item: await read(p.id),
      quorum: quorum,
    );
    return read(p.id);
  }

  test(
    'private drafts obey proposals, current membership and delegated roles',
    () async {
      final proposalCount = state.proposals.length;
      final p = await create();
      expect(p.content.title, 'Open charging bays');
      await expectLater(
        service.change('c2', PetitionAction.create, draft: draft),
        denied,
      );
      await expectLater(
        service.change('c2', PetitionAction.submit, item: p),
        denied,
      );
      signIn('u5');
      expect((await service.page(group)).items, isEmpty);
      expect((await service.page(group, target: p.id)).items, isEmpty);
      await expectLater(
        service.change(group, PetitionAction.submit, item: p),
        denied,
      );
      signIn('u4');
      expect((await read(p.id)).status, PetitionStatus.draft);
      state.communityById(group)!.members['u4'] = GroupRole.member;
      expect((await service.page(group)).items, isEmpty);
      signIn('u3');
      await expectLater(service.page(group), denied);
      signIn('u6');
      await expectLater(service.page(group), denied);
      signIn('u1');
      await service.change('t1', PetitionAction.create, draft: draft);
      state.communityById(group)!.members.remove('u1');
      await expectLater(service.page('t1'), denied);
      expect(state.proposals, hasLength(proposalCount));
    },
  );

  test(
    'invalid input, stale saves and an old discussion cannot open voting',
    () async {
      await expectLater(
        service.change(
          group,
          PetitionAction.create,
          draft: const PetitionDraft(
            title: ' ',
            objective: 'a',
            background: 'b',
            arguments: 'c',
          ),
        ),
        denied,
      );
      final p = await review();
      await expectLater(
        service.change(group, PetitionAction.comment, item: p, comment: '   '),
        denied,
      );
      await service.change(
        group,
        PetitionAction.comment,
        item: p,
        comment: 'Broad support',
      );
      await expectLater(
        service.change(group, PetitionAction.start, item: p, quorum: 1),
        denied,
      );
      await service.change(group, PetitionAction.redraft, item: p);
      await expectLater(
        service.change(group, PetitionAction.edit, item: p, draft: draft),
        denied,
      );
      await service.change(
        group,
        PetitionAction.edit,
        item: await read(p.id),
        draft: draft,
      );
      await service.change(
        group,
        PetitionAction.submit,
        item: await read(p.id),
      );
      signIn('u2');
      final next = await read(p.id);
      expect(next.revision, 3);
      expect((await service.page(group, target: p.id)).comments, isEmpty);
      await expectLater(
        service.change(group, PetitionAction.start, item: next, quorum: 1),
        denied,
      );
      await service.change(
        group,
        PetitionAction.comment,
        item: next,
        comment: 'Add more locations',
      );
      for (final n in [0, 10000]) {
        await expectLater(
          service.change(group, PetitionAction.start, item: next, quorum: n),
          denied,
        );
      }
    },
  );

  test(
    'private replacements count once, expiry locks decisions and text',
    () async {
      final p = await voting();
      expect(p.deadline, state.now.add(const Duration(days: 7)));
      await service.change(group, PetitionAction.vote, item: p, approve: false);
      expect((await read(p.id)).myVote, isFalse);
      await service.change(group, PetitionAction.vote, item: p, approve: true);
      signIn('u2');
      final other = await read(p.id);
      expect(other.myVote, isNull);
      expect(other.approvals, isNull);
      expect(other.totalVotes, 1);
      await expectLater(
        service.change(group, PetitionAction.redraft, item: p),
        denied,
      );
      await expectLater(
        service.change(group, PetitionAction.comment, item: p, comment: 'Late'),
        denied,
      );
      await service.change(group, PetitionAction.vote, item: p, approve: true);
      expect((await read(p.id)).status, PetitionStatus.voting);
      state.clock = p.deadline;
      await expectLater(
        service.change(group, PetitionAction.vote, item: p, approve: false),
        denied,
      );
      final result = await read(p.id);
      expect(result.status, PetitionStatus.approved);
      expect(result.approvals, 2);
      await expectLater(
        service.change(group, PetitionAction.edit, item: result, draft: draft),
        denied,
      );
    },
  );

  test(
    'a tie or missing quorum is rejected even with positive votes',
    () async {
      final tied = await voting();
      final short = await voting();
      for (final p in [tied, short]) {
        await service.change(
          group,
          PetitionAction.vote,
          item: p,
          approve: true,
        );
      }
      signIn('u1');
      await service.change(
        group,
        PetitionAction.vote,
        item: tied,
        approve: false,
      );
      state.clock = short.deadline;
      expect((await read(tied.id)).status, PetitionStatus.rejected);
      expect((await read(short.id)).status, PetitionStatus.rejected);
    },
  );

  test(
    'pagination returns recent entries first and keeps comments scoped',
    () async {
      final p = await review();
      for (int i = 0; i < 23; i++) {
        await service.change(
          group,
          PetitionAction.comment,
          item: p,
          comment: 'Note $i',
        );
        await create();
      }
      final page = await service.page(group);
      expect(page.items, hasLength(21));
      expect(page.comments, isEmpty);
      final older = await service.page(group, beforeId: page.items[19].id);
      expect(older.items, hasLength(4));
      expect(older.items.last.id, p.id);
      final notes = (await service.page(group, target: p.id)).comments;
      expect(notes.first.body, 'Note 22');
      final tail = await service.page(
        group,
        target: p.id,
        beforeId: int.parse(notes[19].id),
      );
      expect(tail.comments.map((r) => r.body), ['Note 2', 'Note 1', 'Note 0']);
    },
  );

  test('RPC mapping preserves a negative vote and excludes ballots from the snapshot', () async {
    final store = FakeStore()..isSignedIn = true;
    final remote = AppState.remote(store);
    addTearDown(remote.dispose);
    await remote.restoreSession();
    final cid = remote.communities.firstWhere(remote.canParticipateIn).id;
    const stamp = '2026-12-29T12:00:00Z';
    store.petitionResult = Future.value(
      petitionPageFromRow({
        'eligible': 2,
        'server_time': stamp,
        'items': [
          {
            ...draft.fields,
            'id': 9,
            'community_id': cid,
            'author_id': null,
            'created_at': stamp,
            'revision': 3,
            'status': 'voting',
            'quorum': 2,
            'deadline': '2027-01-05T12:00:00Z',
            'comment_count': 1,
            'total_votes': 1,
            'my_vote': false,
            'approvals': null,
          },
        ],
        'comments': [
          {
            'id': 8,
            'author_id': null,
            'body': 'Prior discussion',
            'created_at': stamp,
          },
        ],
      }),
    );
    final page = await remote.petitions.page(cid, target: 9);
    final p = page.items.single;
    expect(p.myVote, isFalse);
    expect(p.deadline!.difference(page.serverTime), const Duration(days: 7));
    expect(page.comments.single.id, '8');
    expect(remoteTables.where((s) => s.contains('petition')), isEmpty);
    store.writeDelay = Completer<void>();
    final saving = remote.petitions.change(
      cid,
      PetitionAction.vote,
      item: p,
      approve: true,
    );
    await expectLater(
      remote.petitions.change(cid, PetitionAction.vote, item: p, approve: true),
      denied,
    );
    store.writeDelay!.complete();
    await saving;
    final (op, table, data) = store.writes.single;
    expect(op, 'vote');
    expect(table, 'petitions');
    expect(data, {
      'cid': cid,
      'target': 9,
      'expected': 3,
      'details': {'approve': true},
    });
    store.rejectTable = 'petitions';
    await expectLater(
      remote.petitions.change(
        cid,
        PetitionAction.vote,
        item: p,
        approve: false,
      ),
      denied,
    );
    final rejoining = Completer<PetitionPage>();
    store.petitionResult = rejoining.future;
    final oldMembership = remote.petitions.page(cid, target: 9);
    remote.communityById(cid)!.joinedAt[remote.me.id] = DateTime.utc(2027);
    rejoining.complete(page);
    await expectLater(oldMembership, denied);
    final later = Completer<PetitionPage>();
    store.petitionResult = later.future;
    final pending = remote.petitions.page(cid, target: 9);
    remote.signOut();
    later.complete(page);
    await expectLater(pending, denied);
  });

  Future<void> open(
    WidgetTester tester, {
    int? target,
    bool voice = false,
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
              disableAnimations: true,
              textScaler: TextScaler.linear(scale),
            ),
            child: child!,
          ),
          home: voice
              ? const CommunityDetailScreen(
                  communityId: group,
                  initialTab: 'Voice',
                )
              : GroupPetitionsScreen(communityId: group, target: target),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder f) async {
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.tap(f);
    await tester.pumpAndSettle();
  }

  testWidgets(
    'Voice keeps concerns and summaries, with a working private draft and review',
    (tester) async {
      signIn('u2');
      await open(tester, voice: true);
      expect(find.text('File a concern'), findsOneWidget);
      expect(find.text('Compile'), findsOneWidget);
      await tap(tester, find.text('Group petitions'));
      await tap(
        tester,
        find.byWidgetPredicate(
          (w) => w is IconSquare && w.label == 'New petition',
        ),
      );
      await tap(tester, find.text('Save draft'));
      expect(find.textContaining('characters for title'), findsOneWidget);
      final fields = find.byType(TextField);
      for (final (i, text) in draft.fields.values.indexed) {
        await tester.enterText(fields.at(i), text);
      }
      await tap(tester, find.text('Save draft'));
      expect(find.text('Draft'), findsOneWidget);
      await tap(tester, find.text('Submit for review'));
      await tap(tester, find.text('Submit'));
      expect(find.text('Under group review'), findsOneWidget);
      expect(find.text('Open group vote'), findsNothing);
      await tap(tester, find.text('Add comment'));
      await tester.enterText(
        find.byType(TextField),
        'Please check the bay hours',
      );
      await tap(tester, find.text('Post comment'));
      expect(find.text('Open group vote'), findsOneWidget);
      await tap(tester, find.text('Open group vote'));
      await tester.enterText(find.byType(TextField), '0');
      await tap(tester, find.text('Start voting'));
      expect(find.textContaining('Choose a number'), findsOneWidget);
      await tester.enterText(find.byType(TextField), '2');
      await tap(tester, find.text('Start voting'));
      expect(find.text('Voting'), findsOneWidget);
      expect(find.text('Edit draft'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'vote and change choice at large text, refresh final result at expiry',
    (tester) async {
      final p = await voting(quorum: 1);
      tester.view.physicalSize = const Size(340, 760);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await open(tester, target: p.id, scale: 1.6);
      await tap(tester, find.text('Reject'));
      await tap(tester, find.text('Cast vote'));
      await tap(tester, find.text('Confirm vote'));
      expect(find.text('Your vote · Reject'), findsOneWidget);
      await tap(tester, find.text('Approve'));
      await tap(tester, find.text('Change vote'));
      await tap(tester, find.text('Confirm vote'));
      expect(find.text('Your vote · Approve'), findsOneWidget);
      state.clock = p.deadline;
      await tester.pump(const Duration(days: 7, seconds: 2));
      await tester.pumpAndSettle();
      expect(find.text('Approved'), findsOneWidget);
      expect(find.text('Cast vote'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('prefill uses a copy and never changes the original concern', (
    tester,
  ) async {
    final concern = state.concernsOf(group).first;
    final original = concern.title;
    final supporters = concern.supporters.toSet();
    await open(tester);
    await tap(
      tester,
      find.byWidgetPredicate(
        (w) => w is IconSquare && w.label == 'New petition',
      ),
    );
    await tap(tester, find.text('Start from a concern'));
    await tap(tester, find.text(original));
    final fields = find.byType(TextField);
    expect(tester.widget<TextField>(fields.at(0)).controller!.text, original);
    expect(
      tester.widget<TextField>(fields.at(2)).controller!.text,
      concern.details,
    );
    await tester.enterText(fields.first, 'A new title');
    await tap(
      tester,
      find.byWidgetPredicate((w) => w is IconSquare && w.label == 'Close'),
    );
    expect(concern.title, original);
    expect(concern.supporters, supporters);
    expect((await service.page(group)).items, isEmpty);
  });

  testWidgets('an open draft disappears on account switch', (tester) async {
    final p = await create();
    await open(tester, target: p.id);
    expect(find.text(p.content.title), findsOneWidget);
    signIn('u5');
    await tester.pumpAndSettle();
    expect(find.text(p.content.title), findsNothing);
    expect(find.text('Group membership required'), findsOneWidget);
  });
}
