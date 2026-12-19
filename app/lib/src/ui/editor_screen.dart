import 'dart:async';
import '../wave3b.dart';
import 'wave3b_widgets.dart';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../app_state.dart';
import '../crop.dart';
import '../engine/engine.dart';
import '../media.dart';
import '../native_preview.dart';
import '../phase2.dart';
import '../phase3.dart';
import 'phase3_widgets.dart';
import 'phase2_widgets.dart';
import 'wave2_widgets.dart';
import '../wave2.dart';
import '../video_player.dart';
import 'caption_drag.dart';
import 'crop_overlay.dart';
import 'fonts.dart';
import 'inspector.dart';
import 'export_sheet.dart';
import 'export_progress_screen.dart';
import 'pro_widgets.dart';
import 'quote_edit.dart';
import 'safe_zones.dart';
import 'templates_sheet.dart';
import 'timeline.dart';
import 'editor_chrome.dart';
import 'template_actions.dart';
import '../universal_templates.dart';
import 'wave2b_widgets.dart';
import 'wave2c_widgets.dart';
import '../wave2c.dart';
import '../wave2d.dart';
import 'wave2d_widgets.dart';
import '../wave2b.dart';
import 'theme.dart';
import 'post_import_sheet.dart';
import 'x_link_sheet.dart';
import '../wave3a.dart';
import 'wave3a_widgets.dart';
import '../wave3c.dart';
import 'wave3c_widgets.dart';
import '../wave3d.dart';
import 'wave3d_widgets.dart';
import 'voiceover_track.dart';
import '../caption_motion.dart';

/// Pixel size the live editor preview is rendered at: the stage's on-screen size x devicePixelRatio, capped around
/// 720–900 px wide so interactive editing stays silky. MP4 / PNG export stays 1080 sharp.
Size previewRenderSize(double stageW, double stageH, double dpr) {
  if (stageW <= 0 || stageH <= 0) return const Size(16, 16);
  var w = (stageW * dpr).clamp(360.0, 900.0);
  var h = w * stageH / stageW;
  if (h > 1600) {
    h = 1600;
    w = h * stageW / stageH;
  }
  return Size(w.roundToDouble(), h.roundToDouble());
}

/// Cinema editor: slim utility bar, hero preview, transport, trim strip, and an icon dock whose
/// tools open a tray over the bottom of the screen. The live preview stays visible.
/// Rendering runs off the UI thread in the C++ core; video plays through a native Texture.

enum _DockTool { media, edit, sound, caption, templates, more }

class EditorScreen extends StatefulWidget {
  const EditorScreen({super.key, required this.state, this.tweetOutPath, this.tweetPhotoOutPath, this.tweetDownloadPhoto, this.tweetLoadAvatar});
  final AppState state;

  /// Test seams for **Edit Tweet** (default: the app's assets folder / network).
  final Future<String> Function()? tweetOutPath, tweetPhotoOutPath;
  final Future<String?> Function(String url, String outPath)? tweetDownloadPhoto;
  final Future<ui.Image?> Function(String? url)? tweetLoadAvatar;
  @override
  State<EditorScreen> createState() => _EditorScreenState();
}

class _EditorScreenState extends State<EditorScreen> with SingleTickerProviderStateMixin {
  late final Ticker _ticker = createTicker(_tick);
  final _sinceRequest = Stopwatch();
  final _head = TextEditingController();
  final _pub = TextEditingController();
  final _headFocus = FocusNode();
  ui.Image? _frame;
  final _frameTick = ValueNotifier<ui.Image?>(null);
  final _nativePreview = NativePreview();
  final _nativeTick = ValueNotifier<int>(0);
  int _nativeRev = -1;
  int _nativeAnimKey = -1;
  bool _nativeBusy = false;
  ui.Image? _exportPreview;
  final _exportStageKey = GlobalKey();
  // zero-lag drag: layers rendered once per document revision, card layer moved on the GPU
  CaptionDrag? _drag;
  _Layers? _layers;
  Future<void>? _layersJob;
  bool _awaitCommitFrame = false;
  Timer? _warm;
  final _liveScale = ValueNotifier<int?>(null);
  Timer? _save;
  Timer? _animPreview;
  Timer? _typePreview;
  int _lastAnimKey = -1;
  final _animClock = Stopwatch()..start();
  EditorSession? _bound;
  Size _previewPx = const Size(540, 960);
  bool _busy = false;
  // video
  NativeVideo? _video;
  List<String> _film = const [];
  final _pos = ValueNotifier<double>(0);
  bool _playing = false;
  bool _soundOn = true;
  Timer? _poll;
  _DockTool? _tool;
  String _hubPane = 'clip';
  String _captionPane = 'text';
  bool _cropEditing = false;
  MediaCrop _liveCrop = MediaCrop.identity;
  String _cropPreset = 'Free';
  bool _exporting = false;

  // multi-clip: index of the active segment and the source loaded in the player
  int _seg = 0;
  String? _loadedPath;
  bool _switching = false;
  String? _musicPath;
  String? _voSelected;
  bool _voRecording = false;
  int _voStartMs = 0, _voMs = 0;
  final _voLevels = <double>[];
  StreamSubscription<(double, int)>? _voSub;
  final _voPeaks = <String, List<double>>{};

  EditorSession? get s => widget.state.session;

  @override
  void initState() {
    EyedropperSource.current = _eyedropperImage;
    super.initState();
    VideoClock.timelineMs = () { final ss = s; return ss == null ? 0 : _timelineMs(ss); };
    VideoClock.durationMs = () { final ss = s; return ss == null ? 0 : timingDurationMs(ss.document, clip: (widget.state.engine.getPref('clip:${ss.document['id']}') as String?) ?? 'clip'); };
    _pos.addListener(_syncTimedPreview);
    widget.state.xTweets.init().then((_) {
      if (mounted) setState(() {});
    });
    widget.state.pendingShare.addListener(_askShare);
  }

  /// Share to Chameleon while a project is open: "New Photo Post" vs "Use as Quote Screenshot".
  Future<void> _askShare() async {
    final m = widget.state.pendingShare.value;
    if (m == null || !mounted) return;
    final choice = await showShareChoiceDialog(context);
    if (!identical(widget.state.pendingShare.value, m)) return;
    if (choice == ShareChoice.quote) {
      widget.state.useSharedAsQuote(m);
    } else if (choice == ShareChoice.photoPost) {
      widget.state.openShared(m, DesignKind.photoGraphic);
    } else {
      widget.state.pendingShare.value = null;
    }
  }

  Map<String, dynamic> _vid(EditorSession ss) => (ss.document['video'] as Map?)?.cast<String, dynamic>() ?? <String, dynamic>{};
  List<VideoSegment> _segs(EditorSession ss) {
    final clip = widget.state.engine.getPref('clip:${ss.document['id']}');
    return segmentsOf(_vid(ss), clip is String ? clip : null);
  }
  bool _multi(EditorSession ss) => ((_vid(ss)['segments'] as List?) ?? const []).isNotEmpty;
  double _speed(EditorSession ss) => snapSpeed(_vid(ss)['playbackSpeed']);

  /// Current edit-timeline position (ms) of the playhead.
  int _timelineMs(EditorSession ss) {
    if (!_multi(ss)) {
      final (a, _) = _trim(ss);
      return ((_pos.value - a) * 1000).round().clamp(0, 1 << 30);
    }
    return timelineMsAt(_segs(ss), _seg, (_pos.value * 1000).round());
  }

  void _setSegments(EditorSession ss, List<VideoSegment> l) {
    ss.set('/video/segments', [for (final g in l) g.toJson()]);
    _seg = _seg.clamp(0, math.max(0, l.length - 1));
    _changed();
  }

  /// Loads the active segment's source into the player when it differs.
  Future<void> _ensureSegmentLoaded(EditorSession ss, {bool seekStart = true}) async {
    final l = _segs(ss);
    if (l.isEmpty) return;
    _seg = _seg.clamp(0, l.length - 1);
    final g = l[_seg];
    if (g.path != _loadedPath) {
      _switching = true;
      try {
        await _openClip(ss, g.path, initTrim: false);
      } finally {
        _switching = false;
      }
    }
    if (seekStart) {
      await _video?.seek(g.startMs / 1000);
      _pos.value = g.startMs / 1000;
    }
    if (mounted) setState(() {});
  }

  Future<void> _syncMusic(EditorSession ss) async {
    final p = _vid(ss)['bgAudioPath'] as String?;
    try {
      if (p != _musicPath) {
        _musicPath = p;
        await NativeVideo.musicOpen(p);
      }
      await NativeVideo.musicVolume(((_vid(ss)['bgAudioVolume'] as num?) ?? 0.25).toDouble());
      final track = VoiceoverTrack.of(_vid(ss));
      final duck = track.coversTimeline(_timelineMs(ss), _speed(ss)) ? track.originalVolume : 1.0;
      await _video?.setVolume(_soundOn ? ((_vid(ss)['clipVolume'] as num?) ?? 1).toDouble() * duck : 0);
      await _video?.setSpeed(_speed(ss));
      await _syncVoPreview(ss);
    } on Object {
      // preview-only
    }
  }

  // ------------------------------------------------------------ Wave 2 Phase D: voiceover + waveform preview
  Float32List? _env;
  String? _envKey;
  bool _envLoading = false;

  /// Preview levels of the clip audio (C++ analyzer through AudioDsp.kt), recomputed when the edit changes.
  Float32List? _envelopeFor(EditorSession ss) {
    if (!waveformOf(ss.document).enabled) return null;
    final segs = [for (final g in _segs(ss)) g.toJson()];
    final key = segs.toString();
    if (key != _envKey && !_envLoading && segs.isNotEmpty) {
      _envLoading = true;
      VoiceoverService.envelope(segs).then((e) {
        _env = e;
        _envKey = key;
      }).catchError((Object _) {
        _envKey = key;
      }).whenComplete(() {
        _envLoading = false;
        if (mounted) setState(() {});
      });
    }
    return key == _envKey ? _env : null;
  }

  Future<void> _syncVoPreview(EditorSession ss, {bool? playing}) async {
    final track = VoiceoverTrack.of(_vid(ss));
    try {
      await VoiceoverService.syncPreview(
        clips: [
          for (final c in track.clips)
            {'id': c.id, 'path': c.path, 'startMs': c.startMs, 'durationMs': c.durationMs, 'inMs': c.inMs, 'outMs': c.outMs, 'volume': c.volume},
        ],
        timelineMs: _timelineMs(ss),
        playing: playing ?? _playing,
        speed: _speed(ss),
        muted: !_soundOn || _voRecording,
      );
    } on Object {
      // preview-only
    }
  }

  void _writeVo(EditorSession ss, VoiceoverTrack track) {
    ss.beginGroup();
    applyVoiceoverTrack(ss, track);
    ss.endGroup();
    _changed();
    _syncMusic(ss);
  }

  Future<void> _loadVoPeaks(VoiceoverTrack track) async {
    for (final c in track.clips) {
      if (_voPeaks.containsKey(c.id)) continue;
      try {
        final bytes = await File(c.path).readAsBytes();
        _voPeaks[c.id] = wavPeaks(bytes);
      } on Object {
        _voPeaks[c.id] = const [];
      }
    }
    if (mounted) setState(() {});
  }

  /// Record Voiceover: mic permission now (never at launch) -> video plays ducked while recording -> Stop.
  Future<void> _recordVoiceover(EditorSession ss) async {
    if (_voRecording) {
      await _stopVoiceover(ss);
      return;
    }
    try {
      if (!await VoiceoverService.requestPermission()) {
        _flash('Allow the microphone to record a voiceover.');
        return;
      }
    } on Object catch (e) {
      _flash('Microphone unavailable: $e');
      return;
    }
    if (!mounted) return;
    _voStartMs = _timelineMs(ss);
    _voMs = 0;
    _voLevels.clear();
    try {
      await VoiceoverService.start();
    } on Object catch (e) {
      _flash('Could not start recording: $e');
      return;
    }
    _voSub?.cancel();
    _voSub = VoiceoverService.levels().listen((e) {
      if (!mounted) return;
      setState(() {
        _voLevels.add(e.$1);
        if (_voLevels.length > 80) _voLevels.removeAt(0);
        _voMs = e.$2;
      });
    });
    await _video?.setVolume(0.12);
    await NativeVideo.musicVolume(0.05).catchError((Object _) {});
    if (!_playing) await _togglePlay();
    if (mounted) setState(() => _voRecording = true);
  }

  Future<void> _stopVoiceover(EditorSession ss) async {
    _voSub?.cancel();
    _voSub = null;
    Map<String, dynamic>? r;
    try {
      r = await VoiceoverService.stop();
    } on Object catch (e) {
      _flash('Could not save the recording: $e');
    }
    if (_playing) await _togglePlay();
    await _syncMusic(ss);
    if (mounted) setState(() => _voRecording = false);
    if (r == null || r['path'] == null) return;
    final clip = VoiceoverClip.recorded(r['path'] as String, _voStartMs, ((r['durationMs'] as num?) ?? _voMs).toInt(), volume: VoiceoverTrack.of(_vid(ss)).volume);
    if (!clip.hasAudio) {
      VoiceoverService.delete(clip.path).catchError((Object _) {});
      _flash('That take was too short. Hold Record a little longer.');
      return;
    }
    _writeVo(ss, VoiceoverTrack.of(_vid(ss)).adding(clip));
    _voSelected = clip.id;
    await _loadVoPeaks(VoiceoverTrack.of(_vid(ss)));
    _flash('Voiceover added at ${clock(_voStartMs / 1000)}');
  }

  void _splitAtPlayhead(EditorSession ss) {
    final l = _segs(ss);
    if (l.isEmpty) return;
    final next = splitSegment(l, _seg, (_pos.value * 1000).round());
    if (identical(next, l)) {
      _flash('Move the playhead inside the clip (at least 0.3 s from either end) to split.');
      return;
    }
    HapticFeedback.selectionClick();
    _setSegments(ss, next);
    _seg++;
    setState(() {});
  }

  Future<void> _addClip(EditorSession ss) async {
    try {
      final r = await MediaService.pickVideo();
      if (r == null || !mounted) return;
      final l = _segs(ss);
      final next = appendClip(l, r['path'] as String, (((r['duration'] as num?) ?? 0) * 1000).round());
      if (identical(next, l)) return;
      if (l.isEmpty) widget.state.engine.setPref('clip:${ss.document['id']}', r['path']);
      _setSegments(ss, next);
      _seg = next.length - 1;
      await _ensureSegmentLoaded(ss);
      _flash('Clip added · total ${clock(totalMs(next) / 1000)}');
    } on Object catch (e) {
      _flash('Could not add clip: $e');
    }
  }

  @override
  void dispose() {
    if (EyedropperSource.current == _eyedropperImage) EyedropperSource.current = null;
    VideoClock.timelineMs = null;
    VideoClock.durationMs = null;
    _pos.removeListener(_syncTimedPreview);
    widget.state.pendingShare.removeListener(_askShare);
    NativeVideo.musicClose().catchError((Object _) {});
    VoiceoverService.stopSync().catchError((Object _) {});
    _voSub?.cancel();
    _ticker.dispose();
    _save?.cancel();
    _animPreview?.cancel();
    _typePreview?.cancel();
    _warm?.cancel();
    _poll?.cancel();
    _video?.dispose();
    widget.state.saveCurrent();
    _head.dispose();
    _pub.dispose();
    _headFocus.dispose();
    _frame?.dispose();
    _frameTick.dispose();
    _nativePreview.dispose();
    _nativeTick.dispose();
    _exportPreview?.dispose();
    _drag?.dispose();
    _layers?.dispose();
    _liveScale.dispose();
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
    _pub.text = _text(ss, 'masthead');
    _frame = null;
    _frameTick.value = null;
    _lastAnimKey = -1;
    _drag?.dispose();
    _drag = null;
    _layers?.dispose();
    _layers = null;
    _awaitCommitFrame = false;
    _poll?.cancel();
    _video?.dispose();
    _video = null;
    _film = const [];
    _playing = false;
    _seg = 0;
    _loadedPath = null;
    _musicPath = null;
    NativeVideo.musicClose().catchError((Object _) {});
    _restoreAssets(ss);
    _loadVoPeaks(VoiceoverTrack.of(_vid(ss)));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _requestPreview();
      _syncAnimPreview();
      if (widget.state.pendingPick) {
        widget.state.pendingPick = false;
        _pickMedia();
      }
      if (widget.state.sharedForEditor != null) _consumeShared();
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
    final quoteId = QuoteEdit.quoteId(doc);
    if (quoteId != null) {
      final qp = e.getPref('asset:$quoteId');
      if (qp is String && File(qp).existsSync()) ss.setAsset(quoteId, qp);
    }
    restoreWave2Assets(e, ss, doc);
    if (bg['type'] == 'image' && bg['assetId'] is String) {
      final p = e.getPref('asset:${bg['assetId']}');
      if (p is String) ss.setAsset(bg['assetId'] as String, p);
    } else if (bg['type'] == 'video') {
      final poster = e.getPref('poster:${doc['id']}');
      if (poster is String) ss.setAsset('__video_frame', poster);
      final clip = e.getPref('clip:${doc['id']}');
      final segs = segmentsOf((doc['video'] as Map).cast<String, dynamic>(), clip is String ? clip : null);
      if (_multi(ss) && segs.isNotEmpty && File(segs.first.path).existsSync()) {
        _openClip(ss, segs.first.path, initTrim: false);
      } else if (clip is String && File(clip).existsSync()) {
        _openClip(ss, clip);
      }
    }
  }

  Future<void> _openClip(EditorSession ss, String path, {bool initTrim = true}) async {
    try {
      final v = await NativeVideo.open(path);
      if (!mounted || !identical(s, ss)) {
        v.dispose();
        return;
      }
      await _video?.dispose();
      _video = v;
      _loadedPath = path;
      await v.setMuted(!_soundOn);
      ss.setAsset('__video_frame', 'live');
      await _syncMusic(ss);
      final vid = ss.document['video'] as Map<String, dynamic>;
      if (initTrim && !_multi(ss) && (((vid['sourceDuration'] as num?) ?? 0) <= 0 || ((vid['trimEnd'] as num?) ?? 0) <= 0)) {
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
    if (_multi(ss)) {
      final l = _segs(ss);
      final g = l[_seg.clamp(0, l.length - 1)];
      return (g.startMs / 1000, g.endMs / 1000);
    }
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
      NativeVideo.musicPause().catchError((Object _) {});
      _poll?.cancel();
      setState(() => _playing = false);
      await _syncVoPreview(ss, playing: false);
      return;
    }
    final (start, end) = _trim(ss);
    if (_pos.value < start || _pos.value >= end - 0.05) {
      await v.seek(start);
      _pos.value = start;
    }
    await _syncMusic(ss);
    await v.play();
    if (_musicPath != null) NativeVideo.musicPlay(_timelineMs(ss)).catchError((Object _) {});
    setState(() => _playing = true);
    await _syncVoPreview(ss, playing: true);
    _poll?.cancel();
    _poll = Timer.periodic(const Duration(milliseconds: 100), (_) async {
      if (_switching) return;
      final vv = _video;
      if (vv == null) return;
      final (p, playing) = await vv.state();
      _pos.value = p;
      await _syncVoPreview(ss, playing: true);
      final (st, en) = _trim(ss);
      if (p >= en) {
        if (_multi(ss)) {
          // stitched playback: continue with the next segment (wrap to the first)
          final n = _segs(ss).length;
          _seg = (_seg + 1) % math.max(1, n);
          final before = _loadedPath;
          await _ensureSegmentLoaded(ss);
          if (_loadedPath != before) await _video?.play();
        } else {
          await vv.seek(st);
        }
        return;
      }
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
    if (_soundOn && s != null) await _syncMusic(s!);
    if (s != null) await _syncVoPreview(s!);
    setState(() {});
  }

  void _requestPreview() {
    final ss = s;
    if (ss == null) return;
    if (ss is FfiSession) {
      _nativePreview.ensure(_previewPx.width.round().clamp(16, 1440), _previewPx.height.round().clamp(16, 2560)).then((ok) {
        if (ok && mounted) {
          if (!_ticker.isActive) _ticker.start();
          _tick(Duration.zero);
        }
      });
    }
    if (!_nativePreview.active) ss.requestPreview(_previewPx.width.round(), _previewPx.height.round());
    _sinceRequest
      ..reset()
      ..start();
    if (!_ticker.isActive) _ticker.start();
  }

  void _tick(Duration _) {
    if (_exporting) {
      _ticker.stop();
      return;
    }
    final ss = s;
    if (ss is FfiSession && _nativePreview.active) {
      final anim = captionMotionActive(ss.document) ? ss.overlayAnimStateKey((_playing && ss.document['kind'] == 'video') ? _timelineMs(ss) : _animClock.elapsedMilliseconds) : 0;
      if (_nativeBusy || (ss.revision == _nativeRev && anim == _nativeAnimKey && _nativeTick.value > 0)) {
        if (!_nativeBusy) _ticker.stop();
        return;
      }
      _nativeBusy = true;
      final w = _previewPx.width.round().clamp(16, FfiSession.maxPreviewW);
      final h = _previewPx.height.round().clamp(16, FfiSession.maxPreviewH);
      _nativePreview.render(ss.rendererAddress, ss.documentAddress, w, h).then((ok) {
        _nativeBusy = false;
        if (!ok || !mounted) return;
        _nativeRev = ss.revision;
        _nativeAnimKey = anim;
        _nativeTick.value++;
        if (_awaitCommitFrame) {
          setState(() {
            _awaitCommitFrame = false;
            _drag?.dispose();
            _drag = null;
          });
        }
        if (!captionMotionActive(ss.document) || _exporting) _ticker.stop();
      });
      return;
    }
    final f = ss?.takePreview();
    if (f == null) {
      if (_sinceRequest.elapsedMilliseconds > 3000) _ticker.stop();
      return;
    }
    ui.decodeImageFromPixels(f.rgba, f.width, f.height, ui.PixelFormat.rgba8888, (img) {
      if (!mounted) {
        img.dispose();
        return;
      }
      final prev = _frame;
      _frame = img;
      _frameTick.value = img;
      prev?.dispose();
      if (_awaitCommitFrame) {
        // the single post-release render is here: hand the stage back from the moved layer
        setState(() {
          _awaitCommitFrame = false;
          _drag?.dispose();
          _drag = null;
        });
      }
      _warmLayers();
    });
  }

  // v2.2.2 timed stickers: the C++ preview hides stickers outside their window at the playhead (re-rendered only when
  // the visible set changes).
  String _timedKey = '';
  void _syncTimedPreview() {
    final ss = s;
    if (ss is! FfiSession) return;
    final timed = ss.document['kind'] == 'video' && hasTimedStickers(ss.document);
    if (!timed) {
      if (_timedKey.isNotEmpty) {
        _timedKey = '';
        ss.setPlayheadMs(null);
        _requestPreview();
      }
      return;
    }
    final ms = _timelineMs(ss);
    ss.setPlayheadMs(ms);
    final key = 'on:${activeTimedKey(ss.document, ms)}';
    if (key != _timedKey) {
      _timedKey = key;
      _requestPreview();
    }
  }

  /// Live caption-card motion: playback time while the clip plays, otherwise a gentle preview clock.
  void _syncAnimPreview() {
    if (_exporting) {
      _animPreview?.cancel();
      _animPreview = null;
      return;
    }
    final ss = s;
    if (ss is! FfiSession) return;
    if (!captionMotionActive(ss.document)) {
      _animPreview?.cancel();
      _animPreview = null;
      ss.setAnimMs(null);
      _lastAnimKey = -1;
      return;
    }
    final ms = (_playing && ss.document['kind'] == 'video') ? _timelineMs(ss) : _animClock.elapsedMilliseconds;
    final key = ss.overlayAnimStateKey(ms);
    if (key != _lastAnimKey) {
      _lastAnimKey = key;
      ss.setAnimMs(ms);
      _requestPreview();
    }
    _animPreview ??= Timer.periodic(const Duration(milliseconds: 33), (_) {
      if (!mounted || _exporting) return;
      final cur = s;
      if (cur is! FfiSession || !captionMotionActive(cur.document)) {
        _animPreview?.cancel();
        _animPreview = null;
        return;
      }
      final t = (_playing && cur.document['kind'] == 'video') ? _timelineMs(cur) : _animClock.elapsedMilliseconds;
      final next = cur.overlayAnimStateKey(t);
      if (next == _lastAnimKey) return;
      _lastAnimKey = next;
      cur.setAnimMs(t);
      _requestPreview();
    });
  }

  /// Overlay JSON without a Dart PNG round-trip. Caption motion re-rasters in C++ on the export thread.
  Map<String, dynamic> _overlayClone(EditorSession ss, {bool transparent = false}) {
    final clone = jsonDecode(jsonEncode(ss.document)) as Map<String, dynamic>;
    if (hasTimedStickers(ss.document)) clone['overlays'] = untimedStickers(ss.document);
    if (transparent) {
      final canvas = Map<String, dynamic>.from(clone['canvas'] as Map);
      canvas['background'] = {'type': 'transparent'};
      clone['canvas'] = canvas;
    }
    return clone;
  }

  /// v2.2.2: MP4 overlay PNG without the timed stickers (they become separate timed layers).
  Future<String?> _untimedOverlayPng(EditorSession ss, String path) async {
    if (captionMotionActive(ss.document)) return null;  // Kotlin throws this PNG away when C++ re-rasters
    if (!hasTimedStickers(ss.document) || ss is! FfiSession) return ss.exportPng(path);
    final clone = Map<String, dynamic>.from(jsonDecode(ss.toJson()) as Map);
    final file = clone.containsKey('document') ? (clone['document'] as Map).cast<String, dynamic>() : clone;
    file['overlays'] = untimedStickers(ss.document);
    final c = widget.state.engine.openDocument(jsonEncode(clone));
    if (c is FfiSession) ss.assets.forEach(c.setAsset);
    try {
      return await c.exportPng(path);
    } finally {
      c.dispose();
    }
  }

  /// Overlay JSON for per-frame C++ re-raster during MP4 export (timed stickers stay separate layers).
  Future<Map<String, Object?>> _captionMotionExportArgs(EditorSession ss, {bool transparent = false}) async {
    if (!captionMotionActive(ss.document)) return const {};
    final file = _overlayClone(ss, transparent: transparent);
    final assets = ss is FfiSession ? Map<String, String>.from(ss.assets) : <String, String>{};
    if (ss.document['kind'] == 'video') assets['__video_frame'] = 'live';
    return captionMotionExportArgs(ss.document, overlayJson: jsonEncode(file), assets: assets);
  }

  /// v2.2.2: one transparent PNG per timed sticker + its window, for VideoExporter / PhotoVideoExporter.
  Future<List<Map<String, Object?>>> _timedLayerArgs(EditorSession ss, String dir) async {
    if (ss is! FfiSession) return const [];
    final out = <Map<String, Object?>>[];
    final stamp = DateTime.now().microsecondsSinceEpoch;
    for (final (i, o) in timedStickers(ss.document).indexed) {
      final p = '$dir/timed_${stamp}_$i.png';
      if (await ss.exportStickersPng(['${o['id']}'], p) == null) out.add({'path': p, 'startMs': o['startMs'], 'endMs': o['endMs']});
    }
    return out;
  }

  Future<ExportOutcome> _extractAudio(EditorSession ss, AudioFormat format) async {
    final clip = widget.state.engine.getPref('clip:${ss.document['id']}');
    if (clip is! String) throw StateError('Choose a video first (Media).');
    widget.state.saveCurrent();
    final (start, end) = _trim(ss);
    final p3 = await phase3ExportArgs(ss, clip, start, end);
    p3.remove('layers');
    final args = _checkedExportArgs({'src': clip, ...extractAudioArgs(p3, format, '${safeBaseName('${ss.document['name']}')}_${DateTime.now().millisecondsSinceEpoch}_audio')});
    MediaService.wire();
    final r = await MediaService.extractAudio(args);
    final kb = ((r['bytes'] as num) / 1024).round();
    return ExportOutcome(r['saved'] as String?, 'Saved ${format.id.toUpperCase()} audio · ${((r['durationMs'] as num) / 1000).toStringAsFixed(1)} s · ${kb >= 1024 ? '${(kb / 1024).toStringAsFixed(1)} MB' : '$kb KB'}');
  }

  Future<void> _showClipVolume(EditorSession ss) async {
    final l = _segs(ss);
    if (l.isEmpty) return;
    await showProSheet<void>(context, heightFactor: 0.6, builder: (_) => SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: ClipVolumePanel(segments: l, selected: _seg, onStart: ss.beginGroup, onEnd: ss.endGroup, onChanged: (n) => _setSegments(ss, n)),
    ));
  }

  Future<void> _showRemoveSilences(EditorSession ss) async {
    final base = _segs(ss);
    if (base.isEmpty) {
      _flash('Choose a video first.');
      return;
    }
    await showProSheet<void>(context, heightFactor: 0.62, builder: (sheet) => SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: SilencePanel(
        segments: base,
        analyze: (segs) => MediaService.analyzeLoudness([for (final g in segs) g.toJson()]),
        onApply: (plan) {
          ss.beginGroup();
          _setSegments(ss, plan.segments);
          ss.endGroup();
          _seg = 0;
          Navigator.pop(sheet);
          _ensureSegmentLoaded(ss);
          _flash('Jump-cuts applied · ${plan.summary().replaceFirst('Found ', '')} · Undo to restore');
        },
      ),
    ));
  }

  void _changed() {
    _lastAnimKey = -1;
    _syncTimedPreview();
    _syncAnimPreview();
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
    if (widget.state.sharedForEditor != null && identical(_bound, widget.state.session)) {
      WidgetsBinding.instance.addPostFrameCallback((_) { if (mounted) _consumeShared(); });
    }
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
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _handleBack();
      },
      child: Stack(children: [
      ColoredBox(
      color: Cinema.bg,
      child: LayoutBuilder(builder: (context, box) {
        final tool = _tool;
        final dur = _video?.duration ?? 0;
        final showPlay = !keyboard && kind == DesignKind.video && _video != null;
        final showTimeline = showPlay && dur > 0;
        final previewMin = box.maxHeight * (keyboard ? 0.34 : 0.42);
        final chrome = 48.0 + (showPlay ? 52.0 : 0) + (showTimeline ? 132.0 : 0);
        final trayH = (box.maxHeight - chrome - previewMin).clamp(140.0, keyboard ? 220.0 : 248.0);
        final captionKeyboard = keyboard && tool == _DockTool.caption;
        return Column(children: [
          _topBar(ss, doc, kind),
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onTap: tool != null && !_cropEditing ? _closeTray : null,
              child: Padding(padding: const EdgeInsets.fromLTRB(8, 4, 8, 4), child: RepaintBoundary(key: _exportStageKey, child: _stage(ss, kind))),
            ),
          ),
          AnimatedSize(
            duration: const Duration(milliseconds: 280),
            curve: Curves.easeOutCubic,
            alignment: Alignment.topCenter,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              if (showPlay) _transport(),
              if (showTimeline) _timeline(ss),
              if (!keyboard && tool == null && kind == DesignKind.photoGraphic) CarouselStrip(state: widget.state, projectId: doc['id'] as String),
              if (captionKeyboard)
                EditorCaptionInputBar(
                  publisher: _pub,
                  headline: _head,
                  onPublisher: (t) => _setRole(ss, 'masthead', t),
                  onHeadline: (t) => _setRole(ss, 'headline', t),
                  onDone: () => FocusScope.of(context).unfocus(),
                )
              else if (tool == null)
                if (keyboard) const SizedBox.shrink() else _dock(ss, kind)
              else
                SizedBox(
                  height: trayH,
                  child: EditorToolTray(
                    title: _trayTitle(tool),
                    onDone: _closeTray,
                    child: _trayChild(ss, kind, tool),
                  ),
                ),
            ]),
          ),
        ]);
      }),
    ),
      if (_exporting)
        Positioned.fill(
          child: ValueListenableBuilder<double>(
            valueListenable: MediaService.exportProgress,
            builder: (_, p, __) {
              final crop = MediaCrop.of(ss.document);
              final layout = ss.layout();
              final fw = (layout['frame']['width'] as num).toDouble(), fh = (layout['frame']['height'] as num).toDouble();
              final aspect = crop.isActive ? (fw * crop.width) / (fh * crop.height) : fw / fh;
              return ExportProgressView(
                aspectRatio: aspect <= 0 ? 9 / 16 : aspect,
                progress: p,
                status: 'Exporting video… Keep Chameleon Studio open',
                preview: _exportPreview,
                onCancel: () {
                  MediaService.cancelExport().catchError((Object _) {});
                },
              );
            },
          ),
        ),
    ]),
    );
  }

  void _openTool(_DockTool tool) => setState(() {
        _tool = tool;
        if (tool == _DockTool.edit) _hubPane = 'clip';
        if (tool == _DockTool.caption) _captionPane = 'text';
        _cropEditing = false;
        final ss = s;
        if (ss != null) _liveCrop = MediaCrop.of(ss.document);
      });

  String _trayTitle(_DockTool tool) => switch (tool) {
        _DockTool.media => 'Media',
        _DockTool.edit => 'Edit',
        _DockTool.sound => 'Sound',
        _DockTool.caption => 'Caption',
        _DockTool.templates => 'Templates',
        _DockTool.more => 'More',
      };

  void _syncHead(EditorSession ss) {
    _head.text = _text(ss, 'headline');
    _pub.text = _text(ss, 'masthead');
  }

  void _closeTray() => setState(() {
        _tool = null;
        _cropEditing = false;
      });

  void _handleBack() {
    if (_exporting) return;
    if (_cropEditing) {
      setState(() {
        _cropEditing = false;
        _hubPane = 'clip';
      });
      return;
    }
    if (_tool != null) {
      _closeTray();
      return;
    }
    widget.state.selectTab(AppTab.home);
  }

  void _setRole(EditorSession ss, String role, String value) {
    final i = _idx(ss, role);
    if (i >= 0 && ss.set('/blocks/$i/text', value)) {
      if (role == 'masthead') {
        final next = remapHighlight(highlightOf(ss.document), value);
        ss.set('/overlay/publisherHighlight', next.active ? next.toJson() : {'indices': <int>[], 'words': <String>[], 'color': next.color, 'style': next.style.id});
      }
      _typePreview?.cancel();
      _typePreview = Timer(const Duration(milliseconds: 80), _changed);
    }
  }

  Widget _topBar(EditorSession ss, Map<String, dynamic> doc, DesignKind kind) {
    final aspect = kind == DesignKind.captionCard ? 'Card' : '${doc['canvas']['aspectRatio'] ?? '9/16'}'.replaceAll('/', ':');
    return Container(
      key: const ValueKey('editor-top-bar'),
      height: 48,
      decoration: const BoxDecoration(color: Cinema.bg, border: Border(bottom: BorderSide(color: Cinema.line))),
      padding: const EdgeInsets.only(left: 2, right: 8),
      child: Row(children: [
        IconButton(
          onPressed: () => widget.state.selectTab(AppTab.home),
          icon: const Icon(Icons.close_rounded, size: 22),
          tooltip: 'Back',
          visualDensity: VisualDensity.compact,
          constraints: const BoxConstraints(minWidth: 40, minHeight: 40),
          padding: EdgeInsets.zero,
        ),
        IconButton(
          onPressed: ss.canUndo ? () { ss.undo(); _syncHead(ss); _changed(); } : null,
          icon: const Icon(Icons.undo_rounded, size: 20),
          tooltip: 'Undo',
          visualDensity: VisualDensity.compact,
          constraints: const BoxConstraints(minWidth: 40, minHeight: 40),
          padding: EdgeInsets.zero,
        ),
        IconButton(
          onPressed: ss.canRedo ? () { ss.redo(); _syncHead(ss); _changed(); } : null,
          icon: const Icon(Icons.redo_rounded, size: 20),
          tooltip: 'Redo',
          visualDensity: VisualDensity.compact,
          constraints: const BoxConstraints(minWidth: 40, minHeight: 40),
          padding: EdgeInsets.zero,
        ),
        if (_hasTweet(ss)) ...[
          IconButton(
            key: const ValueKey('edit-tweet'),
            tooltip: 'Edit Tweet',
            onPressed: () => _editTweet(ss),
            icon: const Icon(Icons.alternate_email_rounded, size: 20),
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints(minWidth: 40, minHeight: 40),
            padding: EdgeInsets.zero,
          ),
          IconButton(
            key: const ValueKey('edit-tweet-highlight'),
            tooltip: 'Highlight',
            onPressed: () => _editTweet(ss, focusText: true),
            icon: const Icon(Icons.highlight_rounded, size: 20),
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints(minWidth: 40, minHeight: 40),
            padding: EdgeInsets.zero,
          ),
        ],
        const Spacer(),
        if (!_hasTweet(ss))
          InkWell(
            key: const ValueKey('aspect-pill'),
            borderRadius: BorderRadius.circular(8),
            onTap: () {
              _openTool(_DockTool.edit);
              setState(() {
                _hubPane = 'crop';
                _cropEditing = true;
                _liveCrop = MediaCrop.of(ss.document);
              });
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              child: Text(aspect, style: Pro.timecode.copyWith(fontSize: 12, color: Pro.text2, fontWeight: FontWeight.w600)),
            ),
          ),
        ExportQueuePill(queue: widget.state.exports),
        PopupMenuButton<String>(
          key: const ValueKey('editor-more'),
          tooltip: 'More',
          icon: const Icon(Icons.more_horiz_rounded, size: 22),
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints(minWidth: 40, minHeight: 40),
          onSelected: (v) => _menu(ss, v),
          itemBuilder: (_) => [
            if (_hasTweet(ss)) const PopupMenuItem(key: ValueKey('menu-edit-tweet'), value: 'edit-tweet', child: Text('Edit Tweet')),
            const PopupMenuItem(value: 'templates', child: Text('Templates')),
            const PopupMenuItem(key: ValueKey('menu-versions'), value: 'versions', child: Text('Version history')),
            if (ss.document['kind'] != 'caption-card') const PopupMenuItem(key: ValueKey('menu-stingers'), value: 'stingers', child: Text('Intro / outro stingers')),
            if (ss.document['kind'] != 'caption-card') const PopupMenuItem(key: ValueKey('menu-add-shape'), value: 'add-shape', child: Text('Add shape / arrow')),
            if (ss.document['kind'] != 'caption-card') const PopupMenuItem(key: ValueKey('menu-text-layers'), value: 'text-layers', child: Text('Edit text layers')),
            if (ss.document['kind'] == 'photo-graphic') const PopupMenuItem(key: ValueKey('menu-collage'), value: 'collage', child: Text('Photo collage (2-4 photos)')),
            if (ss.document['kind'] != 'video') const PopupMenuItem(key: ValueKey('menu-switch-video'), value: 'switch-video', child: Text('Switch to video (keep design)')),
            if (ss.document['kind'] != 'photo-graphic') const PopupMenuItem(key: ValueKey('menu-switch-photo'), value: 'switch-photo', child: Text('Switch to photo (keep design)')),
            const PopupMenuItem(value: 'post-caption', child: Text('Post caption & hashtags')),
            const PopupMenuItem(value: 'tags', child: Text('Manage tags / folder')),
            const PopupMenuItem(value: 'cover', child: Text('Cover frame (video thumbnail)')),
            const PopupMenuItem(value: 'save-template', child: Text('Save as template')),
            const PopupMenuItem(value: 'rename', child: Text('Rename')),
            const PopupMenuItem(value: 'open', child: Text('Open design (.chameleon.json)')),
            const PopupMenuItem(value: 'download', child: Text('Download design (.chameleon.json)')),
            const PopupMenuDivider(),
            const PopupMenuItem(value: 'safe-off', child: Text('Safe zones: Off')),
            const PopupMenuItem(value: 'safe-tiktok', child: Text('Safe zones: TikTok')),
            const PopupMenuItem(value: 'safe-reels', child: Text('Safe zones: Reels')),
            const PopupMenuItem(value: 'safe-shorts', child: Text('Safe zones: Shorts')),
          ],
        ),
        const SizedBox(width: 4),
        FilledButton(
          key: const ValueKey('export-button'),
          style: FilledButton.styleFrom(
            minimumSize: const Size(72, 36),
            padding: const EdgeInsets.symmetric(horizontal: 12),
            backgroundColor: Pro.accent,
            foregroundColor: Colors.white,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            textStyle: const TextStyle(fontFamily: Pro.font, fontSize: 14, fontWeight: FontWeight.w700),
          ),
          onPressed: _busy ? null : () => _openExport(ss),
          child: const Text('Export'),
        ),
      ]),
    );
  }

  /// v2.2.1 eyedropper picture: the rendered preview of a photo / text project, or the video's cover frame.
  Future<SampleImage?> _eyedropperImage() async {
    final ss = widget.state.session;
    if (ss == null) return null;
    if (ss.document['kind'] == 'video') {
      final poster = widget.state.engine.getPref('poster:${ss.document['id']}');
      if (poster is String && File(poster).existsSync()) return SampleImage.fromFile(poster);
    }
    final f = _frame;
    return f == null ? null : SampleImage.of(f.clone());
  }

  /// v2.2.3: intro / outro stinger cards (rendered natively) for the MP4 exporters; empty when both are off.
  Future<Map<String, Object?>> _stingerArgs(EditorSession ss, int w, int h, String dir) async {
    final c = StingerConfig.of(widget.state.engine, '${ss.document['id']}');
    if (!c.enabled) return const {};
    final logoId = stingerBrand(ss.document, c).logoAssetId;
    final logo = logoId == null ? null : (ss is FfiSession ? ss.assets[logoId] : null) ?? widget.state.engine.getPref('asset:$logoId');
    return stingerExportArgs(c, ss.document, width: w, height: h, dir: dir, logoPath: logo is String ? logo : null);
  }

  bool _hasTweet(EditorSession ss) => widget.state.xTweets.has('${ss.document['id']}');

  /// **Edit Tweet**: reopens the Tweet editor with this project's saved tweet (text, photos, counts, style, mode, highlights), no link
  /// re-paste. "Save changes" updates THIS project in place (the tweet card is re-rendered at 2160 px and replaced; your photo / video,
  /// trim, audio and other edits stay).
  Future<void> _editTweet(EditorSession ss, {bool focusText = false}) async {
    final saved = widget.state.xTweets.load('${ss.document['id']}');
    if (saved == null) return;
    final r = await Navigator.of(context).push<XLinkResult>(MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => XLinkScreen(
        outPath: widget.tweetOutPath ?? () async => '${await postImageOutPath()}.png',
        photoOutPath: widget.tweetPhotoOutPath,
        downloadPhoto: widget.tweetDownloadPhoto,
        loadAvatar: widget.tweetLoadAvatar,
        initial: saved,
        focusText: focusText,
      ),
    ));
    if (r == null || !mounted || widget.state.session != ss) return;
    final err = widget.state.applyTweetEdit(ss, r);
    _syncHead(ss);
    _changed();
    _flash(err == null ? 'Tweet updated' : 'Could not update the tweet: $err');
  }

  Future<void> _menu(EditorSession ss, String v) async {
    final messenger = ScaffoldMessenger.of(context);
    if (v.startsWith('safe-')) {
      safeZoneMode.value = SafeZoneMode.fromName(v.substring(5));
      return;
    }
    switch (v) {
      case 'edit-tweet':
        await _editTweet(ss);
      case 'versions':
        await showVersionHistory(context, widget.state, ss);
      case 'stingers':
        await showStingerSheet(context, widget.state, ss);
      case 'add-shape':
        await showAnnotationsSheet(context, state: widget.state, session: ss, onChanged: _changed);
        _changed();
      case 'text-layers':
        await showAnnotationsSheet(context, state: widget.state, session: ss, onChanged: _changed, text: true);
        _changed();
      case 'collage':
        await _openCollage(ss);
      case 'switch-video':
        await _switchMedia(ss, DesignKind.video);
      case 'switch-photo':
        await _switchMedia(ss, DesignKind.photoGraphic);
      case 'templates':
        await showTemplatesSheet(context, widget.state, ss, () { _syncHead(ss); _changed(); });
      case 'post-caption':
        await showPostCaptionSheet(context, ss, onChanged: _changed);
      case 'tags':
        await showTagsSheet(context, widget.state, ss.document, (tags) { setProjectTags(ss, tags); _changed(); });
      case 'cover':
        if (ss.document['kind'] != 'video') { messenger.showSnackBar(const SnackBar(content: Text('Cover frames are for Video posts.'))); return; }
        try {
          final saved = await _exportCover(ss);
          messenger.showSnackBar(SnackBar(content: Text('Cover saved to $saved'), action: SnackBarAction(label: 'Share', onPressed: () => MediaService.share(saved))));
        } on Object catch (e) {
          messenger.showSnackBar(SnackBar(content: Text('Cover failed: $e')));
        }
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

  Future<void> _openSubtitles(EditorSession ss) async {
    await showSubtitlesSheet(context, ss, _changed, SubtitleHooks(
      timelineMs: () => _timelineMs(ss),
      play: () async { if (!_playing) await _togglePlay(); },
      pause: () async { if (_playing) await _togglePlay(); },
      segments: () => _segs(ss),
    ));
    _changed();
  }

  Future<ui.Image?> _captureExportPreview() async {
    try {
      final boundary = _exportStageKey.currentContext?.findRenderObject() as RenderRepaintBoundary?;
      if (boundary != null && boundary.hasSize) {
        final dpr = MediaQuery.devicePixelRatioOf(context).clamp(1.0, 2.0);
        return await boundary.toImage(pixelRatio: dpr);
      }
    } on Object {
      // Fall through to the already-decoded overlay frame.
    }
    return _frame?.clone();
  }

  Future<void> _openExport(EditorSession ss) async {
    final kind = DesignKind.fromId(ss.document['kind'] as String);
    if (_playing) await _togglePlay();
    if (!mounted) return;
    final preview = await _captureExportPreview();
    if (!mounted) {
      preview?.dispose();
      return;
    }
    _animPreview?.cancel();
    _animPreview = null;
    _ticker.stop();
    setState(() {
      _busy = true;
      _exporting = true;
      _exportPreview = preview;
    });
    MediaService.exportProgress.value = 0;
    try {
      await showExportSheet(context, session: ss, onChanged: _changed, preview: preview, actions: ExportActions(
        single: (mp4, preset) => mp4 && kind == DesignKind.video ? _exportVideo(ss, preset: preset) : _exportPng(ss),
        reel: kind == DesignKind.video ? null : (preset, audio) => _renderReel(ss, preset: preset, audio: audio),
        pickMusic: kind == DesignKind.video ? null : () async => (await MediaService.pickAudio())?['path'] as String?,
        batch: (mp4, preset, ratios, status) => _exportBatch(ss, mp4 && kind == DesignKind.video, preset, ratios, status),
        cover: kind == DesignKind.video ? () async { final saved = await _exportCover(ss); return ExportOutcome(saved, 'Saved cover PNG to $saved'); } : null,
        background: kind == DesignKind.video ? (preset, ratios) => _enqueueBackground(ss, preset, ratios) : null,
        slides: widget.state.carouselFor(ss.document['id'] as String) == null ? null : _exportSlides,
        slideCount: widget.state.carouselFor(ss.document['id'] as String)?.slides.length ?? 0,
        clipMissing: kind == DesignKind.video ? () => _clipMissing(ss) : null,
        relink: kind == DesignKind.video ? _relinkVideo : null,
        still: kind == DesignKind.video ? null : _still,
        slidesVideo: widget.state.carouselFor(ss.document['id'] as String) == null ? null : _exportSlidesVideo,
        projectMusic: (ss.document['video'] as Map?)?['bgAudioPath'] as String?,
        extractAudio: kind == DesignKind.video ? (format) => _extractAudio(ss, format) : null,
      ));
    } finally {
      preview?.dispose();
      if (mounted) {
        setState(() {
          _busy = false;
          _exporting = false;
          _exportPreview = null;
        });
        _syncAnimPreview();
      } else {
        _exportPreview = null;
      }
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

  bool _hasClip(EditorSession ss) {
    final clip = widget.state.engine.getPref('clip:${ss.document['id']}');
    return clip is String && clip.isNotEmpty;
  }

  Widget _stage(EditorSession ss, DesignKind kind) {
    if (kind == DesignKind.video && _video == null && !_clipMissing(ss) && !_hasClip(ss)) {
      return EditorEmptyStage(
        onPickVideo: () { _pickMedia(); },
        onPasteX: () { _pasteX(ss); },
        onUsePhoto: () { _switchMedia(ss, DesignKind.photoGraphic); },
      );
    }
    return LayoutBuilder(builder: (context, c) {
      final layout = ss.layout();
      final frame = layout['frame'] as Map<String, dynamic>;
      final fw = (frame['width'] as num).toDouble(), fh = (frame['height'] as num).toDouble();
      final storedCrop = MediaCrop.of(ss.document);
      final editingCrop = kind != DesignKind.captionCard && (_cropEditing || (_tool == _DockTool.edit && (kind != DesignKind.video || _hubPane == 'crop')));
      final viewCrop = editingCrop ? _liveCrop : storedCrop;
      final showCropped = !editingCrop && storedCrop.isActive;
      final frameW = showCropped ? fw * storedCrop.width : fw, frameH = showCropped ? fh * storedCrop.height : fh;
      final scale = math.min(c.maxWidth / frameW, c.maxHeight / frameH).clamp(0.01, 100.0);
      final dw = frameW * scale, dh = frameH * scale;
      final innerW = fw * scale, innerH = fh * scale;
      final dpr = MediaQuery.devicePixelRatioOf(context);
      final want = previewRenderSize(innerW, innerH, dpr);
      if ((want.width - _previewPx.width).abs() > 8 || (want.height - _previewPx.height).abs() > 8) {
        _previewPx = want;
        WidgetsBinding.instance.addPostFrameCallback((_) => _requestPreview());
      }
      final movable = kind != DesignKind.captionCard;
      final isVideo = kind == DesignKind.video;
      final bg = ss.document['canvas']['background'] as Map<String, dynamic>;
      final v = _exporting ? null : _video;
      return Center(
        child: SizedBox(
          key: const ValueKey('editor-stage'),
          width: dw,
          height: dh,
          child: ClipRect(
            child: Transform.translate(
              offset: showCropped ? Offset(-storedCrop.left * innerW, -storedCrop.top * innerH) : Offset.zero,
              child: OverflowBox(
                alignment: Alignment.topLeft,
                minWidth: innerW,
                maxWidth: innerW,
                minHeight: innerH,
                maxHeight: innerH,
                child: Container(
          width: innerW,
          height: innerH,
          decoration: BoxDecoration(borderRadius: BorderRadius.circular(6), boxShadow: const [BoxShadow(color: Color(0x55000000), blurRadius: 24, offset: Offset(0, 10))]),
          clipBehavior: Clip.antiAlias,
          child: Listener(
            // warm the split layers as soon as a finger lands, before the drag slop is crossed
            onPointerDown: movable ? (_) => _prepareLayers(ss) : null,
            child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
              FocusScope.of(context).unfocus();
              if (_tool != null && !_cropEditing) _closeTray();
            },
            onDoubleTap: movable ? () => _resetPosition(ss) : null,
            onScaleStart: movable && !editingCrop
                ? (d) {
                    if (_stickerStart(ss, d.localFocalPoint / (innerW / fw))) return;
                    _dragStart(ss, innerW / fw);
                  }
                : null,
            onScaleUpdate: movable && !editingCrop
                ? (d) {
                    if (_stk != null) {
                      _stickerUpdate(ss, d, innerW / fw);
                      return;
                    }
                    final g = _drag;
                    if (g == null) return;
                    if (d.pointerCount >= 2) {
                      g.pinch(d.scale);
                      _liveScale.value = ((g.captionScale ?? g.startScale) * 100).round();
                    }
                    g.update(d.focalPointDelta); // GPU transform only: no engine call, no setState
                  }
                : null,
            onScaleEnd: movable && !editingCrop
                ? (_) {
                    if (_stk != null) {
                      _stickerEnd(ss);
                      return;
                    }
                    _dragEnd(ss, isVideo);
                  }
                : null,
            child: Stack(fit: StackFit.expand, children: [
              if (kind == DesignKind.captionCard) const CustomPaint(painter: _Checker()),
              if (isVideo) const ColoredBox(color: Colors.black),
              // contain fit: blurred, cover-scaled copy of the same video behind the fitted picture
              if (isVideo && v != null && BlurFill.of(_vid(ss)).activeFor(bg['fit'] as String?))
                ClipRect(
                  child: ImageFiltered(
                    imageFilter: ui.ImageFilter.blur(sigmaX: BlurFill.of(_vid(ss)).sigma(math.min(dw, dh)), sigmaY: BlurFill.of(_vid(ss)).sigma(math.min(dw, dh)), tileMode: TileMode.clamp),
                    child: ColorFiltered(
                      colorFilter: const ColorFilter.mode(Color(0x59000000), BlendMode.srcATop),
                      child: FittedBox(
                        fit: BoxFit.cover,
                        child: SizedBox(
                          width: (BgXform.of(ss.document).swapsAxes ? v.displayHeight : v.displayWidth).clamp(1, 8000),
                          height: (BgXform.of(ss.document).swapsAxes ? v.displayWidth : v.displayHeight).clamp(1, 8000),
                          child: gradedVideo(gradeOf(ss.document), bgTransformed(BgXform.of(ss.document), RotatedBox(quarterTurns: v.quarterTurns, child: SizedBox(width: v.width.toDouble(), height: v.height.toDouble(), child: Texture(textureId: v.id))))),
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
                      width: (BgXform.of(ss.document).swapsAxes ? v.displayHeight : v.displayWidth).clamp(1, 8000),
                      height: (BgXform.of(ss.document).swapsAxes ? v.displayWidth : v.displayHeight).clamp(1, 8000),
                      child: gradedVideo(gradeOf(ss.document), bgTransformed(BgXform.of(ss.document), RotatedBox(quarterTurns: v.quarterTurns, child: SizedBox(width: v.width.toDouble(), height: v.height.toDouble(), child: Texture(textureId: v.id))))),
                    ),
                  ),
                ),
              if (isVideo && v != null) VignetteOverlay(grade: gradeOf(ss.document)),
              if (_showLayers)
                ..._layerStack()
              else
                RepaintBoundary(
                  child: ValueListenableBuilder<ui.Image?>(
                    valueListenable: _frameTick,
                    builder: (_, frame, __) => _nativePreview.textureId != null
                        ? ValueListenableBuilder<int>(
                            valueListenable: _nativeTick,
                            builder: (_, __, ___) => Texture(textureId: _nativePreview.textureId!),
                          )
                        : frame != null
                        ? RawImage(image: frame, fit: BoxFit.fill, filterQuality: FilterQuality.high)
                        : const Center(child: SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2))),
                  ),
                ),
              ValueListenableBuilder<int?>(
                valueListenable: _liveScale,
                builder: (context, pct, _) => pct == null
                    ? const SizedBox.shrink()
                    : Positioned(
                        top: 10,
                        left: 0,
                        right: 0,
                        child: Center(
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                            decoration: BoxDecoration(color: const Color(0xCC000000), borderRadius: BorderRadius.circular(999)),
                            child: Text('$pct%', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
                          ),
                        ),
                      ),
              ),
              if (isVideo)
                Positioned.fill(
                  child: ValueListenableBuilder<double>(
                    valueListenable: _pos,
                    builder: (context, p, _) => Stack(fit: StackFit.expand, children: [
                      LowerThirdsOverlay(video: _vid(ss), timelineMs: _timelineMs(ss)),
                      SubtitleOverlay(video: _vid(ss), timelineMs: _timelineMs(ss)),
                      TickerOverlay(video: _vid(ss), seconds: _timelineMs(ss) / 1000 / _speed(ss)),
                      FreezeCalloutOverlay(video: _vid(ss), timelineMs: _timelineMs(ss)),
                      WaveformOverlay(settings: waveformOf(ss.document), levels: levelsAt(_envelopeFor(ss), waveformPreviewFps, _timelineMs(ss))),
                    ]),
                  ),
                ),
              if (kind == DesignKind.photoGraphic) Positioned.fill(child: WaveformOverlay(settings: waveformOf(ss.document), levels: levelsAt(null, waveformPreviewFps, 600))),
              // privacy boxes: live blur / mosaic over the clip (photos are blurred by the C++ renderer) + drag / resize
              if (movable && isVideo)
                Positioned.fill(child: ValueListenableBuilder<double>(valueListenable: _pos, builder: (context, _, __) => PrivacyBoxesOverlay(session: ss, onChanged: _changed, isVideo: true, timelineMs: _timelineMs(ss))))
              else if (movable)
                Positioned.fill(child: PrivacyBoxesOverlay(session: ss, onChanged: _changed, isVideo: isVideo)),
              // platform safe-zone guides: editor only, never part of the C++ render or any export
              if (movable)
                Positioned.fill(
                  child: ValueListenableBuilder<SafeZoneMode>(
                    valueListenable: safeZoneMode,
                    builder: (context, mode, _) => SafeZoneOverlay(mode: mode),
                  ),
                ),
              if (kind == DesignKind.photoGraphic && bg['assetId'] == null)
                Center(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(12),
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      FilledButton.tonalIcon(onPressed: _pickMedia, icon: const Icon(Icons.add_photo_alternate_outlined), label: const Text('Choose photo')),
                      TextButton.icon(key: const ValueKey('use-video-instead'), onPressed: () => _switchMedia(ss, DesignKind.video), icon: const Icon(Icons.video_library_outlined, size: 18), label: const Text('Use a video instead')),
                    ]),
                  ),
                ),
              if (isVideo && _clipMissing(ss))
                Positioned(
                  top: 10,
                  left: 0,
                  right: 0,
                  child: Center(child: MissingClipPill(onTap: _relinkVideo)),
                ),
              if (editingCrop)
                Positioned.fill(
                  child: CropOverlay(
                    crop: viewCrop,
                    onChanged: (c) => setState(() => _liveCrop = c),
                    onChangeEnd: () {},
                  ),
                ),
            ]),
            ),
          ),
                ),
              ),
            ),
          ),
        ),
      );
    });
  }

  // ------------------------------------------------------------ zero-lag caption drag

  bool get _showLayers {
    final d = _drag, l = _layers;
    return d != null && l != null && l.revision == d.revision;
  }

  /// base (background + chrome under the card), the moving card layer, top chrome. Each layer is its
  /// own RepaintBoundary, so a move only re-composites: no repaint, no decode, no rebuild of the editor.
  /// Deliberately no guide lines, grids or selection borders: the card simply glides.
  List<Widget> _layerStack() {
    final l = _layers!, g = _drag!;
    return [
      RepaintBoundary(child: RawImage(image: l.base, fit: BoxFit.fill, filterQuality: FilterQuality.high)),
      AnimatedBuilder(
        animation: Listenable.merge([g.offset, g.scale]),
        builder: (context, child) => Transform(transform: g.transform(), transformHitTests: false, child: child),
        child: RepaintBoundary(child: RawImage(image: l.card, fit: BoxFit.fill, filterQuality: FilterQuality.high)),
      ),
      RepaintBoundary(child: RawImage(image: l.top, fit: BoxFit.fill, filterQuality: FilterQuality.high)),
    ];
  }

  /// Renders the three layers ONCE for the current revision (off the UI thread) and decodes them.
  Future<void> _prepareLayers(EditorSession ss) {
    final rev = ss.revision, px = _previewPx;
    final have = _layers;
    if (have != null && have.revision == rev && have.px == px) return Future.value();
    final running = _layersJob;
    if (running != null) return running;
    final job = () async {
      try {
        final raw = await ss.renderLayers(px.width.round(), px.height.round());
        if (raw == null || !mounted || !identical(s, ss)) return;
        Future<ui.Image> decode(Uint8List rgba) {
          final c = Completer<ui.Image>();
          ui.decodeImageFromPixels(rgba, raw.width, raw.height, ui.PixelFormat.rgba8888, c.complete);
          return c.future;
        }

        final imgs = await Future.wait([decode(raw.base), decode(raw.card), decode(raw.top)]);
        if (!mounted || !identical(s, ss)) {
          for (final i in imgs) {
            i.dispose();
          }
          return;
        }
        final old = _layers;
        _layers = _Layers(rev, px, imgs[0], imgs[1], imgs[2]);
        final showNow = _drag != null && _drag!.revision == rev;
        if (showNow) {
          setState(() => old?.dispose()); // layers arrived mid-drag: swap the stage once
        } else {
          old?.dispose();
        }
      } on Object catch (e) {
        debugPrint('[chameleon] CC_DRAG layers failed: $e');
      }
    }();
    _layersJob = job;
    job.whenComplete(() {
      if (identical(_layersJob, job)) _layersJob = null;
    });
    return job;
  }

  /// Once the preview settles, pre-render the drag layers in the background so the very first
  /// touch already has them (the drag starts on the GPU with no wait).
  void _warmLayers() {
    _warm?.cancel();
    _warm = Timer(const Duration(milliseconds: 350), () {
      final ss = s;
      if (!mounted || ss == null || _drag != null || ss.document['kind'] == DesignKind.captionCard.id) return;
      _prepareLayers(ss);
    });
  }

  void _dragStart(EditorSession ss, double displayScale) {
    final old = _drag;
    _awaitCommitFrame = false;
    final startScale = ((ss.document['overlay']['captionScale'] as num?) ?? 1).toDouble();
    _drag = CaptionDrag.fromLayout(ss.layout(), displayScale, startScale: startScale, revision: ss.revision);
    old?.dispose();
    _warm?.cancel();
    _prepareLayers(ss).then((_) {
      // a warm-up for an older revision may have been in flight: render the current one
      if (mounted && identical(s, ss) && _drag != null && !_showLayers) _prepareLayers(ss);
    });
    setState(() {}); // one rebuild to put the cached layers on stage; moves never rebuild
  }

  void _dragEnd(EditorSession ss, bool isVideo) {
    final g = _drag;
    _liveScale.value = null;
    if (g == null) return;
    final moves = g.updates;
    debugPrint('[chameleon] CC_DRAG $moves moves, 0 engine renders mid-drag');
    if (g.commit(ss, isVideo: isVideo)) {
      HapticFeedback.selectionClick();
      // keep the moved layer on screen until the single final render lands (no jump back)
      _awaitCommitFrame = _showLayers;
      if (!_awaitCommitFrame) {
        _drag = null;
        g.dispose();
      }
      _changed();
    } else {
      setState(() => _drag = null);
      g.dispose();
    }
  }

  // ------------------------------------------------------------ sticker / badge drag
  // A finger landing on a sticker moves that sticker (one undo step); stickers are drawn outside the cached
  // caption overlay, so each move is a cheap latest-wins re-composite with no guide lines.
  String? _stk;
  double _stkScale0 = 1, _stkRot0 = 0;

  bool _stickerStart(EditorSession ss, Offset frame) {
    final boxes = (ss.layout()['stickers'] as List?) ?? const [];
    final id = StickerOps.hitTest(boxes, frame.dx, frame.dy);
    if (id == null) return false;
    final o = StickerOps.of(ss.document).firstWhere((x) => x['id'] == id);
    _stk = id;
    _stkScale0 = (o['scale'] as num).toDouble();
    _stkRot0 = (o['rotation'] as num).toDouble();
    ss.beginGroup();
    HapticFeedback.selectionClick();
    return true;
  }

  void _stickerUpdate(EditorSession ss, ScaleUpdateDetails d, double displayScale) {
    final id = _stk!;
    final f = ss.layout()['frame'] as Map;
    var l = StickerOps.moveBy(StickerOps.of(ss.document), id, d.focalPointDelta.dx / displayScale, d.focalPointDelta.dy / displayScale, (f['width'] as num).toDouble(), (f['height'] as num).toDouble());
    if (d.pointerCount >= 2) {
      final rot = _stkRot0 + d.rotation * 180 / math.pi;
      l = StickerOps.update(l, id, {
        'scale': ((_stkScale0 * d.scale).clamp(0.25, 3.0) * 100).round() / 100,
        'rotation': (((rot + 180) % 360) - 180).roundToDouble(),
      });
    }
    if (ss.set('/overlays', l)) _requestPreview();
  }

  void _stickerEnd(EditorSession ss) {
    _stk = null;
    ss.endGroup();
    _changed();
  }

  /// Carousel: every slide as a numbered high-res PNG (slide_01.png, slide_02.png...).
  /// v2.2.0: the still format chosen in Export & Share (PNG lossless by default, or JPEG at a quality preset).
  final _still = ValueNotifier<StillFormat>(const StillFormat.png());

  /// Saves the C++-rendered PNG at [path] in the chosen still format; returns (saved key, saved file name).
  Future<(String?, String)> _saveStill(String path, String name) async {
    final f = _still.value;
    if (!f.jpeg) return (await MediaService.savePng(path, name), name);
    final args = jpegSaveArgs(path, name, f.quality);
    return (await MediaService.saveJpeg(args), args['name'] as String);
  }

  /// v2.2.0 **Export Carousel as Video**: every slide rendered by the C++ core at full quality, then SlideshowExporter.kt encodes them
  /// into one MP4 (seconds per slide, cut / crossfade / dip to black, optional music with fades) via MediaCodec + OpenGL ES.
  Future<ExportOutcome> _exportSlidesVideo(SlideshowSettings settings, ExportPreset preset, String? audio, void Function(String) status) async {
    final ss = s;
    if (ss == null) throw StateError('No project open');
    widget.state.syncCarouselLook();
    final c = widget.state.carouselFor(ss.document['id'] as String);
    if (c == null) throw StateError('This project is not a carousel');
    final e = widget.state.engine;
    final stamp = DateTime.now().millisecondsSinceEpoch;
    final dir = await getTemporaryDirectory();
    final paths = <String>[];
    final overlayJsons = <String>[];
    final overlayAssetsList = <Map<String, String>>[];
    final motionOn = captionMotionActive(ss.document);
    for (final (i, id) in c.slides.indexed) {
      status('Rendering slide ${i + 1} of ${c.slides.length}');
      final json = e.loadDesign(id);
      if (json == null) continue;
      final slide = e.openDocument(json);
      try {
        final doc = slide.document;
        final bg = doc['canvas']['background'] as Map;
        if (bg['assetId'] is String) {
          final p = e.getPref('asset:${bg['assetId']}');
          if (p is String) slide.setAsset(bg['assetId'] as String, p);
        }
        final q = QuoteEdit.quoteId(doc);
        if (q != null) {
          final p = e.getPref('asset:$q');
          if (p is String) slide.setAsset(q, p);
        }
        restoreWave2Assets(e, slide, doc);
        final path = '${dir.path}/slideshow_${stamp}_${i + 1}.png';
        final animate = motionOn && captionMotionActive(slide.document) && slide is FfiSession;
        final err = animate ? await slide.exportBackgroundPng(path) : await slide.exportPng(path);
        if (err != null) throw StateError(err);
        paths.add(path);
        if (animate) {
          final motion = await _captionMotionExportArgs(slide, transparent: true);
          overlayJsons.add('${motion['overlayJson'] ?? ''}');
          overlayAssetsList.add(Map<String, String>.from((motion['overlayAssets'] as Map?) ?? const {}));
        }
      } finally {
        slide.dispose();
      }
    }
    if (paths.isEmpty) throw StateError('No slides to export');
    status('Encoding ${paths.length} slides · ${settings.summary}');
    final layout = ss.layout();
    final fw = (layout['frame']['width'] as num).toDouble(), fh = (layout['frame']['height'] as num).toDouble();
    final plan = presetPlan(preset, fw, fh, settings.durationSec(paths.length));
    final motionArgs = overlayJsons.length == paths.length && overlayJsons.isNotEmpty && overlayJsons.every((j) => j.isNotEmpty)
        ? <String, Object?>{'captionMotion': true, 'overlayJsons': overlayJsons, 'overlayAssetsList': overlayAssetsList}
        : const <String, Object?>{};
    final r = await MediaService.exportSlideshow(slideshowArgs(
      slides: paths,
      settings: settings,
      width: plan.width,
      height: plan.height,
      bitrate: plan.videoBps,
      audio: audio,
      name: '${safeBaseName('${ss.document['name']}')}_${stamp}_carousel',
      motion: motionArgs,
    ));
    for (final p in paths) {
      try {
        File(p).deleteSync();
      } on Object {
        // temp file
      }
    }
    final saved = r['saved'] as String?;
    return ExportOutcome(saved, 'Saved ${paths.length}-slide carousel video (${settings.summary}) to ${saved ?? ''}');
  }

  /// v2.2.0 **Photo collage**: 2-4 photos in a grid composed at 4K into this photo project's background (works with every template,
  /// headline, the 8s Zoom In & Out video and lossless PNG export). The collage is remembered so it can be re-edited.
  Future<void> _openCollage(EditorSession ss) async {
    final id = '${ss.document['id']}';
    final prev = widget.state.engine.getPref('collage:$id');
    final layout = ss.layout();
    final fw = (layout['frame']['width'] as num).toDouble(), fh = (layout['frame']['height'] as num).toDouble();
    final spec = await showCollageSheet(context, initial: CollageSpec.fromJson(prev is String ? jsonDecode(prev) : prev), aspect: Size(fw, fh));
    if (spec == null || !mounted || !identical(s, ss)) return;
    setState(() => _busy = true);
    try {
      final out = '${await postImageOutPath()}.collage.png';
      final r = await composeCollage(spec, out, size: collageOutputSize(fw, fh));
      if (!mounted || !identical(s, ss)) return;
      widget.state.engine.setPref('collage:$id', jsonEncode(spec.toJson()));
      await _pickMedia(preset: {'path': r.path, 'contentType': 'image/png'});
      _flash('Collage applied · ${r.width} × ${r.height}');
    } on Object catch (e) {
      _flash('Could not build the collage: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<List<ExportOutcome>> _exportSlides(void Function(String) status) async {
    final ss = s;
    if (ss == null) return const [];
    widget.state.syncCarouselLook();
    final c = widget.state.carouselFor(ss.document['id'] as String);
    if (c == null) return const [];
    final e = widget.state.engine;
    final stamp = DateTime.now().millisecondsSinceEpoch;
    final dir = await getTemporaryDirectory();
    final out = <ExportOutcome>[];
    for (final (i, id) in c.slides.indexed) {
      status('Slide ${i + 1} of ${c.slides.length}');
      final json = e.loadDesign(id);
      if (json == null) continue;
      final slide = e.openDocument(json);
      try {
        final doc = slide.document;
        final bg = doc['canvas']['background'] as Map;
        if (bg['assetId'] is String) {
          final p = e.getPref('asset:${bg['assetId']}');
          if (p is String) slide.setAsset(bg['assetId'] as String, p);
        }
        final q = QuoteEdit.quoteId(doc);
        if (q != null) {
          final p = e.getPref('asset:$q');
          if (p is String) slide.setAsset(q, p);
        }
        restoreWave2Assets(e, slide, doc);
        final name = slideFileName(i, prefix: 'carousel_${stamp}_');
        final path = '${dir.path}/$name';
        final err = await slide.exportPng(path);
        if (err != null) throw StateError(err);
        final (saved, savedName) = await _saveStill(path, name);
        out.add(ExportOutcome(saved, 'Slide ${i + 1}: saved ${_still.value.fileName(slideFileName(i))}${savedName.endsWith('.jpg') ? ' (${_still.value.label})' : ''}'));
      } finally {
        slide.dispose();
      }
    }
    return out;
  }

  void _resetPosition(EditorSession ss) {
    final p = defaultCaptionPosition(ss.document, ss.layout());
    ss.beginGroup();
    ss.set(p.px, p.x);
    ss.set(p.py, p.y);
    ss.endGroup();
    HapticFeedback.selectionClick();
    _changed();
  }

  Widget _transport() {
    final v = _video;
    return EditorTransportBar(
      playing: _playing,
      soundOn: _soundOn,
      enabled: v != null,
      position: _pos,
      duration: v?.duration ?? 0,
      onPlay: () { _togglePlay(); },
      onToggleSound: () { _toggleSound(); },
    );
  }

  Widget _timeline(EditorSession ss) {
    final v = _video;
    final dur = v?.duration ?? 0;
    if (v == null || dur <= 0) return const SizedBox.shrink();
    final (start, end) = _trim(ss);
    return Padding(
      key: const ValueKey('editor-timeline'),
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
      child: Column(children: [
        TrimBar(
          duration: dur,
          start: start,
          end: end,
          position: _pos,
          film: _film,
          onTrimStart: ss.beginGroup,
          onTrim: (a, b) {
            if (_multi(ss)) {
              final l = _segs(ss);
              final i = _seg.clamp(0, l.length - 1);
              ss.set('/video/segments/$i', l[i].copyWith(startMs: (a * 10).round() * 100, endMs: (b * 10).round() * 100).toJson());
            } else {
              ss.set('/video/trimStart', (a * 10).round() / 10);
              ss.set('/video/trimEnd', (b * 10).round() / 10);
            }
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
            _syncVoPreview(ss, playing: false);
          },
        ),
        const SizedBox(height: 6),
        EditorVoiceoverTrack(
          duration: dur,
          clips: VoiceoverTrack.of(_vid(ss)).clips,
          speed: _speed(ss),
          multi: _multi(ss),
          trimStart: start,
          segIndex: _seg,
          segs: [for (final g in _segs(ss)) (startMs: g.startMs, endMs: g.endMs)],
          selectedId: _voSelected,
          peaks: _voPeaks,
          recordingStartMs: _voRecording ? _voStartMs : null,
          recordingMs: _voMs,
          recordingLevels: List.of(_voLevels),
          onSelect: (id) {
            setState(() {
              _voSelected = id;
              if (id != null) _tool = _DockTool.sound;
            });
          },
          onMove: (clip, startMs) => _writeVo(ss, VoiceoverTrack.of(_vid(ss)).replacing(moveVoiceover(clip, startMs))),
          onTrimStart: (clip, startMs) => _writeVo(ss, VoiceoverTrack.of(_vid(ss)).replacing(trimVoiceoverStart(clip, startMs, _speed(ss)))),
          onTrimEnd: (clip, endMs) => _writeVo(ss, VoiceoverTrack.of(_vid(ss)).replacing(trimVoiceoverEnd(clip, endMs, _speed(ss)))),
        ),
        const SizedBox(height: 4),
        const EditorCaptionTrack(),
      ]),
    );
  }

  /// Multi-clip stitch & middle cut: segment chips, split at playhead, delete, reorder, + Add clip.
  Widget _clipsRow(EditorSession ss) {
    final l = _segs(ss);
    final multi = _multi(ss);
    final speed = _speed(ss);
    return SizedBox(
      height: 34,
      child: ListView(scrollDirection: Axis.horizontal, children: [
        if (multi)
          for (var i = 0; i < l.length; i++) ...[
            ProPill(
              key: ValueKey('seg-$i'),
              dense: true,
              label: '${i + 1} · ${clock(l[i].lengthMs / 1000)}',
              on: i == _seg,
              onTap: () {
                _seg = i;
                _ensureSegmentLoaded(ss);
              },
            ),
            const SizedBox(width: 6),
          ],
        ProPill(key: const ValueKey('split-playhead'), dense: true, icon: Icons.content_cut_rounded, label: 'Split at playhead', on: false, onTap: () {
          if (!multi) {
            // materialize the single clip + trim as the first segment, then split it
            final base = _segs(ss);
            if (base.isEmpty) return;
            ss.beginGroup();
            _setSegments(ss, base);
            _splitAtPlayhead(ss);
            ss.endGroup();
          } else {
            _splitAtPlayhead(ss);
          }
        }),
        if (multi && l.length > 1) ...[
          const SizedBox(width: 6),
          ProPill(key: const ValueKey('delete-segment'), dense: true, icon: Icons.delete_outline_rounded, label: 'Delete', on: false, onTap: () {
            _setSegments(ss, removeSegment(l, _seg));
            _ensureSegmentLoaded(ss);
          }),
          const SizedBox(width: 6),
          ProPill(dense: true, icon: Icons.chevron_left_rounded, label: 'Move', on: false, onTap: _seg == 0 ? null : () { _setSegments(ss, moveSegment(l, _seg, _seg - 1)); _seg--; setState(() {}); }),
          const SizedBox(width: 6),
          ProPill(dense: true, icon: Icons.chevron_right_rounded, label: 'Move', on: false, onTap: _seg >= l.length - 1 ? null : () { _setSegments(ss, moveSegment(l, _seg, _seg + 1)); _seg++; setState(() {}); }),
        ],
        if (multi) ...[
          const SizedBox(width: 6),
          ProPill(key: const ValueKey('clip-volume'), dense: true, icon: l[_seg.clamp(0, l.length - 1)].volume <= 0 ? Icons.volume_off_rounded : Icons.volume_up_rounded,
              label: 'Clip volume · ${volumeLabel(l[_seg.clamp(0, l.length - 1)].volume)}', on: false, onTap: () => _showClipVolume(ss)),
        ],
        const SizedBox(width: 6),
        ProPill(key: const ValueKey('remove-silences'), dense: true, icon: Icons.graphic_eq_rounded, label: 'Remove silences', on: false, onTap: () => _showRemoveSilences(ss)),
        const SizedBox(width: 6),
        ProPill(key: const ValueKey('freeze-frame'), dense: true, icon: Icons.pause_presentation_outlined, label: 'Freeze frame', on: false, onTap: () {
          final l = addFreezeAt(freezeFramesOf(_vid(ss)), _timelineMs(ss));
          if (ss.set('/video/freezeFrames', [for (final f in l) f.toJson()])) {
            _changed();
            ScaffoldMessenger.maybeOf(context)?.showSnackBar(const SnackBar(content: Text('Freeze frame added · edit hold & callout in Media')));
          }
        }),
        const SizedBox(width: 6),
        ProPill(key: const ValueKey('add-clip'), dense: true, icon: Icons.add_rounded, label: 'Add clip', on: false, onTap: () {
          if (!multi) {
            final base = _segs(ss);
            if (base.isNotEmpty) _setSegments(ss, base);
          }
          _addClip(ss);
        }),
        if (speed != 1) ...[
          const SizedBox(width: 10),
          Center(child: Text(speedLabel(speed), style: Pro.mono.copyWith(color: Pro.accent))),
        ],
      ]),
    );
  }

  Widget _dock(EditorSession ss, DesignKind kind) {
    final tools = <EditorTool>[
      EditorTool(id: 'media-button', icon: Icons.perm_media_outlined, label: 'Media', onTap: () => _openTool(_DockTool.media)),
      if (kind != DesignKind.captionCard) EditorTool(id: 'tool-edit', icon: Icons.content_cut_rounded, label: 'Edit', onTap: () => _openTool(_DockTool.edit)),
      if (kind != DesignKind.captionCard) EditorTool(id: 'tool-sound', icon: Icons.graphic_eq_rounded, label: 'Sound', onTap: () => _openTool(_DockTool.sound)),
      EditorTool(id: 'tool-caption', icon: Icons.text_fields_rounded, label: 'Caption', onTap: () => _openTool(_DockTool.caption)),
      EditorTool(id: 'tool-templates', icon: Icons.dashboard_customize_outlined, label: 'Templates', onTap: () => _openTool(_DockTool.templates)),
      EditorTool(id: 'tool-more', icon: Icons.more_horiz_rounded, label: 'More', onTap: () => _openTool(_DockTool.more)),
    ];
    return EditorToolDock(tools: tools, selectedId: null);
  }

  Widget _trayChild(EditorSession ss, DesignKind kind, _DockTool tool) {
    return switch (tool) {
      _DockTool.media => Column(children: [
          _importShortcuts(ss, kind),
          Expanded(child: _inlineInspector(ss, InspectorPanel.media, includeAudio: false)),
        ]),
      _DockTool.edit => _editTray(ss, kind),
      _DockTool.sound => _audioTray(ss),
      _DockTool.caption => _captionTray(ss),
      _DockTool.templates => _templatesTray(ss),
      _DockTool.more => _moreTray(ss),
    };
  }

  Widget _captionTray(EditorSession ss) {
    final panel = switch (_captionPane) {
      'style' => InspectorPanel.style,
      'scale' => InspectorPanel.scale,
      'brand' => InspectorPanel.brand,
      'animate' => InspectorPanel.animate,
      _ => InspectorPanel.text,
    };
    return Column(children: [
      EditorSubPills(
        items: const [('text', 'Text'), ('style', 'Style'), ('scale', 'Scale & Date'), ('animate', 'Animate'), ('brand', 'Brand')],
        selected: _captionPane,
        onSelect: (id) => setState(() => _captionPane = id),
      ),
      Expanded(child: _inlineInspector(ss, panel)),
    ]);
  }

  Widget _editTray(EditorSession ss, DesignKind kind) {
    return Column(children: [
      EditorSubPills(
        items: [
          if (kind == DesignKind.video) ('clip', 'Clip'),
          ('crop', 'Crop & Ratio'),
        ],
        selected: kind == DesignKind.video ? _hubPane : 'crop',
        onSelect: (id) => setState(() {
          _hubPane = id;
          _cropEditing = id == 'crop';
          if (_cropEditing) _liveCrop = MediaCrop.of(ss.document);
        }),
      ),
      Expanded(child: kind == DesignKind.video && _hubPane != 'crop' ? _trimTray(ss) : _cropTray(ss, kind)),
    ]);
  }

  Widget _cropTray(EditorSession ss, DesignKind kind) {
    return ListView(padding: EdgeInsets.zero, children: [
      CropTrayBar(
        preset: _cropPreset,
        onPreset: (label) {
          final canvasAspect = () {
            final a = '${ss.document['canvas']['aspectRatio'] ?? '9/16'}';
            final p = a.split('/');
            if (p.length == 2) {
              final w = double.tryParse(p[0]), h = double.tryParse(p[1]);
              if (w != null && h != null && h != 0) return w / h;
            }
            return 9 / 16;
          }();
          final aspect = switch (label) {
            'Free' => null,
            'Original' => canvasAspect,
            '9:16' => 9 / 16,
            '4:5' => 4 / 5,
            '1:1' => 1.0,
            '16:9' => 16 / 9,
            _ => null,
          };
          setState(() {
            _cropPreset = label;
            _cropEditing = true;
            if (label == 'Free') return;
            _liveCrop = (label == 'Original' ? MediaCrop.identity : _liveCrop.withAspect(aspect));
          });
        },
        onReset: () {
          ss.beginGroup();
          ss.set('/canvas/crop', MediaCrop.identity.toJson());
          ss.endGroup();
          setState(() {
            _liveCrop = MediaCrop.identity;
            _cropPreset = 'Free';
          });
          _changed();
        },
        onApply: () {
          ss.set('/canvas/crop', _liveCrop.toJson());
          setState(() => _cropEditing = false);
          _changed();
        },
      ),
      _canvasAspectRow(ss, kind),
    ]);
  }

  Widget _canvasAspectRow(EditorSession ss, DesignKind kind) {
    if (kind == DesignKind.captionCard) return const SizedBox.shrink();
    final aspects = kind == DesignKind.video ? videoAspects : photoAspects;
    final current = '${ss.document['canvas']['aspectRatio'] ?? '9/16'}';
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const Text('Canvas ratio', style: Pro.eyebrow),
        const SizedBox(height: 8),
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final a in aspects)
            ProPill(
              label: a.$1.replaceAll('/', ':'),
              on: current == a.$1,
              onTap: () {
                ss.beginGroup();
                ss.set('/canvas/aspectRatio', a.$1);
                ss.set('/canvas/height', heightForAspect(a.$1));
                ss.endGroup();
                _changed();
              },
            ),
        ]),
      ]),
    );
  }

  Widget _inlineInspector(EditorSession ss, InspectorPanel panel, {bool includeAudio = true}) {
    return Inspector(
      key: ValueKey('inline-${panel.name}-$includeAudio'),
      state: widget.state,
      session: ss,
      inline: true,
      includeAudio: includeAudio,
      onClose: () => setState(() => _tool = null),
      onChanged: () {
        _changed();
        _syncMusic(ss);
      },
      onPickMedia: _pickMedia,
      panel: panel,
      onSubtitles: () => _openSubtitles(ss),
      onGraphics: () async {
        await showNewsGraphicsSheet(context, ss, _changed, () => _timelineMs(ss));
        _changed();
      },
      onVoiceover: () => _recordVoiceover(ss),
      onExportReel: ss.document['kind'] != 'video' ? () => _exportReel(ss) : null,
    );
  }

  Widget _importShortcuts(EditorSession ss, DesignKind kind) {
    final video = kind == DesignKind.video;
    final card = kind == DesignKind.captionCard;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (!card)
          Row(children: [
            Expanded(
              child: FilledButton.icon(
                style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(44)),
                onPressed: () { _pickMedia(); },
                icon: Icon(video ? Icons.video_library_outlined : Icons.photo_library_outlined, size: 18),
                label: Text(video ? (_hasClip(ss) ? 'Replace Media' : 'Pick Video') : 'Pick Photo'),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: OutlinedButton.icon(
                key: const ValueKey('tray-paste-x'),
                style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(44), foregroundColor: Pro.text),
                onPressed: () => _pasteX(ss),
                icon: const Icon(Icons.alternate_email_rounded, size: 18),
                label: const Text('X Link'),
              ),
            ),
          ])
        else
          const Text('Text cards stay transparent. Paste a link to fill the headline, or switch to a photo or video from More.', style: Pro.caption),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            key: const ValueKey('tray-paste-link'),
            onPressed: () => _pasteAnyLink(ss),
            icon: const Icon(Icons.link_rounded, size: 18),
            label: const Text('Paste any link'),
          ),
        ),
      ]),
    );
  }

  /// X / Twitter: download the video when the post has one and use the post text as the headline.
  Future<void> _pasteX(EditorSession ss) async {
    final kind = DesignKind.fromId('${ss.document['kind']}');
    final r = await showXLinkSheet(
      context,
      outPath: () async => '${await postImageOutPath()}.png',
      allowPhotoCard: kind == DesignKind.photoGraphic,
      allowVideo: true,
    );
    if (r == null || !mounted) return;
    final cur = widget.state.session;
    if (cur == null) return;
    if (r.video != null) {
      if (cur.document['kind'] == 'video') {
        widget.state.applyPostImport(cur, title: r.title, credit: r.credit, quote: r.quote, clearHeadline: r.clearHeadline, tweet: r.tweet);
        _syncHead(cur);
        await _pickMedia(preset: r.video);
      } else {
        widget.state.startFromTweetVideo(r);
      }
      return;
    }
    widget.state.applyPostImport(cur, title: r.title, credit: r.credit, imagePath: r.imagePath, quote: r.quote, clearHeadline: r.clearHeadline, tweet: r.tweet);
    _syncHead(cur);
    _changed();
  }

  Future<void> _pasteAnyLink(EditorSession ss) async {
    final r = await showPostImportSheet(context, applyToCurrent: true);
    if (r == null || !mounted || widget.state.session == null) return;
    commitPostImport(widget.state, r, applyToCurrent: r.video == null);
    final cur = s;
    if (cur != null) _syncHead(cur);
    _changed();
  }

  Widget _trimTray(EditorSession ss) {
    final v = _video;
    if (v == null || v.duration <= 0) {
      return const Padding(padding: EdgeInsets.all(20), child: Text('Pick a video, then drag the handles on the filmstrip to trim.', style: Pro.caption));
    }
    final (start, end) = _trim(ss);
    final segsAll = _segs(ss);
    final editSec = _multi(ss) ? totalMs(segsAll) / 1000 : end - start;
    final limited = outputSeconds(editSec, _speed(ss)) > maxExportSeconds;
    return ListView(padding: const EdgeInsets.fromLTRB(16, 12, 16, 16), children: [
      const Text('Drag the handles on the filmstrip above to set in and out. Drag the strip to scrub.', style: Pro.caption),
      const SizedBox(height: 12),
      Row(children: [
        Text('IN ${clock(start, tenths: true)}', style: Pro.mono.copyWith(fontSize: 12)),
        const SizedBox(width: 12),
        Text('OUT ${clock(end, tenths: true)}', style: Pro.mono.copyWith(fontSize: 12)),
        const Spacer(),
        Text(limited ? 'Export keeps 03:00' : 'MAX 03:00', style: Pro.mono.copyWith(fontSize: 11, color: limited ? Pro.accent : Pro.text3)),
      ]),
      const SizedBox(height: 14),
      _clipsRow(ss),
    ]);
  }

  Widget _audioTray(EditorSession ss) {
    if (ss.document['kind'] != 'video' || ss.document['video'] is! Map) {
      return const Padding(padding: EdgeInsets.all(20), child: Text('Audio mixing belongs to a video project. Import a clip, then set volume, music and a voiceover here.', style: Pro.caption));
    }
    void rebuild() {
      if (mounted) setState(() {});
    }
    void changed() {
      _changed();
      _syncMusic(ss);
    }
    return ListView(padding: const EdgeInsets.only(bottom: 12), children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
        child: Row(children: [
          Expanded(
            child: FilledButton.icon(
              key: const ValueKey('sound-mute'),
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
              onPressed: () { _toggleSound(); },
              icon: Icon(_soundOn ? Icons.volume_up_rounded : Icons.volume_off_rounded),
              label: Text(_soundOn ? 'Mute original' : 'Unmute original'),
            ),
          ),
        ]),
      ),
      ...speedAndAudioSections(context, ss, changed, rebuild),
      ...wave2dAudioSections(
        context,
        ss,
        changed,
        rebuild,
        onRecord: () => _recordVoiceover(ss),
        onStopRecord: () => _stopVoiceover(ss),
        recording: _voRecording,
        recordingMs: _voMs,
        recordingLevels: List.of(_voLevels),
        selectedId: _voSelected,
        onKeep: () => setState(() {
          _voSelected = null;
          _tool = null;
        }),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
        child: OutlinedButton.icon(
          key: const ValueKey('sound-remove-silences'),
          style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48), foregroundColor: Pro.text),
          onPressed: () => _showRemoveSilences(ss),
          icon: const Icon(Icons.graphic_eq_rounded),
          label: const Text('Remove silences'),
        ),
      ),
      waveformSection(ss, changed, rebuild, isVideo: true),
    ]);
  }

  Widget _templatesTray(EditorSession ss) {
    final saved = widget.state.engine.listTemplates();
    final builtIn = starterTemplates(widget.state.engine);
    void apply(Map<String, dynamic> t) {
      HapticFeedback.selectionClick();
      ss.applyTemplate(jsonEncode(t));
      _syncHead(ss);
      _changed();
    }
    return ListView(padding: const EdgeInsets.fromLTRB(8, 4, 8, 12), children: [
      ListTile(
        key: const ValueKey('tray-save-template'),
        leading: const Icon(Icons.bookmark_add_outlined),
        title: const Text('Save as template'),
        subtitle: const Text('Reuse this look. The clip and trim stay with this edit.'),
        onTap: () async {
          await _saveTemplate(ss);
          if (mounted) setState(() {});
        },
      ),
      const Padding(
        padding: EdgeInsets.fromLTRB(16, 4, 16, 8),
        child: Text('Applying a template keeps your photo, clip, trim and headline.', key: ValueKey('tray-universal-note'), style: Pro.caption),
      ),
      const Padding(padding: EdgeInsets.fromLTRB(16, 8, 16, 0), child: Text('Built-in', style: Pro.bodyStrong)),
      for (final t in builtIn)
        ListTile(
          key: ValueKey('tray-${t['id']}'),
          title: Text('${t['name']}'),
          subtitle: const Text(universalBadge),
          onTap: () => apply(t),
        ),
      const Padding(padding: EdgeInsets.fromLTRB(16, 8, 16, 0), child: Text('Saved', style: Pro.bodyStrong)),
      if (saved.isEmpty) const Padding(padding: EdgeInsets.all(16), child: Text('No saved templates yet', style: Pro.caption)),
      for (final t in saved)
        ListTile(
          key: ValueKey('tray-${t['id']}'),
          title: Text('${t['name']}'),
          subtitle: const Text(universalBadge),
          trailing: IconButton(
            tooltip: 'Template options',
            icon: const Icon(Icons.more_vert),
            onPressed: () async {
              await showTemplateActions(context, widget.state, t);
              if (mounted) setState(() {});
            },
          ),
          onTap: () => apply(t),
        ),
    ]);
  }

  Widget _moreTray(EditorSession ss) {
    final kind = '${ss.document['kind']}';
    return ListView(padding: const EdgeInsets.only(bottom: 8), children: [
      ListTile(
        key: const ValueKey('tool-account'),
        leading: const Icon(Icons.person_outline_rounded),
        title: const Text('Account & sign-in'),
        subtitle: const Text('Google and Supabase sync'),
        onTap: () => widget.state.selectTab(AppTab.account),
      ),
      if (_hasTweet(ss)) ListTile(leading: const Icon(Icons.alternate_email_rounded), title: const Text('Edit Tweet'), onTap: () => _editTweet(ss)),
      ListTile(leading: const Icon(Icons.history_rounded), title: const Text('Version history'), onTap: () => _menu(ss, 'versions')),
      if (kind != 'caption-card') ListTile(leading: const Icon(Icons.movie_filter_outlined), title: const Text('Intro / outro stingers'), onTap: () => _menu(ss, 'stingers')),
      if (kind != 'caption-card') ListTile(leading: const Icon(Icons.category_outlined), title: const Text('Add shape / arrow'), onTap: () => _menu(ss, 'add-shape')),
      if (kind != 'caption-card') ListTile(leading: const Icon(Icons.text_fields_rounded), title: const Text('Edit text layers'), onTap: () => _menu(ss, 'text-layers')),
      if (kind == 'photo-graphic') ListTile(leading: const Icon(Icons.grid_view_rounded), title: const Text('Photo collage'), onTap: () => _menu(ss, 'collage')),
      if (kind != 'video') ListTile(leading: const Icon(Icons.movie_outlined), title: const Text('Switch to video'), onTap: () => _menu(ss, 'switch-video')),
      if (kind != 'photo-graphic') ListTile(leading: const Icon(Icons.image_outlined), title: const Text('Switch to photo'), onTap: () => _menu(ss, 'switch-photo')),
      ListTile(leading: const Icon(Icons.tag_rounded), title: const Text('Post caption & hashtags'), onTap: () => _menu(ss, 'post-caption')),
      ListTile(leading: const Icon(Icons.sell_outlined), title: const Text('Manage tags / folder'), onTap: () => _menu(ss, 'tags')),
      ListTile(leading: const Icon(Icons.image_outlined), title: const Text('Cover frame'), onTap: () => _menu(ss, 'cover')),
      ListTile(leading: const Icon(Icons.bookmark_add_outlined), title: const Text('Save as template'), onTap: () => _menu(ss, 'save-template')),
      ListTile(leading: const Icon(Icons.drive_file_rename_outline_rounded), title: const Text('Rename'), onTap: () => _menu(ss, 'rename')),
      ListTile(leading: const Icon(Icons.file_open_outlined), title: const Text('Open design'), onTap: () => _menu(ss, 'open')),
      ListTile(leading: const Icon(Icons.download_rounded), title: const Text('Download design'), onTap: () => _menu(ss, 'download')),
    ]);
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

  /// Share to Chameleon: attaches media imported by MainActivity to the project AppState opened for it.
  Future<void> _consumeShared() async {
    final m = widget.state.sharedForEditor;
    final ss = s;
    if (m == null || ss == null) return;
    widget.state.sharedForEditor = null;
    final as_ = m['as'];
    if (as_ == 'quote') {
      final path = m['path'] as String;
      final id = 'ast_quote_${DateTime.now().millisecondsSinceEpoch}';
      widget.state.engine.registerAsset(id, '${m['contentType'] ?? 'image/png'}', path);
      widget.state.engine.setPref('asset:$id', path);
      ss.setAsset(id, path);
      final err = QuoteEdit.apply(ss, id: id, width: (m['width'] as num).toDouble(), height: (m['height'] as num).toDouble());
      _flash(err == null ? 'Quote screenshot added' : 'Could not add that image: $err');
      _changed();
    } else {
      await _pickMedia(preset: m);
    }
  }

  /// v2.1.9: photo <-> video inside the editor without losing the template's design. The new photo / clip is chosen first
  /// (cancel changes nothing), then the project switches type in place (one undo step) and the pick is attached.
  Future<void> _switchMedia(EditorSession ss, DesignKind target) async {
    Map<String, dynamic>? r;
    try {
      r = target == DesignKind.video ? await MediaService.pickVideo() : await MediaService.pickImage();
    } on Object catch (e) {
      _flash('Could not open media: $e');
      return;
    }
    if (r == null || !mounted || !identical(s, ss)) return;
    if (!widget.state.convertSessionKind(target)) return;
    _bound = null;
    setState(() {});
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return;
    await _pickMedia(preset: r);
    final cur = s;
    if (cur != null) _syncHead(cur);
    _changed();
  }

  Future<bool> _pickMedia({Map<String, dynamic>? preset}) async {
    final ss = s;
    if (ss == null) return false;
    var relinked = false;
    final kind = DesignKind.fromId(ss.document['kind'] as String);
    try {
      if (kind == DesignKind.photoGraphic) {
        final r = preset ?? await MediaService.pickImage();
        if (r == null || !mounted || !identical(s, ss)) return false;
        final path = r['path'] as String;
        final id = 'ast_${DateTime.now().millisecondsSinceEpoch}';
        widget.state.engine.registerAsset(id, '${r['contentType'] ?? 'image/jpeg'}', path);
        widget.state.engine.setPref('asset:$id', path);
        ss.setAsset(id, path);
        ss.set('/canvas/background/assetId', id);
        _changed();
      } else if (kind == DesignKind.video) {
        final r = preset ?? await MediaService.pickVideo();
        if (r == null || !mounted || !identical(s, ss)) return false;
        final poster = r['poster'] as String;
        final path = r['path'] as String;
        final id = 'ast_${DateTime.now().millisecondsSinceEpoch}';
        widget.state.engine.registerAsset(id, 'video/mp4', path);
        widget.state.engine.setPref('poster:${ss.document['id']}', poster);
        widget.state.engine.setPref('clip:${ss.document['id']}', path);
        // v2.1.2: a new / re-linked clip resets the trim and drops stale multi-clip segments (they could still
        // point at a clip deleted by an uninstall, so export kept failing even after re-picking the video).
        ss.beginGroup();
        applyClipReplacement(ss.set, (r['duration'] as num?)?.toDouble() ?? 0);
        ss.endGroup();
        _seg = 0;
        _loadedPath = null;
        await _openClip(ss, path);
        relinked = true;
      } else {
        _flash('Text cards are transparent PNGs, ready to drop on any photo or video.');
      }
    } on Object catch (e) {
      _flash('Could not open media: $e');
    }
    if (mounted) setState(() {});
    return relinked;
  }

  /// v2.1.2: true when this video project's main clip is set but its file is gone (deleted / app reinstalled).
  bool _clipMissing(EditorSession ss) {
    if (ss.document['kind'] != 'video') return false;
    return clipNeedsRelink(widget.state.engine.getPref('clip:${ss.document['id']}'), _readableFile);
  }

  Future<bool> _relinkVideo() async {
    final ok = await _pickMedia();
    if (ok) _flash('Video re-linked · ready to export');
    return ok;
  }

  /// Hardware MP4 export: the C++ core renders the caption + frame chrome once (transparent where the
  /// clip shows), then VideoExporter.kt decodes, composites in GLES and encodes with MediaCodec.
  Future<ExportOutcome> _exportVideo(EditorSession ss, {ExportPreset preset = ExportPreset.pro1080, String? name, bool notify = false}) async {
    final clip = widget.state.engine.getPref('clip:${widget.state.session?.document['id'] ?? ss.document['id']}');
    if (clip is! String) throw StateError('Choose a video first (Media).');
    widget.state.saveCurrent();
    final doc = ss.document;
    final layout = ss.layout();
    final fw = (layout['frame']['width'] as num).toDouble(), fh = (layout['frame']['height'] as num).toDouble();
    final dir = await getTemporaryDirectory();
    final overlay = '${dir.path}/overlay_${DateTime.now().microsecondsSinceEpoch}.png';
    final err = await _untimedOverlayPng(ss, overlay);
    if (err != null) throw StateError(err);
    final timedLayers = await _timedLayerArgs(ss, dir.path);
    final motionArgs = await _captionMotionExportArgs(ss);
    if (ss is FfiSession && timedLayers.isNotEmpty) ss.setPlayheadMs(1 << 40);  // animated card layers without the timed stickers
    final (start, end0) = _trim(ss);
    final end = math.min(end0, start + maxExportSeconds);
    final p3 = await phase3ExportArgs(ss, clip, start, end0);
    _timedKey = '';
    _syncTimedPreview();
    final plan = presetPlan(preset, fw, fh, (p3['outputSeconds'] as num).toDouble());
    final crop = MediaCrop.of(doc);
    final cropped = croppedExportSize(plan.width, plan.height, crop);
    final bg = doc['canvas']['background'] as Map<String, dynamic>;
    final sw = Stopwatch()..start();
    final r = await MediaService.exportVideo(_checkedExportArgs({
      'src': clip,
      'overlay': overlay,
      'width': cropped.width,
      'height': cropped.height,
      ...cropExportArgs(doc, origW: plan.width, origH: plan.height),
      'fit': bg['fit'] ?? 'cover',
      'focusX': (bg['focus']?['x'] as num?)?.toDouble() ?? 0.5,
      'focusY': (bg['focus']?['y'] as num?)?.toDouble() ?? 0.5,
      ...bgXformExportArgs(doc),
      'trimStart': start,
      'trimEnd': end,
      'audio': true,
      'bitrate': plan.videoBps,
      ...p3,
      if (timedLayers.isNotEmpty) 'timedLayers': timedLayers,
      ...motionArgs,
      ...await _stingerArgs(ss, cropped.width, cropped.height, dir.path),
      if (name != null) 'name': name,
      'notify': notify,
      'title': '${doc['name']} · ${preset.label}',
    }));
    debugPrint('[chameleon] CC_EXPORT_MP4 $r preset=${preset.id} in ${sw.elapsedMilliseconds} ms');
    final mb = ((r['bytes'] as num) / (1024 * 1024)).toStringAsFixed(1);
    return ExportOutcome(r['saved'] as String?, 'Saved MP4 · ${preset.label} · $mb MB · ${((r['durationMs'] as num) / 1000).toStringAsFixed(1)} s');
  }

  /// A validated clone of [ss] at [ratio] (caption clamped by the C++ core) with the same assets registered.
  EditorSession _cloneAt(EditorSession ss, String ratio) {
    final json = retargetJson(ss, ratio) ?? ss.toJson();
    final c = widget.state.engine.openDocument(json);
    if (ss is FfiSession) ss.assets.forEach(c.setAsset);
    if (ss.document['kind'] == 'video') c.setAsset('__video_frame', 'live');
    return c;
  }

  Future<List<ExportOutcome>> _exportBatch(EditorSession ss, bool mp4, ExportPreset preset, List<String> ratios, void Function(String) status) async {
    final list = normalizeBatch(ratios);
    final base = '${safeBaseName('${ss.document['name']}')}_${DateTime.now().millisecondsSinceEpoch}';
    final out = <ExportOutcome>[];
    for (var i = 0; i < list.length; i++) {
      status(batchProgressLabel(i, list.length, list[i]));
      final c = _cloneAt(ss, list[i]);
      try {
        out.add(mp4 ? await _exportVideo(c, preset: preset, name: batchFileName(base, list[i], 'mp4')) : await _exportPng(c, name: batchFileName(base, list[i], 'png')));
      } finally {
        c.dispose();
      }
    }
    return out;
  }

  /// Background queue: each MP4 runs one after another with an Android progress notification.
  Future<void> _enqueueBackground(EditorSession ss, ExportPreset preset, List<String> ratios) async {
    try { await MediaService.requestNotifications(); } on Object { /* notifications optional */ }
    widget.state.saveCurrent();
    final list = ratios.isEmpty ? <String>[] : normalizeBatch(ratios);
    final base = '${safeBaseName('${ss.document['name']}')}_${DateTime.now().millisecondsSinceEpoch}';
    final targets = list.isEmpty ? <String?>[null] : list;
    for (final r in targets) {
      final c = r == null ? widget.state.engine.openDocument(ss.toJson()) : _cloneAt(ss, r);
      if (r == null) {
        if (ss is FfiSession) ss.assets.forEach(c.setAsset);
        c.setAsset('__video_frame', 'live');
      }
      final clipKey = 'clip:${ss.document['id']}';
      widget.state.exports.add('${ss.document['name']}${r == null ? '' : ' ${ratioLabel(r)}'}', (progress) async {
        void listen() => progress(MediaService.exportProgress.value);
        MediaService.exportProgress.addListener(listen);
        try {
          final clip = widget.state.engine.getPref(clipKey);
          if (clip is! String) throw StateError('Choose a video first (Media).');
          final o = await _exportVideoDetached(c, clip, preset, r == null ? null : batchFileName(base, r, 'mp4'));
          return o;
        } finally {
          MediaService.exportProgress.removeListener(listen);
          c.dispose();
        }
      });
    }
  }

  /// Same as _exportVideo but independent of this screen's state (keeps running after the editor changes project).
  Future<String?> _exportVideoDetached(EditorSession c, String clip, ExportPreset preset, String? name) async {
    final doc = c.document;
    final layout = c.layout();
    final fw = (layout['frame']['width'] as num).toDouble(), fh = (layout['frame']['height'] as num).toDouble();
    final dir = await getTemporaryDirectory();
    final overlay = '${dir.path}/overlay_bg_${DateTime.now().microsecondsSinceEpoch}.png';
    final err = await _untimedOverlayPng(c, overlay);
    if (err != null) throw StateError(err);
    final timedLayers = await _timedLayerArgs(c, dir.path);
    final motionArgs = await _captionMotionExportArgs(c);
    final v = doc['video'] as Map<String, dynamic>;
    final dur = ((v['sourceDuration'] as num?) ?? 0).toDouble();
    final start = ((v['trimStart'] as num?) ?? 0).toDouble();
    var end = ((v['trimEnd'] as num?) ?? 0).toDouble();
    if (end <= start) end = dur;
    final p3 = await phase3ExportArgs(c, clip, start, end);
    end = math.min(end, start + maxExportSeconds);
    final plan = presetPlan(preset, fw, fh, (p3['outputSeconds'] as num).toDouble());
    final crop = MediaCrop.of(doc);
    final cropped = croppedExportSize(plan.width, plan.height, crop);
    final bg = doc['canvas']['background'] as Map<String, dynamic>;
    final r = await MediaService.exportVideo(_checkedExportArgs({
      'src': clip, 'overlay': overlay, 'width': cropped.width, 'height': cropped.height,
      ...cropExportArgs(doc, origW: plan.width, origH: plan.height),
      'fit': bg['fit'] ?? 'cover',
      'focusX': (bg['focus']?['x'] as num?)?.toDouble() ?? 0.5,
      'focusY': (bg['focus']?['y'] as num?)?.toDouble() ?? 0.5,
      ...bgXformExportArgs(doc),
      'trimStart': start, 'trimEnd': end, 'audio': true, 'bitrate': plan.videoBps, ...p3,
      if (timedLayers.isNotEmpty) 'timedLayers': timedLayers,
      ...motionArgs,
      if (name != null) 'name': name, 'notify': true, 'title': '${doc['name']} · ${preset.label}',
    }));
    return r['saved'] as String?;
  }

  /// Cover frame: exact frame at the playhead + the C++ overlay, saved as a lossless PNG.
  Future<String> _exportCover(EditorSession ss) async {
    final clip = widget.state.engine.getPref('clip:${ss.document['id']}');
    if (clip is! String) throw StateError('Choose a video first (Media).');
    if (_playing) await _togglePlay();
    final layout = ss.layout();
    final fw = (layout['frame']['width'] as num).toDouble(), fh = (layout['frame']['height'] as num).toDouble();
    final dir = await getTemporaryDirectory();
    final overlay = '${dir.path}/cover_overlay_${DateTime.now().microsecondsSinceEpoch}.png';
    final err = await ss.exportPng(overlay);
    if (err != null) throw StateError(err);
    final (start, end) = _trim(ss);
    final t = _pos.value.clamp(start, end);
    final plan = presetPlan(ExportPreset.pro1080, fw, fh, 1);
    final crop = MediaCrop.of(ss.document);
    final cropped = croppedExportSize(plan.width, plan.height, crop);
    final bg = ss.document['canvas']['background'] as Map<String, dynamic>;
    final saved = await MediaService.coverFrame({
      'path': _loadedPath ?? clip, 'seconds': t, 'overlay': overlay, 'width': cropped.width, 'height': cropped.height,
      ...cropExportArgs(ss.document, origW: plan.width, origH: plan.height),
      'fit': bg['fit'] ?? 'cover',
      'focusX': (bg['focus']?['x'] as num?)?.toDouble() ?? 0.5,
      'focusY': (bg['focus']?['y'] as num?)?.toDouble() ?? 0.5,
      ...bgXformExportArgs(ss.document),
      'name': '${safeBaseName('${ss.document['name']}')}_${DateTime.now().millisecondsSinceEpoch}_cover.png',
    });
    if (saved == null) throw StateError('No frame');
    return saved;
  }

  /// Photo (or any non-video project) -> MP4 from the Media panel: asks for optional music, shows a progress dialog and
  /// renders with [_renderReel]. The Export & Share sheet calls [_renderReel] directly.
  Future<void> _exportReel(EditorSession ss) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    void say(String m, {String? share}) => messenger?.showSnackBar(SnackBar(
        content: Text(m), action: share == null ? null : SnackBarAction(label: 'Share', onPressed: () => MediaService.share(share))));
    final music = await showDialog<String>(context: context, builder: (c) => AlertDialog(
          title: const Text('Background music?'),
          content: const Text('Add a looping MP3 / M4A / WAV track under the video (fades out at the end).'),
          actions: [
            TextButton(key: const ValueKey('reel-cancel'), onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
            TextButton(onPressed: () => Navigator.pop(c, ''), child: const Text('No music')),
            FilledButton(onPressed: () => Navigator.pop(c, 'pick'), child: const Text('Choose music')),
          ],
        ));
    if (music == null) return;
    String? audio;
    if (music == 'pick') {
      final a = await MediaService.pickAudio();
      audio = a?['path'] as String?;
    }
    if (!mounted) return;
    final m = MotionSettings.fromJson(ss.document['motion']);
    MediaService.wire();
    MediaService.exportProgress.value = 0;
    var dialogOpen = true;
    unawaited(showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (c) => AlertDialog(
        title: Text('Rendering ${m.durationSec} s video'),
        content: ValueListenableBuilder<double>(
          valueListenable: MediaService.exportProgress,
          builder: (_, p, __) => Column(mainAxisSize: MainAxisSize.min, children: [LinearProgressIndicator(value: p), const SizedBox(height: 8), Text('${(p * 100).round()}%')]),
        ),
        actions: [TextButton(key: const ValueKey('reel-export-cancel'), onPressed: MediaService.cancelExport, child: const Text('Cancel'))],
      ),
    ).whenComplete(() => dialogOpen = false));
    void closeDialog() {
      if (dialogOpen && mounted) Navigator.of(context, rootNavigator: true).pop();
    }
    try {
      final o = await _renderReel(ss, preset: ExportPreset.pro1080, audio: audio);
      closeDialog();
      say(o.summary, share: o.saved);
    } on PlatformException catch (e) {
      closeDialog();
      say(e.code == 'cancelled' ? 'Video export cancelled' : 'Video export failed: ${e.message}');
    } on Object catch (e) {
      closeDialog();
      say('Video export failed: $e');
    }
  }

  /// A tiny solid PNG used as the "photo" for card-only projects (no photo attached): the card is rendered over it.
  Future<String> _reelBackdrop(Map<String, dynamic> bg, String dir) async {
    var color = const ui.Color(0xFF0E0F12);
    final hex = bg['type'] == 'solid' ? bg['color'] : null;
    if (hex is String && RegExp(r'^#[0-9a-fA-F]{6}$').hasMatch(hex)) color = ui.Color(0xFF000000 | int.parse(hex.substring(1), radix: 16));
    final rec = ui.PictureRecorder();
    ui.Canvas(rec).drawRect(const ui.Rect.fromLTWH(0, 0, 16, 16), ui.Paint()..color = color);
    final img = await rec.endRecording().toImage(16, 16);
    final bytes = (await img.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List();
    final path = '$dir/reel_backdrop_${DateTime.now().microsecondsSinceEpoch}.png';
    await File(path).writeAsBytes(bytes);
    return path;
  }

  /// Any non-video project -> MP4: the C++ core renders the full caption card (headline, badge, source credit, tweet quote,
  /// stickers, waveform...) over a transparent frame, PhotoVideoExporter.kt animates the photo behind it (default 8 s Zoom
  /// In & Out), grades it, blurs privacy boxes and muxes optional music. Projects without a photo use a plain backdrop.
  Future<ExportOutcome> _renderReel(EditorSession ss, {required ExportPreset preset, String? audio}) async {
    final doc = ss.document;
    final bg = doc['canvas']['background'] as Map<String, dynamic>;
    final id = bg['assetId'];
    final dir = await getTemporaryDirectory();
    var photo = id is String && ss is FfiSession ? ss.assets[id] : null;
    photo ??= await _reelBackdrop(bg, dir.path);
    widget.state.saveCurrent();
    final m = MotionSettings.fromJson(doc['motion']);
    final layout = ss.layout();
    final fw = (layout['frame']['width'] as num).toDouble(), fh = (layout['frame']['height'] as num).toDouble();
    final overlay = '${dir.path}/reel_overlay_${DateTime.now().microsecondsSinceEpoch}.png';
    final clone = Map<String, dynamic>.from(jsonDecode(ss.toJson()) as Map);
    final file = clone.containsKey('document') ? (clone['document'] as Map).cast<String, dynamic>() : clone;
    (file['canvas'] as Map)['background'] = {'type': 'transparent'};
    file.remove('privacyBoxes');
    file['overlays'] = untimedStickers(ss.document);  // v2.2.2 timed stickers are separate layers
    file.remove('grade');
    final c = widget.state.engine.openDocument(jsonEncode(clone));
    if (ss is FfiSession) ss.assets.forEach(c.setAsset);
    try {
      final err = await c.exportPng(overlay);
      if (err != null) throw StateError(err);
    } finally {
      c.dispose();
    }
    final plan = presetPlan(preset, fw, fh, m.durationSec.toDouble());
    final crop = MediaCrop.of(doc);
    final cropped = croppedExportSize(plan.width, plan.height, crop);
    MediaService.wire();
    final r = await MediaService.exportPhotoVideo({
      'photo': photo,
      'overlay': overlay,
      'width': cropped.width,
      'height': cropped.height,
      ...cropExportArgs(doc, origW: plan.width, origH: plan.height),
      'fit': bg['fit'] ?? 'cover',
      'focusX': (bg['focus']?['x'] as num?)?.toDouble() ?? 0.5,
      'focusY': (bg['focus']?['y'] as num?)?.toDouble() ?? 0.5,
      ...bgXformExportArgs(doc),
      'scrim': bg['scrim'] == true,
      'style': m.style.id,
      'durationSec': m.durationSec,
      'bitrate': plan.videoBps,
      if (audio != null) 'bgAudio': audio,
      'bgVolume': 0.6,
      'fadeOut': 1.5,
      ...wave2cExportArgs(doc),
      ...wave2dReelArgs(doc),
      'timedLayers': await _timedLayerArgs(ss, dir.path),
      ...await _captionMotionExportArgs(ss, transparent: true),
      ...await _stingerArgs(ss, cropped.width, cropped.height, dir.path),
      'name': '${safeBaseName('${doc['name']}')}_${DateTime.now().millisecondsSinceEpoch}_reel.mp4',
    });
    final saved = r['saved'] as String?;
    return ExportOutcome(saved, 'Saved ${m.summary} video to ${saved ?? ''}');
  }

  Future<ExportOutcome> _exportPng(EditorSession ss, {String? name}) async {
    widget.state.saveCurrent();
    final dir = await getTemporaryDirectory();
    name ??= 'chameleon-${DateTime.now().millisecondsSinceEpoch}.png';
    final path = '${dir.path}/$name';
    final sw = Stopwatch()..start();
    final err = await ss.exportPng(path);
    debugPrint('[chameleon] CC_EXPORT png in ${sw.elapsedMilliseconds} ms err=$err');
    if (err != null) throw StateError(err);
    await cropPngFile(path, MediaCrop.of(ss.document));
    final (saved, _) = await _saveStill(path, name);
    return ExportOutcome(saved, 'Saved ${_still.value.jpeg ? _still.value.label : 'PNG'} to ${saved ?? path}');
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

/// Decoded drag layers for one document revision at one preview size.
class _Layers {
  _Layers(this.revision, this.px, this.base, this.card, this.top);
  final int revision;
  final Size px;
  final ui.Image base, card, top;
  void dispose() {
    base.dispose();
    card.dispose();
    top.dispose();
  }
}

/// v2.1.1: verifies every clip exists (clear message instead of "Failed to instantiate extractor.") and drops
/// blank / missing music and voiceover paths before the native exporter sees them.
bool _readableFile(String p) {
  if (p.startsWith('content://')) return true;
  try {
    final f = File(p);
    return f.existsSync() && f.lengthSync() > 0;
  } on Object {
    return false;
  }
}

Map<String, Object?> _checkedExportArgs(Map<String, Object?> args) {
  final problem = exportSourceProblem(args, _readableFile);
  if (problem != null) throw StateError(problem);
  return sanitizeExportAudio(args, _readableFile);
}

/// Phase 3 MP4 arguments: ordered segments (capped to 3:00 of output), speed, audio mix, subtitles and,
/// for the card entrance animation, the split base / card / top layers as raw RGBA files.
Future<Map<String, Object?>> phase3ExportArgs(EditorSession c, String clip, double trimStart, double trimEnd) async {
  final v = (c.document['video'] as Map?)?.cast<String, dynamic>() ?? <String, dynamic>{};
  final speed = snapSpeed(v['playbackSpeed']);
  var segs = exportSegments(v, clip, trimStart, trimEnd, _readableFile);
  if (segs.isEmpty) segs = [VideoSegment(clip, (trimStart * 1000).round(), (trimEnd * 1000).round())];
  segs = capSegments(segs, (timelineCapSeconds(speed) * 1000).round());
  final mix = AudioMix.of(v);
  final anim = CardAnimation.fromId(v['cardAnimation']);
  final out = <String, Object?>{
    'segments': [for (final g in segs) g.toJson()],
    'outputSeconds': outputSeconds(totalMs(segs) / 1000, speed),
    'speed': speed,
    'clipVolume': mix.clipVolume,
    'fadeIn': mix.fadeIn,
    'fadeOut': mix.fadeOut,
    if (mix.bgPath != null && mix.bgPath!.isNotEmpty) 'bgAudio': mix.bgPath,
    'bgVolume': mix.bgVolume,
    'animation': anim.id,
    if (v['subtitlesEnabled'] == true) 'subtitles': [for (final q in cuesOf(v)) q.toJson()],
    'subStyle': v['subtitleStyle'] ?? 'boxed',
    'subSize': ((v['subtitleSize'] as num?) ?? 1).toDouble(),
    'subY': ((v['subtitleY'] as num?) ?? 0.82).toDouble(),
    ...wave2bExportArgs(v),
    ...wave2cExportArgs(c.document),
    ...wave2dExportArgs(c.document, speed),
  };
  if (anim != CardAnimation.none) {
    out['nativeLayers'] = true;
    out['layerJson'] = jsonEncode(c.document);
    if (c is FfiSession) out['layerAssets'] = Map<String, String>.from(c.assets);
  }
  return out;
}
