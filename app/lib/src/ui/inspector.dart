import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_state.dart';
import '../engine/engine.dart';
import '../media.dart';
import 'caption_drag.dart';
import 'fonts.dart';
import 'pro_widgets.dart';
import 'social_icons.dart';
import 'theme.dart';
import 'quote_edit.dart';

/// The six editor dock panels (Media, Text, Layout, Style, Brand, Social) as clean dark sheets
/// that leave the canvas visible. Every control writes through EditorSession.set (C++ document + undo).
enum InspectorPanel {
  media('Media'),
  text('Caption & Typography'),
  layout('Layout'),
  style('Frame & Style'),
  brand('Brand'),
  social('Social');

  const InspectorPanel(this.title);
  final String title;
}

Future<void> showInspector(BuildContext context, {required AppState state, required EditorSession session, required VoidCallback onChanged, required VoidCallback onPickMedia, InspectorPanel panel = InspectorPanel.text}) {
  return showProSheet(
    context,
    heightFactor: 0.6,
    builder: (_) => Inspector(state: state, session: session, onChanged: onChanged, onPickMedia: onPickMedia, panel: panel),
  );
}

class Inspector extends StatefulWidget {
  const Inspector({super.key, required this.state, required this.session, required this.onChanged, required this.onPickMedia, this.panel = InspectorPanel.text});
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

  void _done() {
    widget.onChanged();
    if (mounted) setState(() {});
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
    final children = switch (widget.panel) {
      InspectorPanel.media => _media(),
      InspectorPanel.text => _text(),
      InspectorPanel.layout => _layout(),
      InspectorPanel.style => _style(),
      InspectorPanel.brand => _brand(),
      InspectorPanel.social => _social(),
    };
    return Column(mainAxisSize: MainAxisSize.min, children: [
      ProSheetHeader(
        title: widget.panel.title,
        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
          ProIconButton(icon: Icons.undo_rounded, tooltip: 'Undo', onTap: s.canUndo ? () { s.undo(); _done(); } : null),
          const SizedBox(width: 8),
          ProIconButton(icon: Icons.redo_rounded, tooltip: 'Redo', onTap: s.canRedo ? () { s.redo(); _done(); } : null),
        ]),
      ),
      Flexible(child: ListView(key: ValueKey('panel-${widget.panel.name}'), shrinkWrap: true, padding: const EdgeInsets.only(bottom: 24), children: children)),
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
              Navigator.pop(context);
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
      if (kind == 'photo-graphic' && bg['type'] == 'image')
        ProSection(label: 'Photo', child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          ProToggle(label: 'Darken behind caption', value: bg['scrim'] == true, onChanged: (b) => put('/canvas/background/scrim', b)),
          Align(alignment: Alignment.centerLeft, child: OutlinedButton(onPressed: bg['assetId'] == null ? null : () => put('/canvas/background/assetId', null), child: const Text('Remove photo'))),
        ])),
    ];
  }

  // ---------------------------------------------------------------- Text (Screen 4)
  List<Widget> _text() {
    final head = block('headline');
    final target = block(_fontTarget) ?? head;
    final targetIdx = idx(block(_fontTarget) == null ? 'headline' : _fontTarget);
    final headRange = isCard ? (26.0, 80.0) : (32.0, 108.0);
    final pubRange = isCard ? (36.0, 96.0) : (44.0, 132.0);
    const weights = [(400, 'Regular'), (500, 'Medium'), (700, 'Bold'), (800, 'Black')];
    return [
      ProSection(
        first: true,
        label: 'Headline',
        trailing: text('headline').isEmpty
            ? null
            : TextButton(
                key: const ValueKey('clear-headline'),
                onPressed: () {
                  HapticFeedback.selectionClick();
                  setText('headline', '');
                  setState(() => _headlineNonce++);
                },
                child: const Text('Clear'),
              ),
        child: input(_hasQuote ? 'Headline (optional with a quote image)' : 'Headline', text('headline'), (t) => setText('headline', t),
            maxLines: 4, maxLength: 2000, key: ValueKey('insp-headline-${s.revision ~/ 100000}-$_headlineNonce')),
      ),
      if (isVideo && video != null) _quoteSection(),
      ProSection(label: 'Subtitle', child: Column(children: [
        input('Publication / kicker', text('masthead'), (t) => setText('masthead', t), maxLength: 80),
        ProToggle(label: 'Show footer', value: doc['showFooter'] != false, onChanged: (b) => put('/showFooter', b)),
        if (doc['showFooter'] != false) input('Footer', text('footer'), (t) => setText('footer', t), maxLength: 140),
        if (!isCard && block('tagline') != null) input('Bottom line', text('tagline'), (t) => setText('tagline', t), maxLength: 180),
      ])),
      ProSection(
        label: 'Typeface',
        trailing: Text(allFonts.firstWhere((f) => f.token == target?['font']['family'], orElse: () => allFonts.first).label),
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
          SizedBox(
            height: 40,
            child: ListView.separated(
              key: const ValueKey('font-chips'),
              scrollDirection: Axis.horizontal,
              itemCount: allFonts.length,
              separatorBuilder: (_, i) => const SizedBox(width: 8),
              itemBuilder: (_, i) {
                final f = allFonts[i];
                return ProPill(label: f.label, on: target?['font']['family'] == f.token, onTap: () => put('/blocks/$targetIdx/font/family', f.token));
              },
            ),
          ),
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
    final frame = '${v?['frame'] ?? 'newsroom'}';
    return [
      ProSection(
        first: true,
        label: 'Frame style',
        trailing: Text(isVideo ? frameStyles.firstWhere((f) => f.$1 == frame, orElse: () => frameStyles.first).$2 : 'Newsroom', style: Pro.mono.copyWith(color: Pro.accent)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            for (final (id, label, sub) in frameStyles) ...[
              Expanded(child: FrameTile(key: ValueKey('frame-$id'), id: id, label: label, subtitle: sub, on: isVideo ? frame == id : id == 'newsroom', onTap: isVideo ? () => put('/video/frame', id) : null)),
              if (id != frameStyles.last.$1) const SizedBox(width: 10),
            ],
          ]),
          if (!isVideo) const Padding(padding: EdgeInsets.only(top: 10), child: Text('Text cards and photo graphics use your original Newsroom caption card. The Minimal frame is a video post option.', style: Pro.caption)),
        ]),
      ),
      ProSection(label: 'Accent divider', trailing: Text('${mast?['fill'] ?? '#0750ad'}'.toUpperCase()), child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        ProSwatches(colors: [...accentColors, ...palettes.map((p) => p.$2).where((c) => !accentColors.contains(c))], current: '${mast?['fill'] ?? '#0750ad'}', onPick: setBrandColor),
        const SizedBox(height: 12),
        input('Hex colour', (mast?['fill'] ?? '#0750ad') as String, (t) {
          if (RegExp(r'^#[0-9a-fA-F]{6}$').hasMatch(t)) setBrandColor(t.toLowerCase());
        }, maxLength: 7),
      ])),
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

  // ---------------------------------------------------------------- Brand (Screen 5, middle)
  List<Widget> _brand() {
    final v = video;
    if (!isVideo || v == null) return [_videoOnly('Brand logo and date badge')];
    final date = DateTime.tryParse('${v['date'] ?? ''}') ?? DateTime.now();
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    final shown = v['autoDate'] != false ? DateTime.now() : date;
    final logo = _logoPath();
    final brandName = '${v['brandName'] ?? ''}';
    return [
      ProSection(first: true, label: 'Date badge', trailing: Switch(value: v['showDate'] == true, onChanged: (b) => put('/video/showDate', b)), child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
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

  bool get _hasQuote => video?['quoteAssetId'] is String;

  String? _quotePath() {
    final id = video?['quoteAssetId'];
    if (id is! String) return null;
    final p = widget.state.engine.getPref('asset:$id');
    return p is String && File(p).existsSync() ? p : null;
  }

  /// "Headline quote image": a screenshot (e.g. an X post) placed inside the caption card, aspect-fit by the C++ core.
  Widget _quoteSection() {
    final v = video!;
    final path = _quotePath();
    final scale = ((v['quoteScale'] as num?) ?? 1).toDouble();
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
            const SizedBox(width: 10),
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
          slider('Quote width', scale * 100, 60, 100, '%', (p) => put('/video/quoteScale', p / 100)),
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
        final id = 'ast_quote_${DateTime.now().millisecondsSinceEpoch}';
        widget.state.engine.registerAsset(id, '${r['contentType'] ?? 'image/png'}', path);
        widget.state.engine.setPref('asset:$id', path);
        s.setAsset(id, path);
        error = QuoteEdit.apply(s, id: id, width: w, height: h);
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
    } else {
      c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(m / 2, m / 2, z.width - m, z.height - m), const Radius.circular(4)), line);
      c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(z.width * 0.62, m, z.width * 0.26, z.height * 0.1), const Radius.circular(9)), Paint()..color = const Color(0xFF9AA3B2));
      c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(z.width * 0.16, z.height * 0.55, z.width * 0.68, z.height * 0.2), const Radius.circular(2)), Paint()..color = const Color(0xFFDDE1E7));
    }
  }

  @override
  bool shouldRepaint(covariant _FrameGlyph old) => old.id != id;
}
