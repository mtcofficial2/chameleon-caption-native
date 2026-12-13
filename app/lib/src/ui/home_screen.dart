import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_state.dart';
import 'wave3d_widgets.dart';
import '../engine/engine.dart';
import '../media.dart';
import '../phase2.dart';
import '../phase3.dart';
import 'phase2_widgets.dart';
import '../sync/account_service.dart';
import 'pro_widgets.dart';
import 'wave2_widgets.dart';
import 'theme.dart';
import 'post_import_sheet.dart';
import 'x_link_sheet.dart';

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
  /// Multi-select (bulk delete) in Recents: null when off, else the selected project ids.
  Set<String>? _sel;
  bool get selecting => _sel != null;
  void _toggleSel(String id) => setState(() {
        final s = _sel ?? <String>{};
        s.contains(id) ? s.remove(id) : s.add(id);
        _sel = s;
      });
  void _startSelect([String? id]) {
    HapticFeedback.selectionClick();
    setState(() => _sel = {if (id != null) id});
  }
  void _endSelect() => setState(() => _sel = null);
  Future<void> _bulkDelete() async {
    final ids = _sel?.toList() ?? const <String>[];
    if (ids.isEmpty) return;
    final n = ids.length;
    final ok = await proConfirm(context, title: 'Delete $n project${n == 1 ? '' : 's'}?', body: 'This cannot be undone.', ok: 'Delete', destructive: true);
    if (!ok || !mounted) return;
    state.deleteDesigns(ids);
    for (final id in ids) {
      _cache.remove(id);
      _tagCache.remove(id);
    }
    setState(() => _sel = null);
    proToast(context, 'Deleted $n project${n == 1 ? '' : 's'}');
  }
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
      }
      restoreWave2Assets(state.engine, s, doc);
      if (bg['type'] == 'video') {
        final p = state.engine.getPref('poster:${doc['id']}');
        if (p is String) s.setAsset('__video_frame', p);
      }
      final kind = DesignKind.fromId('${doc['kind']}');
      final aspect = kind == DesignKind.captionCard ? 'Card' : '${doc['canvas']['aspectRatio'] ?? ''}'.replaceAll('/', ':');
      final v = doc['video'] as Map?;
      var dur = 0.0;
      if (v != null && v['segments'] is List && (v['segments'] as List).isNotEmpty) {
        dur = (totalMs(segmentsOf(Map<String, dynamic>.from(v), null)) / 1000 / snapSpeed(v['playbackSpeed'])).clamp(0.0, 180.0);
      } else if (v != null) {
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

  Future<void> _fromLink() async {
    final r = await showPostImportSheet(context);
    if (r == null || !mounted) return;
    state.startFromPostImport(title: r.title, credit: r.creditJsonValue, imagePath: r.imagePath, quote: r.quote, clearHeadline: r.clearHeadline, tweet: r.tweet);
  }

  /// "From X / Tweet": a tweet with photos becomes a Blog-style photo card (tweet photo = main project photo, tweet text = headline,
  /// "Source: X (@handle)" credit, 8s Zoom In & Out video by default); without photos / in Tweet Box Overlay mode the tweet card is
  /// the quote image of a new photo card whose background you pick next.
  Future<void> _fromX() async {
    final r = await showXLinkSheet(context, outPath: () async => '${await postImageOutPath()}.png');
    if (r == null || !mounted) return;
    if (r.video != null) {
      state.startFromTweetVideo(r);
    } else if (r.mode == XCardMode.photoCard) {
      state.startFromPostImport(title: r.title, credit: r.credit, imagePath: r.imagePath, quote: r.quote, clearHeadline: r.clearHeadline, tweet: r.tweet);
    } else {
      state.startFromPostImport(title: '', credit: r.credit, quote: r.quote, clearHeadline: true, tweet: r.tweet);
    }
  }

  Future<void> _newSheet() => showProSheet(
        context,
        heightFactor: 0.78,
        builder: (c) => Column(mainAxisSize: MainAxisSize.min, children: [
          const ProSheetHeader(title: 'New project'),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
            child: Column(children: [
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: ProCard(
                  key: const ValueKey('new-from-link'),
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
                  onTap: () {
                    Navigator.pop(c);
                    _fromLink();
                  },
                  child: const Row(children: [
                    Icon(Icons.link_rounded, color: Pro.text2, size: 22),
                    SizedBox(width: 14),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text('From Link / Blog', style: Pro.bodyStrong),
                        Text('Any blog, news or social post · title + source credit', style: Pro.caption),
                      ]),
                    ),
                    Icon(Icons.chevron_right_rounded, color: Pro.text3),
                  ]),
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: ProCard(
                  key: const ValueKey('new-from-x'),
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
                  onTap: () {
                    Navigator.pop(c);
                    _fromX();
                  },
                  child: const Row(children: [
                    Icon(Icons.alternate_email_rounded, color: Pro.text2, size: 22),
                    SizedBox(width: 14),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text('From X / Tweet', style: Pro.bodyStrong),
                        Text('Tweet photo works like a blog post · text + credit', style: Pro.caption),
                      ]),
                    ),
                    Icon(Icons.chevron_right_rounded, color: Pro.text3),
                  ]),
                ),
              ),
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
    final projects = sortedFor(state, 'project', all
        .where((p) => _q.isEmpty || '${p['name']}'.toLowerCase().contains(_q.toLowerCase()))
        .where((p) => matchesTag(_tagsOf(p), _tag)));
    return PopScope(
      canPop: !selecting,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && selecting) _endSelect();
      },
      child: Stack(children: [
      CustomScrollView(slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
          sliver: SliverList.list(children: [
            Row(children: [
              const ChameleonMark(size: 34),
              const SizedBox(width: 10),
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
            const SizedBox(height: 10),
            ProCard(
              key: const ValueKey('new-carousel'),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              onTap: () {
                HapticFeedback.lightImpact();
                state.startCarousel();
              },
              child: const Row(children: [
                Icon(Icons.view_carousel_outlined, size: 22, color: Pro.text2),
                SizedBox(width: 12),
                Expanded(child: Text('New Carousel', style: Pro.bodyStrong)),
                Text('2–10 slides · one look', style: Pro.caption),
              ]),
            ),
            const SizedBox(height: 12),
            Row(children: [
              const Expanded(child: Text('RECENT', style: Pro.eyebrow)),
              SortMenuButton(state: state, kind: 'project'),
              if (projects.isNotEmpty)
                TextButton(
                  key: const ValueKey('select-projects'),
                  style: TextButton.styleFrom(minimumSize: const Size(0, 30), padding: const EdgeInsets.symmetric(horizontal: 10)),
                  onPressed: selecting ? _endSelect : () => _startSelect(),
                  child: Text(selecting ? 'Done' : 'Select'),
                ),
            ]),
            const SizedBox(height: 6),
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
      if (selecting)
        Positioned(left: 12, right: 12, bottom: 12, child: _selectionBar(projects))
      else
      Positioned(
        right: 20,
        bottom: 20,
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          FilledButton.tonalIcon(
            key: const ValueKey('from-link'),
            style: FilledButton.styleFrom(minimumSize: const Size(0, 46), padding: const EdgeInsets.symmetric(horizontal: 16), elevation: 4, shadowColor: Colors.black),
            onPressed: _fromLink,
            icon: const Icon(Icons.link_rounded, size: 20),
            label: const Text('From Link / Blog'),
          ),
          const SizedBox(width: 10),
          FilledButton.icon(
          key: const ValueKey('new-project'),
          style: FilledButton.styleFrom(minimumSize: const Size(0, 46), padding: const EdgeInsets.symmetric(horizontal: 18), elevation: 4, shadowColor: Colors.black),
          onPressed: _newSheet,
          icon: const Icon(Icons.add_rounded, size: 20),
          label: const Text('New'),
        ),
        ]),
      ),
    ]),
    );
  }

  Widget _selectionBar(List<Map<String, dynamic>> projects) {
    final sel = _sel ?? const <String>{};
    final allIds = {for (final p in projects) '${p['id']}'};
    final allOn = allIds.isNotEmpty && allIds.every(sel.contains);
    return Material(
      key: const ValueKey('selection-bar'),
      color: Pro.surface,
      elevation: 8,
      shadowColor: Colors.black,
      shape: RoundedRectangleBorder(borderRadius: Pro.r12, side: Pro.hairline),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        child: Row(children: [
          IconButton(key: const ValueKey('select-cancel'), tooltip: 'Cancel', visualDensity: VisualDensity.compact, constraints: const BoxConstraints.tightFor(width: 36, height: 36), padding: EdgeInsets.zero, onPressed: _endSelect, icon: const Icon(Icons.close_rounded, size: 20)),
          Expanded(child: Text('${sel.length} selected', key: const ValueKey('selected-count'), maxLines: 1, overflow: TextOverflow.ellipsis, style: Pro.bodyStrong)),
          TextButton(
            key: const ValueKey('select-all'),
            style: TextButton.styleFrom(minimumSize: const Size(0, 36), padding: const EdgeInsets.symmetric(horizontal: 8), tapTargetSize: MaterialTapTargetSize.shrinkWrap),
            onPressed: () => setState(() => _sel = allOn ? <String>{} : {...allIds}),
            child: Text(allOn ? 'Deselect all' : 'Select all'),
          ),
          const SizedBox(width: 4),
          FilledButton(
            key: const ValueKey('bulk-delete'),
            style: FilledButton.styleFrom(backgroundColor: Pro.red, minimumSize: const Size(0, 36), padding: const EdgeInsets.symmetric(horizontal: 12), tapTargetSize: MaterialTapTargetSize.shrinkWrap),
            onPressed: sel.isEmpty ? null : _bulkDelete,
            child: Text('Delete (${sel.length})'),
          ),
        ]),
      ),
    );
  }

  Widget _card(Map<String, dynamic> p) {
    final m = _meta(p);
    final kind = DesignKind.fromId('${p['kind']}');
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Expanded(
        child: GestureDetector(
          key: ValueKey('project-${p['id']}'),
          onTap: () => selecting ? _toggleSel('${p['id']}') : state.openDesign('${p['id']}'),
          onLongPress: () => selecting ? _toggleSel('${p['id']}') : _startSelect('${p['id']}'),
          child: Container(
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              color: Pro.surface,
              borderRadius: Pro.r12,
              border: (_sel?.contains('${p['id']}') ?? false) ? Border.all(color: const Color(0xFF4F8CFF), width: 2) : Pro.hairlineBox,
            ),
            child: Stack(fit: StackFit.expand, children: [
              if (m?.image != null) Padding(padding: const EdgeInsets.all(6), child: RawImage(image: m!.image, fit: BoxFit.contain, filterQuality: FilterQuality.medium))
              else Center(child: Icon(_kindIcon(kind), color: Pro.text3, size: 28)),
              if ((m?.aspect ?? '').isNotEmpty) Positioned(top: 8, left: 8, child: ProBadge(m!.aspect)),
              if (!selecting) Positioned(top: 0, right: 0, child: PinButton(state: state, kind: 'project', id: '${p['id']}', size: 18)),
              if (kind == DesignKind.video && (m?.duration ?? 0) > 0) Positioned(bottom: 8, right: 8, child: ProBadge(clock(m!.duration), icon: Icons.play_arrow_rounded)),
              if (selecting)
                Positioned(
                  top: 8,
                  right: 8,
                  child: Container(
                    key: ValueKey('check-${p['id']}'),
                    width: 24,
                    height: 24,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: (_sel?.contains('${p['id']}') ?? false) ? const Color(0xFF4F8CFF) : const Color(0x99000000),
                      border: Border.all(color: Colors.white, width: 1.5),
                    ),
                    child: (_sel?.contains('${p['id']}') ?? false) ? const Icon(Icons.check_rounded, size: 16, color: Colors.white) : null,
                  ),
                ),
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
        ListTile(key: const ValueKey('action-duplicate'), leading: const Icon(Icons.copy_all_rounded), title: const Text('Duplicate'), onTap: () => Navigator.pop(c, 'duplicate')),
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
      case 'duplicate':
        final copy = state.duplicateDesign(id);
        if (mounted) proToast(context, copy == null ? 'Could not duplicate' : 'Duplicated “${p['name']}”');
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


/// The Chameleon Studio app mark (lime-to-cyan "C" chameleon) shown in the Home header.
class ChameleonMark extends StatelessWidget {
  const ChameleonMark({super.key, this.size = 34});
  static const asset = 'assets/branding/chameleon_mark.png';
  final double size;

  @override
  Widget build(BuildContext context) => Semantics(
        label: 'Chameleon Studio',
        image: true,
        child: ClipRRect(
          key: const ValueKey('brand-mark'),
          borderRadius: BorderRadius.circular(size * 0.26),
          child: Image.asset(
            asset,
            width: size,
            height: size,
            fit: BoxFit.cover,
            cacheWidth: 192,
            filterQuality: FilterQuality.high,
            errorBuilder: (_, __, ___) => SizedBox(width: size, height: size, child: const ColoredBox(color: Colors.black)),
          ),
        ),
      );
}
