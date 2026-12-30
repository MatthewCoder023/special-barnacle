import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_colors.dart';
import '../../core/widgets/basics.dart';
import '../../data/group_chat.dart';
import '../../data/remote/remote_store.dart';
import '../../state/app_state.dart';

Future<Uint8List?> pickChatPhoto() async {
  final file = await ImagePicker().pickImage(
    source: ImageSource.gallery,
    requestFullMetadata: false,
    maxWidth: 1280,
    maxHeight: 1280,
    imageQuality: 88,
  );
  if (file == null) return null;
  if (await file.length() > 12 * 1024 * 1024) {
    throw RemoteException('Choose a smaller photo.');
  }
  return prepareChatPhoto(await file.readAsBytes());
}

/// Re-encode the first frame from pixels. No original name or EXIF location
/// goes to Storage. 700 square RGBA pixels fit within the 2 MiB limit even
/// for a detailed image that compresses poorly.
Future<Uint8List> prepareChatPhoto(Uint8List input) async {
  final codec = await ui.instantiateImageCodecWithSize(
    await ui.ImmutableBuffer.fromUint8List(input),
    getTargetSize: (w, h) {
      if (w > 12000 || h > 12000 || w * h > 48000000) {
        throw RemoteException('Choose a smaller photo.');
      }
      final ratio = (700 / (w > h ? w : h)).clamp(0.0, 1.0);
      return ui.TargetImageSize(
        width: (w * ratio).ceil(),
        height: (h * ratio).ceil(),
      );
    },
  );
  try {
    final frame = await codec.getNextFrame();
    try {
      final data = await frame.image.toByteData(format: ui.ImageByteFormat.png);
      if (data == null) throw RemoteException('Could not read this photo.');
      final png = Uint8List.sublistView(data);
      if (!validChatImage(png)) {
        throw RemoteException('Choose a smaller photo.');
      }
      return png;
    } finally {
      frame.image.dispose();
    }
  } finally {
    codec.dispose();
  }
}

/// Kept inside the message so redaction and access loss also close a zoomed
/// preview. The list builds only visible rows. Rebuilds reuse their download.
class ChatPhoto extends StatefulWidget {
  const ChatPhoto({super.key, required this.message});
  final GroupChatMessage message;

  @override
  State<ChatPhoto> createState() => _ChatPhotoState();
}

class _ChatPhotoState extends State<ChatPhoto> {
  late Future<Uint8List> _photo = _load();
  bool _large = false;

  Future<Uint8List> _load() async {
    final app = context.read<AppState>();
    final group = app.communityById(widget.message.communityId);
    if (group == null) throw RemoteException('Chat unavailable.');
    return app.groupChats.photo(group, widget.message);
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 6),
    child: ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: ColoredBox(
        color: AppColors.cyanMist,
        child: FutureBuilder<Uint8List>(
          future: _photo,
          builder: (context, snapshot) {
            Widget retry() => TextButton(
              onPressed: () {
                final next = _load();
                setState(() {
                  _photo = next;
                });
              },
              child: const Text('Retry photo'),
            );
            if (snapshot.hasError) return retry();
            final bytes = snapshot.data;
            if (bytes == null) {
              return const SizedBox(
                height: 152,
                child: Center(
                  child: AppLoadingIndicator(label: 'Loading photo…'),
                ),
              );
            }
            return AppAnimatedSize(
              child: Pressable(
                label: _large ? 'Collapse photo' : 'Expand photo',
                onTap: () => setState(() => _large = !_large),
                child: Image.memory(
                  bytes,
                  width: double.infinity,
                  height: _large ? null : 152,
                  fit: _large ? BoxFit.contain : BoxFit.cover,
                  errorBuilder: (_, _, _) => retry(),
                ),
              ),
            );
          },
        ),
      ),
    ),
  );
}
