part of 'app_state.dart';

/// Public knowledge sharing has its own audience. Never promote an existing
/// group post or inherit its membership, management or voting permissions.
class Forums {
  Forums._(this._state);

  final AppState _state;
  final _posts = <ForumPost>[];
  final _replies = <String, List<ForumReply>>{};
  final _votes = <(String, String, ForumRating), Set<String>>{};
  bool _disposed = false;

  bool get canRead => !_disposed && _state.sessionRole != null;
  bool get canPublish =>
      canRead && _state.canParticipate && _state.me.isVerified;

  Future<T> _run<T>(
    Future<T> Function(RemoteStore? store, String author) action, {
    bool write = false,
  }) async {
    if (!canRead) throw RemoteException('Sign in to view Forums.');
    if (write && !canPublish) {
      throw RemoteException('Verified members can post and reply.');
    }
    final viewer = _state.me.id;
    final revision = _state._sessionRevision;
    final result = await action(_state.remote, viewer);
    if (!canRead ||
        revision != _state._sessionRevision ||
        viewer != _state.currentUser?.id) {
      throw RemoteException('Your account changed. Reopen Forums.');
    }
    return result;
  }

  // Both sample and remote pages return at most one extra item.
  Future<List<ForumPost>> feed({
    String search = '',
    ForumCategory? category,
    bool unanswered = false,
    ForumPost? before,
  }) => _run((store, _) async {
    final term = search.trim();
    if (term.contains('\u0000') || term.runes.length > 140) {
      throw RemoteException('Use up to 140 characters for search.');
    }
    if (store != null) {
      return store.loadForumPosts((
        search: term,
        category: category,
        unanswered: unanswered,
      ), before: before);
    }
    final query = term.toLowerCase();
    final start = before == null
        ? 0
        : _posts.indexWhere((p) => p.id == before.id) + 1;
    return _posts
        .skip(start)
        .where(
          (post) =>
              (category == null || post.category == category) &&
              (!unanswered || (post.isQuestion && post.replyCount == 0)) &&
              (post.title.toLowerCase().contains(query) ||
                  post.body.toLowerCase().contains(query)),
        )
        .take(ForumPost.pageSize + 1)
        .map((p) => p.copyWith(feedback: _sampleFeedback(p)))
        .toList();
  });

  Future<ForumThread?> thread(String id, {Reply? before}) =>
      _run((store, _) async {
        if (store != null) {
          final result = await store.loadForumThread(id, before: before);
          return result?.post.id == id ? result : null;
        }
        final post = _posts.where((p) => p.id == id).firstOrNull;
        if (post == null) return null;
        final replies = _replies[id] ?? const <ForumReply>[];
        final start = before == null
            ? 0
            : replies.indexWhere((r) => r.id == before.id) + 1;
        return (
          post: post.copyWith(feedback: _sampleFeedback(post)),
          replies: replies
              .skip(start)
              .take(ForumPost.pageSize + 1)
              .map((r) => r.withFeedback(_sampleFeedback(r)))
              .toList(),
        );
      });

  String _text(String input, int limit, String label) {
    final text = input.trim();
    if (text.isEmpty || text.contains('\u0000') || text.runes.length > limit) {
      throw RemoteException('$label must contain 1 to $limit characters.');
    }
    return text;
  }

  Future<ForumPost> publish({
    required String title,
    required String body,
    required ForumCategory category,
    bool isQuestion = false,
  }) => _run((store, author) async {
    final heading = _text(title, ForumPost.titleLimit, 'Title');
    final details = _text(body, ForumPost.bodyLimit, 'Details');
    if (store != null) {
      final post = await store.publishForumPost(
        title: heading,
        body: details,
        category: category,
        isQuestion: isQuestion,
      );
      if (post.authorId != author) {
        throw RemoteException('Could not confirm this post.');
      }
      return post;
    }
    final post = ForumPost(
      id: _state._newId(),
      authorId: author,
      title: heading,
      body: details,
      category: category,
      isQuestion: isQuestion,
      createdAt: _state.now,
    );
    _posts.insert(0, post);
    return post;
  }, write: true);

  Future<ForumReply> reply(String postId, String body) =>
      _run((store, author) async {
        final text = _text(body, ForumPost.replyLimit, 'Reply');
        if (store != null) {
          final reply = await store.publishForumReply(postId, text);
          if (reply.authorId != author) {
            throw RemoteException('Could not confirm this reply.');
          }
          return reply;
        }
        final index = _posts.indexWhere((post) => post.id == postId);
        if (index < 0) throw RemoteException('Post unavailable.');
        final reply = ForumReply(
          id: _state._newId(),
          authorId: author,
          body: text,
          createdAt: _state.now,
        );
        final replies = _replies[postId] ??= [];
        replies.insert(0, reply);
        _posts[index] = _posts[index].withReplies(replies.length);
        return reply;
      }, write: true);

  static const reportReasons = [
    'Misleading information',
    'Spam or selling',
    'Harassment or abuse',
    'Inappropriate content',
    'Off-topic',
  ];

  bool canReport(ForumContribution item) =>
      canRead && item.authorId != _state.me.id;
  bool canRate(ForumContribution item) => canPublish && canReport(item);

  ForumFeedback _sampleFeedback(ForumContribution item) {
    Set<String> voters(ForumRating rating) {
      final votes = _votes[(item.kind, item.id, rating)] ?? const <String>{};
      return votes.where((id) {
        final user = _state.userById(id);
        return user != null &&
            user.isVerified &&
            user.role == PlatformRole.member;
      }).toSet();
    }

    final helpful = voters(ForumRating.helpful);
    final credible = voters(ForumRating.credible);
    final viewer = _state.me.id;
    return ForumFeedback(
      helpful: helpful.length,
      credible: credible.length,
      myHelpful: helpful.contains(viewer),
      myCredible: credible.contains(viewer),
      reported: _state.reports.any(
        (r) =>
            r.reporterId == viewer &&
            r.contentType == item.kind &&
            r.contentId == item.id,
      ),
    );
  }

  // Resolve the original author and heading instead of trusting caller data.
  ForumPost _sampleTarget(ForumContribution item) {
    for (final post in _posts) {
      final ForumContribution? original = item is ForumPost
          ? (post.id == item.id ? post : null)
          : _replies[post.id]?.where((r) => r.id == item.id).firstOrNull;
      if (original != null && canReport(original)) return post;
    }
    throw RemoteException('Contribution unavailable.');
  }

  Future<ForumFeedback> rate(
    ForumContribution item,
    ForumRating rating, {
    required bool selected,
  }) => _run((store, viewer) async {
    if (!canRate(item)) throw RemoteException('Rating unavailable.');
    if (store != null) return store.rateForum(item, rating, selected);
    _sampleTarget(item);
    final voters = _votes[(item.kind, item.id, rating)] ??= {};
    if (selected) {
      voters.add(viewer);
    } else {
      voters.remove(viewer);
    }
    return _sampleFeedback(item);
  }, write: true);

  Future<bool> report(ForumContribution item, String reason) =>
      _run((store, viewer) async {
        if (!canReport(item) || !reportReasons.contains(reason)) {
          throw RemoteException('Report unavailable.');
        }
        if (store != null) return store.reportForum(item, reason);
        final post = _sampleTarget(item);
        if (_sampleFeedback(item).reported) return false;
        _state._addReport(
          ContentReport(
            id: _state._newId(),
            reporterId: viewer,
            contentType: item.kind,
            contentId: item.id,
            contentTitle: post.title,
            reason: reason,
            createdAt: _state.now,
            status: ReportStatus.escalated,
          ),
        );
        return true;
      });

  bool canReview(ContentReport report) =>
      canRead &&
      _state.isAdmin &&
      _state.remote != null &&
      report.isForum &&
      report.communityId == null &&
      report.status == ReportStatus.escalated &&
      _state.reports.contains(report);

  Future<String?> reportBody(ContentReport report) => _run((store, _) async {
    if (!canReview(report)) throw RemoteException('Review unavailable.');
    final body = await store!.forumReportBody(report);
    if (!canReview(report)) throw RemoteException('Review unavailable.');
    return body;
  });

  Future<void> review(ContentReport report, {required bool remove}) async {
    await _run((store, _) async {
      if (!canReview(report)) throw RemoteException('Review unavailable.');
      await store!.reviewForumReport(report.id, remove: remove);
    });
    // The server records the decision and closes any related reports in
    // one transaction. Never optimistically delete the local contribution.
    if (canReview(report)) {
      report.status = remove ? ReportStatus.removed : ReportStatus.dismissed;
    }
    await _state.refresh();
  }
}
