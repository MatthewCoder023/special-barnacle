import 'dart:typed_data';

/// Only bounded PNG previews go through the chat bucket. Reject large
/// dimensions before asking the platform to decode downloaded media.
bool validChatImage(Uint8List bytes) {
  const png = [137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82];
  if (bytes.length < 33 || bytes.length > 2 * 1024 * 1024) return false;
  for (var i = 0; i < png.length; i++) {
    if (bytes[i] != png[i]) return false;
  }
  final header = ByteData.sublistView(bytes);
  final width = header.getUint32(16), height = header.getUint32(20);
  return width > 0 && height > 0 && width <= 1024 && height <= 1024;
}

/// Signals only. Even after a reconnect the backend decides which rows
/// the current membership can read.
enum GroupChatChange { connected, offline, access, message, history }

/// The notification center never needs a message body or photo reference.
typedef GroupChatAlert = ({
  String communityId,
  DateTime joinedAt,
  int unreadCount,
});

class GroupChatReport {
  const GroupChatReport({
    required this.id,
    required this.reason,
    required this.message,
  });

  static const pageSize = 30;
  static const reasons = [
    'Spam or selling',
    'Inaccurate information',
    'Harassment or abuse',
    'Inappropriate image',
    'Off-topic',
  ];

  final int id;
  final String reason;
  final GroupChatMessage message;
}

/// Messages are loaded per group, never as part of a complete app snapshot.
/// The server-issued id is also the exclusive cursor for older pages.
class GroupChatMessage {
  const GroupChatMessage({
    required this.id,
    required this.communityId,
    required this.senderId,
    required this.createdAt,
    required this.body,
    this.imageId,
    this.removedAt,
  });

  static const maxLength = 2000;
  static const pageSize = 40;

  final int id;
  final String communityId;
  final String senderId;
  final DateTime createdAt;
  final String? body;
  final String? imageId;
  String? get imagePath => imageId == null || isRemoved
      ? null
      : '$communityId/$senderId/$imageId.png';
  final DateTime? removedAt;

  bool get isRemoved => removedAt != null;
}

/// One viewer's inbox entry. Resolve the name, roster and roles from the
/// current Community so a rename or membership change cannot diverge.
class GroupChatSummary {
  const GroupChatSummary({
    required this.communityId,
    this.latestMessage,
    this.lastReadId = 0,
    this.unreadCount = 0,
    this.muted = false,
  });

  final String communityId;
  final GroupChatMessage? latestMessage;
  final int lastReadId;
  final int unreadCount;
  final bool muted;
}
