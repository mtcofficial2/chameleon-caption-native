import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_state.dart';
import '../engine/engine.dart';
import '../media.dart';
import 'fonts.dart';
import 'social_icons.dart';
import 'theme.dart';

/// Port of Inspector.svelte: Text, Typography, Templates, Colour, Layout, Video Frame & Socials, Photo.
Future<void> showInspector(BuildContext context, {required AppState state, required EditorSession session, required VoidCallback onChanged, required VoidCallback onPickMedia}) {
  return showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    backgroundColor: studioPanel,
    showDragHandle: true,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
    builder: (context) => FractionallySizedBox(
      heightFactor: 0.9,
      child: Inspector(state: state, session: session, onChanged: onChanged, onPickMedia: onPickMedia),
    ),
  );
}

class Inspector extends StatefulWidget {
  const Inspector({super.key, required this.state, required this.session, required this.onChanged, required this.onPickMedia});
  final AppState state;
  final EditorSession session;
  final VoidCallback onChanged;
  final VoidCallback onPickMedia;
  @override
  State<Inspector> createState() => _InspectorState();
}

class _InspectorState extends State<Inspector> {
  EditorSession get s => widget.session;
  Map<String, dynamic> get doc => s.document;
  final _templateName = TextEditingController();

  void _done() {
    widget.onChanged();
    setState(() {});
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
    if (i >= 0) put('/blocks/$i/text', v);
  }

  Map<String, dynamic> get overlay => doc['overlay'] as Map<String, dynamic>;
  Map<String, dynamic>? get video => doc['video'] as Map<String, dynamic>?;
  String get kind => doc['kind'] as String;

  Widget section(String title, List<Widget> children, {bool open = false}) => Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: Container(
          margin: const EdgeInsets.only(bottom: 10),
          decoration: BoxDecoration(color: studioField, borderRadius: BorderRadius.circular(16), border: Border.all(color: studioLine)),
          child: ExpansionTile(
            key: PageStorageKey(title),
            initiallyExpanded: open,
            title: Text(title, style: const TextStyle(fontWeight: FontWeight.w700, color: studioText)),
            childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
            expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
            children: children,
          ),
        ),
      );

  Widget field(String label, Widget child) => Padding(
        padding: const EdgeInsets.only(top: 10),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(label, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: studioLabel)),
          const SizedBox(height: 6),
          child,
        ]),
      );

  Widget input(String label, String value, ValueChanged<String> onChanged, {int maxLines = 1, int? maxLength}) => field(
        label,
        TextFormField(
          key: ValueKey('$label-${s.revision ~/ 100000}'),
          initialValue: value,
          maxLines: maxLines,
          minLines: 1,
          maxLength: maxLength,
          decoration: const InputDecoration(counterText: ''),
          onChanged: onChanged,
        ),
      );

  Widget check(String label, bool value, ValueChanged<bool> onChanged) => CheckboxListTile(
        dense: true,
        contentPadding: EdgeInsets.zero,
        controlAffinity: ListTileControlAffinity.leading,
        title: Text(label, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
        value: value,
        onChanged: (v) => onChanged(v ?? false),
      );

  Widget slider(String label, double value, double min, double max, String unit, ValueChanged<double> onChanged) => Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Expanded(child: Text(label, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: studioLabel))),
            Text('${value.round()}$unit', style: const TextStyle(color: studioMuted, fontSize: 12)),
          ]),
          Slider(
            min: min,
            max: max,
            value: value.clamp(min, max),
            onChangeStart: (_) => s.beginGroup(),
            onChangeEnd: (_) => s.endGroup(),
            onChanged: (v) => onChanged(v.roundToDouble()),
          ),
        ]),
      );

  Widget select<T>(String label, T value, List<(T, String)> options, ValueChanged<T> onChanged) => field(
        label,
        DropdownButtonFormField<T>(
          initialValue: options.any((o) => o.$1 == value) ? value : options.first.$1,
          dropdownColor: studioWell,
          items: [for (final o in options) DropdownMenuItem(value: o.$1, child: Text(o.$2))],
          onChanged: (v) {
            if (v != null) onChanged(v);
          },
        ),
      );

  Widget swatches(String current, ValueChanged<String> onPick, {List<String> extra = const []}) => Wrap(spacing: 10, runSpacing: 8, children: [
        for (final c in [...palettes.map((p) => p.$2), ...extra])
          GestureDetector(
            onTap: () => onPick(c),
            child: Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                color: hexColor(c),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: current.toLowerCase() == c ? Colors.white : studioLine, width: current.toLowerCase() == c ? 3 : 1),
              ),
            ),
          ),
      ]);

  static Color hexColor(String hex) => Color(int.tryParse('ff${hex.replaceAll('#', '').padRight(6, '0').substring(0, 6)}', radix: 16) ?? 0xff0750ad);

  double scaleOf(String key) => ((overlay[key] as num?) ?? 1).toDouble();

  void setBrandColor(String c) {
    s.beginGroup();
    for (final role in ['masthead', 'footer']) {
      final i = idx(role);
      if (i >= 0) s.set('/blocks/$i/fill', c);
    }
    s.endGroup();
    _done();
  }

  @override
  Widget build(BuildContext context) {
    final head = block('headline');
    final mast = block('masthead');
    final isCard = kind == 'caption-card';
    final isVideo = kind == 'video';
    final bg = doc['canvas']['background'] as Map<String, dynamic>;
    final pubRange = isCard ? (36.0, 96.0) : (44.0, 132.0);
    final headRange = isCard ? (26.0, 80.0) : (32.0, 108.0);
    final templates = widget.state.engine.listTemplates(kind: DesignKind.fromId(kind));
    final v = video;
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(18, 0, 12, 8),
        child: Row(children: [
          const Expanded(child: Text('Settings', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800))),
          FilledButton(key: const ValueKey('settings-done'), onPressed: () => Navigator.pop(context), child: const Text('Done')),
        ]),
      ),
      Expanded(
        child: ListView(padding: const EdgeInsets.fromLTRB(14, 0, 14, 28), children: [
          Row(children: [
            const Expanded(child: Text('Saved on this device', style: TextStyle(color: studioMuted, fontSize: 12))),
            OutlinedButton(onPressed: s.canUndo ? () { s.undo(); _done(); } : null, child: const Text('Undo')),
            const SizedBox(width: 8),
            OutlinedButton(onPressed: s.canRedo ? () { s.redo(); _done(); } : null, child: const Text('Redo')),
          ]),
          const SizedBox(height: 10),
          section('Text', open: true, [
            check('Show footer', doc['showFooter'] != false, (b) => put('/showFooter', b)),
            input('Name', doc['name'] as String, (t) => put('/name', t), maxLength: 80),
            input('Publication  H1', text('masthead'), (t) => setText('masthead', t), maxLength: 80),
            input('Headline  H2', text('headline'), (t) => setText('headline', t), maxLines: 4, maxLength: 2000),
            if (doc['showFooter'] != false) input('Footer', text('footer'), (t) => setText('footer', t), maxLength: 140),
            if (!isCard && block('tagline') != null) input('Bottom line', text('tagline'), (t) => setText('tagline', t), maxLength: 180),
          ]),
          section('Typography', [
            Row(children: [
              for (final f in quickFonts)
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.only(right: 6, top: 4),
                    child: _Pill(label: f.label, on: head?['font']['family'] == f.token, onTap: () => put('/blocks/${idx('headline')}/font/family', f.token)),
                  ),
                ),
            ]),
            if (head != null) ...[
              field('Headline alignment', SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'left', icon: Icon(Icons.format_align_left)),
                  ButtonSegment(value: 'center', icon: Icon(Icons.format_align_center)),
                  ButtonSegment(value: 'right', icon: Icon(Icons.format_align_right)),
                ],
                selected: {head['align'] as String? ?? 'left'},
                onSelectionChanged: (v) => put('/blocks/${idx('headline')}/align', v.first),
              )),
              field('Headline weight', Wrap(spacing: 6, runSpacing: 6, children: [
                for (final wgt in const [400, 500, 600, 700, 800])
                  ChoiceChip(label: Text('$wgt'), selected: head['font']['weight'] == wgt, onSelected: (_) => put('/blocks/${idx('headline')}/font/weight', wgt)),
              ])),
              slider('Headline line height', (((head['font']['leading'] as num?) ?? 1.16).toDouble() * 100), 90, 160, '%', (p) => put('/blocks/${idx('headline')}/font/leading', p / 100)),
            ],
            slider('Caption size', scaleOf('captionScale') * 100, 45, 125, '%', (p) => put('/overlay/captionScale', p / 100)),
            slider('Publisher size', scaleOf('publisherScale') * 100, 50, 130, '%', (p) => put('/overlay/publisherScale', p / 100)),
            slider('Headline size', scaleOf('headlineScale') * 100, 50, 130, '%', (p) => put('/overlay/headlineScale', p / 100)),
            slider('Footer size', scaleOf('footerScale') * 100, 50, 130, '%', (p) => put('/overlay/footerScale', p / 100)),
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton(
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
            if (mast != null && mast['font']['size'] is num)
              slider('Publication size', (mast['font']['size'] as num).toDouble(), pubRange.$1, pubRange.$2, ' px', (p) => put('/blocks/${idx('masthead')}/font/size', p)),
            if (head != null && head['font']['size'] is num)
              slider('Headline size', (head['font']['size'] as num).toDouble(), headRange.$1, headRange.$2, ' px', (p) => put('/blocks/${idx('headline')}/font/size', p)),
            for (final (role, label) in [('masthead', 'Publication font'), ('headline', 'Headline font'), if (doc['showFooter'] != false) ('footer', 'Footer font')])
              if (block(role) != null)
                select<String>(label, block(role)!['font']['family'] as String, [for (final f in allFonts) (f.token, f.label)], (t) => put('/blocks/${idx(role)}/font/family', t)),
          ]),
          section('Templates', [
            if (templates.isEmpty) const Padding(padding: EdgeInsets.only(top: 6), child: Text('No saved templates of this kind yet.', style: TextStyle(color: studioMuted))),
            for (final t in templates)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Container(width: 26, height: 26, decoration: BoxDecoration(color: hexColor(_mastFillOf(t)), borderRadius: BorderRadius.circular(7))),
                title: Text('${t['name']}'),
                onTap: () {
                  s.applyTemplate(jsonEncode(t));
                  _done();
                },
              ),
            input('Template name', '', (t) => _templateName.text = t, maxLength: 40),
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton(
                onPressed: () {
                  final name = _templateName.text.trim().isEmpty ? '${doc['name']} look' : _templateName.text.trim();
                  widget.state.engine.saveTemplate(s.makeTemplate(name));
                  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Saved template “$name”')));
                  setState(() {});
                },
                child: const Text('Save template'),
              ),
            ),
          ]),
          section('Colour', [
            field('Bar colour', swatches((mast?['fill'] ?? '#0750ad') as String, setBrandColor)),
            input('Hex colour', (mast?['fill'] ?? '#0750ad') as String, (t) {
              if (RegExp(r'^#[0-9a-fA-F]{6}$').hasMatch(t)) setBrandColor(t.toLowerCase());
            }, maxLength: 7),
          ]),
          section('Layout', [
            if (isCard) ...[
              slider('Width', ((doc['canvas']['width'] as num?) ?? 1000).toDouble(), 640, 1080, ' px', (w) => put('/canvas/width', w.round())),
              Wrap(spacing: 8, children: [
                for (final (label, w) in cardWidths) _Pill(label: label, on: doc['canvas']['width'] == w, onTap: () => put('/canvas/width', w)),
              ]),
            ] else ...[
              select<String>('Canvas size', (doc['canvas']['aspectRatio'] ?? '9/16') as String, [for (final a in (isVideo ? videoAspects : photoAspects)) (a.$1, a.$2)], (a) {
                s.beginGroup();
                s.set('/canvas/aspectRatio', a);
                s.set('/canvas/height', heightForAspect(a));
                s.endGroup();
                _done();
              }),
              slider('Caption width', ((overlay['widthPercent'] as num?) ?? 92).toDouble(), 40, 100, '%', (p) => put('/overlay/widthPercent', p.round())),
              slider('Caption position', ((overlay['topPercent'] as num?) ?? 60).toDouble(), isVideo ? 8 : 2, isVideo ? 78 : 45, '%', (p) => put('/overlay/topPercent', p.round())),
            ],
            slider('Corners', ((overlay['radius'] as num?) ?? 0).toDouble(), 0, 36, ' px', (p) => put('/overlay/radius', p.round())),
          ]),
          if (isVideo && v != null)
            section('Video Frame & Socials', open: true, [
              select<String>('Export quality', '${v['exportQuality'] ?? '1080'}', const [('1080', '1080p'), ('720', '720p')], (q) => put('/video/exportQuality', q)),
              const Text('1080p is the default and the maximum. 720p is optional. A smaller source stays at its own size.', style: TextStyle(color: studioMuted, fontSize: 12)),
              select<String>('Frame', '${v['frame'] ?? 'newsroom'}', const [('newsroom', 'Newsroom'), ('minimal', 'Minimal')], (f) => put('/video/frame', f)),
              check('Brand mark', v['showBrand'] == true, (b) => put('/video/showBrand', b)),
              input('Brand name', '${v['brandName'] ?? ''}', (t) => put('/video/brandName', t), maxLength: 40),
              field('Logo', Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
                if (_logoPath() != null)
                  ClipRRect(borderRadius: BorderRadius.circular(8), child: Image.file(File(_logoPath()!), width: 40, height: 40, fit: BoxFit.cover)),
                FilledButton.tonalIcon(
                  key: const ValueKey('choose-logo'),
                  onPressed: _pickLogo,
                  icon: const Icon(Icons.image_outlined),
                  label: Text(v['logoAssetId'] == null ? 'Choose logo' : 'Replace logo'),
                ),
                if (v['logoAssetId'] != null)
                  OutlinedButton(onPressed: () { HapticFeedback.selectionClick(); put('/video/logoAssetId', null); }, child: const Text('Remove logo')),
              ])),
              const Text('Without a logo the brand mark shows its first letter.', style: TextStyle(color: studioMuted, fontSize: 12)),
              check('Date badge', v['showDate'] == true, (b) => put('/video/showDate', b)),
              check('Automatic date (today)', v['autoDate'] != false, (b) => put('/video/autoDate', b)),
              if (v['autoDate'] == false) input('Date (YYYY-MM-DD)', '${v['date'] ?? ''}', (t) {
                if (RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(t)) put('/video/date', t);
              }, maxLength: 10),
              field('Date strip', swatches('${v['dateStrip'] ?? ''}', (c) => put('/video/dateStrip', c), extra: const ['#ffffff'])),
              field('Date text', swatches('${v['dateInk'] ?? ''}', (c) => put('/video/dateInk', c), extra: const ['#ffffff'])),
              check('Frame', v['showFrame'] == true, (b) => put('/video/showFrame', b)),
              slider('Shade', ((v['gradient'] as num?) ?? 0).toDouble(), 0, 100, '%', (p) => put('/video/gradient', p.round())),
              check('Footer mark', v['showBug'] == true, (b) => put('/video/showBug', b)),
              input('Footer mark', '${v['footerText'] ?? ''}', (t) => put('/video/footerText', t), maxLength: 40),
              field('Social marks', Column(children: [
                for (final (id, label) in socials)
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    controlAffinity: ListTileControlAffinity.leading,
                    value: (v['socials'] as Map?)?[id] == true,
                    onChanged: (b) => put('/video/socials/$id', b ?? false),
                    title: Row(children: [SocialBadge(id: id, size: 26), const SizedBox(width: 10), Text(label)]),
                  ),
              ])),
              select<String>('Video display', '${bg['fit'] ?? 'cover'}', const [('cover', 'Fill frame'), ('contain', 'Show the full video')], (f) => put('/canvas/background/fit', f)),
              Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton(
                  onPressed: () {
                    s.beginGroup();
                    s.set('/video/captionX', 0.5);
                    s.set('/video/captionY', 0.7);
                    s.endGroup();
                    _done();
                  },
                  child: const Text('Reset position'),
                ),
              ),
              const Text('Trim the clip under the preview. Export keeps at most 3 minutes of the selection. The video file stays on this device.', style: TextStyle(color: studioMuted, fontSize: 12)),
            ]),
          if (kind == 'photo-graphic' && bg['type'] == 'image')
            section('Photo', [
              field('Background photo', Align(alignment: Alignment.centerLeft, child: FilledButton.icon(onPressed: () { Navigator.pop(context); widget.onPickMedia(); }, icon: const Icon(Icons.photo_library_outlined), label: const Text('Choose photo')))),
              const Text('The photo stays on this device.', style: TextStyle(color: studioMuted, fontSize: 12)),
              select<String>('Photo display', '${bg['fit'] ?? 'cover'}', const [('cover', 'Fill frame'), ('contain', 'Show the full photo')], (f) => put('/canvas/background/fit', f)),
              check('Darken behind caption', bg['scrim'] == true, (b) => put('/canvas/background/scrim', b)),
              Align(alignment: Alignment.centerLeft, child: OutlinedButton(onPressed: bg['assetId'] == null ? null : () => put('/canvas/background/assetId', null), child: const Text('Remove photo'))),
            ]),
          Wrap(spacing: 8, runSpacing: 8, children: [
            OutlinedButton(key: const ValueKey('reset-design'), onPressed: _resetDesign, child: const Text('Reset design')),
            OutlinedButton(onPressed: () => setText('headline', ''), child: const Text('Clear headline')),
            OutlinedButton(
              onPressed: () async {
                final messenger = ScaffoldMessenger.of(context);
                final nav = Navigator.of(context);
                final json = await MediaService.pickJson();
                if (json == null) return;
                final err = widget.state.importDesign(json);
                if (err != null) {
                  messenger.showSnackBar(SnackBar(content: Text(err)));
                } else {
                  nav.pop();
                  messenger.showSnackBar(const SnackBar(content: Text('Design imported')));
                }
              },
              child: const Text('Open design'),
            ),
            OutlinedButton(
              onPressed: () async {
                final messenger = ScaffoldMessenger.of(context);
                try {
                  final name = '${(doc['name'] as String).replaceAll(RegExp(r'[^A-Za-z0-9_-]+'), '-')}.chameleon.json';
                  final where = await MediaService.saveJson(s.toJson(), name);
                  messenger.showSnackBar(SnackBar(content: Text('Saved to $where')));
                } on Object catch (e) {
                  messenger.showSnackBar(SnackBar(content: Text('Could not save: $e')));
                }
              },
              child: const Text('Download design'),
            ),
          ]),
        ]),
      ),
    ]);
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
      widget.state.engine.registerAsset(id, 'image/png', path);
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
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Reset design?'),
        content: const Text('Restore the template and clear the headline? Your photo or video stays.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Restore')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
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
        for (final k in ['trimStart', 'trimEnd', 'sourceDuration', 'logoAssetId']) {
          if (vid.containsKey(k)) fv[k] = vid[k];
        }
        s.set('/video', fv);
      }
    }
    s.endGroup();
    setText('headline', '');
    _done();
  }

  static String _mastFillOf(Map<String, dynamic> t) {
    final blocks = (t['document']?['blocks'] as List?) ?? const [];
    for (final b in blocks) {
      if (b is Map && b['role'] == 'masthead' && b['fill'] is String) return b['fill'] as String;
    }
    return '#0750ad';
  }
}

class _Pill extends StatelessWidget {
  const _Pill({required this.label, required this.on, required this.onTap});
  final String label;
  final bool on;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Material(
        color: on ? studioAccent : Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12), side: BorderSide(color: on ? studioAccent : studioLine)),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: Container(
            constraints: const BoxConstraints(minHeight: 42),
            padding: const EdgeInsets.symmetric(horizontal: 12),
            alignment: Alignment.center,
            child: Text(label, style: TextStyle(fontWeight: FontWeight.w600, color: on ? Colors.white : studioText)),
          ),
        ),
      );
}
