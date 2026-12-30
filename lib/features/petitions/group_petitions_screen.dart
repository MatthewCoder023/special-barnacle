import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_motion.dart';
import '../../core/utils/format.dart';
import '../../core/widgets/basics.dart';
import '../../core/widgets/overlays.dart';
import '../../data/models.dart';
import '../../data/petition.dart';
import '../../data/remote/remote_store.dart';
import '../../domain/community_rules.dart';
import '../../state/app_state.dart';
import '../engagement/proposal_screens.dart' show QuorumProgress;
import '../shared/shared_widgets.dart';
import 'petition_form.dart';
import 'public_petition_screen.dart';

/// Group list and petition detail use the same private, paginated read.
class GroupPetitionsScreen extends StatefulWidget {
  const GroupPetitionsScreen({
    super.key,
    required this.communityId,
    this.target,
  });
  final String communityId;
  final int? target;
  @override
  State<GroupPetitionsScreen> createState() => _GroupPetitionsScreenState();
}

class _GroupPetitionsScreenState extends State<GroupPetitionsScreen>
    with WidgetsBindingObserver {
  late final Petitions _petitions;
  late final PetitionSession _viewer;
  final _items = <Petition>[];
  final _comments = <Reply>[];
  int _eligible = 0;
  Timer? _timer;
  bool _loading = false;
  bool _saving = false;
  bool _more = false;
  String? _error;
  bool? _choice;
  bool get _detail => widget.target != null;
  bool get _busy => _loading || _saving;
  Community? get _group => _viewer == _petitions.sessionFor(widget.communityId)
      ? _petitions.group(widget.communityId)
      : null;

  @override
  void initState() {
    super.initState();
    _petitions = context.read<AppState>().petitions;
    _viewer = _petitions.sessionFor(widget.communityId);
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        ModalRoute.of(context)?.isCurrent == true &&
        !_busy) {
      _load();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _load({bool more = false}) async {
    if (_loading || _group == null) return;
    _timer?.cancel();
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final page = await _petitions.page(
        widget.communityId,
        target: widget.target,
        beforeId: !more
            ? null
            : _detail
            ? int.parse(_comments.last.id)
            : _items.last.id,
      );
      if (!mounted || _group == null) return;
      final previous = _items.firstOrNull;
      final current = page.items.firstOrNull;
      if (_detail && more && previous?.revision != current?.revision) {
        // Never join discussion from different revisions.
        _loading = false;
        await _load();
        return;
      }
      if (!more || _detail) _items.clear();
      if (!more) _comments.clear();
      _items.addAll(page.items.take(PetitionPage.size));
      _comments.addAll(page.comments.take(PetitionPage.size));
      _more =
          (_detail ? page.comments.length : page.items.length) >
          PetitionPage.size;
      _eligible = page.eligible;
      if (!more) _choice = current?.myVote;

      // Use the server's clock even when the phone's time is inaccurate.
      final deadlines =
          _items
              .where((p) => p.status == PetitionStatus.voting)
              .map((p) => p.deadline!)
              .toList()
            ..sort();
      if (deadlines.isNotEmpty) {
        _timer = Timer(
          deadlines.first.difference(page.serverTime) +
              const Duration(seconds: 1),
          () {
            if (mounted && !_saving) _load();
          },
        );
      }
    } on RemoteException catch (e) {
      if (!mounted) return;
      _items.clear();
      _comments.clear();
      _error = e.message;
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _open(int id) async {
    await pushScreen<void>(
      context,
      GroupPetitionsScreen(communityId: widget.communityId, target: id),
    );
    if (mounted) await _load();
  }

  Future<void> _publication(Petition item) async {
    if (_busy || _group == null) return;
    var id = item.publicationId;
    if (id == null) {
      final confirmed = await confirmAction(
        context,
        title: 'Publish this petition?',
        message: 'Everyone signed in to EVyahe will see the approved text and group name. Discussion and votes stay private.',
        confirmLabel: 'Publish',
      );
      if (!mounted || !confirmed || _group == null || _busy) return;
      setState(() => _saving = true);
      try {
        id = await _petitions.publish(item);
      } on RemoteException catch (error) {
        if (mounted && _group != null) {
          showToast(context, error.message, success: false);
        }
      } finally {
        if (mounted) setState(() => _saving = false);
      }
    }
    if (!mounted || _group == null) return;
    if (id != null) {
      await pushScreen<void>(context, PublicPetitionScreen(id: id));
    }
    if (mounted) await _load();
  }

  Future<void> _form(
    PetitionAction action, {
    Petition? item,
    PetitionDraft? initial,
  }) async {
    if (_busy || _group == null) return;
    final id = await showPetitionForm(
      context,
      widget.communityId,
      action,
      item: item,
      initial: initial,
      eligible: action == PetitionAction.start ? _eligible : null,
    );
    if (!mounted || _group == null) return;
    if (id != null && action == PetitionAction.create) {
      await _open(id);
    } else {
      await _load();
    }
  }

  Future<void> _confirm(Petition item, PetitionAction action) async {
    if (_busy || _group == null) return;
    final choice = _choice;
    final (title, message, label) = switch (action) {
      PetitionAction.submit => (
        'Start group review?',
        'Group members will be able to read and discuss this petition.',
        'Submit',
      ),
      PetitionAction.redraft => (
        'Return to draft?',
        'This hides the petition from members. The next review will start with a new discussion.',
        'Return to draft',
      ),
      PetitionAction.vote => (
        choice == true ? 'Approve this petition?' : 'Reject this petition?',
        'Your choice stays private. You can change it until voting ends.',
        'Confirm vote',
      ),
      _ => throw ArgumentError.value(action),
    };
    final confirmed = await confirmAction(
      context,
      title: title,
      message: message,
      confirmLabel: label,
    );
    if (!confirmed || !mounted || _group == null || _busy) return;
    setState(() => _saving = true);
    try {
      await _petitions.change(
        widget.communityId,
        action,
        item: item,
        approve: choice,
      );
      if (mounted && _group != null && action == PetitionAction.vote) {
        showToast(context, 'Vote saved');
      }
    } on RemoteException catch (e) {
      if (mounted && _group != null) {
        showToast(context, e.message, success: false);
      }
    } finally {
      if (mounted) {
        setState(() => _saving = false);
        await _load();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final group = _group;
    final title = _detail ? 'Petition' : 'Group petitions';
    if (group == null) {
      return DetailScaffold(
        title: title,
        children: const [
          EmptyState(icon: 'lock', title: 'Group membership required'),
        ],
      );
    }
    final visible = _items.where((p) => _petitions.canView(group, p)).toList();
    final count = _detail ? _comments.length : visible.length;
    final item = visible.firstOrNull;
    final showRows = _error == null && item != null;
    return DetailScaffold(
      title: title,
      actions: [
        if (!_detail && state.canPropose(group))
          IconSquare(
            icon: 'add',
            label: 'New petition',
            filled: true,
            onTap: _busy ? null : () => _form(PetitionAction.create),
          ),
      ],
      rows: !showRows
          ? null
          : SliverChildBuilderDelegate((context, index) {
              if (index == count) {
                return AppButton(
                  label: _detail ? 'Older comments' : 'More petitions',
                  kind: AppButtonKind.soft,
                  busy: _loading,
                  onTap: _busy ? null : () => _load(more: true),
                );
              }
              return Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: FadeIn.list(
                  index: index,
                  child: _detail
                      ? _commentCard(_comments[index])
                      : _summary(visible[index]),
                ),
              );
            }, childCount: count + (_more ? 1 : 0)),
      children: [
        SectionHeader(
          group.name,
          action: 'Refresh',
          onAction: _busy ? null : _load,
        ),
        if (_loading && item == null)
          const AppLoadingIndicator()
        else if (_error != null)
          EmptyState(
            icon: 'alert',
            title: 'Could not load petitions',
            message: _error,
          )
        else if (item == null)
          EmptyState(
            icon: 'document',
            title: _detail ? 'Petition unavailable' : 'No group petitions yet',
            message: !_detail && state.canPropose(group)
                ? 'Use + to draft a petition for your group.'
                : null,
          )
        else if (_detail)
          ..._body(state, group, item),
      ],
    );
  }

  Widget _summary(Petition p) => AppCard(
    onTap: () => _open(p.id),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _status(p),
        const SizedBox(height: 10),
        Text(p.content.title, style: Theme.of(context).textTheme.titleSmall),
        const SizedBox(height: 6),
        Text(switch (p.status) {
          PetitionStatus.draft => 'Only the author and group leaders',
          PetitionStatus.review => plural(p.commentCount, 'comment'),
          PetitionStatus.voting =>
            '${plural(p.totalVotes, 'vote')} · Ends ${fmtDateTime(p.deadline!)}',
          _ =>
            '${p.approvals} approved · ${p.totalVotes - p.approvals!} rejected',
        }, style: Theme.of(context).textTheme.bodySmall),
      ],
    ),
  );

  Widget _status(Petition p) => Tag(
    p.stageLabel,
    tone: p.closedAt != null
        ? Tone.neutral
        : switch (p.status) {
            PetitionStatus.approved => Tone.success,
            PetitionStatus.voting => Tone.teal,
            PetitionStatus.review => Tone.cyan,
            _ => Tone.neutral,
          },
  );

  Widget _commentCard(Reply note) => AppCard(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        AuthorLine(userId: note.authorId, at: note.createdAt),
        const SizedBox(height: 10),
        Text(note.body),
      ],
    ),
  );

  List<Widget> _body(AppState state, Community group, Petition p) {
    final edit = _petitions.canEdit(group, p);
    final theme = Theme.of(context).textTheme;
    return [
      AppCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _status(p),
            const SizedBox(height: 10),
            Text(p.content.title, style: theme.titleMedium),
            const SizedBox(height: 10),
            AuthorLine(userId: p.authorId, at: p.createdAt),
            for (final (label, body) in [
              ('Objective', p.content.objective),
              ('Background', p.content.background),
              ('Supporting arguments', p.content.arguments),
            ]) ...[
              const SizedBox(height: 14),
              Text(label, style: theme.titleSmall),
              const SizedBox(height: 4),
              Text(body),
            ],
          ],
        ),
      ),
      const SizedBox(height: 12),
      if (p.status == PetitionStatus.draft && edit) ...[
        AppButton(
          label: 'Submit for review',
          expand: true,
          busy: _saving,
          onTap: _busy ? null : () => _confirm(p, PetitionAction.submit),
        ),
        const SizedBox(height: 8),
        AppButton(
          label: 'Edit draft',
          expand: true,
          kind: AppButtonKind.soft,
          onTap: _busy
              ? null
              : () => _form(PetitionAction.edit, item: p, initial: p.content),
        ),
      ],
      if (p.status == PetitionStatus.review) ...[
        if (state.canManage(group) && p.commentCount > 0)
          AppButton(
            label: 'Open group vote',
            expand: true,
            onTap: _busy ? null : () => _form(PetitionAction.start, item: p),
          ),
        if (edit)
          AppButton(
            label: 'Return to draft',
            kind: AppButtonKind.ghost,
            expand: true,
            onTap: _busy ? null : () => _confirm(p, PetitionAction.redraft),
          ),
      ],
      if (p.quorum != null) _ballot(p),
      if (p.status == PetitionStatus.approved &&
          (p.publicationId != null || _petitions.leads(group.id)))
        AppButton(
          label: p.publicationId == null
              ? 'Publish petition'
              : 'View public petition',
          expand: true,
          busy: _saving,
          onTap: _busy ? null : () => _publication(p),
        ),
      if (p.status == PetitionStatus.rejected && edit)
        AppButton(
          label: 'Revise as new draft',
          kind: AppButtonKind.soft,
          expand: true,
          onTap: _busy
              ? null
              : () => _form(PetitionAction.create, initial: p.content),
        ),
      if (p.status != PetitionStatus.draft)
        const SectionHeader('Group discussion'),
      if (p.status == PetitionStatus.review) ...[
        if (p.commentCount == 0)
          const Text(
            'Discuss this petition before a group leader opens voting.',
          ),
        const SizedBox(height: 10),
        AppButton(
          label: 'Add comment',
          kind: AppButtonKind.soft,
          expand: true,
          onTap: _busy ? null : () => _form(PetitionAction.comment, item: p),
        ),
        const SizedBox(height: 12),
      ],
    ];
  }

  Widget _ballot(Petition p) {
    final quorum = p.quorum!;
    final tally = Tally(
      firstChoice: const [],
      totalVotes: p.totalVotes,
      quorum: quorum,
      winner: null,
      rounds: 1,
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: AppCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${plural(p.totalVotes, 'vote')} · $quorum required',
              style: Theme.of(context).textTheme.titleSmall,
            ),
            const SizedBox(height: 10),
            QuorumProgress(tally: tally, quorum: quorum),
            const SizedBox(height: 10),
            if (p.status.decided) ...[
              Text(
                '${p.approvals} approved · ${p.totalVotes - p.approvals!} rejected',
              ),
              Text(
                !tally.quorumMet
                    ? 'Minimum turnout was not met.'
                    : p.status == PetitionStatus.rejected
                    ? 'Approval needed more than half of the votes.'
                    : p.publicationId == null
                    ? 'Approved by the group. This petition is still private.'
                    : 'The group discussion and votes remain private.',
              ),
            ] else ...[
              Text('Ends ${fmtDateTime(p.deadline!)}'),
              const Text(
                'More than half of votes must approve. Choices are private.',
              ),
              const SizedBox(height: 12),
              if (p.myVote != null)
                Text(p.myVote! ? 'Your vote · Approve' : 'Your vote · Reject'),
              Wrap(
                spacing: 10,
                runSpacing: 8,
                children: [
                  for (final vote in [true, false])
                    ChoicePill(
                      label: vote ? 'Approve' : 'Reject',
                      selected: _choice == vote,
                      onTap: _busy
                          ? null
                          : () => setState(() => _choice = vote),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              AppButton(
                label: p.myVote == null ? 'Cast vote' : 'Change vote',
                expand: true,
                busy: _saving,
                onTap: _busy || _choice == p.myVote || _choice == null
                    ? null
                    : () => _confirm(p, PetitionAction.vote),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
