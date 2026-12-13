import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../engine/engine.dart';
import '../media.dart';
import '../phase3.dart';
import '../wave2b.dart';
import '../wave2d.dart';
import 'pro_widgets.dart';
import 'theme.dart';
import 'wave2b_widgets.dart';

Map<String, dynamic> _video(EditorSession s) => (s.document['video'] as Map?)?.cast<String, dynamic>() ?? <String, dynamic>{};

// ---------------------------------------------------------------- Style: Card entrance (#13)
class CardEntranceSection extends StatefulWidget {
  const CardEntranceSection({super.key, required this.session, required this.onChanged});
  final EditorSession session;
  final VoidCallback onChanged;
  @override
  State<CardEntranceSection> createState() => _CardEntranceSectionState();
}

class _CardEntranceSectionState extends State<CardEntranceSection> with SingleTickerProviderStateMixin {
  late final _ctl = AnimationController(vsync: this, duration: const Duration(milliseconds: 650));
  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cur = CardAnimation.fromId(_video(widget.session)['cardAnimation']);
    return ProSection(
      label: 'Card entrance',
      trailing: Text('MP4 · 0.65 s', style: Pro.mono.copyWith(fontSize: 11)),
      child: Row(children: [
        Expanded(
          child: Wrap(spacing: 8, runSpacing: 8, children: [
            for (final a in CardAnimation.values)
              ProPill(
                key: ValueKey('anim-${a.id}'),
                label: a.label,
                on: cur == a,
                onTap: () {
                  HapticFeedback.selectionClick();
                  if (widget.session.set('/video/cardAnimation', a.id)) widget.onChanged();
                  setState(() {});
                  _ctl.forward(from: 0);
                },
              ),
          ]),
        ),
        // instant preview of the entrance
        SizedBox(
          width: 54,
          height: 72,
          child: DecoratedBox(
            decoration: BoxDecoration(color: Pro.control, borderRadius: BorderRadius.circular(6), border: Border.all(color: Pro.line)),
            child: AnimatedBuilder(
              animation: _ctl,
              builder: (context, _) {
                final (alpha, dy) = cardAnimAt(cur, _ctl.isAnimating || _ctl.value > 0 ? _ctl.value * cardAnimSeconds : cardAnimSeconds);
                return Align(
                  alignment: Alignment(0, 0.55 + dy * 2 * 72 / 36),
                  child: Opacity(opacity: alpha, child: Container(width: 40, height: 14, decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(2), border: const Border(top: BorderSide(color: Pro.accent, width: 3))))),
                );
              },
            ),
          ),
        ),
      ]),
    );
  }
}

// ---------------------------------------------------------------- Media: speed (#9) + audio mixer (#8)
List<Widget> speedAndAudioSections(BuildContext context, EditorSession s, VoidCallback changed, VoidCallback rebuild) {
  final v = _video(s);
  final speed = snapSpeed(v['playbackSpeed']);
  final vol = ((v['clipVolume'] as num?) ?? 1).toDouble();
  final fadeIn = ((v['audioFadeInSec'] as num?) ?? 0).toDouble();
  final fadeOut = ((v['audioFadeOutSec'] as num?) ?? 0).toDouble();
  final bgName = v['bgAudioName'] as String?;
  final bgPath = v['bgAudioPath'] as String?;
  final bgVol = ((v['bgAudioVolume'] as num?) ?? 0.25).toDouble();
  void put(String p, Object? x) {
    if (s.set(p, x)) changed();
    rebuild();
  }

  return [
    ProSection(
      label: 'Playback speed · natural pitch',
      trailing: Text(speedLabel(speed), style: Pro.mono.copyWith(color: speed == 1 ? Pro.text2 : Pro.accent)),
      child: Wrap(spacing: 8, runSpacing: 8, children: [
        for (final x in speedPresetsFor(speed)) ProPill(key: ValueKey('speed-$x'), dense: true, label: speedLabel(x), on: speed == x, onTap: () => put('/video/playbackSpeed', x)),
      ]),
    ),
    ProSection(
      label: 'Audio',
      trailing: Text(AudioMix.of(v).passthrough && !phaseDNeedsMix(s.document) ? 'Original' : 'Mixed', style: Pro.mono.copyWith(fontSize: 11)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        ProSlider(
          label: vol > 1 ? 'Clip volume · Voice boost' : 'Clip volume',
          value: vol * 100,
          min: 0,
          max: 200,
          format: (x) => '${x.round()}%',
          onStart: s.beginGroup,
          onEnd: s.endGroup,
          onChanged: (x) => put('/video/clipVolume', (x / 5).round() * 5 / 100),
        ),
        ProToggle(label: 'Fade in (0.5 s)', value: fadeIn > 0, onChanged: (b) => put('/video/audioFadeInSec', b ? 0.5 : 0)),
        ProToggle(label: 'Fade out (1 s)', value: fadeOut > 0, onChanged: (b) => put('/video/audioFadeOutSec', b ? 1.0 : 0)),
        const SizedBox(height: 8),
        Row(children: [
          const Icon(Icons.music_note_rounded, size: 18, color: Pro.text2),
          const SizedBox(width: 8),
          Expanded(child: Text(bgPath == null ? 'No background track' : (bgName ?? 'Background track'), maxLines: 1, overflow: TextOverflow.ellipsis, style: Pro.body)),
          if (bgPath != null)
            TextButton(
              key: const ValueKey('remove-music'),
              onPressed: () {
                s.beginGroup();
                s.set('/video/bgAudioPath', null);
                s.set('/video/bgAudioName', null);
                s.endGroup();
                changed();
                rebuild();
              },
              child: const Text('Remove'),
            ),
          OutlinedButton(
            key: const ValueKey('pick-music'),
            onPressed: () async {
              final r = await MediaService.pickAudio();
              if (r == null) return;
              s.beginGroup();
              s.set('/video/bgAudioPath', r['path']);
              s.set('/video/bgAudioName', '${r['name'] ?? 'Music'}');
              s.endGroup();
              changed();
              rebuild();
            },
            child: Text(bgPath == null ? 'Pick track' : 'Change'),
          ),
        ]),
        if (bgPath != null)
          ProSlider(
            label: 'Music volume (loops)',
            value: bgVol * 100,
            min: 0,
            max: 100,
            format: (x) => '${x.round()}%',
            onStart: s.beginGroup,
            onEnd: s.endGroup,
            onChanged: (x) => put('/video/bgAudioVolume', x.round() / 100),
          ),
        const Padding(padding: EdgeInsets.only(top: 6), child: Text('Untouched audio exports instantly (passthrough). Volume, fades, speed, music or multiple clips are mixed on the phone.', style: Pro.caption)),
      ]),
    ),
  ];
}

// ---------------------------------------------------------------- Subtitles sheet (#6)
/// On-device whisper.cpp transcription (WhisperPlugin.kt): audio decoded straight from the clip file.
class WhisperService {
  static const _ch = MethodChannel('chameleon/whisper');
  static const _events = EventChannel('chameleon/whisper/progress');
  static Stream<WhisperProgress> progress() => _events.receiveBroadcastStream().map(WhisperProgress.fromEvent);

  /// {status: done|cancelled, cues: JSON}. Throws PlatformException with a readable message on errors.
  static Future<Map<String, dynamic>> transcribe(List<VideoSegment> segments, {String model = 'tiny', String language = 'auto'}) async =>
      (await _ch.invokeMethod<Map>('transcribe', {
        'segments': [for (final g in segments) g.toJson()],
        'model': model,
        'language': language,
      }))?.cast<String, dynamic>() ??
      const {'status': 'cancelled'};
  static Future<void> cancel() => _ch.invokeMethod('cancel');
  static Future<Set<String>> downloadedModels() async {
    final l = await _ch.invokeMethod<List>('models') ?? const [];
    return {for (final m in l) if (m is Map && m['downloaded'] == true) '${m['id']}'};
  }
}

/// Inline stage / percentage / Cancel card shown while Auto-caption runs.
class WhisperProgressCard extends StatelessWidget {
  const WhisperProgressCard({super.key, required this.progress, required this.onCancel});
  final WhisperProgress progress;
  final VoidCallback onCancel;
  @override
  Widget build(BuildContext context) {
    final indeterminate = progress.stage == WhisperStage.loadingModel || (progress.stage == WhisperStage.transcribing && progress.progress <= 0);
    return Container(
      key: const ValueKey('whisper-progress'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: Pro.accent.withAlpha(20), borderRadius: BorderRadius.circular(12), border: Border.all(color: Pro.accent.withAlpha(90))),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
        Row(children: [
          Expanded(child: Text(progress.stage.label, style: Pro.body.copyWith(fontWeight: FontWeight.w600))),
          if (!indeterminate) Text('${progress.percent}%', style: Pro.mono),
          const SizedBox(width: 8),
          TextButton(key: const ValueKey('whisper-cancel'), onPressed: onCancel, child: const Text('Cancel')),
        ]),
        const SizedBox(height: 6),
        ClipRRect(borderRadius: BorderRadius.circular(4), child: LinearProgressIndicator(minHeight: 6, value: indeterminate ? null : progress.progress)),
        if (progress.message.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 6), child: Text(progress.message, style: Pro.caption)),
      ]),
    );
  }
}

/// Hooks the editor gives the subtitles sheet: timeline position, playback and the edit's clip segments.
class SubtitleHooks {
  const SubtitleHooks({required this.timelineMs, required this.play, required this.pause, this.segments = _noSegments});
  final int Function() timelineMs;
  final Future<void> Function() play, pause;
  final List<VideoSegment> Function() segments;
  static List<VideoSegment> _noSegments() => const [];
}

Future<void> showSubtitlesSheet(BuildContext context, EditorSession s, VoidCallback changed, SubtitleHooks hooks) =>
    showProSheet(context, heightFactor: 0.75, builder: (_) => SubtitlesSheet(session: s, onChanged: changed, hooks: hooks));

class SubtitlesSheet extends StatefulWidget {
  const SubtitlesSheet({super.key, required this.session, required this.onChanged, required this.hooks});
  final EditorSession session;
  final VoidCallback onChanged;
  final SubtitleHooks hooks;
  @override
  State<SubtitlesSheet> createState() => _SubtitlesSheetState();
}

class _SubtitlesSheetState extends State<SubtitlesSheet> {
  EditorSession get s => widget.session;
  WhisperProgress? _prog;
  StreamSubscription<WhisperProgress>? _sub;
  String _model = 'tiny';
  String _lang = 'auto';
  int _nonce = 0;

  bool get _busy => _prog != null;
  List<SubtitleCue> get cues => cuesOf(_video(s));
  void _save(List<SubtitleCue> l, {bool enable = false}) {
    s.beginGroup();
    s.set('/video/subtitles', [for (final c in l) c.toJson()]);
    if (enable) s.set('/video/subtitlesEnabled', true);
    s.endGroup();
    widget.onChanged();
    setState(() {});
  }

  @override
  void dispose() {
    if (_busy) WhisperService.cancel();
    _sub?.cancel();
    super.dispose();
  }

  Future<void> _cancel() async {
    await WhisperService.cancel();
  }

  Future<void> _autoCaption() async {
    if (_busy) return;
    final segs = widget.hooks.segments();
    if (segs.isEmpty) {
      proToast(context, 'Add a video clip first.');
      return;
    }
    await widget.hooks.pause();
    setState(() => _prog = const WhisperProgress(WhisperStage.extractingAudio, 0, 'Starting…'));
    _sub = WhisperService.progress().listen((p) {
      if (mounted && p.busy) setState(() => _prog = p);
    }, onError: (_) {});
    try {
      final r = await WhisperService.transcribe(segs, model: _model, language: _lang);
      if (!mounted) return;
      if (r['status'] != 'done') {
        proToast(context, 'Auto-caption cancelled');
        return;
      }
      final l = parseWhisperCues(r['cues'] as String?);
      if (l.isNotEmpty) {
        _nonce++;
        _save(l, enable: true);
      }
      proToast(context, autoCaptionSummary(l.length));
    } on PlatformException catch (e) {
      if (mounted) proToast(context, e.message ?? 'Auto-caption failed.');
    } on Object catch (e) {
      if (mounted) proToast(context, 'Auto-caption failed: $e');
    } finally {
      await _sub?.cancel();
      _sub = null;
      if (mounted) setState(() => _prog = null);
    }
  }

  Future<void> _importSrt() async {
    final txt = await MediaService.pickText();
    if (txt == null) return;
    final l = parseSrt(txt);
    if (l.isEmpty) {
      if (mounted) proToast(context, 'No subtitles found in that file.');
      return;
    }
    _nonce++;
    _save(l, enable: true);
    if (mounted) proToast(context, 'Imported ${l.length} cues');
  }

  String _t(int ms) => clock(ms / 1000, tenths: true);

  Future<void> _exportSrt() async {
    final l = cues;
    if (l.isEmpty) {
      proToast(context, 'No cues to export yet.');
      return;
    }
    try {
      final saved = await MediaService.saveText(toSrt(l), srtFileName('${s.document['name'] ?? 'subtitles'}'));
      if (!mounted || saved == null) return;
      proToast(context, 'Saved $saved', actionLabel: 'Share', onAction: () => MediaService.share(saved));
    } on PlatformException catch (e) {
      if (mounted) proToast(context, e.message ?? 'Could not save the .srt');
    }
  }

  Future<void> _findReplace() async {
    final r = await showFindReplaceDialog(context, cues);
    if (r == null || !mounted) return;
    if (r.matches > 0) {
      _nonce++;
      _save(r.cues);
    }
    proToast(context, r.summary);
  }

  @override
  Widget build(BuildContext context) {
    final v = _video(s);
    final l = cues;
    final on = v['subtitlesEnabled'] == true;
    final style = '${v['subtitleStyle'] ?? 'boxed'}';
    final size = ((v['subtitleSize'] as num?) ?? 1).toDouble();
    return Column(mainAxisSize: MainAxisSize.min, children: [
      ProSheetHeader(title: 'Subtitles', trailing: Switch(key: const ValueKey('subs-enabled'), value: on, onChanged: (b) { if (s.set('/video/subtitlesEnabled', b)) widget.onChanged(); setState(() {}); })),
      Flexible(
        child: ListView(shrinkWrap: true, padding: const EdgeInsets.only(bottom: 24), children: [
          ProSection(first: true, label: 'Create', child: Wrap(spacing: 8, runSpacing: 8, children: [
            FilledButton.icon(
              key: const ValueKey('auto-caption'),
              onPressed: _busy ? null : _autoCaption,
              icon: const Icon(Icons.auto_awesome_rounded, size: 18),
              label: const Text('Auto-caption (on-device)'),
            ),
            OutlinedButton.icon(key: const ValueKey('import-srt'), onPressed: _importSrt, icon: const Icon(Icons.subtitles_outlined, size: 18), label: const Text('Import .srt')),
            OutlinedButton.icon(
              key: const ValueKey('add-cue'),
              onPressed: () {
                _nonce++;
                _save(addCueAt(l, widget.hooks.timelineMs()), enable: true);
              },
              icon: const Icon(Icons.add_rounded, size: 18),
              label: const Text('Add cue at playhead'),
            ),
            Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
              const Text('Model', style: Pro.caption),
              for (final m in whisperModels)
                ProPill(key: ValueKey('whisper-model-${m.id}'), label: m.title, on: _model == m.id, onTap: _busy ? null : () => setState(() => _model = m.id)),
            ]),
            Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
              const Text('Language', style: Pro.caption),
              for (final (code, name) in whisperLanguages.take(2))
                ProPill(key: ValueKey('whisper-lang-$code'), label: name, on: _lang == code, onTap: _busy ? null : () => setState(() => _lang = code)),
              DropdownButton<String>(
                key: const ValueKey('whisper-lang-more'),
                value: whisperLanguages.skip(2).any((x) => x.$1 == _lang) ? _lang : null,
                hint: const Text('More', style: Pro.caption),
                isDense: true,
                underline: const SizedBox.shrink(),
                items: [for (final (code, name) in whisperLanguages.skip(2)) DropdownMenuItem(value: code, child: Text(name))],
                onChanged: _busy ? null : (v) => setState(() => _lang = v ?? 'auto'),
              ),
            ]),
            if (_prog != null) WhisperProgressCard(progress: _prog!, onCancel: _cancel),
            const Text('Auto-caption reads the clip\'s own audio and transcribes it on this phone with whisper.cpp — no microphone, no playback, nothing uploaded. The model downloads once. Edit any cue below.', style: Pro.caption),
          ])),
          ProSection(label: 'Style', child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Wrap(spacing: 8, children: [
              ProPill(label: 'Boxed pill', on: style == 'boxed', onTap: () { if (s.set('/video/subtitleStyle', 'boxed')) widget.onChanged(); setState(() {}); }),
              ProPill(label: 'Bottom outline', on: style == 'bottom', onTap: () { if (s.set('/video/subtitleStyle', 'bottom')) widget.onChanged(); setState(() {}); }),
            ]),
            const SizedBox(height: 10),
            WordHighlightControls(session: s, onChanged: () { widget.onChanged(); setState(() {}); }),
            ProSlider(label: 'Size', value: size * 100, min: 60, max: 180, format: (x) => '${x.round()}%', onStart: s.beginGroup, onEnd: s.endGroup,
                onChanged: (x) { if (s.set('/video/subtitleSize', x.round() / 100)) widget.onChanged(); setState(() {}); }),
            ProSlider(label: 'Position', value: (((v['subtitleY'] as num?) ?? 0.82).toDouble()) * 100, min: 5, max: 95, format: (x) => '${x.round()}%', onStart: s.beginGroup, onEnd: s.endGroup,
                onChanged: (x) { if (s.set('/video/subtitleY', x.round() / 100)) widget.onChanged(); setState(() {}); }),
          ])),
          ProSection(
            label: 'Cues',
            trailing: Text('${l.length}', style: Pro.mono),
            child: Column(children: [
              Align(
                alignment: Alignment.centerLeft,
                child: Wrap(spacing: 8, runSpacing: 6, children: [
                  OutlinedButton.icon(key: const ValueKey('export-srt'), onPressed: l.isEmpty ? null : _exportSrt, icon: const Icon(Icons.ios_share_rounded, size: 18), label: const Text('Export .srt')),
                  OutlinedButton.icon(key: const ValueKey('find-replace-btn'), onPressed: l.isEmpty ? null : _findReplace, icon: const Icon(Icons.find_replace_rounded, size: 18), label: const Text('Find & Replace')),
                ]),
              ),
              const SizedBox(height: 8),
              if (l.isEmpty) const Align(alignment: Alignment.centerLeft, child: Text('No cues yet.', style: Pro.caption)),
              for (var i = 0; i < l.length; i++)
                Padding(
                  key: ValueKey('cue-$_nonce-$i'),
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Column(children: [
                      _timeBtn(_t(l[i].startMs), () => _save([for (var j = 0; j < l.length; j++) j == i ? SubtitleCue(widget.hooks.timelineMs().clamp(0, l[i].endMs - 100), l[i].endMs, l[i].text) : l[j]])),
                      _timeBtn(_t(l[i].endMs), () => _save([for (var j = 0; j < l.length; j++) j == i ? SubtitleCue(l[i].startMs, widget.hooks.timelineMs() > l[i].startMs + 100 ? widget.hooks.timelineMs() : l[i].startMs + 1000, l[i].text) : l[j]])),
                    ]),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextFormField(
                        initialValue: l[i].text,
                        maxLength: 240,
                        minLines: 1,
                        maxLines: 3,
                        decoration: const InputDecoration(counterText: '', isDense: true),
                        onChanged: (t) {
                          final cur = cues;
                          if (i < cur.length) {
                            s.set('/video/subtitles/$i/text', t);
                            widget.onChanged();
                          }
                        },
                      ),
                    ),
                    IconButton(tooltip: 'Delete cue', onPressed: () { _nonce++; _save([...l]..removeAt(i)); }, icon: const Icon(Icons.delete_outline_rounded, size: 18)),
                  ]),
                ),
              if (l.isNotEmpty) const Align(alignment: Alignment.centerLeft, child: Text('Tap a time to set it to the playhead.', style: Pro.caption)),
            ]),
          ),
        ]),
      ),
    ]);
  }

  Widget _timeBtn(String label, VoidCallback onTap) => InkWell(
        onTap: onTap,
        child: Padding(padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 6), child: Text(label, style: Pro.mono.copyWith(fontSize: 11, color: Pro.accent))),
      );
}

/// The active subtitle drawn over the live preview, matching VideoExporter.renderSubtitle.
class SubtitleOverlay extends StatelessWidget {
  const SubtitleOverlay({super.key, required this.video, required this.timelineMs});
  final Map<String, dynamic> video;
  final int timelineMs;
  @override
  Widget build(BuildContext context) {
    if (video['subtitlesEnabled'] != true) return const SizedBox.shrink();
    final cue = cueAt(cuesOf(video), timelineMs);
    if (cue == null || cue.text.trim().isEmpty) return const SizedBox.shrink();
    final boxed = video['subtitleStyle'] != 'bottom';
    final y = ((video['subtitleY'] as num?) ?? 0.82).toDouble();
    final size = ((video['subtitleSize'] as num?) ?? 1).toDouble();
    return LayoutBuilder(builder: (context, c) {
      final fs = c.maxWidth * 0.045 * size;
      final base = TextStyle(fontSize: fs, height: 1.08, fontWeight: FontWeight.w700, color: Colors.white, shadows: boxed ? null : const [Shadow(blurRadius: 3, color: Colors.black), Shadow(offset: Offset(1, 1), blurRadius: 2, color: Colors.black)]);
      final mode = WordHighlight.fromId(video['wordHighlight']);
      final hl = hexToColor(video['wordHighlightColor'] is String ? video['wordHighlightColor'] as String : defaultHighlightColor, const Color(0xFFFFD60A));
      final text = Text.rich(highlightedSubtitleSpan(cue, timelineMs, mode, hl, base), textAlign: TextAlign.center);
      return IgnorePointer(
        child: Align(
          alignment: Alignment(0, y * 2 - 1),
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: c.maxWidth * 0.84 + fs * 1.2),
            child: Container(
              key: const ValueKey('live-subtitle'),
              padding: EdgeInsets.symmetric(horizontal: fs * 0.6, vertical: fs * 0.32),
              decoration: boxed ? BoxDecoration(color: const Color(0xC8000000), borderRadius: BorderRadius.circular(fs * 0.45)) : null,
              child: text,
            ),
          ),
        ),
      );
    });
  }
}

// ---------------------------------------------------------------- Share to Chameleon dialog (Phase-2 polish)
enum ShareChoice { photoPost, quote }

/// "New Photo Post" vs "Use as Quote Screenshot" for an image shared while a project is open.
Future<ShareChoice?> showShareChoiceDialog(BuildContext context) => showDialog<ShareChoice>(
      context: context,
      builder: (ctx) => AlertDialog(
        key: const ValueKey('share-choice'),
        backgroundColor: Pro.surface,
        title: const Text('Shared image'),
        content: const Text('Start a new photo post with it, or drop it into the open project as a quote screenshot?'),
        actions: [
          TextButton(key: const ValueKey('share-new-photo'), onPressed: () => Navigator.pop(ctx, ShareChoice.photoPost), child: const Text('New Photo Post')),
          FilledButton(key: const ValueKey('share-as-quote'), onPressed: () => Navigator.pop(ctx, ShareChoice.quote), child: const Text('Use as Quote Screenshot')),
        ],
      ),
    );
