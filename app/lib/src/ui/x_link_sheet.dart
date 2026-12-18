import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../media.dart';
import '../post_importer.dart';
import '../x_blog.dart';
import '../x_edit_prefs.dart';
import '../x_highlight.dart';
import '../x_project_store.dart';
import '../x_quote.dart';
import 'post_import_sheet.dart' show postImageOutPath;
import 'theme.dart';

export '../x_quote.dart' show parseXMetricInput;
export '../x_blog.dart' show XCardMode;
export '../x_project_store.dart' show XTweetSnapshot;

/// What the X / Tweet screen hands back.
/// - [XCardMode.photoCard] (Blog style, default when the post has photos): [imagePath] is the downloaded main photo saved in the app's
///   assets folder, [title] the tweet text (empty when [quote] carries it), [credit] the "Source: X (@handle)" credit; [quote] is the optional
///   tweet header + traffic bar PNG ("Keep Tweet header & traffic bar").
/// - [XCardMode.tweetBox]: [quote] is the floating tweet card PNG (with its inline 1-4 photo grid).
class XLinkResult {
  const XLinkResult({required this.mode, this.quote, this.imagePath, this.title = '', this.credit = const {}, this.clearHeadline = false, this.post, this.tweet, this.video});

  /// v2.2.0 **Use Tweet Video**: the downloaded tweet video / GIF ({path, duration, width, height, poster}); the app opens a video project.
  final Map<String, dynamic>? video;
  final XCardMode mode;
  final ({String path, int width, int height})? quote;
  final String? imagePath;
  final String title;
  final Map<String, Object> credit;
  final bool clearHeadline;
  final XPost? post;

  /// v2.1.10: the full editable tweet state, saved with the project so **Edit Tweet** can reopen it without re-pasting the link.
  /// [XTweetSnapshot.imagePath] is the project's main photo (new or reused); [XTweetSnapshot.quoteAssetId] is filled in by the app once attached.
  final XTweetSnapshot? tweet;
}

/// "Paste X link": fetch a public post, edit author / text, pick Dark or Light, and render a crisp 1200 px native quote card PNG,
/// or (Blog style, when the post has photos) use the tweet photo as the main project photo. Pops with an [XLinkResult], or null.
/// [allowPhotoCard] is false inside video / caption-card projects, which have no main photo to replace.
Future<XLinkResult?> showXLinkSheet(BuildContext context, {required Future<String> Function() outPath, bool allowPhotoCard = true, String initialUrl = '', bool allowVideo = true}) {
  return Navigator.of(context).push<XLinkResult>(
    MaterialPageRoute(fullscreenDialog: true, builder: (_) => XLinkScreen(outPath: outPath, allowPhotoCard: allowPhotoCard, initialUrl: initialUrl, allowVideo: allowVideo)),
  );
}

class XLinkScreen extends StatefulWidget {
  const XLinkScreen({super.key, required this.outPath, this.pickPhoto, this.fetchPost, this.allowPhotoCard = true, this.initialUrl = '', this.downloadPhoto, this.photoOutPath, this.initial, this.focusText = false, this.loadAvatar, this.allowVideo = true, this.downloadVideo, this.probeVideo, this.videoOutPath, this.loadQuotedMedia});

  /// v2.2.0: offer **Use Tweet Video** for posts with a video / GIF (opens a new video project). Off inside an open project.
  final bool allowVideo;

  /// Test seams (v2.2.0): download an MP4 to a path, probe it ({path, duration, width, height, poster}), where it is saved, and the
  /// quoted post's photo loader.
  final Future<String?> Function(String url, String outPath)? downloadVideo;
  final Future<Map<String, dynamic>?> Function(String path)? probeVideo;
  final Future<String> Function()? videoOutPath;
  final Future<ui.Image?> Function(String url)? loadQuotedMedia;
  final Future<String> Function() outPath;

  /// Blog style ("Photo Card") needs a project whose main photo can be replaced; false = Tweet Box Overlay only.
  final bool allowPhotoCard;
  final String initialUrl;

  /// v2.1.10 **Edit Tweet**: the project's saved tweet. Opens pre-filled (no link needed) and "Save changes" updates the project in place.
  final XTweetSnapshot? initial;

  /// Edit Tweet: put the cursor in the tweet text straight away (the editor's quick Highlight pill).
  final bool focusText;

  /// Test seam: loads the author's avatar (default: [fetchAvatar]).
  final Future<ui.Image?> Function(String? url)? loadAvatar;

  /// Test seams: download a tweet photo url to a file (default: [downloadImage]) and where the main photo is saved (default: app assets folder).
  final Future<String?> Function(String url, String outPath)? downloadPhoto;
  final Future<String> Function()? photoOutPath;

  /// Picks a photo from the phone and returns its local file path (null = cancelled). Defaults to the app's image picker.
  final Future<String?> Function()? pickPhoto;

  /// Test seam: replaces the network fetch.
  final Future<XPost> Function(String url)? fetchPost;
  @override
  State<XLinkScreen> createState() => _XLinkScreenState();
}

class _XLinkScreenState extends State<XLinkScreen> {
  final _url = TextEditingController();
  final _name = TextEditingController();
  final _handle = TextEditingController();
  final _text = TextEditingController();
  final _counts = {for (final k in XCountField.values) k: TextEditingController()};
  XPost? _post;
  ui.Image? _avatar;
  /// Tweet photo sources (https URLs from X first, then photos attached from the phone) and their decoded images.
  List<String> _media = [];
  List<ui.Image> _mediaImages = [];
  Future<void> _mediaLoad = Future.value();
  int _mediaNonce = 0;
  bool _mediaLoading = false;
  bool _dark = true, _busy = false, _keepBar = false;
  XCardMode? _modeChoice;
  final _textFocus = FocusNode();
  bool get _edit => widget.initial != null;

  /// v2.2.0 quote-tweet: the quoted post, its editable text, the Show quoted post toggle and its decoded avatar / photo.
  XQuotedPost? _quoted;
  final _quotedText = TextEditingController();
  bool _showQuoted = true;
  ui.Image? _qAvatar, _qMedia;
  int _qNonce = 0;

  void _setQuoted(XQuotedPost? q, {bool show = true}) {
    _quoted = q;
    _showQuoted = show;
    _quotedText.text = q?.text ?? '';
    final nonce = ++_qNonce;
    final oldA = _qAvatar, oldM = _qMedia;
    _qAvatar = null;
    _qMedia = null;
    oldA?.dispose();
    oldM?.dispose();
    if (q == null) return;
    () async {
      final a = await (widget.loadAvatar ?? fetchAvatar)(q.avatarUrl).catchError((Object _) => null);
      final mu = q.mediaUrl;
      final m = mu == null ? null : await (widget.loadQuotedMedia ?? (u) async => (await fetchTweetMediaImages([u])).firstOrNull)(mu).catchError((Object _) => null);
      if (!mounted || nonce != _qNonce) {
        a?.dispose();
        m?.dispose();
        return;
      }
      setState(() {
        _qAvatar = a;
        _qMedia = m;
      });
    }();
  }

  XQuotedPost? get _quotedEdited => _quoted?.copyWith(text: _quotedText.text);

  /// v2.1.8: saved X edit settings. [_touched] = the user changed something here before the saved prefs finished loading.
  XEditPrefs _prefs = XEditPrefsStore.cached ?? XEditPrefs.defaults;
  bool _touched = false;
  bool _prefsLoaded = XEditPrefsStore.cached != null;
  int _mainIdx = 0;
  TweetStyle _style = const TweetStyle();
  String? _error;

  /// Photo Card (Blog style) is the default whenever the post has photos and the project can take one; otherwise the floating Tweet Box.
  XCardMode get _mode {
    if (!widget.allowPhotoCard) return XCardMode.tweetBox;
    // Edit Tweet keeps the project's own mode (a tweet-as-headline project has no photos but still is a Photo Card).
    if (_edit) return _modeChoice ?? widget.initial!.mode;
    return _media.isEmpty ? XCardMode.tweetBox : (_modeChoice ?? XCardMode.photoCard);
  }

  /// Applies saved prefs to this screen (mode / keepBar only matter once a post is loaded).
  void _applyPrefs(XEditPrefs p) {
    _prefs = p;
    _style = p.style;
    _dark = p.dark;
    _modeChoice = p.preferredMode;
    _keepBar = p.keepBar;
  }

  Future<void> _loadPrefs() async {
    final p = await XEditPrefsStore.load();
    if (!mounted) return;
    if (_edit) {
      _prefs = p; // Edit Tweet shows the project's own look, never the remembered defaults
      _prefsLoaded = true;
      return;
    }
    if (_touched) return;
    setState(() {
      _applyPrefs(p);
      _prefsLoaded = true;
    });
  }

  /// The settings as they are on this screen right now. The preferred mode is only updated when the user could actually choose it
  /// (a tweet with photos in a project that allows a Photo Card), so a forced Tweet Box never overwrites the saved preference.
  XEditPrefs _current() {
    final canChoose = widget.allowPhotoCard && _media.isNotEmpty && _post != null;
    return _prefs.copyWith(style: _style, dark: _dark, preferredMode: canChoose && _modeChoice != null ? _modeChoice : null, keepBar: _keepBar);
  }

  /// Saves the current settings as the defaults for the next post (and after an app restart).
  void _savePrefs() {
    _touched = true;
    final p = _current();
    _prefs = p;
    XEditPrefsStore.save(p);
  }

  Future<void> _resetDefaults() async {
    _touched = true;
    setState(() => _applyPrefs(XEditPrefs.defaults));
    await XEditPrefsStore.reset();
    if (mounted) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(const SnackBar(content: Text('X edit settings reset to defaults'), duration: Duration(seconds: 2)));
    }
  }

  void _loadInitial(XTweetSnapshot t) {
    final p = t.toPost();
    _post = p;
    _media = List<String>.of(t.media);
    _mainIdx = t.mainIdx.clamp(0, _media.isEmpty ? 0 : _media.length - 1);
    _style = t.style;
    _dark = t.dark;
    _keepBar = t.keepBar;
    _url.text = t.url;
    _name.text = p.name;
    _handle.text = p.handle;
    _text.text = p.text;
    for (final f in XCountField.values) {
      final v = f.read(p);
      _counts[f]!.text = v == null ? '' : '$v';
    }
    _setQuoted(t.quoted, show: t.showQuoted);
    _touched = true;
    _reloadMedia();
    (widget.loadAvatar ?? fetchAvatar)(p.avatarUrl).then((a) {
      if (!mounted) {
        a?.dispose();
        return;
      }
      setState(() => _avatar = a);
    }).catchError((Object _) {});
    if (widget.focusText) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _textFocus.requestFocus();
      });
    }
  }

  @override
  void initState() {
    super.initState();
    if (widget.initial != null) _loadInitial(widget.initial!);
    if (widget.initialUrl.trim().isNotEmpty && widget.initial == null) {
      _url.text = widget.initialUrl.trim();
      WidgetsBinding.instance.addPostFrameCallback((_) => _fetch());
    }
    if (XEditPrefsStore.cached != null) {
      if (_edit) {
        _prefs = XEditPrefsStore.cached!;
      } else {
        _applyPrefs(XEditPrefsStore.cached!);
      }
    }
    _loadPrefs();
    if (!_edit) {
      Clipboard.getData(Clipboard.kTextPlain).then((d) {
        final t = d?.text ?? '';
        if (mounted && parseXStatusUrl(t) != null && _url.text.isEmpty) setState(() => _url.text = t.trim());
      }).catchError((Object _) {});
    }
  }

  Future<void> _fetch() async {
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final p = await (widget.fetchPost ?? fetchXPost)(_url.text);
      final av = await fetchAvatar(p.avatarUrl);
      if (!mounted) return;
      setState(() {
        _post = p;
        _avatar = av;
        _media = p.mediaSources;
        _mainIdx = 0;
        // v2.1.8: a new post starts from the saved settings, not from scratch.
        _modeChoice = _prefs.preferredMode;
        _keepBar = _prefs.keepBar;
        _reloadMedia();
        _name.text = p.name;
        _handle.text = p.handle;
        _text.text = p.text;
        for (final f in XCountField.values) {
          final v = f.read(p);
          _counts[f]!.text = v == null ? '' : '$v';
        }
        _setQuoted(p.quoted);
      });
    } on Object catch (e) {
      if (mounted) {
        final raw = '$e';
        setState(() => _error = raw.contains('video') || raw.contains('Video')
            ? 'That post has no downloadable video, or the download failed. Try another link, or use the photo card.'
            : 'Could not open that X link. Check the URL and your connection, then try again.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Decodes [_media] in the background; the preview repaints when it lands. A newer call supersedes an older one.
  void _reloadMedia() {
    final nonce = ++_mediaNonce;
    final sources = List<String>.of(_media);
    _mediaLoading = sources.isNotEmpty;
    _mediaLoad = () async {
      final imgs = await fetchTweetMediaImages(sources);
      if (!mounted || nonce != _mediaNonce) {
        for (final i in imgs) {
          i.dispose();
        }
        return;
      }
      final old = _mediaImages;
      setState(() {
        _mediaImages = imgs;
        _mediaLoading = false;
      });
      for (final i in old) {
        i.dispose();
      }
    }();
  }

  Future<void> _addPhoto() async {
    try {
      final path = await (widget.pickPhoto ?? () async => (await MediaService.pickImage())?['path'] as String?)();
      if (path == null || !mounted) return;
      setState(() {
        // Add; when four are already attached, the last one is replaced.
        final next = _media.length >= maxMedia ? _media.sublist(0, maxMedia - 1) : List<String>.of(_media);
        _media = [...next, path];
        _style = _style.copyWith(showMedia: true);
        _savePrefs();
        _reloadMedia();
      });
    } on Object catch (e) {
      if (mounted) setState(() => _error = 'Could not open photo: $e');
    }
  }

  void _removePhoto(int i) => setState(() {
        _media = [..._media]..removeAt(i);
        if (_mainIdx >= _media.length) _mainIdx = _media.isEmpty ? 0 : _media.length - 1;
        _reloadMedia();
      });

  void _clearPhotos() => setState(() {
        _media = [];
        _mainIdx = 0;
        _reloadMedia();
      });

  XPost? get _edited {
    final p = _post;
    if (p == null) return null;
    return XPost(id: p.id, name: _name.text.trim().isEmpty ? p.name : _name.text.trim(), handle: _handle.text.trim().replaceAll('@', ''), text: _text.text, avatarUrl: p.avatarUrl, verified: p.verified, createdAt: p.createdAt,
        views: _countOf(XCountField.views), retweets: _countOf(XCountField.reposts), likes: _countOf(XCountField.likes), replies: _countOf(XCountField.replies),
        bookmarks: _countOf(XCountField.bookmarks), quotes: _countOf(XCountField.quotes), shares: _countOf(XCountField.shares),
        mediaUrls: [for (final m in _media) if (_isUrl(m)) m], localMediaPaths: [for (final m in _media) if (!_isUrl(m)) m],
        videoUrl: p.videoUrl, videoThumbUrl: p.videoThumbUrl, isGif: p.isGif, videoDurationMs: p.videoDurationMs,
        quoted: _showQuoted ? _quotedEdited : null);
  }

  static bool _isUrl(String s) => RegExp(r'^https?://', caseSensitive: false).hasMatch(s);

  int? _countOf(XCountField f) => parseXMetricInput(_counts[f]!.text);

  @override
  void dispose() {
    _mediaNonce++;
    for (final i in _mediaImages) {
      i.dispose();
    }
    _qNonce++;
    _qAvatar?.dispose();
    _qMedia?.dispose();
    for (final c in [_url, _name, _handle, _text, _quotedText, ..._counts.values]) {
      c.dispose();
    }
    _textFocus.dispose();
    super.dispose();
  }

  /// Blog style: saves the chosen tweet photo into the app's assets folder (so it persists and exports as the 8s Zoom In & Out video),
  /// and optionally renders the tweet header + traffic bar (no photo grid, so the photo is never duplicated).
  Future<XLinkResult?> _buildPhotoCard(XPost p) async {
    final out = await (widget.photoOutPath ?? postImageOutPath)();
    final init = widget.initial;
    // A tweet-video project has a clip, not a main photo: never download / replace a photo for it.
    final src = _media.isEmpty || init?.localVideoPath != null ? null : _media[_mainIdx.clamp(0, _media.length - 1)];
    // Edit Tweet: the project already has this exact main photo, so keep it (never re-download or replace the user's photo edits).
    final reuse = src != null && init != null && init.mainSource == src && init.imagePath != null && File(init.imagePath!).existsSync();
    String? saved;
    if (src != null && !reuse) {
      saved = _isUrl(src) ? await (widget.downloadPhoto ?? (u, o) => downloadImage(u, o))(src, out) : await persistLocalPhoto(src, out);
      if (saved == null) {
        if (mounted) setState(() => _error = 'Could not save that photo. Check your connection and try again, pick another photo, or switch to Tweet Box Overlay.');
        return null;
      }
    }
    ({String path, int width, int height})? quote;
    if (_keepBar) {
      quote = await renderTweetBarPng(p, outPath: '$out.png', dark: _dark, style: _style, avatar: _avatar, quotedAvatar: _qAvatar, quotedMedia: _qMedia);
    }
    return XLinkResult(
      mode: XCardMode.photoCard,
      imagePath: saved,
      quote: quote,
      title: quote != null ? '' : stripTrailingTcoLinks(p.text),
      credit: xCreditJson(p, url: _url.text.trim().isEmpty ? null : _url.text.trim()),
      clearHeadline: quote != null,
      post: p,
      tweet: _snapshot(p, XCardMode.photoCard, mainSource: src, imagePath: saved ?? (reuse ? init.imagePath : null)),
    );
  }

  XTweetSnapshot _snapshot(XPost p, XCardMode mode, {String? mainSource, String? imagePath, String? localVideoPath, bool? headlineIsTweet}) => XTweetSnapshot.fromPost(
        p,
        url: _url.text.trim(),
        media: _media,
        mainIdx: _mainIdx,
        mainSource: mainSource,
        imagePath: imagePath,
        style: _style,
        dark: _dark,
        mode: mode,
        keepBar: _keepBar,
        headlineIsTweet: headlineIsTweet ?? (mode == XCardMode.photoCard && !_keepBar),
        localVideoPath: localVideoPath ?? widget.initial?.localVideoPath,
        quoted: _quotedEdited,
        showQuoted: _showQuoted,
      );

  /// v2.2.0 **Use Tweet Video**: downloads the tweet's MP4 (highest bitrate) into app storage, reads its duration / poster natively and
  /// pops a result that opens a real video project (tweet text headline, "Source: X (@handle)" credit, optional tweet header + traffic bar).
  Future<void> _useVideo() async {
    final p = _edited;
    final url = p?.videoUrl;
    if (p == null || url == null) return;
    if (_touched || _prefsLoaded) _savePrefs();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final out = await (widget.videoOutPath ?? tweetVideoOutPath)();
      final path = await (widget.downloadVideo ?? (u, o) => downloadXVideo(u, o))(url, out);
      if (path == null) {
        if (mounted) setState(() => _error = 'Could not download the tweet video. Check your connection and try again, or use the Photo Card / Tweet Box with its thumbnail.');
        return;
      }
      final info = await (widget.probeVideo ?? MediaService.probeVideo)(path);
      if (info == null || info['poster'] is! String) {
        if (mounted) setState(() => _error = 'That video could not be opened on this phone.');
        return;
      }
      ({String path, int width, int height})? quote;
      if (_keepBar) quote = await renderTweetBarPng(p, outPath: '$out.bar.png', dark: _dark, style: _style, avatar: _avatar, quotedAvatar: _qAvatar, quotedMedia: _qMedia);
      if (!mounted) return;
      Navigator.pop(
        context,
        XLinkResult(
          mode: XCardMode.photoCard,
          video: {...info, 'path': path},
          quote: quote,
          title: quote != null ? '' : stripTrailingTcoLinks(p.text),
          credit: xCreditJson(p, url: _url.text.trim().isEmpty ? null : _url.text.trim()),
          clearHeadline: quote != null,
          post: p,
          tweet: _snapshot(p, XCardMode.photoCard, localVideoPath: path),
        ),
      );
    } on Object catch (e) {
      if (mounted) setState(() => _error = 'Could not use the tweet video: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// v2.2.0: "Show quoted post" + editable quoted text (with the same Highlight markers).
  List<Widget> _quotedBlock() {
    final q = _quoted;
    if (q == null) return const [];
    return [
      SwitchListTile(
        key: const ValueKey('x-show-quoted'),
        contentPadding: EdgeInsets.zero,
        title: const Text('Show quoted post', style: Pro.body),
        subtitle: Text('Quoting @${q.handle}: drawn as a nested card under the tweet.', style: Pro.caption),
        value: _showQuoted,
        onChanged: (v) => setState(() => _showQuoted = v),
      ),
      if (_showQuoted)
        TextField(
          key: const ValueKey('x-quoted-text'),
          controller: _quotedText,
          minLines: 2,
          maxLines: 6,
          decoration: const InputDecoration(labelText: 'Quoted post text (==word== highlights)', alignLabelWithHint: true),
          onChanged: (_) => setState(() {}),
        ),
      const SizedBox(height: 12),
    ];
  }

  Widget _videoBlock(XPost p) => Container(
        key: const ValueKey('x-video-block'),
        padding: const EdgeInsets.all(12),
        margin: const EdgeInsets.only(bottom: 12),
        decoration: BoxDecoration(color: Pro.control, borderRadius: Pro.r12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Icon(p.isGif ? Icons.gif_box_outlined : Icons.movie_outlined, size: 20),
            const SizedBox(width: 8),
            Expanded(child: Text(p.isGif ? 'This post has a GIF' : 'This post has a video', style: Pro.bodyStrong)),
          ]),
          const SizedBox(height: 6),
          const Text('Use Tweet Video opens a video project with the clip (best quality MP4), the tweet as the headline and the Source credit. Turn on Keep Tweet header & traffic bar to overlay the tweet. Or keep going below for a Photo Card / Tweet Box with the thumbnail.', style: Pro.caption),
          const SizedBox(height: 8),
          FilledButton.icon(
            key: const ValueKey('x-use-video'),
            onPressed: _busy ? null : _useVideo,
            icon: const Icon(Icons.video_library_outlined, size: 18),
            label: const Text('Use Tweet Video'),
          ),
          Row(children: [
            const Expanded(child: Text('Keep Tweet header & traffic bar', style: Pro.body)),
            Switch(
              key: const ValueKey('x-video-keep-bar'),
              value: _keepBar,
              onChanged: (v) => setState(() {
                _keepBar = v;
                _savePrefs();
              }),
            ),
          ]),
        ]),
      );

  /// The Highlight button: smart `==...==` toggle on the selection / word under the cursor (see [toggleHighlight]).
  void _highlight() {
    final next = toggleHighlight(_text.value);
    setState(() => _text.value = next);
    _textFocus.requestFocus();
    HapticFeedback.selectionClick();
  }

  /// v2.2.5: a NEW project from a tweet with a video / GIF downloads the best-quality MP4 and opens a video project
  /// whose HEADLINE is the post text (not a tweet-card image). Returns null when the download or probe fails.
  Future<XLinkResult?> _autoVideo(XPost p) async {
    final url = p.videoUrl;
    if (url == null) return null;
    try {
      final out = await (widget.videoOutPath ?? tweetVideoOutPath)();
      final path = await (widget.downloadVideo ?? (u, o) => downloadXVideo(u, o))(url, out);
      if (path == null) return null;
      final info = await (widget.probeVideo ?? MediaService.probeVideo)(path);
      if (info == null || info['poster'] is! String) return null;
      return XLinkResult(
        mode: XCardMode.photoCard,
        video: {...info, 'path': path},
        title: stripTrailingTcoLinks(p.text),
        credit: xCreditJson(p, url: _url.text.trim().isEmpty ? null : _url.text.trim()),
        clearHeadline: false,
        post: p,
        tweet: _snapshot(p, XCardMode.photoCard, localVideoPath: path, headlineIsTweet: true),
      );
    } on Object {
      return null;
    }
  }

  Future<void> _insert() async {
    final p = _edited;
    if (p == null) return;
    if (_touched || _prefsLoaded) _savePrefs();
    if (!_edit && widget.allowVideo && p.videoUrl != null) {
      setState(() {
        _busy = true;
        _error = null;
      });
      final auto = await _autoVideo(p);
      if (!mounted) return;
      if (auto != null) {
        setState(() => _busy = false);
        Navigator.pop(context, auto);
        return;
      }
      setState(() {
        _busy = false;
        _error = p.isGif ? 'Could not download this GIF. Check your connection and try again.' : 'Could not download the video from this post. Check your connection and try again.';
      });
      return;
    }
    setState(() => _busy = true);
    try {
      if (_mode == XCardMode.photoCard) {
        final res = await _buildPhotoCard(p);
        if (res != null && mounted) Navigator.pop(context, res);
        return;
      }
      await _mediaLoad;
      final r = await XQuoteCardPainter(p, dark: _dark, avatar: _avatar, style: _style, media: _mediaImages, quotedAvatar: _qAvatar, quotedMedia: _qMedia).toPng();
      final path = await widget.outPath();
      await File(path).writeAsBytes(r.png, flush: true);
      if (mounted) {
        Navigator.pop(context, XLinkResult(mode: XCardMode.tweetBox, quote: (path: path, width: r.width, height: r.height), credit: xCreditJson(p), post: p, tweet: _snapshot(p, XCardMode.tweetBox)));
      }
    } on Object catch (e) {
      if (mounted) setState(() => _error = 'Could not build the card: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Post text field + the quick Highlight button, colour chips and a live preview of the highlighted words.
  List<Widget> _postTextBlock() {
    final hlColor = Color(_style.highlightColor);
    final parts = parseTweetHighlights(_text.text);
    final hasMarks = parts.any((e) => e.highlighted);
    final on = isHighlighted(_text.value);
    final ink = hlColor.computeLuminance() > 0.5 ? const Color(0xFF111111) : Colors.white;
    return [
      TextField(
        key: const ValueKey('x-text'),
        controller: _text,
        focusNode: _textFocus,
        minLines: 3,
        maxLines: 10,
        textCapitalization: TextCapitalization.sentences,
        decoration: const InputDecoration(labelText: 'Post text', alignLabelWithHint: true),
        onChanged: (_) => setState(() {}),
      ),
      const SizedBox(height: 8),
      Row(children: [
        FilledButton.tonalIcon(
          key: const ValueKey('x-highlight'),
          style: FilledButton.styleFrom(backgroundColor: on ? hlColor : null, foregroundColor: on ? ink : null),
          onPressed: _highlight,
          icon: const Icon(Icons.highlight_rounded, size: 18),
          label: Text(on ? 'Remove highlight' : 'Highlight'),
        ),
        const SizedBox(width: 10),
        const Expanded(child: Text('Select words (or tap a word), then Highlight. Tap again to remove.', style: Pro.caption)),
      ]),
      const SizedBox(height: 8),
      Row(children: [
        const Text('Highlight colour', style: Pro.caption),
        const SizedBox(width: 10),
        for (var i = 0; i < TweetStyle.highlightColors.length; i++)
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: GestureDetector(
              key: ValueKey('x-hl-color-$i'),
              onTap: () => setState(() {
                _style = _style.copyWith(highlightColor: TweetStyle.highlightColors[i]);
                _savePrefs();
              }),
              child: Container(
                width: 26,
                height: 26,
                decoration: BoxDecoration(
                  color: Color(TweetStyle.highlightColors[i]),
                  shape: BoxShape.circle,
                  border: Border.all(color: _style.highlightColor == TweetStyle.highlightColors[i] ? const Color(0xFF4F8CFF) : Colors.white24, width: _style.highlightColor == TweetStyle.highlightColors[i] ? 3 : 1),
                ),
              ),
            ),
          ),
      ]),
      if (hasMarks) ...[
        const SizedBox(height: 8),
        Container(
          key: const ValueKey('x-text-preview'),
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(color: Pro.control, borderRadius: Pro.r12),
          child: Text.rich(TextSpan(children: [
            for (final part in parts)
              TextSpan(text: part.text, style: part.highlighted ? TextStyle(backgroundColor: hlColor, color: ink, fontWeight: FontWeight.w700) : null),
          ]), style: Pro.body),
        ),
      ],
    ];
  }


  @override
  Widget build(BuildContext context) {
    final p = _edited;
    return Scaffold(
      backgroundColor: Pro.bg,
      appBar: AppBar(
        backgroundColor: Pro.bg,
        title: Text(_edit ? 'Edit tweet' : 'Quote from X link', style: Pro.heading),
        actions: [
          IconButton(
            key: const ValueKey('x-reset-defaults'),
            tooltip: 'Reset defaults',
            icon: const Icon(Icons.settings_backup_restore_rounded),
            onPressed: _busy ? null : _resetDefaults,
          ),
          if (p != null)
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: FilledButton(key: const ValueKey('x-insert'), onPressed: _busy ? null : _insert, child: Text(_edit ? 'Save changes' : (_mode == XCardMode.photoCard ? 'Create Photo Card' : 'Insert'))),
            ),
        ],
      ),
      body: ListView(padding: const EdgeInsets.all(20), children: [
        if (_edit && p != null) ...[
          ..._postTextBlock(),
          const SizedBox(height: 16),
        ],
        TextField(
          key: const ValueKey('x-url'),
          controller: _url,
          keyboardType: TextInputType.url,
          decoration: InputDecoration(
            labelText: _edit ? 'Source link (optional)' : 'X / Twitter post link',
            hintText: 'https://x.com/user/status/...',
            suffixIcon: IconButton(
              tooltip: 'Paste',
              icon: const Icon(Icons.content_paste_rounded),
              onPressed: () async {
                final d = await Clipboard.getData(Clipboard.kTextPlain);
                if (d?.text != null) setState(() => _url.text = d!.text!.trim());
              },
            ),
          ),
          onSubmitted: (_) => _fetch(),
        ),
        const SizedBox(height: 12),
        Row(children: [
          Expanded(
            child: OutlinedButton.icon(
              key: const ValueKey('x-paste'),
              onPressed: _busy
                  ? null
                  : () async {
                      HapticFeedback.selectionClick();
                      final d = await Clipboard.getData(Clipboard.kTextPlain);
                      if (d?.text != null) setState(() => _url.text = d!.text!.trim());
                    },
              icon: const Icon(Icons.content_paste_rounded, size: 18),
              label: const Text('Paste'),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            flex: 2,
            child: FilledButton.icon(
              key: const ValueKey('x-fetch'),
              onPressed: _busy ? null : _fetch,
              icon: _busy ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white)) : const Icon(Icons.download_rounded, size: 18),
              label: Text(_busy ? 'Loading…' : (_edit ? 'Re-fetch' : 'Fetch post')),
            ),
          ),
        ]),
        if (_busy) const Padding(padding: EdgeInsets.only(top: 12), child: LinearProgressIndicator(minHeight: 3)),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: DecoratedBox(
              decoration: BoxDecoration(color: const Color(0x22E5484D), borderRadius: BorderRadius.circular(12), border: Border.all(color: const Color(0x55E5484D))),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Text(_error!, key: const ValueKey('x-error'), style: Pro.caption.copyWith(color: const Color(0xFFFF8A8A))),
              ),
            ),
          ),
        if (p != null) ...[
          const SizedBox(height: 20),
          if (p.hasVideo && widget.allowVideo && !_edit) _videoBlock(p),
          if (widget.allowPhotoCard && (_media.isNotEmpty || _edit)) ...[
            SegmentedButton<XCardMode>(
              key: const ValueKey('x-mode'),
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(value: XCardMode.photoCard, label: Text('Photo Card (Blog style)')),
                ButtonSegment(value: XCardMode.tweetBox, label: Text('Tweet Box Overlay')),
              ],
              selected: {_mode},
              onSelectionChanged: (v) => setState(() {
                _modeChoice = v.first;
                _savePrefs();
              }),
            ),
            const SizedBox(height: 12),
          ],
          SegmentedButton<bool>(
            showSelectedIcon: false,
            segments: const [ButtonSegment(value: true, label: Text('Dark')), ButtonSegment(value: false, label: Text('Light'))],
            selected: {_dark},
            onSelectionChanged: (v) => setState(() {
              _dark = v.first;
              _style = _style.copyWith(theme: null);
              _savePrefs();
            }),
          ),
          const SizedBox(height: 10),
          if (_mode == XCardMode.tweetBox || _keepBar) ...[
            TweetStylePanel(style: _style, onChanged: (st) => setState(() {
                _style = st;
                _savePrefs();
              })),
            const SizedBox(height: 8),
          ],
          TweetMediaPanel(style: _style, onChanged: (st) => setState(() {
                _style = st;
                _savePrefs();
              }), media: _media, onAdd: _addPhoto, onClear: _clearPhotos, onRemove: _removePhoto, loading: _mediaLoading, showToggle: _mode == XCardMode.tweetBox),
          const SizedBox(height: 8),
          if (_mode == XCardMode.tweetBox || _keepBar) ...[
            TweetMetricsPanel(style: _style, onChanged: (st) => setState(() {
                _style = st;
                _savePrefs();
              }), counts: _counts, onCountsChanged: () => setState(() {})),
            const SizedBox(height: 14),
          ],
          if (_mode == XCardMode.photoCard) ...[
            if (_media.isNotEmpty) _MainPhotoPicker(media: _media, selected: _mainIdx, onSelect: (i) => setState(() => _mainIdx = i)),
            SwitchListTile(
              key: const ValueKey('x-keep-bar'),
              contentPadding: EdgeInsets.zero,
              title: const Text('Keep Tweet header & traffic bar', style: Pro.body),
              subtitle: const Text('Off: clean photo card with the tweet text as the headline + Source credit. On: the tweet header, text and editable traffic bar sit over the photo (the photo is not repeated inside the tweet).', style: Pro.caption),
              value: _keepBar,
              onChanged: (v) => setState(() {
                _keepBar = v;
                _savePrefs();
              }),
            ),
            const Text('The photo fills the card like a blog post: color grading, templates, and an 8s Zoom In & Out video export.', style: Pro.caption),
            const SizedBox(height: 10),
          ],
          if (_mode == XCardMode.tweetBox || _keepBar)
            ClipRRect(
              borderRadius: Pro.r12,
              child: LayoutBuilder(builder: (context, c) {
                final painter = XQuoteCardPainter(p, dark: _dark, avatar: _avatar, width: 1200, style: _mode == XCardMode.photoCard ? _style.copyWith(showMedia: false) : _style, media: _mode == XCardMode.photoCard ? const [] : _mediaImages, quotedAvatar: _qAvatar, quotedMedia: _qMedia);
                final k = c.maxWidth / 1200;
                return SizedBox(width: c.maxWidth, height: painter.height * k, child: CustomPaint(painter: _ScaledCard(painter, k)));
              }),
            ),
          const SizedBox(height: 16),
          TextField(controller: _name, decoration: const InputDecoration(labelText: 'Author name'), onChanged: (_) => setState(() {})),
          const SizedBox(height: 10),
          TextField(controller: _handle, decoration: const InputDecoration(labelText: 'Handle', prefixText: '@'), onChanged: (_) => setState(() {})),
          const SizedBox(height: 10),
          if (!_edit) ..._postTextBlock(),
          ..._quotedBlock(),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Verified checkmark', style: Pro.body),
            value: _post!.verified,
            onChanged: (b) => setState(() => _post!.verified = b),
          ),
          Text(_mode == XCardMode.photoCard ? 'The tweet photo is saved on this phone as the main card photo.' : 'Rendered at 1200 px and saved as a lossless PNG inside the caption card.', style: Pro.caption),
        ],
      ]),
    );
  }
}

class _ScaledCard extends CustomPainter {
  _ScaledCard(this.card, this.k);
  final XQuoteCardPainter card;
  final double k;
  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(k);
    card.paint(canvas);
  }

  @override
  bool shouldRepaint(covariant _ScaledCard old) => true;
}

/// v2.1 bold tweet customizations: one-tap Bold Tweet, theme, weight, scale, lines, name, shadow, border, stripe,
/// elevation, corners, padding and the verified badge colour.
class TweetStylePanel extends StatelessWidget {
  const TweetStylePanel({super.key, required this.style, required this.onChanged});
  final TweetStyle style;
  final ValueChanged<TweetStyle> onChanged;

  static const themeLabels = {TweetTheme.classic: 'Classic Light', TweetTheme.dark: 'Dark', TweetTheme.boldBlack: 'Bold Black', TweetTheme.breakingRed: 'Breaking Red', TweetTheme.editorialNavy: 'Editorial Navy', TweetTheme.custom: 'Custom accent'};

  Widget _chips<T>(String label, List<T> values, T current, String Function(T) name, ValueChanged<T> on) => Padding(
        padding: const EdgeInsets.only(top: 10),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label, style: Pro.caption),
          const SizedBox(height: 6),
          Wrap(spacing: 6, runSpacing: 6, children: [for (final v in values) ChoiceChip(key: ValueKey('tw-$label-${name(v)}'), label: Text(name(v)), selected: v == current, onSelected: (_) => on(v))]),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final st = style;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        Expanded(
          child: FilledButton.icon(
            key: const ValueKey('tw-bold-preset'),
            style: FilledButton.styleFrom(backgroundColor: const Color(0xFFE5484D)),
            onPressed: () => onChanged(TweetStyle.bold),
            icon: const Icon(Icons.format_bold_rounded),
            label: const Text('Bold Tweet'),
          ),
        ),
        const SizedBox(width: 8),
        OutlinedButton(key: const ValueKey('tw-reset'), onPressed: () => onChanged(const TweetStyle()), child: const Text('Reset')),
      ]),
      _chips<TweetTheme?>('Theme', [null, ...TweetTheme.values], st.theme, (t) => t == null ? 'Auto' : themeLabels[t]!, (t) => onChanged(st.copyWith(theme: t))),
      _chips<TweetWeight>('Tweet text weight', TweetWeight.values, st.weight, (w) => switch (w) { TweetWeight.regular => 'Regular', TweetWeight.bold => 'Bold', TweetWeight.heavy => 'Extra Bold' }, (w) => onChanged(st.copyWith(weight: w))),
      const SizedBox(height: 8),
      Text('Text scale ${st.textScale.toStringAsFixed(2)}x', style: Pro.caption),
      Slider(key: const ValueKey('tw-scale'), value: st.textScale, min: TweetStyle.minScale, max: TweetStyle.maxScale, divisions: 14, onChanged: (v) => onChanged(st.copyWith(textScale: v))),
      SwitchListTile(key: const ValueKey('tw-tight'), dense: true, contentPadding: EdgeInsets.zero, title: const Text('Tighter line spacing', style: Pro.body), value: st.tightLines, onChanged: (v) => onChanged(st.copyWith(tightLines: v))),
      SwitchListTile(key: const ValueKey('tw-boldname'), dense: true, contentPadding: EdgeInsets.zero, title: const Text('Bold author name', style: Pro.body), value: st.boldName, onChanged: (v) => onChanged(st.copyWith(boldName: v))),
      SwitchListTile(key: const ValueKey('tw-shadow-text'), dense: true, contentPadding: EdgeInsets.zero, title: const Text('Text shadow / contrast boost', style: Pro.body), value: st.textShadow, onChanged: (v) => onChanged(st.copyWith(textShadow: v))),
      SwitchListTile(key: const ValueKey('tw-stripe'), dense: true, contentPadding: EdgeInsets.zero, title: const Text('Accent left stripe', style: Pro.body), value: st.accentStripe, onChanged: (v) => onChanged(st.copyWith(accentStripe: v))),
      Text('Border ${st.borderWidth.round()} px', style: Pro.caption),
      Slider(key: const ValueKey('tw-border'), value: st.borderWidth, min: 0, max: TweetStyle.maxBorder, divisions: 8, onChanged: (v) => onChanged(st.copyWith(borderWidth: v))),
      _chips<int>('Border / accent colour', TweetStyle.borderColors, st.borderColor, (c) => const {0xFFFFFFFF: 'White', 0xFFE5484D: 'Red', 0xFFF5B301: 'Gold', 0xFF1D9BF0: 'Blue', 0xFF000000: 'Black'}[c]!, (c) => onChanged(st.copyWith(borderColor: c, accentColor: c == 0xFFFFFFFF ? st.accentColor : c))),
      _chips<TweetShadow>('Card shadow', TweetShadow.values, st.shadow, (v) => v.name[0].toUpperCase() + v.name.substring(1), (v) => onChanged(st.copyWith(shadow: v))),
      const SizedBox(height: 8),
      Text('Corner radius ${st.radius.round()}', style: Pro.caption),
      Slider(key: const ValueKey('tw-radius'), value: st.radius, min: 0, max: TweetStyle.maxRadius, divisions: 16, onChanged: (v) => onChanged(st.copyWith(radius: v))),
      _chips<TweetPadding>('Card padding', TweetPadding.values, st.padding, (v) => v.name[0].toUpperCase() + v.name.substring(1), (v) => onChanged(st.copyWith(padding: v))),
      _chips<TweetBadge>('Verified badge', TweetBadge.values, st.badge, (v) => v.name[0].toUpperCase() + v.name.substring(1), (v) => onChanged(st.copyWith(badge: v))),
    ]);
  }
}

/// Which count a numeric field edits.
enum XCountField {
  views('Views'),
  reposts('Reposts'),
  likes('Likes'),
  replies('Replies'),
  bookmarks('Bookmarks'),
  quotes('Quotes'),
  shares('Shares');

  const XCountField(this.label);
  final String label;

  int? read(XPost p) => switch (this) { views => p.views, reposts => p.retweets, likes => p.likes, replies => p.replies, bookmarks => p.bookmarks, quotes => p.quotes, shares => p.shares };
}

/// Parses digits only ("1234", "1,234"); kept for callers that strip everything but digits. Typed traffic fields use [parseXMetricInput].
int? parseXCount(String text) {
  final digits = text.replaceAll(RegExp(r'[^0-9]'), '');
  if (digits.isEmpty || digits.length > 12) return null;
  return int.parse(digits);
}

/// v2.1.3 engagement stats: master toggle, per-stat chips and a compact "Edit counts" area.
class TweetMetricsPanel extends StatelessWidget {
  const TweetMetricsPanel({super.key, required this.style, required this.onChanged, required this.counts, required this.onCountsChanged});
  final TweetStyle style;
  final ValueChanged<TweetStyle> onChanged;
  final Map<XCountField, TextEditingController> counts;
  final VoidCallback onCountsChanged;

  /// Live "=> 12.4K" confirmation under a field (or a hint when the text is not understood).
  String? _helper(XCountField f) {
    final t = counts[f]!.text;
    if (t.trim().isEmpty) return f == XCountField.shares ? 'manual' : null;
    final n = parseXMetricInput(t);
    return n == null ? 'not a number' : '= ${formatXMetric(n)}';
  }

  @override
  Widget build(BuildContext context) {
    final st = style;
    final chips = <(XCountField, bool, TweetStyle Function(bool))>[
      (XCountField.views, st.showViews, (b) => st.copyWith(showViews: b)),
      (XCountField.reposts, st.showReposts, (b) => st.copyWith(showReposts: b)),
      (XCountField.likes, st.showLikes, (b) => st.copyWith(showLikes: b)),
      (XCountField.replies, st.showReplies, (b) => st.copyWith(showReplies: b)),
      (XCountField.bookmarks, st.showBookmarks, (b) => st.copyWith(showBookmarks: b)),
      (XCountField.quotes, st.showQuotes, (b) => st.copyWith(showQuotes: b)),
    ];
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SwitchListTile(
        key: const ValueKey('tw-metrics'),
        dense: true,
        contentPadding: EdgeInsets.zero,
        title: const Text('Show traffic & counts', style: Pro.body),
        value: st.showMetrics,
        onChanged: (v) => onChanged(st.copyWith(showMetrics: v)),
      ),
      if (st.showMetrics) ...[
        const Text('Engagement stats', style: Pro.caption),
        const SizedBox(height: 6),
        Wrap(spacing: 6, runSpacing: 6, children: [
          for (final (f, on, apply) in chips) FilterChip(key: ValueKey('tw-metric-${f.name}'), label: Text(f.label), selected: on, onSelected: (b) => onChanged(apply(b))),
          FilterChip(key: const ValueKey('tw-metric-share'), label: const Text('Share icon'), selected: st.showShareIcon, onSelected: (b) => onChanged(st.copyWith(showShareIcon: b))),
        ]),
        const SizedBox(height: 12),
        Column(
          key: const ValueKey('tw-edit-counts'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text('Traffic counts (tap to edit)', style: Pro.body),
            const SizedBox(height: 8),
            Wrap(spacing: 10, runSpacing: 10, children: [
              for (final f in XCountField.values)
                SizedBox(
                  width: 104,
                  child: TextField(
                    key: ValueKey('tw-count-${f.name}'),
                    controller: counts[f],
                    keyboardType: TextInputType.text,
                    textInputAction: TextInputAction.next,
                    inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,kKmMbB ]')), LengthLimitingTextInputFormatter(16)],
                    decoration: InputDecoration(
                      labelText: f.label,
                      isDense: true,
                      hintText: 'e.g. 12.4K',
                      helperText: _helper(f),
                      helperMaxLines: 1,
                    ),
                    onChanged: (_) => onCountsChanged(),
                  ),
                ),
            ]),
            const SizedBox(height: 6),
            const Text('Type 12400, 1,250,000, 12.4K, 1.2M or 3.5B. Leave a count empty to hide it. X does not publish a Shares count, so type one if you want it shown.', style: Pro.caption),
          ],
        ),
      ],
    ]);
  }
}


/// v2.1.5 tweet photos: show / hide toggle, Add / Replace photo from the phone, Clear photos and small removable thumbnails.
class TweetMediaPanel extends StatelessWidget {
  const TweetMediaPanel({super.key, required this.style, required this.onChanged, required this.media, required this.onAdd, required this.onClear, required this.onRemove, this.loading = false, this.showToggle = true});
  final TweetStyle style;
  final ValueChanged<TweetStyle> onChanged;
  final List<String> media;
  final VoidCallback onAdd, onClear;
  final ValueChanged<int> onRemove;
  final bool loading;

  /// The "Show tweet photos" switch only means something for the floating Tweet Box (Blog style always uses the photo).
  final bool showToggle;

  Widget _thumb(String src) {
    Widget err(BuildContext c, Object e, StackTrace? s) => Container(color: const Color(0xFF2A2F36), child: const Icon(Icons.broken_image_outlined, size: 22, color: Colors.white54));
    final isUrl = RegExp(r'^https?://', caseSensitive: false).hasMatch(src);
    return isUrl ? Image.network(src, fit: BoxFit.cover, errorBuilder: err) : Image.file(File(src), fit: BoxFit.cover, errorBuilder: err);
  }

  @override
  Widget build(BuildContext context) {
    final has = media.isNotEmpty;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (showToggle)
      SwitchListTile(
        key: const ValueKey('tw-media'),
        dense: true,
        contentPadding: EdgeInsets.zero,
        title: const Text('Show tweet photos', style: Pro.body),
        subtitle: Text(has ? '${media.length} photo${media.length == 1 ? '' : 's'}${loading ? ' (loading...)' : ''}' : 'No photos on this post. Add one from your phone.', style: Pro.caption),
        value: style.showMedia,
        onChanged: (v) => onChanged(style.copyWith(showMedia: v)),
      ),
      Row(children: [
        Expanded(
          child: OutlinedButton.icon(
            key: const ValueKey('tw-media-add'),
            onPressed: onAdd,
            icon: const Icon(Icons.add_photo_alternate_outlined, size: 18),
            label: Text(media.length >= maxMedia ? 'Replace photo' : 'Add photo'),
          ),
        ),
        const SizedBox(width: 8),
        OutlinedButton.icon(key: const ValueKey('tw-media-clear'), onPressed: has ? onClear : null, icon: const Icon(Icons.delete_outline_rounded, size: 18), label: const Text('Clear photos')),
      ]),
      if (has) ...[
        const SizedBox(height: 8),
        SizedBox(
          height: 64,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: media.length,
            separatorBuilder: (_, __) => const SizedBox(width: 8),
            itemBuilder: (c, i) => Stack(children: [
              ClipRRect(borderRadius: BorderRadius.circular(8), child: SizedBox(key: ValueKey('tw-media-thumb-$i'), width: 64, height: 64, child: _thumb(media[i]))),
              Positioned(
                top: 0,
                right: 0,
                child: GestureDetector(
                  key: ValueKey('tw-media-remove-$i'),
                  onTap: () => onRemove(i),
                  child: Container(decoration: const BoxDecoration(color: Color(0xCC000000), shape: BoxShape.circle), padding: const EdgeInsets.all(2), child: const Icon(Icons.close_rounded, size: 14, color: Colors.white)),
                ),
              ),
            ]),
          ),
        ),
      ],
    ]);
  }
}


/// Blog style: which of the (up to 4) tweet photos becomes the main card photo.
class _MainPhotoPicker extends StatelessWidget {
  const _MainPhotoPicker({required this.media, required this.selected, required this.onSelect});
  final List<String> media;
  final int selected;
  final ValueChanged<int> onSelect;

  Widget _img(String src) {
    Widget err(BuildContext c, Object e, StackTrace? s) => Container(color: const Color(0xFF2A2F36), child: const Icon(Icons.broken_image_outlined, size: 28, color: Colors.white54));
    return RegExp(r'^https?://', caseSensitive: false).hasMatch(src) ? Image.network(src, fit: BoxFit.cover, errorBuilder: err) : Image.file(File(src), fit: BoxFit.cover, errorBuilder: err);
  }

  @override
  Widget build(BuildContext context) {
    final i = selected.clamp(0, media.length - 1);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      ClipRRect(borderRadius: Pro.r12, child: SizedBox(key: const ValueKey('x-main-photo'), height: 200, child: _img(media[i]))),
      if (media.length > 1) ...[
        const SizedBox(height: 8),
        Text('Main card photo (${i + 1} of ${media.length})', style: Pro.caption),
        const SizedBox(height: 6),
        SizedBox(
          height: 64,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: media.length,
            separatorBuilder: (_, __) => const SizedBox(width: 8),
            itemBuilder: (c, k) => GestureDetector(
              key: ValueKey('x-main-thumb-$k'),
              onTap: () => onSelect(k),
              child: Container(
                width: 64,
                clipBehavior: Clip.antiAlias,
                decoration: BoxDecoration(borderRadius: BorderRadius.circular(8), border: Border.all(color: k == i ? const Color(0xFF1D9BF0) : Colors.transparent, width: 3)),
                child: _img(media[k]),
              ),
            ),
          ),
        ),
      ],
    ]);
  }
}
