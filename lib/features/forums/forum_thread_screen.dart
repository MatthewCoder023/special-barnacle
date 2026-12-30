import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/utils/format.dart';
import '../../core/widgets/basics.dart';
import '../../core/widgets/overlays.dart';
import '../../data/forum.dart';
import '../../data/remote/remote_store.dart';
import '../../state/app_state.dart';
import '../shared/shared_widgets.dart';
import 'forum_feedback_bar.dart';
import 'forum_post_card.dart';

class ForumThreadScreen extends StatefulWidget {
  const ForumThreadScreen({
    super.key,
    required this.postId,
    required this.onChanged,
  });
  final String postId;
  final ValueChanged<ForumPost?> onChanged;
  @override
  State<ForumThreadScreen> createState() => _ForumThreadScreenState();
}

class _ForumThreadScreenState extends State<ForumThreadScreen> {
  late final String? _viewer;
  final _draft = TextEditingController();
  final _replies = <ForumReply>[];
  ForumPost? _post;
  bool _loading = false;
  bool _more = false;
  bool _sending = false;
  String? _readError;
  String? _sendError;

  @override
  void initState() {
    super.initState();
    _viewer = context.read<AppState>().currentUser?.id;
    _load();
  }

  @override
  void dispose() {
    _draft.dispose();
    super.dispose();
  }

  Future<void> _load({bool older = false}) async {
    if (_loading || _sending) return;
    final state = context.read<AppState>();
    setState(() {
      _loading = true;
      _readError = null;
    });
    try {
      final thread = await state.forums.thread(
        widget.postId,
        before: older ? _replies.lastOrNull : null,
      );
      if (!mounted || state.currentUser?.id != _viewer) return;
      _post = thread?.post;
      if (!older || thread == null) _replies.clear();
      final page = thread?.replies ?? const <ForumReply>[];
      _more = page.length > ForumPost.pageSize;
      _replies.addAll(page.take(ForumPost.pageSize));
      widget.onChanged(_post);
    } on RemoteException catch (e) {
      if (mounted) _readError = e.message;
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _reply() async {
    final state = context.read<AppState>();
    final post = _post;
    if (_sending ||
        _loading ||
        post == null ||
        _viewer != state.currentUser?.id ||
        !state.forums.canPublish) {
      return;
    }
    setState(() {
      _sending = true;
      _sendError = null;
    });
    try {
      final reply = await state.forums.reply(post.id, _draft.text);
      if (!mounted || _viewer != state.currentUser?.id) return;
      _draft.clear();
      FocusScope.of(context).unfocus();
      _replies.insert(0, reply);
      // A rating may have been confirmed while the reply was sending.
      _post = (_post ?? post).withReplies(post.replyCount + 1);
      widget.onChanged(_post);
      showToast(context, 'Reply posted.');
    } on RemoteException catch (e) {
      if (mounted) _sendError = e.message;
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    if (!state.forums.canRead || state.currentUser?.id != _viewer) {
      return const DetailScaffold(
        title: 'Forums',
        children: [NoticeBox('Reopen Forums to continue.')],
      );
    }
    final post = _post;
    final busy = _loading || _sending;
    return DetailScaffold(
      title: post?.isQuestion == true ? 'Question' : 'Forum post',
      actions: [
        if (post != null)
          TextButton(
            onPressed: busy ? null : () => _load(),
            child: const Text('Refresh'),
          ),
      ],
      bottom: post == null || !state.forums.canPublish
          ? null
          : Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _draft,
                    readOnly: _sending,
                    minLines: 1,
                    maxLines: 3,
                    onChanged: (_) {
                      if (_sendError != null) setState(() => _sendError = null);
                    },
                    decoration: InputDecoration(
                      hintText: 'Write a reply',
                      errorText: _sendError,
                      errorMaxLines: 3,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                ValueListenableBuilder<TextEditingValue>(
                  valueListenable: _draft,
                  builder: (_, value, _) => AppButton(
                    label: 'Reply',
                    busy: _sending,
                    onTap: busy || value.text.trim().isEmpty ? null : _reply,
                  ),
                ),
              ],
            ),
      rows: SliverChildBuilderDelegate(
        (context, index) {
          if (index == _replies.length) {
            if (_loading) {
              return const Center(
                child: AppLoadingIndicator(label: 'Loading discussion…'),
              );
            }
            if (_readError != null) {
              return Column(
                children: [
                  Text(_readError!),
                  TextButton(
                    onPressed: () => _load(older: _more),
                    child: const Text('Retry'),
                  ),
                ],
              );
            }
            return TextButton(
              onPressed: busy ? null : () => _load(older: true),
              child: const Text('Older replies'),
            );
          }
          final reply = _replies[index];
          return FadeIn.list(
            key: ValueKey(reply.id),
            index: index,
            keepLeadingRows: true,
            child: Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: AppCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    AuthorLine(userId: reply.authorId, at: reply.createdAt),
                    const SizedBox(height: 8),
                    Text(reply.body),
                    ForumFeedbackBar(
                      item: reply,
                      onChanged: (value) {
                        final position = _replies.indexWhere(
                          (r) => r.id == reply.id,
                        );
                        if (position >= 0) {
                          setState(
                            () =>
                                _replies[position] = reply.withFeedback(value),
                          );
                        }
                      },
                    ),
                  ],
                ),
              ),
            ),
          );
        },
        childCount:
            _replies.length + (_more || _loading || _readError != null ? 1 : 0),
      ),
      children: [
        if (post != null) ...[
          ForumPostCard(
            post: post,
            onFeedback: (value) {
              setState(() => _post = _post?.copyWith(feedback: value));
              widget.onChanged(_post);
            },
          ),
          SectionHeader(plural(post.replyCount, 'reply', 'replies')),
          if (_replies.isEmpty && !_loading)
            const EmptyState(icon: 'chat', title: 'No replies yet'),
        ] else if (!_loading && _readError == null)
          const EmptyState(icon: 'chat', title: 'Post unavailable'),
      ],
    );
  }
}
