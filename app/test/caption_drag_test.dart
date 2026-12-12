import 'package:chameleon_studio/src/engine/engine.dart';
import 'package:chameleon_studio/src/ui/caption_drag.dart';
import 'package:flutter_test/flutter_test.dart';

/// Records every call a drag could make into the C++ core.
class _CountingSession implements EditorSession {
  final calls = <String>[];
  final values = <String, Object?>{};
  int groupDepth = 0, groups = 0;

  @override
  bool set(String pointer, Object? value) {
    calls.add('set $pointer');
    values[pointer] = value;
    return true;
  }

  @override
  void beginGroup() {
    calls.add('begin');
    groupDepth++;
  }

  @override
  void endGroup() {
    calls.add('end');
    groupDepth--;
    groups++;
  }

  @override
  void requestPreview(int maxW, int maxH) => calls.add('preview');

  @override
  Future<CaptionLayers?> renderLayers(int maxW, int maxH) async {
    calls.add('layers');
    return null;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) {
    calls.add('other');
    return null;
  }
}

// 1080x1920 frame, 648x300 card at (216, 1194) -> centre (0.5, 0.7); preview shown at 0.25x.
Map<String, dynamic> _layout() => {
      'frame': {'width': 1080, 'height': 1920},
      'card': {'x': 216, 'y': 1194, 'width': 648, 'height': 300, 'radius': 18},
      'drag': {'minX': 0, 'maxX': 432, 'minY': 0, 'maxY': 1620},
    };

void main() {
  test('follows the finger 1:1 in X and Y via the offset only', () {
    final d = CaptionDrag.fromLayout(_layout(), 0.25);
    d.update(const Offset(-20, -100)); // screen px -> -80, -400 frame units
    expect(d.offset.value, const Offset(-20, -100));
    expect(d.left, 136);
    expect(d.top, 794);
    expect(d.centre.x, closeTo((136 + 324) / 1080, 1e-4));
    expect(d.centre.y, closeTo((794 + 150) / 1920, 1e-4));
    d.dispose();
  });

  test('clamps inside the frame on every side and picks up again when the finger returns', () {
    final d = CaptionDrag.fromLayout(_layout(), 0.25);
    d.update(const Offset(-500, -900));
    expect(d.left, 0);
    expect(d.top, 0);
    expect(d.offset.value, const Offset(-54, -298.5));
    d.update(const Offset(2000, 2000));
    expect(d.left, 432);
    expect(d.top, 1620);
    expect(d.centre.x, closeTo((432 + 324) / 1080, 1e-4));
    expect(d.centre.y, closeTo((1620 + 150) / 1920, 1e-4));
    d.dispose();
  });

  test('quote cards honour the core drag bounds (between header and footer)', () {
    final l = _layout()..['drag'] = {'minX': 0, 'maxX': 432, 'minY': 260, 'maxY': 1400};
    final d = CaptionDrag.fromLayout(l, 0.25);
    d.update(const Offset(0, -1000));
    expect(d.top, 260);
    d.update(const Offset(0, 5000));
    expect(d.top, 1400);
    d.dispose();
  });

  test('no engine calls mid-drag; ONE grouped commit on release', () {
    final s = _CountingSession();
    final d = CaptionDrag.fromLayout(_layout(), 0.25);
    var notified = 0;
    d.offset.addListener(() => notified++);
    for (var i = 0; i < 240; i++) {
      d.update(const Offset(0.2, -0.75)); // two seconds of 120 Hz moves
    }
    expect(s.calls, isEmpty, reason: 'pointer moves must never reach the C++ core');
    expect(notified, 240);
    expect(d.commit(s, isVideo: true), isTrue);
    expect(s.calls, ['begin', 'set /video/captionX', 'set /video/captionY', 'end']);
    expect(s.groups, 1);
    expect(s.groupDepth, 0);
    expect(s.values['/video/captionX'], closeTo((216 + 192 + 324) / 1080, 1e-4));
    expect(s.values['/video/captionY'], closeTo((1194 - 720 + 150) / 1920, 1e-4));
    d.dispose();
  });

  test('photo posts commit centerX/centerY; a tap without movement writes nothing', () {
    final s = _CountingSession();
    final d = CaptionDrag.fromLayout(_layout(), 0.25);
    expect(d.commit(s, isVideo: false), isFalse);
    expect(s.calls, isEmpty);
    d.update(const Offset(10, 10));
    expect(d.commit(s, isVideo: false), isTrue);
    expect(s.calls, ['begin', 'set /overlay/centerX', 'set /overlay/centerY', 'end']);
    d.dispose();
  });

  test('pinch scales on the GPU and commits captionScale in the same edit', () {
    final s = _CountingSession();
    final d = CaptionDrag.fromLayout(_layout(), 0.25, startScale: 1);
    d.pinch(1.2);
    d.update(const Offset(4, 0));
    expect(d.scale.value, closeTo(1.2, 1e-9));
    expect(s.calls, isEmpty);
    d.pinch(3); // clamped
    expect(d.captionScale, 1.25);
    expect(d.commit(s, isVideo: true), isTrue);
    expect(s.calls, ['begin', 'set /video/captionX', 'set /video/captionY', 'set /overlay/captionScale', 'end']);
    expect(s.values['/overlay/captionScale'], 1.25);
    expect(d.transform().getMaxScaleOnAxis(), closeTo(1.25, 1e-9));
    d.dispose();
  });

  test('missing drag bounds fall back to the full frame (older cores)', () {
    final l = _layout()..remove('drag');
    final d = CaptionDrag.fromLayout(l, 1);
    d.update(const Offset(5000, 5000));
    expect(d.left, 432);
    expect(d.top, 1620);
    d.dispose();
  });

  test('reset position: video default and photo slider height', () {
    final v = defaultCaptionPosition({'video': <String, dynamic>{}, 'overlay': <String, dynamic>{}}, _layout());
    expect((v.px, v.py, v.x, v.y), ('/video/captionX', '/video/captionY', 0.5, 0.7));
    final p = defaultCaptionPosition({'overlay': <String, dynamic>{'topPercent': 5}}, _layout());
    expect((p.px, p.py, p.x), ('/overlay/centerX', '/overlay/centerY', 0.5));
    expect(p.y, closeTo((96 + 150) / 1920, 1e-4));
  });
}
