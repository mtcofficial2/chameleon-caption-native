import 'dart:io';
import 'dart:ui' as ui;

import 'package:path_provider/path_provider.dart';

import 'post_importer.dart';
import 'x_quote.dart';

/// v2.1.6 "X posts work like blog posts": shared helpers for turning a tweet with photo(s) into a Blog-style photo card.

/// How a tweet with photos becomes a project / quote image.
enum XCardMode {
  /// Blog style (default when the post has photos): the tweet photo is the main project photo, the tweet text is the headline and
  /// the author is the Source credit. Gets color grading, templates and the 8s Zoom In & Out video export.
  photoCard,

  /// The floating tweet card (inline 1-4 photo grid) rendered as a PNG quote image.
  tweetBox,
}

/// The "Source: X (@handle)" credit document for a tweet.
Map<String, Object> xCreditJson(XPost p, {String prefix = 'Source', bool show = true, String? url}) {
  final md = postMetadataFromX(p, url ?? 'https://x.com/${p.handle}/status/${p.id}');
  return creditJson(text: md.creditLine(prefix: prefix), url: md.sourceUrl, show: show, prefix: prefix);
}

/// Renders just the tweet header + author + text + traffic bar (no photo grid, so the photo is never duplicated) to [outPath].
Future<({String path, int width, int height})> renderTweetBarPng(XPost post, {required String outPath, bool dark = true, TweetStyle style = const TweetStyle(), ui.Image? avatar, ui.Image? quotedAvatar, ui.Image? quotedMedia}) async {
  // showMedia off hides the tweet's own photos (they are the main photo / clip); a quoted post keeps its avatar but not its photo.
  final r = await XQuoteCardPainter(post, dark: dark, avatar: avatar, style: style.copyWith(showMedia: false), media: const [], quotedAvatar: quotedAvatar, quotedMedia: quotedMedia).toPng();
  await File(outPath).writeAsBytes(r.png, flush: true);
  return (path: outPath, width: r.width, height: r.height);
}

/// Copies an attached phone photo (or a downloaded one) into [outPath] so the project keeps it across restarts. Null when unreadable.
Future<String?> persistLocalPhoto(String src, String outPath) async {
  try {
    final path = src.startsWith('file://') ? Uri.parse(src).toFilePath() : src;
    final f = File(path);
    if (!await f.exists()) return null;
    await f.copy(outPath);
    return outPath;
  } on Object {
    return null;
  }
}

/// v2.2.0: where a downloaded tweet video / GIF is kept (app documents/x_videos, survives the cache being cleared).
Future<String> tweetVideoOutPath() async {
  final dir = Directory('${(await getApplicationDocumentsDirectory()).path}/x_videos')..createSync(recursive: true);
  return '${dir.path}/xvid_${DateTime.now().millisecondsSinceEpoch}.mp4';
}
