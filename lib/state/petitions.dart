part of 'app_state.dart';

/// A delayed response from a previous login or a previous group membership
/// must not repopulate a private screen.
typedef PetitionSession = ({int revision, String? user, DateTime? joined});

/// Access is scoped to a participating member and the current group directory.
/// Neither drafts nor ballots are part of AppState's shared remote snapshot.
class Petitions {
  Petitions._(this._state);
  final AppState _state;
  bool _disposed = false;
  final _local = <int, _LocalPetition>{};
  final _published = <int, _LocalPublication>{};
  final _publicWrites = <(int, String, bool, int)>{};
  int _nextId = 1;
  final _pending = <(PetitionSession, String, int?)>{};

  PetitionSession sessionFor(String id) {
    final user = _state.currentUser?.id;
    return (
      revision: _state._sessionRevision,
      user: user,
      joined: _state.communityById(id)?.joinedAt[user],
    );
  }

  Community? group(String id) {
    final c = _state.communityById(id);
    return !_disposed && c != null && _state.canParticipateIn(c) ? c : null;
  }

  bool canEdit(Community c, Petition item) =>
      item.communityId == c.id &&
      _state.canPropose(c) &&
      (_state.canManage(c) || item.authorId == _state.currentUser?.id);

  bool canView(Community c, Petition item) =>
      item.communityId == c.id &&
      _state.canParticipateIn(c) &&
      (item.status != PetitionStatus.draft ||
          _state.canManage(c) ||
          item.authorId == _state.me.id);

  Never _unavailable() =>
      throw RemoteException('Petition unavailable. Refresh the group.');

  Future<PetitionPage> page(String id, {int? target, int? beforeId}) async {
    final viewer = sessionFor(id);
    final c = group(id) ?? _unavailable();
    final store = _state.remote;
    if (store != null) {
      final page = await store.loadPetitions(
        id,
        target: target,
        beforeId: beforeId,
      );
      final current = group(id);
      if (sessionFor(id) != viewer ||
          current == null ||
          page.items.any(
            (p) => !canView(current, p) || (target != null && p.id != target),
          )) {
        _unavailable();
      }
      return page;
    }
    final now = _state.now;
    final items = <Petition>[];
    for (final entry in _local.values.toList().reversed) {
      if (target != null
          ? entry.id != target
          : beforeId != null && entry.id >= beforeId) {
        continue;
      }
      if (entry.communityId != id) continue;
      final p = entry.view(_state.me.id, now);
      if (canView(c, p)) items.add(p);
      if (items.length > PetitionPage.size) break;
    }
    return PetitionPage(
      items: items,
      eligible: _eligible(c),
      serverTime: now,
      comments: target == null || items.isEmpty
          ? []
          : _local[target]!.comments
                .where((r) => beforeId == null || int.parse(r.id) < beforeId)
                .take(PetitionPage.size + 1)
                .toList(),
    );
  }

  int _eligible(Community c) => c.members.keys
      .where(
        (uid) =>
            _state.userById(uid)?.role == PlatformRole.member &&
            _state._hasParentMembership(c, uid),
      )
      .length;

  Future<int> change(
    String id,
    PetitionAction action, {
    Petition? item,
    PetitionDraft? draft,
    String? comment,
    int? quorum,
    bool? approve,
  }) async {
    final viewer = sessionFor(id);
    final c = group(id) ?? _unavailable();
    final actor = _state.me.id;
    final store = _state.remote;
    final entry = _local[item?.id];
    final now = _state.now;
    final p = store == null ? entry?.view(actor, now) : item;
    if (action == PetitionAction.create) {
      if (item != null || !_state.canPropose(c)) _unavailable();
    } else if (p == null || p.revision != item?.revision || !canView(c, p)) {
      _unavailable();
    }

    final details = <String, dynamic>{};
    switch (action) {
      case PetitionAction.create:
      case PetitionAction.edit:
        if (action == PetitionAction.edit &&
            (p!.status != PetitionStatus.draft || !canEdit(c, p))) {
          _unavailable();
        }
        if (draft == null) _unavailable();
        if (draft.error case final message?) throw RemoteException(message);
        details.addAll(draft.fields);
      case PetitionAction.submit:
      case PetitionAction.redraft:
        final phase = action == PetitionAction.submit
            ? PetitionStatus.draft
            : PetitionStatus.review;
        if (p!.status != phase || !canEdit(c, p)) _unavailable();
      case PetitionAction.comment:
        if (p!.status != PetitionStatus.review) _unavailable();
        final text = comment?.trim() ?? '';
        if (text.isEmpty ||
            text.runes.length > 2000 ||
            text.contains('\u0000')) {
          throw RemoteException('Enter a comment of up to 2000 characters.');
        }
        details['body'] = text;
      case PetitionAction.start:
        if (p!.status != PetitionStatus.review || !_state.canManage(c)) {
          _unavailable();
        }
        if (p.commentCount == 0) {
          throw RemoteException(
            'Discuss the petition before opening the vote.',
          );
        }
        if (quorum == null ||
            quorum < 1 ||
            (store == null && quorum > _eligible(c))) {
          throw RemoteException('Choose a valid minimum turnout.');
        }
        details['quorum'] = quorum;
      case PetitionAction.vote:
        if (p!.status != PetitionStatus.voting || approve == null) {
          _unavailable();
        }
        details['approve'] = approve;
    }

    if (store != null) {
      final key = (viewer, id, item?.id);
      if (!_pending.add(key)) {
        throw RemoteException('Already saving this petition.');
      }
      try {
        final result = await store.changePetition(
          id,
          action,
          target: item?.id,
          expected: item?.revision,
          details: details,
        );
        if (sessionFor(id) != viewer || group(id) == null) _unavailable();
        return result;
      } finally {
        _pending.remove(key);
      }
    }

    if (action == PetitionAction.create) {
      final key = _nextId++;
      _local[key] = _LocalPetition(
        key,
        id,
        actor,
        PetitionDraft.fromFields(details),
        now,
      );
      return key;
    }
    if (entry == null) _unavailable();
    switch (action) {
      case PetitionAction.create:
        _unavailable();
      case PetitionAction.edit:
        entry.content = PetitionDraft.fromFields(details);
        entry.revision++;
      case PetitionAction.submit:
        entry.phase = PetitionStatus.review;
      case PetitionAction.redraft:
        entry.phase = PetitionStatus.draft;
        entry.revision++;
        entry.comments.clear();
      case PetitionAction.comment:
        entry.comments.insert(
          0,
          Reply(
            id: (_nextId++).toString(),
            authorId: actor,
            body: details['body'] as String,
            createdAt: now,
          ),
        );
      case PetitionAction.start:
        entry.phase = PetitionStatus.voting;
        entry.deadline = now.add(const Duration(days: 7));
        entry.quorum = quorum;
      case PetitionAction.vote:
        entry.ballots[actor] = approve!;
    }
    return entry.id;
  }
}

/// Sample mode only. Live results and deadlines are always computed by Postgres.
class _LocalPetition {
  _LocalPetition(
    this.id,
    this.communityId,
    this.authorId,
    this.content,
    this.createdAt,
  );
  final int id;
  final String communityId;
  final String authorId;
  final DateTime createdAt;
  PetitionDraft content;
  int revision = 1;
  PetitionStatus phase = PetitionStatus.draft;
  int? quorum;
  DateTime? deadline;
  final comments = <Reply>[];
  final ballots = <String, bool>{};
  _LocalPublication? publication;

  Petition view(String actor, DateTime now) {
    final ended = deadline != null && !now.isBefore(deadline!);
    final yes = ballots.values.where((v) => v).length;
    final passed =
        ended && ballots.length >= quorum! && 2 * yes > ballots.length;
    return Petition(
      id: id,
      communityId: communityId,
      authorId: authorId,
      createdAt: createdAt,
      content: content,
      revision: revision,
      commentCount: comments.length,
      status: !ended
          ? phase
          : passed
          ? PetitionStatus.approved
          : PetitionStatus.rejected,
      totalVotes: ballots.length,
      quorum: quorum,
      deadline: deadline,
      approvals: ended ? yes : null,
      myVote: ballots[actor],
      publicationId: publication?.id,
      closedAt: publication?.closedAt,
    );
  }
}
