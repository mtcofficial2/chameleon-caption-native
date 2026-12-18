import 'package:chameleon_studio/src/crop.dart';
import 'package:chameleon_studio/src/ui/crop_overlay.dart';
import 'package:chameleon_studio/src/ui/editor_chrome.dart';
import 'package:chameleon_studio/src/ui/voiceover_track.dart';
import 'package:chameleon_studio/src/wave2d.dart';
import 'package:chameleon_studio/theme/pro_studio_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('freeform crop clamps, keeps a minimum size, and identity is a no-op', () {
    expect(MediaCrop.of({}).isIdentity, isTrue);
    final tiny = MediaCrop.normalized(0.5, 0.5, 0.51, 0.9);
    expect(tiny.width, greaterThanOrEqualTo(MediaCrop.minSize - 1e-9));
    final swapped = MediaCrop.normalized(0.8, 0.7, 0.2, 0.1);
    expect(swapped.left, lessThan(swapped.right));
    expect(swapped.top, lessThan(swapped.bottom));
    final wide = const MediaCrop(left: 0.1, top: 0.2, right: 0.9, bottom: 0.6).withAspect(1);
    expect((wide.width / wide.height - 1).abs(), lessThan(0.02));
    final size = croppedExportSize(1080, 1920, const MediaCrop(left: 0.1, top: 0.1, right: 0.9, bottom: 0.5));
    expect(size.width, 1080);
    expect(size.height.isEven, isTrue);
    expect(size.height, lessThan(1920));
  });

  test('crop pixels stay inside the canvas', () {
    final p = const MediaCrop(left: 0.25, top: 0.1, right: 0.75, bottom: 0.6).pixels(1080, 1920);
    expect(p.x, 270);
    expect(p.w, 540);
    expect(p.y + p.h, lessThanOrEqualTo(1920));
  });

  testWidgets('six hub dock keeps 48dp targets and names Media Edit Sound Caption', (tester) async {
    tester.view.physicalSize = const Size(1080, 1920);
    tester.view.devicePixelRatio = 2.5;
    addTearDown(tester.view.reset);
    String? opened;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: EditorToolDock(tools: [
          EditorTool(id: 'media-button', icon: Icons.perm_media_outlined, label: 'Media', onTap: () => opened = 'media'),
          EditorTool(id: 'tool-edit', icon: Icons.content_cut_rounded, label: 'Edit', onTap: () => opened = 'edit'),
          EditorTool(id: 'tool-sound', icon: Icons.graphic_eq_rounded, label: 'Sound', onTap: () => opened = 'sound'),
          EditorTool(id: 'tool-caption', icon: Icons.text_fields_rounded, label: 'Caption', onTap: () => opened = 'caption'),
          EditorTool(id: 'tool-templates', icon: Icons.dashboard_customize_outlined, label: 'Templates', onTap: () => opened = 'templates'),
          EditorTool(id: 'tool-more', icon: Icons.more_horiz_rounded, label: 'More', onTap: () => opened = 'more'),
        ]),
      ),
    ));
    expect(find.text('Media'), findsOneWidget);
    expect(find.text('Edit'), findsOneWidget);
    expect(find.text('Sound'), findsOneWidget);
    expect(find.text('Caption'), findsOneWidget);
    expect(find.text('Import'), findsNothing);
    expect(find.text('Trim'), findsNothing);
    expect(tester.getSize(find.byKey(const ValueKey('tool-sound'))).height, greaterThanOrEqualTo(48));
    await tester.tap(find.byKey(const ValueKey('tool-caption')));
    expect(opened, 'caption');
  });

  testWidgets('caption hub sub-pills keep Text Style Scale Animate and Brand together', (tester) async {
    var pane = 'text';
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: StatefulBuilder(builder: (context, set) {
          return EditorSubPills(
            items: const [('text', 'Text'), ('style', 'Style'), ('scale', 'Scale & Date'), ('animate', 'Animate'), ('brand', 'Brand')],
            selected: pane,
            onSelect: (id) => set(() => pane = id),
          );
        }),
      ),
    ));
    expect(find.text('Text'), findsOneWidget);
    expect(find.text('Style'), findsOneWidget);
    expect(find.text('Scale & Date'), findsOneWidget);
    expect(find.text('Animate'), findsOneWidget);
    expect(find.text('Brand'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('hub-pill-animate')));
    await tester.pump();
    expect(pane, 'animate');
  });

  testWidgets('crop overlay exposes Free ratio pills, Reset and Apply', (tester) async {
    var crop = const MediaCrop(left: 0.12, top: 0.12, right: 0.88, bottom: 0.88);
    var preset = 'Free';
    var applied = false;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Column(children: [
          SizedBox(
            height: 240,
            child: CropOverlay(crop: crop, onChanged: (c) => crop = c, onChangeEnd: () {}),
          ),
          CropTrayBar(
            preset: preset,
            onPreset: (l) => preset = l,
            onReset: () => crop = MediaCrop.identity,
            onApply: () => applied = true,
          ),
        ]),
      ),
    ));
    expect(find.byKey(const ValueKey('crop-overlay')), findsOneWidget);
    expect(find.text('Free'), findsOneWidget);
    expect(find.text('Original'), findsOneWidget);
    expect(find.text('9:16'), findsOneWidget);
    expect(find.text('4:5'), findsOneWidget);
    expect(find.text('1:1'), findsOneWidget);
    expect(find.text('16:9'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('media-crop-apply')));
    expect(applied, isTrue);
    await tester.drag(find.byKey(const ValueKey('crop-overlay')), const Offset(-40, -30));
    await tester.pump();
    expect(crop.isIdentity, isFalse);
  });

  testWidgets('voiceover track sits under the timeline and export progress uses the cropped aspect', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Column(children: [
          EditorVoiceoverTrack(
            duration: 10,
            clips: [VoiceoverClip.recorded('/a.wav', 1000, 2000, id: 'take-1')],
            speed: 1,
            multi: false,
            trimStart: 0,
            segIndex: 0,
            segs: const [],
            selectedId: null,
            onSelect: (_) {},
            onMove: (_, __) {},
            onTrimStart: (_, __) {},
            onTrimEnd: (_, __) {},
          ),
          const Expanded(child: ExportProgressStage(progress: 0.4, aspect: 1, label: 'Exporting')),
        ]),
      ),
    ));
    expect(find.byKey(const ValueKey('voiceover-track')), findsOneWidget);
    expect(find.byKey(const ValueKey('vo-clip-take-1')), findsOneWidget);
    expect(find.byKey(const ValueKey('export-progress-stage')), findsOneWidget);
    expect(find.text('40%'), findsOneWidget);
    expect(Cinema.bg, const Color(0xFF09090D));
    expect(Pro.bg, const Color(0xFF09090D));
  });
}
