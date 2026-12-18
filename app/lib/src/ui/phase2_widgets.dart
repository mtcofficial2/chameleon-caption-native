import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_state.dart';
import '../engine/engine.dart';
import '../phase2.dart';
import 'pro_widgets.dart';
import 'theme.dart';

/// Compact pill shown in the Projects Home / Editor top bars while background exports run.
class ExportQueuePill extends StatelessWidget {
  const ExportQueuePill({super.key, required this.queue});
  final ExportQueue queue;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: queue,
        builder: (context, _) {
          if (!queue.busy) return const SizedBox.shrink();
          return Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Container(
              key: const ValueKey('export-queue-pill'),
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
              decoration: BoxDecoration(color: Pro.control, borderRadius: BorderRadius.circular(20), border: Border.all(color: Pro.line)),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                SizedBox(width: 11, height: 11, child: CircularProgressIndicator(strokeWidth: 1.6, value: queue.current?.progress, color: Pro.accent)),
                const SizedBox(width: 6),
                Text(queue.pillLabel, style: Pro.mono.copyWith(fontSize: 10.5)),
              ]),
            ),
          );
        },
      );
}

/// Companion post text + hashtags, saved per project, one-tap copy.
Future<void> showPostCaptionSheet(BuildContext context, EditorSession s, {required VoidCallback onChanged}) {
  final c = TextEditingController(text: postCaption(s.document));
  return showProSheet(context, heightFactor: 0.7, builder: (ctx) => Column(mainAxisSize: MainAxisSize.min, children: [
        const ProSheetHeader(title: 'Post caption'),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
          child: TextField(
            key: const ValueKey('post-caption-field'),
            controller: c,
            minLines: 4,
            maxLines: 8,
            maxLength: 2200,
            decoration: const InputDecoration(hintText: 'Write the social post text and #hashtags…'),
            onChanged: (v) { setPostCaption(s, v); onChanged(); },
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
          child: FilledButton.icon(
            key: const ValueKey('copy-caption'),
            onPressed: () {
              Clipboard.setData(ClipboardData(text: c.text));
              HapticFeedback.selectionClick();
              proToast(ctx, 'Caption copied');
            },
            icon: const Icon(Icons.copy_rounded, size: 18),
            label: const Text('Copy caption'),
          ),
        ),
      ]));
}

/// "Manage tags / folder": toggle preset + custom tags for one project.
Future<void> showTagsSheet(BuildContext context, AppState state, Map<String, dynamic> doc, void Function(List<String>) onSave) {
  final current = projectTags(doc);
  final custom = state.engine.getPref('tags:custom');
  final options = tagFilters([current], custom: custom is List ? custom.whereType<String>() : const []).where((t) => t != 'All').toList();
  final picked = <String>{...current};
  final add = TextEditingController();
  return showProSheet(context, heightFactor: 0.6, builder: (ctx) => StatefulBuilder(builder: (ctx, set) => Column(mainAxisSize: MainAxisSize.min, children: [
        const ProSheetHeader(title: 'Tags / folder'),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
          child: Wrap(spacing: 8, runSpacing: 8, children: [
            for (final t in options)
              ProPill(key: ValueKey('tag-$t'), label: t, on: picked.any((p) => p.toLowerCase() == t.toLowerCase()), onTap: () {
                set(() => picked.any((p) => p.toLowerCase() == t.toLowerCase()) ? picked.removeWhere((p) => p.toLowerCase() == t.toLowerCase()) : picked.add(t));
                onSave(picked.toList());
              }),
          ]),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
          child: Row(children: [
            Expanded(child: TextField(key: const ValueKey('new-tag'), controller: add, maxLength: 24, decoration: const InputDecoration(hintText: 'New tag', counterText: ''))),
            const SizedBox(width: 10),
            FilledButton(
              onPressed: () {
                final t = add.text.trim();
                if (t.isEmpty) return;
                final all = custom is List ? [...custom.whereType<String>()] : <String>[];
                state.engine.setPref('tags:custom', cleanTags([...all, t]));
                set(() { if (!options.any((o) => o.toLowerCase() == t.toLowerCase())) options.add(t); picked.add(t); add.clear(); });
                onSave(picked.toList());
              },
              child: const Text('Add'),
            ),
          ]),
        ),
      ])));
}

/// Horizontal tag/folder filter row for Projects Home.
class TagFilterRow extends StatelessWidget {
  const TagFilterRow({super.key, required this.tags, required this.selected, required this.onSelect});
  final List<String> tags;
  final String selected;
  final ValueChanged<String> onSelect;
  @override
  Widget build(BuildContext context) => SizedBox(
        height: 44,
        child: ListView.separated(
          key: const ValueKey('tag-filter-row'),
          scrollDirection: Axis.horizontal,
          itemCount: tags.length,
          separatorBuilder: (a, b) => const SizedBox(width: 8),
          itemBuilder: (_, i) => ProPill(key: ValueKey('filter-${tags[i]}'), dense: true, label: tags[i], on: tags[i] == selected, onTap: () => onSelect(tags[i])),
        ),
      );
}
