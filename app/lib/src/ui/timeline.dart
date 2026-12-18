import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'theme.dart';

/// Screen 3: precision filmstrip trim scrubber. Drag the In/Out handles to trim (written to /video/trimStart
/// and /video/trimEnd in the C++ document), drag anywhere else to scrub the native player's playhead.
class TrimBar extends StatefulWidget {
  const TrimBar({super.key, required this.duration, required this.start, required this.end, required this.position, required this.film, required this.onTrimStart, required this.onTrim, required this.onTrimEnd, required this.onSeek});
  final double duration, start, end;
  final ValueListenable<double> position;
  final List<String> film;
  final VoidCallback onTrimStart;
  final void Function(double start, double end) onTrim;
  final void Function(double start) onTrimEnd;
  final ValueChanged<double> onSeek;
  @override
  State<TrimBar> createState() => _TrimBarState();
}

enum _Drag { none, inHandle, outHandle, playhead }

class _TrimBarState extends State<TrimBar> {
  _Drag _drag = _Drag.none;
  static const _handle = 18.0;
  static const _h = 52.0;
  static const _hit = 44.0;

  double _t(double x, double w) => ((x - _handle) / (w - _handle * 2)).clamp(0.0, 1.0) * widget.duration;
  double _x(double t, double w) => _handle + (widget.duration <= 0 ? 0 : t / widget.duration) * (w - _handle * 2);

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, c) {
      final w = c.maxWidth;
      final xs = _x(widget.start, w), xe = _x(widget.end, w);
      return GestureDetector(
        key: const ValueKey('playhead'),
        behavior: HitTestBehavior.opaque,
        onHorizontalDragStart: (d) {
          final x = d.localPosition.dx;
          final ds = (x - (xs - _handle / 2)).abs(), de = (x - (xe + _handle / 2)).abs();
          if (ds < _hit && ds <= de) {
            _drag = _Drag.inHandle;
          } else if (de < _hit) {
            _drag = _Drag.outHandle;
          } else {
            _drag = _Drag.playhead;
          }
          HapticFeedback.selectionClick();
          if (_drag != _Drag.playhead) widget.onTrimStart();
        },
        onHorizontalDragUpdate: (d) {
          final t = _t(d.localPosition.dx, w);
          switch (_drag) {
            case _Drag.inHandle:
              widget.onTrim(t.clamp(0.0, widget.end - 0.5).toDouble(), widget.end);
            case _Drag.outHandle:
              widget.onTrim(widget.start, t.clamp(widget.start + 0.5, widget.duration).toDouble());
            case _Drag.playhead:
              widget.onSeek(t);
            case _Drag.none:
          }
        },
        onHorizontalDragEnd: (_) {
          if (_drag == _Drag.inHandle || _drag == _Drag.outHandle) widget.onTrimEnd(widget.start);
          _drag = _Drag.none;
        },
        onTapUp: (d) => widget.onSeek(_t(d.localPosition.dx, w)),
        child: SizedBox(
          height: _h,
          child: Stack(clipBehavior: Clip.none, children: [
            Positioned.fill(
              left: _handle,
              right: _handle,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: widget.film.isEmpty
                    ? const ColoredBox(color: Pro.control)
                    : Row(children: [for (final f in widget.film) Expanded(child: Image.file(File(f), fit: BoxFit.cover, height: _h, gaplessPlayback: true))]),
              ),
            ),
            // dim outside the selection
            Positioned(left: _handle, top: 0, bottom: 0, width: (xs - _handle).clamp(0.0, w), child: const ColoredBox(color: Color(0xB30A0B0D))),
            Positioned(left: xe, top: 0, bottom: 0, right: _handle, child: const ColoredBox(color: Color(0xB30A0B0D))),
            // selection outline
            Positioned(
              left: xs,
              width: (xe - xs).clamp(0.0, w),
              top: 0,
              bottom: 0,
              child: IgnorePointer(child: DecoratedBox(decoration: BoxDecoration(border: Border.symmetric(horizontal: BorderSide(color: Pro.accent, width: 2))))),
            ),
            _grip(xs - _handle, left: true),
            _grip(xe, left: false),
            ValueListenableBuilder<double>(
              valueListenable: widget.position,
              builder: (context, p, child) => Positioned(
                left: _x(p.clamp(0, widget.duration).toDouble(), w) - 1,
                top: -4,
                bottom: -4,
                child: IgnorePointer(child: Container(width: 2, decoration: BoxDecoration(color: Pro.text, borderRadius: BorderRadius.circular(1), boxShadow: const [BoxShadow(color: Color(0x88000000), blurRadius: 4)]))),
              ),
            ),
          ]),
        ),
      );
    });
  }

  Widget _grip(double x, {required bool left}) => Positioned(
        left: x,
        top: 0,
        bottom: 0,
        width: _handle,
        child: IgnorePointer(
          child: Container(
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: Pro.accent,
              borderRadius: left ? const BorderRadius.horizontal(left: Radius.circular(6)) : const BorderRadius.horizontal(right: Radius.circular(6)),
            ),
            child: Container(width: 2, height: 18, decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(1))),
          ),
        ),
      );
}
