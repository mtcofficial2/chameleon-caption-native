import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_state.dart';
import '../engine/engine.dart';
import '../media.dart';
import '../phase2.dart';
import 'phase2_widgets.dart';
import '../sync/account_service.dart';
import 'pro_widgets.dart';
import 'theme.dart';

/// Screen 1: Projects home. Search, Projects/Templates switch, quick starts, 2-column gallery of saved
/// projects rendered by the C++ core, aspect + duration pills, cloud sync status, + New and Account.
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, required this.state});
  final AppState state;
  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _Meta {
  const _Meta(this.stamp, this.image, this.aspect, this.duration);
  final String stamp;
  final ui.Image? image;
  final String aspect;
  final double duration;
}

class _HomeScreenState extends State<HomeScreen> {
  static final Map<String, _Meta> _cache = {};
  final _search = TextEditingController();
  String _q = '';
  String _tag = 'All';
  static final Map<String, (String, List<String>)> _tagCache = {};

  /// Tags of a saved project (read from its document once per updatedAt).
  List<String> _tagsOf(Map<String, dynamic> p) {
    final id = '${p['id']}', stamp = '${p['updatedAt']}';
    final hit = _tagCache[id];
    if (hit != null && hit.$1 == stamp) return hit.$2;
    var tags = const <String>[];
    try {
      final json = state.engine.loadDesign(id);
      if (json != null) tags = projectTags(Map<String, dynamic>.from(jsonDecode(json) as Map));
    } on Object {
      tags = const [];
    }
    _tagCache[id] = (stamp, tags);
    return tags;
  }

  AppState get state => widget.state;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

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

  _Meta? _meta(Map<String, dynamic> d) {
    final id = '${d['id']}';
    final stamp = '${d['updatedAt']}';
    final hit = _cache[id];
    if (hit != null && hit.stamp == stamp) return hit;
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
      final kind = DesignKind.fromId('${doc['kind']}');
      final aspect = kind == DesignKind.captionCard ? 'Card' : '${doc['canvas']['aspectRatio'] ?? ''}'.replaceAll('/', ':');
      final v = doc['video'] as Map?;
      var dur = 0.0;
      if (v != null) {
        final a = ((v['trimStart'] as num?) ?? 0).toDouble();
        var b = ((v['trimEnd'] as num?) ?? 0).toDouble();
        if (b <= a) b = ((v['sourceDuration'] as num?) ?? 0).toDouble();
        dur = (b - a).clamp(0.0, 180.0);
      }
      final f = s.renderNow(320, 400);
      s.dispose();
      _cache[id] = _Meta(stamp, hit?.image, aspect, dur);
      if (f == null) return _cache[id];
      ui.decodeImageFromPixels(f.rgba, f.width, f.height, ui.PixelFormat.rgba8888, (img) {
        _cache[id] = _Meta(stamp, img, aspect, dur);
        if (mounted) setState(() {});
      });
    } on Object {
      return null;
    }
    return _cache[id];
  }

  Future<void> _newSheet() => showProSheet(
        context,
        heightFactor: 0.5,
        builder: (c) => Column(mainAxisSize: MainAxisSize.min, children: [
          const ProSheetHeader(title: 'New project'),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
            child: Column(children: [
              for (final k in [DesignKind.captionCard, DesignKind.video, DesignKind.photoGraphic])
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: ProCard(
                    key: ValueKey('new-${k.id}'),
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
                    onTap: () {
                      Navigator.pop(c);
                      state.startDesign(k);
                    },
                    child: Row(children: [
                      Icon(_kindIcon(k), color: Pro.text2, size: 22),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text(k == DesignKind.captionCard ? 'Newsroom card (Classic)' : k.label, style: Pro.bodyStrong),
                          Text(_kindBlurb(k), style: Pro.caption),
                        ]),
                      ),
                      const Icon(Icons.chevron_right_rounded, color: Pro.text3),
                    ]),
                  ),
                ),
            ]),
          ),
        ]),
      );

  static IconData _kindIcon(DesignKind k) => switch (k) {
        DesignKind.video => Icons.movie_outlined,
        DesignKind.photoGraphic => Icons.image_outlined,
        DesignKind.captionCard => Icons.newspaper_outlined,
      };

  static String _kindBlurb(DesignKind k) => switch (k) {
        DesignKind.photoGraphic => 'Photo behind your caption · PNG',
        DesignKind.video => 'Newsroom frame, trim & play · MP4',
        DesignKind.captionCard => 'Your original caption card · transparent PNG',
      };

  @override
  Widget build(BuildContext context) {
    final all = state.engine.listDesigns();
    final custom = state.engine.getPref('tags:custom');
    final filters = tagFilters([for (final p in all) _tagsOf(p)], custom: custom is List ? custom.whereType<String>() : const []);
    if (!filters.contains(_tag)) _tag = 'All';
    final projects = all
        .where((p) => _q.isEmpty || '${p['name']}'.toLowerCase().contains(_q.toLowerCase()))
        .where((p) => matchesTag(_tagsOf(p), _tag))
        .toList();
    return Stack(children: [
      CustomScrollView(slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
          sliver: SliverList.list(children: [
            Row(children: [
              const Expanded(child: Text('Projects', style: Pro.title)),
              ExportQueuePill(queue: state.exports),
              _SyncIcon(account: state.account, onTap: () => state.selectTab(AppTab.account)),
              const SizedBox(width: 8),
              ProIconButton(key: const ValueKey('open-settings'), icon: Icons.settings_outlined, tooltip: 'Settings & account', onTap: () => state.selectTab(AppTab.account)),
            ]),
            const SizedBox(height: 16),
            TextField(
              key: const ValueKey('project-search'),
              controller: _search,
              onChanged: (v) => setState(() => _q = v.trim()),
              decoration: const InputDecoration(hintText: 'Search projects', prefixIcon: Icon(Icons.search_rounded, size: 20, color: Pro.text2)),
            ),
            const SizedBox(height: 10),
            TagFilterRow(tags: filters, selected: _tag, onSelect: (t) => setState(() => _tag = t)),
            const SizedBox(height: 12),
            Row(children: [
              ProPill(dense: true, label: 'Projects', on: true, onTap: () {}),
              const SizedBox(width: 8),
              ProPill(key: const ValueKey('switch-templates'), dense: true, label: 'Templates', on: false, onTap: () => state.selectTab(AppTab.designs)),
              const Spacer(),
              Text('${all.length} saved', style: Pro.mono.copyWith(fontSize: 11)),
            ]),
            const SizedBox(height: 16),
            const Text('START', style: Pro.eyebrow),
            const SizedBox(height: 10),
            Row(children: [
              for (final k in [DesignKind.photoGraphic, DesignKind.video, DesignKind.captionCard]) ...[
                Expanded(
                  child: ProCard(
                    key: ValueKey('start-${k.id}'),
                    padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 8),
                    onTap: () {
                      HapticFeedback.lightImpact();
                      state.startDesign(k);
                    },
                    child: Column(children: [
                      Icon(_kindIcon(k), size: 22, color: k == DesignKind.captionCard ? Pro.accent : Pro.text2),
                      const SizedBox(height: 8),
                      Text(k.label, textAlign: TextAlign.center, style: Pro.bodyStrong.copyWith(fontSize: 12.5)),
                    ]),
                  ),
                ),
                if (k != DesignKind.captionCard) const SizedBox(width: 10),
              ],
            ]),
            const SizedBox(height: 22),
            const Text('RECENT', style: Pro.eyebrow),
            const SizedBox(height: 10),
          ]),
        ),
        if (projects.isEmpty)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 120),
              child: Text(_q.isEmpty ? 'Your saved projects appear here.' : 'No projects match “$_q”.', style: Pro.caption),
            ),
          )
        else
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 110),
            sliver: SliverGrid.count(
              crossAxisCount: 2,
              mainAxisSpacing: 16,
              crossAxisSpacing: 12,
              childAspectRatio: 0.62,
              children: [for (final p in projects) _card(p)],
            ),
          ),
      ]),
      Positioned(
        right: 20,
        bottom: 20,
        child: FilledButton.icon(
          key: const ValueKey('new-project'),
          style: FilledButton.styleFrom(minimumSize: const Size(0, 46), padding: const EdgeInsets.symmetric(horizontal: 18), elevation: 4, shadowColor: Colors.black),
          onPressed: _newSheet,
          icon: const Icon(Icons.add_rounded, size: 20),
          label: const Text('New'),
        ),
      ),
    ]);
  }

  Widget _card(Map<String, dynamic> p) {
    final m = _meta(p);
    final kind = DesignKind.fromId('${p['kind']}');
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Expanded(
        child: GestureDetector(
          onTap: () => state.openDesign('${p['id']}'),
          onLongPress: () => _actions(p),
          child: Container(
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(color: Pro.surface, borderRadius: Pro.r12, border: Pro.hairlineBox),
            child: Stack(fit: StackFit.expand, children: [
              if (m?.image != null) Padding(padding: const EdgeInsets.all(6), child: RawImage(image: m!.image, fit: BoxFit.contain, filterQuality: FilterQuality.medium))
              else Center(child: Icon(_kindIcon(kind), color: Pro.text3, size: 28)),
              if ((m?.aspect ?? '').isNotEmpty) Positioned(top: 8, left: 8, child: ProBadge(m!.aspect)),
              if (kind == DesignKind.video && (m?.duration ?? 0) > 0) Positioned(bottom: 8, right: 8, child: ProBadge(clock(m!.duration), icon: Icons.play_arrow_rounded)),
            ]),
          ),
        ),
      ),
      const SizedBox(height: 8),
      Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${p['name']}', maxLines: 1, overflow: TextOverflow.ellipsis, style: Pro.bodyStrong.copyWith(fontSize: 13.5)),
            Text(_ago(p['updatedAt'] as String?), style: Pro.caption.copyWith(fontSize: 11.5)),
          ]),
        ),
        InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () => _actions(p),
          child: const Padding(padding: EdgeInsets.all(4), child: Icon(Icons.more_horiz_rounded, size: 18, color: Pro.text2)),
        ),
      ]),
    ]);
  }

  Future<void> _actions(Map<String, dynamic> p) async {
    final a = await showProSheet<String>(
      context,
      heightFactor: 0.45,
      builder: (c) => Column(mainAxisSize: MainAxisSize.min, children: [
        ProSheetHeader(title: '${p['name']}'),
        ListTile(leading: const Icon(Icons.open_in_new_rounded), title: const Text('Open'), onTap: () => Navigator.pop(c, 'open')),
        ListTile(leading: const Icon(Icons.sell_outlined), title: const Text('Manage tags / folder'), onTap: () => Navigator.pop(c, 'tags')),
        ListTile(leading: const Icon(Icons.ios_share_rounded), title: const Text('Download .chameleon.json'), onTap: () => Navigator.pop(c, 'export')),
        ListTile(leading: const Icon(Icons.delete_outline_rounded, color: Pro.red), title: const Text('Remove from this device', style: TextStyle(color: Pro.red)), onTap: () => Navigator.pop(c, 'delete')),
        const SizedBox(height: 12),
      ]),
    );
    if (!mounted || a == null) return;
    final id = '${p['id']}';
    switch (a) {
      case 'open':
        state.openDesign(id);
      case 'tags':
        final json = state.engine.loadDesign(id);
        if (json == null) return;
        final doc = Map<String, dynamic>.from(jsonDecode(json) as Map);
        await showTagsSheet(context, state, doc, (tags) {
          final open = state.session;
          if (open != null && open.document['id'] == id) {
            setProjectTags(open, tags);
            state.saveCurrent();
          } else {
            final s = state.engine.openDocument(json);
            setProjectTags(s, tags);
            state.engine.saveDesign(s.toJson());
            s.dispose();
          }
          _tagCache.remove(id);
          if (mounted) setState(() {});
        });
      case 'export':
        final json = state.engine.loadDesign(id);
        if (json == null) return;
        try {
          final where = await MediaService.saveJson(json, '${'${p['name']}'.replaceAll(RegExp(r'[^A-Za-z0-9_-]+'), '-')}.chameleon.json');
          if (mounted) proToast(context, 'Saved to $where');
        } on Object catch (e) {
          if (mounted) proToast(context, 'Could not save: $e');
        }
      case 'delete':
        if (await proConfirm(context, title: 'Remove project?', body: '“${p['name']}” will be removed from this device.', ok: 'Remove', destructive: true)) state.deleteDesign(id);
    }
  }
}

class _SyncIcon extends StatelessWidget {
  const _SyncIcon({required this.account, required this.onTap});
  final AccountService account;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: account,
        builder: (context, _) {
          final (icon, color, tip) = !account.signedIn
              ? (Icons.cloud_off_outlined, Pro.text2, 'On this phone')
              : switch (account.state) {
                  SyncState.syncing => (Icons.cloud_sync_outlined, Pro.accent, 'Syncing…'),
                  SyncState.error => (Icons.error_outline_rounded, Pro.red, 'Sync error'),
                  _ => (Icons.cloud_done_outlined, Pro.ok, 'Synced'),
                };
          return ProIconButton(key: const ValueKey('sync-pill'), icon: icon, color: color, tooltip: tip, onTap: onTap);
        },
      );
}
