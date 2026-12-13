import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_state.dart';
import '../engine/engine.dart';
import '../media.dart';
import '../wave2c.dart';

/// Rename / Duplicate / Delete for a saved template (web: +page.svelte and Inspector.svelte template rows).
Future<void> showTemplateActions(BuildContext context, AppState state, Map<String, dynamic> tpl, {VoidCallback? onChanged}) async {
  final action = await showModalBottomSheet<String>(
    context: context,
    showDragHandle: true,
    builder: (c) => SafeArea(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        ListTile(title: Text('${tpl['name']}', style: const TextStyle(fontWeight: FontWeight.w700))),
        ListTile(leading: const Icon(Icons.play_arrow_rounded), title: const Text('Use'), onTap: () => Navigator.pop(c, 'use')),
        if (tpl['kind'] != 'video') ...[
          ListTile(key: const ValueKey('tpl-use-video'), leading: const Icon(Icons.movie_creation_outlined), title: Text('Use as Video (${templateMotion(tpl).summary})'), onTap: () => Navigator.pop(c, 'use-video')),
          ListTile(key: const ValueKey('tpl-convert-video'), leading: const Icon(Icons.video_library_outlined), title: const Text('Convert to Video Template'), onTap: () => Navigator.pop(c, 'convert-video')),
        ],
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
    case 'use':
      state.startFromTemplate(jsonEncode(tpl), DesignKind.fromId('${tpl['kind']}'));
    case 'use-video':
      // the photo template opens as a photo project that carries the reel motion: Export & Share opens on Video (MP4)
      state.startFromTemplate(jsonEncode(templateAsVideo(tpl)), DesignKind.fromId('${tpl['kind']}'));
    case 'convert-video':
      final nid = state.convertTemplateToVideo(id);
      if (nid != null && context.mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Saved as a video template (8 s Zoom In & Out by default)')));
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
