import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../app_state.dart';
import '../engine/engine.dart';
import '../media.dart';
import 'account_screen.dart' show SyncPill;
import 'template_actions.dart';
import 'theme.dart';

/// Port of the web app's src/routes/+page.svelte: "Create a post", two hero format cards,
/// a small Text card link, Recent Designs grid with real previews, My Templates.
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, required this.state, required this.designsTab});
  final AppState state;
  final bool designsTab;
  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  static final Map<String, (String, ui.Image)> _thumbs = {};

  AppState get state => widget.state;

  String _ago(String? iso) {
    final then = DateTime.tryParse(iso ?? '');
    if (then == null) return '';
    final minutes = DateTime.now().difference(then).inMinutes;
    if (minutes < 60) return minutes <= 1 ? 'Just now' : '${minutes}m ago';
    final hours = (minutes / 60).round();
    if (hours < 36) return hours <= 1 ? '1h ago' : '${hours}h ago';
    final days = (hours / 24).round();
    return days == 1 ? 'Yesterday' : '${days}d ago';
  }

  ui.Image? _thumb(Map<String, dynamic> d) {
    final id = '${d['id']}';
    final stamp = '${d['updatedAt']}';
    final hit = _thumbs[id];
    if (hit != null && hit.$1 == stamp) return hit.$2;
    if (!state.engine.available) return null;
    final json = state.engine.loadDesign(id);
    if (json == null) return null;
    try {
      final s = state.engine.openDocument(json);
      final doc = s.document;
      final bg = doc['canvas']['background'] as Map<String, dynamic>;
      if (bg['type'] == 'image' && bg['assetId'] is String) {
        final p = state.engine.getPref('asset:${bg['assetId']}');
        if (p is String) s.setAsset(bg['assetId'] as String, p);
      } else if (bg['type'] == 'video') {
        final p = state.engine.getPref('poster:${doc['id']}');
        if (p is String) s.setAsset('__video_frame', p);
      }
      final f = s.renderNow(240, 300);
      s.dispose();
      if (f == null) return null;
      ui.decodeImageFromPixels(f.rgba, f.width, f.height, ui.PixelFormat.rgba8888, (img) {
        _thumbs[id] = (stamp, img);
        if (mounted) setState(() {});
      });
    } on Object {
      return null;
    }
    return hit?.$2;
  }

  @override
  Widget build(BuildContext context) {
    final projects = state.engine.listDesigns();
    final templates = state.engine.listTemplates();
    final videoTemplates = templates.where((t) => t['kind'] == 'video').toList();
    final designs = widget.designsTab;
    final shown = projects.take(designs ? 12 : 4).toList();
    final t = Theme.of(context).textTheme;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 24),
      children: [
        Row(children: [Expanded(child: Text(designs ? 'Designs' : 'Chameleon Studio', style: t.headlineSmall?.copyWith(fontWeight: FontWeight.w700))), SyncPill(account: state.account)]),
        const SizedBox(height: 16),
        if (designs)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: FilledButton.tonalIcon(
              key: const ValueKey('import-design'),
              icon: const Icon(Icons.file_open_outlined),
              label: const Text('Import design (.chameleon.json)'),
              onPressed: () async {
                final messenger = ScaffoldMessenger.of(context);
                try {
                  final json = await MediaService.pickJson();
                  if (json == null) return;
                  final err = state.importDesign(json);
                  if (err != null) messenger.showSnackBar(SnackBar(content: Text(err)));
                } on Object catch (e) {
                  messenger.showSnackBar(SnackBar(content: Text('Could not open: $e')));
                }
              },
            ),
          ),
        if (!designs)
          for (final k in [DesignKind.photoGraphic, DesignKind.video, DesignKind.captionCard])
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Card(
                margin: EdgeInsets.zero,
                child: ListTile(
                  key: ValueKey('start-${k.id}'),
                  contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                  leading: CircleAvatar(child: Icon(k == DesignKind.video ? Icons.movie_outlined : k == DesignKind.photoGraphic ? Icons.image_outlined : Icons.title)),
                  title: Text(k.label, style: const TextStyle(fontWeight: FontWeight.w600)),
                  subtitle: Text(switch (k) {
                    DesignKind.photoGraphic => 'Photo behind your caption, exported as PNG',
                    DesignKind.video => 'Newsroom frame, trim and play your clip',
                    DesignKind.captionCard => 'Transparent caption card, exported as PNG',
                  }),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => state.startDesign(k),
                ),
              ),
            ),
        if (projects.isNotEmpty) ...[
          const SizedBox(height: 10),
          Row(children: [
            Expanded(child: Text('Recent Designs', style: t.titleMedium?.copyWith(fontWeight: FontWeight.w700))),
            if (!designs) TextButton(onPressed: () => state.selectTab(AppTab.designs), child: const Text('See all', style: TextStyle(color: studioAccentText))),
          ]),
          const SizedBox(height: 8),
          GridView.count(
            crossAxisCount: 2,
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            mainAxisSpacing: 14,
            crossAxisSpacing: 12,
            childAspectRatio: designs ? 0.62 : 0.68,
            children: [for (final p in shown) _recentCard(p, designs)],
          ),
        ] else if (designs)
          const Padding(padding: EdgeInsets.all(8), child: Text('Your saved designs appear here.', style: TextStyle(color: studioMuted))),
        if (videoTemplates.isNotEmpty) ...[
          const SizedBox(height: 18),
          Text('My Templates', style: t.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
          for (final tpl in videoTemplates)
            Card(
              color: studioPanel,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16), side: const BorderSide(color: studioLine)),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('${tpl['name']}', style: const TextStyle(fontWeight: FontWeight.w700)),
                  const Text('Video look · headline starts empty', style: TextStyle(color: studioMuted, fontSize: 12)),
                  const SizedBox(height: 8),
                  Row(children: [
                    FilledButton(onPressed: () => state.startFromTemplate(jsonEncode(tpl), DesignKind.video), child: const Text('Use on Video')),
                    const Spacer(),
                    IconButton(tooltip: 'Template options', icon: const Icon(Icons.more_vert), onPressed: () => showTemplateActions(context, state, tpl)),
                  ]),
                ]),
              ),
            ),
        ],
        if (designs) ...[
          const SizedBox(height: 18),
          Text('Templates', style: t.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
          if (templates.isEmpty)
            const Padding(padding: EdgeInsets.all(8), child: Text('Templates you save appear here. The publication and footer stay filled, and the headline starts empty.', style: TextStyle(color: studioMuted))),
          for (final tpl in templates)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Container(width: 28, height: 28, decoration: BoxDecoration(color: _mastFill(tpl), borderRadius: BorderRadius.circular(8))),
              title: Text('${tpl['name']}'),
              subtitle: Text('${_kindLabel('${tpl['kind']}')} · headline starts empty', style: const TextStyle(color: studioMuted)),
              onTap: () => state.startFromTemplate(jsonEncode(tpl), DesignKind.fromId('${tpl['kind']}')),
              trailing: IconButton(tooltip: 'Template options', icon: const Icon(Icons.more_vert), onPressed: () => showTemplateActions(context, state, tpl)),
            ),
        ],
      ],
    );
  }

  static String _kindLabel(String k) => k == 'caption-card' ? 'Text card' : k == 'video' ? 'Video' : 'Photo graphic';

  static Color _mastFill(Map<String, dynamic> tpl) {
    final blocks = (tpl['document']?['blocks'] as List?) ?? const [];
    final m = blocks.cast<Map>().where((b) => b['role'] == 'masthead').firstOrNull;
    final hex = (m?['fill'] as String?) ?? '#0750ad';
    return Color(int.tryParse('ff${hex.replaceAll('#', '')}', radix: 16) ?? 0xff0750ad);
  }

  Widget _recentCard(Map<String, dynamic> p, bool designs) {
    final kind = DesignKind.fromId('${p['kind']}');
    final img = _thumb(p);
    final aspect = (p['aspectRatio'] as String?) ?? (kind == DesignKind.captionCard ? 'Card' : '');
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Expanded(
        child: GestureDetector(
          onTap: () => state.openDesign('${p['id']}'),
          child: Container(
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: studioLine),
              gradient: const LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Color(0xFF243447), Color(0xFF10161E)]),
            ),
            child: Stack(fit: StackFit.expand, children: [
              if (img != null) Padding(padding: const EdgeInsets.all(6), child: RawImage(image: img, fit: BoxFit.contain)),
              if (aspect.isNotEmpty)
                Positioned(
                  top: 8,
                  right: 8,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                    decoration: BoxDecoration(color: const Color(0xB80C0C0C), borderRadius: BorderRadius.circular(999)),
                    child: Text(aspect, style: const TextStyle(fontSize: 11, color: Colors.white)),
                  ),
                ),
            ]),
          ),
        ),
      ),
      const SizedBox(height: 6),
      Text('${p['name']}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700)),
      Row(children: [
        Expanded(child: Text(_ago(p['updatedAt'] as String?), style: const TextStyle(color: studioMuted, fontSize: 12))),
        if (designs)
          GestureDetector(
            onTap: () => _remove(p),
            child: const Text('Remove', style: TextStyle(color: studioAccentText, fontSize: 12)),
          )
        else
          GestureDetector(onTap: () => state.openDesign('${p['id']}'), child: const Text('Resume', style: TextStyle(color: studioMuted, fontSize: 12))),
      ]),
    ]);
  }

  Future<void> _remove(Map<String, dynamic> p) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        backgroundColor: studioPanel,
        content: Text('Remove “${p['name']}” from this device?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Remove')),
        ],
      ),
    );
    if (ok == true) state.deleteDesign('${p['id']}');
  }
}

