part of 'app_state.dart';

/// The send and its follow-up read both lost their responses. The next
/// action checks this upload without creating another message.
class PhotoConfirmationPending extends RemoteException {
  PhotoConfirmationPending._(this._id, this._access)
    : super('Photo status unknown. Tap the arrow to check.');

  final String _id;
  final (int, String, String, DateTime) _access;

  bool confirms(GroupChatMessage message, int sessionRevision) {
    final (session, group, viewer, joined) = _access;
    return session == sessionRevision &&
        message.communityId == group &&
        message.senderId == viewer &&
        !message.createdAt.isBefore(joined) &&
        message.imageId == _id &&
        !message.isRemoved;
  }
}

/// Private conversations are keyed by the existing community or Tribe id.
/// Only sample mode keeps messages in memory. A remote page belongs to the
/// caller that requested it and never enters the shared app snapshot.
class GroupChats {
  GroupChats._(this._state);

  final AppState _state;
  final _sampleMessages = <String, List<GroupChatMessage>>{};
  final _sampleImages = <String, Uint8List>{};
  final _samplePreferences = <(String, String), ({int read, bool muted})>{};
  final _sampleReports = <int, GroupChatReport>{};
  final _sampleReported = <(int, String)>{};
  int _nextReport = 1;
  int _nextId = 1;
  bool _disposed = false;

  bool canAccess(Community group) =>
      !_disposed &&
      group.chatEnabled &&
      _state.canParticipateIn(group) &&
      group.joinedAt.containsKey(_state.me.id);

  bool canModerate(Community group) =>
      canAccess(group) && _state.canManage(group);

  Stream<GroupChatChange> watch({String? communityId}) {
    if (_disposed || !_state.canParticipate) return const Stream.empty();
    final revision = _state._sessionRevision;
    final viewer = _state.me.id;
    final group = communityId == null
        ? null
        : _state.communityById(communityId);
    if (communityId != null && (group == null || !canAccess(group))) {
      return const Stream.empty();
    }
    return _state.remote
            ?.watchGroupChats(communityId: communityId)
            .where(
              (_) =>
                  !_disposed &&
                  revision == _state._sessionRevision &&
                  _state.canParticipate &&
                  viewer == _state.currentUser?.id,
            ) ??
        const Stream.empty();
  }

  /// An empty history alone cannot distinguish a new group from revoked
  /// access. Check the membership epoch on entry and after connection gaps.
  Future<bool> verifyAccess(Community group) =>
      _withAccess(group, (store, viewer) async {
        if (store == null) return true;
        final expected = group.joinedAt[viewer]!;
        final joined = await store.groupChatJoinedAt(group.id);
        return joined != null && joined.isAtSameMomentAs(expected);
      });

  /// A disabled chat can be re-enabled by the Leader. Keep this setting
  /// separate from other rule updates so a stale form cannot reopen a chat.
  Future<bool> setEnabled(Community group, bool enabled) {
    if (_disposed ||
        !_state.isLeaderOf(group) ||
        group.chatEnabled == enabled) {
      return Future.value(false);
    }
    final match = {'id': group.id, 'chat_enabled': group.chatEnabled};
    return _state._changeMembership(
      group,
      _state.me.id,
      (store) => store.update('communities', {'chat_enabled': enabled}, match),
      (current) => current.chatEnabled = enabled,
    );
  }

  /// Recheck the actor, session and membership after each backend round trip.
  /// A late result from a previous account or a previous join is unusable.
  Future<T> _withAccess<T>(
    Community group,
    Future<T> Function(RemoteStore? store, String viewer) operation, {
    bool moderate = false,
  }) async {
    bool allowed() => moderate ? canModerate(group) : canAccess(group);
    if (!allowed()) throw RemoteException('Chat unavailable.');
    final viewer = _state.me.id;
    final revision = _state._sessionRevision;
    final joined = group.joinedAt[viewer];
    final result = await operation(_state.remote, viewer);
    if (revision != _state._sessionRevision ||
        !allowed() ||
        viewer != _state.currentUser?.id ||
        joined != group.joinedAt[viewer]) {
      throw RemoteException('Chat access changed.');
    }
    return result;
  }

  /// Includes empty conversations. A stale summary can never grant access.
  Future<List<GroupChatSummary>> inbox({bool reconcile = false}) async {
    if (_disposed || !_state.canParticipate) return const [];
    final viewer = _state.me.id;
    final revision = _state._sessionRevision;
    final groups = {
      for (final g in _state.myGroups)
        if (g.chatEnabled && g.joinedAt[viewer] != null)
          g.id: (group: g, joined: g.joinedAt[viewer]!),
    };
    if (groups.isEmpty && !reconcile) return const [];
    final store = _state.remote;
    final summaries = store == null
        ? [for (final g in groups.values) _sampleSummary(g.group, viewer)]
        : await store.loadGroupChatInbox();
    if (_disposed ||
        revision != _state._sessionRevision ||
        !_state.canParticipate ||
        viewer != _state.currentUser?.id) {
      return const [];
    }
    // A join or removal can happen on another device while the inbox is
    // closed. Reload the directory only when the server's group set differs.
    if (reconcile &&
        store != null &&
        !setEquals(
          groups.keys.toSet(),
          summaries.map((s) => s.communityId).toSet(),
        )) {
      await _state.refresh();
      if (_disposed ||
          revision != _state._sessionRevision ||
          viewer != _state.currentUser?.id) {
        return const [];
      }
      return inbox();
    }
    final visible = <String, GroupChatSummary>{};
    for (final summary in summaries) {
      final entry = groups[summary.communityId];
      if (entry == null ||
          !canAccess(entry.group) ||
          entry.group.joinedAt[viewer] != entry.joined) {
        continue;
      }
      final latest = summary.latestMessage;
      if (latest != null &&
          (latest.communityId != entry.group.id ||
              latest.isRemoved ||
              latest.createdAt.isBefore(entry.joined))) {
        continue;
      }
      visible[entry.group.id] = summary;
    }
    return visible.values.toList()..sort((a, b) {
      final order = (b.latestMessage?.id ?? 0).compareTo(
        a.latestMessage?.id ?? 0,
      );
      return order != 0
          ? order
          : groups[a.communityId]!.group.name.compareTo(
              groups[b.communityId]!.group.name,
            );
    });
  }

  /// Newest first. Pass the last id of the previous page for older messages.
  Future<List<GroupChatMessage>> history(Community group, {int? beforeId}) =>
      _withAccess(group, (store, viewer) async {
        final joined = group.joinedAt[viewer]!;
        final page = store == null
            ? _sampleHistory(group, viewer)
            : await store.loadGroupChatMessages(group.id, beforeId: beforeId);
        return page
            .where(
              (m) =>
                  m.communityId == group.id &&
                  !m.createdAt.isBefore(joined) &&
                  (beforeId == null || m.id < beforeId),
            )
            .take(GroupChatMessage.pageSize)
            .toList(growable: false);
      });

  Future<GroupChatMessage> send(
    Community group,
    String text, {
    Uint8List? image,
    VoidCallback? onPhotoUploaded,
  }) => _withAccess(group, (store, viewer) async {
    final body = text.trim();
    if ((body.isEmpty && image == null) ||
        body.contains('\u0000') ||
        body.runes.length > GroupChatMessage.maxLength) {
      throw RemoteException('Enter a message of 1 to 2,000 characters.');
    }
    if (image != null && !validChatImage(image)) {
      throw RemoteException('Choose a smaller photo.');
    }
    final imageId = image == null ? null : _state._newId();
    if (store != null) {
      final message = image == null
          ? await store.sendGroupChatMessage(group.id, body)
          : await _sendPhoto(
              group,
              store,
              viewer,
              imageId!,
              image,
              body,
              onPhotoUploaded,
            );
      if (message.communityId != group.id ||
          message.senderId != viewer ||
          message.imageId != imageId) {
        throw RemoteException('Could not confirm this message.');
      }
      return message;
    }
    final message = GroupChatMessage(
      id: _nextId++,
      communityId: group.id,
      senderId: viewer,
      body: body.isEmpty ? 'Photo' : body,
      imageId: imageId,
      createdAt: _state.now,
    );
    if (image != null) {
      _sampleImages[message.imagePath!] = Uint8List.fromList(image);
    }
    (_sampleMessages[group.id] ??= []).add(message);
    return message;
  });

  Future<GroupChatMessage> _sendPhoto(
    Community group,
    RemoteStore store,
    String viewer,
    String id,
    Uint8List image,
    String body,
    VoidCallback? onPhotoUploaded,
  ) async {
    final path = '${group.id}/$viewer/$id.png';
    final revision = _state._sessionRevision;
    final joined = group.joinedAt[viewer]!;
    await store.uploadChatImage(path, image);
    bool current() =>
        revision == _state._sessionRevision &&
        viewer == store.userId &&
        canAccess(group) &&
        joined == group.joinedAt[viewer];
    if (!current()) {
      if (store.userId == viewer) await _discard(store, path);
      throw RemoteException('Chat access changed.');
    }
    onPhotoUploaded?.call();
    try {
      return await store.sendChatImage(group.id, id, body);
    } on RemoteException {
      if (current()) {
        final pending = PhotoConfirmationPending._(id, (
          revision,
          group.id,
          viewer,
          joined,
        ));
        final saved = await checkPhoto(group, pending);
        if (saved != null) return saved;
      } else if (store.userId == viewer) {
        await _discard(store, path);
      }
      rethrow;
    }
  }

  /// A read after a lost response is safe to repeat. Never infer success
  /// from an uploaded file, a caption match or another member's message.
  Future<GroupChatMessage?> checkPhoto(
    Community group,
    PhotoConfirmationPending pending,
  ) => _withAccess(group, (store, viewer) async {
    final joined = group.joinedAt[viewer];
    if (store == null ||
        store.userId != viewer ||
        joined == null ||
        pending._access !=
            (_state._sessionRevision, group.id, viewer, joined)) {
      throw RemoteException('Chat access changed.');
    }
    final imageId = pending._id;
    final List<GroupChatMessage> rows;
    final bool authorized;
    try {
      rows = await store.loadGroupChatMessages(group.id, imageId: imageId);
      // Row-level security also returns an empty result for a former member.
      // Only offer a resend after confirming the same admission is still valid.
      authorized = rows.isNotEmpty || await verifyAccess(group);
    } on RemoteException {
      throw pending;
    }
    if (!authorized) throw RemoteException('Chat access changed.');
    if (rows.isEmpty) {
      // Storage also protects objects attached to a visible message.
      if (store.userId == viewer) {
        await _discard(store, '${group.id}/$viewer/$imageId.png');
      }
      return null;
    }
    if (rows.length != 1 ||
        !pending.confirms(rows.single, _state.sessionRevision)) {
      throw RemoteException('Photo unavailable.');
    }
    return rows.single;
  });

  Future<void> _discard(RemoteStore store, String path) async {
    try {
      await store.discardChatImage(path);
    } on RemoteException {
      // A disconnected client can leave an unreadable object in Storage.
    }
  }

  Future<Uint8List> photo(Community group, GroupChatMessage message) =>
      _withAccess(group, (store, viewer) async {
        final path = message.imagePath;
        if (path == null ||
            message.communityId != group.id ||
            message.createdAt.isBefore(group.joinedAt[viewer]!)) {
          throw RemoteException('Photo unavailable.');
        }
        final bytes = store == null
            ? _sampleImages[path]
            : await store.downloadChatImage(path);
        if (bytes == null || !validChatImage(bytes)) {
          throw RemoteException('Photo unavailable.');
        }
        return bytes;
      });

  Future<void> markRead(Community group, int throughId) =>
      _preferences(group, readThrough: throughId);

  Future<bool> isMuted(Community group) =>
      _withAccess(group, (store, viewer) async {
        if (store != null) return store.groupChatMuted(group.id);
        return _samplePreferences[(group.id, viewer)]?.muted ?? false;
      });

  bool get alertsEnabled =>
      !_disposed && _state.canParticipate && _state.me.notifyCommunity;

  bool canShowAlert(GroupChatAlert alert) {
    if (!alertsEnabled || alert.unreadCount <= 0) return false;
    final group = _state.communityById(alert.communityId);
    return group != null &&
        canAccess(group) &&
        alert.joinedAt.isAtSameMomentAs(group.joinedAt[_state.me.id]!);
  }

  /// Alerts are a projection of unread chats. Opening Notifications doesn't
  /// mark a conversation read and muting doesn't erase the inbox count.
  Future<List<GroupChatAlert>> alerts() async {
    if (!alertsEnabled || !_state.myGroups.any(canAccess)) return const [];
    final revision = _state._sessionRevision;
    final viewer = _state.me.id;
    final store = _state.remote;
    final rows = store != null
        ? await store.loadGroupChatAlerts()
        : [
            for (final row in await inbox())
              if (!row.muted && row.unreadCount > 0)
                if (_state.communityById(row.communityId)?.joinedAt[viewer]
                    case final joined?)
                  (
                    communityId: row.communityId,
                    joinedAt: joined,
                    unreadCount: row.unreadCount,
                  ),
          ];
    if (revision != _state._sessionRevision ||
        viewer != _state.currentUser?.id) {
      return const [];
    }
    return rows.where(canShowAlert).take(50).toList();
  }

  Future<void> setMuted(Community group, bool muted) =>
      _preferences(group, muted: muted);

  Future<void> _preferences(Community group, {int? readThrough, bool? muted}) =>
      _withAccess(group, (store, viewer) async {
        if (store != null) {
          return store.updateGroupChatPreferences(
            group.id,
            readThrough: readThrough,
            muted: muted,
          );
        }
        if (readThrough != null &&
            !_sampleHistory(group, viewer).any((m) => m.id == readThrough)) {
          throw RemoteException('Invalid chat cursor.');
        }
        final key = (group.id, viewer);
        final old = _samplePreferences[key];
        _samplePreferences[key] = (
          read: max(old?.read ?? 0, readThrough ?? 0),
          muted: muted ?? old?.muted ?? false,
        );
      });

  Future<bool> report(
    Community group,
    GroupChatMessage message,
    String reason,
  ) => _withAccess(group, (store, viewer) async {
    if (!_reviewable(group, viewer, message) ||
        !GroupChatReport.reasons.contains(reason) ||
        (reason == 'Inappropriate image' && message.imagePath == null)) {
      throw RemoteException('Message unavailable.');
    }
    if (store != null) {
      return store.reportGroupChatMessage(group.id, message.id, reason);
    }
    final original = _sampleHistory(
      group,
      viewer,
    ).where((m) => m.id == message.id).firstOrNull;
    if (original == null || !_reviewable(group, viewer, original)) {
      throw RemoteException('Message unavailable.');
    }
    if (!_sampleReported.add((message.id, viewer))) return false;
    final id = _nextReport++;
    _sampleReports[id] = GroupChatReport(
      id: id,
      reason: reason,
      message: original,
    );
    return true;
  });

  bool _reviewable(Community group, String viewer, GroupChatMessage message) {
    final joined = group.joinedAt[viewer];
    return joined != null &&
        message.communityId == group.id &&
        !message.isRemoved &&
        message.senderId != viewer &&
        !message.createdAt.isBefore(joined);
  }

  Future<List<GroupChatReport>> reports(Community group, {int? beforeId}) =>
      _withAccess(group, (store, viewer) async {
        final page = store == null
            ? _sampleReports.values.toList().reversed
            : await store.loadGroupChatReports(group.id, beforeId: beforeId);
        return page
            .where(
              (r) =>
                  (beforeId == null || r.id < beforeId) &&
                  _reviewable(group, viewer, r.message),
            )
            .take(GroupChatReport.pageSize)
            .toList();
      }, moderate: true);

  Future<void> dismissReport(Community group, int id) =>
      _withAccess(group, (store, viewer) async {
        if (store != null) return store.dismissGroupChatReport(group.id, id);
        final report = _sampleReports[id];
        if (report == null || !_reviewable(group, viewer, report.message)) {
          throw RemoteException('Report unavailable.');
        }
        _sampleReports.remove(id);
      }, moderate: true);

  Future<void> removeMessage(
    Community group,
    int id, {
    GroupChatMessage? original,
  }) => _withAccess(group, (store, viewer) async {
    if (store != null) {
      await store.removeGroupChatMessage(group.id, id);
      if (original != null &&
          original.id == id &&
          original.communityId == group.id &&
          original.imagePath != null &&
          store.userId == viewer) {
        await _discard(store, original.imagePath!);
      }
      return;
    }
    final message = _sampleHistory(
      group,
      viewer,
    ).where((m) => m.id == id && !m.isRemoved).firstOrNull;
    if (message == null) throw RemoteException('Message unavailable.');
    final messages = _sampleMessages[group.id]!;
    _sampleImages.remove(message.imagePath);
    _sampleReports.removeWhere((_, report) => report.message.id == id);
    messages[messages.indexOf(message)] = GroupChatMessage(
      id: id,
      communityId: group.id,
      senderId: message.senderId,
      createdAt: message.createdAt,
      body: null,
      removedAt: _state.now,
    );
  }, moderate: true);

  Iterable<GroupChatMessage> _sampleHistory(Community group, String viewer) {
    final joined = group.joinedAt[viewer];
    if (joined == null) return const [];
    return (_sampleMessages[group.id] ?? const <GroupChatMessage>[]).reversed
        .where((m) => !m.createdAt.isBefore(joined));
  }

  GroupChatSummary _sampleSummary(Community group, String viewer) {
    final prefs = _samplePreferences[(group.id, viewer)];
    final read = prefs?.read ?? 0;
    final visible = _sampleHistory(group, viewer).where((m) => !m.isRemoved);
    return GroupChatSummary(
      communityId: group.id,
      latestMessage: visible.firstOrNull,
      lastReadId: read,
      unreadCount: visible
          .takeWhile((m) => m.id > read)
          .where((m) => m.senderId != viewer)
          .length,
      muted: prefs?.muted ?? false,
    );
  }

  void _forgetMembership(String groupId, String userId) {
    _samplePreferences.remove((groupId, userId));
  }

  void _dispose() {
    _disposed = true;
    _samplePreferences.clear();
    _sampleReports.clear();
    _sampleReported.clear();
    _sampleImages.clear();
    _sampleMessages.clear();
  }
}
