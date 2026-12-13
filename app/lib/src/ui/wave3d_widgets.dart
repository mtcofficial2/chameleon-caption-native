// v2.2.3 Wave 3D UI: Recently Deleted, Version history, Storage manager, intro / outro stingers, sort menu + pin button.
import 'package:flutter/material.dart';

import '../app_state.dart';
import '../engine/engine.dart';
import '../wave2.dart';
import '../wave3d.dart';

String _ago(int ms) {
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  String two(int v) => v.toString().padLeft(2, '0');
  return '${d.year}-${two(d.month)}-${two(d.day)} ${two(d.hour)}:${two(d.minute)}';
}

void _toast(BuildContext context, String m) => ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(m)));

/// Sort chip menu (Newest / Name / Type) for 'project' or 'template' lists.
class SortMenuButton extends StatelessWidget {
  const SortMenuButton({super.key, required this.state, required this.kind});
  final AppState state;
  final String kind;
  @override
  Widget build(BuildContext context) {
    final cur = state.pins.sort(kind);
    return PopupMenuButton<ItemSort>(
      key: ValueKey('sort-$kind'),
      tooltip: 'Sort',
      initialValue: cur,
      onSelected: (s) {
        state.pins.setSort(kind, s);
        state.refresh();
      },
      itemBuilder: (_) => [for (final s in ItemSort.values) PopupMenuItem(key: ValueKey('sort-$kind-${s.name}'), value: s, child: Text(s.label))],
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: Row(mainAxisSize: MainAxisSize.min, children: [const Icon(Icons.sort_rounded, size: 18), const SizedBox(width: 4), Text(cur.label, style: const TextStyle(fontSize: 13))]),
      ),
    );
  }
}

/// Star / pin toggle for a project or template.
class PinButton extends StatelessWidget {
  const PinButton({super.key, required this.state, required this.kind, required this.id, this.size = 20});
  final AppState state;
  final String kind, id;
  final double size;
  @override
  Widget build(BuildContext context) {
    final on = state.pins.isPinned(kind, id);
    return IconButton(
      key: ValueKey('pin-$kind-$id'),
      tooltip: on ? 'Unpin' : 'Pin to top',
      visualDensity: VisualDensity.compact,
      iconSize: size,
      icon: Icon(on ? Icons.push_pin : Icons.push_pin_outlined, color: on ? const Color(0xFFFACC15) : null),
      onPressed: () {
        state.pins.toggle(kind, id);
        state.refresh();
      },
    );
  }
}

/// Sorted (pinned first) projects / templates for [kind] using the saved sort choice.
List<Map<String, dynamic>> sortedFor(AppState state, String kind, Iterable<Map<String, dynamic>> items) => sortItems(items, state.pins.sort(kind), state.pins.pinned(kind));

// ------------------------------------------------------------------------------------------------ Trash
Future<void> openTrash(BuildContext context, AppState state) => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => TrashScreen(state: state)));

class TrashScreen extends StatefulWidget {
  const TrashScreen({super.key, required this.state});
  final AppState state;
  @override
  State<TrashScreen> createState() => _TrashScreenState();
}

class _TrashScreenState extends State<TrashScreen> {
  @override
  Widget build(BuildContext context) {
    final items = widget.state.trash.list();
    final now = DateTime.now().millisecondsSinceEpoch;
    return Scaffold(
      appBar: AppBar(title: const Text('Recently Deleted'), actions: [
        if (items.isNotEmpty)
          TextButton(
            key: const ValueKey('empty-trash'),
            onPressed: () async {
              final ok = await showDialog<bool>(
                  context: context,
                  builder: (c) => AlertDialog(title: const Text('Empty Trash?'), content: const Text('Everything here will be deleted for good.'), actions: [
                        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
                        FilledButton(key: const ValueKey('confirm-empty-trash'), onPressed: () => Navigator.pop(c, true), child: const Text('Empty')),
                      ]));
              if (ok == true) setState(widget.state.emptyTrash);
            },
            child: const Text('Empty Trash'),
          ),
      ]),
      body: items.isEmpty
          ? const Center(child: Padding(padding: EdgeInsets.all(24), child: Text('Deleted projects and templates stay here for 30 days.', textAlign: TextAlign.center)))
          : ListView(children: [
              const Padding(padding: EdgeInsets.fromLTRB(16, 12, 16, 4), child: Text('Items are deleted for good 30 days after you delete them.', style: TextStyle(fontSize: 12))),
              for (final it in items)
                ListTile(
                  key: ValueKey('trash-${it.key}'),
                  leading: Icon(it.kind == 'template' ? Icons.dashboard_customize_outlined : Icons.description_outlined),
                  title: Text(it.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                  subtitle: Text('${it.subtitle} · ${it.daysLeft(now)} days left'),
                  trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                    TextButton(
                      key: ValueKey('restore-${it.key}'),
                      onPressed: () {
                        final err = widget.state.restoreFromTrash(it.key);
                        setState(() {});
                        _toast(context, err ?? 'Restored “${it.name}”');
                      },
                      child: const Text('Restore'),
                    ),
                    IconButton(
                      key: ValueKey('purge-${it.key}'),
                      tooltip: 'Delete permanently',
                      icon: const Icon(Icons.delete_forever_outlined),
                      onPressed: () => setState(() => widget.state.deleteFromTrash(it.key)),
                    ),
                  ]),
                ),
            ]),
    );
  }
}

// ------------------------------------------------------------------------------------------------ Version history
Future<void> showVersionHistory(BuildContext context, AppState state, EditorSession ss) => showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => VersionHistorySheet(state: state, session: ss),
    );

class VersionHistorySheet extends StatefulWidget {
  const VersionHistorySheet({super.key, required this.state, required this.session});
  final AppState state;
  final EditorSession session;
  @override
  State<VersionHistorySheet> createState() => _VersionHistorySheetState();
}

class _VersionHistorySheetState extends State<VersionHistorySheet> {
  final _label = TextEditingController();
  String get _id => '${widget.session.document['id']}';

  @override
  void dispose() {
    _label.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final v = widget.state.versions;
    final snaps = v.list(_id);
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + MediaQuery.of(context).viewInsets.bottom),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Text('Version history', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
          const SizedBox(height: 8),
          Row(children: [
            Expanded(child: TextField(key: const ValueKey('snapshot-label'), controller: _label, decoration: InputDecoration(isDense: true, hintText: v.nextLabel(_id)))),
            const SizedBox(width: 8),
            FilledButton(
              key: const ValueKey('save-snapshot'),
              onPressed: () {
                widget.state.saveCurrent();
                v.save(_id, Map<String, dynamic>.from(widget.session.document), label: _label.text, tweet: widget.state.xTweets.load(_id)?.toJson());
                _label.clear();
                setState(() {});
                _toast(context, 'Snapshot saved');
              },
              child: const Text('Save snapshot'),
            ),
          ]),
          const SizedBox(height: 8),
          if (snaps.isEmpty) const Padding(padding: EdgeInsets.all(16), child: Text('No restore points yet. Save a snapshot to come back to this exact design later.', textAlign: TextAlign.center)),
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.5),
            child: ListView(shrinkWrap: true, children: [
              for (final s in snaps)
                ListTile(
                  key: ValueKey('snapshot-${s.id}'),
                  title: Text(s.label),
                  subtitle: Text(_ago(s.createdAtMs)),
                  trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                    TextButton(
                      key: ValueKey('restore-snapshot-${s.id}'),
                      onPressed: () {
                        restoreSnapshotInto(widget.session, s);
                        widget.state.saveCurrent();
                        widget.state.refresh();
                        Navigator.of(context).maybePop();
                        _toast(context, 'Restored “${s.label}” · Undo to go back');
                      },
                      child: const Text('Restore'),
                    ),
                    IconButton(
                      key: ValueKey('delete-snapshot-${s.id}'),
                      tooltip: 'Delete snapshot',
                      icon: const Icon(Icons.delete_outline),
                      onPressed: () => setState(() => v.delete(_id, s.id)),
                    ),
                  ]),
                ),
            ]),
          ),
        ]),
      ),
    );
  }
}

// ------------------------------------------------------------------------------------------------ Storage manager
Future<void> openStorageManager(BuildContext context, AppState state) => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => StorageManagerScreen(state: state)));

class StorageManagerScreen extends StatefulWidget {
  const StorageManagerScreen({super.key, required this.state, this.roots});
  final AppState state;
  final StorageRoots? roots;
  @override
  State<StorageManagerScreen> createState() => _StorageManagerScreenState();
}

class _StorageManagerScreenState extends State<StorageManagerScreen> {
  StorageManager? _m;
  StorageReport? _r;
  String? _last;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final roots = widget.roots ?? await StorageRoots.resolve();
    final m = StorageManager(roots);
    final r = m.scan();
    if (mounted) setState(() => (_m = m, _r = r));
  }

  void _did(String what, int freed) {
    setState(() {
      _last = '$what · reclaimed ${formatBytes(freed)}';
      _r = _m?.scan();
    });
  }

  @override
  Widget build(BuildContext context) {
    final r = _r, m = _m;
    return Scaffold(
      appBar: AppBar(title: const Text('Storage manager')),
      body: r == null || m == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(padding: const EdgeInsets.all(16), children: [
              Text('Chameleon uses ${formatBytes(r.total)} on this phone', key: const ValueKey('storage-total'), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
              const SizedBox(height: 12),
              for (final c in StorageCategory.values)
                ListTile(
                  key: ValueKey('storage-${c.name}'),
                  contentPadding: EdgeInsets.zero,
                  title: Text(c.label),
                  subtitle: Text('${r.files[c]} files'),
                  trailing: Text(formatBytes(r.bytes[c] ?? 0), style: const TextStyle(fontWeight: FontWeight.w600)),
                ),
              if (_last != null) Padding(padding: const EdgeInsets.symmetric(vertical: 8), child: Text(_last!, key: const ValueKey('storage-last'))),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                key: const ValueKey('clear-caches'),
                icon: const Icon(Icons.cleaning_services_outlined),
                label: const Text('Clear temp & caches'),
                onPressed: () => _did('Temp & caches cleared', m.clearCaches()),
              ),
              OutlinedButton.icon(
                key: const ValueKey('storage-empty-trash'),
                icon: const Icon(Icons.delete_sweep_outlined),
                label: const Text('Empty Trash'),
                onPressed: () {
                  final before = m.scan().bytes[StorageCategory.projects] ?? 0;
                  widget.state.emptyTrash();
                  final after = m.scan().bytes[StorageCategory.projects] ?? 0;
                  _did('Trash emptied', before - after < 0 ? 0 : before - after);
                },
              ),
              OutlinedButton.icon(
                key: const ValueKey('clean-orphans'),
                icon: const Icon(Icons.image_not_supported_outlined),
                label: const Text('Clean orphaned media'),
                onPressed: () {
                  final refs = referenceCorpus(widget.state.engine, trash: widget.state.trash, versions: widget.state.versions, tweetsDir: widget.state.xTweets.directory, projectPrefKeys: projectPrefKeys);
                  _did('Orphaned media removed', m.cleanOrphans(refs));
                },
              ),
              const SizedBox(height: 8),
              const Text('Cleanup never touches your projects, templates, Trash or media any of them use.', style: TextStyle(fontSize: 12)),
            ]),
    );
  }
}

// ------------------------------------------------------------------------------------------------ Stingers
Future<void> showStingerSheet(BuildContext context, AppState state, EditorSession ss) => showModalBottomSheet<void>(context: context, isScrollControlled: true, builder: (_) => StingerSheet(state: state, session: ss));

class StingerSheet extends StatefulWidget {
  const StingerSheet({super.key, required this.state, required this.session});
  final AppState state;
  final EditorSession session;
  @override
  State<StingerSheet> createState() => _StingerSheetState();
}

class _StingerSheetState extends State<StingerSheet> {
  late StingerConfig _c = StingerConfig.of(widget.state.engine, _id);
  late final _title = TextEditingController(text: _c.title), _tag = TextEditingController(text: _c.tagline);
  String get _id => '${widget.session.document['id']}';

  void _set(StingerConfig c) {
    setState(() => _c = c);
    c.save(widget.state.engine, _id);
  }

  @override
  void dispose() {
    _title.dispose();
    _tag.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final brand = stingerBrand(widget.session.document, _c);
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + MediaQuery.of(context).viewInsets.bottom),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Text('Intro / outro stingers', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
          const Text('A branded card faded and zoomed in at the start and / or end of the MP4 (video and photo → video exports).', style: TextStyle(fontSize: 12)),
          SwitchListTile(key: const ValueKey('stinger-intro'), contentPadding: EdgeInsets.zero, title: const Text('Intro stinger'), value: _c.intro, onChanged: (v) => _set(_c.copyWith(intro: v))),
          SwitchListTile(key: const ValueKey('stinger-outro'), contentPadding: EdgeInsets.zero, title: const Text('Outro stinger'), value: _c.outro, onChanged: (v) => _set(_c.copyWith(outro: v))),
          Wrap(spacing: 8, children: [
            for (final d in StingerConfig.durations)
              ChoiceChip(key: ValueKey('stinger-$d'), label: Text('${d.toStringAsFixed(1)} s'), selected: _c.seconds == d, onSelected: (_) => _set(_c.copyWith(seconds: d))),
          ]),
          TextField(key: const ValueKey('stinger-title'), controller: _title, decoration: InputDecoration(labelText: 'Brand name', hintText: brand.title), onChanged: (v) => _set(_c.copyWith(title: v))),
          TextField(
              key: const ValueKey('stinger-tagline'),
              controller: _tag,
              decoration: InputDecoration(labelText: 'Line under it', hintText: brand.subtitle.isEmpty ? 'Follow @handle' : brand.subtitle),
              onChanged: (v) => _set(_c.copyWith(tagline: v))),
        ]),
      ),
    );
  }
}
