import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../app_state.dart';
import '../engine/engine.dart';
import '../media.dart';
import '../video_player.dart';
import 'fonts.dart';
import 'inspector.dart';
import 'export_sheet.dart';
import 'pro_widgets.dart';
import 'templates_sheet.dart';
import 'timeline.dart';
import 'theme.dart';

/// Port of the web editor (src/routes/edit/+page.svelte): top bar, padded live preview with
/// drag + pinch + snap guides, video play dock with trim filmstrip, headline bar, four tool cards.
/// Rendering runs off the UI thread in the C++ core; video plays through a native Texture.
class EditorScreen extends StatefulWidget {
  const EditorScreen({super.key, required this.state});
  final AppState state;
  @override
  State<EditorScreen> createState() => _EditorScreenState();
}

class _EditorScreenState extends State<EditorScreen> with SingleTickerProviderStateMixin {
  late final Ticker _ticker = createTicker(_tick);
  final _sinceRequest = Stopwatch();
  final _head = TextEditingController();
  final _headFocus = FocusNode();
  ui.Image? _frame;
  List<String> _guides = const [];
  Timer? _save;
  EditorSession? _bound;
  Size _previewPx = const Size(540, 960);
  bool _busy = false;
  double _pinchBase = 1;
  int? _liveScale;
  // video
  NativeVideo? _video;
  List<String> _film = const [];
  final _pos = ValueNotifier<double>(0);
  bool _playing = false;
  bool _soundOn = true;
  Timer? _poll;

  EditorSession? get s => widget.state.session;

  @override
  void dispose() {
    _ticker.dispose();
    _save?.cancel();
    _poll?.cancel();
    _video?.dispose();
    widget.state.saveCurrent();
    _head.dispose();
    _headFocus.dispose();
    _frame?.dispose();
    super.dispose();
  }

  int _idx(EditorSession ss, String role) => (ss.document['blocks'] as List).indexWhere((b) => b['role'] == role);
  String _text(EditorSession ss, String role) {
    final i = _idx(ss, role);
    return i < 0 ? '' : ((ss.document['blocks'] as List)[i]['text'] ?? '') as String;
  }

  void _bind(EditorSession ss) {
    if (identical(_bound, ss)) return;
    _bound = ss;
    _head.text = _text(ss, 'headline');
    _frame = null;
    _poll?.cancel();
    _video?.dispose();
    _video = null;
    _film = const [];
    _playing = false;
    _restoreAssets(ss);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _requestPreview();
      if (widget.state.pendingPick) {
        widget.state.pendingPick = false;
        _pickMedia();
      }
    });
  }

  void _restoreAssets(EditorSession ss) {
    final doc = ss.document;
    final bg = doc['canvas']['background'] as Map<String, dynamic>;
    final e = widget.state.engine;
    final logoId = (doc['video'] as Map?)?['logoAssetId'];
    if (logoId is String) {
      final lp = e.getPref('asset:$logoId');
      if (lp is String && File(lp).existsSync()) ss.setAsset(logoId, lp);
    }
    final quoteId = (doc['video'] as Map?)?['quoteAssetId'];
    if (quoteId is String) {
      final qp = e.getPref('asset:$quoteId');
      if (qp is String && File(qp).existsSync()) ss.setAsset(quoteId, qp);
    }
    if (bg['type'] == 'image' && bg['assetId'] is String) {
      final p = e.getPref('asset:${bg['assetId']}');
      if (p is String) ss.setAsset(bg['assetId'] as String, p);
    } else if (bg['type'] == 'video') {
      final poster = e.getPref('poster:${doc['id']}');
      if (poster is String) ss.setAsset('__video_frame', poster);
      final clip = e.getPref('clip:${doc['id']}');
      if (clip is String && File(clip).existsSync()) _openClip(ss, clip);
    }
  }

  Future<void> _openClip(EditorSession ss, String path) async {
    try {
      final v = await NativeVideo.open(path);
      if (!mounted || !identical(s, ss)) {
        v.dispose();
        return;
      }
      await _video?.dispose();
      _video = v;
      await v.setMuted(!_soundOn);
      ss.setAsset('__video_frame', 'live');
      final vid = ss.document['video'] as Map<String, dynamic>;
      if (((vid['sourceDuration'] as num?) ?? 0) <= 0 || ((vid['trimEnd'] as num?) ?? 0) <= 0) {
        ss.beginGroup();
        ss.set('/video/sourceDuration', v.duration);
        ss.set('/video/trimStart', 0);
        ss.set('/video/trimEnd', math.min(v.duration, maxExportSeconds));
        ss.endGroup();
      }
      _changed();
      final film = await NativeVideo.thumbs(path, 8);
      if (mounted) setState(() => _film = film);
    } on Object catch (e) {
      _flash('Could not play this clip: $e');
    }
  }

  (double, double) _trim(EditorSession ss) {
    final v = ss.document['video'] as Map<String, dynamic>;
    final dur = _video?.duration ?? ((v['sourceDuration'] as num?) ?? 0).toDouble();
    final start = ((v['trimStart'] as num?) ?? 0).toDouble().clamp(0.0, dur);
    var end = ((v['trimEnd'] as num?) ?? dur).toDouble();
    if (end <= start) end = dur;
    return (start, end.clamp(start, dur));
  }

  Future<void> _togglePlay() async {
    final v = _video, ss = s;
    if (v == null || ss == null) return;
    HapticFeedback.lightImpact();
    if (_playing) {
      await v.pause();
      _poll?.cancel();
      setState(() => _playing = false);
      return;
    }
    final (start, end) = _trim(ss);
    if (_pos.value < start || _pos.value >= end - 0.05) await v.seek(start);
    await v.play();
    setState(() => _playing = true);
    _poll?.cancel();
    _poll = Timer.periodic(const Duration(milliseconds: 200), (_) async {
      final (p, playing) = await v.state();
      _pos.value = p;
      final (st, en) = _trim(ss);
      if (p >= en) await v.seek(st);
      if (!playing && _playing && p < en - 0.3) {
        // paused by the system (e.g. audio focus)
        if (mounted) setState(() => _playing = false);
        _poll?.cancel();
      }
    });
  }

  Future<void> _toggleSound() async {
    _soundOn = !_soundOn;
    await _video?.setMuted(!_soundOn);
    setState(() {});
  }

  void _requestPreview() {
    final ss = s;
    if (ss == null) return;
    ss.requestPreview(_previewPx.width.round(), _previewPx.height.round());
    _sinceRequest
      ..reset()
      ..start();
    if (!_ticker.isActive) _ticker.start();
  }

  void _tick(Duration _) {
    final f = s?.takePreview();
    if (f == null) {
      if (_sinceRequest.elapsedMilliseconds > 3000) _ticker.stop();
      return;
    }
    final latency = _sinceRequest.elapsedMicroseconds / 1000.0;
    debugPrint('[chameleon] CC_PREVIEW ${f.width}x${f.height} render=${f.renderMs.toStringAsFixed(1)}ms edit->frame=${latency.toStringAsFixed(1)}ms');
    ui.decodeImageFromPixels(f.rgba, f.width, f.height, ui.PixelFormat.rgba8888, (img) {
      if (!mounted) {
        img.dispose();
        return;
      }
      setState(() {
        _frame?.dispose();
        _frame = img;
      });
    });
  }

  void _changed() {
    _requestPreview();
    _save?.cancel();
    _save = Timer(const Duration(milliseconds: 700), widget.state.saveCurrent);
    if (mounted) setState(() {});
  }

  void _flash(String msg, {String? share}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg),
      duration: Duration(seconds: share == null ? 4 : 8),
      action: share == null
          ? null
          : SnackBarAction(label: 'Share', onPressed: () {
              HapticFeedback.selectionClick();
              MediaService.share(share).catchError((Object e) => _flash('Could not share: $e'));
            }),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final ss = s;
    if (ss == null) {
      return Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Text('No design open', style: Pro.heading),
          const SizedBox(height: 12),
          FilledButton(onPressed: () => widget.state.selectTab(AppTab.home), child: const Text('Start a design')),
        ]),
      );
    }
    _bind(ss);
    final doc = ss.document;
    final kind = DesignKind.fromId(doc['kind'] as String);
    final keyboard = MediaQuery.viewInsetsOf(context).bottom > 0;
    return ColoredBox(
      color: Pro.bg,
      child: Column(children: [
        _topBar(ss, doc, kind),
        Expanded(child: Padding(padding: const EdgeInsets.fromLTRB(20, 16, 20, 12), child: _stage(ss, kind))),
        if (kind == DesignKind.video && !keyboard) _playDock(ss),
        if (!keyboard) _dock(ss, kind),
      ]),
    );
  }

  void _syncHead(EditorSession ss) => _head.text = _text(ss, 'headline');

  Widget _topBar(EditorSession ss, Map<String, dynamic> doc, DesignKind kind) {
    final aspect = kind == DesignKind.captionCard ? 'Card' : '${doc['canvas']['aspectRatio'] ?? '9/16'}'.replaceAll('/', ':');
    return Container(
      height: 56,
      decoration: const BoxDecoration(color: Pro.bg, border: Border(bottom: Pro.hairline)),
      padding: const EdgeInsets.symmetric(horizontal: 6),
      child: Row(children: [
        IconButton(onPressed: () => widget.state.selectTab(AppTab.home), icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 18), tooltip: 'Back'),
        Container(width: 1, height: 20, color: Pro.line),
        IconButton(onPressed: ss.canUndo ? () { ss.undo(); _syncHead(ss); _changed(); } : null, icon: const Icon(Icons.undo_rounded, size: 20), tooltip: 'Undo'),
        IconButton(onPressed: ss.canRedo ? () { ss.redo(); _syncHead(ss); _changed(); } : null, icon: const Icon(Icons.redo_rounded, size: 20), tooltip: 'Redo'),
        Expanded(
          child: GestureDetector(
            onTap: () => _rename(ss),
            child: Text((doc['name'] as String).isEmpty ? 'Untitled' : doc['name'] as String, maxLines: 1, overflow: TextOverflow.ellipsis, textAlign: TextAlign.center, style: Pro.caption.copyWith(color: Pro.text2, fontWeight: FontWeight.w700)),
          ),
        ),
        Material(
          color: Pro.control,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10), side: Pro.hairline),
          child: InkWell(
            key: const ValueKey('aspect-pill'),
            borderRadius: BorderRadius.circular(10),
            onTap: () => _openPanel(ss, InspectorPanel.layout),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                const Icon(Icons.crop_portrait_rounded, size: 16, color: Pro.text2),
                const SizedBox(width: 4),
                Text(aspect, style: Pro.timecode.copyWith(fontSize: 12.5)),
              ]),
            ),
          ),
        ),
        PopupMenuButton<String>(
          key: const ValueKey('editor-more'),
          tooltip: 'More',
          icon: const Icon(Icons.more_horiz_rounded, size: 22),
          onSelected: (v) => _menu(ss, v),
          itemBuilder: (_) => const [
            PopupMenuItem(value: 'templates', child: Text('Templates')),
            PopupMenuItem(value: 'save-template', child: Text('Save as template')),
            PopupMenuItem(value: 'rename', child: Text('Rename')),
            PopupMenuItem(value: 'open', child: Text('Open design (.chameleon.json)')),
            PopupMenuItem(value: 'download', child: Text('Download design (.chameleon.json)')),
          ],
        ),
        Padding(
          padding: const EdgeInsets.only(right: 6),
          child: FilledButton(
            key: const ValueKey('export-button'),
            style: FilledButton.styleFrom(minimumSize: const Size(0, 36), padding: const EdgeInsets.symmetric(horizontal: 16)),
            onPressed: _busy ? null : () => _openExport(ss),
            child: const Text('Export'),
          ),
        ),
      ]),
    );
  }

  Future<void> _menu(EditorSession ss, String v) async {
    final messenger = ScaffoldMessenger.of(context);
    switch (v) {
      case 'templates':
        await showTemplatesSheet(context, widget.state, ss, () { _syncHead(ss); _changed(); });
      case 'save-template':
        await _saveTemplate(ss);
      case 'rename':
        await _rename(ss);
      case 'open':
        final json = await MediaService.pickJson();
        if (json == null) return;
        final err = widget.state.importDesign(json);
        messenger.showSnackBar(SnackBar(content: Text(err ?? 'Design imported')));
      case 'download':
        try {
          final name = '${(ss.document['name'] as String).replaceAll(RegExp(r'[^A-Za-z0-9_-]+'), '-')}.chameleon.json';
          final where = await MediaService.saveJson(ss.toJson(), name);
          messenger.showSnackBar(SnackBar(content: Text('Saved to $where')));
        } on Object catch (e) {
          messenger.showSnackBar(SnackBar(content: Text('Could not save: $e')));
        }
    }
  }

  Future<void> _openPanel(EditorSession ss, InspectorPanel panel) async {
    await showInspector(context, state: widget.state, session: ss, onChanged: _changed, onPickMedia: _pickMedia, panel: panel);
    _syncHead(ss);
    _changed();
  }

  Future<void> _openExport(EditorSession ss) async {
    final kind = DesignKind.fromId(ss.document['kind'] as String);
    if (_playing) await _togglePlay();
    if (!mounted) return;
    setState(() => _busy = true);
    try {
      await showExportSheet(context, session: ss, onChanged: _changed, run: (mp4) => mp4 && kind == DesignKind.video ? _exportVideo(ss) : _exportPng(ss));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _rename(EditorSession ss) async {
    final c = TextEditingController(text: ss.document['name'] as String);
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: studioPanel,
        title: const Text('Name'),
        content: TextField(controller: c, autofocus: true, maxLength: 80),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('Save')),
        ],
      ),
    );
    if (name != null && ss.set('/name', name)) _changed();
  }

  Widget _stage(EditorSession ss, DesignKind kind) {
    return LayoutBuilder(builder: (context, c) {
      final layout = ss.layout();
      final frame = layout['frame'] as Map<String, dynamic>;
      final card = layout['card'] as Map<String, dynamic>;
      final fw = (frame['width'] as num).toDouble(), fh = (frame['height'] as num).toDouble();
      final scale = math.min(c.maxWidth / fw, c.maxHeight / fh).clamp(0.01, 100.0);
      final dw = fw * scale, dh = fh * scale;
      final dpr = MediaQuery.devicePixelRatioOf(context);
      final cap = math.min(1.0, 720 / math.max(dw * dpr, dh * dpr));
      final want = Size((dw * dpr * cap).roundToDouble(), (dh * dpr * cap).roundToDouble());
      if ((want.width - _previewPx.width).abs() > 8 || (want.height - _previewPx.height).abs() > 8) {
        _previewPx = want;
        WidgetsBinding.instance.addPostFrameCallback((_) => _requestPreview());
      }
      final movable = kind != DesignKind.captionCard;
      final isVideo = kind == DesignKind.video;
      final bg = ss.document['canvas']['background'] as Map<String, dynamic>;
      final v = _video;
      return Center(
        child: Container(
          width: dw,
          height: dh,
          decoration: BoxDecoration(borderRadius: BorderRadius.circular(6), boxShadow: const [BoxShadow(color: Color(0x55000000), blurRadius: 24, offset: Offset(0, 10))]),
          clipBehavior: Clip.antiAlias,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => FocusScope.of(context).unfocus(),
            onScaleStart: movable
                ? (d) {
                    ss.beginGroup();
                    _pinchBase = ((ss.document['overlay']['captionScale'] as num?) ?? 1).toDouble();
                  }
                : null,
            onScaleUpdate: movable
                ? (d) {
                    if (d.pointerCount >= 2) {
                      final sc = (_pinchBase * d.scale).clamp(0.45, 1.25);
                      ss.set('/overlay/captionScale', (sc * 100).round() / 100);
                      _liveScale = (sc * 100).round();
                    }
                    final cw = (card['width'] as num).toDouble(), ch = (card['height'] as num).toDouble();
                    final x = (d.localFocalPoint.dx / dw).clamp(0.0, 1.0), y = (d.localFocalPoint.dy / dh).clamp(0.0, 1.0);
                    final snap = ss.snap(x, y, cw, ch);
                    _guides = (snap['guides'] as List).cast<String>();
                    if (isVideo) {
                      ss.set('/video/captionX', snap['x']);
                      ss.set('/video/captionY', snap['y']);
                    } else {
                      ss.set('/overlay/centerX', snap['x']);
                      ss.set('/overlay/centerY', snap['y']);
                    }
                    _changed();
                  }
                : null,
            onScaleEnd: movable
                ? (_) {
                    ss.endGroup();
                    setState(() {
                      _guides = const [];
                      _liveScale = null;
                    });
                  }
                : null,
            child: Stack(fit: StackFit.expand, children: [
              if (kind == DesignKind.captionCard) const CustomPaint(painter: _Checker()),
              if (isVideo) const ColoredBox(color: Colors.black),
              // contain fit: blurred, cover-scaled copy of the same video behind the fitted picture
              if (isVideo && v != null && bg['fit'] == 'contain')
                ClipRect(
                  child: ImageFiltered(
                    imageFilter: ui.ImageFilter.blur(sigmaX: 28, sigmaY: 28, tileMode: TileMode.clamp),
                    child: ColorFiltered(
                      colorFilter: const ColorFilter.mode(Color(0x59000000), BlendMode.srcATop),
                      child: FittedBox(
                        fit: BoxFit.cover,
                        child: SizedBox(
                          width: v.displayWidth.clamp(1, 8000),
                          height: v.displayHeight.clamp(1, 8000),
                          child: RotatedBox(quarterTurns: v.quarterTurns, child: SizedBox(width: v.width.toDouble(), height: v.height.toDouble(), child: Texture(textureId: v.id))),
                        ),
                      ),
                    ),
                  ),
                ),
              if (isVideo && v != null)
                ClipRect(
                  child: FittedBox(
                    fit: bg['fit'] == 'contain' ? BoxFit.contain : BoxFit.cover,
                    child: SizedBox(
                      width: v.displayWidth.clamp(1, 8000),
                      height: v.displayHeight.clamp(1, 8000),
                      child: RotatedBox(quarterTurns: v.quarterTurns, child: SizedBox(width: v.width.toDouble(), height: v.height.toDouble(), child: Texture(textureId: v.id))),
                    ),
                  ),
                ),
              if (_frame != null)
                RawImage(image: _frame, fit: BoxFit.fill, filterQuality: FilterQuality.medium)
              else
                const Center(child: SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2))),
              if (_guides.contains('cx') || _guides.contains('left') || _guides.contains('right'))
                Positioned(left: dw * (_guides.contains('left') ? 0.04 : _guides.contains('right') ? 0.96 : 0.5), top: 0, bottom: 0, child: Container(width: 1, color: Pro.accent)),
              if (_guides.contains('cy') || _guides.contains('top') || _guides.contains('bottom'))
                Positioned(top: dh * (_guides.contains('top') ? 0.04 : _guides.contains('bottom') ? 0.96 : 0.5), left: 0, right: 0, child: Container(height: 1, color: Pro.accent)),
              if (_liveScale != null)
                Positioned(
                  top: 10,
                  left: 0,
                  right: 0,
                  child: Center(
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(color: const Color(0xCC000000), borderRadius: BorderRadius.circular(999)),
                      child: Text('$_liveScale%', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
                    ),
                  ),
                ),
              if (kind == DesignKind.photoGraphic && bg['assetId'] == null)
                Center(child: FilledButton.tonalIcon(onPressed: _pickMedia, icon: const Icon(Icons.add_photo_alternate_outlined), label: const Text('Choose photo'))),
              if (isVideo && v == null)
                Center(child: FilledButton.tonalIcon(onPressed: _pickMedia, icon: const Icon(Icons.video_library_outlined), label: const Text('Choose video'))),
            ]),
          ),
        ),
      );
    });
  }

  Widget _playDock(EditorSession ss) {
    final v = _video;
    final dur = v?.duration ?? 0;
    final (start, end) = _trim(ss);
    final limited = dur > 0 && end - start > maxExportSeconds;
    final fit = (ss.document['canvas']['background'] as Map)['fit'] == 'contain' ? 'Fit' : 'Fill';
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
      decoration: const BoxDecoration(color: Pro.bg, border: Border(top: Pro.hairline)),
      child: Column(children: [
        Row(children: [
          Material(
            color: Pro.text,
            shape: const CircleBorder(),
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: v == null ? null : _togglePlay,
              child: SizedBox(width: 38, height: 38, child: Icon(_playing ? Icons.pause_rounded : Icons.play_arrow_rounded, size: 22, color: Pro.bg, semanticLabel: _playing ? 'Pause' : 'Play')),
            ),
          ),
          const SizedBox(width: 12),
          ValueListenableBuilder<double>(
            valueListenable: _pos,
            builder: (context, p, child) => Text.rich(
              TextSpan(children: [
                TextSpan(text: clock(p), style: Pro.timecode),
                TextSpan(text: '  /  ${clock(dur)}', style: Pro.timecode.copyWith(color: Pro.text2)),
              ]),
              key: const ValueKey('timecode'),
            ),
          ),
          const Spacer(),
          ProIconButton(icon: _soundOn ? Icons.volume_up_outlined : Icons.volume_off_outlined, tooltip: _soundOn ? 'Mute' : 'Unmute', onTap: v == null ? null : _toggleSound),
          const SizedBox(width: 8),
          ProPill(
            key: const ValueKey('fit-pill'),
            dense: true,
            label: fit,
            icon: fit == 'Fit' ? Icons.fit_screen_outlined : Icons.crop_free,
            on: false,
            onTap: () {
              if (ss.set('/canvas/background/fit', fit == 'Fit' ? 'cover' : 'contain')) _changed();
            },
          ),
        ]),
        if (dur > 0) ...[
          const SizedBox(height: 12),
          TrimBar(
            duration: dur,
            start: start,
            end: end,
            position: _pos,
            film: _film,
            onTrimStart: ss.beginGroup,
            onTrim: (a, b) {
              ss.set('/video/trimStart', (a * 10).round() / 10);
              ss.set('/video/trimEnd', (b * 10).round() / 10);
              _video?.seek(a);
              _pos.value = a;
              _changed();
            },
            onTrimEnd: (a) {
              ss.endGroup();
              _video?.seek(a);
              _pos.value = a;
            },
            onSeek: (x) {
              _pos.value = x;
              _video?.seek(x);
            },
          ),
          const SizedBox(height: 8),
          Row(children: [
            Text('IN ${clock(start, tenths: true)}', style: Pro.mono.copyWith(fontSize: 11)),
            const SizedBox(width: 12),
            Text('OUT ${clock(end, tenths: true)}', style: Pro.mono.copyWith(fontSize: 11)),
            const Spacer(),
            Text(limited ? 'Export keeps 03:00' : 'MAX 03:00', style: Pro.mono.copyWith(fontSize: 11, color: limited ? Pro.accent : Pro.text3)),
          ]),
        ] else if (v == null)
          const Padding(padding: EdgeInsets.only(top: 8), child: Align(alignment: Alignment.centerLeft, child: Text('Choose a clip in Media to trim and play it here.', style: Pro.caption))),
      ]),
    );
  }

  Widget _dock(EditorSession ss, DesignKind kind) {
    const items = [
      (InspectorPanel.media, Icons.perm_media_outlined, 'Media', 'media-button'),
      (InspectorPanel.text, Icons.text_fields_rounded, 'Text', 'tool-text'),
      (InspectorPanel.layout, Icons.dashboard_outlined, 'Layout', 'tool-layout'),
      (InspectorPanel.style, Icons.tune_rounded, 'Style', 'tool-settings'),
      (InspectorPanel.brand, Icons.verified_outlined, 'Brand', 'tool-brand'),
      (InspectorPanel.social, Icons.alternate_email_rounded, 'Social', 'tool-social'),
    ];
    return Container(
      decoration: const BoxDecoration(color: Pro.surface, border: Border(top: Pro.hairline)),
      padding: const EdgeInsets.fromLTRB(6, 8, 6, 8),
      child: Row(children: [
        for (final (panel, icon, label, key) in items)
          Expanded(
            child: InkWell(
              key: ValueKey(key),
              borderRadius: Pro.r12,
              onTap: () {
                HapticFeedback.lightImpact();
                if (panel == InspectorPanel.media && kind != DesignKind.captionCard && _video == null && (ss.document['canvas']['background'] as Map)['assetId'] == null) {
                  _pickMedia();
                } else {
                  _openPanel(ss, panel);
                }
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Icon(icon, size: 22, color: Pro.text2),
                  const SizedBox(height: 5),
                  Text(label, style: const TextStyle(fontFamily: Pro.font, fontSize: 11, fontWeight: FontWeight.w700, color: Pro.text2)),
                ]),
              ),
            ),
          ),
      ]),
    );
  }

  Future<void> _saveTemplate(EditorSession ss) async {
    final name = TextEditingController(text: '${ss.document['name']} look');
    var includeHeadline = false;
    final ok = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      backgroundColor: studioPanel,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => Padding(
          padding: EdgeInsets.fromLTRB(20, 0, 20, 20 + MediaQuery.viewInsetsOf(ctx).bottom),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Save as template', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
            const SizedBox(height: 6),
            Text(DesignKind.fromId(ss.document['kind'] as String) == DesignKind.video ? 'Reuse this look on other videos. The video file and trim stay with this edit.' : 'Reuse this look. The photo stays with this design.',
                style: const TextStyle(color: studioMuted)),
            const SizedBox(height: 12),
            TextField(controller: name, maxLength: 40, decoration: const InputDecoration(labelText: 'Template name')),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              value: includeHeadline,
              onChanged: (v) => set(() => includeHeadline = v ?? false),
              title: const Text('Include the current headline'),
            ),
            const Text('Leave this off to type a new headline each time you use the template.', style: TextStyle(color: studioMuted, fontSize: 12)),
            const SizedBox(height: 12),
            Row(mainAxisAlignment: MainAxisAlignment.end, children: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
              const SizedBox(width: 8),
              FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save template')),
            ]),
          ]),
        ),
      ),
    );
    if (ok != true) return;
    var tpl = ss.makeTemplate(name.text.trim().isEmpty ? 'My look' : name.text.trim());
    if (includeHeadline) {
      final m = jsonDecode(tpl) as Map<String, dynamic>;
      for (final b in (m['document']['blocks'] as List)) {
        if (b['role'] == 'headline') b['text'] = _text(ss, 'headline');
      }
      tpl = jsonEncode(m);
    }
    widget.state.engine.saveTemplate(tpl);
    _flash('Template saved');
  }

  Future<void> _pickMedia() async {
    final ss = s;
    if (ss == null) return;
    final kind = DesignKind.fromId(ss.document['kind'] as String);
    try {
      if (kind == DesignKind.photoGraphic) {
        final r = await MediaService.pickImage();
        if (r == null || !mounted || !identical(s, ss)) return;
        final path = r['path'] as String;
        final id = 'ast_${DateTime.now().millisecondsSinceEpoch}';
        widget.state.engine.registerAsset(id, '${r['contentType'] ?? 'image/jpeg'}', path);
        widget.state.engine.setPref('asset:$id', path);
        ss.setAsset(id, path);
        ss.set('/canvas/background/assetId', id);
        _changed();
      } else if (kind == DesignKind.video) {
        final r = await MediaService.pickVideo();
        if (r == null || !mounted || !identical(s, ss)) return;
        final poster = r['poster'] as String;
        final path = r['path'] as String;
        final id = 'ast_${DateTime.now().millisecondsSinceEpoch}';
        widget.state.engine.registerAsset(id, 'video/mp4', path);
        widget.state.engine.setPref('poster:${ss.document['id']}', poster);
        widget.state.engine.setPref('clip:${ss.document['id']}', path);
        ss.beginGroup();
        ss.set('/video/sourceDuration', (r['duration'] as num?)?.toDouble() ?? 0);
        ss.set('/video/trimEnd', 0);
        ss.endGroup();
        await _openClip(ss, path);
      } else {
        _flash('Text cards are transparent PNGs, ready to drop on any photo or video.');
      }
    } on Object catch (e) {
      _flash('Could not open media: $e');
    }
  }

  /// Hardware MP4 export: the C++ core renders the caption + frame chrome once (transparent where the
  /// clip shows), then VideoExporter.kt decodes, composites in GLES and encodes with MediaCodec.
  Future<ExportOutcome> _exportVideo(EditorSession ss) async {
    final clip = widget.state.engine.getPref('clip:${ss.document['id']}');
    if (_video == null || clip is! String) throw StateError('Choose a video first (Media).');
    widget.state.saveCurrent();
    final doc = ss.document;
    final layout = ss.layout();
    final fw = (layout['frame']['width'] as num).toDouble(), fh = (layout['frame']['height'] as num).toDouble();
    final quality = (doc['video']?['exportQuality'] ?? '1080') == '720' ? 720.0 : 1080.0;
    final scale = quality / math.min(fw, fh);
    int even(double x) => (x.round() ~/ 2) * 2;
    final dir = await getTemporaryDirectory();
    final overlay = '${dir.path}/overlay_${DateTime.now().millisecondsSinceEpoch}.png';
    final err = await ss.exportPng(overlay);
    if (err != null) throw StateError(err);
    final (start, end) = _trim(ss);
    final bg = doc['canvas']['background'] as Map<String, dynamic>;
    final sw = Stopwatch()..start();
    final r = await MediaService.exportVideo({
      'src': clip,
      'overlay': overlay,
      'width': even(fw * scale),
      'height': even(fh * scale),
      'fit': bg['fit'] ?? 'cover',
      'focusX': (bg['focus']?['x'] as num?)?.toDouble() ?? 0.5,
      'focusY': (bg['focus']?['y'] as num?)?.toDouble() ?? 0.5,
      'trimStart': start,
      'trimEnd': math.min(end, start + maxExportSeconds),
      'audio': true,
    });
    debugPrint('[chameleon] CC_EXPORT_MP4 $r in ${sw.elapsedMilliseconds} ms');
    final mb = ((r['bytes'] as num) / (1024 * 1024)).toStringAsFixed(1);
    return ExportOutcome(r['saved'] as String?, 'Saved MP4 · $mb MB · ${((r['durationMs'] as num) / 1000).toStringAsFixed(1)} s');
  }

  Future<ExportOutcome> _exportPng(EditorSession ss) async {
    widget.state.saveCurrent();
    final dir = await getTemporaryDirectory();
    final name = 'chameleon-${DateTime.now().millisecondsSinceEpoch}.png';
    final path = '${dir.path}/$name';
    final sw = Stopwatch()..start();
    final err = await ss.exportPng(path);
    debugPrint('[chameleon] CC_EXPORT png in ${sw.elapsedMilliseconds} ms err=$err');
    if (err != null) throw StateError(err);
    final saved = await MediaService.savePng(path, name);
    return ExportOutcome(saved, 'Saved PNG to ${saved ?? path}');
  }
}

class _Checker extends CustomPainter {
  const _Checker();
  @override
  void paint(Canvas canvas, Size size) {
    const cell = 12.0;
    final a = Paint()..color = const Color(0xFFE4DDD2), b = Paint()..color = const Color(0xFFF6F2EB);
    canvas.drawRect(Offset.zero & size, b);
    for (var y = 0.0; y < size.height; y += cell) {
      for (var x = ((y / cell).round().isEven ? 0.0 : cell); x < size.width; x += cell * 2) {
        canvas.drawRect(Rect.fromLTWH(x, y, cell, cell), a);
      }
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
