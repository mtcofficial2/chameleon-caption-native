import 'package:flutter/services.dart';

import 'ui/quote_edit.dart' show Highlight;

/// v2.1.10 quick highlight for a text field (tweet text, headline): the smart `==highlight==` toggle.
///
/// - A selected range is wrapped in `==...==`; if it is already highlighted (selection inside or including the markers) the markers are removed.
/// - A collapsed cursor on / next to a word wraps (or unwraps) that word.
/// - A collapsed cursor with no word (empty field, or between spaces) inserts `==highlight==` with the inner word selected, ready to type over.
/// The result keeps the selection on the changed text so a second tap toggles it back.
TextEditingValue toggleHighlight(TextEditingValue v) {
  final text = v.text;
  final sel = v.selection;
  final a = sel.isValid ? sel.start : text.length;
  final b = sel.isValid ? sel.end : text.length;
  final (next, s, e) = Highlight.toggle(text, a, b);
  if (next != text) return TextEditingValue(text: next, selection: TextSelection(baseOffset: s, extentOffset: e));
  // nothing to wrap: collapsed cursor (or whitespace-only selection) with no word under it
  const word = 'highlight';
  final at = (a > b ? a : b).clamp(0, text.length);
  final lead = at > 0 && !_space(text[at - 1]) ? ' ' : '';
  final out = text.replaceRange(at, at, '$lead==$word==');
  final start = at + lead.length + 2;
  return TextEditingValue(text: out, selection: TextSelection(baseOffset: start, extentOffset: start + word.length));
}

bool _space(String c) => c == ' ' || c == '\n' || c == '\t';

/// True when the selection / word under the cursor is currently highlighted (so the button can show its "on" state).
bool isHighlighted(TextEditingValue v) {
  final (next, _, _) = Highlight.toggle(v.text, v.selection.isValid ? v.selection.start : v.text.length, v.selection.isValid ? v.selection.end : v.text.length);
  return next != v.text && next.length < v.text.length;
}
