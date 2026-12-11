import 'epub_text_mapping.dart';

// Moving between a PDF page's text, as the viewer (PDFium) reads it, and the
// stored chapter text, which the server took from the same PDF with a
// different reader (Poppler). The two mostly agree on the words but not on
// spacing, hyphens, ligatures, running heads, or order: PDFium can read a
// footnote or a sidebar before the text around it.
//
// So each line of the page is placed on its own: found in the stored text
// by a run of its letters and digits (the place nearest where the previous
// line ended), then lined up there letter by letter. A line with no run the
// stored text has (a running head, a page number) is left out.

/// Letters and digits in a row that place a line in the stored text.
const _anchor = 10;

/// One chapter's text on one PDF page, lined up with the page's text.
class PdfPageTextMapping {
  /// [chapterText] is the chapter's whole stored text, which starts at
  /// book-wide offset [chapterStart]; [pageStart]..[pageEnd] (book-wide) is
  /// where the page is thought to be in it. Lines are looked for up to
  /// [slack] characters either side, in case the page breaks are off.
  factory PdfPageTextMapping({
    required String pageText,
    required String chapterText,
    required int chapterStart,
    required int pageStart,
    required int pageEnd,
    int slack = 6000,
  }) {
    final from = (pageStart - chapterStart - slack).clamp(
      0,
      chapterText.length,
    );
    final to = (pageEnd - chapterStart + slack).clamp(from, chapterText.length);
    final storedText = chapterText.substring(from, to);
    final stored = TextKey(storedText);
    final page = TextKey(pageText);
    final (storedAt, matched) = _placeLines(
      pageText,
      page,
      stored.key,
      stored.indexAtChar(pageStart - chapterStart - from),
    );
    return PdfPageTextMapping._(
      pageText,
      page,
      storedText,
      stored,
      chapterStart + from,
      storedAt,
      matched,
    );
  }

  PdfPageTextMapping._(
    this.pageText,
    this._page,
    this._storedText,
    this._stored,
    this._storedStart,
    this._storedAt,
    this._matched,
  );

  final String pageText;
  final TextKey _page;

  /// The part of the chapter's stored text looked in, and its key.
  final String _storedText;
  final TextKey _stored;

  /// Book-wide offset where [_storedText] starts.
  final int _storedStart;

  /// For each index of the page's key, the index in [_stored]'s key it was
  /// paired with, and whether it was.
  final List<int> _storedAt;
  final List<bool> _matched;

  /// The book-wide range of stored text for page characters
  /// [start]..[end], and how many of its letters and digits were found;
  /// null if none were.
  ({int start, int end, int matches})? bookRangeFor(int start, int end) {
    final a = _page.indexAtChar(start);
    final b = _page.indexAtChar(end);
    final found = [
      for (var i = a; i < b; i++)
        if (_matched[i]) (page: i, stored: _storedAt[i]),
    ]..sort((x, y) => x.stored - y.stored);
    if (found.isEmpty) return null;
    // A selection running from the text into a sidebar or a caption is
    // found in two places: keep the larger.
    var best = (from: 0, to: 1);
    var from = 0;
    for (var k = 1; k <= found.length; k++) {
      if (k == found.length || found[k].stored - found[k - 1].stored > 40) {
        if (k - from > best.to - best.from) best = (from: from, to: k);
        from = k;
      }
    }
    final group = found.sublist(best.from, best.to);
    final matches = group.length;
    final first = group.first.stored;
    final last = group.last.stored;
    final lastIndex = group.last.page;
    final s = _stored.charAtIndex(first);
    var e = _stored.charAtIndex(last) + 1;
    // Closing punctuation selected after the last word comes too.
    final after = pageText.substring(_page.charAtIndex(lastIndex) + 1, end);
    if (after.trim().isNotEmpty) {
      while (e < _storedText.length && _closing.hasMatch(_storedText[e])) {
        e++;
      }
    }
    return (start: _storedStart + s, end: _storedStart + e, matches: matches);
  }

  /// The runs of page characters showing book-wide stored text
  /// [bookStart]..[bookEnd], in page order (empty if none is on this page).
  List<({int start, int end})> pageRangesFor(int bookStart, int bookEnd) {
    final s = _stored.indexAtChar(bookStart - _storedStart);
    final e = _stored.indexAtChar(bookEnd - _storedStart);
    bool inside(int i) => _matched[i] && _storedAt[i] >= s && _storedAt[i] < e;
    final runs = <({int start, int end})>[];
    var i = 0;
    while (i < _storedAt.length) {
      if (!inside(i)) {
        i++;
        continue;
      }
      final first = i;
      var last = i;
      // A few unmatched letters between two that are inside (a stray
      // mark) don't break the run.
      for (var k = i + 1; k < _storedAt.length && k - last <= 4; k++) {
        if (inside(k)) {
          last = k;
        } else if (_matched[k]) {
          break;
        }
      }
      runs.add((
        start: _page.charAtIndex(first),
        end: _page.charAtIndex(last) + 1,
      ));
      i = last + 1;
    }
    return runs;
  }

  static final _closing = RegExp(r'''[.,;:!?)\]'"’”…]''');

  /// Places each line of the page in [stored] (a key), starting near
  /// [expected].
  static (List<int>, List<bool>) _placeLines(
    String pageText,
    TextKey page,
    String stored,
    int expected,
  ) {
    final key = page.key;
    final storedAt = List.filled(key.length, 0);
    final matched = List.filled(key.length, false);
    final runs = KeyRuns(stored, _anchor);
    final used = List.filled(stored.length, false);
    var next = expected;
    var lineStart = 0;
    for (final line in pageText.split('\n')) {
      final lineEnd = lineStart + line.length;
      final a = page.indexAtChar(lineStart);
      final b = page.indexAtChar(lineEnd);
      lineStart = lineEnd + 1;
      if (b <= a) continue;
      final letters = key.substring(a, b);
      final at = _placeLine(letters, stored, runs, next);
      if (at == null) continue;
      final from = at.clamp(0, stored.length);
      final to = (at + letters.length + 24).clamp(from, stored.length);
      final (lineAt, lineMatched) = ChapterAlignment.alignKeys(
        letters,
        stored.substring(from, to),
      );
      for (var k = 0; k < letters.length; k++) {
        final j = from + lineAt[k];
        storedAt[a + k] = j;
        // Each stored letter shows once: a title repeated on the page
        // pairs only where it was placed first.
        if (lineMatched[k] && !used[j]) {
          matched[a + k] = true;
          used[j] = true;
          next = j + 1;
        }
      }
    }
    return (storedAt, matched);
  }

  /// Where in [stored] a line with these [letters] starts: the place most
  /// of its runs point to (a common phrase appears in many places, the
  /// line as a whole in one), and of those the nearest [expected] (going
  /// back costs double). A line too short for a run must start right at
  /// [expected].
  static int? _placeLine(
    String letters,
    String stored,
    KeyRuns runs,
    int expected,
  ) {
    if (letters.length < _anchor) {
      final at = expected.clamp(0, stored.length);
      return stored.startsWith(letters, at) ? at : null;
    }
    final votes = <int, int>{};
    for (var off = 0; off + _anchor <= letters.length; off += 4) {
      for (final p in runs.startsOf(letters.substring(off, off + _anchor))) {
        votes[p - off] = (votes[p - off] ?? 0) + 1;
      }
    }
    int? best;
    var bestScore = (place: 0, exact: 0, cost: 0);
    for (final MapEntry(key: at, value: exact) in votes.entries) {
      // Starts a few letters apart are one place (the stored text has a
      // letter more or less early in the line).
      var place = 0;
      for (var d = -3; d <= 3; d++) {
        place += votes[at + d] ?? 0;
      }
      final cost = at >= expected ? at - expected : (expected - at) * 2;
      final b = bestScore;
      if (best == null ||
          place > b.place ||
          (place == b.place && exact > b.exact) ||
          (place == b.place && exact == b.exact && cost < b.cost)) {
        best = at;
        bestScore = (place: place, exact: exact, cost: cost);
      }
    }
    return best;
  }
}
