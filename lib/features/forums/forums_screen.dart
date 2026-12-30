import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_motion.dart';
import '../../core/widgets/basics.dart';
import '../../core/widgets/overlays.dart';
import '../../data/forum.dart';
import '../../data/models.dart';
import '../../data/remote/remote_store.dart';
import '../../state/app_state.dart';
import '../community/group_search_field.dart';
import '../profile/profile_settings_screens.dart';
import '../shared/shared_widgets.dart';
import '../shell/module_shortcuts.dart';
import 'forum_post_card.dart';
import 'forum_thread_screen.dart';

/// A paged view inside Community. Its rows never enter the global snapshot.
class ForumsScreen extends StatefulWidget {
  const ForumsScreen({super.key, required this.tabs});
  final Widget tabs;

  @override
  State<ForumsScreen> createState() => _ForumsScreenState();
}

class _ForumsScreenState extends State<ForumsScreen> {
  final _query = TextEditingController();
  final _posts = <ForumPost>[];
  String _search = '';
  ForumCategory? _category;
  bool _unanswered = false;
  bool _busy = false;
  bool _more = false;
  String? _error;
  Timer? _timer;
  int _request = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _query.dispose();
    super.dispose();
  }

  void _change({bool typing = false}) {
    final term = _query.text.trim();
    if (typing && term == _search) {
      // The clear button follows the raw text. A space alone must not
      // discard a page, change its scroll position or start another read.
      setState(() {});
      return;
    }
    _search = term;
    _timer?.cancel();
    // Invalidate the previous request immediately, even during debounce.
    _request++;
    setState(() {
      _posts.clear();
      _more = false;
      _error = null;
      _busy = true;
    });
    if (typing && _search.isNotEmpty) {
      _timer = Timer(AppMotion.standard, () => _load());
    } else {
      _load();
    }
  }

  Future<void> _load({bool append = false}) async {
    _timer?.cancel();
    final request = ++_request;
    final forums = context.read<AppState>().forums;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final rows = await forums.feed(
        search: _search,
        category: _category,
        unanswered: _unanswered,
        before: append ? _posts.lastOrNull : null,
      );
      if (!mounted || request != _request) return;
      if (!append) _posts.clear();
      _posts.addAll(rows.take(ForumPost.pageSize));
      _more = rows.length > ForumPost.pageSize;
    } on RemoteException catch (e) {
      if (mounted && request == _request) _error = e.message;
    } finally {
      if (mounted && request == _request) setState(() => _busy = false);
    }
  }

  Future<void> _refresh() async {
    await context.read<AppState>().refresh();
    if (mounted) await _load();
  }

  Future<void> _topic() async {
    final choice = await pickOption<int>(
      context,
      title: 'Forum topic',
      options: List.generate(ForumCategory.values.length + 1, (i) => i),
      selected: (_category?.index ?? -1) + 1,
      label: (i) => i == 0 ? 'All topics' : ForumCategory.values[i - 1].label,
    );
    if (choice == null || !mounted) return;
    if (choice == (_category?.index ?? -1) + 1) return;
    _category = choice == 0 ? null : ForumCategory.values[choice - 1];
    _change();
  }

  Future<void> _publish() async {
    final state = context.read<AppState>();
    if (!state.forums.canPublish) return;
    final viewer = state.me.id;
    FocusScope.of(context).unfocus();
    final post = await showAppSheet<ForumPost>(
      context,
      title: 'New forum post',
      builder: (_) => _Composer(
        viewer: viewer,
        initial: _category ?? ForumCategory.general,
      ),
    );
    if (!mounted || post == null || state.currentUser?.id != viewer) return;
    unawaited(_load());
    await _open(post);
  }

  Future<void> _open(ForumPost post) async {
    FocusScope.of(context).unfocus();
    await pushScreen(
      context,
      ForumThreadScreen(
        postId: post.id,
        onChanged: (updated) {
          if (!mounted) return;
          final index = _posts.indexWhere((p) => p.id == post.id);
          if (index < 0) return;
          setState(() {
            if (updated == null || (_unanswered && updated.replyCount > 0)) {
              _posts.removeAt(index);
            } else {
              _posts[index] = updated;
            }
          });
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final write = state.forums.canPublish;
    final topicSize = MediaQuery.textScalerOf(context).scale(13);
    final filtered = _category != null || _unanswered || _search.isNotEmpty;
    return TabPage(
      title: 'Community',
      actions: [
        if (write)
          IconSquare(
            icon: 'add',
            label: 'New forum post',
            filled: true,
            onTap: _publish,
          ),
        ...moduleShortcuts(context, community: true),
      ],
      onRefresh: _refresh,
      rows: SliverChildBuilderDelegate(
        (_, index) {
          if (index == _posts.length) {
            if (_error != null) {
              return Column(
                children: [
                  Text(_error!),
                  TextButton(
                    onPressed: () => _load(append: _more && _posts.isNotEmpty),
                    child: const Text('Retry'),
                  ),
                ],
              );
            }
            if (_busy) {
              return const Center(
                child: AppLoadingIndicator(label: 'Loading posts…'),
              );
            }
            return TextButton(
              onPressed: () => _load(append: true),
              child: const Text('More posts'),
            );
          }
          final post = _posts[index];
          return FadeIn.list(
            key: ValueKey(post.id),
            index: index,
            keepLeadingRows: true,
            stagger: !filtered,
            child: Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: ForumPostCard(post: post, onTap: () => _open(post)),
            ),
          );
        },
        childCount: _posts.length + (_busy || _more || _error != null ? 1 : 0),
      ),
      children: [
        widget.tabs,
        const SizedBox(height: 14),
        GroupSearchField(
          hint: 'Search forums',
          controller: _query,
          onChanged: () => _change(typing: true),
        ),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            // Reserve the same space for short and long topics. Wrap the
            // pair on compact screens without moving the other filter.
            SizedBox(
              // Small button padding, icon and one line at the current scale.
              width: 52 + 10 * topicSize,
              height: 18 + 1.5 * topicSize,
              child: AppButton(
                label: _category?.label ?? 'All topics',
                icon: 'chevron',
                kind: AppButtonKind.soft,
                small: true,
                expand: true,
                fitLabel: true,
                onTap: _topic,
              ),
            ),
            ChoicePill(
              label: 'Unanswered',
              selected: _unanswered,
              onTap: () {
                _unanswered = !_unanswered;
                _change();
              },
            ),
          ],
        ),
        if (!write) ...[
          const SizedBox(height: 10),
          if (state.canParticipate)
            TextButton(
              onPressed: () => pushScreen(context, const VehicleScreen()),
              child: Text(
                state.me.verification == VerificationStatus.pending
                    ? 'View verification status'
                    : 'Verify ownership to post and reply',
              ),
            )
          else
            Text(
              'Verified members can post and reply.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
        ],
        const SizedBox(height: 14),
        if (!_busy && _error == null && _posts.isEmpty) ...[
          EmptyState(
            icon: filtered ? 'search' : 'chat',
            title: filtered ? 'No matching posts' : 'No forum posts yet',
            message: filtered
                ? 'Try a different search or filter.'
                : write
                ? 'Share an EV tip or ask a question.'
                : null,
          ),
          if (filtered)
            AppButton(
              label: 'Clear filters',
              kind: AppButtonKind.soft,
              onTap: () {
                FocusScope.of(context).unfocus();
                _query.clear();
                _category = null;
                _unanswered = false;
                _change();
              },
            ),
        ],
      ],
    );
  }
}

class _Composer extends StatefulWidget {
  const _Composer({required this.viewer, required this.initial});
  final String viewer;
  final ForumCategory initial;
  @override
  State<_Composer> createState() => _ComposerState();
}

class _ComposerState extends State<_Composer> {
  final _title = TextEditingController();
  final _body = TextEditingController();
  late ForumCategory _category = widget.initial;
  bool _question = false;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _title.dispose();
    _body.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_saving) return;
    final state = context.read<AppState>();
    if (state.currentUser?.id != widget.viewer || !state.forums.canPublish) {
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final post = await state.forums.publish(
        title: _title.text,
        body: _body.text,
        category: _category,
        isQuestion: _question,
      );
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.of(context).pop(post);
      }
    } on RemoteException catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = e.message;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    if (!state.forums.canPublish || widget.viewer != state.currentUser?.id) {
      return const NoticeBox('Verified members can post and reply.');
    }
    final ready = _title.text.trim().isNotEmpty && _body.text.trim().isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Visible to everyone signed in to EVyahe.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
        const SizedBox(height: 12),
        AbsorbPointer(
          absorbing: _saving,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              AppField(
                controller: _title,
                label: 'Title',
                onChanged: (_) => setState(() {}),
              ),
              AppField(
                controller: _body,
                label: 'Details',
                maxLines: 5,
                onChanged: (_) => setState(() {}),
              ),
              const FieldLabel('Topic'),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final topic in ForumCategory.values)
                    ChoicePill(
                      label: topic.label,
                      selected: topic == _category,
                      onTap: () => setState(() => _category = topic),
                    ),
                ],
              ),
              const SizedBox(height: 14),
              ToggleRow(
                title: 'This is a question',
                value: _question,
                onChanged: (v) => setState(() => _question = v),
              ),
            ],
          ),
        ),
        if (_error != null) NoticeBox(_error!, tone: Tone.danger),
        AppButton(
          label: 'Publish',
          expand: true,
          busy: _saving,
          onTap: !ready || _saving ? null : _submit,
        ),
      ],
    );
  }
}
