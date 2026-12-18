import 'dart:io';

import 'package:chameleon_studio/src/app_state.dart';
import 'package:chameleon_studio/src/crop.dart';
import 'package:chameleon_studio/src/engine/engine.dart';
import 'package:chameleon_studio/src/ui/app_shell.dart';
import 'package:chameleon_studio/src/ui/crop_overlay.dart';
import 'package:chameleon_studio/src/ui/editor_chrome.dart';
import 'package:chameleon_studio/src/ui/x_link_sheet.dart';
import 'package:chameleon_studio/theme/pro_studio_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _phones = <Size>[Size(360, 780), Size(390, 844)];

Future<void> _phone(WidgetTester tester, Size logical, {double keyboard = 0}) async {
  tester.view.physicalSize = logical;
  tester.view.devicePixelRatio = 1;
  if (keyboard > 0) tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
  addTearDown(tester.view.reset);
}

void _noOverflow(WidgetTester tester) {
  expect(tester.takeException(), isNull);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final lib = Platform.environment['CHAMELEON_CORE_LIB'];
  final skipCore = (lib == null || lib.isEmpty) ? 'set CHAMELEON_CORE_LIB to run against the native core' : null;

  for (final size in _phones) {
    testWidgets('home, templates and account fit ${size.width.toInt()}x${size.height.toInt()}', (tester) async {
      await _phone(tester, size);
      final state = AppState(UnavailableEngine());
      await tester.pumpWidget(MaterialApp(theme: proStudioTheme(), home: AppShell(state: state)));
      await tester.pump();
      _noOverflow(tester);
      expect(find.text('Photo graphic'), findsOneWidget);
      await tester.tap(find.text('Templates'));
      await tester.pumpAndSettle();
      _noOverflow(tester);
      await tester.tap(find.text('Account'));
      await tester.pumpAndSettle();
      _noOverflow(tester);
      expect(find.byKey(const ValueKey('account-title')), findsOneWidget);
    });

    testWidgets('six hubs, crop, voiceover and export progress fit ${size.width.toInt()}x${size.height.toInt()}', (tester) async {
      await _phone(tester, size);
      final pos = ValueNotifier<double>(1.2);
      addTearDown(pos.dispose);
      var pane = 'text';
      await tester.pumpWidget(MaterialApp(
        theme: proStudioTheme(),
        home: Scaffold(
          backgroundColor: Cinema.bg,
          body: StatefulBuilder(builder: (context, set) {
            return Column(children: [
              const SizedBox(key: ValueKey('editor-top-bar'), height: 48, child: Align(alignment: Alignment.centerRight, child: Text('Export'))),
              const Expanded(child: ColoredBox(key: ValueKey('editor-stage'), color: Cinema.stage, child: SizedBox.expand())),
              EditorTransportBar(playing: false, soundOn: true, enabled: true, position: pos, duration: 12, onPlay: () {}, onToggleSound: () {}),
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 12),
                child: Column(children: [
                  SizedBox(height: 52, child: ColoredBox(color: Cinema.elevated)),
                  EditorVoiceoverLane(hasTrack: true),
                  EditorCaptionTrack(),
                ]),
              ),
              EditorToolDock(tools: [
                EditorTool(id: 'media-button', icon: Icons.perm_media_outlined, label: 'Media', onTap: () {}),
                EditorTool(id: 'tool-edit', icon: Icons.content_cut_rounded, label: 'Edit', onTap: () {}),
                EditorTool(id: 'tool-sound', icon: Icons.graphic_eq_rounded, label: 'Sound', onTap: () {}),
                EditorTool(id: 'tool-caption', icon: Icons.text_fields_rounded, label: 'Caption', onTap: () {}),
                EditorTool(id: 'tool-templates', icon: Icons.dashboard_customize_outlined, label: 'Templates', onTap: () {}),
                EditorTool(id: 'tool-more', icon: Icons.more_horiz_rounded, label: 'More', onTap: () {}),
              ]),
            ]);
          }),
        ),
      ));
      _noOverflow(tester);
      expect(tester.getSize(find.byKey(const ValueKey('editor-stage'))).height, greaterThan(size.height * 0.42));
      for (final label in ['Media', 'Edit', 'Sound', 'Caption', 'Templates', 'More']) {
        expect(find.text(label), findsWidgets);
      }

      await tester.pumpWidget(MaterialApp(
        theme: proStudioTheme(),
        home: Scaffold(
          body: Column(children: [
            const Expanded(child: ColoredBox(key: ValueKey('editor-stage'), color: Cinema.stage)),
            SizedBox(
              height: 240,
              child: EditorToolTray(
                title: 'Caption',
                onDone: () {},
                child: Column(children: [
                  EditorSubPills(
                    items: const [('text', 'Text'), ('style', 'Style'), ('scale', 'Scale & Date'), ('animate', 'Animate'), ('brand', 'Brand')],
                    selected: pane,
                    onSelect: (id) => pane = id,
                  ),
                  const Expanded(child: Center(child: Text('Publisher'))),
                ]),
              ),
            ),
          ]),
        ),
      ));
      _noOverflow(tester);
      expect(find.text('Scale & Date'), findsOneWidget);
      expect(find.text('Animate'), findsOneWidget);

      await tester.pumpWidget(MaterialApp(
        theme: proStudioTheme(),
        home: Scaffold(
          body: Column(children: [
            Expanded(
              child: CropOverlay(crop: const MediaCrop(left: 0.1, top: 0.1, right: 0.9, bottom: 0.9), onChanged: (_) {}, onChangeEnd: () {}),
            ),
            CropTrayBar(preset: 'Free', onPreset: (_) {}, onReset: () {}, onApply: () {}),
          ]),
        ),
      ));
      _noOverflow(tester);
      expect(find.byKey(const ValueKey('crop-overlay')), findsOneWidget);
      expect(find.text('Apply'), findsOneWidget);

      await tester.pumpWidget(const MaterialApp(
        home: ExportProgressStage(progress: 0.55, aspect: 4 / 5, label: 'Exporting'),
      ));
      _noOverflow(tester);
      expect(find.byKey(const ValueKey('export-progress-stage')), findsOneWidget);
      expect(find.text('55%'), findsOneWidget);
    });

    testWidgets('keyboard caption bar stays on screen at ${size.width.toInt()}x${size.height.toInt()}', (tester) async {
      await _phone(tester, size, keyboard: 300);
      final pub = TextEditingController(text: 'CHAMELEON');
      final head = TextEditingController(text: 'Headline');
      addTearDown(pub.dispose);
      addTearDown(head.dispose);
      await tester.pumpWidget(MaterialApp(
        theme: proStudioTheme(),
        home: Scaffold(
          resizeToAvoidBottomInset: true,
          body: Column(children: [
            const Expanded(child: ColoredBox(key: ValueKey('editor-stage'), color: Cinema.stage)),
            EditorCaptionInputBar(publisher: pub, headline: head, onPublisher: (_) {}, onHeadline: (_) {}, onDone: () {}),
          ]),
        ),
      ));
      await tester.pump();
      _noOverflow(tester);
      expect(find.byKey(const ValueKey('caption-keyboard-bar')), findsOneWidget);
      expect(find.byKey(const ValueKey('keyboard-headline')), findsOneWidget);
      final bar = tester.getRect(find.byKey(const ValueKey('caption-keyboard-bar')));
      expect(bar.bottom, lessThanOrEqualTo(size.height - 300 + 1));
      expect(tester.getSize(find.byKey(const ValueKey('editor-stage'))).height, greaterThan(size.height * 0.28));
    });
  }

  testWidgets('X link screen offers Paste and a clear fetch action', (tester) async {
    await _phone(tester, const Size(360, 780));
    await tester.pumpWidget(MaterialApp(
      theme: proStudioTheme(),
      home: XLinkScreen(outPath: () async => '/tmp/x.png', fetchPost: (_) async => throw StateError('no video')),
    ));
    await tester.pump();
    _noOverflow(tester);
    expect(find.byKey(const ValueKey('x-paste')), findsOneWidget);
    expect(find.byKey(const ValueKey('x-fetch')), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('x-url')), 'https://x.com/a/status/1');
    await tester.tap(find.byKey(const ValueKey('x-fetch')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byKey(const ValueKey('x-error')), findsOneWidget);
  });

  testWidgets('editor hubs stay usable on a small phone', (tester) async {
    await _phone(tester, const Size(360, 780));
    final dir = Directory.systemTemp.createTempSync('phone-editor');
    addTearDown(() => dir.deleteSync(recursive: true));
    final engine = ChameleonEngine.open()..openStore('${dir.path}/t.db');
    final state = AppState(engine);
    state.startDesign(DesignKind.photoGraphic);
    state.pendingPick = false;
    await tester.pumpWidget(MaterialApp(theme: proStudioTheme(), home: AppShell(state: state)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    _noOverflow(tester);
    expect(find.byKey(const ValueKey('editor-stage')).evaluate().isNotEmpty || find.byKey(const ValueKey('editor-empty-stage')).evaluate().isNotEmpty, isTrue);

    Future<void> openHub(String id) async {
      await tester.tap(find.byKey(ValueKey(id)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 280));
      _noOverflow(tester);
      expect(find.byKey(const ValueKey('editor-tool-tray')), findsOneWidget);
      final stage = find.byKey(const ValueKey('editor-stage')).evaluate().isNotEmpty ? find.byKey(const ValueKey('editor-stage')) : find.byKey(const ValueKey('editor-empty-stage'));
      expect(tester.getSize(stage).height, greaterThan(220));
    }

    await openHub('media-button');
    await tester.tap(find.byKey(const ValueKey('tool-done')));
    await tester.pump();
    await openHub('tool-edit');
    await tester.tap(find.byKey(const ValueKey('hub-pill-crop')));
    await tester.pump();
    _noOverflow(tester);
    expect(find.byKey(const ValueKey('crop-overlay')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('tool-done')));
    await tester.pump();
    await openHub('tool-sound');
    expect(find.textContaining('Audio mixing belongs to a video project'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('tool-done')));
    await tester.pump();
    await openHub('tool-caption');
    expect(find.text('Scale & Date'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('hub-pill-scale')));
    await tester.pump();
    _noOverflow(tester);
    await tester.tap(find.byKey(const ValueKey('tool-done')));
    await tester.pump();
    await openHub('tool-templates');
    await tester.tap(find.byKey(const ValueKey('tool-done')));
    await tester.pump();
    await openHub('tool-more');

    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pump();
    _noOverflow(tester);
  }, skip: skipCore != null);
}
