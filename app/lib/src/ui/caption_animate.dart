import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../caption_motion.dart';
import '../engine/engine.dart';
import 'pro_widgets.dart';
import 'theme.dart';

/// Caption hub → Animate: card motion presets, speed, tappable publisher words, highlight colour + style.
class CaptionAnimatePanel extends StatelessWidget {
  const CaptionAnimatePanel({super.key, required this.session, required this.onChanged});
  final EditorSession session;
  final VoidCallback onChanged;

  String get _publisher {
    for (final b in (session.document['blocks'] as List)) {
      if (b is Map && b['role'] == 'masthead') return '${b['text'] ?? ''}';
    }
    return '';
  }

  void _put(String pointer, Object? value) {
    if (session.set(pointer, value)) onChanged();
  }

  @override
  Widget build(BuildContext context) {
    final motion = cardMotionOf(session.document);
    final speed = motionSpeedOf(session.document);
    final hi = highlightOf(session.document);
    final words = publisherWords(_publisher);
    return ListView(
      key: const ValueKey('panel-animate'),
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        ProSection(
          first: true,
          label: 'Card animation',
          trailing: Text(motion == CardMotion.none ? 'Static' : motion.label, style: Pro.mono.copyWith(fontSize: 11, color: motion == CardMotion.none ? Pro.text2 : Pro.accent)),
          child: Wrap(spacing: 8, runSpacing: 8, children: [
            for (final a in CardMotion.values)
              ProPill(
                key: ValueKey('card-motion-${a.id}'),
                label: a.label,
                on: motion == a,
                onTap: () {
                  HapticFeedback.selectionClick();
                  if (a == CardMotion.none) {
                    session.beginGroup();
                    session.set('/overlay/cardMotion', 'none');
                    session.endGroup();
                    onChanged();
                  } else {
                    _put('/overlay/cardMotion', a.id);
                  }
                },
              ),
          ]),
        ),
        ProSection(
          label: 'Speed',
          child: Wrap(spacing: 8, runSpacing: 8, children: [
            for (final s in MotionSpeed.values)
              ProPill(
                key: ValueKey('card-motion-speed-${s.id}'),
                dense: true,
                label: s.label,
                on: speed == s,
                onTap: () => _put('/overlay/cardMotionSpeed', s.id),
              ),
          ]),
        ),
        ProSection(
          label: 'Publisher highlight',
          trailing: Text(words.isEmpty ? 'Add a publisher' : '${hi.indices.length} selected', style: Pro.mono.copyWith(fontSize: 11)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (words.isEmpty)
              const Text('Type a publisher line, then tap a word to highlight it.', style: Pro.caption)
            else
              Wrap(spacing: 8, runSpacing: 8, children: [
                for (var i = 0; i < words.length; i++)
                  ProPill(
                    key: ValueKey('pub-word-$i'),
                    label: words[i],
                    on: hi.isOn(i, words[i]),
                    onTap: () {
                      HapticFeedback.selectionClick();
                      final next = hi.toggle(i, words[i]);
                      if (!next.active) {
                        _put('/overlay/publisherHighlight', {'indices': <int>[], 'words': <String>[], 'color': next.color, 'style': next.style.id});
                      } else {
                        _put('/overlay/publisherHighlight', next.toJson());
                      }
                    },
                  ),
              ]),
            const SizedBox(height: 12),
            const Text('Highlight colour', style: Pro.caption),
            const SizedBox(height: 8),
            Wrap(spacing: 10, runSpacing: 10, children: [
              for (final (hex, name) in highlightSwatches)
                GestureDetector(
                  key: ValueKey('hl-color-$hex'),
                  onTap: () {
                    HapticFeedback.selectionClick();
                    final next = hi.copyWith(color: hex);
                    _put('/overlay/publisherHighlight', next.active ? next.toJson() : {'indices': hi.indices, 'words': hi.words, 'color': hex, 'style': hi.style.id});
                  },
                  child: Tooltip(
                    message: name,
                    child: Container(
                      width: 36,
                      height: 36,
                      decoration: BoxDecoration(
                        color: Color(int.parse(hex.substring(1), radix: 16) | 0xFF000000),
                        shape: BoxShape.circle,
                        border: Border.all(color: hi.color.toUpperCase() == hex.toUpperCase() || hi.color.toLowerCase() == hex.toLowerCase() ? Pro.accent : Pro.line, width: 2),
                      ),
                    ),
                  ),
                ),
            ]),
            const SizedBox(height: 12),
            Wrap(spacing: 8, runSpacing: 8, children: [
              for (final s in WordMotion.values)
                ProPill(
                  key: ValueKey('word-motion-${s.id}'),
                  dense: true,
                  label: s.label,
                  on: hi.style == s,
                  onTap: () {
                    final next = hi.copyWith(style: s);
                    _put('/overlay/publisherHighlight', next.toJson());
                  },
                ),
            ]),
          ]),
        ),
      ],
    );
  }
}
