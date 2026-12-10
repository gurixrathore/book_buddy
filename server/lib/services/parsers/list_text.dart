/// Writes HTML lists into reading text so they stay lists: each item
/// starts with its marker ("1." in a numbered list; "•", "◦", "▪" by
/// depth in a bulleted one), after one tab per level of nesting below the
/// first. Later paragraphs of the same item start with tabs only, one per
/// level, so they stay indented under it. The reader turns these back
/// into indented list items.
library;

import 'package:html/dom.dart' as dom;

class ListTextWriter {
  ListTextWriter(this.buffer);

  final StringSink buffer;
  int _pendingIndent = 0;
  String? _pendingMarker;

  static const _bullets = ['•', '◦', '▪'];

  /// Writes a run of (whitespace-collapsed) text.
  void text(String collapsed) {
    final pending = _pendingMarker != null || _pendingIndent > 0;
    if (!pending) {
      buffer.write(collapsed);
      return;
    }
    // Hold the marker until the item's text actually starts.
    if (collapsed.trim().isEmpty) return;
    buffer.write('\t' * _pendingIndent);
    if (_pendingMarker != null) buffer.write('$_pendingMarker ');
    buffer.write(collapsed.trimLeft());
    _pendingMarker = null;
    _pendingIndent = 0;
  }

  /// Call when entering an element, before its children.
  void open(dom.Element element) {
    if (element.localName != 'li') return;
    final depth = _depth(element);
    _pendingIndent = depth - 1;
    _pendingMarker = _marker(element, depth);
  }

  /// Call after an element's children and its paragraph break, for block
  /// elements: text that follows inside the same list item is indented.
  void closeBlock(dom.Element element) {
    final depth = _depth(element);
    _pendingMarker = null;
    _pendingIndent = element.localName == 'li' ? depth - 1 : depth;
  }

  /// List items this element is in (itself included).
  static int _depth(dom.Element element) {
    var depth = 0;
    for (dom.Element? e = element; e != null; e = e.parent) {
      if (e.localName == 'li') depth++;
    }
    return depth;
  }

  static String _marker(dom.Element li, int depth) {
    final list = li.parent;
    if (list?.localName == 'ol') {
      final start = int.tryParse(list!.attributes['start'] ?? '') ?? 1;
      final items = list.children.where((c) => c.localName == 'li').toList();
      return '${start + items.indexOf(li)}.';
    }
    return _bullets[(depth - 1) % _bullets.length];
  }
}
