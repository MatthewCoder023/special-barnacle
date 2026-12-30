import 'models.dart';

enum ForumRating { helpful, credible }

/// Totals and only this viewer's choices. No voter list or reputation score.
class ForumFeedback {
  const ForumFeedback({
    this.helpful = 0,
    this.credible = 0,
    this.myHelpful = false,
    this.myCredible = false,
    this.reported = false,
  });
  final int helpful;
  final int credible;
  final bool myHelpful;
  final bool myCredible;
  final bool reported;

  ForumFeedback asReported() => ForumFeedback(
    helpful: helpful,
    credible: credible,
    myHelpful: myHelpful,
    myCredible: myCredible,
    reported: true,
  );
}

sealed class ForumContribution {
  String get id;
  String get authorId;
  String get body;
  String get kind;
  ForumFeedback get feedback;
}

enum ForumCategory {
  ownership('EV ownership'),
  charging('Charging'),
  battery('Battery'),
  maintenance('Maintenance'),
  recommendations('Buying advice'),
  policy('Government policy'),
  trips('Road trips'),
  general('General');

  const ForumCategory(this.label);
  final String label;
}

/// Public posts never require a group ID. Keep them out of the group feed,
/// group management actions and global refresh.
class ForumPost implements ForumContribution {
  const ForumPost({
    required this.id,
    required this.authorId,
    required this.title,
    required this.body,
    required this.category,
    required this.isQuestion,
    required this.createdAt,
    this.replyCount = 0,
    this.feedback = const ForumFeedback(),
  });

  static const pageSize = 20;
  static const titleLimit = 140;
  static const bodyLimit = 5000;
  static const replyLimit = 2000;

  @override
  String get kind => 'forum_post';
  @override
  final ForumFeedback feedback;
  @override
  final String id;
  @override
  final String authorId;
  final String title;
  @override
  final String body;
  final ForumCategory category;
  final bool isQuestion;
  final DateTime createdAt;
  final int replyCount;

  ForumPost withReplies(int count) => copyWith(replyCount: count);

  ForumPost copyWith({int? replyCount, ForumFeedback? feedback}) => ForumPost(
    id: id,
    authorId: authorId,
    title: title,
    body: body,
    category: category,
    isQuestion: isQuestion,
    createdAt: createdAt,
    replyCount: replyCount ?? this.replyCount,
    feedback: feedback ?? this.feedback,
  );
}

class ForumReply extends Reply implements ForumContribution {
  ForumReply({
    required super.id,
    required super.authorId,
    required super.body,
    required super.createdAt,
    this.feedback = const ForumFeedback(),
  });
  @override
  String get kind => 'forum_reply';
  @override
  final ForumFeedback feedback;

  ForumReply withFeedback(ForumFeedback value) => ForumReply(
    id: id,
    authorId: authorId,
    body: body,
    createdAt: createdAt,
    feedback: value,
  );
}

typedef ForumThread = ({ForumPost post, List<ForumReply> replies});
typedef ForumFilter = ({
  String search,
  ForumCategory? category,
  bool unanswered,
});
