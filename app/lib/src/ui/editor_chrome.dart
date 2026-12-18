import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'pro_widgets.dart';
import 'theme.dart';

/// Cinema surfaces for the mobile editor. Deep obsidian canvas with elevated trays.
abstract final class Cinema {
  static const bg = Color(0xFF09090D);
  static const surface = Color(0xFF13131B);
  static const elevated = Color(0xFF1A1A24);
  static const stage = Color(0xFF0E0E14);
  static const line = Color(0x14FFFFFF);
  static const lineStrong = Color(0x29FFFFFF);
  static const label = Color(0xFFC9CED8);
}

/// One icon + short label in the bottom tool dock.
class EditorTool {
  const EditorTool({required this.id, required this.icon, required this.label, required this.onTap});
  final String id;
  final IconData icon;
  final String label;
  final VoidCallback onTap;
}

/// Inviting hero when a video project has no clip yet. Two primary actions, one secondary.
class EditorEmptyStage extends StatelessWidget {
  const EditorEmptyStage({super.key, required this.onPickVideo, required this.onPasteX, this.onUsePhoto});
  final VoidCallback onPickVideo;
  final VoidCallback onPasteX;
  final VoidCallback? onUsePhoto;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      key: const ValueKey('editor-empty-stage'),
      decoration: BoxDecoration(
        color: Cinema.stage,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: Cinema.line),
      ),
      child: LayoutBuilder(builder: (context, c) {
        return SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 24),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: c.maxHeight.isFinite ? math.max(0.0, c.maxHeight - 48) : 0),
            child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
              Container(
                width: 76,
                height: 76,
                decoration: BoxDecoration(color: Cinema.elevated, borderRadius: BorderRadius.circular(24), border: Border.all(color: Cinema.line)),
                child: const Icon(Icons.movie_filter_outlined, size: 34, color: Pro.text),
              ),
              const SizedBox(height: 18),
              const Text('Add a video', style: Pro.heading, textAlign: TextAlign.center),
              const SizedBox(height: 6),
              const Text('Pick a clip, or paste an X link.\nThe post text becomes your headline.', style: Pro.caption, textAlign: TextAlign.center),
              const SizedBox(height: 22),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  key: const ValueKey('pick-video'),
                  style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                  onPressed: () {
                    HapticFeedback.lightImpact();
                    onPickVideo();
                  },
                  icon: const Icon(Icons.video_library_outlined),
                  label: const Text('Pick Video'),
                ),
              ),
              const SizedBox(height: 10),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  key: const ValueKey('paste-x-link'),
                  style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48), foregroundColor: Pro.text, side: const BorderSide(color: Cinema.lineStrong)),
                  onPressed: () {
                    HapticFeedback.lightImpact();
                    onPasteX();
                  },
                  icon: const Icon(Icons.alternate_email_rounded),
                  label: const Text('Paste X Link'),
                ),
              ),
              if (onUsePhoto != null) ...[
                const SizedBox(height: 4),
                TextButton.icon(
                  key: const ValueKey('use-photo-instead'),
                  onPressed: onUsePhoto,
                  icon: const Icon(Icons.add_photo_alternate_outlined, size: 18),
                  label: const Text('Use a photo instead'),
                ),
              ],
            ]),
          ),
        );
      }),
    );
  }
}

/// Play / pause, mute, and the current time. Sound follows Play; mute is a separate toggle.
class EditorTransportBar extends StatelessWidget {
  const EditorTransportBar({
    super.key,
    required this.playing,
    required this.soundOn,
    required this.enabled,
    required this.position,
    required this.duration,
    required this.onPlay,
    required this.onToggleSound,
  });
  final bool playing;
  final bool soundOn;
  final bool enabled;
  final ValueListenable<double> position;
  final double duration;
  final VoidCallback? onPlay;
  final VoidCallback? onToggleSound;

  @override
  Widget build(BuildContext context) {
    return Padding(
      key: const ValueKey('editor-transport'),
      padding: const EdgeInsets.fromLTRB(12, 2, 8, 2),
      child: SizedBox(
        height: 52,
        child: Row(children: [
          Material(
            color: Pro.text,
            shape: const CircleBorder(),
            child: InkWell(
              key: const ValueKey('transport-play'),
              customBorder: const CircleBorder(),
              onTap: enabled ? onPlay : null,
              child: SizedBox(
                width: 48,
                height: 48,
                child: Icon(playing ? Icons.pause_rounded : Icons.play_arrow_rounded, size: 28, color: Cinema.bg, semanticLabel: playing ? 'Pause' : 'Play'),
              ),
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: ValueListenableBuilder<double>(
              valueListenable: position,
              builder: (context, p, _) => Text.rich(
                TextSpan(children: [
                  TextSpan(text: clock(p), style: Pro.timecode),
                  TextSpan(text: '  /  ${clock(duration)}', style: Pro.timecode.copyWith(color: Pro.text2)),
                ]),
                key: const ValueKey('timecode'),
              ),
            ),
          ),
          IconButton(
            key: const ValueKey('transport-mute'),
            tooltip: soundOn ? 'Mute' : 'Unmute',
            onPressed: enabled ? onToggleSound : null,
            iconSize: 24,
            visualDensity: VisualDensity.standard,
            constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            icon: Icon(soundOn ? Icons.volume_up_rounded : Icons.volume_off_rounded, color: enabled ? Pro.text : Pro.text3),
          ),
        ]),
      ),
    );
  }
}

/// Thin overlay lane under the filmstrip, CapCut-style, so the caption reads as its own track.
class EditorCaptionTrack extends StatelessWidget {
  const EditorCaptionTrack({super.key, this.label = 'Caption'});
  final String label;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      key: const ValueKey('caption-track'),
      height: 22,
      child: Row(children: [
        SizedBox(width: 52, child: Text(label, style: const TextStyle(fontFamily: Pro.font, fontSize: 10, fontWeight: FontWeight.w700, color: Pro.text3, letterSpacing: 0.2))),
        Expanded(
          child: DecoratedBox(
            decoration: BoxDecoration(color: Cinema.elevated, borderRadius: BorderRadius.circular(4)),
            child: Align(
              alignment: Alignment.centerLeft,
              child: FractionallySizedBox(
                widthFactor: 1,
                child: Container(
                  height: 8,
                  margin: const EdgeInsets.symmetric(horizontal: 1, vertical: 1),
                  decoration: BoxDecoration(color: Pro.accent.withOpacity(0.9), borderRadius: BorderRadius.circular(3)),
                ),
              ),
            ),
          ),
        ),
      ]),
    );
  }
}

/// Thumb-friendly hub dock. Six destinations share the width so nothing is hunted by scrolling.
class EditorToolDock extends StatelessWidget {
  const EditorToolDock({super.key, required this.tools, this.selectedId});
  final List<EditorTool> tools;
  final String? selectedId;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      key: const ValueKey('editor-dock'),
      decoration: const BoxDecoration(color: Cinema.surface, border: Border(top: BorderSide(color: Cinema.line))),
      child: SizedBox(
        height: 78,
        child: Row(
          children: [
            for (final t in tools)
              Expanded(
                child: InkWell(
                  key: ValueKey(t.id),
                  onTap: () {
                    HapticFeedback.selectionClick();
                    t.onTap();
                  },
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                    child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                      Icon(t.icon, size: 22, color: selectedId == t.id ? Pro.accent : Pro.text),
                      const SizedBox(height: 4),
                      Text(t.label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontFamily: Pro.font, fontSize: 11, fontWeight: FontWeight.w700, color: selectedId == t.id ? Pro.accent : Cinema.label)),
                    ]),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Segmented sub-pills inside a hub tray.
class EditorSubPills extends StatelessWidget {
  const EditorSubPills({super.key, required this.items, required this.selected, required this.onSelect});
  final List<(String id, String label)> items;
  final String selected;
  final ValueChanged<String> onSelect;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      child: DecoratedBox(
        decoration: BoxDecoration(color: Cinema.elevated, borderRadius: BorderRadius.circular(12), border: Border.all(color: Cinema.line)),
        child: Row(children: [
          for (final item in items)
            Expanded(
              child: Padding(
                padding: const EdgeInsets.all(3),
                child: Material(
                  color: selected == item.$1 ? Pro.accentSoft : Colors.transparent,
                  borderRadius: BorderRadius.circular(10),
                  child: InkWell(
                    key: ValueKey('hub-pill-${item.$1}'),
                    borderRadius: BorderRadius.circular(10),
                    onTap: () {
                      HapticFeedback.selectionClick();
                      onSelect(item.$1);
                    },
                    child: SizedBox(
                      height: 40,
                      child: Center(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 2),
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(item.$2, maxLines: 1, style: TextStyle(fontFamily: Pro.font, fontSize: 12, fontWeight: FontWeight.w700, color: selected == item.$1 ? Pro.text : Pro.text2)),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ]),
      ),
    );
  }
}

/// Voiceover lane directly under the filmstrip.
class EditorVoiceoverLane extends StatelessWidget {
  const EditorVoiceoverLane({super.key, required this.hasTrack, this.label = 'Voiceover', this.onTap});
  final bool hasTrack;
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap == null
          ? null
          : () {
              HapticFeedback.selectionClick();
              onTap!();
            },
      child: SizedBox(
      key: const ValueKey('voiceover-lane'),
      height: 28,
      child: Row(children: [
        SizedBox(width: 52, child: Text(label, style: const TextStyle(fontFamily: Pro.font, fontSize: 10, fontWeight: FontWeight.w700, color: Pro.text3, letterSpacing: 0.2))),
        Expanded(
          child: DecoratedBox(
            decoration: BoxDecoration(color: Cinema.elevated, borderRadius: BorderRadius.circular(4), border: Border.all(color: Cinema.line)),
            child: Align(
              alignment: Alignment.centerLeft,
              child: FractionallySizedBox(
                widthFactor: hasTrack ? 1 : 0.18,
                child: Container(
                  height: 8,
                  margin: const EdgeInsets.symmetric(horizontal: 1, vertical: 1),
                  decoration: BoxDecoration(color: hasTrack ? const Color(0xFF3DD68C) : Pro.text3.withOpacity(0.45), borderRadius: BorderRadius.circular(3)),
                ),
              ),
            ),
          ),
        ),
      ]),
    ),
    );
  }
}

/// Keyboard-aware caption bar, CapCut-style, sitting above the IME.
class EditorCaptionInputBar extends StatelessWidget {
  const EditorCaptionInputBar({
    super.key,
    required this.publisher,
    required this.headline,
    required this.onPublisher,
    required this.onHeadline,
    required this.onDone,
  });
  final TextEditingController publisher;
  final TextEditingController headline;
  final ValueChanged<String> onPublisher;
  final ValueChanged<String> onHeadline;
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) {
    return Material(
      key: const ValueKey('caption-keyboard-bar'),
      color: Cinema.surface,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(
            key: const ValueKey('keyboard-publisher'),
            controller: publisher,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(labelText: 'Publisher', isDense: true),
            onChanged: onPublisher,
          ),
          const SizedBox(height: 8),
          TextField(
            key: const ValueKey('keyboard-headline'),
            controller: headline,
            autofocus: true,
            minLines: 1,
            maxLines: 3,
            textInputAction: TextInputAction.done,
            decoration: const InputDecoration(labelText: 'Headline', isDense: true),
            onChanged: onHeadline,
            onSubmitted: (_) => onDone(),
          ),
        ]),
      ),
    );
  }
}

/// Contextual tray that replaces the dock. The live preview stays above it.
class EditorToolTray extends StatelessWidget {
  const EditorToolTray({super.key, required this.title, required this.onDone, required this.child});
  final String title;
  final VoidCallback onDone;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Material(
      key: const ValueKey('editor-tool-tray'),
      color: Cinema.surface,
      borderRadius: const BorderRadius.vertical(top: Radius.circular(18)),
      child: DecoratedBox(
        decoration: const BoxDecoration(
          borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
          border: Border(top: BorderSide(color: Cinema.line)),
          boxShadow: [BoxShadow(color: Color(0x66000000), blurRadius: 18, offset: Offset(0, -6))],
        ),
        child: Column(children: [
          SizedBox(
            height: 48,
            child: Row(children: [
              const SizedBox(width: 16),
              Expanded(child: Text(title, style: Pro.heading.copyWith(fontSize: 15))),
              TextButton(
                key: const ValueKey('tool-done'),
                style: TextButton.styleFrom(minimumSize: const Size(64, 40), foregroundColor: Pro.accent),
                onPressed: () {
                  HapticFeedback.selectionClick();
                  onDone();
                },
                child: const Text('Done'),
              ),
              const SizedBox(width: 4),
            ]),
          ),
          const Divider(height: 1, color: Cinema.line),
          Expanded(child: child),
        ]),
      ),
    );
  }
}
