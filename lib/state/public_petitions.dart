part of 'app_state.dart';

/// Keep public queries independent of the private directory and session snapshot.
extension PublishedPetitions on Petitions {
  (int, String?) get viewer =>
      (_state._sessionRevision, _state.currentUser?.id);
  bool get canBrowse => !_disposed && _state.sessionRole != null;

  bool leads(String id) {
    final c = group(id);
    return c != null && _state.isLeaderOf(c);
  }

  List<Community> endorsementGroups(PublicPetition item) => _state.myGroups
      .where((c) => c.id != item.communityId && leads(c.id))
      .toList();

  bool _active(String id) {
    final c = _state.communityById(id);
    if (c == null || c.status != ApprovalStatus.approved) return false;
    if (!c.isTribe) return true;
    final parent = _state.communityById(c.parentId!);
    return parent != null &&
        !parent.isTribe &&
        parent.status == ApprovalStatus.approved;
  }

  Future<List<PublicPetition>> directory({
    int? target,
    int? beforeId,
    String search = '',
  }) async {
    if (!canBrowse) _unavailable();
    final who = viewer;
    final term = search.trim();
    if (term.runes.length > 140 || term.contains('\u0000')) {
      throw RemoteException('Search with up to 140 characters.');
    }
    final store = _state.remote;
    if (store != null) {
      final results = await store.publicPetitions(
        target: target,
        beforeId: beforeId,
        search: term,
      );
      if (!canBrowse ||
          who != viewer ||
          (target != null && results.any((p) => p.id != target))) {
        _unavailable();
      }
      return results;
    }
    final byId = RegExp(r'^#[0-9]+$').hasMatch(term);
    final rows = <PublicPetition>[];
    for (final pub in _published.values.toList().reversed) {
      if ((target != null && pub.id != target) ||
          (beforeId != null && pub.id >= beforeId)) {
        continue;
      }
      final origin = pub.petition.communityId;
      if (!_active(origin)) continue;
      final name = _state.communityById(origin)!.name;
      final content = pub.petition.content;
      if (byId
          ? term != '#${pub.id}'
          : ![
              name,
              content.title,
              content.objective,
            ].any((s) => s.toLowerCase().contains(term.toLowerCase()))) {
        continue;
      }
      rows.add(
        PublicPetition(
          id: pub.id,
          communityId: origin,
          groupName: name,
          title: content.title,
          objective: content.objective,
          background: target == null ? null : content.background,
          arguments: target == null ? null : content.arguments,
          approvedAt: pub.petition.deadline!,
          publishedAt: pub.at,
          closedAt: pub.closedAt,
          outcome: pub.outcome,
          supporters: pub.finalSupporters ?? pub.supporters.length,
          endorsements:
              pub.finalEndorsements ?? pub.endorsements.where(_active).length,
          supported: pub.supporters.contains(_state.me.id),
          myEndorsements: target == null
              ? const {}
              : pub.endorsements.where(leads).toSet(),
        ),
      );
      if (rows.length > PetitionPage.size) break;
    }
    return rows;
  }

  Future<int> _write(
    PublicPetitionAction action,
    int target, {
    String? cid,
    int? expected,
    String? outcome,
    required int Function(String actor) sample,
  }) async {
    if (!canBrowse || !_state.canParticipate) _unavailable();
    final actor = _state.me.id;
    final who = viewer;
    final membership = cid == null ? null : sessionFor(cid);
    final store = _state.remote;
    if (store == null) return sample(actor);
    final key = (who.$1, actor, action == PublicPetitionAction.publish, target);
    if (!_publicWrites.add(key)) {
      throw RemoteException('Already saving this petition.');
    }
    try {
      final id = await store.changePublicPetition(
        action,
        target,
        communityId: cid,
        expected: expected,
        outcome: outcome,
      );
      if (!canBrowse ||
          who != viewer ||
          !_state.canParticipate ||
          (cid != null && (sessionFor(cid) != membership || !leads(cid)))) {
        _unavailable();
      }
      return id;
    } finally {
      _publicWrites.remove(key);
    }
  }

  Future<int> publish(Petition item) async {
    if (!leads(item.communityId) || item.status != PetitionStatus.approved) {
      _unavailable();
    }
    return _write(
      PublicPetitionAction.publish,
      item.id,
      cid: item.communityId,
      expected: item.revision,
      sample: (_) {
        final record = _local[item.id];
        if (record == null ||
            record.communityId != item.communityId ||
            record.revision != item.revision ||
            record.view(_state.me.id, _state.now).status !=
                PetitionStatus.approved) {
          _unavailable();
        }
        if (record.publication != null) return record.publication!.id;
        final publication = _LocalPublication(
          _published.length + 1,
          record,
          _state.now,
        );
        record.publication = publication;
        _published[publication.id] = publication;
        return publication.id;
      },
    );
  }

  /// The caller requests a concrete state, never a toggle based on old counts.
  Future<void> respond(
    PublicPetition item,
    PublicPetitionAction action, {
    String? groupId,
    String? outcome,
  }) async {
    if (item.closed || action == PublicPetitionAction.publish) _unavailable();
    String? cid;
    String? note;
    if (action == PublicPetitionAction.endorse ||
        action == PublicPetitionAction.revoke) {
      if (groupId == null || groupId == item.communityId || !leads(groupId)) {
        _unavailable();
      }
      cid = groupId;
    } else if (action == PublicPetitionAction.close) {
      if (!leads(item.communityId)) _unavailable();
      cid = item.communityId;
      note = outcome?.trim() ?? '';
      if (note.isEmpty || note.runes.length > 1000 || note.contains('\u0000')) {
        throw RemoteException('Enter an outcome of up to 1000 characters.');
      }
    }
    await _write(
      action,
      item.id,
      cid: cid,
      outcome: note,
      sample: (actor) {
        final pub = _published[item.id];
        if (pub == null ||
            pub.petition.communityId != item.communityId ||
            !_active(item.communityId) ||
            pub.closedAt != null) {
          _unavailable();
        }
        switch (action) {
          case PublicPetitionAction.publish:
            _unavailable();
          case PublicPetitionAction.support:
            pub.supporters.add(actor);
          case PublicPetitionAction.withdraw:
            pub.supporters.remove(actor);
          case PublicPetitionAction.endorse:
            pub.endorsements.add(cid!);
          case PublicPetitionAction.revoke:
            pub.endorsements.remove(cid);
          case PublicPetitionAction.close:
            pub.closedAt = _state.now;
            pub.outcome = note;
            pub.finalSupporters = pub.supporters.length;
            pub.finalEndorsements = pub.endorsements.where(_active).length;
        }
        return pub.id;
      },
    );
  }
}

class _LocalPublication {
  _LocalPublication(this.id, this.petition, this.at);
  final int id;
  final _LocalPetition petition;
  final DateTime at;
  final supporters = <String>{};
  final endorsements = <String>{};
  String? outcome;
  DateTime? closedAt;
  int? finalSupporters;
  int? finalEndorsements;
}
