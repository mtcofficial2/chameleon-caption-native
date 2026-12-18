import 'package:chameleon_studio/src/ui/editor_chrome.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('empty stage offers Pick Video and Paste X Link with large targets', (tester) async {
    var picks = 0, pastes = 0, photos = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: EditorEmptyStage(
          onPickVideo: () => picks++,
          onPasteX: () => pastes++,
          onUsePhoto: () => photos++,
        ),
      ),
    ));
    expect(find.text('Add a video'), findsOneWidget);
    expect(find.text('Pick Video'), findsOneWidget);
    expect(find.text('Paste X Link'), findsOneWidget);
    expect(tester.getSize(find.byKey(const ValueKey('pick-video'))).height, greaterThanOrEqualTo(48));
    expect(tester.getSize(find.byKey(const ValueKey('paste-x-link'))).height, greaterThanOrEqualTo(48));
    await tester.tap(find.byKey(const ValueKey('pick-video')));
    await tester.tap(find.byKey(const ValueKey('paste-x-link')));
    await tester.tap(find.byKey(const ValueKey('use-photo-instead')));
    expect(picks, 1);
    expect(pastes, 1);
    expect(photos, 1);
  });

  testWidgets('five zones stack as utility, preview, transport, timeline, then the tool dock', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.5;
    addTearDown(tester.view.reset);
    final pos = ValueNotifier<double>(1.5);
    addTearDown(pos.dispose);
    String? opened;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        backgroundColor: Cinema.bg,
        body: Column(children: [
          const SizedBox(
            key: ValueKey('editor-top-bar'),
            height: 48,
            child: Align(alignment: Alignment.centerRight, child: Text('Export')),
          ),
          const Expanded(child: ColoredBox(key: ValueKey('editor-stage'), color: Cinema.stage, child: SizedBox.expand())),
          EditorTransportBar(
            playing: false,
            soundOn: true,
            enabled: true,
            position: pos,
            duration: 12,
            onPlay: () => opened = 'play',
            onToggleSound: () => opened = 'mute',
          ),
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 12),
            child: EditorCaptionTrack(),
          ),
          EditorToolDock(tools: [
            EditorTool(id: 'media-button', icon: Icons.add_box_outlined, label: 'Import', onTap: () => opened = 'import'),
            EditorTool(id: 'tool-text', icon: Icons.text_fields_rounded, label: 'Text', onTap: () => opened = 'text'),
            EditorTool(id: 'tool-settings', icon: Icons.palette_outlined, label: 'Style', onTap: () => opened = 'style'),
            EditorTool(id: 'tool-trim', icon: Icons.content_cut_rounded, label: 'Trim', onTap: () => opened = 'trim'),
            EditorTool(id: 'tool-templates', icon: Icons.dashboard_customize_outlined, label: 'Templates', onTap: () => opened = 'templates'),
            EditorTool(id: 'tool-audio', icon: Icons.graphic_eq_rounded, label: 'Audio', onTap: () => opened = 'audio'),
            EditorTool(id: 'tool-more', icon: Icons.more_horiz_rounded, label: 'More', onTap: () => opened = 'more'),
          ]),
        ]),
      ),
    ));

    double top(Key key) => tester.getTopLeft(find.byKey(key)).dy;
    expect(top(const ValueKey('editor-top-bar')), lessThan(top(const ValueKey('editor-stage'))));
    expect(top(const ValueKey('editor-stage')), lessThan(top(const ValueKey('editor-transport'))));
    expect(top(const ValueKey('editor-transport')), lessThan(top(const ValueKey('caption-track'))));
    expect(top(const ValueKey('caption-track')), lessThan(top(const ValueKey('editor-dock'))));

    final stage = tester.getSize(find.byKey(const ValueKey('editor-stage')));
    expect(stage.height, greaterThan(tester.view.physicalSize.height / tester.view.devicePixelRatio * 0.5));

    expect(find.text('Play'), findsNothing);
    expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);
    expect(find.byKey(const ValueKey('timecode')), findsOneWidget);
    expect(find.textContaining('00:01'), findsOneWidget);
    expect(find.textContaining('00:12'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('transport-play')));
    await tester.tap(find.byKey(const ValueKey('transport-mute')));
    expect(opened, 'mute');

    expect(find.text('Import'), findsOneWidget);
    expect(find.text('Style'), findsOneWidget);
    expect(find.text('Trim'), findsOneWidget);
    expect(tester.getSize(find.byKey(const ValueKey('media-button'))).width, greaterThanOrEqualTo(48));
    expect(tester.getSize(find.byKey(const ValueKey('tool-text'))).height, greaterThanOrEqualTo(48));
    await tester.tap(find.byKey(const ValueKey('tool-text')));
    expect(opened, 'text');

    await tester.drag(find.byKey(const ValueKey('editor-dock')), const Offset(-140, 0));
    await tester.pumpAndSettle();
    expect(find.text('Templates'), findsOneWidget);
    expect(find.text('Audio'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('tool-more')));
    expect(opened, 'more');
  });

  testWidgets('a tool tray names the tool and Done closes it', (tester) async {
    var open = true;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: StatefulBuilder(builder: (context, set) {
          if (!open) return const Text('dock');
          return SizedBox(
            height: 280,
            child: EditorToolTray(
              title: 'Text / Caption',
              onDone: () => set(() => open = false),
              child: const Text('Publisher scale'),
            ),
          );
        }),
      ),
    ));
    expect(find.text('Text / Caption'), findsOneWidget);
    expect(find.text('Publisher scale'), findsOneWidget);
    expect(find.text('Done'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('tool-done')));
    await tester.pump();
    expect(find.text('dock'), findsOneWidget);
    expect(find.text('Text / Caption'), findsNothing);
  });
}
