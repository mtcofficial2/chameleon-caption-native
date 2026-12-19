import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../caption_motion.dart';
import '../engine/engine.dart';
import 'pro_widgets.dart';
import 'theme.dart';

/// Caption hub → Animate: blink the small red BREAKING pill, publisher typing, word highlights.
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
    final blinkOn = motion == CardMotion.breakingNews;
    final blinkSpeed = blinkSpeedOf(session.document);
    final typingOn = publisherTypingOf(session.document);
    final typeSpeed = typingSpeedOf(session.document);
    final hi = highlightOf(session.document);
    final words = publisherWords(_publisher);
    return ListView(
      key: const ValueKey('panel-animate'),
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        ProSection(
          first: true,
          label: 'Breaking News Red Blink',
          trailing: Text(blinkOn ? 'On' : 'Off', style: Pro.mono.copyWith(fontSize: 11, color: blinkOn ? const Color(0xFFFF1E1E) : Pro.text2)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Wrap(spacing: 8, runSpacing: 8, children: [
              ProPill(
                key: const ValueKey('card-motion-none'),
                label: 'Off',
                on: !blinkOn,
                onTap: () {
                  HapticFeedback.selectionClick();
                  _put('/overlay/cardMotion', 'none');
                },
              ),
              ProPill(
                key: const ValueKey('card-motion-breakingNews'),
                label: 'Breaking News Blink',
                on: blinkOn,
                onTap: () {
                  HapticFeedback.selectionClick();
                  session.beginGroup();
                  session.set('/overlay/cardMotion', 'breakingNews');
                  session.set('/overlay/blinkSpeed', blinkSpeed);
                  session.endGroup();
                  onChanged();
                },
              ),
            ]),
            if (blinkOn)
              ProSlider(
                key: const ValueKey('blink-speed'),
                label: 'Blink Speed',
                value: blinkSpeed,
                min: kMotionSpeedMin,
                max: kMotionSpeedMax,
                format: formatSpeed,
                onStart: session.beginGroup,
                onEnd: session.endGroup,
                onChanged: (v) => _put('/overlay/blinkSpeed', double.parse(v.toStringAsFixed(2))),
              ),
          ]),
        ),
        ProSection(
          label: 'Publisher Typing',
          trailing: Text(typingOn ? formatSpeed(typeSpeed) : 'Off', style: Pro.mono.copyWith(fontSize: 11, color: typingOn ? Pro.accent : Pro.text2)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Wrap(spacing: 8, runSpacing: 8, children: [
              ProPill(
                key: const ValueKey('publisher-typing-off'),
                label: 'Off',
                on: !typingOn,
                onTap: () {
                  HapticFeedback.selectionClick();
                  _put('/overlay/publisherTyping', 'off');
                },
              ),
              ProPill(
                key: const ValueKey('publisher-typing-on'),
                label: 'Typing',
                on: typingOn,
                onTap: () {
                  HapticFeedback.selectionClick();
                  session.beginGroup();
                  session.set('/overlay/publisherTyping', 'typing');
                  session.set('/overlay/typingSpeed', typeSpeed);
                  session.endGroup();
                  onChanged();
                },
              ),
            ]),
            if (typingOn)
              ProSlider(
                key: const ValueKey('typing-speed'),
                label: 'Typing Speed',
                value: typeSpeed,
                min: kMotionSpeedMin,
                max: kMotionSpeedMax,
                format: formatSpeed,
                onStart: session.beginGroup,
                onEnd: session.endGroup,
                onChanged: (v) => _put('/overlay/typingSpeed', double.parse(v.toStringAsFixed(2))),
              ),
          ]),
        ),
        ProSection(
          label: 'Highlight Publisher Words',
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
          ]),
        ),
      ],
    );
  }
}
