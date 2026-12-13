import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_state.dart';
import '../engine/engine.dart';
import '../wave3b.dart';
import 'pro_widgets.dart';
import 'theme.dart';

// ------------------------------------------------------------------ #3 eyedropper
/// Small eyedropper button shown next to colour swatches while an editor is open.
class EyedropperButton extends StatelessWidget {
  const EyedropperButton({super.key, required this.onPick, this.size = 38});
  final ValueChanged<String> onPick;
  final double size;

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        label: 'Eyedropper',
        child: InkWell(
          key: const ValueKey('eyedropper'),
          customBorder: const CircleBorder(),
          onTap: () => pickWithEyedropper(context, onPick),
          child: Container(
            width: size,
            height: size,
            decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: Pro.line), color: Pro.surface),
            child: Icon(Icons.colorize_rounded, size: size * 0.5),
          ),
        ),
      );
}

/// Opens the full-preview eyedropper on the editor's current picture and hands the picked '#rrggbb' to [onPick].
Future<void> pickWithEyedropper(BuildContext context, ValueChanged<String> onPick) async {
  final src = EyedropperSource.current;
  final img = src == null ? null : await src();
  if (!context.mounted) return;
  if (img == null) {
    proToast(context, 'Nothing to sample yet - add a photo or video first.');
    return;
  }
  final hex = await Navigator.of(context).push<String>(MaterialPageRoute(fullscreenDialog: true, builder: (_) => EyedropperScreen(image: img)));
  if (hex != null) onPick(hex);
}

/// Full-screen picker: drag or tap anywhere on the picture, a magnifier loupe shows the pixel, "Use color" applies it.
class EyedropperScreen extends StatefulWidget {
  const EyedropperScreen({super.key, required this.image});
  final SampleImage image;
  @override
  State<EyedropperScreen> createState() => _EyedropperScreenState();
}

class _EyedropperScreenState extends State<EyedropperScreen> {
  late Offset _px = Offset(widget.image.width / 2, widget.image.height / 2); // image pixel
  Offset? _touch; // local touch point (for the loupe)

  String get _hex => widget.image.hexAt(_px.dx.floor(), _px.dy.floor());

  void _at(Offset local, Rect fit) {
    final u = ((local.dx - fit.left) / fit.width).clamp(0.0, 1.0), v = ((local.dy - fit.top) / fit.height).clamp(0.0, 1.0);
    setState(() {
      _touch = Offset(local.dx.clamp(fit.left, fit.right), local.dy.clamp(fit.top, fit.bottom));
      _px = Offset(math.min(widget.image.width - 1.0, u * widget.image.width), math.min(widget.image.height - 1.0, v * widget.image.height));
    });
  }

  @override
  Widget build(BuildContext context) {
    final hex = _hex;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(title: const Text('Eyedropper'), backgroundColor: Colors.black),
      body: Column(children: [
        Expanded(
          child: LayoutBuilder(builder: (context, c) {
            final iw = widget.image.width.toDouble(), ih = widget.image.height.toDouble();
            final s = math.min(c.maxWidth / iw, c.maxHeight / ih);
            final fit = Rect.fromLTWH((c.maxWidth - iw * s) / 2, (c.maxHeight - ih * s) / 2, iw * s, ih * s);
            final touch = _touch ?? fit.center;
            return GestureDetector(
              key: const ValueKey('eyedropper-canvas'),
              behavior: HitTestBehavior.opaque,
              onPanDown: (d) => _at(d.localPosition, fit),
              onPanUpdate: (d) => _at(d.localPosition, fit),
              onTapUp: (d) => _at(d.localPosition, fit),
              child: Stack(children: [
                Positioned.fromRect(rect: fit, child: RawImage(image: widget.image.image, fit: BoxFit.fill, filterQuality: FilterQuality.medium)),
                Positioned(
                  left: (touch.dx - 56).clamp(0.0, math.max(0.0, c.maxWidth - 112)),
                  top: (touch.dy - 150).clamp(0.0, math.max(0.0, c.maxHeight - 112)),
                  child: CustomPaint(size: const Size(112, 112), painter: _LoupePainter(widget.image.image, _px, colorOfHex(hex))),
                ),
              ]),
            );
          }),
        ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
            child: Row(children: [
              Container(width: 40, height: 40, decoration: BoxDecoration(color: colorOfHex(hex), shape: BoxShape.circle, border: Border.all(color: Colors.white54, width: 2))),
              const SizedBox(width: 12),
              Expanded(child: Text(hex.toUpperCase(), key: const ValueKey('eyedropper-hex'), style: Pro.mono.copyWith(fontSize: 16, color: Colors.white))),
              FilledButton.icon(
                key: const ValueKey('eyedropper-use'),
                onPressed: () {
                  HapticFeedback.selectionClick();
                  Navigator.of(context).pop(hex);
                },
                icon: const Icon(Icons.check_rounded, size: 18),
                label: const Text('Use color'),
              ),
            ]),
          ),
        ),
      ]),
    );
  }
}

class _LoupePainter extends CustomPainter {
  _LoupePainter(this.image, this.px, this.color);
  final ui.Image image;
  final Offset px;
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    final r = size.width / 2;
    final circle = Path()..addOval(Rect.fromCircle(center: Offset(r, r), radius: r));
    canvas.save();
    canvas.clipPath(circle);
    const cells = 11.0; // 11 x 11 pixels magnified
    final src = Rect.fromCenter(center: px + const Offset(0.5, 0.5), width: cells, height: cells);
    canvas.drawImageRect(image, src, Offset.zero & size, Paint()..filterQuality = FilterQuality.none);
    canvas.restore();
    final cell = size.width / cells;
    canvas.drawRect(Rect.fromCenter(center: Offset(r, r), width: cell, height: cell), Paint()..style = PaintingStyle.stroke..strokeWidth = 2..color = Colors.white);
    canvas.drawOval(Rect.fromCircle(center: Offset(r, r), radius: r - 3), Paint()..style = PaintingStyle.stroke..strokeWidth = 6..color = color);
    canvas.drawOval(Rect.fromCircle(center: Offset(r, r), radius: r), Paint()..style = PaintingStyle.stroke..strokeWidth = 1.5..color = Colors.white);
  }

  @override
  bool shouldRepaint(_LoupePainter oldDelegate) => oldDelegate.px != px || oldDelegate.image != image;
}

// ------------------------------------------------------------------ colour row with custom hex + eyedropper
class ColorPickRow extends StatelessWidget {
  const ColorPickRow({super.key, required this.current, required this.onPick, this.colors = annotationColors, this.prefix = 'c'});
  final String current;
  final ValueChanged<String> onPick;
  final List<String> colors;
  final String prefix;
  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        ProSwatches(colors: colors, current: current, onPick: onPick),
        const SizedBox(height: 8),
        TextFormField(
          key: ValueKey('$prefix-hex-$current'),
          initialValue: current,
          decoration: const InputDecoration(labelText: 'Custom hex', isDense: true),
          onFieldSubmitted: (t) {
            final h = parseHexInput(t);
            if (h != null) onPick(h);
          },
        ),
      ]);
}

// ------------------------------------------------------------------ #4 rotate / flip
class BgTransformSection extends StatelessWidget {
  const BgTransformSection({super.key, required this.session, required this.onChanged, required this.refresh, this.isVideo = false});
  final EditorSession session;
  final VoidCallback onChanged, refresh;
  final bool isVideo;

  void _put(BgXform t) {
    HapticFeedback.selectionClick();
    if (session.set('/bgTransform', t.toJson())) {
      onChanged();
      refresh();
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = BgXform.of(session.document);
    final state = t.identity ? 'Original' : '${t.rotation}°${t.flipH ? ' · H' : ''}${t.flipV ? ' · V' : ''}';
    return ProSection(
      key: const ValueKey('bg-transform-section'),
      label: isVideo ? 'Rotate & flip video' : 'Rotate & flip photo',
      trailing: Text(state, key: const ValueKey('bg-transform-state'), style: Pro.mono.copyWith(fontSize: 11)),
      child: Wrap(spacing: 8, runSpacing: 8, children: [
        ProPill(key: const ValueKey('bg-rotate'), dense: true, on: false, icon: Icons.rotate_90_degrees_cw_outlined, label: 'Rotate 90°', onTap: () => _put(t.rotated())),
        ProPill(key: const ValueKey('bg-flip-h'), dense: true, on: t.flipH, icon: Icons.flip_rounded, label: 'Flip horizontal', onTap: () => _put(t.toggledH())),
        ProPill(key: const ValueKey('bg-flip-v'), dense: true, on: t.flipV, icon: Icons.flip_rounded, label: 'Flip vertical', onTap: () => _put(t.toggledV())),
        if (!t.identity) ProPill(key: const ValueKey('bg-transform-reset'), dense: true, on: false, icon: Icons.restart_alt_rounded, label: 'Reset', onTap: () => _put(const BgXform())),
      ]),
    );
  }
}

/// Live preview of a rotated / mirrored clip: mirrors about the centre around a clockwise RotatedBox.
Widget bgTransformed(BgXform t, Widget child) {
  if (t.identity) return child;
  final rotated = t.quarterTurns == 0 ? child : RotatedBox(quarterTurns: t.quarterTurns, child: child);
  if (!t.flipH && !t.flipV) return rotated;
  return Transform(alignment: Alignment.center, transform: Matrix4.diagonal3Values(t.mirrorX, t.mirrorY, 1), child: rotated);
}

// ------------------------------------------------------------------ #5 headline tools
class HeadlineTools extends StatelessWidget {
  const HeadlineTools({super.key, required this.controller, required this.onApply});
  final TextEditingController controller;
  final ValueChanged<String> onApply;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<TextEditingValue>(
        valueListenable: controller,
        builder: (context, v, _) {
          final st = HeadlineStats.of(v.text);
          Widget chip(HeadlineCase c, String label) => ActionChip(
                key: ValueKey('case-${c.name}'),
                label: Text(label),
                visualDensity: VisualDensity.compact,
                onPressed: v.text.isEmpty
                    ? null
                    : () {
                        final next = applyHeadlineCase(v.text, c);
                        if (next == v.text) return;
                        HapticFeedback.selectionClick();
                        controller.value = TextEditingValue(text: next, selection: TextSelection.collapsed(offset: next.length));
                        onApply(next);
                      },
              );
          return Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Wrap(spacing: 6, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
              chip(HeadlineCase.upper, 'UPPER'),
              chip(HeadlineCase.title, 'Title'),
              chip(HeadlineCase.sentence, 'Sentence'),
              Tooltip(
                message: st.hint ?? 'Characters and words (==highlight== markers not counted)',
                child: Text(st.label, key: const ValueKey('headline-counter'), style: Pro.caption.copyWith(color: st.isLong ? Pro.red : null)),
              ),
              if (st.hint != null) Text(st.hint!, key: const ValueKey('headline-long-hint'), style: Pro.caption.copyWith(color: Pro.red)),
            ]),
          );
        },
      );
}

// ------------------------------------------------------------------ #1 + #2 shapes & text layers
Future<void> showAnnotationsSheet(BuildContext context, {required AppState state, required EditorSession session, required VoidCallback onChanged, bool text = false}) =>
    showProSheet(context, heightFactor: 0.7, builder: (_) => Material(
          color: Colors.transparent,
          child: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 24), children: [
            AnnotationsSection(state: state, session: session, onChanged: onChanged, startWithText: text),
          ]),
        ));

class AnnotationsSection extends StatefulWidget {
  const AnnotationsSection({super.key, required this.state, required this.session, required this.onChanged, this.startWithText = false});
  final AppState state;
  final EditorSession session;
  final VoidCallback onChanged;
  final bool startWithText;
  @override
  State<AnnotationsSection> createState() => _AnnotationsSectionState();
}

class _AnnotationsSectionState extends State<AnnotationsSection> {
  EditorSession get s => widget.session;
  late bool _textMode = widget.startWithText;
  String? _selected; // overlay id of the selected shape / text layer
  ShapeSpec _shape = const ShapeSpec();
  TextLayerSpec _text = const TextLayerSpec();
  final _textCtl = TextEditingController(text: const TextLayerSpec().text);
  bool _busy = false;
  bool _again = false;
  String? _note;

  @override
  void dispose() {
    _textCtl.dispose();
    super.dispose();
  }

  void _select(String id, LayerMeta m) {
    setState(() {
      _selected = id;
      _textMode = m.isText;
      if (m.isText) {
        _text = m.textSpec;
        _textCtl.text = _text.text;
      } else {
        _shape = m.shape;
      }
    });
  }

  Future<void> _apply({required bool asNew}) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final id = await putLayer(widget.state, s,
          overlayId: asNew ? null : _selected, shape: _textMode ? null : _shape, text: _textMode ? _text.copyWith(text: _textCtl.text) : null);
      _note = id == null ? 'Could not add the layer' : (asNew ? (_textMode ? 'Text layer added' : 'Shape added') : 'Updated in place');
      if (id != null) _selected = id;
      widget.onChanged();
    } on Object catch (e) {
      _note = 'Could not render: $e';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Live restyle of the selected layer; changes made while one renders are applied once it finishes (last wins).
  Future<void> _restyle() async {
    if (_selected == null) return;
    if (_busy) {
      _again = true;
      return;
    }
    await _apply(asNew: false);
    if (_again && mounted) {
      _again = false;
      await _restyle();
    }
  }

  void _setShape(ShapeSpec v) {
    setState(() => _shape = v);
    if (_selected != null && !_textMode) _restyle();
  }

  void _setText(TextLayerSpec v) {
    setState(() => _text = v);
    if (_selected != null && _textMode) _restyle();
  }

  String _pct(double v) => '${(v * 100).round()}%';

  @override
  Widget build(BuildContext context) {
    final layers = annotationLayers(widget.state.engine, s.document);
    final sel = layers.where((l) => l.$1['id'] == _selected).firstOrNull;
    if (_selected != null && sel == null) _selected = null;
    return ProSection(
      key: const ValueKey('annotations-section'),
      label: 'Shapes, arrows & text layers',
      trailing: Text('${layers.length} on canvas', style: Pro.mono.copyWith(fontSize: 11)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        SegmentedButton<bool>(
          segments: const [
            ButtonSegment(value: false, icon: Icon(Icons.north_east_rounded, size: 18), label: Text('Shape / arrow')),
            ButtonSegment(value: true, icon: Icon(Icons.text_fields_rounded, size: 18), label: Text('Text layer')),
          ],
          selected: {_textMode},
          onSelectionChanged: (v) => setState(() {
            _textMode = v.first;
            _selected = null;
          }),
        ),
        if (layers.isNotEmpty) ...[
          const SizedBox(height: 10),
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (final (i, (o, m)) in layers.indexed)
              ChoiceChip(
                key: ValueKey('layer-chip-$i'),
                avatar: Icon(m.isText ? Icons.text_fields_rounded : Icons.north_east_rounded, size: 16),
                label: Text(m.isText ? (m.textSpec.text.length > 14 ? '${m.textSpec.text.substring(0, 14)}…' : m.textSpec.text) : shapeLabels[m.shape.kind]!),
                selected: o['id'] == _selected,
                onSelected: (_) => _select(o['id'] as String, m),
              ),
          ]),
        ],
        const SizedBox(height: 12),
        if (_textMode) ..._textControls() else ..._shapeControls(),
        const SizedBox(height: 12),
        Wrap(spacing: 8, runSpacing: 8, children: [
          FilledButton.icon(
            key: ValueKey(_textMode ? 'add-text-layer' : 'add-shape'),
            onPressed: _busy ? null : () => _apply(asNew: true),
            icon: Icon(_textMode ? Icons.add_comment_outlined : Icons.add_rounded, size: 18),
            label: Text(_textMode ? 'Add text layer' : 'Add shape'),
          ),
          if (_selected != null) ...[
            if (_textMode)
              OutlinedButton.icon(
                key: const ValueKey('update-text-layer'),
                onPressed: _busy ? null : () => _apply(asNew: false),
                icon: const Icon(Icons.check_rounded, size: 18),
                label: const Text('Update text'),
              ),
            OutlinedButton.icon(
              key: const ValueKey('layer-duplicate'),
              onPressed: () {
                final id = duplicateLayer(widget.state, s, _selected!);
                if (id != null) {
                  _selected = id;
                  widget.onChanged();
                  setState(() => _note = 'Duplicated');
                }
              },
              icon: const Icon(Icons.copy_rounded, size: 18),
              label: const Text('Duplicate'),
            ),
            OutlinedButton.icon(
              key: const ValueKey('layer-delete'),
              onPressed: () {
                if (deleteLayer(s, _selected!)) {
                  _selected = null;
                  widget.onChanged();
                  setState(() => _note = 'Deleted (Undo brings it back)');
                }
              },
              icon: const Icon(Icons.delete_outline_rounded, size: 18, color: Pro.red),
              label: const Text('Delete'),
            ),
          ],
        ]),
        if (_note != null) Padding(padding: const EdgeInsets.only(top: 6), child: Text(_note!, key: const ValueKey('annotations-note'), style: Pro.caption)),
        const Padding(
          padding: EdgeInsets.only(top: 8),
          child: Text('Drag, pinch and rotate layers right on the canvas. They are crisp PNG stickers in the C++ core, so preview, PNG / JPEG and MP4 match.', style: Pro.caption),
        ),
      ]),
    );
  }

  List<Widget> _shapeControls() => [
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final k in ShapeKind.values)
            ProPill(key: ValueKey('shape-${k.name}'), dense: true, on: _shape.kind == k, label: shapeLabels[k]!, onTap: () => _setShape(_shape.copyWith(kind: k))),
        ]),
        const SizedBox(height: 10),
        const Text('Stroke colour', style: Pro.caption),
        const SizedBox(height: 6),
        ColorPickRow(prefix: 'shape-stroke', current: _shape.color, onPick: (c) => _setShape(_shape.copyWith(color: c))),
        ProSlider(
          label: 'Thickness',
          value: _shape.stroke,
          min: 4,
          max: 80,
          format: (v) => v.round().toString(),
          onChanged: (v) => setState(() => _shape = _shape.copyWith(stroke: v.roundToDouble())),
          onEnd: () => _setShape(_shape),
        ),
        if (_shape.kind == ShapeKind.circle || _shape.kind == ShapeKind.rect) ...[
          ProToggle(key: const ValueKey('shape-fill'), label: 'Fill', value: _shape.fill, onChanged: (b) => _setShape(_shape.copyWith(fill: b))),
          if (_shape.fill) ...[
            ColorPickRow(prefix: 'shape-fill', current: _shape.fillColor, onPick: (c) => _setShape(_shape.copyWith(fillColor: c))),
            ProSlider(
              label: 'Fill opacity',
              value: _shape.fillOpacity,
              min: 0,
              max: 1,
              format: _pct,
              onChanged: (v) => setState(() => _shape = _shape.copyWith(fillOpacity: (v * 100).round() / 100)),
              onEnd: () => _setShape(_shape),
            ),
          ],
        ],
      ];

  List<Widget> _textControls() => [
        TextField(
          key: const ValueKey('text-layer-input'),
          controller: _textCtl,
          minLines: 1,
          maxLines: 4,
          decoration: const InputDecoration(labelText: 'Text', alignLabelWithHint: true),
        ),
        const SizedBox(height: 10),
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final (id, label, _) in textLayerFonts)
            ProPill(key: ValueKey('text-font-$id'), dense: true, on: _text.font == id, label: label, onTap: () => _setText(_text.copyWith(font: id))),
        ]),
        const SizedBox(height: 8),
        Row(children: [
          IconButton.outlined(key: const ValueKey('text-bold'), isSelected: _text.bold, onPressed: () => _setText(_text.copyWith(bold: !_text.bold)), icon: const Icon(Icons.format_bold_rounded)),
          const SizedBox(width: 6),
          IconButton.outlined(key: const ValueKey('text-italic'), isSelected: _text.italic, onPressed: () => _setText(_text.copyWith(italic: !_text.italic)), icon: const Icon(Icons.format_italic_rounded)),
          const SizedBox(width: 12),
          Expanded(
            child: SegmentedButton<String>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(value: 'left', icon: Icon(Icons.format_align_left_rounded, size: 18)),
                ButtonSegment(value: 'center', icon: Icon(Icons.format_align_center_rounded, size: 18)),
                ButtonSegment(value: 'right', icon: Icon(Icons.format_align_right_rounded, size: 18)),
              ],
              selected: {_text.align},
              onSelectionChanged: (v) => _setText(_text.copyWith(align: v.first)),
            ),
          ),
        ]),
        const SizedBox(height: 10),
        const Text('Text colour', style: Pro.caption),
        const SizedBox(height: 6),
        ColorPickRow(prefix: 'text-color', current: _text.color, onPick: (c) => _setText(_text.copyWith(color: c))),
        ProToggle(key: const ValueKey('text-box'), label: 'Background box', value: _text.box, onChanged: (b) => _setText(_text.copyWith(box: b))),
        if (_text.box) ...[
          ColorPickRow(prefix: 'text-box-color', current: _text.boxColor, onPick: (c) => _setText(_text.copyWith(boxColor: c))),
          ProSlider(
            label: 'Corner radius',
            value: _text.radius,
            min: 0,
            max: 1,
            format: _pct,
            onChanged: (v) => setState(() => _text = _text.copyWith(radius: (v * 100).round() / 100)),
            onEnd: () => _setText(_text),
          ),
        ],
      ];
}
