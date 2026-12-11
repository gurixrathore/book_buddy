// Moving between a chapter's stored text and the same chapter as the EPUB
// renders it.
//
// Both are reduced to their letters and digits, lowercased (the "key"):
// spacing, line breaks and markup differ between the two, the words mostly
// don't. The two keys are lined up once per chapter, skipping what only
// one side has (list numbers the parser wrote out, text the parser
// dropped), and both directions use that one alignment, so switching back
// and forth stays put.

final _keyChar = RegExp(r'[\p{L}\p{N}]', unicode: true);

/// The letters and digits of a text, lowercased, and where each came from.
class TextKey {
  factory TextKey(String text) {
    final key = StringBuffer();
    final charAt = <int>[];
    for (final m in _keyChar.allMatches(text)) {
      final lower = m.group(0)!.toLowerCase();
      key.write(lower);
      for (var i = 0; i < lower.length; i++) {
        charAt.add(m.start);
      }
    }
    return TextKey._(key.toString(), charAt, text.length);
  }

  TextKey._(this.key, this.charAt, this.textLength);

  final String key;

  /// For each character of [key], its offset in the text.
  final List<int> charAt;

  final int textLength;

  /// Index in [key] of the first letter or digit at or after [offset].
  int indexAtChar(int offset) {
    var lo = 0;
    var hi = charAt.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (charAt[mid] < offset) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  /// Offset in the text of [key] index [index] (the text's end past it).
  int charAtIndex(int index) =>
      index < charAt.length ? charAt[index] : textLength;
}

/// How many letters and digits in a row must agree to line up again, and
/// how far ahead to look for them: a long run anywhere near, or a short one
/// just ahead (list numbers between words).
const _resyncs = [(run: 10, window: 3000), (run: 4, window: 40)];

/// A chapter's stored text lined up with its rendered key.
class ChapterAlignment {
  ChapterAlignment(this.stored, this.rendered)
    : _storedAt = _align(rendered, stored.key);

  final TextKey stored;
  final String rendered;

  /// For each index of [rendered] (and its end), the index in the stored key
  /// of the same character, or of the next one both have.
  final List<int> _storedAt;

  /// The offset in the stored text of rendered index [index].
  int charForRendered(int index) =>
      stored.charAtIndex(_storedAt[index.clamp(0, rendered.length)]);

  /// The rendered index of the first letter or digit at or after offset
  /// [charOffset] of the stored text.
  int renderedForChar(int charOffset) {
    final s = stored.indexAtChar(charOffset);
    // The first rendered index whose stored index is at or after s.
    var lo = 0;
    var hi = rendered.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (_storedAt[mid] < s) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  static List<int> _align(String a, String b) {
    final at = List.filled(a.length + 1, b.length);
    var i = 0;
    var j = 0;
    while (i < a.length && j < b.length) {
      if (a.codeUnitAt(i) == b.codeUnitAt(j)) {
        at[i++] = j++;
        continue;
      }
      // Something only one side has: find where a run lines up again,
      // taking whichever side skips less.
      var synced = false;
      for (final r in _resyncs) {
        final inB = _indexWithin(b, _run(a, i, r.run), j, j + r.window);
        final inA = _indexWithin(a, _run(b, j, r.run), i, i + r.window);
        if (inB >= 0 && (inA < 0 || inB - j <= inA - i)) {
          j = inB; // b has extra text
        } else if (inA >= 0) {
          while (i < inA) {
            at[i++] = j; // a has extra text
          }
        } else {
          continue;
        }
        synced = true;
        break;
      }
      if (!synced) {
        at[i++] = j; // differs here only; move on
        j++;
      }
    }
    while (i < a.length) {
      at[i++] = j;
    }
    at[a.length] = b.length;
    // Never backwards.
    for (var k = 1; k < at.length; k++) {
      if (at[k] < at[k - 1]) at[k] = at[k - 1];
    }
    return at;
  }

  static String _run(String s, int from, int length) =>
      s.substring(from, (from + length).clamp(0, s.length));

  static int _indexWithin(String s, String probe, int from, int to) {
    if (probe.isEmpty) return -1;
    final end = (to + probe.length).clamp(0, s.length);
    if (from >= end) return -1;
    final found = s.substring(from, end).indexOf(probe);
    return found < 0 ? -1 : from + found;
  }
}
