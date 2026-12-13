import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../media.dart';
import '../x_quote.dart';
import 'theme.dart';

export '../x_quote.dart' show parseXMetricInput;

/// "Paste X link": fetch a public post, edit author / text, pick Dark or Light, and render a
/// crisp 1200 px native quote card PNG. Pops with the written file, or null.
Future<({String path, int width, int height})?> showXLinkSheet(BuildContext context, {required Future<String> Function() outPath}) {
  return Navigator.of(context).push<({String path, int width, int height})>(
    MaterialPageRoute(fullscreenDialog: true, builder: (_) => XLinkScreen(outPath: outPath)),
  );
}

class XLinkScreen extends StatefulWidget {
  const XLinkScreen({super.key, required this.outPath, this.pickPhoto, this.fetchPost});
  final Future<String> Function() outPath;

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
  bool _dark = true, _busy = false;
  TweetStyle _style = const TweetStyle();
  String? _error;

  @override
  void initState() {
    super.initState();
    Clipboard.getData(Clipboard.kTextPlain).then((d) {
      final t = d?.text ?? '';
      if (mounted && parseXStatusUrl(t) != null && _url.text.isEmpty) setState(() => _url.text = t.trim());
    }).catchError((Object _) {});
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
        _reloadMedia();
        _name.text = p.name;
        _handle.text = p.handle;
        _text.text = p.text;
        for (final f in XCountField.values) {
          final v = f.read(p);
          _counts[f]!.text = v == null ? '' : '$v';
        }
      });
    } on Object catch (e) {
      if (mounted) setState(() => _error = '$e');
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
        _reloadMedia();
      });
    } on Object catch (e) {
      if (mounted) setState(() => _error = 'Could not open photo: $e');
    }
  }

  void _removePhoto(int i) => setState(() {
        _media = [..._media]..removeAt(i);
        _reloadMedia();
      });

  void _clearPhotos() => setState(() {
        _media = [];
        _reloadMedia();
      });

  XPost? get _edited {
    final p = _post;
    if (p == null) return null;
    return XPost(id: p.id, name: _name.text.trim().isEmpty ? p.name : _name.text.trim(), handle: _handle.text.trim().replaceAll('@', ''), text: _text.text, avatarUrl: p.avatarUrl, verified: p.verified, createdAt: p.createdAt,
        views: _countOf(XCountField.views), retweets: _countOf(XCountField.reposts), likes: _countOf(XCountField.likes), replies: _countOf(XCountField.replies),
        bookmarks: _countOf(XCountField.bookmarks), quotes: _countOf(XCountField.quotes), shares: _countOf(XCountField.shares),
        mediaUrls: [for (final m in _media) if (_isUrl(m)) m], localMediaPaths: [for (final m in _media) if (!_isUrl(m)) m]);
  }

  static bool _isUrl(String s) => RegExp(r'^https?://', caseSensitive: false).hasMatch(s);

  int? _countOf(XCountField f) => parseXMetricInput(_counts[f]!.text);

  @override
  void dispose() {
    _mediaNonce++;
    for (final i in _mediaImages) {
      i.dispose();
    }
    for (final c in [_url, _name, _handle, _text, ..._counts.values]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _insert() async {
    final p = _edited;
    if (p == null) return;
    setState(() => _busy = true);
    try {
      await _mediaLoad;
      final r = await XQuoteCardPainter(p, dark: _dark, avatar: _avatar, style: _style, media: _mediaImages).toPng();
      final path = await widget.outPath();
      await File(path).writeAsBytes(r.png, flush: true);
      if (mounted) Navigator.pop(context, (path: path, width: r.width, height: r.height));
    } on Object catch (e) {
      if (mounted) setState(() => _error = 'Could not build the card: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = _edited;
    return Scaffold(
      backgroundColor: Pro.bg,
      appBar: AppBar(
        backgroundColor: Pro.bg,
        title: const Text('Quote from X link', style: Pro.heading),
        actions: [
          if (p != null)
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: FilledButton(key: const ValueKey('x-insert'), onPressed: _busy ? null : _insert, child: const Text('Insert')),
            ),
        ],
      ),
      body: ListView(padding: const EdgeInsets.all(20), children: [
        TextField(
          key: const ValueKey('x-url'),
          controller: _url,
          keyboardType: TextInputType.url,
          decoration: InputDecoration(
            labelText: 'X / Twitter post link',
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
        FilledButton.icon(
          key: const ValueKey('x-fetch'),
          onPressed: _busy ? null : _fetch,
          icon: _busy ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.download_rounded, size: 18),
          label: Text(_busy ? 'Loading...' : 'Fetch post'),
        ),
        if (_error != null) Padding(padding: const EdgeInsets.only(top: 10), child: Text(_error!, key: const ValueKey('x-error'), style: Pro.caption.copyWith(color: const Color(0xFFFF6B6B)))),
        if (p != null) ...[
          const SizedBox(height: 20),
          SegmentedButton<bool>(
            showSelectedIcon: false,
            segments: const [ButtonSegment(value: true, label: Text('Dark')), ButtonSegment(value: false, label: Text('Light'))],
            selected: {_dark},
            onSelectionChanged: (v) => setState(() {
              _dark = v.first;
              _style = _style.copyWith(theme: null);
            }),
          ),
          const SizedBox(height: 10),
          TweetStylePanel(style: _style, onChanged: (st) => setState(() => _style = st)),
          const SizedBox(height: 8),
          TweetMediaPanel(style: _style, onChanged: (st) => setState(() => _style = st), media: _media, onAdd: _addPhoto, onClear: _clearPhotos, onRemove: _removePhoto, loading: _mediaLoading),
          const SizedBox(height: 8),
          TweetMetricsPanel(style: _style, onChanged: (st) => setState(() => _style = st), counts: _counts, onCountsChanged: () => setState(() {})),
          const SizedBox(height: 14),
          ClipRRect(
            borderRadius: Pro.r12,
            child: LayoutBuilder(builder: (context, c) {
              final painter = XQuoteCardPainter(p, dark: _dark, avatar: _avatar, width: 1200, style: _style, media: _mediaImages);
              final k = c.maxWidth / 1200;
              return SizedBox(width: c.maxWidth, height: painter.height * k, child: CustomPaint(painter: _ScaledCard(painter, k)));
            }),
          ),
          const SizedBox(height: 16),
          TextField(controller: _name, decoration: const InputDecoration(labelText: 'Author name'), onChanged: (_) => setState(() {})),
          const SizedBox(height: 10),
          TextField(controller: _handle, decoration: const InputDecoration(labelText: 'Handle', prefixText: '@'), onChanged: (_) => setState(() {})),
          const SizedBox(height: 10),
          TextField(controller: _text, minLines: 2, maxLines: 8, decoration: const InputDecoration(labelText: 'Post text'), onChanged: (_) => setState(() {})),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Verified checkmark', style: Pro.body),
            value: _post!.verified,
            onChanged: (b) => setState(() => _post!.verified = b),
          ),
          const Text('Rendered at 1200 px and saved as a lossless PNG inside the caption card.', style: Pro.caption),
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
  const TweetMediaPanel({super.key, required this.style, required this.onChanged, required this.media, required this.onAdd, required this.onClear, required this.onRemove, this.loading = false});
  final TweetStyle style;
  final ValueChanged<TweetStyle> onChanged;
  final List<String> media;
  final VoidCallback onAdd, onClear;
  final ValueChanged<int> onRemove;
  final bool loading;

  Widget _thumb(String src) {
    Widget err(BuildContext c, Object e, StackTrace? s) => Container(color: const Color(0xFF2A2F36), child: const Icon(Icons.broken_image_outlined, size: 22, color: Colors.white54));
    final isUrl = RegExp(r'^https?://', caseSensitive: false).hasMatch(src);
    return isUrl ? Image.network(src, fit: BoxFit.cover, errorBuilder: err) : Image.file(File(src), fit: BoxFit.cover, errorBuilder: err);
  }

  @override
  Widget build(BuildContext context) {
    final has = media.isNotEmpty;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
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
