import 'package:flutter/material.dart';

import '../app_state.dart';
import '../engine/engine.dart';
import 'wave3d_widgets.dart';

class DesignsScreen extends StatelessWidget {
  const DesignsScreen({super.key, required this.state});
  final AppState state;
  @override
  Widget build(BuildContext context) {
    final designs = sortedFor(state, 'project', state.engine.listDesigns());
    if (designs.isEmpty) return const Center(child: Text('Your saved designs appear here.'));
    return ListView(padding: const EdgeInsets.symmetric(vertical: 8), children: [
      Padding(
          padding: const EdgeInsets.all(16),
          child: Row(children: [
            Expanded(child: Text('Designs (${designs.length})', style: Theme.of(context).textTheme.titleLarge)),
            SortMenuButton(state: state, kind: 'project'),
            IconButton(key: const ValueKey('designs-trash'), tooltip: 'Recently Deleted', icon: const Icon(Icons.restore_from_trash_outlined), onPressed: () => openTrash(context, state)),
          ])),
      for (final d in designs) DesignTile(state: state, design: d),
    ]);
  }
}

class DesignTile extends StatelessWidget {
  const DesignTile({super.key, required this.state, required this.design});
  final AppState state;
  final Map<String, dynamic> design;
  @override
  Widget build(BuildContext context) {
    final kind = DesignKind.fromId('${design['kind']}');
    final id = '${design['id']}';
    return ListTile(
      leading: Icon(kind == DesignKind.video ? Icons.movie_outlined : kind == DesignKind.photoGraphic ? Icons.image_outlined : Icons.title),
      title: Text('${design['name']}'),
      subtitle: Text(kind.label),
      onTap: () => state.openDesign(id),
      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
        PinButton(state: state, kind: 'project', id: id),
        IconButton(
        tooltip: 'Delete',
        icon: const Icon(Icons.delete_outline),
        onPressed: () async {
          final ok = await showDialog<bool>(
            context: context,
            builder: (c) => AlertDialog(
              title: const Text('Delete design?'),
              content: Text('"${design['name']}" moves to Recently Deleted for 30 days.'),
              actions: [
                TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
                FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Delete')),
              ],
            ),
          );
          if (ok == true) state.deleteDesign(id);
        },
      ),
      ]),
    );
  }
}
