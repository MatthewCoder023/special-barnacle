import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_motion.dart';
import '../../core/utils/format.dart';
import '../../core/widgets/basics.dart';
import '../../core/widgets/overlays.dart';
import '../../data/models.dart';

/// Article image, or a tinted placeholder while it loads, when the feed has
/// no image, or when the image cannot be shown.
class NewsImage extends StatelessWidget {
  const NewsImage({super.key, required this.article, this.radius = 16});

  final NewsArticle article;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final placeholder = DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            AppColors.cyan.withValues(alpha: 0.75),
            AppColors.teal.withValues(alpha: 0.35),
          ],
        ),
      ),
      child: const Center(
        child: AppIcon('charging', size: 26, color: AppColors.white),
      ),
    );
    final url = article.imageUrl;
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: url == null
          ? placeholder
          : Image.network(
              url,
              fit: BoxFit.cover,
              // Fades in over the placeholder instead of popping in.
              frameBuilder: (_, child, frame, wasSync) => Stack(
                fit: StackFit.expand,
                children: [
                  placeholder,
                  AnimatedOpacity(
                    opacity: frame == null && !wasSync ? 0 : 1,
                    duration: AppMotion.of(context, AppMotion.slow),
                    curve: AppMotion.enter,
                    child: child,
                  ),
                ],
              ),
              errorBuilder: (_, _, _) => placeholder,
            ),
    );
  }
}

/// Small round mark with the source's initial.
class SourceMark extends StatelessWidget {
  const SourceMark(this.source, {super.key, this.size = 22});

  final String source;
  final double size;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: const BoxDecoration(
        color: AppColors.tealSoft,
        shape: BoxShape.circle,
      ),
      child: Text(
        source.isEmpty ? '?' : source[0].toUpperCase(),
        style: TextStyle(
          fontSize: size * 0.5,
          fontWeight: FontWeight.w700,
          color: AppColors.tealDeep,
        ),
      ),
    );
  }
}

/// A single swipeable story. Leave the full text and date in the reader.
class NewsPage extends StatelessWidget {
  const NewsPage({super.key, required this.article, required this.topInset});

  final NewsArticle article;
  final double topInset;

  @override
  Widget build(BuildContext context) {
    final a = article;
    return Semantics(
      button: true,
      label: 'EV news, ${a.source}, ${a.title}, ${timeAgo(a.publishedAt)}',
      hint: 'Open article',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => pushScreen(context, ArticleScreen(article: a)),
        child: ExcludeSemantics(
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (a.imageUrl != null)
                AppHero(
                  tag: 'news-${a.id}',
                  child: NewsImage(article: a, radius: 0),
                ),
              Padding(
                padding: EdgeInsets.only(top: topInset),
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    return _caption(context, constraints.maxHeight);
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _caption(BuildContext context, double available) {
    final a = article;
    final photo = a.imageUrl != null;
    final safe = MediaQuery.paddingOf(context);
    final foreground = photo ? AppColors.white : AppColors.ink;
    final secondary = photo ? AppColors.white : AppColors.inkSoft;
    final scaler = MediaQuery.textScalerOf(context);
    final bottom = safe.bottom + 20;
    final height = available - bottom;
    final compact = height < 270 || scaler.scale(16) > 24;
    final fontSize = compact ? 21.0 : (photo ? 27.0 : 31.0);
    final line = scaler.scale(fontSize) * 1.2;
    final metaHeight = scaler.scale(14) * 1.5 + 12;
    final showMeta = height >= metaHeight + line;
    final summary = a.summary.trim();
    final showSummary = !compact && summary.isNotEmpty && summary != a.title;

    final copy = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (showMeta) ...[
          Row(
            children: [
              Expanded(
                child: Text(
                  a.isSample ? 'Sample' : a.source,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: photo ? AppColors.teal : AppColors.tealDeep,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  timeAgo(a.publishedAt),
                  textAlign: TextAlign.end,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 13, color: secondary),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
        ],
        Flexible(
          child: Text(
            a.title,
            maxLines: 5,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: fontSize,
              height: 1.2,
              fontWeight: FontWeight.w700,
              color: foreground,
            ),
          ),
        ),
        if (showSummary) ...[
          const SizedBox(height: 12),
          Text(
            summary,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 15, height: 1.45, color: secondary),
          ),
        ],
      ],
    );
    return Align(
      alignment: photo ? Alignment.bottomCenter : Alignment.center,
      child: Container(
        width: double.infinity,
        padding: EdgeInsets.fromLTRB(
          safe.left + 22,
          photo ? math.min(64, math.max(0, height * 0.12)) : 0,
          safe.right + 22,
          bottom,
        ),
        decoration: photo
            ? BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  stops: const [0, 0.18, 0.76],
                  colors: [
                    AppColors.ink.withValues(alpha: 0),
                    AppColors.ink.withValues(alpha: 0.77),
                    AppColors.ink.withValues(alpha: 0.97),
                  ],
                ),
              )
            : null,
        child: Align(
          heightFactor: 1,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 670),
            child: copy,
          ),
        ),
      ),
    );
  }
}

/// Share the publisher actions between the feed and the reading view.
class ArticleLinkButton extends StatelessWidget {
  const ArticleLinkButton({super.key, required this.url, this.open = false});

  final String url;
  final bool open;

  static Future<void> launch(BuildContext context, String url) async {
    final ok = await launchUrl(
      Uri.parse(url),
      mode: LaunchMode.inAppBrowserView,
    );
    if (!ok && context.mounted) {
      showToast(context, 'Could not open the article.', success: false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final label = open ? 'Read full article' : 'Copy link';
    return IconButton(
      tooltip: label,
      icon: open
          ? const Icon(Icons.open_in_new_rounded, size: 21)
          : const AppIcon('copy', size: 20),
      onPressed: open
          ? () => launch(context, url)
          : () async {
              await Clipboard.setData(ClipboardData(text: url));
              if (context.mounted) showToast(context, 'Link copied.');
            },
    );
  }
}

/// Reading view for one story.
///
/// It shows the publisher's headline, image and summary, then opens the full
/// article on the publisher's own site in an in-app browser. EVYAHE does not
/// copy article bodies.
class ArticleScreen extends StatelessWidget {
  const ArticleScreen({super.key, required this.article});

  final NewsArticle article;

  @override
  Widget build(BuildContext context) {
    final a = article;
    final url = a.url;
    final serif = GoogleFonts.sourceSerif4(color: AppColors.ink);
    return DetailScaffold(
      title: 'EV news',
      actions: [if (url != null) ArticleLinkButton(url: url)],
      bottom: url == null
          ? null
          : AppButton(
              label: 'Read full article',
              icon: 'arrow',
              expand: true,
              onTap: () => ArticleLinkButton.launch(context, url),
            ),
      children: [
        Row(
          children: [
            SourceMark(a.source, size: 30),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    a.source,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  Text(
                    fmtDateTime(a.publishedAt),
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
              ),
            ),
            Tag(
              a.philippines ? 'Philippines' : 'World',
              tone: a.philippines ? Tone.cyan : Tone.neutral,
            ),
          ],
        ),
        const SizedBox(height: 18),
        Text(
          a.title,
          style: serif.copyWith(
            fontSize: 28,
            height: 1.2,
            fontWeight: FontWeight.w700,
          ),
        ),
        if (a.imageUrl != null) ...[
          const SizedBox(height: 18),
          AspectRatio(
            aspectRatio: 16 / 9,
            child: AppHero(
              tag: 'news-${a.id}',
              child: NewsImage(article: a),
            ),
          ),
        ],
        const SizedBox(height: 20),
        if (a.summary.isNotEmpty)
          Text(a.summary, style: serif.copyWith(fontSize: 18, height: 1.6)),
        const SizedBox(height: 20),
        if (a.isSample)
          const NoticeBox('Sample article', tone: Tone.warning)
        else if (url != null)
          Text(
            'Full story opens on ${a.source}.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
      ],
    );
  }
}
