import 'package:flutter/foundation.dart';

import 'engine/engine.dart';

// ---------------------------------------------------------------- #17 Platform export presets
enum ExportPreset {
  pro1080('pro1080', '1080p Pro', 'Full 1080p · ~20 Mbps · razor-sharp'),
  whatsapp('whatsapp', 'WhatsApp-Ready', 'Under 16 MB · bitrate fitted to the clip'),
  fast720('fast720', 'Fast 720p', '720p · ~9 Mbps · quick drafts');

  const ExportPreset(this.id, this.label, this.blurb);
  final String id, label, blurb;
  static ExportPreset fromId(Object? id) => values.firstWhere((p) => p.id == id, orElse: () => pro1080);
}

class PresetPlan {
  const PresetPlan(this.width, this.height, this.videoBps, this.audioBps, this.estimatedBytes);
  final int width, height, videoBps, audioBps, estimatedBytes;
  double get estimatedMb => estimatedBytes / (1024 * 1024);
}

const int whatsappLimitBytes = 16 * 1024 * 1024;
/// Target ceiling for WhatsApp exports: 15.5 MB leaves room for the MP4 container.
const int whatsappTargetBytes = 15 * 1024 * 1024 + 512 * 1024;
const int defaultAudioBps = 128000;
/// v2.1.7: crisp-by-default bitrates (20 Mbps at 1080p, scaled with the pixel count for 720p) so H.264 never smears photo detail.
const int pro1080Bps = 20000000, fast720Bps = 9000000;

/// Video bitrate (bits/s) so [seconds] of H.264 + AAC at [audioBps] lands under [targetBytes]
/// (3% muxer overhead reserved). Clamped to 0.4–8 Mbps.
int whatsappVideoBitrate(double seconds, {int audioBps = defaultAudioBps, int targetBytes = whatsappTargetBytes}) {
  final s = seconds <= 0.5 ? 0.5 : seconds;
  final budgetBits = targetBytes * 8 * 0.97;
  final video = budgetBits / s - audioBps;
  return video.clamp(400000, 8000000).round();
}

int _even(double x) => (x.round() ~/ 2) * 2;

/// Output size, bitrates and estimated bytes for [preset] given the design frame (frame units) and trimmed duration.
PresetPlan presetPlan(ExportPreset preset, double frameW, double frameH, double seconds, {int audioBps = defaultAudioBps}) {
  final short = frameW < frameH ? frameW : frameH;
  int vbps;
  double target;
  switch (preset) {
    case ExportPreset.pro1080:
      target = 1080;
      vbps = pro1080Bps;
    case ExportPreset.fast720:
      target = 720;
      vbps = fast720Bps;
    case ExportPreset.whatsapp:
      vbps = whatsappVideoBitrate(seconds, audioBps: audioBps);
      // Long clips get a low bitrate: drop to 720p so WhatsApp doesn't crush a starved 1080p stream.
      target = vbps >= 3500000 ? 1080 : 720;
  }
  final scale = target / (short <= 0 ? 1 : short);
  final w = _even(frameW * scale), h = _even(frameH * scale);
  final bytes = ((vbps + audioBps) * (seconds <= 0 ? 0 : seconds) / 8 * 1.02).round();
  return PresetPlan(w, h, vbps, audioBps, bytes);
}

// ---------------------------------------------------------------- #5 Multi-ratio batch
const batchRatios = ['9/16', '4/5', '1/1'];
String ratioLabel(String r) => r.replaceAll('/', ':');
String ratioSuffix(String r) => '_${r.replaceAll('/', 'x')}';
String batchFileName(String base, String ratio, String ext) => '$base${ratioSuffix(ratio)}.$ext';
String batchProgressLabel(int index, int total, String ratio) => 'Exporting ${index + 1} of $total (${ratioLabel(ratio)})…';
/// Ratios in canonical order, de-duplicated, only supported ones.
List<String> normalizeBatch(Iterable<String> picked) => [for (final r in batchRatios) if (picked.contains(r)) r];
String safeBaseName(String name) {
  final s = name.replaceAll(RegExp(r'[^A-Za-z0-9_-]+'), '-').replaceAll(RegExp(r'-+'), '-');
  final t = s.replaceAll(RegExp(r'^-|-$'), '');
  return t.isEmpty ? 'chameleon' : (t.length > 40 ? t.substring(0, 40) : t);
}

/// Validated copy of the session's design at [aspect] (caption clamped inside the new frame by the C++ core).
String? retargetJson(EditorSession s, String aspect) => s is FfiSession ? s.retargetJson(aspect) : null;

// ---------------------------------------------------------------- #19 Tags / folders, #20 post caption
const defaultTags = ['Breaking', 'Sports', 'Politics', 'Client Work'];

Map<String, dynamic> projectMeta(Map<String, dynamic> doc) {
  final m = doc['meta'];
  final tags = m is Map && m['tags'] is List ? [for (final t in m['tags'] as List) if (t is String && t.trim().isNotEmpty) t.trim()] : <String>[];
  final caption = m is Map && m['postCaption'] is String ? m['postCaption'] as String : '';
  return {'tags': tags, 'postCaption': caption};
}

List<String> projectTags(Map<String, dynamic> doc) => List<String>.from(projectMeta(doc)['tags'] as List);
String postCaption(Map<String, dynamic> doc) => projectMeta(doc)['postCaption'] as String;

/// Cleans user tags: trimmed, <= 24 chars, case-insensitive unique, max 12 (mirrors the C++ validator).
List<String> cleanTags(Iterable<String> tags) {
  final out = <String>[];
  for (final raw in tags) {
    var t = raw.trim();
    if (t.isEmpty) continue;
    if (t.length > 24) t = t.substring(0, 24);
    if (out.any((x) => x.toLowerCase() == t.toLowerCase())) continue;
    if (out.length < 12) out.add(t);
  }
  return out;
}

bool setProjectTags(EditorSession s, List<String> tags) => s.set('/meta', {...projectMeta(s.document), 'tags': cleanTags(tags)});
bool setPostCaption(EditorSession s, String text) =>
    s.set('/meta', {...projectMeta(s.document), 'postCaption': text.length > 2200 ? text.substring(0, 2200) : text});

/// Filter row entries: All, the defaults, then custom tags in first-seen order.
List<String> tagFilters(Iterable<List<String>> projectTagLists, {Iterable<String> custom = const []}) {
  final out = <String>['All', ...defaultTags];
  for (final t in [...custom, for (final l in projectTagLists) ...l]) {
    if (!out.any((x) => x.toLowerCase() == t.toLowerCase())) out.add(t);
  }
  return out;
}

bool matchesTag(List<String> tags, String filter) => filter == 'All' || tags.any((t) => t.toLowerCase() == filter.toLowerCase());

/// Hashtags found in a post caption.
List<String> hashtags(String caption) => [for (final m in RegExp(r'#[\p{L}\p{N}_]+', unicode: true).allMatches(caption)) m.group(0)!];

// ---------------------------------------------------------------- #16 Share to Chameleon
enum ShareRoute { videoPost, photoPost, askImage, link, ignore }

/// Where an incoming ACTION_SEND goes: videos open a Video post; images ask "New Photo Post" vs
/// "Use as Quote Screenshot" when a project is open to receive the quote, otherwise a Photo post.
ShareRoute routeShared(Map<String, dynamic>? shared, {required bool hasOpenProject}) {
  if (shared != null && shared['type'] == 'link') return '${shared['text'] ?? ''}'.trim().isEmpty ? ShareRoute.ignore : ShareRoute.link;
  if (shared == null || shared['path'] is! String || (shared['path'] as String).isEmpty) return ShareRoute.ignore;
  final type = '${shared['type'] ?? ''}';
  if (type == 'video') return ShareRoute.videoPost;
  if (type == 'image') return hasOpenProject ? ShareRoute.askImage : ShareRoute.photoPost;
  return ShareRoute.ignore;
}

// ---------------------------------------------------------------- #18 Background export queue
enum ExportJobState { queued, running, done, failed, cancelled }

class ExportJob {
  ExportJob(this.id, this.label, this.run);
  final String id, label;
  final Future<String?> Function(void Function(double) progress) run;
  ExportJobState state = ExportJobState.queued;
  double progress = 0;
  String? saved, error;
}

/// Runs MP4 exports one at a time in the background; the editor keeps working meanwhile.
class ExportQueue extends ChangeNotifier {
  ExportQueue({this.onJobDone});
  final List<ExportJob> jobs = [];
  void Function(ExportJob job)? onJobDone;
  bool _pumping = false;
  int _seq = 0;

  int get active => jobs.where((j) => j.state == ExportJobState.queued || j.state == ExportJobState.running).length;
  bool get busy => active > 0;
  ExportJob? get current => jobs.where((j) => j.state == ExportJobState.running).firstOrNull;
  String get pillLabel {
    final c = current;
    if (c == null) return active > 0 ? '$active queued' : '';
    final more = active - 1;
    return 'Exporting ${(c.progress * 100).round()}%${more > 0 ? ' · +$more' : ''}';
  }

  ExportJob add(String label, Future<String?> Function(void Function(double) progress) run) {
    final job = ExportJob('job_${_seq++}', label, run);
    jobs.add(job);
    notifyListeners();
    _pump();
    return job;
  }

  void clearFinished() {
    jobs.removeWhere((j) => j.state != ExportJobState.queued && j.state != ExportJobState.running);
    notifyListeners();
  }

  Future<void> _pump() async {
    if (_pumping) return;
    _pumping = true;
    try {
      while (true) {
        final next = jobs.where((j) => j.state == ExportJobState.queued).firstOrNull;
        if (next == null) break;
        next.state = ExportJobState.running;
        notifyListeners();
        try {
          next.saved = await next.run((p) {
            next.progress = p.clamp(0.0, 1.0);
            notifyListeners();
          });
          next.progress = 1;
          next.state = ExportJobState.done;
        } on Object catch (e) {
          final msg = '$e';
          next.state = msg.contains('cancelled') ? ExportJobState.cancelled : ExportJobState.failed;
          next.error = msg;
        }
        notifyListeners();
        onJobDone?.call(next);
      }
    } finally {
      _pumping = false;
    }
  }
}
