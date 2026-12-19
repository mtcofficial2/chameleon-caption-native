import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../crop.dart';
import '../engine/engine.dart';
import '../media.dart';
import '../phase2.dart';
import '../wave2c.dart';
import '../wave3a.dart';
import 'wave2c_widgets.dart';
import 'wave3c_widgets.dart';
import '../wave3c.dart';
import 'export_progress_screen.dart';
import 'pro_widgets.dart';
import 'theme.dart';

/// Result of one export: the saved MediaStore location (shareable) and a short summary.
class ExportOutcome {
  const ExportOutcome(this.saved, this.summary);
  final String? saved;
  final String summary;
}

/// What the Export & Share sheet can ask the editor to do.
class ExportActions {
  const ExportActions({required this.single, required this.batch, this.cover, this.background, this.slides, this.slideCount = 0, this.clipMissing, this.relink, this.reel, this.pickMusic, this.still, this.slidesVideo, this.projectMusic, this.extractAudio});

  /// v2.2.2: video projects -> audio only (M4A AAC or WAV PCM) into Music/Chameleon.
  final Future<ExportOutcome> Function(AudioFormat format)? extractAudio;

  /// v2.2.0: still image format for PNG exports (Photo / Text Card / carousel slides). null = PNG only (video projects).
  final ValueNotifier<StillFormat>? still;

  /// v2.2.0: carousel -> one MP4 slideshow (seconds per slide, transition, preset, music path or null, status line).
  final Future<ExportOutcome> Function(SlideshowSettings settings, ExportPreset preset, String? audio, void Function(String) status)? slidesVideo;

  /// v2.2.0: the project's own background music track (used by the carousel video unless the user picks another).
  final String? projectMusic;
  /// v2.1.2: true when the video project's clip file is gone from this phone (needs a re-link before export).
  final bool Function()? clipMissing;
  /// v2.1.2: opens the video picker, replaces the clip and clears stale segments. Returns true on success.
  final Future<bool> Function()? relink;
  /// v2.1.4: any non-video project -> MP4 (default 8 s Zoom In & Out); [pickMusic] returns an audio path or null.
  final Future<ExportOutcome> Function(ExportPreset preset, String? audio)? reel;
  final Future<String?> Function()? pickMusic;
  /// Carousel: exports every slide as numbered PNGs (slide_01.png, ...).
  final Future<List<ExportOutcome>> Function(void Function(String) status)? slides;
  final int slideCount;
  final Future<ExportOutcome> Function(bool mp4, ExportPreset preset) single;
  final Future<List<ExportOutcome>> Function(bool mp4, ExportPreset preset, List<String> ratios, void Function(String) status) batch;
  final Future<ExportOutcome> Function()? cover;
  final Future<void> Function(ExportPreset preset, List<String> ratios)? background;
}

/// Screen 7: Export & Share. PNG (C++ renderer) or MP4 (hardware MediaCodec via VideoExporter.kt) with
/// platform presets, multi-ratio batch, cover frame, background queue and the companion post caption.
Future<void> showExportSheet(BuildContext context, {required EditorSession session, required ExportActions actions, required VoidCallback onChanged, ui.Image? preview}) {
  return showProSheet(context, heightFactor: 0.9, builder: (_) => _ExportSheet(session: session, actions: actions, onChanged: onChanged, preview: preview));
}

class _ExportSheet extends StatefulWidget {
  const _ExportSheet({required this.session, required this.actions, required this.onChanged, this.preview});
  final EditorSession session;
  final ExportActions actions;
  final VoidCallback onChanged;
  final ui.Image? preview;
  @override
  State<_ExportSheet> createState() => _ExportSheetState();
}

class _ExportSheetState extends State<_ExportSheet> {
  late bool _mp4 = _isVideo || widget.actions.reel != null;  // photo / blog / card projects open on Video (MP4)
  String? _musicPath;
  bool get _canReel => !_isVideo && widget.actions.reel != null;
  bool get _reel => _mp4 && _canReel;
  bool get _batchOn => _batch && _fixed && !_reel;
  MotionSettings get _motion => MotionSettings.fromJson(doc['motion']);
  void _setMotion(MotionSettings m) {
    widget.session.set('/motion', m.toJson());
    widget.onChanged();
    setState(() {});
  }
  bool _busy = false;
  bool _batch = false;
  SlideshowSettings _show = const SlideshowSettings();
  bool _useProjectMusic = true;
  String? get _slideMusic => _musicPath ?? (_useProjectMusic ? widget.actions.projectMusic : null);

  Widget _stillFormatSection(ValueNotifier<StillFormat> still) => ValueListenableBuilder<StillFormat>(
        valueListenable: still,
        builder: (_, f, __) => ProSection(
          key: const ValueKey('still-format-section'),
          label: 'Image format',
          trailing: Text(f.label, key: const ValueKey('still-format-summary'), style: Pro.mono.copyWith(fontSize: 11)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            SegmentedButton<bool>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(value: false, label: Text('PNG (Lossless)', key: ValueKey('still-png'))),
                ButtonSegment(value: true, label: Text('JPEG (Compact)', key: ValueKey('still-jpeg'))),
              ],
              selected: {f.jpeg},
              onSelectionChanged: _busy ? null : (v) => still.value = v.first ? StillFormat.jpeg(f.quality) : const StillFormat.png(),
            ),
            if (f.jpeg) ...[
              const SizedBox(height: 8),
              Wrap(spacing: 8, children: [
                for (final q in JpegQuality.values)
                  ChoiceChip(key: ValueKey('jpeg-q-${q.name}'), label: Text(q.label), selected: f.quality == q, onSelected: _busy ? null : (_) => still.value = StillFormat.jpeg(q)),
              ]),
              const SizedBox(height: 6),
              const Text('Smaller .jpg files for WhatsApp and slow connections (no transparency). PNG stays lossless.', style: Pro.caption),
            ],
          ]),
        ),
      );

  Widget _carouselVideoControls() {
    final pm = widget.actions.projectMusic;
    return Column(key: const ValueKey('carousel-video-controls'), crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const SizedBox(height: 10),
      const Text('Seconds per slide', style: Pro.caption),
      const SizedBox(height: 6),
      Wrap(spacing: 8, children: [
        for (final n in SlideshowSettings.secondChoices)
          ChoiceChip(key: ValueKey('slide-secs-$n'), label: Text('${n}s'), selected: _show.secondsPerSlide == n, onSelected: _busy ? null : (_) => setState(() => _show = _show.copyWith(secondsPerSlide: n))),
      ]),
      const SizedBox(height: 8),
      const Text('Transition', style: Pro.caption),
      const SizedBox(height: 6),
      Wrap(spacing: 8, children: [
        for (final t in SlideshowTransition.values)
          ChoiceChip(key: ValueKey('slide-tr-${t.id}'), label: Text(t.label), selected: _show.transition == t, onSelected: _busy ? null : (_) => setState(() => _show = _show.copyWith(transition: t))),
      ]),
      const SizedBox(height: 6),
      Row(children: [
        const Icon(Icons.music_note_outlined, size: 18),
        const SizedBox(width: 8),
        Expanded(child: Text(_slideMusic == null ? 'No background music' : 'Music: ${_slideMusic!.split('/').last} (fades in & out)', key: const ValueKey('carousel-music-label'), style: Pro.caption, overflow: TextOverflow.ellipsis)),
        if (widget.actions.pickMusic != null || pm != null)
          TextButton(
            key: const ValueKey('carousel-music'),
            onPressed: _busy
                ? null
                : () async {
                    if (_slideMusic != null) {
                      setState(() {
                        _musicPath = null;
                        _useProjectMusic = false;
                      });
                      return;
                    }
                    final p = await widget.actions.pickMusic?.call();
                    if (mounted) setState(() => _musicPath = p);
                  },
            child: Text(_slideMusic == null ? 'Add music' : 'Remove'),
          ),
      ]),
      const SizedBox(height: 6),
      FilledButton.icon(
        key: const ValueKey('export-carousel-video'),
        onPressed: _busy ? null : () => _run(() async => [await widget.actions.slidesVideo!(_show, _chosen, _slideMusic, (s) { if (mounted) setState(() => _status = s); })]),
        icon: const Icon(Icons.slideshow_outlined, size: 18),
        label: Text('Export Carousel as Video (MP4) · ${_show.durationSec(widget.actions.slideCount).round()}s'),
      ),
    ]);
  }
  final Set<String> _ratios = {'9/16', '4/5', '1/1'};
  List<ExportOutcome> _done = const [];
  String? _error, _status;
  late final _caption = TextEditingController(text: postCaption(doc));

  Map<String, dynamic> get doc => widget.session.document;
  bool get _isVideo => doc['kind'] == 'video';
  bool get _fixed => doc['kind'] != 'caption-card';
  ExportPreset get _preset {
    final v = doc['video'] as Map<String, dynamic>?;
    final p = v?['exportPreset'];
    if (p != null) return ExportPreset.fromId(p);
    return '${v?['exportQuality'] ?? '1080'}' == '720' ? ExportPreset.fast720 : ExportPreset.pro1080;
  }
  ExportPreset _chosen = ExportPreset.pro1080;

  @override
  void initState() {
    super.initState();
    _chosen = _preset;
    widget.actions.still?.addListener(_onStill);
  }

  void _onStill() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    widget.actions.still?.removeListener(_onStill);
    _caption.dispose();
    super.dispose();
  }

  Widget _row(String k, String v) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 7),
        child: Row(children: [
          Expanded(child: Text(k, style: Pro.body.copyWith(color: Pro.text2))),
          Text(v, style: Pro.bodyStrong.copyWith(fontFeatures: Pro.tabular)),
        ]),
      );

  Future<void> _run(Future<List<ExportOutcome>> Function() job) async {
    setState(() { _busy = true; _error = null; _done = const []; _status = null; });
    final layout = widget.session.layout();
    final fw = (layout['frame']['width'] as num?)?.toDouble() ?? 9;
    final fh = (layout['frame']['height'] as num?)?.toDouble() ?? 16;
    final crop = MediaCrop.of(widget.session.document);
    final aspect = fh <= 0 ? 9 / 16 : (crop.isActive ? (fw * crop.width) / (fh * crop.height) : fw / fh);
    final progress = ValueNotifier<double>(0);
    final status = ValueNotifier<String>(_mp4 ? 'Exporting video… Keep Chameleon Studio open' : 'Exporting… Keep Chameleon Studio open');
    final done = ValueNotifier<bool>(false);
    final error = ValueNotifier<String?>(null);
    void syncProgress() => progress.value = MediaService.exportProgress.value;
    MediaService.exportProgress.addListener(syncProgress);
    final overlay = mounted
        ? showExportProgressScreen(
            context,
            aspectRatio: aspect,
            progress: progress,
            status: status,
            done: done,
            error: error,
            preview: widget.preview,
            onCancel: () {
              MediaService.cancelExport().catchError((Object _) {});
            },
            onShare: () {
              final saved = [for (final d in _done) if (d.saved != null) d.saved!];
              if (saved.isEmpty) return;
              (saved.length == 1 ? MediaService.share(saved.first) : MediaService.shareMany(saved)).catchError((Object _) {});
            },
          )
        : Future<void>.value();
    await WidgetsBinding.instance.endOfFrame;
    try {
      final r = await job();
      HapticFeedback.mediumImpact();
      progress.value = 1;
      status.value = r.isEmpty ? 'Saved' : r.first.summary;
      done.value = true;
      if (mounted) setState(() => _done = r);
    } on PlatformException catch (e) {
      final msg = e.code == 'cancelled' ? 'Export cancelled' : 'Export failed: ${e.message}';
      error.value = msg;
      if (mounted) setState(() => _error = msg);
    } on Object catch (e) {
      error.value = 'Export failed: $e';
      if (mounted) setState(() => _error = 'Export failed: $e');
    } finally {
      MediaService.exportProgress.removeListener(syncProgress);
      if (mounted) setState(() { _busy = false; _status = null; });
      await overlay;
      progress.dispose();
      status.dispose();
      done.dispose();
      error.dispose();
    }
  }

  void _go() {
    final a = widget.actions;
    if (_reel) {
      _run(() async => [await a.reel!(_chosen, _musicPath)]);
    } else if (_batchOn && _ratios.isNotEmpty) {
      _run(() => a.batch(_mp4, _chosen, _ratios.toList(), (s) { if (mounted) setState(() => _status = s); }));
    } else {
      _run(() async => [await a.single(_mp4, _chosen)]);
    }
  }

  bool get _missing => _isVideo && (widget.actions.clipMissing?.call() ?? false);
  bool get _errorIsMissingClip {
    final e = _error;
    return e != null && (e.contains('no longer on this phone') || e.contains('has no file') || e.contains('Choose a video first') || e.contains('instantiate extractor'));
  }

  Future<void> _relink() async {
    final r = widget.actions.relink;
    if (r == null || _busy) return;
    final ok = await r();
    if (!mounted) return;
    setState(() {
      if (ok) _error = null;
    });
    if (ok) {
      widget.onChanged();
      proToast(context, 'Video re-linked · tap Export & Save');
    }
  }

  Future<void> _background() async {
    final bg = widget.actions.background;
    if (bg == null) return;
    await bg(_chosen, _batchOn ? _ratios.toList() : const []);
    if (mounted) {
      proToast(context, 'Exporting in background — keep editing');
      Navigator.of(context).maybePop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final layout = widget.session.layout();
    final fw = (layout['frame']['width'] as num).toDouble(), fh = (layout['frame']['height'] as num).toDouble();
    final v = doc['video'] as Map<String, dynamic>?;
    final start = ((v?['trimStart'] as num?) ?? 0).toDouble();
    var end = ((v?['trimEnd'] as num?) ?? 0).toDouble();
    if (end <= start) end = ((v?['sourceDuration'] as num?) ?? 0).toDouble();
    final dur = _reel ? _motion.durationSec.toDouble() : (end - start).clamp(0.0, 180.0);
    final plan = presetPlan(_chosen, fw, fh, dur);
    final crop = MediaCrop.of(doc);
    final cropped = croppedExportSize(_mp4 ? plan.width : fw.round(), _mp4 ? plan.height : fh.round(), crop);
    final outW = cropped.width, outH = cropped.height;
    final aspect = crop.isActive ? '$outW:$outH' : (doc['kind'] == 'caption-card' ? 'Card' : '${doc['canvas']['aspectRatio'] ?? '9/16'}'.replaceAll('/', ':'));
    final count = _batchOn ? _ratios.length : 1;
    return PopScope(
      canPop: !_busy,
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        ProSheetHeader(title: 'Export & Share', onClose: _busy ? () {} : null),
        Flexible(
          child: ListView(shrinkWrap: true, padding: const EdgeInsets.only(bottom: 8), children: [
            ProSection(
              first: true,
              label: 'Format',
              trailing: _reel ? Text(_motion.summary, key: const ValueKey('format-summary'), style: Pro.mono.copyWith(fontSize: 11)) : null,
              child: SegmentedButton<bool>(
                showSelectedIcon: false,
                segments: [
                  if (_canReel) const ButtonSegment(value: true, icon: Icon(Icons.movie_outlined, size: 18), label: Text('Video (MP4)')),
                  ButtonSegment(value: false, icon: const Icon(Icons.image_outlined, size: 18), label: Text(_canReel ? 'Photo (PNG)' : 'PNG Image')),
                  if (!_canReel) ButtonSegment(value: true, enabled: _isVideo, icon: const Icon(Icons.movie_outlined, size: 18), label: const Text('MP4 Video')),
                ],
                selected: {_mp4},
                onSelectionChanged: _busy ? null : (s) => setState(() => _mp4 = s.first),
              ),
            ),
            if (_reel)
              ProSection(
                key: const ValueKey('reel-section'),
                label: 'Photo to Video',
                trailing: Text(_motion.summary, key: const ValueKey('reel-summary'), style: Pro.mono.copyWith(fontSize: 11)),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  MotionControls(motion: _motion, enabled: !_busy, onChanged: _setMotion),
                  const SizedBox(height: 6),
                  Row(children: [
                    const Icon(Icons.music_note_outlined, size: 18),
                    const SizedBox(width: 8),
                    Expanded(child: Text(_musicPath == null ? 'No background music' : 'Music: ${_musicPath!.split('/').last}', style: Pro.caption, overflow: TextOverflow.ellipsis)),
                    if (widget.actions.pickMusic != null)
                      TextButton(key: const ValueKey('reel-music'), onPressed: _busy ? null : () async { final p = _musicPath == null ? await widget.actions.pickMusic!() : null; if (mounted) setState(() => _musicPath = p); }, child: Text(_musicPath == null ? 'Add music' : 'Remove')),
                  ]),
                  const Text('The whole card (headline, badge, source credit, tweet quote, stickers, colour grade) is kept; the photo behind it slowly zooms in and out. Pick Photo (PNG) above for a lossless still.', style: Pro.caption),
                ]),
              ),
            if (_mp4)
              ProSection(
                label: 'Preset',
                child: Column(children: [
                  for (final p in ExportPreset.values)
                    RadioListTile<ExportPreset>(
                      key: ValueKey('preset-${p.id}'),
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      value: p,
                      // ignore: deprecated_member_use
                      groupValue: _chosen,
                      title: Text(p.label, style: Pro.bodyStrong),
                      subtitle: Text(p.blurb, style: Pro.caption),
                      // ignore: deprecated_member_use
                      onChanged: _busy ? null : (x) {
                        if (x == null) return;
                        setState(() => _chosen = x);
                        widget.session.set('/video/exportQuality', x == ExportPreset.fast720 ? '720' : '1080');
                        widget.onChanged();
                      },
                    ),
                ]),
              ),
            if (_fixed && !_reel)
              ProSection(
                label: 'Multi-ratio batch',
                trailing: Switch(key: const ValueKey('batch-toggle'), value: _batch, onChanged: _busy ? null : (b) => setState(() => _batch = b)),
                child: _batch
                    ? Wrap(spacing: 8, children: [
                        for (final r in batchRatios)
                          ProPill(key: ValueKey('ratio-$r'), label: ratioLabel(r), on: _ratios.contains(r), onTap: _busy ? null : () => setState(() => _ratios.contains(r) ? _ratios.remove(r) : _ratios.add(r))),
                      ])
                    : Text('Export 9:16, 4:5 and 1:1 in one tap', style: Pro.caption),
              ),
            if (widget.actions.still != null && (!_mp4 || widget.actions.slides != null)) _stillFormatSection(widget.actions.still!),
            if (_isVideo && widget.actions.extractAudio != null)
              ExtractAudioSection(busy: _busy, onExtract: (f) => _run(() async => [await widget.actions.extractAudio!(f)])),
            if (widget.actions.slides != null)
              ProSection(
                label: 'Carousel',
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Align(
                    alignment: Alignment.centerLeft,
                    child: FilledButton.icon(
                      key: const ValueKey('export-all-slides'),
                      onPressed: _busy ? null : () => _run(() => widget.actions.slides!((s) { if (mounted) setState(() => _status = s); })),
                      icon: const Icon(Icons.collections_outlined, size: 18),
                      label: Text('Export All Slides (${widget.actions.slideCount} ${widget.actions.still?.value.jpeg == true ? 'JPEGs' : 'PNGs'})'),
                    ),
                  ),
                  if (widget.actions.slidesVideo != null) _carouselVideoControls(),
                ]),
              ),
            ProSection(label: 'Summary', child: Column(children: [
              _row('Aspect ratio', count > 1 ? normalizeBatch(_ratios).map(ratioLabel).join(' · ') : aspect),
              if (count == 1) _row('Dimensions', '$outW × $outH'),
              if (_mp4) _row('Duration', clock(dur)),
              if (_mp4) _row('Bitrate', '${(plan.videoBps / 1e6).toStringAsFixed(1)} Mbps'),
              if (_mp4) _row('Estimated size', '~${plan.estimatedMb.toStringAsFixed(1)} MB${count > 1 ? ' each' : ''}'),
              _row(_mp4 ? 'Encoder' : 'Renderer', _mp4 ? 'Hardware H.264' : (_isVideo ? 'C++ core · transparent overlay' : 'C++ core · PNG')),
            ])),
            ProSection(
              label: 'Post caption',
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                TextField(
                  key: const ValueKey('export-post-caption'),
                  controller: _caption,
                  minLines: 2,
                  maxLines: 4,
                  decoration: const InputDecoration(hintText: 'Social post text & #hashtags (saved with the project)'),
                  onChanged: (t) { setPostCaption(widget.session, t); widget.onChanged(); },
                ),
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerLeft,
                  child: OutlinedButton.icon(
                    key: const ValueKey('export-copy-caption'),
                    onPressed: () { Clipboard.setData(ClipboardData(text: _caption.text)); HapticFeedback.selectionClick(); proToast(context, 'Caption copied'); },
                    icon: const Icon(Icons.copy_rounded, size: 16),
                    label: const Text('Copy caption'),
                  ),
                ),
              ]),
            ),
            if (_busy)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  if (_status != null) Padding(padding: const EdgeInsets.only(bottom: 6), child: Text(_status!, key: const ValueKey('batch-status'), style: Pro.caption)),
                  _mp4
                      ? ValueListenableBuilder<double>(
                          valueListenable: MediaService.exportProgress,
                          builder: (_, p, child) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                            LinearProgressIndicator(key: const ValueKey('export-progress'), value: p, minHeight: 4, borderRadius: BorderRadius.circular(2)),
                            const SizedBox(height: 8),
                            Text('${(p * 100).round()}% · encoding on this phone', style: Pro.mono),
                          ]),
                        )
                      : const LinearProgressIndicator(minHeight: 4),
                ]),
              ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 4),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(_error!, style: Pro.caption.copyWith(color: Pro.red)),
                  if (_errorIsMissingClip && widget.actions.relink != null && !_missing)
                    TextButton.icon(
                      key: const ValueKey('export-relink-error'),
                      onPressed: _busy ? null : _relink,
                      icon: const Icon(Icons.link_rounded, size: 18),
                      label: const Text('Re-link video'),
                    ),
                ]),
              ),
            for (final d in _done)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 4),
                child: Row(children: [
                  const Icon(Icons.check_circle_outline, size: 18, color: Pro.ok),
                  const SizedBox(width: 8),
                  Expanded(child: Text(d.summary, style: Pro.caption)),
                ]),
              ),
          ]),
        ),
        Container(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
          decoration: const BoxDecoration(border: Border(top: Pro.hairline)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (_missing && widget.actions.relink != null) ...[
              MissingClipNotice(onRelink: _busy ? null : _relink),
              const SizedBox(height: 10),
            ],
            if (_busy && _mp4)
              Row(children: [
                Expanded(child: OutlinedButton(key: const ValueKey('export-cancel'), onPressed: MediaService.cancelExport, child: const Text('Cancel'))),
              ])
            else
              FilledButton.icon(
                key: const ValueKey('export-save'),
                onPressed: _busy || (_batchOn && _ratios.isEmpty) ? null : _go,
                icon: _busy ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white)) : const Icon(Icons.download_rounded, size: 18),
                label: Text(count > 1 ? 'Export $count ratios & Save' : 'Export & Save'),
              ),
            const SizedBox(height: 10),
            Row(children: [
              Expanded(
                child: OutlinedButton.icon(
                  key: const ValueKey('export-share'),
                  onPressed: _done.where((d) => d.saved != null).isEmpty || _busy
                      ? null
                      : () {
                          HapticFeedback.selectionClick();
                          final saved = [for (final d in _done) if (d.saved != null) d.saved!];
                          (saved.length == 1 ? MediaService.share(saved.first) : MediaService.shareMany(saved)).catchError((Object e) {
                            if (mounted) setState(() => _error = 'Could not share: $e');
                          });
                        },
                  icon: const Icon(Icons.ios_share_rounded, size: 18),
                  label: Text(_done.length > 1 ? (widget.actions.slides != null && _done.every((d) => d.summary.startsWith('Slide ')) ? 'Share All Slides' : 'Share all') : 'Share'),
                ),
              ),
              if (widget.actions.cover != null) ...[
                const SizedBox(width: 10),
                Expanded(
                  child: OutlinedButton.icon(
                    key: const ValueKey('export-cover'),
                    onPressed: _busy ? null : () => _run(() async => [await widget.actions.cover!()]),
                    icon: const Icon(Icons.photo_size_select_actual_outlined, size: 18),
                    label: const Text('Cover frame'),
                  ),
                ),
              ],
            ]),
            if (_mp4 && widget.actions.background != null) ...[
              const SizedBox(height: 8),
              TextButton.icon(
                key: const ValueKey('export-background'),
                onPressed: _busy ? null : _background,
                icon: const Icon(Icons.layers_outlined, size: 18),
                label: const Text('Export in background'),
              ),
            ],
          ]),
        ),
      ]),
    );
  }
}


/// v2.1.2: amber notice shown above Export & Save when the project's video file is gone from this phone.
class MissingClipNotice extends StatelessWidget {
  const MissingClipNotice({super.key, required this.onRelink});
  final VoidCallback? onRelink;
  @override
  Widget build(BuildContext context) {
    return Container(
      key: const ValueKey('export-missing-clip'),
      padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
      decoration: BoxDecoration(
        color: const Color(0x26FFB020),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFFFFB020)),
      ),
      child: Row(children: [
        const Icon(Icons.warning_amber_rounded, color: Color(0xFFFFB020), size: 20),
        const SizedBox(width: 8),
        Expanded(child: Text('This project\'s video file is no longer on this phone. Re-link it to export.', style: Pro.caption)),
        const SizedBox(width: 6),
        FilledButton.tonalIcon(
          key: const ValueKey('export-relink'),
          onPressed: onRelink,
          icon: const Icon(Icons.link_rounded, size: 18),
          label: const Text('Re-link video'),
        ),
      ]),
    );
  }
}

/// v2.1.2: non-intrusive pill on the editor canvas when a video project's clip file is missing.
class MissingClipPill extends StatelessWidget {
  const MissingClipPill({super.key, required this.onTap});
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) {
    return Material(
      key: const ValueKey('editor-missing-clip'),
      color: const Color(0xE6B45309),
      shape: const StadiumBorder(),
      child: InkWell(
        customBorder: const StadiumBorder(),
        onTap: onTap,
        child: const Padding(
          padding: EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.link_off_rounded, color: Colors.white, size: 16),
            SizedBox(width: 6),
            Text('Video file missing · Re-link', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 13)),
          ]),
        ),
      ),
    );
  }
}
