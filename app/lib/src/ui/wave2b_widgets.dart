import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../engine/engine.dart';
import '../media.dart';
import '../phase3.dart';
import '../wave2b.dart';
import 'pro_widgets.dart';
import 'theme.dart';

/// Wave 2 Phase B UI: live ticker / lower-third / word-highlight preview overlays (matching Wave2Graphics.kt),
/// the News graphics sheet, custom font import and subtitle find & replace.

Color hexToColor(String hex, [Color fb = Colors.white]) {
  final h = hex.replaceFirst('#', '');
  final v = int.tryParse(h, radix: 16);
  return h.length == 6 && v != null ? Color(0xFF000000 | v) : fb;
}

Map<String, dynamic> _video(EditorSession s) => (s.document['video'] as Map?)?.cast<String, dynamic>() ?? <String, dynamic>{};

// ---------------------------------------------------------------- live preview overlays
/// Subtitle text with the active word recolored ("color") or recolored and scaled up ("pop").
InlineSpan highlightedSubtitleSpan(SubtitleCue cue, int ms, WordHighlight mode, Color highlight, TextStyle base) {
  if (mode == WordHighlight.off) return TextSpan(text: cue.text, style: base);
  final words = wordsOf(cue);
  final active = activeWordIndex(words, ms);
  final spans = <InlineSpan>[];
  var from = 0;
  for (var i = 0; i < words.length; i++) {
    final k = cue.text.indexOf(words[i].text, from);
    if (k < 0) break;
    if (k > from) spans.add(TextSpan(text: cue.text.substring(from, k)));
    final on = i == active;
    if (on && mode == WordHighlight.pop) {
      spans.add(WidgetSpan(
        alignment: PlaceholderAlignment.baseline,
        baseline: TextBaseline.alphabetic,
        child: Transform.scale(scale: popScale, child: Text(words[i].text, key: const ValueKey('active-word'), style: base.copyWith(color: highlight))),
      ));
    } else {
      spans.add(TextSpan(text: words[i].text, style: on ? TextStyle(color: highlight) : null));
    }
    from = k + words[i].text.length;
  }
  if (from < cue.text.length) spans.add(TextSpan(text: cue.text.substring(from)));
  return TextSpan(style: base, children: spans);
}

class TickerOverlay extends StatelessWidget {
  const TickerOverlay({super.key, required this.video, required this.seconds});
  final Map<String, dynamic> video;
  final double seconds;
  @override
  Widget build(BuildContext context) {
    final t = TickerSettings.fromJson(video['ticker']);
    if (!t.visible) return const SizedBox.shrink();
    return LayoutBuilder(builder: (context, c) {
      final bh = c.maxHeight * tickerBarFraction;
      final fs = bh * 0.5;
      final style = TextStyle(fontSize: fs, height: 1, fontWeight: FontWeight.w700, color: hexToColor(t.textColor));
      final tp = TextPainter(text: TextSpan(text: t.text, style: style), textDirection: TextDirection.ltr, maxLines: 1)..layout();
      final loop = tp.width + bh * tickerGapBars;
      final off = tickerOffset(seconds, tickerSpeedPx(t.speed, c.maxWidth), loop);
      final bg = hexToColor(t.bgColor, const Color(0xFFD92D20));
      return IgnorePointer(
        child: Align(
          alignment: Alignment.bottomCenter,
          child: SizedBox(
            key: const ValueKey('live-ticker'),
            height: bh,
            width: c.maxWidth,
            child: ClipRect(
              child: ColoredBox(
                color: bg,
                child: Stack(clipBehavior: Clip.hardEdge, children: [
                  if (t.items.isNotEmpty)
                    for (var x = -off; x < c.maxWidth; x += loop)
                      Positioned(left: x, top: 0, bottom: 0, child: Center(child: Text(t.text, maxLines: 1, softWrap: false, style: style))),
                  if (t.label.trim().isNotEmpty)
                    Positioned(
                      left: 0,
                      top: 0,
                      bottom: 0,
                      child: Container(
                        color: bg,
                        padding: EdgeInsets.only(right: bh * 0.25),
                        child: Container(
                          color: hexToColor(t.textColor),
                          padding: EdgeInsets.symmetric(horizontal: bh * 0.45),
                          alignment: Alignment.center,
                          child: Text(t.label, style: style.copyWith(color: bg, fontSize: fs * 0.92, letterSpacing: fs * 0.06)),
                        ),
                      ),
                    ),
                ]),
              ),
            ),
          ),
        ),
      );
    });
  }
}

class LowerThirdsOverlay extends StatelessWidget {
  const LowerThirdsOverlay({super.key, required this.video, required this.timelineMs});
  final Map<String, dynamic> video;
  final int timelineMs;
  @override
  Widget build(BuildContext context) {
    final vis = [for (final l in lowerThirdsOf(video)) (l, lowerThirdProgress(l, timelineMs))].where((x) => x.$2 > 0).toList();
    if (vis.isEmpty) return const SizedBox.shrink();
    final tickerOn = TickerSettings.fromJson(video['ticker']).visible;
    return IgnorePointer(
      child: LayoutBuilder(builder: (context, c) {
        final w = c.maxWidth, h = c.maxHeight;
        final shift = tickerOn ? h * tickerBarFraction : 0.0;
        return Stack(children: [
          for (final (lt, p) in vis)
            Positioned(
              key: ValueKey('live-lower-third-${lt.id}'),
              bottom: h * 0.20 + shift,
              left: lt.right ? null : w * 0.05 - (1 - p) * w * 0.12,
              right: lt.right ? w * 0.05 - (1 - p) * w * 0.12 : null,
              child: Opacity(
                opacity: p.clamp(0.0, 1.0),
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: w * 0.78 + w * 0.08),
                  child: Container(
                    decoration: BoxDecoration(color: const Color(0xD10C0E14), borderRadius: BorderRadius.circular(w * 0.01)),
                    child: IntrinsicHeight(
                      child: Row(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, textDirection: lt.right ? TextDirection.rtl : TextDirection.ltr, children: [
                        Container(width: w * 0.012, color: hexToColor(lt.accentColor, const Color(0xFFD92D20))),
                        Flexible(
                          child: Padding(
                            padding: EdgeInsets.symmetric(horizontal: w * 0.035, vertical: w * 0.019),
                            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                              Text(lt.name, maxLines: 1, overflow: TextOverflow.clip, softWrap: false, style: TextStyle(color: Colors.white, fontSize: w * 0.046, fontWeight: FontWeight.w700, height: 1.15)),
                              if (lt.role.trim().isNotEmpty)
                                Text(lt.role, maxLines: 1, overflow: TextOverflow.clip, softWrap: false, style: TextStyle(color: const Color(0xCDFFFFFF), fontSize: w * 0.032, height: 1.15)),
                            ]),
                          ),
                        ),
                      ]),
                    ),
                  ),
                ),
              ),
            ),
        ]);
      }),
    );
  }
}

// ---------------------------------------------------------------- News graphics sheet (ticker + lower thirds)
Future<void> showNewsGraphicsSheet(BuildContext context, EditorSession s, VoidCallback changed, int Function() timelineMs) =>
    showProSheet(context, heightFactor: 0.78, builder: (_) => NewsGraphicsSheet(session: s, onChanged: changed, timelineMs: timelineMs));

class NewsGraphicsSheet extends StatefulWidget {
  const NewsGraphicsSheet({super.key, required this.session, required this.onChanged, required this.timelineMs});
  final EditorSession session;
  final VoidCallback onChanged;
  final int Function() timelineMs;
  @override
  State<NewsGraphicsSheet> createState() => _NewsGraphicsSheetState();
}

class _NewsGraphicsSheetState extends State<NewsGraphicsSheet> {
  EditorSession get s => widget.session;
  int _nonce = 0;

  TickerSettings get _ticker => TickerSettings.fromJson(_video(s)['ticker']);
  void _setTicker(TickerSettings t) {
    if (s.set('/video/ticker', t.toJson())) widget.onChanged();
    setState(() {});
  }

  List<LowerThird> get _lts => lowerThirdsOf(_video(s));
  void _saveLts(List<LowerThird> l, {bool rebuild = false}) {
    if (rebuild) _nonce++;
    if (s.set('/video/lowerThirds', [for (final x in l) x.toJson()])) widget.onChanged();
    setState(() {});
  }

  String _t(int ms) {
    final sec = ms / 1000;
    final m = sec ~/ 60;
    return '$m:${(sec - m * 60).toStringAsFixed(1).padLeft(4, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final t = _ticker;
    final lts = _lts;
    return Column(mainAxisSize: MainAxisSize.min, children: [
      const ProSheetHeader(title: 'News graphics'),
      Flexible(
        child: ListView(shrinkWrap: true, padding: const EdgeInsets.only(bottom: 24), children: [
          ProSection(
            first: true,
            label: 'News ticker',
            trailing: Switch(key: const ValueKey('ticker-enabled'), value: t.enabled, onChanged: (b) => _setTicker(t.copyWith(enabled: b))),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              TextFormField(
                key: ValueKey('ticker-label-$_nonce'),
                initialValue: t.label,
                maxLength: 24,
                textCapitalization: TextCapitalization.characters,
                decoration: const InputDecoration(labelText: 'Badge (e.g. BREAKING, LIVE)', counterText: '', isDense: true),
                onChanged: (v) => _setTicker(_ticker.copyWith(label: v)),
              ),
              const SizedBox(height: 8),
              TextFormField(
                key: ValueKey('ticker-items-$_nonce'),
                initialValue: tickerItemsText(t.items),
                minLines: 1,
                maxLines: 4,
                decoration: const InputDecoration(labelText: 'Headlines (separate with •)', isDense: true),
                onChanged: (v) => _setTicker(_ticker.copyWith(items: parseTickerItems(v))),
              ),
              const SizedBox(height: 10),
              Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
                const Text('Speed', style: Pro.caption),
                for (final (id, label) in tickerSpeeds) ProPill(key: ValueKey('ticker-speed-$id'), label: label, on: t.speed == id, onTap: () => _setTicker(t.copyWith(speed: id))),
              ]),
              const SizedBox(height: 10),
              Wrap(spacing: 10, children: [
                for (final c in tickerColors) _Swatch(color: c, on: t.bgColor == c, onTap: () => _setTicker(t.copyWith(bgColor: c, textColor: c == '#f59e0b' ? '#141820' : '#ffffff'))),
              ]),
            ]),
          ),
          ProSection(
            label: 'Lower-thirds',
            trailing: Text('${lts.length}', style: Pro.mono),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
                  key: const ValueKey('add-lower-third'),
                  onPressed: () => _saveLts(addLowerThird(lts, widget.timelineMs()), rebuild: true),
                  icon: const Icon(Icons.add_rounded, size: 18),
                  label: const Text('Add speaker card'),
                ),
              ),
              for (final lt in lts)
                Container(
                  key: ValueKey('lt-$_nonce-${lt.id}'),
                  margin: const EdgeInsets.only(top: 10),
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(border: Border.all(color: Pro.line), borderRadius: BorderRadius.circular(12)),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    Row(children: [
                      Expanded(
                        child: TextFormField(
                          initialValue: lt.name,
                          maxLength: 60,
                          decoration: const InputDecoration(labelText: 'Name', counterText: '', isDense: true),
                          onChanged: (v) => _saveLts(updateLowerThird(_lts, (_lts.firstWhere((x) => x.id == lt.id)).copyWith(name: v))),
                        ),
                      ),
                      IconButton(tooltip: 'Delete card', onPressed: () => _saveLts(removeLowerThird(_lts, lt.id), rebuild: true), icon: const Icon(Icons.delete_outline_rounded, size: 18)),
                    ]),
                    TextFormField(
                      initialValue: lt.role,
                      maxLength: 80,
                      decoration: const InputDecoration(labelText: 'Role / affiliation', counterText: '', isDense: true),
                      onChanged: (v) => _saveLts(updateLowerThird(_lts, (_lts.firstWhere((x) => x.id == lt.id)).copyWith(role: v))),
                    ),
                    const SizedBox(height: 8),
                    Wrap(spacing: 8, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
                      Text('Start ${_t(lt.startMs)}', style: Pro.mono.copyWith(fontSize: 11)),
                      TextButton(onPressed: () => _saveLts(updateLowerThird(_lts, lt.copyWith(startMs: widget.timelineMs(), endMs: lt.endMs <= widget.timelineMs() + 500 ? widget.timelineMs() + lowerThirdDefaultMs : lt.endMs)), rebuild: true), child: const Text('Set to playhead')),
                      Text('End ${_t(lt.endMs)}', style: Pro.mono.copyWith(fontSize: 11)),
                      TextButton(onPressed: () => _saveLts(updateLowerThird(_lts, lt.copyWith(endMs: widget.timelineMs())), rebuild: true), child: const Text('Set to playhead')),
                    ]),
                    Wrap(spacing: 10, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
                      for (final c in lowerThirdColors) _Swatch(color: c, on: lt.accentColor == c, onTap: () => _saveLts(updateLowerThird(_lts, lt.copyWith(accentColor: c)))),
                      ProPill(label: 'Left', on: !lt.right, onTap: () => _saveLts(updateLowerThird(_lts, lt.copyWith(position: 'left')))),
                      ProPill(label: 'Right', on: lt.right, onTap: () => _saveLts(updateLowerThird(_lts, lt.copyWith(position: 'right')))),
                    ]),
                  ]),
                ),
              const SizedBox(height: 6),
              const Text('Cards slide in over 0.35 s at Start and out at End, in the preview and the exported MP4.', style: Pro.caption),
            ]),
          ),
        ]),
      ),
    ]);
  }
}

class _Swatch extends StatelessWidget {
  const _Swatch({required this.color, required this.on, required this.onTap});
  final String color;
  final bool on;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => GestureDetector(
        onTap: onTap,
        child: Container(
          width: 30,
          height: 30,
          decoration: BoxDecoration(color: hexToColor(color), shape: BoxShape.circle, border: Border.all(color: on ? Pro.accent : Pro.line, width: on ? 3 : 1)),
        ),
      );
}

/// Word-highlight mode pills + color swatches for the subtitles sheet.
class WordHighlightControls extends StatelessWidget {
  const WordHighlightControls({super.key, required this.session, required this.onChanged});
  final EditorSession session;
  final VoidCallback onChanged;
  @override
  Widget build(BuildContext context) {
    final v = _video(session);
    final mode = WordHighlight.fromId(v['wordHighlight']);
    final color = v['wordHighlightColor'] is String ? v['wordHighlightColor'] as String : defaultHighlightColor;
    void put(String path, Object value) {
      if (session.set(path, value)) onChanged();
    }

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
        const Text('Word highlight', style: Pro.caption),
        for (final m in WordHighlight.values) ProPill(key: ValueKey('word-hl-${m.id}'), label: m.label, on: mode == m, onTap: () => put('/video/wordHighlight', m.id)),
      ]),
      if (mode != WordHighlight.off) ...[
        const SizedBox(height: 8),
        Wrap(spacing: 10, children: [for (final c in highlightColors) _Swatch(color: c, on: color == c, onTap: () => put('/video/wordHighlightColor', c))]),
      ],
    ]);
  }
}

// ---------------------------------------------------------------- Find & replace
Future<ReplaceResult?> showFindReplaceDialog(BuildContext context, List<SubtitleCue> cues) => showDialog<ReplaceResult>(context: context, builder: (_) => _FindReplaceDialog(cues: cues));

class _FindReplaceDialog extends StatefulWidget {
  const _FindReplaceDialog({required this.cues});
  final List<SubtitleCue> cues;
  @override
  State<_FindReplaceDialog> createState() => _FindReplaceDialogState();
}

class _FindReplaceDialogState extends State<_FindReplaceDialog> {
  final _find = TextEditingController();
  final _repl = TextEditingController();
  bool _ci = true;
  @override
  void dispose() {
    _find.dispose();
    _repl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final preview = findReplaceCues(widget.cues, _find.text, _repl.text, caseInsensitive: _ci);
    return AlertDialog(
      key: const ValueKey('find-replace'),
      backgroundColor: Pro.surface,
      title: const Text('Find & replace'),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        TextField(key: const ValueKey('fr-find'), controller: _find, autofocus: true, decoration: const InputDecoration(labelText: 'Find'), onChanged: (_) => setState(() {})),
        TextField(key: const ValueKey('fr-replace'), controller: _repl, decoration: const InputDecoration(labelText: 'Replace with'), onChanged: (_) => setState(() {})),
        CheckboxListTile(key: const ValueKey('fr-case'), contentPadding: EdgeInsets.zero, value: _ci, onChanged: (b) => setState(() => _ci = b ?? true), title: const Text('Ignore case')),
        Align(alignment: Alignment.centerLeft, child: Text(_find.text.isEmpty ? '' : '${preview.matches} matches in ${preview.cuesChanged} cues', style: Pro.caption)),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(key: const ValueKey('fr-apply'), onPressed: _find.text.isEmpty ? null : () => Navigator.pop(context, preview), child: const Text('Replace all')),
      ],
    );
  }
}

// ---------------------------------------------------------------- Custom fonts
/// Text → Font → Import: pick a .ttf/.otf, copy it into app storage, register it with the C++ engine.
Future<CustomFont?> importCustomFont(BuildContext context, ChameleonEngine engine) async {
  try {
    final r = await MediaService.pickFont();
    if (r == null) return null;
    final path = r['path'] as String;
    final bytes = await File(path).readAsBytes();
    final f = CustomFontRegistry(engine).add('${r['name'] ?? 'Custom font'}', path, bytes);
    if (f == null) {
      await MediaService.deleteFont(path);
      if (context.mounted) proToast(context, 'That file is not a usable TrueType / OpenType font.');
      return null;
    }
    if (context.mounted) proToast(context, 'Added ${f.name}');
    return f;
  } on PlatformException catch (e) {
    if (context.mounted) proToast(context, e.message ?? 'Could not import that font.');
    return null;
  }
}

Future<void> deleteCustomFont(BuildContext context, ChameleonEngine engine, CustomFont f) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: Pro.surface,
      title: Text('Delete ${f.name}?'),
      content: const Text('Designs using it fall back to System Sans.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Delete')),
      ],
    ),
  );
  if (ok != true) return;
  CustomFontRegistry(engine).remove(f.token);
  try {
    await MediaService.deleteFont(f.path);
  } on Object catch (_) {}
}

/// App start: registers saved custom fonts with the engine (files read from app storage).
Future<int> loadCustomFonts(ChameleonEngine engine) => CustomFontRegistry(engine, readBytes: (p) async {
      final f = File(p);
      return await f.exists() ? await f.readAsBytes() : null;
    }).registerAll();
