import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_state.dart';
import '../engine/engine.dart';
import '../universal_templates.dart';
import 'template_actions.dart';

/// One Templates flow for every format. v2.1.9: every template (built-in or saved) is Photo & Video - applying one to the open
/// project (photo, video or text card) keeps that project's photo / clip / trim / audio / headline and takes the template's design.
Future<void> showTemplatesSheet(BuildContext context, AppState state, EditorSession session, VoidCallback onChanged) {
  return showModalBottomSheet(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (context) {
      final saved = state.engine.listTemplates();
      final builtIn = starterTemplates(state.engine);
      void apply(Map<String, dynamic> t) {
        HapticFeedback.selectionClick();
        session.applyTemplate(jsonEncode(t));
        onChanged();
        Navigator.pop(context);
      }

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
        const SizedBox(height: 8),
        const Text('Every template works with photos and videos - your media stays, the design is applied.', key: ValueKey('sheet-universal-note'), style: TextStyle(fontSize: 12)),
        const SizedBox(height: 12),
        Text('Built-in', style: Theme.of(context).textTheme.titleSmall),
        for (final t in builtIn)
          ListTile(
            key: ValueKey('sheet-${t['id']}'),
            title: Text('${t['name']}'),
            subtitle: const Text(universalBadge),
            onTap: () => apply(t),
          ),
        const SizedBox(height: 8),
        Text('Saved', style: Theme.of(context).textTheme.titleSmall),
        for (final t in saved)
          ListTile(
            key: ValueKey('sheet-${t['id']}'),
            title: Text('${t['name']}'),
            subtitle: const Text(universalBadge),
            trailing: IconButton(tooltip: 'Template options', icon: const Icon(Icons.more_vert), onPressed: () async {
              await showTemplateActions(context, state, t);
              if (context.mounted) Navigator.pop(context);
            }),
            onTap: () => apply(t),
          ),
        if (saved.isEmpty) const Padding(padding: EdgeInsets.all(8), child: Text('No saved templates yet')),
      ]);
    },
  );
}
