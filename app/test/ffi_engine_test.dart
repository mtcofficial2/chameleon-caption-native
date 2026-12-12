import 'dart:convert';
import 'dart:io';

import 'package:chameleon_studio/src/engine/engine.dart';
import 'package:flutter_test/flutter_test.dart';

/// Runs against the real C++ core when CHAMELEON_CORE_LIB points at the built library.
void main() {
  final lib = Platform.environment['CHAMELEON_CORE_LIB'];
  final skip = (lib == null || lib.isEmpty) ? 'set CHAMELEON_CORE_LIB to run against the native core' : null;

  test('dart:ffi drives the C++ core: fonts, edit, undo, async preview, PNG export, store', () async {
    final engine = ChameleonEngine.open();
    expect(engine.available, isTrue);
    for (final w in [400, 600, 700]) {
      expect(engine.registerFont('sans', w, File('assets/fonts/Roboto-$w.ttf').readAsBytesSync()), isTrue);
    }
    expect(engine.textBackend, 2);
    final dir = Directory.systemTemp.createTempSync('cc_dart');
    engine.openStore('${dir.path}/t.db');

    final s = engine.newDocument(DesignKind.captionCard);
    final hi = (s.document['blocks'] as List).indexWhere((b) => b['role'] == 'headline');
    expect(s.set('/blocks/$hi/text', 'Kampala floods ease'), isTrue);
    expect(s.set('/overlay/radius', 999), isFalse);
    expect(s.lastError, isNotNull);
    expect(s.canUndo, isTrue);

    final sw = Stopwatch()..start();
    s.requestPreview(540, 960);
    PreviewFrame? f;
    while (f == null && sw.elapsedMilliseconds < 5000) {
      await Future<void>.delayed(const Duration(milliseconds: 2));
      f = s.takePreview();
    }
    expect(f, isNotNull);
    // ignore: avoid_print
    print('preview ${f!.width}x${f.height} render=${f.renderMs.toStringAsFixed(1)}ms wall=${sw.elapsedMilliseconds}ms');
    expect(f.rgba.length, f.width * f.height * 4);

    final thumb = s.renderNow(240, 300);
    expect(thumb, isNotNull);
    expect(thumb!.rgba.length, thumb.width * thumb.height * 4);
    expect(thumb.width, lessThanOrEqualTo(240));
    final out = '${dir.path}/card.png';
    expect(await s.exportPng(out), isNull);
    expect(File(out).lengthSync(), greaterThan(1000));

    engine.saveDesign(s.toJson());
    final id = s.document['id'] as String;
    expect(engine.listDesigns().any((d) => d['id'] == id), isTrue);
    expect(jsonDecode(engine.loadDesign(id)!)['id'], id);
    engine.deleteDesign(id);
    expect(engine.listDesigns().any((d) => d['id'] == id), isFalse);

    s.undo();
    final photo = engine.newDocument(DesignKind.photoGraphic);
    expect(s.applyTemplate(photo.makeTemplate('Look')), isTrue); // unified templates keep the kind
    expect(s.document['kind'], 'caption-card');
    s.dispose();
    photo.dispose();
  }, skip: skip);
}
