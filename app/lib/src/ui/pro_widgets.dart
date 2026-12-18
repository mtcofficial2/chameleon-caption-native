import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../wave3b.dart';
import 'theme.dart';
import 'wave3b_widgets.dart';

/// Small building blocks shared by every Pro Studio screen and sheet.

/// Opens a clean dark bottom sheet that leaves the top of the canvas visible.
Future<T?> showProSheet<T>(BuildContext context, {required WidgetBuilder builder, double heightFactor = 0.62, bool dismissible = true}) {
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: true,
    isDismissible: dismissible,
    enableDrag: dismissible,
    showDragHandle: true,
    builder: (ctx) => Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(ctx).bottom),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * heightFactor),
        child: builder(ctx),
      ),
    ),
  );
}

class ProSheetHeader extends StatelessWidget {
  const ProSheetHeader({super.key, required this.title, this.trailing, this.onClose});
  final String title;
  final Widget? trailing;
  final VoidCallback? onClose;
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.fromLTRB(20, 0, 14, 12),
        decoration: const BoxDecoration(border: Border(bottom: Pro.hairline)),
        child: Row(children: [
          Expanded(child: Text(title, style: Pro.heading)),
          if (trailing != null) ...[trailing!, const SizedBox(width: 8)],
          ProIconButton(icon: Icons.close_rounded, tooltip: 'Close', onTap: onClose ?? () => Navigator.maybePop(context)),
        ]),
      );
}

/// Square hairline icon button (close, overflow, sync…).
class ProIconButton extends StatelessWidget {
  const ProIconButton({super.key, required this.icon, required this.onTap, this.tooltip, this.size = 36, this.color});
  final IconData icon;
  final VoidCallback? onTap;
  final String? tooltip;
  final double size;
  final Color? color;
  @override
  Widget build(BuildContext context) {
    final b = Material(
      color: Pro.control,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10), side: Pro.hairline),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: SizedBox(width: size, height: size, child: Icon(icon, size: 18, color: onTap == null ? Pro.text3 : (color ?? Pro.text))),
      ),
    );
    return tooltip == null ? b : Tooltip(message: tooltip!, child: b);
  }
}

/// Eyebrow-labelled block separated by hairlines: FRAME STYLE ........ Newsroom
class ProSection extends StatelessWidget {
  const ProSection({super.key, required this.label, required this.child, this.trailing, this.first = false});
  final String label;
  final Widget child;
  final Widget? trailing;
  final bool first;
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
        decoration: BoxDecoration(border: first ? null : const Border(top: Pro.hairline)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Expanded(child: Text(label.toUpperCase(), style: Pro.eyebrow)),
            if (trailing != null) DefaultTextStyle(style: Pro.mono, child: trailing!),
          ]),
          const SizedBox(height: 12),
          child,
        ]),
      );
}

/// Rounded hairline pill; accent outline + soft fill when on.
class ProPill extends StatelessWidget {
  const ProPill({super.key, required this.label, required this.on, required this.onTap, this.icon, this.dense = false});
  final String label;
  final bool on;
  final VoidCallback? onTap;
  final IconData? icon;
  final bool dense;
  @override
  Widget build(BuildContext context) => Material(
        color: on ? Pro.accentSoft : Pro.control,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(dense ? 999 : Pro.radius), side: BorderSide(color: on ? Pro.accent : Pro.line)),
        child: InkWell(
          borderRadius: BorderRadius.circular(dense ? 999 : Pro.radius),
          onTap: onTap == null
              ? null
              : () {
                  HapticFeedback.selectionClick();
                  onTap!();
                },
          child: Container(
            constraints: BoxConstraints(minHeight: dense ? 40 : 44),
            padding: EdgeInsets.symmetric(horizontal: dense ? 12 : 14),
            child: Row(mainAxisSize: MainAxisSize.min, mainAxisAlignment: MainAxisAlignment.center, children: [
              if (icon != null) ...[Icon(icon, size: 16, color: on ? Pro.accent : Pro.text2), const SizedBox(width: 6)],
              Text(label, style: TextStyle(fontFamily: Pro.font, fontSize: dense ? 12.5 : 13, fontWeight: FontWeight.w700, color: on ? Pro.text : Pro.text2)),
            ]),
          ),
        ),
      );
}

/// Label + tabular value + hairline slider.
class ProSlider extends StatelessWidget {
  const ProSlider({super.key, required this.label, required this.value, required this.min, required this.max, required this.format, required this.onChanged, this.onStart, this.onEnd});
  final String label;
  final double value, min, max;
  final String Function(double) format;
  final ValueChanged<double> onChanged;
  final VoidCallback? onStart, onEnd;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Expanded(child: Text(label, style: Pro.body.copyWith(color: Pro.text2, fontSize: 13))),
            Text(format(value), style: Pro.timecode.copyWith(fontSize: 12.5)),
          ]),
          SizedBox(
            height: 44,
            child: Slider(
              min: min,
              max: max,
              value: value.clamp(min, max),
              onChangeStart: (_) {
                HapticFeedback.selectionClick();
                onStart?.call();
              },
              onChangeEnd: (_) {
                HapticFeedback.selectionClick();
                onEnd?.call();
              },
              onChanged: onChanged,
            ),
          ),
        ]),
      );
}

/// Toggle row with an optional leading widget.
class ProToggle extends StatelessWidget {
  const ProToggle({super.key, required this.label, required this.value, required this.onChanged, this.leading, this.subtitle});
  final String label;
  final String? subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;
  final Widget? leading;
  @override
  Widget build(BuildContext context) => InkWell(
        onTap: () => onChanged(!value),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(children: [
            if (leading != null) ...[leading!, const SizedBox(width: 12)],
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(label, style: Pro.body),
                if (subtitle != null) Text(subtitle!, style: Pro.caption),
              ]),
            ),
            Switch(value: value, onChanged: onChanged),
          ]),
        ),
      );
}

Color hexColor(String hex) => Color(int.tryParse('ff${hex.replaceAll('#', '').padRight(6, '0').substring(0, 6)}', radix: 16) ?? 0xff0750ad);

/// Round colour swatches with an accent ring on the current one.
class ProSwatches extends StatelessWidget {
  const ProSwatches({super.key, required this.colors, required this.current, required this.onPick});
  final List<String> colors;
  final String current;
  final ValueChanged<String> onPick;
  @override
  Widget build(BuildContext context) => Wrap(spacing: 12, runSpacing: 12, children: [
        for (final c in colors)
          Semantics(
            button: true,
            selected: current.toLowerCase() == c.toLowerCase(),
            label: 'Colour $c',
            child: GestureDetector(
              onTap: () {
                HapticFeedback.selectionClick();
                onPick(c);
              },
              child: Container(
                width: 38,
                height: 38,
                padding: const EdgeInsets.all(3),
                decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: current.toLowerCase() == c.toLowerCase() ? Pro.accent : Colors.transparent, width: 2)),
                child: Container(decoration: BoxDecoration(shape: BoxShape.circle, color: hexColor(c), border: Border.all(color: Pro.line))),
              ),
            ),
          ),
        // v2.2.1: sample any colour straight from the photo / video frame while an editor is open
        if (EyedropperSource.current != null) EyedropperButton(onPick: onPick),
      ]);
}

/// Hairline surface card.
class ProCard extends StatelessWidget {
  const ProCard({super.key, required this.child, this.padding = const EdgeInsets.all(16), this.onTap, this.color = Pro.surface});
  final Widget child;
  final EdgeInsets padding;
  final VoidCallback? onTap;
  final Color color;
  @override
  Widget build(BuildContext context) => Material(
        color: color,
        shape: RoundedRectangleBorder(borderRadius: Pro.r12, side: Pro.hairline),
        clipBehavior: Clip.antiAlias,
        child: InkWell(onTap: onTap, child: Padding(padding: padding, child: child)),
      );
}

/// Small translucent badge used on thumbnails (aspect ratio, duration).
class ProBadge extends StatelessWidget {
  const ProBadge(this.label, {super.key, this.icon});
  final String label;
  final IconData? icon;
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
        decoration: BoxDecoration(color: const Color(0xCC0A0B0D), borderRadius: BorderRadius.circular(6), border: Border.all(color: Pro.line)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          if (icon != null) ...[Icon(icon, size: 11, color: Pro.text), const SizedBox(width: 3)],
          Text(label, style: const TextStyle(fontFamily: Pro.font, fontSize: 10.5, fontWeight: FontWeight.w700, color: Pro.text, fontFeatures: Pro.tabular)),
        ]),
      );
}

String clock(double s, {bool tenths = false}) {
  if (!s.isFinite || s < 0) s = 0;
  final whole = s.floor();
  final base = '${(whole ~/ 60).toString().padLeft(2, '0')}:${(whole % 60).toString().padLeft(2, '0')}';
  return tenths ? '$base.${((s - whole) * 10).floor()}' : base;
}

void proToast(BuildContext context, String msg, {String? actionLabel, VoidCallback? onAction}) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
      content: Text(msg),
      duration: Duration(seconds: onAction == null ? 4 : 8),
      action: onAction == null ? null : SnackBarAction(label: actionLabel ?? 'Open', onPressed: onAction),
    ));
}

Future<bool> proConfirm(BuildContext context, {required String title, required String body, String ok = 'Confirm', bool destructive = false}) async {
  final r = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(title),
      content: Text(body),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel', style: TextStyle(color: Pro.text2))),
        FilledButton(style: destructive ? FilledButton.styleFrom(backgroundColor: Pro.red) : null, onPressed: () => Navigator.pop(c, true), child: Text(ok)),
      ],
    ),
  );
  return r == true;
}

Future<String?> proPrompt(BuildContext context, {required String title, required String initial, int maxLength = 80, String ok = 'Save'}) {
  final c = TextEditingController(text: initial);
  return showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: TextField(controller: c, autofocus: true, maxLength: maxLength, decoration: const InputDecoration(counterText: '')),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel', style: TextStyle(color: Pro.text2))),
        FilledButton(onPressed: () => Navigator.pop(ctx, c.text.trim()), child: Text(ok)),
      ],
    ),
  );
}
