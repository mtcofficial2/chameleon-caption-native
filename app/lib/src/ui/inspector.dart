import 'dart:async';
import '../wave3b.dart';
import 'wave3b_widgets.dart';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:path_provider/path_provider.dart';

import '../app_state.dart';
import '../brand_kits.dart';
import '../palette.dart';
import '../x_highlight.dart';
import '../x_blog.dart';
import '../x_quote.dart';
import '../engine/engine.dart';
import '../media.dart';
import 'caption_drag.dart';
import 'fonts.dart';
import 'pro_widgets.dart';
import 'social_icons.dart';
import 'theme.dart';
import 'quote_edit.dart';
import 'crop_screen.dart';
import 'safe_zones.dart';
import 'x_link_sheet.dart';
import 'post_import_sheet.dart';
import '../post_importer.dart';
import 'phase3_widgets.dart';
import 'wave2_widgets.dart';
import '../wave2.dart';
import '../wave2b.dart';
import 'wave2b_widgets.dart';
import 'wave2c_widgets.dart';
import 'wave2d_widgets.dart';
import 'caption_animate.dart';
import '../caption_motion.dart';

/// The six editor dock panels (Media, Text, Layout, Style, Brand, Social) as clean dark sheets
/// that leave the canvas visible. Every control writes through EditorSession.set (C++ document + undo).
enum InspectorPanel {
  media('Media'),
  text('Caption & Typography'),
  layout('Layout'),
  style('Frame & Style'),
  brand('Brand'),
  social('Social'),
  scale('Scale & Date'),
  animate('Animate');

  const InspectorPanel(this.title);
  final String title;
}

Future<void> showInspector(BuildContext context, {required AppState state, required EditorSession session, required VoidCallback onChanged, required VoidCallback onPickMedia, InspectorPanel panel = InspectorPanel.text, VoidCallback? onSubtitles, VoidCallback? onGraphics, VoidCallback? onExportReel, VoidCallback? onVoiceover}) {
  return showProSheet(
    context,
    heightFactor: 0.6,
    builder: (_) => Inspector(state: state, session: session, onChanged: onChanged, onPickMedia: onPickMedia, panel: panel, onSubtitles: onSubtitles, onGraphics: onGraphics, onExportReel: onExportReel, onVoiceover: onVoiceover),
  );
}

class Inspector extends StatefulWidget {
  const Inspector({super.key, required this.state, required this.session, required this.onChanged, required this.onPickMedia, this.panel = InspectorPanel.text, this.onSubtitles, this.onGraphics, this.onExportReel, this.onVoiceover, this.inline = false, this.onClose, this.includeAudio = true});
  /// Media hub hides sound controls so every audio action lives in the Sound hub.
  final bool includeAudio;
  /// When true, the panel is an in-editor tray (the parent draws Done). [onClose] replaces popping the route.
  final bool inline;
  final VoidCallback? onClose;
  final VoidCallback? onVoiceover;
  /// Photo -> MP4 Reel / Short export (Wave 2 Phase C).
  final VoidCallback? onExportReel;
  final VoidCallback? onSubtitles;
  /// Opens the News graphics sheet (scrolling ticker + lower-third speaker cards).
  final VoidCallback? onGraphics;
  final AppState state;
  final EditorSession session;
  final VoidCallback onChanged;
  final VoidCallback onPickMedia;
  final InspectorPanel panel;
  @override
  State<Inspector> createState() => _InspectorState();
}

class _InspectorState extends State<Inspector> {
  EditorSession get s => widget.session;
  Map<String, dynamic> get doc => s.document;
  String _fontTarget = 'headline';
  int _headlineNonce = 0; // bumps the headline field key so "Clear" empties it on screen too
  late final TextEditingController _headCtl = TextEditingController(text: text('headline'));
  List<String> _palette = const [];
  bool _paletteBusy = false;
  String? _paletteNote;

  @override
  void dispose() {
    _tweetDebounce?.cancel();
    _tweetCtlOrNull?.dispose();
    _twAvatar?.dispose();
    _twQAvatar?.dispose();
    _twQMedia?.dispose();
    for (final i in _twMedia) {
      i.dispose();
    }
    _headCtl.dispose();
    super.dispose();
  }

  void _done() {
    widget.onChanged();
    if (mounted) setState(() {});
  }

  /// Leave the sheet. Inline trays close through [Inspector.onClose] so the editor route stays put.
  void _dismiss() {
    final close = widget.onClose;
    if (widget.inline) {
      close?.call();
      return;
    }
    Navigator.pop(context);
  }

  bool put(String p, Object? v) {
    final ok = s.set(p, v);
    if (ok) _done();
    return ok;
  }

  int idx(String role) => (doc['blocks'] as List).indexWhere((b) => b['role'] == role);
  Map<String, dynamic>? block(String role) {
    final i = idx(role);
    return i < 0 ? null : (doc['blocks'] as List)[i] as Map<String, dynamic>;
  }

  String text(String role) => (block(role)?['text'] ?? '') as String;
  void setText(String role, String v) {
    final i = idx(role);
    if (i >= 0) {
      if (role == 'masthead') {
        s.beginGroup();
        s.set('/blocks/$i/text', v);
        final next = remapHighlight(highlightOf(s.document), v);
        s.set('/overlay/publisherHighlight', next.active ? next.toJson() : {'indices': <int>[], 'words': <String>[], 'color': next.color, 'style': next.style.id});
        s.endGroup();
        _done();
      } else {
        put('/blocks/$i/text', v);
      }
    }
  }

  Map<String, dynamic> get overlay => doc['overlay'] as Map<String, dynamic>;
  Map<String, dynamic>? get video => doc['video'] as Map<String, dynamic>?;
  String get kind => doc['kind'] as String;
  bool get isVideo => kind == 'video';
  bool get isCard => kind == 'caption-card';
  double scaleOf(String key) => ((overlay[key] as num?) ?? 1).toDouble();

  Widget input(String label, String value, ValueChanged<String> onChanged, {int maxLines = 1, int? maxLength, Key? key}) => Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: TextFormField(
          key: key ?? ValueKey('$label-${s.revision ~/ 100000}'),
          initialValue: value,
          maxLines: maxLines,
          minLines: 1,
          maxLength: maxLength,
          textCapitalization: TextCapitalization.sentences,
          decoration: InputDecoration(labelText: label, counterText: ''),
          onChanged: onChanged,
        ),
      );

  Widget slider(String label, double value, double min, double max, String unit, ValueChanged<double> onChanged) => ProSlider(
        label: label,
        value: value,
        min: min,
        max: max,
        format: (v) => '${v.round()}$unit',
        onStart: s.beginGroup,
        onEnd: s.endGroup,
        onChanged: (v) => onChanged(v.roundToDouble()),
      );

  void setBrandColor(String c) {
    s.beginGroup();
    for (final role in ['masthead', 'footer']) {
      final i = idx(role);
      if (i >= 0) s.set('/blocks/$i/fill', c);
    }
    s.endGroup();
    _done();
  }

  Widget _videoOnly(String what) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 24),
        child: Text('$what belongs to the newsroom video frame. Start a Video post to use it; text cards and photo graphics keep the classic caption card.', style: Pro.caption),
      );

  @override
  Widget build(BuildContext context) {
    if (widget.panel == InspectorPanel.animate) {
      final pane = CaptionAnimatePanel(session: s, onChanged: widget.onChanged);
      return Column(mainAxisSize: widget.inline ? MainAxisSize.max : MainAxisSize.min, children: [
        if (!widget.inline)
          ProSheetHeader(
            title: widget.panel.title,
            trailing: Row(mainAxisSize: MainAxisSize.min, children: [
              ProIconButton(icon: Icons.undo_rounded, tooltip: 'Undo', onTap: s.canUndo ? () { s.undo(); _done(); } : null),
              const SizedBox(width: 8),
              ProIconButton(icon: Icons.redo_rounded, tooltip: 'Redo', onTap: s.canRedo ? () { s.redo(); _done(); } : null),
            ]),
          ),
        if (widget.inline) Expanded(child: pane) else Flexible(child: pane),
      ]);
    }
    final children = switch (widget.panel) {
      InspectorPanel.media => _media(),
      InspectorPanel.text => _text(),
      InspectorPanel.layout => _layout(),
      InspectorPanel.style => _style(),
      InspectorPanel.brand => _brand(),
      InspectorPanel.social => _social(),
      InspectorPanel.scale => _scale(),
      InspectorPanel.animate => const <Widget>[],
    };
    final list = ListView(key: ValueKey('panel-${widget.panel.name}'), shrinkWrap: !widget.inline, padding: const EdgeInsets.only(bottom: 24), children: children);
    return Column(mainAxisSize: widget.inline ? MainAxisSize.max : MainAxisSize.min, children: [
      if (!widget.inline)
        ProSheetHeader(
          title: widget.panel.title,
          trailing: Row(mainAxisSize: MainAxisSize.min, children: [
            ProIconButton(icon: Icons.undo_rounded, tooltip: 'Undo', onTap: s.canUndo ? () { s.undo(); _done(); } : null),
            const SizedBox(width: 8),
            ProIconButton(icon: Icons.redo_rounded, tooltip: 'Redo', onTap: s.canRedo ? () { s.redo(); _done(); } : null),
          ]),
        ),
      if (widget.inline) Expanded(child: list) else Flexible(child: list),
    ]);
  }

  // ---------------------------------------------------------------- Media
  List<Widget> _media() {
    final bg = doc['canvas']['background'] as Map<String, dynamic>;
    return [
      ProSection(first: true, label: isVideo ? 'Video clip' : kind == 'photo-graphic' ? 'Background photo' : 'Text card', child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (isCard)
          const Text('Text cards export as transparent PNGs, ready to drop on any photo or video.', style: Pro.caption)
        else
          FilledButton.icon(
            onPressed: () {
              _dismiss();
              widget.onPickMedia();
            },
            icon: Icon(isVideo ? Icons.video_library_outlined : Icons.photo_library_outlined, size: 18),
            label: Text(isVideo ? 'Choose video' : 'Choose photo'),
          ),
        if (isVideo) const Padding(padding: EdgeInsets.only(top: 10), child: Text('Your video clip stays on this phone. Trim it under the preview; export keeps at most 3:00.', style: Pro.caption)),
      ])),
      if (!isCard)
        ProSection(label: 'Display', child: Wrap(spacing: 8, children: [
          ProPill(label: 'Fill frame', icon: Icons.crop_free, on: (bg['fit'] ?? 'cover') == 'cover', onTap: () => put('/canvas/background/fit', 'cover')),
          ProPill(label: isVideo ? 'Show full video' : 'Show full photo', icon: Icons.fit_screen_outlined, on: bg['fit'] == 'contain', onTap: () => put('/canvas/background/fit', 'contain')),
        ])),
      if (!isCard) BgTransformSection(session: s, onChanged: widget.onChanged, refresh: () { if (mounted) setState(() {}); }, isVideo: isVideo),
      ...wave2cMediaSections(context, s, widget.onChanged, () { if (mounted) setState(() {}); },
          onExportReel: widget.onExportReel == null ? null : () { _dismiss(); widget.onExportReel!(); }),
      if (widget.includeAudio && isVideo && video != null) ...speedAndAudioSections(context, s, widget.onChanged, () { if (mounted) setState(() {}); }),
            if (widget.includeAudio && isVideo && video != null) ...wave2dAudioSections(context, s, widget.onChanged, () { if (mounted) setState(() {}); }, onRecord: widget.onVoiceover),
            if (widget.includeAudio && !isCard) waveformSection(s, widget.onChanged, () { if (mounted) setState(() {}); }, isVideo: isVideo),
      if (kind == 'photo-graphic' && bg['type'] == 'image')
        ProSection(label: 'Photo', child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          ProToggle(label: 'Darken behind caption', value: bg['scrim'] == true, onChanged: (b) => put('/canvas/background/scrim', b)),
          Align(alignment: Alignment.centerLeft, child: OutlinedButton(onPressed: bg['assetId'] == null ? null : () => put('/canvas/background/assetId', null), child: const Text('Remove photo'))),
        ])),
      if (kind == 'photo-graphic') BeforeAfterSection(state: widget.state, session: s, onChanged: widget.onChanged),
      if (!isCard) StickersSection(state: widget.state, session: s, onChanged: widget.onChanged),
      if (!isCard) AnnotationsSection(state: widget.state, session: s, onChanged: () { widget.onChanged(); if (mounted) setState(() {}); }),
      if (kind == 'photo-graphic') _carouselSection(),
    ];
  }

  Widget _carouselSection() {
    final id = doc['id'] as String;
    final c = widget.state.carouselFor(id);
    return ProSection(
      label: 'Carousel',
      trailing: Text(c == null ? 'Off' : '${c.slides.length} slides', style: Pro.mono.copyWith(fontSize: 11)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const Text('2 to 10 slides that share this brand kit, card style, colors, fonts and socials. Each slide keeps its own photo, headline, quote and stickers.', style: Pro.caption),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerLeft,
          child: c == null
              ? FilledButton.icon(key: const ValueKey('make-carousel'), onPressed: () { widget.state.makeCarousel(id); _done(); }, icon: const Icon(Icons.view_carousel_outlined, size: 18), label: const Text('Make carousel'))
              : OutlinedButton(key: const ValueKey('end-carousel'), onPressed: () { widget.state.dissolveCarousel(id); _done(); }, child: const Text('End carousel (keep slides as projects)')),
        ),
      ]),
    );
  }


  // ---------------------------------------------------------------- v2.2.0 Tweet content (saved tweet, edited in place)
  XTweetSnapshot? get _tweet => widget.state.xTweets.load('${doc['id']}');
  TextEditingController? _tweetCtlOrNull;
  TextEditingController get _tweetCtl => _tweetCtlOrNull ??= TextEditingController(text: _tweet?.text ?? '');
  int? _tweetHl;
  Timer? _tweetDebounce;
  bool _tweetBusy = false, _tweetAgain = false;
  Future<void>? _tweetImgs;
  ui.Image? _twAvatar, _twQAvatar, _twQMedia;
  List<ui.Image> _twMedia = const [];
  String? _tweetNote;

  Future<void> _loadTweetImages(XTweetSnapshot t) => _tweetImgs ??= () async {
        try {
          _twAvatar = await fetchAvatar(t.avatarUrl);
          if (t.mode == XCardMode.tweetBox && t.style.showMedia && t.media.isNotEmpty) _twMedia = await fetchTweetMediaImages(t.media);
          final q = t.showQuoted ? t.quoted : null;
          if (q != null) {
            _twQAvatar = await fetchAvatar(q.avatarUrl);
            if (q.mediaUrl != null) _twQMedia = (await fetchTweetMediaImages([q.mediaUrl!])).firstOrNull;
          }
        } on Object {
          // the card still renders (initial avatar, no photos)
        }
      }();

  void _tweetChanged({bool now = false}) {
    _tweetDebounce?.cancel();
    if (now) {
      _applyTweetText();
    } else {
      _tweetDebounce = Timer(const Duration(milliseconds: 500), _applyTweetText);
    }
  }

  /// Re-renders the project's tweet card / bar (or rewrites the tweet headline) from the edited text + highlight colour, IN PLACE:
  /// the card keeps its size and position, the saved tweet (XProjectStore) is updated, no new project is made.
  Future<void> _applyTweetText() async {
    if (_tweetBusy) {
      _tweetAgain = true;
      return;
    }
    final snap = _tweet;
    if (snap == null) return;
    final ss = s;
    _tweetBusy = true;
    try {
      final style = snap.style.copyWith(highlightColor: _tweetHl ?? snap.style.highlightColor);
      final next = XTweetSnapshot.fromJson({...snap.toJson(), 'text': _tweetCtl.text, 'style': style.toJson()})!;
      final p = next.toPost();
      ({String path, int width, int height})? quote;
      if (snap.mode == XCardMode.tweetBox || snap.keepBar) {
        await _loadTweetImages(snap);
        final dir = Directory('${widget.state.xTweets.directory?.path ?? Directory.systemTemp.path}/cards')..createSync(recursive: true);
        final out = '${dir.path}/tweet_${DateTime.now().microsecondsSinceEpoch}.png';
        if (snap.mode == XCardMode.tweetBox) {
          final r = await XQuoteCardPainter(p, dark: next.dark, avatar: _twAvatar, style: style, media: _twMedia, quotedAvatar: _twQAvatar, quotedMedia: _twQMedia).toPng();
          await File(out).writeAsBytes(r.png, flush: true);
          quote = (path: out, width: r.width, height: r.height);
        } else {
          quote = await renderTweetBarPng(p, outPath: out, dark: next.dark, style: style, avatar: _twAvatar, quotedAvatar: _twQAvatar, quotedMedia: _twQMedia);
        }
      }
      if (!mounted || !identical(widget.session, ss)) return;
      final err = widget.state.applyTweetEdit(ss, XLinkResult(
        mode: snap.mode,
        quote: quote,
        title: quote != null ? '' : stripTrailingTcoLinks(p.text),
        credit: xCreditJson(p, url: snap.url.isEmpty ? null : snap.url),
        clearHeadline: quote != null,
        post: p,
        tweet: next,
      ));
      if (quote == null) {
        _headCtl.text = text('headline');
        _headlineNonce++;
      }
      _tweetNote = err == null ? 'Tweet card updated' : 'Could not update: $err';
      _done();
    } on Object catch (e) {
      _tweetNote = 'Could not update the tweet: $e';
      if (mounted) setState(() {});
    } finally {
      _tweetBusy = false;
      if (_tweetAgain && mounted) {
        _tweetAgain = false;
        _applyTweetText();
      }
    }
  }

  Future<void> _editFullTweet() async {
    final saved = _tweet;
    if (saved == null) return;
    final ss = s;
    final r = await Navigator.of(context).push<XLinkResult>(MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => XLinkScreen(outPath: () => _newAssetPath('quote_x'), initial: saved),
    ));
    if (r == null || !mounted || !identical(widget.session, ss)) return;
    final err = widget.state.applyTweetEdit(ss, r);
    _tweetCtl.text = _tweet?.text ?? _tweetCtl.text;
    _tweetHl = null;
    _tweetImgs = null;
    _headCtl.text = text('headline');
    _headlineNonce++;
    _tweetNote = err == null ? 'Tweet updated' : 'Could not update the tweet: $err';
    _done();
  }

  Widget _tweetSection(XTweetSnapshot t) {
    final hl = _tweetHl ?? t.style.highlightColor;
    return ProSection(
      key: const ValueKey('tweet-content-section'),
      first: true,
      label: 'Tweet content',
      trailing: Text('@${t.handle}', style: Pro.caption),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        TextField(
          key: const ValueKey('tweet-content-text'),
          controller: _tweetCtl,
          minLines: 2,
          maxLines: 8,
          textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(labelText: 'Tweet text', alignLabelWithHint: true),
          onChanged: (_) => _tweetChanged(),
        ),
        const SizedBox(height: 8),
        Row(children: [
          OutlinedButton.icon(
            key: const ValueKey('tweet-highlight-selection'),
            onPressed: () {
              final next = toggleHighlight(_tweetCtl.value);
              if (next.text == _tweetCtl.text && next.selection == _tweetCtl.selection) return;
              _tweetCtl.value = next;
              HapticFeedback.selectionClick();
              _tweetChanged(now: true);
            },
            icon: const Icon(Icons.highlight_rounded, size: 18),
            label: const Text('Highlight selection'),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Wrap(spacing: 6, runSpacing: 6, children: [
              for (var i = 0; i < TweetStyle.highlightColors.length; i++)
                GestureDetector(
                  key: ValueKey('tweet-hl-color-$i'),
                  onTap: () {
                    setState(() => _tweetHl = TweetStyle.highlightColors[i]);
                    _tweetChanged(now: true);
                  },
                  child: Container(
                    width: 24,
                    height: 24,
                    decoration: BoxDecoration(
                      color: Color(TweetStyle.highlightColors[i]),
                      shape: BoxShape.circle,
                      border: Border.all(color: hl == TweetStyle.highlightColors[i] ? const Color(0xFF4F8CFF) : Colors.white24, width: hl == TweetStyle.highlightColors[i] ? 3 : 1),
                    ),
                  ),
                ),
              if (EyedropperSource.current != null)
                EyedropperButton(size: 24, onPick: (hex) {
                  setState(() => _tweetHl = 0xFF000000 | int.parse(hex.substring(1), radix: 16));
                  _tweetChanged(now: true);
                }),
            ]),
          ),
        ]),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            key: const ValueKey('tweet-edit-full'),
            onPressed: _editFullTweet,
            icon: const Icon(Icons.edit_note_rounded, size: 18),
            label: const Text('Edit full tweet (author, counts, theme)'),
          ),
        ),
        if (_tweetNote != null) Text(_tweetNote!, key: const ValueKey('tweet-content-note'), style: Pro.caption),
      ]),
    );
  }

  // ---------------------------------------------------------------- Text (Screen 4)
  List<Widget> _text() {
    final head = block('headline');
    final target = block(_fontTarget) ?? head;
    final targetIdx = idx(block(_fontTarget) == null ? 'headline' : _fontTarget);
    final headRange = isCard ? (26.0, 80.0) : (32.0, 108.0);
    final pubRange = isCard ? (36.0, 96.0) : (44.0, 132.0);
    const weights = [(400, 'Regular'), (500, 'Medium'), (700, 'Bold'), (800, 'Black')];
    final tweet = _tweet;
    return [
      if (tweet != null) _tweetSection(tweet),
      ProSection(
        first: tweet == null,
        label: 'Headline',
        trailing: text('headline').isEmpty
            ? null
            : TextButton(
                key: const ValueKey('clear-headline'),
                onPressed: () {
                  HapticFeedback.selectionClick();
                  setText('headline', '');
                  _headCtl.text = '';
                  setState(() => _headlineNonce++);
                },
                child: const Text('Clear'),
              ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: TextField(
              key: ValueKey('insp-headline-$_headlineNonce'),
              controller: _headCtl,
              maxLines: 4,
              minLines: 1,
              maxLength: 2000,
              textCapitalization: TextCapitalization.sentences,
              decoration: InputDecoration(labelText: _hasQuote ? 'Headline (optional with a quote image)' : 'Headline', counterText: ''),
              onChanged: (t) => setText('headline', t),
            ),
          ),
          _highlightBar(),
          HeadlineTools(controller: _headCtl, onApply: (t) => setText('headline', t)),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              key: const ValueKey('credit-import'),
              onPressed: () async {
                final r = await showPostImportSheet(context, applyToCurrent: true);
                if (r == null || !mounted) return;
                commitPostImport(widget.state, r, applyToCurrent: r.video == null);
                _headCtl.text = text('headline');
                setState(() => _headlineNonce++);
                widget.onChanged();
              },
              icon: const Icon(Icons.link_rounded, size: 18),
              label: const Text('Import from link'),
            ),
          ),
        ]),
      ),
      _pillSection(),
      if ((isVideo && video != null) || kind == 'photo-graphic') _quoteSection(),
      if (isVideo && video != null && widget.onGraphics != null)
        ProSection(
          label: 'News graphics',
          trailing: Text('Ticker ${TickerSettings.fromJson(video!['ticker']).enabled ? 'On' : 'Off'} · ${lowerThirdsOf(video!).length} speakers', style: Pro.mono.copyWith(fontSize: 11)),
          child: Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              key: const ValueKey('open-graphics'),
              onPressed: () {
                _dismiss();
                widget.onGraphics!();
              },
              icon: const Icon(Icons.view_stream_outlined, size: 18),
              label: const Text('Ticker & lower-thirds'),
            ),
          ),
        ),
      if (isVideo && video != null && widget.onSubtitles != null)
        ProSection(
          label: 'Subtitles',
          trailing: Text('${(video!['subtitles'] as List?)?.length ?? 0} cues · ${video!['subtitlesEnabled'] == true ? 'On' : 'Off'}', style: Pro.mono.copyWith(fontSize: 11)),
          child: Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              key: const ValueKey('open-subtitles'),
              onPressed: () {
                _dismiss();
                widget.onSubtitles!();
              },
              icon: const Icon(Icons.closed_caption_outlined, size: 18),
              label: const Text('Timed subtitles'),
            ),
          ),
        ),
      ProSection(label: 'Subtitle', child: Column(children: [
        input('Publication / kicker', text('masthead'), (t) => setText('masthead', t), maxLength: 80),
        ProToggle(label: 'Show footer', value: doc['showFooter'] != false, onChanged: (b) => put('/showFooter', b)),
        if (doc['showFooter'] != false) input('Footer', text('footer'), (t) => setText('footer', t), maxLength: 140),
        if (!isCard && block('tagline') != null) input('Bottom line', text('tagline'), (t) => setText('tagline', t), maxLength: 180),
      ])),
      ProSection(
        label: 'Typeface',
        trailing: Text(fontChoices().firstWhere((f) => f.token == target?['font']['family'], orElse: () => allFonts.first).label),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          SegmentedButton<String>(
            showSelectedIcon: false,
            segments: [
              const ButtonSegment(value: 'headline', label: Text('Headline')),
              if (block('masthead') != null) const ButtonSegment(value: 'masthead', label: Text('Publication')),
              if (block('footer') != null && doc['showFooter'] != false) const ButtonSegment(value: 'footer', label: Text('Footer')),
            ],
            selected: {_fontTarget},
            onSelectionChanged: (v) => setState(() => _fontTarget = v.first),
          ),
          const SizedBox(height: 12),
          ValueListenableBuilder<List<CustomFont>>(
            valueListenable: customFonts,
            builder: (context, custom, _) {
              final fonts = fontChoices(custom);
              return SizedBox(
                height: 40,
                child: ListView.separated(
                  key: const ValueKey('font-chips'),
                  scrollDirection: Axis.horizontal,
                  itemCount: fonts.length + 1,
                  separatorBuilder: (_, i) => const SizedBox(width: 8),
                  itemBuilder: (_, i) {
                    if (i == fonts.length) {
                      return ActionChip(
                        key: const ValueKey('import-font'),
                        avatar: const Icon(Icons.add_rounded, size: 16),
                        label: const Text('Import .ttf/.otf'),
                        onPressed: () async {
                          final f = await importCustomFont(context, widget.state.engine);
                          if (f != null) put('/blocks/$targetIdx/font/family', f.token);
                        },
                      );
                    }
                    final f = fonts[i];
                    final c = custom.where((x) => x.token == f.token).firstOrNull;
                    return GestureDetector(
                      onLongPress: c == null ? null : () async { await deleteCustomFont(context, widget.state.engine, c); if (mounted) setState(() {}); },
                      child: ProPill(label: f.label, on: target?['font']['family'] == f.token, onTap: () => put('/blocks/$targetIdx/font/family', f.token)),
                    );
                  },
                ),
              );
            },
          ),
          if (customFonts.value.isNotEmpty) const Padding(padding: EdgeInsets.only(top: 6), child: Text('Long-press an imported font to delete it.', style: Pro.caption)),
        ]),
      ),
      if (head != null)
        ProSection(label: 'Alignment & weight', child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          SegmentedButton<String>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: 'left', icon: Icon(Icons.format_align_left, size: 18)),
              ButtonSegment(value: 'center', icon: Icon(Icons.format_align_center, size: 18)),
              ButtonSegment(value: 'right', icon: Icon(Icons.format_align_right, size: 18)),
            ],
            selected: {head['align'] as String? ?? 'left'},
            onSelectionChanged: (v) => put('/blocks/${idx('headline')}/align', v.first),
          ),
          const SizedBox(height: 10),
          SegmentedButton<int>(
            showSelectedIcon: false,
            segments: [for (final (w, l) in weights) ButtonSegment(value: w, label: Text(l))],
            selected: {weights.any((w) => w.$1 == head['font']['weight']) ? head['font']['weight'] as int : 700},
            onSelectionChanged: (v) => put('/blocks/${idx('headline')}/font/weight', v.first),
          ),
        ])),
      ProSection(label: 'Size & spacing', child: Column(children: [
        if (head != null && head['font']['size'] is num)
          slider('Headline size', (head['font']['size'] as num).toDouble(), headRange.$1, headRange.$2, ' px', (p) => put('/blocks/${idx('headline')}/font/size', p)),
        if (head != null)
          slider('Line height', (((head['font']['leading'] as num?) ?? 1.16).toDouble() * 100), 90, 160, '%', (p) => put('/blocks/${idx('headline')}/font/leading', p / 100)),
        if (block('masthead') case final mast? when mast['font']['size'] is num)
          slider('Publication size', (mast['font']['size'] as num).toDouble(), pubRange.$1, pubRange.$2, ' px', (p) => put('/blocks/${idx('masthead')}/font/size', p)),
        slider('Caption scale', scaleOf('captionScale') * 100, 45, 125, '%', (p) => put('/overlay/captionScale', p / 100)),
        slider('Publisher scale', scaleOf('publisherScale') * 100, 50, 130, '%', (p) => put('/overlay/publisherScale', p / 100)),
        slider('Headline scale', scaleOf('headlineScale') * 100, 50, 130, '%', (p) => put('/overlay/headlineScale', p / 100)),
        slider('Footer scale', scaleOf('footerScale') * 100, 50, 130, '%', (p) => put('/overlay/footerScale', p / 100)),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            onPressed: () {
              s.beginGroup();
              for (final k in ['captionScale', 'publisherScale', 'headlineScale', 'footerScale']) {
                s.set('/overlay/$k', 1.0);
              }
              s.endGroup();
              _done();
            },
            child: const Text('Reset sizes'),
          ),
        ),
      ])),
    ];
  }

  // ---------------------------------------------------------------- Scale & Date (Caption hub)
  List<Widget> _scale() {
    final head = block('headline');
    final headRange = isCard ? (26.0, 80.0) : (32.0, 108.0);
    final pubRange = isCard ? (36.0, 96.0) : (44.0, 132.0);
    return [
      ProSection(first: true, label: 'Card & text scale', child: Column(children: [
        slider('Caption scale', scaleOf('captionScale') * 100, 45, 125, '%', (p) => put('/overlay/captionScale', p / 100)),
        slider('Publisher scale', scaleOf('publisherScale') * 100, 50, 130, '%', (p) => put('/overlay/publisherScale', p / 100)),
        slider('Headline scale', scaleOf('headlineScale') * 100, 50, 130, '%', (p) => put('/overlay/headlineScale', p / 100)),
        if (head != null && head['font']['size'] is num)
          slider('Headline size', (head['font']['size'] as num).toDouble(), headRange.$1, headRange.$2, ' px', (p) => put('/blocks/${idx('headline')}/font/size', p)),
        if (block('masthead') case final mast? when mast['font']['size'] is num)
          slider('Publication size', (mast['font']['size'] as num).toDouble(), pubRange.$1, pubRange.$2, ' px', (p) => put('/blocks/${idx('masthead')}/font/size', p)),
      ])),
      if (!isCard)
        ProSection(label: 'Caption placement', child: Column(children: [
          slider('Caption width', ((overlay['widthPercent'] as num?) ?? 92).toDouble(), 40, 100, '%', (p) => put('/overlay/widthPercent', p.round())),
          slider('Caption position', ((overlay['topPercent'] as num?) ?? 60).toDouble(), isVideo ? 8 : 2, isVideo ? 78 : 45, '%', (p) => put('/overlay/topPercent', p.round())),
        ])),
      if (isVideo && video != null) ..._dateBadgeSection(),
    ];
  }

  List<Widget> _dateBadgeSection() {
    final v = video!;
    final date = DateTime.tryParse('${v['date'] ?? ''}') ?? DateTime.now();
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    final shown = v['autoDate'] != false ? DateTime.now() : date;
    return [
      ProSection(label: 'Date badge', trailing: Switch(value: v['showDate'] == true, onChanged: (b) => put('/video/showDate', b)), child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        ProToggle(key: const ValueKey('auto-date-toggle'), label: 'Automatic date (today)', value: v['autoDate'] != false, onChanged: (b) => put('/video/autoDate', b)),
        const SizedBox(height: 8),
        Text('${shown.day} ${months[shown.month - 1]} ${shown.year}', style: Pro.bodyStrong),
      ])),
    ];
  }

  // ---------------------------------------------------------------- Layout
  List<Widget> _layout() => [
        ProSection(first: true, label: 'Name', child: input('Design name', doc['name'] as String, (t) => put('/name', t), maxLength: 80)),
        if (isCard)
          ProSection(label: 'Card width', trailing: Text('${doc['canvas']['width']} px'), child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Wrap(spacing: 8, children: [for (final (label, w) in cardWidths) ProPill(label: label, on: doc['canvas']['width'] == w, onTap: () => put('/canvas/width', w))]),
            slider('Width', ((doc['canvas']['width'] as num?) ?? 1000).toDouble(), 640, 1080, ' px', (w) => put('/canvas/width', w.round())),
          ]))
        else ...[
          ProSection(label: 'Aspect ratio', trailing: Text('${doc['canvas']['aspectRatio'] ?? '9/16'}'.replaceAll('/', ':')), child: Wrap(spacing: 8, runSpacing: 8, children: [
            for (final a in (isVideo ? videoAspects : photoAspects))
              ProPill(label: a.$1.replaceAll('/', ':'), on: doc['canvas']['aspectRatio'] == a.$1, onTap: () => setAspect(a.$1)),
          ])),
          ProSection(label: 'Caption placement', child: Column(children: [
            slider('Caption width', ((overlay['widthPercent'] as num?) ?? 92).toDouble(), 40, 100, '%', (p) => put('/overlay/widthPercent', p.round())),
            slider('Caption position', ((overlay['topPercent'] as num?) ?? 60).toDouble(), isVideo ? 8 : 2, isVideo ? 78 : 45, '%', (p) => put('/overlay/topPercent', p.round())),
            Row(children: [
              TextButton(
                key: const ValueKey('reset-position'),
                onPressed: () {
                  final p = defaultCaptionPosition(doc, s.layout());
                  s.beginGroup();
                  s.set(p.px, p.x);
                  s.set(p.py, p.y);
                  s.endGroup();
                  _done();
                },
                child: const Text('Reset position'),
              ),
              TextButton(
                key: const ValueKey('center-caption'),
                onPressed: () {
                  s.set(isVideo ? '/video/captionX' : '/overlay/centerX', 0.5);
                  _done();
                },
                child: const Text('Center horizontally'),
              ),
            ]),
            const Padding(
              padding: EdgeInsets.only(top: 2),
              child: Align(alignment: Alignment.centerLeft, child: Text('Drag the caption anywhere on the canvas. Double-tap it to reset.', style: Pro.caption)),
            ),
          ])),
        ],
        if (!isCard)
          ProSection(
            label: 'Safe zones',
            trailing: const Text('Preview only'),
            child: ValueListenableBuilder<SafeZoneMode>(
              valueListenable: safeZoneMode,
              builder: (context, mode, _) => Wrap(spacing: 8, runSpacing: 8, children: [
                for (final m in SafeZoneMode.values)
                  ProPill(key: ValueKey('safe-${m.name}'), label: m.label, on: mode == m, onTap: () => safeZoneMode.value = m),
              ]),
            ),
          ),
        ProSection(label: 'Corners', child: slider('Radius', ((overlay['radius'] as num?) ?? 0).toDouble(), 0, 36, ' px', (p) => put('/overlay/radius', p.round()))),
      ];

  void setAspect(String a) {
    s.beginGroup();
    s.set('/canvas/aspectRatio', a);
    s.set('/canvas/height', heightForAspect(a));
    s.endGroup();
    _done();
  }

  // ---------------------------------------------------------------- Style (Screen 5, top)
  List<Widget> _style() {
    final v = video;
    final mast = block('masthead');
    final frame = cardStyleOf(doc);
    return [
      ProSection(
        first: true,
        label: 'Frame style',
        trailing: Text(frameStyles.firstWhere((f) => f.$1 == frame, orElse: () => frameStyles.first).$2, style: Pro.mono.copyWith(color: Pro.accent)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          for (var r = 0; r < frameStyles.length; r += 3)
            Padding(
              padding: EdgeInsets.only(top: r == 0 ? 0 : 10),
              child: Row(children: [
                for (final (id, label, sub) in frameStyles.skip(r).take(3)) ...[
                  Expanded(
                    child: FrameTile(
                      key: ValueKey('frame-$id'),
                      id: id,
                      label: label,
                      subtitle: sub,
                      on: frame == id,
                      onTap: isCard
                          ? null
                          : () {
                              final (p, v) = cardStylePatch(doc, id, QuoteEdit.defaultCard);
                              put(p, v);
                            },
                    ),
                  ),
                  if (id != frameStyles.skip(r).take(3).last.$1) const SizedBox(width: 10),
                ],
              ]),
            ),
          if (isCard) const Padding(padding: EdgeInsets.only(top: 10), child: Text('Text cards keep your original Newsroom caption card. Card styles apply to photo graphics and video posts.', style: Pro.caption)),
        ]),
      ),
      ProSection(label: 'Accent divider', trailing: Text('${mast?['fill'] ?? '#0750ad'}'.toUpperCase()), child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        ProSwatches(colors: [...accentColors, ...palettes.map((p) => p.$2).where((c) => !accentColors.contains(c))], current: '${mast?['fill'] ?? '#0750ad'}', onPick: setBrandColor),
        const SizedBox(height: 12),
        input('Hex colour', (mast?['fill'] ?? '#0750ad') as String, (t) {
          if (RegExp(r'^#[0-9a-fA-F]{6}$').hasMatch(t)) setBrandColor(t.toLowerCase());
        }, maxLength: 7),
      ])),
      if (!isCard)
        ProSection(
          label: 'Match media colors',
          trailing: _paletteBusy ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : null,
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                key: const ValueKey('match-media-colors'),
                onPressed: _paletteBusy ? null : _matchMediaColors,
                icon: const Icon(Icons.colorize_rounded, size: 18),
                label: Text(isVideo ? 'Match video colors' : 'Match photo colors'),
              ),
            ),
            if (_palette.isNotEmpty) ...[
              const SizedBox(height: 10),
              ProSwatches(key: const ValueKey('media-palette'), colors: _palette, current: '${mast?['fill'] ?? ''}', onPick: _applyMediaColor),
              const Padding(padding: EdgeInsets.only(top: 6), child: Text('Tap a swatch to apply it to the accent divider and date badge.', style: Pro.caption)),
            ],
            if (_paletteNote != null) Padding(padding: const EdgeInsets.only(top: 6), child: Text(_paletteNote!, style: Pro.caption)),
          ]),
        ),
      if (isVideo && v != null) CardEntranceSection(session: s, onChanged: widget.onChanged),
      if (isVideo && v != null)
        ProSection(label: 'Frame', child: Column(children: [
          ProToggle(label: 'Newsroom frame lines', value: v['showFrame'] == true, onChanged: (b) => put('/video/showFrame', b)),
          slider('Shade', ((v['gradient'] as num?) ?? 0).toDouble(), 0, 100, '%', (p) => put('/video/gradient', p.round())),
        ])),
      ProSection(label: 'Design', child: Wrap(spacing: 8, runSpacing: 8, children: [
        OutlinedButton(key: const ValueKey('reset-design'), onPressed: _resetDesign, child: const Text('Reset design')),
        OutlinedButton(onPressed: () => setText('headline', ''), child: const Text('Clear headline')),
      ])),
    ];
  }

  /// Corner watermark (C++ renderer: preview, PNG and MP4 alike).
  Widget _watermark() {
    final c = CardEdit.card(doc);
    final on = c['watermarkEnabled'] == true;
    void upd(Map<String, Object?> ch) { if (CardEdit.update(s, ch)) _done(); }
    return ProSection(
      label: 'Watermark',
      trailing: Switch(key: const ValueKey('watermark-toggle'), value: on, onChanged: (b) {
        final text = '${c['watermarkText'] ?? ''}'.trim();
        final fallback = (video?['brandName'] as String?) ?? '${doc['name']}';
        upd({'watermarkEnabled': b, if (b && text.isEmpty) 'watermarkText': fallback.isEmpty ? 'Chameleon' : fallback});
      }),
      child: !on
          ? Text('Subtle corner text on every export', style: Pro.caption)
          : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              TextFormField(
                key: const ValueKey('watermark-text'),
                initialValue: '${c['watermarkText'] ?? ''}',
                maxLength: 40,
                decoration: const InputDecoration(hintText: '@yourpage', counterText: ''),
                onChanged: (t) => upd({'watermarkText': t}),
              ),
              const SizedBox(height: 10),
              Wrap(spacing: 8, runSpacing: 8, children: [
                for (final k in const [('top-left', 'Top left'), ('top-right', 'Top right'), ('bottom-left', 'Bottom left'), ('bottom-right', 'Bottom right')])
                  ProPill(key: ValueKey('wm-${k.$1}'), dense: true, label: k.$2, on: c['watermarkCorner'] == k.$1, onTap: () => upd({'watermarkCorner': k.$1})),
              ]),
              ProSlider(
                label: 'Opacity',
                value: ((c['watermarkOpacity'] as num?) ?? 0.35).toDouble().clamp(0.15, 0.8),
                min: 0.15,
                max: 0.8,
                format: (x) => '${(x * 100).round()}%',
                onChanged: (x) => upd({'watermarkOpacity': double.parse(x.toStringAsFixed(2))}),
              ),
            ]),
    );
  }

  // ---------------------------------------------------------------- Brand (Screen 5, middle)
  List<Widget> _brand() {
    final v = video;
    if (!isVideo || v == null) return [_brandKitsBar(), _watermark(), _videoOnly('Brand logo and date badge')];
    final date = DateTime.tryParse('${v['date'] ?? ''}') ?? DateTime.now();
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    final shown = v['autoDate'] != false ? DateTime.now() : date;
    final logo = _logoPath();
    final brandName = '${v['brandName'] ?? ''}';
    return [
      _brandKitsBar(),
      _watermark(),
      ProSection(label: 'Date badge', trailing: Switch(value: v['showDate'] == true, onChanged: (b) => put('/video/showDate', b)), child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        ProCard(
          color: Pro.control,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          onTap: () async {
            final picked = await showDatePicker(context: context, initialDate: shown, firstDate: DateTime(2000), lastDate: DateTime(2100));
            if (picked == null) return;
            s.beginGroup();
            s.set('/video/autoDate', false);
            s.set('/video/date', '${picked.year.toString().padLeft(4, '0')}-${picked.month.toString().padLeft(2, '0')}-${picked.day.toString().padLeft(2, '0')}');
            s.endGroup();
            _done();
          },
          child: Row(children: [
            const Icon(Icons.calendar_today_outlined, size: 18, color: Pro.text2),
            const SizedBox(width: 12),
            Expanded(child: Text('${shown.day} ${months[shown.month - 1]} ${shown.year}', style: Pro.bodyStrong.copyWith(fontFeatures: Pro.tabular))),
            const Icon(Icons.chevron_right, size: 18, color: Pro.text2),
          ]),
        ),
        ProToggle(label: 'Automatic date (today)', value: v['autoDate'] != false, onChanged: (b) => put('/video/autoDate', b)),
        const SizedBox(height: 6),
        const Text('Badge strip', style: Pro.caption),
        const SizedBox(height: 8),
        ProSwatches(colors: badgeColors, current: '${v['dateStrip'] ?? ''}', onPick: (c) => put('/video/dateStrip', c)),
        const SizedBox(height: 12),
        const Text('Badge text', style: Pro.caption),
        const SizedBox(height: 8),
        ProSwatches(colors: badgeColors, current: '${v['dateInk'] ?? ''}', onPick: (c) => put('/video/dateInk', c)),
      ])),
      ProSection(label: 'Brand logo', trailing: const Text('PNG / JPG'), child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Expanded(
            child: Material(
              color: Pro.control,
              shape: RoundedRectangleBorder(borderRadius: Pro.r12, side: Pro.hairline),
              child: InkWell(
                key: const ValueKey('choose-logo'),
                borderRadius: Pro.r12,
                onTap: _pickLogo,
                child: SizedBox(
                  height: 56,
                  child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                    const Icon(Icons.file_upload_outlined, size: 18, color: Pro.text2),
                    const SizedBox(width: 8),
                    Text(v['logoAssetId'] == null ? 'Upload logo' : 'Replace logo', style: Pro.body.copyWith(color: Pro.text2)),
                  ]),
                ),
              ),
            ),
          ),
          const SizedBox(width: 10),
          Container(
            width: 56,
            height: 56,
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(color: Pro.control, borderRadius: Pro.r12, border: Pro.hairlineBox),
            alignment: Alignment.center,
            child: logo != null
                ? Image.file(File(logo), width: 56, height: 56, fit: BoxFit.cover)
                : Text(brandName.isEmpty ? 'C' : brandName.characters.first.toUpperCase(), style: Pro.title),
          ),
        ]),
        if (v['logoAssetId'] != null)
          Align(alignment: Alignment.centerLeft, child: TextButton(onPressed: () { HapticFeedback.selectionClick(); put('/video/logoAssetId', null); }, child: const Text('Remove logo'))),
        const SizedBox(height: 6),
        ProToggle(label: 'Brand mark', subtitle: 'Without a logo the mark shows its first letter', value: v['showBrand'] == true, onChanged: (b) => put('/video/showBrand', b)),
        input('Brand name', brandName, (t) => put('/video/brandName', t), maxLength: 40),
      ])),
      ProSection(label: 'Footer mark', child: Column(children: [
        ProToggle(label: 'Show footer handle', value: v['showBug'] == true, onChanged: (b) => put('/video/showBug', b)),
        input('Footer mark', '${v['footerText'] ?? ''}', (t) => put('/video/footerText', t), maxLength: 40),
      ])),
      ..._social(),
    ];
  }

  // ---------------------------------------------------------------- Social (Screen 5, bottom)
  List<Widget> _social() {
    final v = video;
    if (!isVideo || v == null) return [_videoOnly('Social marks')];
    final on = socials.where((x) => (v['socials'] as Map?)?[x.$1] == true).length;
    const order = ['instagram', 'x', 'tiktok', 'youtube', 'facebook', 'whatsapp'];
    final list = [...socials]..sort((a, b) => order.indexOf(a.$1).compareTo(order.indexOf(b.$1)));
    return [
      ProSection(first: true, label: 'Social marks', trailing: Text('$on active'), child: Column(children: [
        for (final (id, label) in list)
          ProToggle(
            key: ValueKey('social-$id'),
            leading: ClipRRect(borderRadius: BorderRadius.circular(6), child: SocialBadge(id: id, size: 26)),
            label: label,
            value: (v['socials'] as Map?)?[id] == true,
            onChanged: (b) => put('/video/socials/$id', b),
          ),
      ])),
    ];
  }

  bool get _hasQuote => QuoteEdit.quoteId(doc) != null;

  String? _quotePath() {
    final id = QuoteEdit.quoteId(doc);
    if (id == null) return null;
    final p = widget.state.engine.getPref('asset:$id');
    return p is String && File(p).existsSync() ? p : null;
  }

  /// "Headline quote image": a screenshot (e.g. an X post) placed inside the caption card, aspect-fit by the C++ core.
  Widget _quoteSection() {
    final path = _quotePath();
    final scale = QuoteEdit.quoteScale(doc);
    return ProSection(
      label: 'Headline quote image',
      trailing: const Text('PNG / JPG'),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (!_hasQuote)
          Material(
            color: Pro.control,
            shape: RoundedRectangleBorder(borderRadius: Pro.r12, side: Pro.hairline),
            child: InkWell(
              key: const ValueKey('choose-quote'),
              borderRadius: Pro.r12,
              onTap: _pickQuote,
              child: SizedBox(
                height: 64,
                child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                  if (_quoteBusy)
                    const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                  else
                    const Icon(Icons.format_quote_rounded, size: 20, color: Pro.text2),
                  const SizedBox(width: 8),
                  Text(_quoteBusy ? 'Adding screenshot...' : 'Add a quote screenshot', style: Pro.body.copyWith(color: Pro.text2)),
                ]),
              ),
            ),
          ),
        if (!_hasQuote)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: OutlinedButton.icon(
              key: const ValueKey('paste-x-link'),
              onPressed: _quoteBusy ? null : _pasteXLink,
              icon: const Icon(Icons.link_rounded, size: 18),
              label: const Text('Paste X link'),
            ),
          )
        else ...[
          Container(
            key: const ValueKey('quote-thumb'),
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(color: Colors.black, borderRadius: Pro.r12, border: Pro.hairlineBox),
            constraints: const BoxConstraints(maxHeight: 140),
            alignment: Alignment.center,
            child: path != null
                ? Image.file(File(path), fit: BoxFit.contain, filterQuality: FilterQuality.high)
                : const Padding(padding: EdgeInsets.all(18), child: Text('Image not on this phone yet', style: Pro.caption)),
          ),
          const SizedBox(height: 8),
          Row(children: [
            Expanded(child: OutlinedButton.icon(key: const ValueKey('replace-quote'), onPressed: _pickQuote, icon: const Icon(Icons.swap_horiz_rounded, size: 18), label: const Text('Replace'))),
            const SizedBox(width: 8),
            Expanded(child: OutlinedButton.icon(key: const ValueKey('crop-quote'), onPressed: path == null || _quoteBusy ? null : _cropQuote, icon: const Icon(Icons.crop_rounded, size: 18), label: const Text('Crop'))),
            const SizedBox(width: 8),
            Expanded(
              child: OutlinedButton.icon(
                key: const ValueKey('remove-quote'),
                onPressed: () {
                  HapticFeedback.selectionClick();
                  QuoteEdit.clear(s);
                  _quoteError = null;
                  _done();
                },
                icon: const Icon(Icons.delete_outline_rounded, size: 18),
                label: const Text('Remove'),
              ),
            ),
          ]),
          slider('Quote width', scale * 100, 60, 100, '%', (p) {
            if (QuoteEdit.setScale(s, p / 100)) _done();
          }),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(key: const ValueKey('paste-x-link-2'), onPressed: _quoteBusy ? null : _pasteXLink, icon: const Icon(Icons.link_rounded, size: 18), label: const Text('Replace with X link')),
          ),
          const Padding(
            padding: EdgeInsets.only(top: 6),
            child: Text('Fits inside the card without cropping. Clear the headline to use the screenshot as the headline.', style: Pro.caption),
          ),
        ],
        if (_quoteError != null)
          Padding(
            key: const ValueKey('quote-error'),
            padding: const EdgeInsets.only(top: 8),
            child: Text(_quoteError!, style: Pro.caption.copyWith(color: const Color(0xFFFF6B6B))),
          ),
      ]),
    );
  }

  /// Error shown inside the sheet: a SnackBar would sit on the editor Scaffold behind this modal sheet.
  String? _quoteError;
  bool _quoteBusy = false;

  Future<void> _pickQuote() async {
    if (_quoteBusy) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    setState(() {
      _quoteBusy = true;
      _quoteError = null;
    });
    String? error;
    try {
      final r = await MediaService.pickQuote();
      if (!mounted) return;
      if (r != null) {
        final path = r['path'] as String?;
        if (path == null || !File(path).existsSync()) throw StateError('The picked image could not be saved on this phone');
        final w = (r['width'] as num?)?.toDouble() ?? 0, h = (r['height'] as num?)?.toDouble() ?? 0;
        error = _attachQuote(path, w, h, '${r['contentType'] ?? 'image/png'}');
        if (error == null) HapticFeedback.selectionClick();
      }
    } on PlatformException catch (e) {
      error = e.message ?? e.code;
    } on Object catch (e) {
      error = '$e';
    }
    if (!mounted) return;
    setState(() {
      _quoteBusy = false;
      _quoteError = error == null ? null : 'Could not add that image: $error';
    });
    _done();
    if (error != null) messenger?.showSnackBar(SnackBar(content: Text('Could not add that image: $error')));
  }

  /// Registers [path] as a new quote asset and puts it on the card in one atomic set.
  String? _attachQuote(String path, double w, double h, String contentType) {
    final id = 'ast_quote_${DateTime.now().millisecondsSinceEpoch}';
    widget.state.engine.registerAsset(id, contentType, path);
    widget.state.engine.setPref('asset:$id', path);
    s.setAsset(id, path);
    return QuoteEdit.apply(s, id: id, width: w, height: h);
  }

  Future<String> _newAssetPath(String stem) async {
    final dir = Directory('${(await getApplicationDocumentsDirectory()).path}/assets')..createSync(recursive: true);
    return '${dir.path}/${stem}_${DateTime.now().millisecondsSinceEpoch}.png';
  }

  Future<void> _runQuoteJob(Future<String?> Function() job) async {
    if (_quoteBusy) return;
    setState(() {
      _quoteBusy = true;
      _quoteError = null;
    });
    String? error;
    try {
      error = await job();
      if (error == null) HapticFeedback.selectionClick();
    } on Object catch (e) {
      error = '$e';
    }
    if (!mounted) return;
    setState(() {
      _quoteBusy = false;
      _quoteError = error == null ? null : 'Could not update the quote image: $error';
    });
    _done();
  }

  /// Built-in lossless cropper: pixels are cut 1:1 from the full-resolution file and saved as PNG.
  Future<void> _cropQuote() async {
    final path = _quotePath();
    if (path == null) return;
    final rect = await showCropScreen(context, path);
    if (rect == null || !mounted) return;
    await _runQuoteJob(() async {
      final out = await _newAssetPath('quote_crop');
      final size = await cropImageFile(path, rect, out);
      return _attachQuote(out, size.width.toDouble(), size.height.toDouble(), 'image/png');
    });
  }

  /// "Paste X link": fetch the public post and render a native quote card PNG into the quote slot.
  Future<void> _pasteXLink() async {
    final r = await showXLinkSheet(context, outPath: () => _newAssetPath('quote_x'), allowPhotoCard: s.document['kind'] == 'photo-graphic', allowVideo: false);
    if (r == null || !mounted) return;
    if (r.mode == XCardMode.photoCard) {
      // Blog style: the tweet photo becomes the main project photo, the tweet text the headline, "Source: X (@handle)" the credit
      widget.state.applyPostImport(s, title: r.title, credit: r.credit, imagePath: r.imagePath, quote: r.quote, clearHeadline: r.clearHeadline, tweet: r.tweet);
      _headCtl.text = text('headline');
      setState(() => _headlineNonce++);
      widget.onChanged();
      return;
    }
    final q = r.quote;
    if (q == null) return;
    await _runQuoteJob(() async => _attachQuote(q.path, q.width.toDouble(), q.height.toDouble(), 'image/png'));
    final tweet = r.tweet;
    if (tweet != null && mounted) widget.state.recordTweet(s, tweet, hasQuote: true);
  }

  // ---------------------------------------------------------------- Highlight + tag pill
  Map<String, dynamic> get _card => CardEdit.card(doc);

  void _cardSet(Map<String, Object?> changes) {
    if (CardEdit.update(s, changes)) _done();
  }

  Widget _highlightBar() {
    final c = _card;
    final style = '${c['highlightStyle']}' == 'text' ? 'text' : 'marker';
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Wrap(spacing: 10, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
        OutlinedButton.icon(
          key: const ValueKey('highlight-selection'),
          onPressed: () {
            // v2.1.10: also works on an empty field / no word under the cursor (inserts ==highlight== with the word selected)
            final next = toggleHighlight(_headCtl.value);
            if (next.text == _headCtl.text && next.selection == _headCtl.selection) return;
            _headCtl.value = next;
            HapticFeedback.selectionClick();
            setText('headline', next.text);
          },
          icon: const Icon(Icons.highlight_rounded, size: 18),
          label: const Text('Highlight selection'),
        ),
        SegmentedButton<String>(
          key: const ValueKey('highlight-style'),
          showSelectedIcon: false,
          segments: const [ButtonSegment(value: 'marker', label: Text('Marker')), ButtonSegment(value: 'text', label: Text('Text'))],
          selected: {style},
          onSelectionChanged: (v) => _cardSet({'highlightStyle': v.first}),
        ),
      ]),
      const SizedBox(height: 8),
      ProSwatches(colors: CardEdit.highlightColors, current: '${c['highlightColor']}', onPick: (col) => _cardSet({'highlightColor': col})),
      const Padding(
        padding: EdgeInsets.only(top: 6),
        child: Text('Select words and tap Highlight, or type ==words== in the headline.', style: Pro.caption),
      ),
    ]);
  }

  Widget _pillSection() {
    final c = _card;
    final preset = CardEdit.pillPreset(doc);
    final custom = preset == 'custom' || (c['tagPillEnabled'] == true && '${c['tagPillText']}'.trim().isEmpty);
    return ProSection(
      label: 'Editorial tag',
      trailing: preset == 'off' ? null : ProBadge('${c['tagPillText']}'.toUpperCase()),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Wrap(spacing: 8, runSpacing: 8, children: [
          ProPill(key: const ValueKey('pill-off'), label: 'Off', on: preset == 'off' && !custom, onTap: () => _cardSet({'tagPillEnabled': false})),
          for (final (text, label, color) in CardEdit.pillPresets)
            ProPill(key: ValueKey('pill-$text'), label: label.toUpperCase(), on: preset == text, onTap: () => _cardSet({'tagPillEnabled': true, 'tagPillText': text, 'tagPillColor': color})),
          ProPill(
            key: const ValueKey('pill-custom'),
            label: 'CUSTOM',
            on: custom,
            onTap: () => _cardSet({'tagPillEnabled': true, 'tagPillText': preset == 'off' ? 'UPDATE' : '${c['tagPillText']}'}),
          ),
        ]),
        if (custom) ...[
          const SizedBox(height: 10),
          input('Tag text', '${c['tagPillText']}', (t) => _cardSet({'tagPillEnabled': true, 'tagPillText': t}), maxLength: 24, key: ValueKey('pill-text-$_headlineNonce')),
        ],
        if (preset != 'off' || custom) ...[
          const SizedBox(height: 4),
          ProSwatches(colors: CardEdit.pillColors, current: '${c['tagPillColor']}', onPick: (col) => _cardSet({'tagPillColor': col})),
        ],
      ]),
    );
  }

  // ---------------------------------------------------------------- Auto-colour from media
  String? _mediaPath() {
    final bg = doc['canvas']['background'] as Map<String, dynamic>;
    final e = widget.state.engine;
    Object? p;
    if (bg['type'] == 'image' && bg['assetId'] is String) p = e.getPref('asset:${bg['assetId']}');
    if (bg['type'] == 'video') p = e.getPref('poster:${doc['id']}');
    return p is String && File(p).existsSync() ? p : null;
  }

  Future<void> _matchMediaColors() async {
    final path = _mediaPath();
    if (path == null) {
      setState(() => _paletteNote = isVideo ? 'Choose a video first' : 'Choose a photo first');
      return;
    }
    setState(() {
      _paletteBusy = true;
      _paletteNote = null;
    });
    try {
      final codec = await ui.instantiateImageCodec(await File(path).readAsBytes(), targetWidth: 160);
      final img = (await codec.getNextFrame()).image;
      final data = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
      final colors = extractPalette(data!.buffer.asUint8List(), img.width, img.height);
      img.dispose();
      if (!mounted) return;
      setState(() {
        _palette = colors;
        _paletteNote = colors.isEmpty ? 'No strong colours found in this media' : null;
      });
    } on Object catch (e) {
      if (mounted) setState(() => _paletteNote = 'Could not read the media: $e');
    } finally {
      if (mounted) setState(() => _paletteBusy = false);
    }
  }

  void _applyMediaColor(String c) {
    s.beginGroup();
    for (final role in ['masthead', 'footer']) {
      final i = idx(role);
      if (i >= 0) s.set('/blocks/$i/fill', c);
    }
    if (isVideo) s.set('/video/dateStrip', c);
    s.endGroup();
    HapticFeedback.selectionClick();
    _done();
  }

  // ---------------------------------------------------------------- Brand kits
  late final BrandKitStore _kits = BrandKitStore(widget.state.engine);

  Widget _brandKitsBar() {
    final kits = _kits.load();
    return ProSection(
      first: true,
      label: 'Brand kits',
      trailing: Text('${kits.length} saved'),
      child: SizedBox(
        height: 44,
        child: ListView(key: const ValueKey('brand-kits'), scrollDirection: Axis.horizontal, children: [
          for (final k in kits) ...[
            GestureDetector(
              onLongPress: () => _kitMenu(k),
              child: ProPill(
                key: ValueKey('kit-${k.id}'),
                label: k.name,
                icon: Icons.circle,
                on: false,
                onTap: () {
                  k.apply(s);
                  if (k.logoAssetId != null) {
                    final p = widget.state.engine.getPref('asset:${k.logoAssetId}');
                    if (p is String && File(p).existsSync()) s.setAsset(k.logoAssetId!, p);
                  }
                  HapticFeedback.selectionClick();
                  _done();
                },
              ),
            ),
            const SizedBox(width: 8),
          ],
          ProPill(key: const ValueKey('kit-save'), label: '+ Save current as kit', on: false, onTap: _saveKit),
        ]),
      ),
    );
  }

  Future<String?> _askName(String title, String initial) {
    final c = TextEditingController(text: initial);
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(controller: c, autofocus: true, maxLength: 40),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('Save')),
        ],
      ),
    );
  }

  Future<void> _saveKit() async {
    final v = video;
    final name = await _askName('Save brand kit', '${v?['brandName'] ?? 'My brand'}');
    if (name == null || !mounted) return;
    _kits.saveCurrent(doc, name);
    HapticFeedback.selectionClick();
    setState(() {});
  }

  Future<void> _kitMenu(BrandKit k) async {
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(leading: const Icon(Icons.edit_outlined), title: Text('Rename "${k.name}"'), onTap: () => Navigator.pop(ctx, 'rename')),
          ListTile(leading: const Icon(Icons.delete_outline_rounded), title: const Text('Delete kit'), onTap: () => Navigator.pop(ctx, 'delete')),
        ]),
      ),
    );
    if (!mounted) return;
    if (action == 'rename') {
      final n = await _askName('Rename kit', k.name);
      if (n != null) _kits.rename(k.id, n);
    } else if (action == 'delete') {
      _kits.delete(k.id);
    }
    if (mounted) setState(() {});
  }

  String? _logoPath() {
    final id = (doc['video'] as Map?)?['logoAssetId'];
    if (id is! String) return null;
    final p = widget.state.engine.getPref('asset:$id');
    return p is String && File(p).existsSync() ? p : null;
  }

  Future<void> _pickLogo() async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final r = await MediaService.pickLogo();
      if (r == null || !mounted) return;
      final path = r['path'] as String;
      final id = 'ast_logo_${DateTime.now().millisecondsSinceEpoch}';
      widget.state.engine.registerAsset(id, '${r['contentType'] ?? 'image/png'}', path);
      widget.state.engine.setPref('asset:$id', path);
      s.setAsset(id, path);
      HapticFeedback.selectionClick();
      put('/video/logoAssetId', id);
    } on Object catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('Could not open that logo: $e')));
    }
  }

  /// Web resetDesign(): restore the design's template (or the starter) and empty the headline. Media stays.
  Future<void> _resetDesign() async {
    final ok = await proConfirm(context, title: 'Reset design?', body: 'Restore the template and clear the headline? Your photo or video stays.', ok: 'Restore');
    if (!ok || !mounted) return;
    HapticFeedback.mediumImpact();
    final tid = doc['templateId'];
    Map<String, dynamic>? tpl;
    for (final t in widget.state.engine.listTemplates()) {
      if (t['id'] == tid) tpl = t;
    }
    s.beginGroup();
    if (tpl != null) {
      s.applyTemplate(jsonEncode(tpl));
    } else {
      final fresh = widget.state.engine.newDocument(DesignKind.fromId('${doc['kind']}'));
      final f = fresh.document;
      fresh.dispose();
      final bg = Map<String, dynamic>.from(doc['canvas']['background'] as Map);
      final vid = doc['video'] is Map ? Map<String, dynamic>.from(doc['video'] as Map) : null;
      for (final k in ['blocks', 'overlay', 'showFooter']) {
        if (f.containsKey(k)) s.set('/$k', f[k]);
      }
      final canvas = Map<String, dynamic>.from(f['canvas'] as Map);
      final fbg = Map<String, dynamic>.from(canvas['background'] as Map);
      for (final k in ['assetId', 'fit', 'focus']) {
        if (bg.containsKey(k)) fbg[k] = bg[k];
      }
      canvas['background'] = fbg;
      s.set('/canvas', canvas);
      if (f['video'] is Map && vid != null) {
        final fv = Map<String, dynamic>.from(f['video'] as Map);
        for (final k in ['trimStart', 'trimEnd', 'sourceDuration', 'logoAssetId', 'quoteAssetId', 'quoteAspect', 'quoteScale']) {
          if (vid.containsKey(k)) fv[k] = vid[k];
        }
        s.set('/video', fv);
      }
    }
    s.endGroup();
    setText('headline', '');
    _done();
  }
}

/// Frame style tile with a tiny schematic of the frame (Newsroom classic / Minimal).
class FrameTile extends StatelessWidget {
  const FrameTile({super.key, required this.id, required this.label, required this.subtitle, required this.on, required this.onTap});
  final String id, label, subtitle;
  final bool on;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) => Material(
        color: on ? Pro.accentSoft : Pro.control,
        shape: RoundedRectangleBorder(borderRadius: Pro.r12, side: BorderSide(color: on ? Pro.accent : Pro.line)),
        child: InkWell(
          borderRadius: Pro.r12,
          onTap: onTap == null ? null : () { HapticFeedback.selectionClick(); onTap!(); },
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              AspectRatio(aspectRatio: 1.7, child: CustomPaint(painter: _FrameGlyph(id))),
              const SizedBox(height: 8),
              Text(label, textAlign: TextAlign.center, style: Pro.bodyStrong.copyWith(fontSize: 13, color: on ? Pro.text : Pro.text2)),
              Text(subtitle, textAlign: TextAlign.center, maxLines: 1, overflow: TextOverflow.ellipsis, style: Pro.caption.copyWith(fontSize: 10.5)),
            ]),
          ),
        ),
      );
}

class _FrameGlyph extends CustomPainter {
  const _FrameGlyph(this.id);
  final String id;
  @override
  void paint(Canvas c, Size z) {
    final bg = Paint()..color = Pro.bg;
    c.drawRRect(RRect.fromRectAndRadius(Offset.zero & z, const Radius.circular(6)), bg);
    final line = Paint()
      ..color = const Color(0xFF9AA3B2)
      ..style = PaintingStyle.stroke
      ..strokeWidth = id == 'minimal' ? 0.8 : 1.6;
    final m = z.width * 0.08;
    if (id == 'newsroom') {
      // open bottom-left frame + date badge + white card + red divider
      final p = Path()
        ..moveTo(m + z.width * 0.25, z.height - m)
        ..lineTo(z.width - m, z.height - m)
        ..lineTo(z.width - m, m)
        ..lineTo(m, m)
        ..lineTo(m, z.height * 0.55);
      c.drawPath(p, line);
      c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(z.width - m - z.width * 0.16, m + 3, z.width * 0.13, z.height * 0.22), const Radius.circular(2)), Paint()..color = Pro.red);
      c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(z.width * 0.16, z.height * 0.5, z.width * 0.68, z.height * 0.26), const Radius.circular(2)), Paint()..color = Colors.white);
      c.drawRect(Rect.fromLTWH(z.width * 0.2, z.height * 0.8, z.width * 0.16, 1.5), Paint()..color = Pro.red);
    } else if (id == 'fullBleed') {
      c.drawRect(Rect.fromLTWH(0, z.height * 0.5, z.width, z.height * 0.5), Paint()..shader = const LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Color(0x00000000), Color(0xEE000000)]).createShader(Rect.fromLTWH(0, z.height * 0.5, z.width, z.height * 0.5)));
      c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(z.width * 0.12, z.height * 0.52, z.width * 0.22, z.height * 0.09), const Radius.circular(2)), Paint()..color = Pro.red);
      c.drawRect(Rect.fromLTWH(z.width * 0.1, z.height * 0.66, 2.5, z.height * 0.2), Paint()..color = Pro.red);
      c.drawRect(Rect.fromLTWH(z.width * 0.16, z.height * 0.68, z.width * 0.66, z.height * 0.06), Paint()..color = Colors.white);
      c.drawRect(Rect.fromLTWH(z.width * 0.16, z.height * 0.78, z.width * 0.5, z.height * 0.06), Paint()..color = Colors.white);
    } else if (id == 'splitScreen') {
      c.drawRect(Rect.fromLTWH(0, 0, z.width, z.height * 0.56), Paint()..color = const Color(0xFF3A4150));
      c.drawRect(Rect.fromLTWH(0, z.height * 0.56, z.width, z.height * 0.44), Paint()..color = const Color(0xFF0750AD));
      c.drawRect(Rect.fromLTWH(z.width * 0.1, z.height * 0.66, z.width * 0.7, z.height * 0.07), Paint()..color = Colors.white);
      c.drawRect(Rect.fromLTWH(z.width * 0.1, z.height * 0.78, z.width * 0.5, z.height * 0.07), Paint()..color = Colors.white70);
    } else if (id == 'pullQuote') {
      final card = Rect.fromLTWH(z.width * 0.14, z.height * 0.2, z.width * 0.72, z.height * 0.62);
      c.drawRRect(RRect.fromRectAndRadius(card, const Radius.circular(3)), Paint()..color = Colors.white);
      c.drawRect(Rect.fromLTWH(z.width * 0.3, z.height * 0.25, z.width * 0.4, 1.5), Paint()..color = Pro.red);
      c.drawRect(Rect.fromLTWH(z.width * 0.3, z.height * 0.76, z.width * 0.4, 1.5), Paint()..color = Pro.red);
      final tp = TextPainter(text: const TextSpan(text: '“', style: TextStyle(color: Pro.red, fontSize: 22, fontWeight: FontWeight.w900, height: 1)), textDirection: TextDirection.ltr)..layout();
      tp.paint(c, Offset(z.width / 2 - tp.width / 2, z.height * 0.27));
      c.drawRect(Rect.fromLTWH(z.width * 0.25, z.height * 0.58, z.width * 0.5, z.height * 0.06), Paint()..color = const Color(0xFF161310));
    } else if (id == 'magazine') {
      c.drawRect(Rect.fromLTWH(0, 0, z.width, z.height * 0.16), Paint()..color = const Color(0xFF0B0C0F));
      c.drawRect(Rect.fromLTWH(0, z.height * 0.16 - 1.5, z.width, 1.5), Paint()..color = Pro.red);
      c.drawRect(Rect.fromLTWH(z.width * 0.08, z.height * 0.05, z.width * 0.3, z.height * 0.06), Paint()..color = Colors.white);
      c.drawRect(Rect.fromLTWH(z.width * 0.1, z.height * 0.5, z.width * 0.7, z.height * 0.08), Paint()..color = Colors.white);
      c.drawRect(Rect.fromLTWH(z.width * 0.1, z.height * 0.62, z.width * 0.25, 2), Paint()..color = Pro.red);
      c.drawRect(Rect.fromLTWH(0, z.height * 0.86, z.width, z.height * 0.14), Paint()..color = const Color(0xD90B0C0F));
    } else {
      c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(m / 2, m / 2, z.width - m, z.height - m), const Radius.circular(4)), line);
      c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(z.width * 0.62, m, z.width * 0.26, z.height * 0.1), const Radius.circular(9)), Paint()..color = const Color(0xFF9AA3B2));
      c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(z.width * 0.16, z.height * 0.55, z.width * 0.68, z.height * 0.2), const Radius.circular(2)), Paint()..color = const Color(0xFFDDE1E7));
    }
  }

  @override
  bool shouldRepaint(covariant _FrameGlyph old) => old.id != id;
}
