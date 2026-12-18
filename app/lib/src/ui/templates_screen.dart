import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../app_state.dart';
import 'wave3d_widgets.dart';
import '../engine/engine.dart';
import '../media.dart';
import '../universal_templates.dart';
import 'pro_widgets.dart';
import 'template_actions.dart';
import 'theme.dart';

/// Screen 6: Templates library. Built-in starters (with the original Newsroom card first) + saved templates,
/// filter pills, 2-column cards with C++-rendered previews, overflow actions and .chameleon.json import/export.
class TemplatesScreen extends StatefulWidget {
  const TemplatesScreen({super.key, required this.state});
  final AppState state;
  @override
  State<TemplatesScreen> createState() => _TemplatesScreenState();
}

const templateFilters = ['All', 'Built-in', 'Mine', 'Newsroom', 'Minimal'];

/// Built-in starters (kept as a public name for the screen tests): the classic Newsroom card first.
const starters = starterSpecs;

String templateFrame(Map<String, dynamic> t) => templateLook(t);

class _TemplatesScreenState extends State<TemplatesScreen> {
  static final Map<String, (String, ui.Image)> _thumbs = {};
  String _filter = 'All';
  AppState get state => widget.state;

  String _query = '';
  List<Map<String, dynamic>>? _starterTpls;

  ui.Image? _thumb(Map<String, dynamic> t) {
    final id = '${t['id']}', stamp = '${t['updatedAt']}';
    final hit = _thumbs[id];
    if (hit != null && hit.$1 == stamp) return hit.$2;
    if (!state.engine.available) return null;
    try {
      final s = state.engine.newDocument(DesignKind.fromId('${t['kind']}'));
      s.applyTemplate(jsonEncode(t));
      final f = s.renderNow(320, 400);
      s.dispose();
      if (f != null) {
        ui.decodeImageFromPixels(f.rgba, f.width, f.height, ui.PixelFormat.rgba8888, (img) {
          _thumbs[id] = (stamp, img);
          if (mounted) setState(() {});
        });
      }
    } on Object {
      return null;
    }
    return hit?.$2;
  }

  List<Map<String, dynamic>> get _starterTemplates => _starterTpls ??= starterTemplates(state.engine);

  Future<void> _import() async {
    try {
      final json = await MediaService.pickJson();
      if (json == null) return;
      final m = jsonDecode(json);
      // A saved template file (has name + document + kind) goes to the library; a design opens in the editor.
      if (m is Map && m['document'] is Map && m['kind'] is String && m['id'] is String && '${m['id']}'.startsWith('tpl_')) {
        state.engine.saveTemplate(json);
        state.refresh();
        if (mounted) proToast(context, 'Template imported');
        return;
      }
      final err = state.importDesign(json);
      if (err != null && mounted) proToast(context, err);
    } on Object catch (e) {
      if (mounted) proToast(context, 'Could not open: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final saved = state.engine.listTemplates();
    final tplByStarter = {for (final t in _starterTemplates) '${t['id']}': t};
    final shownStarters = [
      for (final s in starters)
        if (templateMatches(tplByStarter[starterId(s.$1)] ?? {'id': starterId(s.$1), 'name': s.$1, 'kind': s.$3.id, 'document': {if (s.$4 != null) 'video': {'frame': s.$4}}}, _filter, query: _query)) s
    ];
    final shownSaved = sortedFor(state, 'template', [for (final t in saved) if (templateMatches(t, _filter, query: _query)) t]);
    return CustomScrollView(slivers: [
      SliverPadding(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
        sliver: SliverList.list(children: [
          Row(children: [
            const Expanded(child: Text('Templates', style: Pro.title)),
            SortMenuButton(state: state, kind: 'template'),
            ProIconButton(key: const ValueKey('import-design'), icon: Icons.file_download_outlined, tooltip: 'Import .chameleon.json', onTap: _import),
          ]),
          const SizedBox(height: 4),
          const Text('Every template works with photos and videos. Tap one to start with a photo, a video, or a blank card.', key: ValueKey('templates-universal-note'), style: Pro.caption),
          const SizedBox(height: 12),
          TextField(
            key: const ValueKey('template-search'),
            onChanged: (v) => setState(() => _query = v.trim()),
            style: Pro.body,
            decoration: const InputDecoration(isDense: true, prefixIcon: Icon(Icons.search_rounded, size: 18), hintText: 'Search templates', border: OutlineInputBorder(), contentPadding: EdgeInsets.symmetric(vertical: 8)),
          ),
          const SizedBox(height: 10),
          SizedBox(
            height: 44,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: templateFilters.length,
              separatorBuilder: (_, i) => const SizedBox(width: 8),
              itemBuilder: (_, i) => ProPill(key: ValueKey('filter-${templateFilters[i]}'), dense: true, label: templateFilters[i], on: _filter == templateFilters[i], onTap: () => setState(() => _filter = templateFilters[i])),
            ),
          ),
          const SizedBox(height: 18),
        ]),
      ),
      if (shownStarters.isNotEmpty) ...[
        const SliverPadding(padding: EdgeInsets.fromLTRB(20, 0, 20, 10), sliver: SliverToBoxAdapter(child: Text('STARTERS', style: Pro.eyebrow))),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 18),
          sliver: SliverGrid.count(crossAxisCount: 2, mainAxisSpacing: 12, crossAxisSpacing: 12, childAspectRatio: 0.78, children: [
            for (final (name, sub, k, frame) in shownStarters)
              _TemplateCard(
                key: ValueKey('starter-$name'),
                name: name,
                subtitle: sub,
                badge: name == 'Newsroom (Classic)' ? 'ORIGINAL' : null,
                preview: _StarterArt(kind: k, frame: frame),
                onTap: () {
                  final t = tplByStarter[starterId(name)];
                  if (t != null) showTemplateStartSheet(context, state, t);
                },
              ),
          ]),
        ),
      ],
      SliverPadding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
        sliver: SliverToBoxAdapter(child: Text('SAVED · ${shownSaved.length}', style: Pro.eyebrow)),
      ),
      if (shownSaved.isEmpty)
        const SliverPadding(
          padding: EdgeInsets.fromLTRB(20, 0, 20, 32),
          sliver: SliverToBoxAdapter(child: Text('Templates you save from the editor (⋯ › Save as template) appear here. The publication and footer stay filled; the headline starts empty.', style: Pro.caption)),
        )
      else
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 32),
          sliver: SliverGrid.count(crossAxisCount: 2, mainAxisSpacing: 12, crossAxisSpacing: 12, childAspectRatio: 0.78, children: [
            for (final t in shownSaved)
              _TemplateCard(
                key: ValueKey('tpl-${t['id']}'),
                name: '${t['name']}',
                subtitle: templateFrame(t).isEmpty ? 'Saved look' : 'Saved look · ${templateFrame(t)}',
                badge: state.pins.isPinned('template', '${t['id']}') ? 'PINNED' : null,
                preview: _preview(t),
                onTap: () => showTemplateStartSheet(context, state, t),
                onMore: () => showTemplateActions(context, state, t),
              ),
          ]),
        ),
    ]);
  }

  Widget _preview(Map<String, dynamic> t) {
    final img = _thumb(t);
    return img != null ? RawImage(image: img, fit: BoxFit.contain) : _StarterArt(kind: DesignKind.fromId('${t['kind']}'), frame: templateFrame(t));
  }

}

class _TemplateCard extends StatelessWidget {
  const _TemplateCard({super.key, required this.name, required this.subtitle, required this.preview, required this.onTap, this.onMore, this.badge});
  final String name, subtitle;
  final String? badge;
  final Widget preview;
  final VoidCallback onTap;
  final VoidCallback? onMore;
  @override
  Widget build(BuildContext context) => Material(
        color: Pro.surface,
        shape: RoundedRectangleBorder(borderRadius: Pro.r12, side: BorderSide(color: badge != null ? Pro.accent : Pro.line)),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Expanded(
              child: Container(
                color: Pro.bg,
                padding: const EdgeInsets.all(8),
                child: Stack(fit: StackFit.expand, children: [
                  preview,
                  if (badge != null) Positioned(top: 0, left: 0, child: ProBadge(badge!)),
                  const Positioned(bottom: 0, left: 0, right: 0, child: Align(alignment: Alignment.centerLeft, child: _UniversalChip())),
                ]),
              ),
            ),
            Container(
              decoration: const BoxDecoration(border: Border(top: Pro.hairline)),
              padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
              child: Row(children: [
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: Pro.bodyStrong.copyWith(fontSize: 13)),
                    Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis, style: Pro.caption.copyWith(fontSize: 11)),
                  ]),
                ),
                if (onMore != null)
                  IconButton(
                    tooltip: 'Template options',
                    visualDensity: VisualDensity.compact,
                    constraints: const BoxConstraints(minWidth: 40, minHeight: 40),
                    icon: const Icon(Icons.more_vert_rounded, size: 18, color: Pro.text2),
                    onPressed: onMore,
                  ),
              ]),
            ),
          ]),
        ),
      );
}

/// Every template card carries this: it works with photos AND videos.
class _UniversalChip extends StatelessWidget {
  const _UniversalChip();
  @override
  Widget build(BuildContext context) => Container(
        key: const ValueKey('universal-badge'),
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: BoxDecoration(color: Pro.surface.withValues(alpha: 0.9), borderRadius: BorderRadius.circular(6), border: Border.all(color: Pro.line)),
        child: const FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.photo_outlined, size: 10, color: Pro.text2),
            SizedBox(width: 2),
            Icon(Icons.videocam_outlined, size: 11, color: Pro.text2),
            SizedBox(width: 3),
            Text(universalBadge, style: TextStyle(fontFamily: Pro.font, fontSize: 9, fontWeight: FontWeight.w700, color: Pro.text2)),
          ]),
        ),
      );
}

/// Vector thumbnail for starters: the classic newsroom card (red date badge, white inset card, red divider) or minimal.
class _StarterArt extends StatelessWidget {
  const _StarterArt({required this.kind, required this.frame});
  final DesignKind kind;
  final String? frame;
  @override
  Widget build(BuildContext context) => CustomPaint(painter: _ArtPainter(kind, frame ?? ''));
}

class _ArtPainter extends CustomPainter {
  _ArtPainter(this.kind, this.frame);
  final DesignKind kind;
  final String frame;
  @override
  void paint(Canvas c, Size z) {
    final w = z.width, h = z.height;
    final bg = Rect.fromLTWH(0, 0, w, h);
    c.drawRRect(RRect.fromRectAndRadius(bg, const Radius.circular(6)), Paint()..color = kind == DesignKind.captionCard ? const Color(0xFF1B1E24) : const Color(0xFF2A3038));
    final white = Paint()..color = Colors.white;
    final red = Paint()..color = Pro.red;
    final grey = Paint()..color = const Color(0xFF9AA3B2);
    if (kind == DesignKind.video && frame == 'minimal') {
      c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(4, 4, w - 8, h - 8), const Radius.circular(4)), Paint()..color = const Color(0xFFCCD2DC)..style = PaintingStyle.stroke..strokeWidth = 0.8);
      c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(w * 0.6, 10, w * 0.3, 9), const Radius.circular(5)), grey);
      c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(w * 0.1, h * 0.6, w * 0.8, h * 0.2), const Radius.circular(3)), Paint()..color = const Color(0xFFE8EBF0));
      return;
    }
    if (kind == DesignKind.video) {
      final p = Path()..moveTo(w * 0.3, h - 8)..lineTo(w - 8, h - 8)..lineTo(w - 8, 8)..lineTo(8, 8)..lineTo(8, h * 0.6);
      c.drawPath(p, Paint()..color = Colors.white..style = PaintingStyle.stroke..strokeWidth = 1.6);
      c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(w * 0.72, 14, w * 0.17, h * 0.17), const Radius.circular(3)), red);
      c.drawCircle(Offset(w * 0.2, h * 0.14), w * 0.06, white);
    }
    // inset white caption card + red divider (the original newsroom card)
    final card = Rect.fromLTWH(w * 0.07, h * (kind == DesignKind.captionCard ? 0.3 : 0.56), w * 0.86, h * 0.3);
    c.drawRRect(RRect.fromRectAndRadius(card.shift(const Offset(0, 2)), const Radius.circular(3)), Paint()..color = const Color(0x55000000));
    c.drawRRect(RRect.fromRectAndRadius(card, const Radius.circular(3)), white);
    c.drawRect(Rect.fromLTWH(card.left + 8, card.top + 8, card.width * 0.35, 3), Paint()..color = const Color(0xFF0750AD));
    for (var i = 0; i < 2; i++) {
      c.drawRect(Rect.fromLTWH(card.left + 8, card.top + 16 + i * 8, card.width * (i == 0 ? 0.8 : 0.6), 4), Paint()..color = const Color(0xFF1A1A1A));
    }
    c.drawRect(Rect.fromLTWH(card.left + 8, card.bottom - 7, card.width * 0.22, 2), red);
  }

  @override
  bool shouldRepaint(covariant _ArtPainter o) => o.kind != kind || o.frame != frame;
}
