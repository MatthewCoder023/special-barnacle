import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_colors.dart';
import '../../core/widgets/basics.dart';
import '../../core/widgets/overlays.dart';
import '../../data/models.dart';
import '../../data/petition.dart';
import '../../data/remote/remote_store.dart';
import '../../state/app_state.dart';

/// The sheet owns its input until the server accepts it. A failed write
/// leaves the draft, comment or minimum turnout available for correction.
Future<int?> showPetitionForm(
  BuildContext context,
  String communityId,
  PetitionAction action, {
  Petition? item,
  int? eligible,
  PetitionDraft? initial,
}) {
  final session = context.read<AppState>().petitions.sessionFor(communityId);
  return showAppSheet<int>(
    context,
    title: switch (action) {
      PetitionAction.create => 'New petition',
      PetitionAction.edit => 'Edit draft',
      PetitionAction.comment => 'Add comment',
      PetitionAction.start => 'Open group vote',
      _ => throw ArgumentError.value(action),
    },
    builder: (_) => _PetitionForm(
      communityId: communityId,
      action: action,
      item: item,
      initial: initial,
      eligible: eligible,
      session: session,
    ),
  );
}

class _PetitionForm extends StatefulWidget {
  const _PetitionForm({
    required this.communityId,
    required this.action,
    required this.session,
    this.item,
    this.initial,
    this.eligible,
  });
  final String communityId;
  final PetitionAction action;
  final PetitionSession session;
  final Petition? item;
  final PetitionDraft? initial;
  final int? eligible;

  @override
  State<_PetitionForm> createState() => _PetitionFormState();
}

class _PetitionFormState extends State<_PetitionForm> {
  late final _title = TextEditingController(text: widget.initial?.title);
  late final _objective = TextEditingController(
    text: widget.initial?.objective,
  );
  late final _background = TextEditingController(
    text: widget.initial?.background,
  );
  late final _arguments = TextEditingController(
    text: widget.initial?.arguments,
  );
  late final _input = TextEditingController(
    text: widget.eligible == null
        ? null
        : ((widget.eligible! + 1) ~/ 2).toString(),
  );
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    for (final controller in [
      _title,
      _objective,
      _background,
      _arguments,
      _input,
    ]) {
      controller.dispose();
    }
    super.dispose();
  }

  bool get _start => widget.action == PetitionAction.start;
  bool get _comment => widget.action == PetitionAction.comment;

  bool _allowed(AppState state) {
    final petitions = state.petitions;
    final group = petitions.group(widget.communityId);
    if (group == null ||
        widget.session != petitions.sessionFor(widget.communityId)) {
      return false;
    }
    if (_start) return state.canManage(group);
    if (_comment) return true;
    return widget.item == null
        ? state.canPropose(group)
        : petitions.canEdit(group, widget.item!);
  }

  Future<void> _save() async {
    final state = context.read<AppState>();
    if (_saving || !_allowed(state)) return;
    final quorum = int.tryParse(_input.text.trim());
    if (_start && (quorum == null || quorum < 1 || quorum > widget.eligible!)) {
      setState(() => _error = 'Choose a number from 1 to ${widget.eligible}.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final result = await state.petitions.change(
        widget.communityId,
        widget.action,
        item: widget.item,
        quorum: quorum,
        comment: _input.text,
        draft: _start || _comment
            ? null
            : PetitionDraft(
                title: _title.text,
                objective: _objective.text,
                background: _background.text,
                arguments: _arguments.text,
              ),
      );
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.of(context).pop(result);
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

  Future<void> _prefill(List<Concern> concerns) async {
    final concern = await pickOption<Concern>(
      context,
      title: 'Choose a concern',
      options: concerns,
      label: (c) => c.title,
    );
    if (!mounted || concern == null || !_allowed(context.read<AppState>())) {
      return;
    }
    setState(() {
      _title.text = concern.title;
      _background.text = concern.details;
    });
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    if (!_allowed(state)) return const Text('Petition unavailable.');
    final concerns = state.concernsOf(widget.communityId);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_start) ...[
          Text(
            '${widget.eligible} eligible members. Voting lasts seven days. Approval requires the minimum turnout and more than half of votes in favor.',
          ),
          const SizedBox(height: 14),
          AppField(
            controller: _input,
            label: 'Minimum votes',
            keyboardType: TextInputType.number,
          ),
          const Text('Opening the vote locks the text and closes discussion.'),
        ] else if (_comment)
          AppField(controller: _input, label: 'Comment', maxLines: 4)
        else ...[
          if (widget.initial == null && concerns.isNotEmpty)
            AppButton(
              label: 'Start from a concern',
              kind: AppButtonKind.soft,
              onTap:
                  _saving ||
                      _title.text.isNotEmpty ||
                      _background.text.isNotEmpty
                  ? null
                  : () => _prefill(concerns),
            ),
          const SizedBox(height: 10),
          AppField(
            controller: _title,
            label: 'Title',
            onChanged: (_) => setState(() {}),
          ),
          AppField(controller: _objective, label: 'Objective', maxLines: 2),
          AppField(
            controller: _background,
            label: 'Background',
            maxLines: 3,
            onChanged: (_) => setState(() {}),
          ),
          AppField(
            controller: _arguments,
            label: 'Supporting arguments',
            maxLines: 3,
          ),
          Text(
            'Only the author and group leaders can see a draft.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
        if (_error != null)
          Text(_error!, style: const TextStyle(color: AppColors.danger)),
        const SizedBox(height: 14),
        AppButton(
          label: _start
              ? 'Start voting'
              : _comment
              ? 'Post comment'
              : 'Save draft',
          expand: true,
          busy: _saving,
          onTap: _saving ? null : _save,
        ),
      ],
    );
  }
}
