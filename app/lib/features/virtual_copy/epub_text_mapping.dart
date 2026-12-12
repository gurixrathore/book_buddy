// Moving between a chapter's stored text and the same text as the book
// shows it: an EPUB page as epub.js renders it, or a PDF page as PDFium
// reads it.
//
// Both are reduced to their letters and digits, lowercased (the "key"):
// spacing, line breaks and markup differ between the two, the words mostly
// don't. The two keys are lined up once per chapter, skipping what only
// one side has (list numbers the parser wrote out, text the parser
// dropped), and both directions use that one alignment, so switching back
// and forth stays put.

final _keyChar = RegExp(r'[\p{L}\p{N}]', unicode: true);

/// Typographic ligatures, which PDFs often keep as one character.
const _ligatures = {
  'ﬀ': 'ff',
  'ﬁ': 'fi',
  'ﬂ': 'fl',
  'ﬃ': 'ffi',
  'ﬄ': 'ffl',
  'ﬅ': 'st',
  'ﬆ': 'st',
};

/// The letters and digits of a text, lowercased, and where each came from.
class TextKey {
  factory TextKey(String text) {
    final key = StringBuffer();
    final charAt = <int>[];
    for (final m in _keyChar.allMatches(text)) {
      final char = m.group(0)!;
      final lower = _ligatures[char] ?? char.toLowerCase();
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
const _long = (run: 10, window: 3000);
const _short = (run: 4, window: 40);

/// When both sides have something the other doesn't (a running head on the
/// page, the end of the previous page in the stored text), how far into
/// either to look for text they share again.
const _bothWindow = 300;

/// How far to check that a place found skipping both sides keeps agreeing.
const _bothCheck = 40;

/// A chapter's stored text lined up with its rendered key.
class ChapterAlignment {
  factory ChapterAlignment(TextKey stored, String rendered) {
    final (storedAt, matched) = _align(rendered, stored.key);
    return ChapterAlignment._(stored, rendered, storedAt, matched);
  }

  ChapterAlignment._(this.stored, this.rendered, this._storedAt, this._matched);

  final TextKey stored;
  final String rendered;

  /// For each index of [rendered] (and its end), the index in the stored key
  /// of the same character, or of the next one both have.
  final List<int> _storedAt;

  /// For each index of [rendered], whether it was paired with the same
  /// character of the stored text.
  final List<bool> _matched;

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

  /// Whether rendered index [i] is the same character in the stored text.
  bool matchesAt(int i) => i >= 0 && i < rendered.length && _matched[i];

  /// How many letters and digits of rendered indexes [from]..[to] are
  /// the same character in the stored text.
  int matchesIn(int from, int to) {
    var n = 0;
    for (var i = from < 0 ? 0 : from; i < to && i < rendered.length; i++) {
      if (matchesAt(i)) n++;
    }
    return n;
  }

  /// The stored text's characters [start]..[end] showing rendered indexes
  /// [from]..[to], from the first to the last letter or digit found in
  /// both, and how many were found; null if none were.
  ({int start, int end, int matches})? storedRangeFor(int from, int to) {
    int? first;
    int? last;
    var matches = 0;
    for (var i = from < 0 ? 0 : from; i < to && i < rendered.length; i++) {
      if (!_matched[i]) continue;
      matches++;
      first ??= i;
      last = i;
    }
    if (first == null || last == null) return null;
    return (
      start: stored.charAtIndex(_storedAt[first]),
      end: stored.charAtIndex(_storedAt[last]) + 1,
      matches: matches,
    );
  }

  /// [a] lined up with [b]: for each index of [a] (and its end) the index
  /// in [b] of the same character, or of the next one both have, and
  /// whether the two were paired.
  static (List<int>, List<bool>) alignKeys(String a, String b) => _align(a, b);

  static (List<int>, List<bool>) _align(String a, String b) {
    final aLong = KeyRuns(a, _long.run);
    final bLong = KeyRuns(b, _long.run);
    final aShort = KeyRuns(a, _short.run);
    final bShort = KeyRuns(b, _short.run);
    final at = List.filled(a.length + 1, b.length);
    final matched = List.filled(a.length, false);
    var i = 0;
    var j = 0;
    while (i < a.length && j < b.length) {
      if (a.codeUnitAt(i) == b.codeUnitAt(j)) {
        matched[i] = true;
        at[i++] = j++;
        continue;
      }
      // Something only one side has: find where a run lines up again,
      // taking whichever side skips less.
      var to =
          _resync(a, b, i, j, aLong, bLong, _long.window, 0) ??
          _resync(a, b, i, j, aShort, bShort, _short.window, 0) ??
          _resync(a, b, i, j, aLong, bLong, _long.window, _bothWindow);
      // One character differs if the next few agree; otherwise only the
      // rendered side has it.
      to ??= _run(a, i + 1, _short.run) == _run(b, j + 1, _short.run)
          ? (i: i + 1, j: j + 1)
          : (i: i + 1, j: j);
      while (i < to.i) {
        at[i++] = j;
      }
      j = to.j;
    }
    while (i < a.length) {
      at[i++] = j;
    }
    at[a.length] = b.length;
    // Never backwards.
    for (var k = 1; k < at.length; k++) {
      if (at[k] < at[k - 1]) at[k] = at[k - 1];
    }
    return (at, matched);
  }

  /// Where [a] (from [i]) and [b] (from [j]) line up again on a run of
  /// [aRuns]/[bRuns]'s length within [window], skipping up to [both]
  /// characters of the other side too, or null.
  ///
  /// Skipping one side only, the nearest place wins. Skipping both, the
  /// place where they then agree longest wins: a running head can share a
  /// few words with the page's first line.
  static ({int i, int j})? _resync(
    String a,
    String b,
    int i,
    int j,
    KeyRuns aRuns,
    KeyRuns bRuns,
    int window,
    int both,
  ) {
    ({int i, int j})? best;
    var bestAgree = -1;
    var bestCost = 1 << 30;
    void consider(int k, int l) {
      final agree = both == 0 ? 0 : _agreeing(a, b, k, l, _bothCheck);
      final cost = (k - i) + (l - j);
      if (agree > bestAgree || (agree == bestAgree && cost < bestCost)) {
        best = (i: k, j: l);
        bestAgree = agree;
        bestCost = cost;
      }
    }

    for (var k = i; k <= i + both; k++) {
      if (both == 0 && k - i >= bestCost) break;
      final l = bRuns.find(a, k, j, j + window);
      if (l >= 0) consider(k, l);
    }
    for (var l = j; l <= j + both; l++) {
      if (both == 0 && l - j >= bestCost) break;
      final k = aRuns.find(b, l, i, i + window);
      if (k >= 0) consider(k, l);
    }
    return best;
  }

  /// How many characters [a] from [i] and [b] from [j] agree on, up to
  /// [limit].
  static int _agreeing(String a, String b, int i, int j, int limit) {
    var n = 0;
    while (n < limit &&
        i + n < a.length &&
        j + n < b.length &&
        a.codeUnitAt(i + n) == b.codeUnitAt(j + n)) {
      n++;
    }
    return n;
  }

  static String _run(String s, int from, int length) =>
      s.substring(from, (from + length).clamp(0, s.length));
}

/// Where each run of [length] characters of a text starts.
class KeyRuns {
  KeyRuns(String text, this.length) {
    for (var p = 0; p + length <= text.length; p++) {
      (_starts[text.substring(p, p + length)] ??= []).add(p);
    }
  }

  final int length;
  final _starts = <String, List<int>>{};

  /// Every start of [run], in order (empty if none).
  List<int> startsOf(String run) => _starts[run] ?? const [];

  /// The first start at or after [from] and before [to] of the run at
  /// [at] in [other], or -1.
  int find(String other, int at, int from, int to) {
    if (at + length > other.length) return -1;
    final starts = _starts[other.substring(at, at + length)];
    if (starts == null) return -1;
    var lo = 0;
    var hi = starts.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (starts[mid] < from) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo < starts.length && starts[lo] < to ? starts[lo] : -1;
  }
}
