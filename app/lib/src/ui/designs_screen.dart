import 'package:flutter/material.dart';

import '../app_state.dart';
import '../engine/engine.dart';

class DesignsScreen extends StatelessWidget {
  const DesignsScreen({super.key, required this.state});
  final AppState state;
  @override
  Widget build(BuildContext context) {
    final designs = state.engine.listDesigns();
    if (designs.isEmpty) return const Center(child: Text('Your saved designs appear here.'));
    return ListView(padding: const EdgeInsets.symmetric(vertical: 8), children: [
      Padding(padding: const EdgeInsets.all(16), child: Text('Designs (${designs.length})', style: Theme.of(context).textTheme.titleLarge)),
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
      trailing: IconButton(
        tooltip: 'Delete',
        icon: const Icon(Icons.delete_outline),
        onPressed: () async {
          final ok = await showDialog<bool>(
            context: context,
            builder: (c) => AlertDialog(
              title: const Text('Delete design?'),
              content: Text('"${design['name']}" will be removed from this phone.'),
              actions: [
                TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
                FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Delete')),
              ],
            ),
          );
          if (ok == true) state.deleteDesign(id);
        },
      ),
    );
  }
}
