import 'package:material_ui/material_ui.dart';

import '../../core/theme/app_colors.dart';
import '../../core/utils/format.dart';
import '../../core/widgets/basics.dart';
import '../../data/forum.dart';
import '../shared/shared_widgets.dart';
import 'forum_feedback_bar.dart';

class ForumPostCard extends StatelessWidget {
  const ForumPostCard({
    super.key,
    required this.post,
    this.onTap,
    this.onFeedback,
  });
  final ForumPost post;
  final VoidCallback? onTap;
  final ValueChanged<ForumFeedback>? onFeedback;

  @override
  Widget build(BuildContext context) {
    final preview = onTap != null;
    return AppCard(
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AuthorLine(userId: post.authorId, at: post.createdAt),
          const SizedBox(height: 10),
          Text(
            post.title,
            style: Theme.of(context).textTheme.titleSmall,
            maxLines: preview ? 3 : null,
            overflow: preview ? TextOverflow.ellipsis : null,
          ),
          const SizedBox(height: 4),
          Text(
            post.body,
            maxLines: preview ? 2 : null,
            overflow: preview ? TextOverflow.ellipsis : null,
            style: preview
                ? const TextStyle(color: AppColors.inkSoft, fontSize: 13.5)
                : null,
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Tag(post.category.label),
              if (post.isQuestion) const Tag('Question', tone: Tone.teal),
              if (preview && post.feedback.helpful > 0)
                Text(
                  '${post.feedback.helpful} helpful',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              if (preview && post.feedback.credible > 0)
                Text(
                  '${post.feedback.credible} credible',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              if (preview)
                AppValueTransition(
                  value: post.replyCount,
                  child: Text(
                    plural(post.replyCount, 'reply', 'replies'),
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
            ],
          ),
          if (onFeedback != null)
            ForumFeedbackBar(item: post, onChanged: onFeedback!),
        ],
      ),
    );
  }
}
