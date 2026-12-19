import 'package:chameleon_studio/src/ui/export_progress_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('preview rectangle follows 9:16, 4:5, 1:1 and 16:9', () {
    const box = Size(360, 640);
    final tall = exportPreviewSize(box, exportAspectRatio('9/16'));
    final portrait = exportPreviewSize(box, exportAspectRatio('4/5'));
    final square = exportPreviewSize(box, exportAspectRatio('1/1'));
    final wide = exportPreviewSize(box, exportAspectRatio('16/9'));
    expect(tall.height, greaterThan(tall.width));
    expect(portrait.height, greaterThan(portrait.width));
    expect(square.width, closeTo(square.height, 0.5));
    expect(wide.width, greaterThan(wide.height));
    expect(tall.height / tall.width, closeTo(16 / 9, 0.02));
    expect(wide.width / wide.height, closeTo(16 / 9, 0.02));
  });

  test('perimeter path starts at the top centre and is closed', () {
    final path = exportPerimeterPath(const Size(180, 320));
    final metric = path.computeMetrics().first;
    final start = metric.getTangentForOffset(0)!.position;
    expect(start.dx, closeTo(90, 1));
    expect(start.dy, lessThan(8));
    expect(metric.length, greaterThan(800));
  });

  testWidgets('export screen adapts the rectangle and paints perimeter progress', (tester) async {
    tester.view.physicalSize = const Size(1080, 1920);
    tester.view.devicePixelRatio = 2.5;
    addTearDown(tester.view.reset);

    Future<Size> pump(double aspect, double progress) async {
      await tester.pumpWidget(MaterialApp(
        home: ExportProgressView(
          aspectRatio: aspect,
          progress: progress,
          status: 'Exporting video… Keep Chameleon Studio open',
          onCancel: () {},
        ),
      ));
      await tester.pump();
      return tester.getSize(find.byKey(const ValueKey('export-preview-rect')));
    }

    final tall = await pump(9 / 16, 0.68);
    expect(tall.height, greaterThan(tall.width));
    expect(find.text('68%'), findsOneWidget);
    expect(find.text('Exporting video… Keep Chameleon Studio open'), findsOneWidget);
    expect(find.byKey(const ValueKey('export-progress-cancel')), findsOneWidget);
    expect(find.byType(CustomPaint), findsWidgets);
    final scaffold = tester.widget<Scaffold>(find.byKey(const ValueKey('export-progress-screen')));
    expect(scaffold.backgroundColor, exportProgressBg);
    expect(scaffold.backgroundColor, isNot(Colors.white));
    expect(scaffold.backgroundColor, isNot(const Color(0xFFFFFFFF)));
    final fallback = tester.widget<ColoredBox>(find.byKey(const ValueKey('export-preview-fallback')));
    expect(fallback.color, exportPreviewFallback);
    expect(fallback.color, isNot(Colors.white));

    final square = await pump(1, 0.2);
    expect(square.width, closeTo(square.height, 1));

    final wide = await pump(16 / 9, 1);
    expect(wide.width, greaterThan(wide.height));
  });

  testWidgets('completion state offers Share and Done', (tester) async {
    var shared = 0, closed = 0;
    await tester.pumpWidget(MaterialApp(
      home: ExportProgressView(
        aspectRatio: 9 / 16,
        progress: 1,
        status: 'Saved MP4',
        done: true,
        onShare: () => shared++,
        onDone: () => closed++,
      ),
    ));
    expect(find.text('100%'), findsOneWidget);
    expect(find.text('Saved'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('export-progress-share')));
    await tester.tap(find.byKey(const ValueKey('export-progress-done')));
    expect(shared, 1);
    expect(closed, 1);
  });

  testWidgets('export screen stays dark and updates the live percentage', (tester) async {
    tester.view.physicalSize = const Size(1080, 1920);
    tester.view.devicePixelRatio = 2.5;
    addTearDown(tester.view.reset);
    final progress = ValueNotifier<double>(0);
    addTearDown(progress.dispose);

    await tester.pumpWidget(MaterialApp(
      home: ValueListenableBuilder<double>(
        valueListenable: progress,
        builder: (_, p, __) => ExportProgressView(
          aspectRatio: 9 / 16,
          progress: p,
          status: 'Exporting video… Keep Chameleon Studio open',
          onCancel: () {},
        ),
      ),
    ));
    expect(find.text('0%'), findsOneWidget);
    expect(find.byKey(const ValueKey('export-preview-rect')), findsOneWidget);
    expect(find.byType(CustomPaint), findsWidgets);
    final bg = tester.widget<Scaffold>(find.byKey(const ValueKey('export-progress-screen'))).backgroundColor;
    expect(bg, const Color(0xFF0A0B0F));
    expect(bg, isNot(Colors.white));

    progress.value = 0.42;
    await tester.pump();
    expect(find.text('42%'), findsOneWidget);
    progress.value = 1;
    await tester.pump();
    expect(find.text('100%'), findsOneWidget);
  });
}
