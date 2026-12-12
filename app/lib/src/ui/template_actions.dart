import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_state.dart';

/// Rename / Duplicate / Delete for a saved template (web: +page.svelte and Inspector.svelte template rows).
Future<void> showTemplateActions(BuildContext context, AppState state, Map<String, dynamic> tpl, {VoidCallback? onChanged}) async {
  final action = await showModalBottomSheet<String>(
    context: context,
    showDragHandle: true,
    builder: (c) => SafeArea(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        ListTile(title: Text('${tpl['name']}', style: const TextStyle(fontWeight: FontWeight.w700))),
        ListTile(leading: const Icon(Icons.edit_outlined), title: const Text('Rename'), onTap: () => Navigator.pop(c, 'rename')),
        ListTile(leading: const Icon(Icons.copy_all_outlined), title: const Text('Duplicate'), onTap: () => Navigator.pop(c, 'duplicate')),
        ListTile(leading: const Icon(Icons.delete_outline), title: const Text('Delete'), onTap: () => Navigator.pop(c, 'delete')),
      ]),
    ),
  );
  if (action == null || !context.mounted) return;
  final id = '${tpl['id']}';
  switch (action) {
    case 'rename':
      final ctl = TextEditingController(text: '${tpl['name']}');
      final name = await showDialog<String>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('Rename template'),
          content: TextField(controller: ctl, autofocus: true, maxLength: 40, decoration: const InputDecoration(labelText: 'Name')),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(c, ctl.text.trim()), child: const Text('Save')),
          ],
        ),
      );
      if (name != null && name.isNotEmpty) state.renameTemplate(id, name);
    case 'duplicate':
      state.duplicateTemplate(id);
      HapticFeedback.selectionClick();
    case 'delete':
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('Delete template?'),
          content: Text('"${tpl['name']}" will be removed from ${state.signedIn ? 'your account and this device' : 'this device'}.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Delete')),
          ],
        ),
      );
      if (ok == true) {
        HapticFeedback.mediumImpact();
        state.deleteTemplate(id);
      }
  }
  onChanged?.call();
}
