import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../engine/engine.dart';
import '../media.dart';
import 'pro_widgets.dart';
import 'theme.dart';

/// Result of one export: the saved MediaStore location (shareable) and a short summary.
class ExportOutcome {
  const ExportOutcome(this.saved, this.summary);
  final String? saved;
  final String summary;
}

/// Screen 7: Export & Share. PNG (C++ renderer) or MP4 (hardware MediaCodec via VideoExporter.kt),
/// live progress with Cancel, then Share through the Android share sheet (FileProvider/MediaStore URI).
Future<void> showExportSheet(BuildContext context, {required EditorSession session, required Future<ExportOutcome> Function(bool mp4) run, required VoidCallback onChanged}) {
  return showProSheet(context, heightFactor: 0.82, builder: (_) => _ExportSheet(session: session, run: run, onChanged: onChanged));
}

class _ExportSheet extends StatefulWidget {
  const _ExportSheet({required this.session, required this.run, required this.onChanged});
  final EditorSession session;
  final Future<ExportOutcome> Function(bool mp4) run;
  final VoidCallback onChanged;
  @override
  State<_ExportSheet> createState() => _ExportSheetState();
}

class _ExportSheetState extends State<_ExportSheet> {
  late bool _mp4 = _isVideo;
  bool _busy = false;
  ExportOutcome? _done;
  String? _error;

  Map<String, dynamic> get doc => widget.session.document;
  bool get _isVideo => doc['kind'] == 'video';

  Widget _row(String k, String v) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 7),
        child: Row(children: [
          Expanded(child: Text(k, style: Pro.body.copyWith(color: Pro.text2))),
          Text(v, style: Pro.bodyStrong.copyWith(fontFeatures: Pro.tabular)),
        ]),
      );

  Future<void> _go() async {
    setState(() {
      _busy = true;
      _error = null;
      _done = null;
    });
    try {
      final r = await widget.run(_mp4);
      HapticFeedback.mediumImpact();
      if (mounted) setState(() => _done = r);
    } on PlatformException catch (e) {
      if (mounted) setState(() => _error = e.code == 'cancelled' ? 'Export cancelled' : 'Export failed: ${e.message}');
    } on Object catch (e) {
      if (mounted) setState(() => _error = 'Export failed: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final layout = widget.session.layout();
    final fw = (layout['frame']['width'] as num).toDouble(), fh = (layout['frame']['height'] as num).toDouble();
    final v = doc['video'] as Map<String, dynamic>?;
    final quality = '${v?['exportQuality'] ?? '1080'}';
    final q = quality == '720' ? 720.0 : 1080.0;
    final scale = _mp4 ? q / (fw < fh ? fw : fh) : 1.0;
    int even(double x) => (x.round() ~/ 2) * 2;
    final outW = _mp4 ? even(fw * scale) : fw.round(), outH = _mp4 ? even(fh * scale) : fh.round();
    final start = ((v?['trimStart'] as num?) ?? 0).toDouble();
    var end = ((v?['trimEnd'] as num?) ?? 0).toDouble();
    if (end <= start) end = ((v?['sourceDuration'] as num?) ?? 0).toDouble();
    final dur = (end - start).clamp(0.0, 180.0);
    final aspect = doc['kind'] == 'caption-card' ? 'Card' : '${doc['canvas']['aspectRatio'] ?? '9/16'}'.replaceAll('/', ':');
    return PopScope(
      canPop: !_busy,
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        ProSheetHeader(title: 'Export', onClose: _busy ? () {} : null),
        Flexible(
          child: ListView(shrinkWrap: true, padding: const EdgeInsets.only(bottom: 8), children: [
            ProSection(
              first: true,
              label: 'Format',
              child: SegmentedButton<bool>(
                showSelectedIcon: false,
                segments: [
                  const ButtonSegment(value: false, icon: Icon(Icons.image_outlined, size: 18), label: Text('PNG Image')),
                  ButtonSegment(value: true, enabled: _isVideo, icon: const Icon(Icons.movie_outlined, size: 18), label: const Text('MP4 Video')),
                ],
                selected: {_mp4},
                onSelectionChanged: _busy ? null : (s) => setState(() => _mp4 = s.first),
              ),
            ),
            if (_mp4)
              ProSection(
                label: 'Resolution',
                child: SegmentedButton<String>(
                  key: const ValueKey('export-quality'),
                  showSelectedIcon: false,
                  segments: const [ButtonSegment(value: '1080', label: Text('1080p')), ButtonSegment(value: '720', label: Text('720p'))],
                  selected: {quality},
                  onSelectionChanged: _busy
                      ? null
                      : (s) {
                          widget.session.set('/video/exportQuality', s.first);
                          widget.onChanged();
                          setState(() {});
                        },
                ),
              ),
            ProSection(label: 'Summary', child: Column(children: [
              _row('Aspect ratio', aspect),
              _row('Dimensions', '$outW × $outH'),
              if (_mp4) _row('Duration', clock(dur)),
              _row(_mp4 ? 'Encoder' : 'Renderer', _mp4 ? 'Hardware H.264' : (_isVideo ? 'C++ core · transparent overlay' : 'C++ core · PNG')),
            ])),
            if (_busy)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                child: _mp4
                    ? ValueListenableBuilder<double>(
                        valueListenable: MediaService.exportProgress,
                        builder: (_, p, child) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                          LinearProgressIndicator(key: const ValueKey('export-progress'), value: p, minHeight: 4, borderRadius: BorderRadius.circular(2)),
                          const SizedBox(height: 8),
                          Text('${(p * 100).round()}% · encoding on this phone', style: Pro.mono),
                        ]),
                      )
                    : const LinearProgressIndicator(minHeight: 4),
              ),
            if (_error != null) Padding(padding: const EdgeInsets.fromLTRB(20, 4, 20, 4), child: Text(_error!, style: Pro.caption.copyWith(color: Pro.red))),
            if (_done != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 4),
                child: Row(children: [
                  const Icon(Icons.check_circle_outline, size: 18, color: Pro.ok),
                  const SizedBox(width: 8),
                  Expanded(child: Text(_done!.summary, style: Pro.caption)),
                ]),
              ),
          ]),
        ),
        Container(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
          decoration: const BoxDecoration(border: Border(top: Pro.hairline)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (_busy && _mp4)
              OutlinedButton(key: const ValueKey('export-cancel'), onPressed: MediaService.cancelExport, child: const Text('Cancel'))
            else
              FilledButton.icon(
                key: const ValueKey('export-save'),
                onPressed: _busy ? null : _go,
                icon: _busy ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white)) : const Icon(Icons.download_rounded, size: 18),
                label: const Text('Export & Save'),
              ),
            const SizedBox(height: 10),
            OutlinedButton.icon(
              key: const ValueKey('export-share'),
              onPressed: _done?.saved == null || _busy
                  ? null
                  : () {
                      HapticFeedback.selectionClick();
                      MediaService.share(_done!.saved!).catchError((Object e) {
                        if (mounted) setState(() => _error = 'Could not share: $e');
                      });
                    },
              icon: const Icon(Icons.ios_share_rounded, size: 18),
              label: const Text('Share'),
            ),
          ]),
        ),
      ]),
    );
  }
}
