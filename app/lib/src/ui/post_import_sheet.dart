import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../app_state.dart';
import '../media.dart';
import '../post_importer.dart';
import '../x_blog.dart';
import '../x_edit_prefs.dart';
import '../x_quote.dart';
import 'theme.dart';
import 'x_link_sheet.dart';

/// What the Import from Link / Blog sheet hands back.
class PostImportResult {
  const PostImportResult({required this.title, required this.creditText, this.creditUrl = '', this.showCredit = true, this.prefix = 'Source', this.imagePath, this.quote, this.clearHeadline = false, this.xPost, this.tweet, this.video});
  final String title, creditText, creditUrl, prefix;
  final bool showCredit;
  final String? imagePath;

  /// Set when an X / Twitter post had a video or GIF: the probed clip (path, poster, duration, width, height).
  /// Opens a video project whose headline is the post text, not a tweet card.
  final Map<String, dynamic>? video;

  /// X / Twitter posts only: the rendered tweet header + traffic bar PNG ("Keep Tweet header & traffic bar"); null for blogs / when off.
  final ({String path, int width, int height})? quote;

  /// True when [quote] carries the tweet text, so the headline is cleared instead of repeating it.
  final bool clearHeadline;

  /// The fetched X post when the link was a tweet (so the stats are right there without re-fetching).
  final XPost? xPost;

  /// v2.1.10: the editable tweet (X links only), saved with the project so **Edit Tweet** works without re-pasting the link.
  final XTweetSnapshot? tweet;
  Map<String, Object> get creditJsonValue => creditJson(text: creditText, url: creditUrl, show: showCredit, prefix: prefix);
}

Future<String> postImageOutPath() async {
  final dir = Directory('${(await getApplicationDocumentsDirectory()).path}/assets')..createSync(recursive: true);
  return '${dir.path}/post_${DateTime.now().millisecondsSinceEpoch}.img';
}

/// Opens the Import from Link / Blog sheet. [initial] pre-fills (and auto-fetches) a shared link or text.
Future<PostImportResult?> showPostImportSheet(BuildContext context, {String initial = '', bool applyToCurrent = false, Future<PostMetadata> Function(String raw)? importer, Future<String?> Function(String url)? imageDownloader, Future<String> Function()? assetPath, Future<String?> Function(String url, String outPath)? downloadVideo, Future<Map<String, dynamic>?> Function(String path)? probeVideo, Future<String> Function()? videoOutPath}) {
  return Navigator.of(context).push<PostImportResult>(MaterialPageRoute(
    fullscreenDialog: true,
    builder: (_) => PostImportSheet(initial: initial, applyToCurrent: applyToCurrent, importer: importer, imageDownloader: imageDownloader, assetPath: assetPath, downloadVideo: downloadVideo, probeVideo: probeVideo, videoOutPath: videoOutPath),
  ));
}

/// Applies a finished import: an X video / GIF becomes a video project with the post text as the headline;
/// a photo or blog becomes a photo card.
void commitPostImport(AppState state, PostImportResult r, {bool applyToCurrent = false}) {
  final video = r.video;
  if (video != null) {
    state.startFromTweetVideo(XLinkResult(
      mode: XCardMode.photoCard,
      video: video,
      title: r.title,
      credit: r.creditJsonValue,
      clearHeadline: false,
      post: r.xPost,
      tweet: r.tweet,
    ));
    return;
  }
  if (applyToCurrent && state.session != null) {
    state.applyPostImport(state.session!, title: r.title, credit: r.creditJsonValue, imagePath: r.imagePath, quote: r.quote, clearHeadline: r.clearHeadline, tweet: r.tweet);
  } else {
    state.startFromPostImport(title: r.title, credit: r.creditJsonValue, imagePath: r.imagePath, quote: r.quote, clearHeadline: r.clearHeadline, tweet: r.tweet);
  }
}

class PostImportSheet extends StatefulWidget {
  const PostImportSheet({super.key, this.initial = '', this.applyToCurrent = false, this.importer, this.imageDownloader, this.assetPath, this.downloadVideo, this.probeVideo, this.videoOutPath});
  final String initial;
  final bool applyToCurrent;
  final Future<PostMetadata> Function(String raw)? importer;
  final Future<String?> Function(String url)? imageDownloader;
  final Future<String?> Function(String url, String outPath)? downloadVideo;
  final Future<Map<String, dynamic>?> Function(String path)? probeVideo;
  final Future<String> Function()? videoOutPath;

  /// Test seam: where the rendered tweet header + traffic bar PNG goes (default: the app's assets folder).
  final Future<String> Function()? assetPath;
  @override
  State<PostImportSheet> createState() => _PostImportSheetState();
}

class _PostImportSheetState extends State<PostImportSheet> {
  final _url = TextEditingController();
  final _title = TextEditingController();
  final _credit = TextEditingController();
  PostMetadata? _md;
  final String _prefix = 'Source';
  final bool _show = true;
  bool _useImage = true, _busy = false, _keepBar = false;
  bool _keepBarTouched = false;
  String? _imagePath;
  String? _formError;

  /// X posts: every tweet photo url -> its downloaded file (null while not downloaded / failed), and which one is the main photo.
  final Map<String, String?> _downloaded = {};
  int _selected = 0;

  @override
  void initState() {
    super.initState();
    // v2.1.8: remember the X "Keep Tweet header & traffic bar" choice.
    _keepBar = XEditPrefsStore.cached?.keepBar ?? false;
    XEditPrefsStore.load().then((p) {
      if (mounted && !_keepBarTouched) setState(() => _keepBar = p.keepBar);
    });
    if (widget.initial.trim().isNotEmpty) {
      _url.text = widget.initial.trim();
      WidgetsBinding.instance.addPostFrameCallback((_) => _fetch());
    }
  }

  @override
  void dispose() {
    _url.dispose();
    _title.dispose();
    _credit.dispose();
    super.dispose();
  }

  Future<String?> _download(String url) async {
    try {
      return await (widget.imageDownloader ?? (u) async => downloadImage(u, await postImageOutPath()))(url);
    } on Object {
      return null; // never fail the title + credit import because of the image
    }
  }

  Future<void> _fetch() async {
    if (_url.text.trim().isEmpty || _busy) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _formError = null;
      _imagePath = null;
      _downloaded.clear();
      _selected = 0;
    });
    final md = await (widget.importer ?? fetchPostMetadata)(_url.text);
    String? img;
    if (md.imageUrl != null) {
      img = await _download(md.imageUrl!);
      _downloaded[md.imageUrl!] = img;
    }
    if (!mounted) return;
    String? formError;
    final post = md.xPost;
    if (post != null && !post.hasVideo && md.imageUrls.isEmpty) {
      formError = 'This post has no video or photo.';
    }
    setState(() {
      _busy = false;
      _md = md;
      _formError = formError;
      _imagePath = img;
      _title.text = md.title;
      _credit.text = md.sourceDomain.isEmpty && md.siteName.isEmpty ? '' : md.creditLine(prefix: _prefix);
    });
  }

  /// A tweet with 2-4 photos: picks which one becomes the main card photo (downloads it on first tap).
  Future<void> _selectPhoto(int i) async {
    final urls = _md?.imageUrls ?? const <String>[];
    if (i < 0 || i >= urls.length) return;
    final url = urls[i];
    setState(() {
      _selected = i;
      _imagePath = _downloaded[url];
    });
    if (!_downloaded.containsKey(url)) {
      setState(() => _busy = true);
      final p = await _download(url);
      _downloaded[url] = p;
      if (!mounted) return;
      setState(() {
        _busy = false;
        if (_selected == i) _imagePath = p;
      });
    }
  }

  Future<void> _done() async {
    final md = _md;
    final post = md?.xPost;
    if (post != null && post.hasVideo) {
      setState(() {
        _busy = true;
        _formError = null;
      });
      var popped = false;
      try {
        final url = post.videoUrl!;
        final out = await (widget.videoOutPath ?? tweetVideoOutPath)();
        final path = await (widget.downloadVideo ?? downloadXVideo)(url, out);
        if (path == null) {
          if (mounted) setState(() => _formError = post.isGif ? 'Could not download this GIF. Check your connection and try again.' : 'Could not download the video from this post. Check your connection and try again.');
          return;
        }
        final info = await (widget.probeVideo ?? MediaService.probeVideo)(path);
        if (info == null || info['poster'] is! String) {
          if (mounted) setState(() => _formError = 'That video could not be opened on this phone.');
          return;
        }
        if (!mounted) return;
        final title = stripTrailingTcoLinks(_title.text.trim().isEmpty ? post.text : _title.text);
        popped = true;
        Navigator.pop(
          context,
          PostImportResult(
            title: title,
            creditText: _credit.text.trim(),
            creditUrl: md?.sourceUrl ?? '',
            showCredit: false,
            prefix: _prefix,
            xPost: post,
            video: {...info, 'path': path},
            tweet: XTweetSnapshot.fromPost(post, url: md?.sourceUrl ?? '', mode: XCardMode.photoCard, headlineIsTweet: true, localVideoPath: path),
          ),
        );
      } on Object catch (e) {
        if (mounted) setState(() => _formError = 'Could not use the tweet video: $e');
      } finally {
        if (mounted && !popped) setState(() => _busy = false);
      }
      return;
    }
    if (post != null) {
      final photos = md?.imageUrls ?? const <String>[];
      if (photos.isEmpty) {
        setState(() => _formError = 'This post has no video or photo.');
        return;
      }
      if (_useImage && _imagePath == null) {
        setState(() => _formError = 'Could not save this post\'s photo. Check your connection and try again.');
        return;
      }
    }
    ({String path, int width, int height})? quote;
    if (post != null && _keepBar) {
      setState(() => _busy = true);
      try {
        final base = await (widget.assetPath ?? postImageOutPath)();
        final avatar = await fetchAvatar(post.avatarUrl);
        quote = await renderTweetBarPng(post, outPath: '$base.png', avatar: avatar);
        avatar?.dispose();
      } on Object {
        quote = null; // keep the photo + headline + credit import even if the bar could not be drawn
      }
    }
    if (!mounted) return;
    // the other downloaded tweet photos are not needed: keep only the selected one on disk
    for (final e in _downloaded.entries) {
      final p = e.value;
      if (p != null && p != _imagePath) {
        try {
          File(p).deleteSync();
        } on Object {
          // already gone
        }
      }
    }
    Navigator.pop(
      context,
      PostImportResult(
        title: quote != null ? '' : _title.text.trim(),
        creditText: _credit.text.trim(),
        creditUrl: md?.sourceUrl ?? '',
        showCredit: _show,
        prefix: _prefix,
        imagePath: _useImage ? _imagePath : null,
        quote: quote,
        clearHeadline: quote != null,
        xPost: post,
        tweet: post == null ? null : _tweetSnapshot(post, md, quote != null),
      ),
    );
  }

  XTweetSnapshot _tweetSnapshot(XPost post, PostMetadata? md, bool hasBar) {
    final urls = md?.imageUrls ?? const <String>[];
    final media = post.mediaSources;
    final sel = _selected.clamp(0, media.isEmpty ? 0 : media.length - 1);
    final main = _useImage && _imagePath != null && sel < urls.length ? urls[sel] : null;
    return XTweetSnapshot.fromPost(
      post,
      url: md?.sourceUrl ?? '',
      media: media,
      mainIdx: sel,
      mainSource: main,
      imagePath: _useImage ? _imagePath : null,
      mode: XCardMode.photoCard,
      keepBar: hasBar,
      headlineIsTweet: !hasBar && _title.text.trim().isNotEmpty,
    );
  }

  @override
  Widget build(BuildContext context) {
    final md = _md;
    return Scaffold(
      backgroundColor: Pro.bg,
      appBar: AppBar(backgroundColor: Pro.bg, title: const Text('Import from Link / Blog', style: Pro.heading)),
      body: ListView(padding: const EdgeInsets.all(20), children: [
        TextField(
          key: const ValueKey('post-url'),
          controller: _url,
          keyboardType: TextInputType.url,
          decoration: InputDecoration(
            labelText: 'Blog, news or social post link',
            hintText: 'https://...',
            suffixIcon: IconButton(
              key: const ValueKey('post-paste'),
              tooltip: 'Paste',
              icon: const Icon(Icons.content_paste_rounded),
              onPressed: () async {
                final d = await Clipboard.getData(Clipboard.kTextPlain);
                if (d?.text != null) {
                  setState(() => _url.text = d!.text!.trim());
                  await _fetch();
                }
              },
            ),
          ),
          onSubmitted: (_) => _fetch(),
        ),
        const SizedBox(height: 12),
        FilledButton.icon(
          key: const ValueKey('post-fetch'),
          onPressed: _busy ? null : _fetch,
          icon: _busy ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.travel_explore_rounded, size: 18),
          label: Text(_busy ? 'Fetching…' : 'Fetch'),
        ),
        if (md?.error != null) Padding(padding: const EdgeInsets.only(top: 10), child: Text(md!.error!, key: const ValueKey('post-error'), style: Pro.caption.copyWith(color: const Color(0xFFFFB020)))),
        if (_formError != null) Padding(padding: const EdgeInsets.only(top: 10), child: Text(_formError!, key: const ValueKey('post-form-error'), style: Pro.caption.copyWith(color: const Color(0xFFFFB020)))),
        if (md != null) ...[
          const SizedBox(height: 20),
          if (md.xPost?.hasVideo == true)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Text(
                md.xPost!.isGif
                    ? 'This post has a GIF. Opening it downloads the MP4 and starts a video project. The post text becomes the headline.'
                    : 'This post has a video. Opening it downloads the best-quality MP4 and starts a video project. The post text becomes the headline.',
                key: const ValueKey('post-video-note'),
                style: Pro.caption,
              ),
            ),
          TextField(key: const ValueKey('post-title'), controller: _title, minLines: 1, maxLines: 4, textCapitalization: TextCapitalization.sentences, decoration: const InputDecoration(labelText: 'Headline')),
          const SizedBox(height: 8),
          if (md.sourceDomain.isNotEmpty) Text('From ${md.sourceDomain}${md.author.isNotEmpty ? ' · by ${md.author}' : ''}', style: Pro.caption),
          if (_imagePath != null) ...[
            const SizedBox(height: 14),
            ClipRRect(borderRadius: Pro.r12, child: Image.file(File(_imagePath!), key: const ValueKey('post-image'), height: 180, fit: BoxFit.cover, errorBuilder: (_, __, ___) => const SizedBox.shrink())),
            if (md.imageUrls.length > 1)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: SizedBox(
                  key: const ValueKey('post-photo-picker'),
                  height: 64,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    itemCount: md.imageUrls.length,
                    separatorBuilder: (_, __) => const SizedBox(width: 8),
                    itemBuilder: (c, i) => GestureDetector(
                      key: ValueKey('post-photo-thumb-$i'),
                      onTap: _busy ? null : () => _selectPhoto(i),
                      child: Container(
                        width: 64,
                        decoration: BoxDecoration(borderRadius: BorderRadius.circular(8), border: Border.all(color: i == _selected ? const Color(0xFF1D9BF0) : Colors.transparent, width: 3)),
                        clipBehavior: Clip.antiAlias,
                        child: Image.network(md.imageUrls[i], fit: BoxFit.cover, errorBuilder: (_, __, ___) => Container(color: const Color(0xFF2A2F36), alignment: Alignment.center, child: Text('${i + 1}'))),
                      ),
                    ),
                  ),
                ),
              ),
            SwitchListTile(key: const ValueKey('post-use-image'), contentPadding: EdgeInsets.zero, title: const Text('Use featured image as the photo', style: Pro.body), subtitle: const Text('Off: pick your own photo or video', style: Pro.caption), value: _useImage, onChanged: (v) => setState(() => _useImage = v)),
          ] else
            const Padding(padding: EdgeInsets.only(top: 8), child: Text('No featured image found. You can pick your own photo next.', style: Pro.caption)),
          if (md.isXPost)
            SwitchListTile(
              key: const ValueKey('post-keep-tweet-bar'),
              contentPadding: EdgeInsets.zero,
              title: const Text('Keep Tweet header & traffic bar', style: Pro.body),
              subtitle: const Text('Off: the tweet text is the headline. On: the tweet header and traffic bar also sit over the photo.', style: Pro.caption),
              value: _keepBar,
              onChanged: (v) => setState(() {
                _keepBar = v;
                _keepBarTouched = true;
                if (XEditPrefsStore.cached != null) {
                  XEditPrefsStore.save(XEditPrefsStore.cached!.copyWith(keepBar: v));
                } else {
                  XEditPrefsStore.load().then((p) => XEditPrefsStore.save(p.copyWith(keepBar: v)));
                }
              }),
            ),
          const SizedBox(height: 18),
          FilledButton.icon(
            key: const ValueKey('post-create'),
            onPressed: _busy ? null : _done,
            icon: Icon(widget.applyToCurrent ? Icons.check_rounded : Icons.add_photo_alternate_outlined, size: 18),
            label: Text(md.xPost?.hasVideo == true
                ? (md.xPost!.isGif ? 'Open GIF as Video' : 'Open Video Project')
                : widget.applyToCurrent
                    ? 'Apply to Current Project'
                    : 'Create Photo Card'),
          ),
        ],
      ]),
    );
  }
}
