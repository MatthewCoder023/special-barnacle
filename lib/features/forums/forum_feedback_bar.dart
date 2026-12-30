import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_motion.dart';
import '../../core/widgets/basics.dart';
import '../../core/widgets/overlays.dart';
import '../../data/forum.dart';
import '../../data/remote/remote_store.dart';
import '../../state/app_state.dart';

/// Only the open thread has actions. Feed previews show counts without
/// competing with the tap that opens the discussion.
class ForumFeedbackBar extends StatefulWidget {
  const ForumFeedbackBar({
    super.key,
    required this.item,
    required this.onChanged,
  });
  final ForumContribution item;
  final ValueChanged<ForumFeedback> onChanged;

  @override
  State<ForumFeedbackBar> createState() => _ForumFeedbackBarState();
}

class _ForumFeedbackBarState extends State<ForumFeedbackBar> {
  bool _busy = false;
  ForumRating? _pending;

  Future<void> _act(ForumRating? rating) async {
    if (_busy) return;
    final state = context.read<AppState>();
    final viewer = state.currentUser?.id;
    final item = widget.item;
    setState(() {
      _busy = true;
      _pending = rating;
    });
    try {
      if (rating == null) {
        final reason = await pickOption<String>(
          context,
          title: 'Report to EVyahe',
          options: Forums.reportReasons,
          label: (r) => r,
        );
        if (!mounted || reason == null || viewer != state.currentUser?.id) {
          return;
        }
        final sent = await state.forums.report(item, reason);
        if (!mounted) return;
        widget.onChanged(widget.item.feedback.asReported());
        showToast(
          context,
          sent
              ? 'Report sent to the platform administrator.'
              : 'Already reported.',
        );
      } else {
        final selected = rating == ForumRating.helpful
            ? item.feedback.myHelpful
            : item.feedback.myCredible;
        final fresh = await state.forums.rate(
          item,
          rating,
          selected: !selected,
        );
        if (mounted) widget.onChanged(fresh);
      }
    } on RemoteException catch (e) {
      if (mounted) showToast(context, e.message, success: false);
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _pending = null;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final forums = context.watch<AppState>().forums;
    final data = widget.item.feedback;
    final post = widget.item is ForumPost;
    final canRate = forums.canRate(widget.item);
    final canReport = forums.canReport(widget.item);
    final small = Theme.of(context).textTheme.bodySmall;
    if (!canReport && !canRate && data.helpful == 0 && data.credible == 0) {
      return const SizedBox.shrink();
    }

    Widget vote(ForumRating rating, String label, int count, bool selected) {
      if (!canRate) return Text('$count $label', style: small);
      final saving = _pending == rating;
      return Semantics(
        container: true,
        liveRegion: saving,
        value: count == 1 ? '1 rating' : '$count ratings',
        selected: selected,
        child: Pressable(
          label: saving
              ? 'Saving $label rating'
              : selected
              ? 'Withdraw $label rating'
              : 'Rate $label',
          onTap: _busy ? null : () => _act(rating),
          child: AnimatedContainer(
            duration: AppMotion.of(context, AppMotion.fast),
            curve: AppMotion.move,
            constraints: const BoxConstraints(minHeight: 44),
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(22),
              color: selected ? AppColors.tealSoft : AppColors.cyanMist,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                AppValueTransition(
                  value: (saving, selected),
                  duration: AppMotion.fast,
                  child: AppIcon(
                    saving
                        ? 'clock'
                        : selected
                        ? 'check'
                        : rating == ForumRating.helpful
                        ? 'thumb'
                        : 'shield',
                    size: 14,
                    color: selected ? AppColors.tealDeep : AppColors.inkSoft,
                  ),
                ),
                const SizedBox(width: 5),
                Flexible(
                  child: AppValueTransition(
                    value: count,
                    duration: AppMotion.fast,
                    child: Text(
                      '$label · $count',
                      semanticsLabel: '',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: selected
                            ? AppColors.tealDeep
                            : AppColors.inkSoft,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              vote(
                ForumRating.helpful,
                'Helpful',
                data.helpful,
                data.myHelpful,
              ),
              vote(
                ForumRating.credible,
                'Credible',
                data.credible,
                data.myCredible,
              ),
              if (canReport)
                if (data.reported)
                  const Tag('Reported', tone: Tone.neutral)
                else
                  IconSquare(
                    icon: 'flag',
                    label: post ? 'Report forum post' : 'Report forum reply',
                    onTap: _busy ? null : () => _act(null),
                  ),
            ],
          ),
          if (post) ...[
            const SizedBox(height: 4),
            Text('Credibility reflects readers’ opinions.', style: small),
          ],
        ],
      ),
    );
  }
}
