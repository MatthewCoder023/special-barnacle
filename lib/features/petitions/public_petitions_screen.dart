import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_motion.dart';
import '../../core/utils/format.dart';
import '../../core/widgets/basics.dart';
import '../../data/petition.dart';
import '../../data/remote/remote_store.dart';
import '../../state/app_state.dart';
import '../community/group_search_field.dart';
import '../shared/shared_widgets.dart';
import '../shell/module_shortcuts.dart';
import 'public_petition_screen.dart';

class PublicPetitionsScreen extends StatefulWidget {
  const PublicPetitionsScreen({super.key, required this.tabs});
  final Widget tabs;

  @override
  State<PublicPetitionsScreen> createState() => _PublicPetitionsScreenState();
}

class _PublicPetitionsScreenState extends State<PublicPetitionsScreen> {
  final _query = TextEditingController();
  final _items = <PublicPetition>[];
  Timer? _timer;
  int _request = 0;
  bool _loading = false;
  bool _more = false;
  String? _error;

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

  void _search() {
    _timer?.cancel();
    _request++;
    setState(() {
      _items.clear();
      _more = false;
      _loading = true;
      _error = null;
    });
    if (_query.text.trim().isEmpty) {
      _load();
    } else {
      _timer = Timer(AppMotion.standard, _load);
    }
  }

  Future<void> _load({bool more = false}) async {
    _timer?.cancel();
    final request = ++_request;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final page = await context.read<AppState>().petitions.directory(
        search: _query.text,
        beforeId: more ? _items.lastOrNull?.id : null,
      );
      if (!mounted || request != _request) return;
      if (!more) _items.clear();
      _items.addAll(page.take(PetitionPage.size));
      _more = page.length > PetitionPage.size;
    } on RemoteException catch (e) {
      if (mounted && request == _request) _error = e.message;
    } finally {
      if (mounted && request == _request) setState(() => _loading = false);
    }
  }

  Future<void> _refresh() async {
    await context.read<AppState>().refresh();
    if (mounted) await _load();
  }

  void _open(PublicPetition item) {
    FocusScope.of(context).unfocus();
    pushScreen(
      context,
      PublicPetitionScreen(
        id: item.id,
        onChanged: (updated) {
          if (!mounted) return;
          final index = _items.indexWhere((p) => p.id == item.id);
          if (index < 0) return;
          setState(() {
            if (updated == null) {
              _items.removeAt(index);
            } else {
              _items[index] = updated;
            }
          });
        },
      ),
    );
  }

  Widget _footer() {
    if (_loading) return const AppLoadingIndicator(label: 'Loading petitions…');
    if (_error != null) {
      return Column(
        children: [
          Text(_error!),
          AppButton(
            label: 'Retry',
            kind: AppButtonKind.soft,
            onTap: () => _load(more: _more && _items.isNotEmpty),
          ),
        ],
      );
    }
    if (_more) {
      return AppButton(
        label: 'More petitions',
        kind: AppButtonKind.soft,
        onTap: () => _load(more: true),
      );
    }
    if (_items.isNotEmpty) return const SizedBox.shrink();
    final filtered = _query.text.trim().isNotEmpty;
    return EmptyState(
      icon: 'document',
      title: filtered ? 'No matching petitions' : 'No published petitions yet',
      message: filtered ? 'Try another title, group or petition number.' : 'Groups discuss and vote on petitions in Voice before publishing them here.',
    );
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return TabPage(
      title: 'Community',
      actions: moduleShortcuts(context, community: true),
      onRefresh: _refresh,
      rows: SliverChildBuilderDelegate((context, index) {
        if (index == _items.length) return _footer();
        final p = _items[index];
        return Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: FadeIn.list(
            key: ValueKey(p.id),
            index: index,
            keepLeadingRows: true,
            child: AppCard(
              onTap: () => _open(p),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Tag(
                        p.closed ? 'Closed' : 'Published',
                        tone: p.closed ? Tone.neutral : Tone.teal,
                      ),
                      if (p.supported)
                        const Tag(
                          'Supported',
                          tone: Tone.success,
                          icon: 'check',
                        ),
                      Text(
                        '#${p.id} · ${fmtDate(p.publishedAt)}',
                        style: text.bodySmall,
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Text(p.title, style: text.titleMedium),
                  const SizedBox(height: 4),
                  Text(p.groupName, style: text.bodySmall),
                  const SizedBox(height: 10),
                  Text(
                    p.objective,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 12),
                  PetitionCounts(item: p, announce: false),
                ],
              ),
            ),
          ),
        );
      }, childCount: _items.length + 1),
      children: [
        widget.tabs,
        const SizedBox(height: 14),
        GroupSearchField(
          hint: 'Search petitions, groups or #',
          controller: _query,
          onChanged: _search,
        ),
      ],
    );
  }
}
