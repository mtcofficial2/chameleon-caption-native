import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_state.dart';
import '../media.dart';
import '../universal_templates.dart';

/// Rename / Duplicate / Delete for a saved template (web: +page.svelte and Inspector.svelte template rows).
Future<void> showTemplateActions(BuildContext context, AppState state, Map<String, dynamic> tpl, {VoidCallback? onChanged}) async {
  final action = await showModalBottomSheet<String>(
    context: context,
    showDragHandle: true,
    builder: (c) => SafeArea(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        ListTile(title: Text('${tpl['name']}', style: const TextStyle(fontWeight: FontWeight.w700))),
        ListTile(key: const ValueKey('tpl-use-photo'), leading: const Icon(Icons.photo_outlined), title: const Text('Use with Photo'), onTap: () => Navigator.pop(c, 'use-photo')),
        ListTile(key: const ValueKey('tpl-use-video'), leading: const Icon(Icons.movie_creation_outlined), title: const Text('Use with Video'), onTap: () => Navigator.pop(c, 'use-video')),
        ListTile(key: const ValueKey('tpl-use-blank'), leading: const Icon(Icons.crop_portrait_rounded), title: const Text('Start blank (card only)'), onTap: () => Navigator.pop(c, 'use-blank')),
        ListTile(
            key: const ValueKey('tpl-pin'),
            leading: Icon(state.pins.isPinned('template', '${tpl['id']}') ? Icons.push_pin : Icons.push_pin_outlined),
            title: Text(state.pins.isPinned('template', '${tpl['id']}') ? 'Unpin' : 'Pin to top'),
            onTap: () => Navigator.pop(c, 'pin')),
        ListTile(leading: const Icon(Icons.copy_all_outlined), title: const Text('Duplicate'), onTap: () => Navigator.pop(c, 'duplicate')),
        ListTile(leading: const Icon(Icons.edit_outlined), title: const Text('Rename'), onTap: () => Navigator.pop(c, 'rename')),
        ListTile(leading: const Icon(Icons.ios_share_rounded), title: const Text('Export .chameleon.json'), onTap: () => Navigator.pop(c, 'export')),
        ListTile(leading: const Icon(Icons.delete_outline), title: const Text('Delete'), onTap: () => Navigator.pop(c, 'delete')),
      ]),
    ),
  );
  if (action == null || !context.mounted) return;
  final id = '${tpl['id']}';
  switch (action) {
    case 'use-photo':
      state.startFromTemplateAs(tpl, TemplateStart.photo);
    case 'use-video':
      state.startFromTemplateAs(tpl, TemplateStart.video);
    case 'use-blank':
      state.startFromTemplateAs(tpl, TemplateStart.blank);
    case 'export':
      final messenger = ScaffoldMessenger.of(context);
      try {
        final where = await MediaService.saveJson(jsonEncode(tpl), '${'${tpl['name']}'.replaceAll(RegExp(r'[^A-Za-z0-9_-]+'), '-')}.chameleon.json');
        messenger.showSnackBar(SnackBar(content: Text('Saved to $where')));
      } on Object catch (e) {
        messenger.showSnackBar(SnackBar(content: Text('Could not save: $e')));
      }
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
    case 'pin':
      state.pins.toggle('template', id);
      state.refresh();
      onChanged?.call();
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

/// Tapping any template (built-in or saved) offers the same three ways to start - every template is Photo & Video.
Future<void> showTemplateStartSheet(BuildContext context, AppState state, Map<String, dynamic> tpl) async {
  final mode = await showModalBottomSheet<TemplateStart>(
    context: context,
    showDragHandle: true,
    builder: (c) => SafeArea(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        ListTile(title: Text('${tpl['name']}', style: const TextStyle(fontWeight: FontWeight.w700)), subtitle: const Text(universalBadge, key: ValueKey('start-sheet-universal'))),
        ListTile(
          key: const ValueKey('tpl-start-photo'),
          leading: const Icon(Icons.photo_outlined),
          title: const Text('Use with Photo'),
          subtitle: const Text('Pick a photo · export as an 8 s Zoom In & Out video or a lossless PNG'),
          onTap: () => Navigator.pop(c, TemplateStart.photo),
        ),
        ListTile(
          key: const ValueKey('tpl-start-video'),
          leading: const Icon(Icons.movie_creation_outlined),
          title: const Text('Use with Video'),
          subtitle: const Text('Pick a video clip · the template\'s full design on your video'),
          onTap: () => Navigator.pop(c, TemplateStart.video),
        ),
        ListTile(
          key: const ValueKey('tpl-start-blank'),
          leading: const Icon(Icons.crop_portrait_rounded),
          title: const Text('Start blank (card only)'),
          subtitle: const Text('Edit the text first, add a photo or a video later in the editor'),
          onTap: () => Navigator.pop(c, TemplateStart.blank),
        ),
      ]),
    ),
  );
  if (mode == null || !context.mounted) return;
  state.startFromTemplateAs(tpl, mode);
}
