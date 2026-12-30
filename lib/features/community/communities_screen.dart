import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_motion.dart';
import '../../core/utils/format.dart';
import '../../core/widgets/basics.dart';
import '../../data/models.dart';
import '../../state/app_state.dart';
import '../chat/group_chats_screen.dart';
import '../shared/shared_widgets.dart';
import '../shell/module_shortcuts.dart';
import '../events/create_event_screen.dart';
import '../events/events_screen.dart';
import '../forums/forums_screen.dart';
import '../petitions/public_petitions_screen.dart';
import 'community_detail_screen.dart';
import 'create_community_screen.dart';
import 'group_search_field.dart';

/// Group membership, conversations and public activity share Community.
class CommunitiesScreen extends StatefulWidget {
  const CommunitiesScreen({super.key, this.viewRequest});

  /// Lets other screens open a specific view, for example 'Events' from the
  /// Home quick access. The value is cleared once it has been applied.
  final ValueNotifier<String?>? viewRequest;

  @override
  State<CommunitiesScreen> createState() => _CommunitiesScreenState();
}

class _CommunitiesScreenState extends State<CommunitiesScreen> {
  String _view = 'My groups';
  int _type = 0;
  final _query = TextEditingController();

  @override
  void initState() {
    super.initState();
    widget.viewRequest?.addListener(_applyRequest);
    _applyRequest();
  }

  @override
  void dispose() {
    _query.dispose();
    widget.viewRequest?.removeListener(_applyRequest);
    super.dispose();
  }

  void _applyRequest() {
    final requested = widget.viewRequest?.value;
    if (requested == null) return;
    widget.viewRequest!.value = null;
    if (mounted) setState(() => _view = requested);
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    // Admins and providers do not join communities, so they only browse.
    final browsing = state.isAdmin || state.isProvider;
    final views = [
      if (!browsing) 'My groups',
      if (state.canParticipate) 'Chats',
      'Discover',
      'Forums',
      'Petitions',
      'Events',
    ];
    final view = views.contains(_view) ? _view : views.first;
    void select(int i) {
      FocusScope.of(context).unfocus();
      setState(() => _view = views[i]);
    }

    final tabs = LayoutBuilder(
      builder: (context, bounds) {
        final scale = MediaQuery.textScalerOf(context).scale(15) / 15;
        if (bounds.maxWidth < 82 * scale * views.length) {
          return PillRow(
            key: const PageStorageKey('community-sections'),
            labels: views,
            index: views.indexOf(view),
            onChanged: select,
            padding: EdgeInsets.zero,
          );
        }
        return SegmentedTabs(
          labels: views,
          index: views.indexOf(view),
          onChanged: select,
        );
      },
    );
    if (view == 'Chats') {
      return GroupChatsScreen(
        tabs: tabs,
        onDiscover: () => select(views.indexOf('Discover')),
      );
    }
    if (view == 'Forums') {
      return ForumsScreen(key: ValueKey(state.currentUser?.id), tabs: tabs);
    }
    if (view == 'Petitions') {
      return PublicPetitionsScreen(
        key: ValueKey(state.petitions.viewer),
        tabs: tabs,
      );
    }
    if (view == 'Events') {
      return EventsPanel(
        tabs: tabs,
        actions: [
          if (state.managedGroups.isNotEmpty)
            IconSquare(
              icon: 'add',
              label: 'Create an event',
              filled: true,
              onTap: () => pushScreen(context, const CreateEventScreen()),
            ),
          ...moduleShortcuts(context, community: true),
        ],
      );
    }
    final discover = view == 'Discover';
    final filtered = _type != 0 || _query.text.trim().isNotEmpty;
    final typeFilter = _type == 0 ? null : CommunityType.values[_type - 1];
    final groups = switch (view) {
      'Discover' =>
        state.approvedCommunities
            .where(
              (c) =>
                  (typeFilter == null || c.type == typeFilter) &&
                  c.matchesSearch(_query.text),
            )
            .toList(),
      _ => [
        ...state.myGroups,
        ...state.myPendingCommunities,
        ...state.requestedGroups,
      ],
    };
    return TabPage(
      title: 'Community',
      rows: rowsAfterEntrance(
        groups,
        (group) => CommunityCard(key: ValueKey(group.id), community: group),
      ),
      actions: [
        if (state.canParticipate)
          IconSquare(
            icon: 'add',
            label: 'Create an EV group',
            filled: true,
            onTap: () => pushScreen(context, const CreateCommunityScreen()),
          ),
        ...moduleShortcuts(context, community: true),
      ],
      children: [
        tabs,
        const SizedBox(height: 14),
        Swap(
          id: view,
          child: Column(
            children: [
              if (discover) ...[
                GroupSearchField(
                  hint: 'Search EV groups',
                  controller: _query,
                  onChanged: () => setState(() {}),
                ),
                PillRow(
                  padding: EdgeInsets.zero,
                  labels: [
                    'All',
                    for (final t in CommunityType.values) t.label,
                  ],
                  index: _type,
                  onChanged: (i) => setState(() => _type = i),
                ),
                const SizedBox(height: 14),
              ],
              if (groups.isEmpty && discover) ...[
                const EmptyState(
                  icon: 'search',
                  title: 'No matching groups',
                  message: 'Try a different name, model or region.',
                ),
                if (filtered)
                  AppButton(
                    label: 'Clear filters',
                    kind: AppButtonKind.soft,
                    onTap: () {
                      FocusScope.of(context).unfocus();
                      _query.clear();
                      setState(() => _type = 0);
                    },
                  ),
              ] else if (groups.isEmpty) ...[
                const EmptyState(
                  icon: 'community',
                  title: 'No communities yet',
                ),
                AppButton(
                  label: 'Discover EV groups',
                  onTap: () => select(views.indexOf('Discover')),
                ),
              ],
              for (final (i, c) in groups.take(AppMotion.entranceRows).indexed)
                FadeIn.list(
                  key: ValueKey(c.id),
                  index: i,
                  stagger: !discover || _query.text.isEmpty,
                  child: CommunityCard(community: c),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class CommunityCard extends StatelessWidget {
  const CommunityCard({super.key, required this.community});

  final Community community;

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final c = community;
    final role = state.roleIn(c);
    final parent = c.parentId == null ? null : state.communityById(c.parentId!);
    final tribes = state.tribesOf(c).length;
    final pending = c.status == ApprovalStatus.pending;
    final reviewCount = state.requestsToReview(c);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: AppCard(
        onTap: () =>
            pushScreen(context, CommunityDetailScreen(communityId: c.id)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 46,
                  height: 46,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: c.isTribe ? AppColors.tealSoft : AppColors.cyanSoft,
                    borderRadius: BorderRadius.circular(15),
                  ),
                  child: AppIcon(
                    c.isTribe ? 'flag' : 'community',
                    size: 20,
                    color: c.isTribe ? AppColors.tealDeep : AppColors.cyanDeep,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        c.name,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      const SizedBox(height: 2),
                      AppValueTransition(
                        value: (c.memberCount, tribes, parent?.id),
                        alignment: Alignment.centerLeft,
                        duration: AppMotion.fast,
                        child: Text(
                          parent != null
                              ? 'Tribe of ${parent.name}'
                              : [
                                  plural(c.memberCount, 'member'),
                                  if (tribes > 0) plural(tribes, 'tribe'),
                                ].join(' · '),
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ),
                    ],
                  ),
                ),
                const AppIcon('chevron', size: 18, color: AppColors.inkFaint),
              ],
            ),
            if (c.description.trim().isNotEmpty) ...[
              const SizedBox(height: 12),
              _GroupDescription(key: ValueKey(c.id), text: c.description),
            ],
            const SizedBox(height: 12),
            AppAnimatedSize(
              alignment: Alignment.topLeft,
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  Tag(c.type.label),
                  Tag(c.joinPolicy.label, tone: Tone.neutral),
                  if (c.requiresVerification)
                    const Tag(
                      'Verified owners',
                      tone: Tone.success,
                      icon: 'check',
                    ),
                  if (role != null) Tag(role.label, tone: Tone.teal),
                  if (pending)
                    const Tag('Waiting for admin approval', tone: Tone.warning),
                  if (state.hasRequested(c))
                    const Tag('Request sent', tone: Tone.warning),
                  if (reviewCount > 0)
                    Tag(
                      plural(reviewCount, 'join request'),
                      tone: Tone.warning,
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Keep a short card as a single navigation target. Only offer expansion
/// when the actual line layout would truncate the description.
class _GroupDescription extends StatefulWidget {
  const _GroupDescription({super.key, required this.text});
  final String text;

  @override
  State<_GroupDescription> createState() => _GroupDescriptionState();
}

class _GroupDescriptionState extends State<_GroupDescription> {
  bool _open = false;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      final style = DefaultTextStyle.of(context).style
          .copyWith(color: AppColors.inkSoft, fontSize: 13.5);
      final measure = TextPainter(
        text: TextSpan(text: widget.text, style: style),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        ellipsis: '…',
        maxLines: 2,
      )..layout(maxWidth: bounds.maxWidth);
      final long = measure.didExceedMaxLines;
      measure.dispose();
      if (!long) return Text(widget.text, style: style);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AppAnimatedSize(
            alignment: Alignment.topLeft,
            child: Text(
              widget.text,
              style: style,
              maxLines: _open ? null : 2,
              overflow: _open ? TextOverflow.clip : TextOverflow.ellipsis,
            ),
          ),
          Semantics(
            container: true,
            expanded: _open,
            child: Pressable(
              onTap: () => setState(() => _open = !_open),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: Text(
                  _open ? 'Show less' : 'Read more',
                  style: Theme.of(context).textTheme.labelLarge
                      ?.copyWith(color: AppColors.cyanDeep),
                ),
              ),
            ),
          ),
        ],
      );
    },
  );
}
