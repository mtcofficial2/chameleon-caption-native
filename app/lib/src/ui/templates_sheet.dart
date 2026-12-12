import 'dart:convert';

import 'package:flutter/material.dart';

import '../app_state.dart';
import '../engine/engine.dart';

/// One Templates flow for all three formats. "Save as template" is enabled for text cards,
/// photo graphics and video posts; applying keeps the clip, trim, photo and headline.
Future<void> showTemplatesSheet(BuildContext context, AppState state, EditorSession session, VoidCallback onChanged) {
  return showModalBottomSheet(
    context: context,
    showDragHandle: true,
    builder: (context) {
      final all = state.engine.listTemplates();
      return ListView(shrinkWrap: true, padding: const EdgeInsets.all(16), children: [
        FilledButton.icon(
          key: const ValueKey('save-template'),
          icon: const Icon(Icons.bookmark_add_outlined),
          label: const Text('Save as template'),
          onPressed: () {
            state.engine.saveTemplate(session.makeTemplate('${session.document['name']} look'));
            Navigator.pop(context);
          },
        ),
        const SizedBox(height: 12),
        for (final k in DesignKind.values) ...[
          Text(k.label, style: Theme.of(context).textTheme.titleSmall),
          for (final t in all.where((t) => t['kind'] == k.id))
            ListTile(
              title: Text('${t['name']}'),
              onTap: () {
                session.applyTemplate(jsonEncode(t));
                onChanged();
                Navigator.pop(context);
              },
            ),
          if (!all.any((t) => t['kind'] == k.id)) const Padding(padding: EdgeInsets.all(8), child: Text('No templates yet')),
        ],
      ]);
    },
  );
}
