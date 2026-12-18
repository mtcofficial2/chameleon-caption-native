import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'pro_widgets.dart';
import 'theme.dart';

/// Cinema surfaces for the mobile editor. Slightly deeper than the shared Pro tokens so the
/// live stage reads as a dark room, while sheets and home keep the approved Pro palette.
abstract final class Cinema {
  static const bg = Color(0xFF0B0B0F);
  static const surface = Color(0xFF141419);
  static const elevated = Color(0xFF1C1C24);
  static const stage = Color(0xFF101014);
  static const line = Color(0xFF2A2A32);
  static const lineStrong = Color(0xFF3A3A44);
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

/// Horizontal icon dock. One row, scrollable, large hit targets.
class EditorToolDock extends StatelessWidget {
  const EditorToolDock({super.key, required this.tools});
  final List<EditorTool> tools;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      key: const ValueKey('editor-dock'),
      decoration: const BoxDecoration(color: Cinema.surface, border: Border(top: BorderSide(color: Cinema.line))),
      child: SizedBox(
        height: 76,
        child: ListView.builder(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 4),
          itemCount: tools.length,
          itemBuilder: (context, i) {
            final t = tools[i];
            return InkWell(
              key: ValueKey(t.id),
              onTap: () {
                HapticFeedback.selectionClick();
                t.onTap();
              },
              borderRadius: BorderRadius.circular(12),
              child: SizedBox(
                width: 76,
                child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                  Icon(t.icon, size: 24, color: Pro.text),
                  const SizedBox(height: 4),
                  Text(t.label, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontFamily: Pro.font, fontSize: 11, fontWeight: FontWeight.w700, color: Cinema.label)),
                ]),
              ),
            );
          },
        ),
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
      child: DecoratedBox(
        decoration: const BoxDecoration(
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
