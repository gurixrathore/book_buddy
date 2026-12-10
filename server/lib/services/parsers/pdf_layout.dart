/// Positioned text extracted from a PDF page (by Poppler's
/// `pdftotext -bbox-layout`), plus the cleanup that turns it into reading
/// text: running headers/footers and page numbers removed, typesetter
/// hyphenation undone, footnotes kept out of the middle of sentences, and
/// paragraphs that continue across a page break joined back together.
library;

class PdfLine {
  const PdfLine({
    required this.text,
    required this.xMin,
    required this.yMin,
    required this.xMax,
    required this.yMax,
  });

  final String text;
  final double xMin;
  final double yMin;
  final double xMax;
  final double yMax;

  double get height => yMax - yMin;
}

class PdfBlock {
  const PdfBlock(this.lines);
  final List<PdfLine> lines;

  double get yMin => lines.map((l) => l.yMin).reduce((a, b) => a < b ? a : b);
  double get yMax => lines.map((l) => l.yMax).reduce((a, b) => a > b ? a : b);
  double get xMin => lines.map((l) => l.xMin).reduce((a, b) => a < b ? a : b);
  double get xMax => lines.map((l) => l.xMax).reduce((a, b) => a > b ? a : b);
}

class PdfPageLayout {
  const PdfPageLayout({
    required this.width,
    required this.height,
    required this.blocks,
  });

  final double width;
  final double height;
  final List<PdfBlock> blocks;
}

class PdfOutlineItem {
  PdfOutlineItem({required this.title, required this.page, List<PdfOutlineItem>? children})
    : children = children ?? [];

  final String title;

  /// 1-based PDF page number.
  final int page;
  final List<PdfOutlineItem> children;
}

/// One cleaned paragraph on a page.
class _Para {
  _Para(this.text);
  String text;
}

class _CleanPage {
  _CleanPage(this.body, this.footnotes, this.largeLines);
  final List<_Para> body;
  final List<_Para> footnotes;

  /// Short blocks set in noticeably larger type than the body text: likely
  /// headings. [size] is the line height.
  final List<({String text, double size})> largeLines;
}

class PdfLayoutCleaner {
  PdfLayoutCleaner(this.pages) {
    _clean();
  }

  /// Every page of the document, in order (index 0 == PDF page 1).
  final List<PdfPageLayout> pages;
  late final List<_CleanPage> _cleaned;
  late final Set<String> _vocabulary;

  static const _topBand = 0.10;
  static const _bottomBand = 0.12;

  static final RegExp _pageNumberOnly = RegExp(
    r'^[\s|·•–—-]*(?:\d{1,4}|[ivxlcdm]{1,7})?[\s|·•–—-]*$',
    caseSensitive: false,
  );
  static final RegExp _tocLeader = RegExp(r'(?:\s*\.){4,}\s*(\d{1,4})?\s*$');
  static final RegExp _lineEndHyphen = RegExp(r'([\p{L}]+)[‐­-]$', unicode: true);
  static final RegExp _wordToken = RegExp(r'[\p{L}]+(?:-[\p{L}]+)*', unicode: true);

  /// Short lines set in larger type than the body text on pages
  /// [firstPage]..[lastPage], in reading order: likely headings, for PDFs
  /// whose bookmarks don't list sections.
  List<({String text, double size})> largeLinesForPages(
    int firstPage,
    int lastPage,
  ) => [
    for (var p = firstPage; p <= lastPage; p++)
      if (p >= 1 && p <= _cleaned.length) ..._cleaned[p - 1].largeLines,
  ];

  /// Reading text for PDF pages [firstPage]..[lastPage] (1-based, inclusive).
  /// Paragraphs are separated by a blank line.
  String textForPages(int firstPage, int lastPage) {
    final out = <String>[];
    // Footnotes of a page whose last paragraph continues on the next page
    // are held back until that paragraph is complete.
    final heldFootnotes = <String>[];
    var lastBodyUnfinished = false;

    for (var p = firstPage; p <= lastPage; p++) {
      if (p < 1 || p > _cleaned.length) continue;
      final page = _cleaned[p - 1];

      for (var i = 0; i < page.body.length; i++) {
        final para = page.body[i].text;
        final continues =
            i == 0 &&
            lastBodyUnfinished &&
            out.isNotEmpty &&
            (_endsWithHyphen(out.last) ||
                RegExp(r'^[\p{Ll}(]', unicode: true).hasMatch(para));
        if (continues) {
          out[out.length - 1] = _joinLines(out.last, para);
        } else {
          out.add(para);
        }
        if (i == 0) {
          out.addAll(heldFootnotes);
          heldFootnotes.clear();
        }
      }

      final footnotes = page.footnotes.map((f) => f.text).toList();
      lastBodyUnfinished =
          page.body.isNotEmpty && _looksUnfinished(page.body.last.text);
      if (lastBodyUnfinished && p < lastPage) {
        heldFootnotes.addAll(footnotes);
      } else {
        out
          ..addAll(heldFootnotes)
          ..addAll(footnotes);
        heldFootnotes.clear();
        if (page.body.isEmpty) lastBodyUnfinished = false;
      }
    }
    out.addAll(heldFootnotes);
    return out.where((s) => s.trim().isNotEmpty).join('\n\n');
  }

  // ---------------------------------------------------------------------------

  void _clean() {
    final furniture = _detectFurniture();
    _vocabulary = _buildVocabulary(furniture);

    final allHeights = <double>[
      for (final pg in pages)
        for (final b in pg.blocks)
          for (final l in b.lines)
            if (l.height > 0) l.height,
    ]..sort();
    final bodyHeight = allHeights.isEmpty
        ? 0.0
        : allHeights[allHeights.length ~/ 2];

    _cleaned = [
      for (var p = 0; p < pages.length; p++)
        _cleanPage(pages[p], furniture[p], bodyHeight),
    ];
  }

  static final RegExp _figureCaption = RegExp(
    r'^(?:Figure|Fig\.|Table|Diagram)\s+[\dIVX]+(?:[-–.]\d+)?[.:]',
  );

  _CleanPage _cleanPage(
    PdfPageLayout page,
    Set<PdfLine> furniture,
    double bodyHeight,
  ) {
    final body = <({String text, int rows, bool code})>[];
    final footnotes = <_Para>[];
    final largeLines = <({String text, double size})>[];
    for (final block in page.blocks) {
      final lines = block.lines.where((l) => !furniture.contains(l)).toList();
      if (lines.isEmpty) continue;
      final rows = _rows(lines);
      final code = _isPreformatted(rows);
      final text = _blockText(rows, code);
      if (text.isEmpty) continue;

      final heights = lines.map((l) => l.height).toList()..sort();
      final medianHeight = heights[heights.length ~/ 2];
      if (bodyHeight > 0 &&
          !code &&
          rows.length <= 2 &&
          _wordCount(text) <= 15 &&
          medianHeight >= bodyHeight * 1.2) {
        largeLines.add((text: text, size: medianHeight));
      }
      final isFootnote =
          bodyHeight > 0 &&
          heights[heights.length ~/ 2] < bodyHeight * 0.85 &&
          block.yMin > page.height * 0.45 &&
          !code &&
          // Small-type diagram labels aren't footnotes; footnotes are prose.
          _wordCount(text) >= 5;
      if (isFootnote) {
        footnotes.add(_Para(text));
      } else if (_figureCaption.hasMatch(text)) {
        // Diagram labels come out as a run of tiny blocks just before the
        // caption; drop that run (2+ blocks) and keep the caption.
        var k = body.length;
        while (k > 0 &&
            !body[k - 1].code &&
            body[k - 1].rows <= 2 &&
            _wordCount(body[k - 1].text) <= 8) {
          k--;
        }
        if (body.length - k >= 2) body.removeRange(k, body.length);
        body.add((text: text, rows: rows.length, code: false));
      } else {
        body.add((text: text, rows: rows.length, code: code));
      }
    }
    return _CleanPage(
      [for (final b in _dropDiagramLabels(body)) _Para(b.text)],
      footnotes,
      largeLines,
    );
  }

  /// Removes runs of tiny one-row fragments: 2+ right after a figure
  /// caption, or 4+ anywhere (diagram labels such as "val", "333 ref").
  static List<({String text, int rows, bool code})> _dropDiagramLabels(
    List<({String text, int rows, bool code})> body,
  ) {
    bool tiny(({String text, int rows, bool code}) b) =>
        !b.code &&
        b.rows <= 2 &&
        _wordCount(b.text) <= 6 &&
        !_figureCaption.hasMatch(b.text);
    final keep = List<bool>.filled(body.length, true);
    var i = 0;
    while (i < body.length) {
      if (!tiny(body[i])) {
        i++;
        continue;
      }
      var j = i;
      while (j < body.length && tiny(body[j])) {
        j++;
      }
      final afterCaption = i > 0 && _figureCaption.hasMatch(body[i - 1].text);
      final runLength = j - i;
      if (runLength >= 4 || (afterCaption && runLength >= 2)) {
        for (var k = i; k < j; k++) {
          keep[k] = false;
        }
      }
      i = j;
    }
    return [
      for (var k = 0; k < body.length; k++)
        if (keep[k]) body[k],
    ];
  }

  static int _wordCount(String s) =>
      s.trim().isEmpty ? 0 : s.trim().split(RegExp(r'\s+')).length;

  /// Merges lines that Poppler split at the same height (e.g. a code line
  /// with an aligned column) into one visual row.
  static List<PdfLine> _rows(List<PdfLine> lines) {
    final rows = <PdfLine>[];
    for (final l in lines) {
      final same = rows.isNotEmpty && (rows.last.yMin - l.yMin).abs() < 1.5;
      if (same) {
        final r = rows.removeLast();
        final left = r.xMin <= l.xMin ? r : l;
        final right = identical(left, r) ? l : r;
        rows.add(
          PdfLine(
            text: '${left.text} ${right.text}',
            xMin: left.xMin,
            yMin: r.yMin < l.yMin ? r.yMin : l.yMin,
            xMax: r.xMax > l.xMax ? r.xMax : l.xMax,
            yMax: r.yMax > l.yMax ? r.yMax : l.yMax,
          ),
        );
      } else {
        rows.add(l);
      }
    }
    return rows;
  }

  /// Running headers/footers and page numbers: lines in the top/bottom
  /// margin bands that are bare page numbers, share a row with a bare page
  /// number, or repeat (ignoring digits) on several pages.
  List<Set<PdfLine>> _detectFurniture() {
    String key(String s) => s
        .toLowerCase()
        .replaceAll(RegExp(r'\d+'), '#')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();

    bool inBand(PdfPageLayout pg, PdfLine l) =>
        l.yMax <= pg.height * _topBand || l.yMin >= pg.height * (1 - _bottomBand);

    final pageCountByKey = <String, int>{};
    for (final pg in pages) {
      final seen = <String>{};
      for (final b in pg.blocks) {
        for (final l in b.lines) {
          if (inBand(pg, l)) seen.add(key(l.text));
        }
      }
      for (final k in seen) {
        pageCountByKey[k] = (pageCountByKey[k] ?? 0) + 1;
      }
    }
    final repeatThreshold = pages.length < 6 ? 2 : 3;

    return [
      for (final pg in pages)
        () {
          final bandLines = [
            for (final b in pg.blocks)
              for (final l in b.lines)
                if (inBand(pg, l)) l,
          ];
          final numberRows = bandLines
              .where((l) => _pageNumberOnly.hasMatch(l.text.trim()))
              .toList();
          return {
            for (final l in bandLines)
              if (_pageNumberOnly.hasMatch(l.text.trim()) ||
                  (pageCountByKey[key(l.text)] ?? 0) >= repeatThreshold ||
                  numberRows.any(
                    (n) => (n.yMin - l.yMin).abs() < 2.5 && n.height > 0,
                  ))
                l,
          };
        }(),
    ];
  }

  Set<String> _buildVocabulary(List<Set<PdfLine>> furniture) {
    final vocab = <String>{};
    for (var p = 0; p < pages.length; p++) {
      for (final b in pages[p].blocks) {
        for (final l in b.lines) {
          if (furniture[p].contains(l)) continue;
          final text = _normalizeChars(l.text);
          // Skip the fragment that ends the line: it may be half a word.
          final hy = _lineEndHyphen.firstMatch(_tail(text));
          final body = hy == null
              ? text
              : text.substring(0, text.length - _tail(text).length + hy.start);
          for (final m in _wordToken.allMatches(body)) {
            vocab.add(m.group(0)!.toLowerCase());
          }
        }
      }
    }
    return vocab;
  }

  /// Joins a block's rows into one paragraph, undoing line-end
  /// hyphenation. Code-like blocks keep their line breaks.
  String _blockText(List<PdfLine> rows, bool code) {
    final texts = [
      for (final l in rows) _stripTocLeader(_normalizeChars(l.text).trim()),
    ];
    if (texts.length == 1) return texts.first;
    if (code) {
      final left = rows.map((l) => l.xMin).reduce((a, b) => a < b ? a : b);
      final charWidth = _approxCharWidth(rows);
      return [
        for (var i = 0; i < rows.length; i++)
          '${' ' * (((rows[i].xMin - left) / charWidth).round().clamp(0, 40))}${texts[i]}',
      ].join('\n');
    }

    var text = texts.first;
    for (var i = 1; i < texts.length; i++) {
      // A short lead line followed by an indented body (definition lists:
      // "Post tweet" / "A user can publish…") stays on its own line.
      final isTermLine =
          i == 1 &&
          rows[1].xMin - rows[0].xMin > 8 &&
          (rows[0].xMax - rows[0].xMin) < (rows[1].xMax - rows[1].xMin) * 0.6;
      text = isTermLine ? '$text\n${texts[i]}' : _joinLines(text, texts[i]);
    }
    return text;
  }

  static double _approxCharWidth(List<PdfLine> rows) {
    var chars = 0;
    var width = 0.0;
    for (final r in rows) {
      chars += r.text.length;
      width += r.xMax - r.xMin;
    }
    return chars == 0 ? 6 : (width / chars).clamp(2.0, 20.0);
  }

  static final RegExp _codeSignal = RegExp(
    r'[{};]|[=<>]=?|^\s*(?:SELECT|FROM|WHERE|JOIN|INSERT|UPDATE|DELETE|CREATE|'
    r'function|def|class|var|let|const|return|if|for|while|import|public|'
    r'private|\}|\)|//|#)\b',
  );

  /// Code / preformatted text: ragged rows that mostly look like code, or
  /// rows indented to several different depths.
  bool _isPreformatted(List<PdfLine> rows) {
    if (rows.length < 2) return false;
    final left = rows.map((l) => l.xMin).reduce((a, b) => a < b ? a : b);
    final right = rows.map((l) => l.xMax).reduce((a, b) => a > b ? a : b);
    final width = right - left;
    if (width <= 0) return false;
    var fullRows = 0;
    for (var i = 0; i < rows.length - 1; i++) {
      if (rows[i].xMax >= right - width * 0.12) fullRows++;
    }
    final fullRatio = fullRows / (rows.length - 1);
    final codeRows = rows.where((r) => _codeSignal.hasMatch(r.text)).length;
    final laterIndents = rows
        .skip(1)
        .map((r) => ((r.xMin - left) / 4).round())
        .toSet()
        .length;
    if (codeRows / rows.length >= 0.5 && fullRatio < 0.9) return true;
    return fullRatio < 0.5 && laterIndents >= 2;
  }

  static String _tail(String s) =>
      s.length > 64 ? s.substring(s.length - 64) : s;

  static bool _endsWithHyphen(String s) => _lineEndHyphen.hasMatch(_tail(s));

  String _joinLines(String prev, String next) {
    if (next.isEmpty) return prev;
    final tail = _tail(prev);
    final m = _lineEndHyphen.firstMatch(tail);
    if (m != null) {
      final head = m.group(1)!;
      final tailMatch = _wordToken.matchAsPrefix(next);
      if (tailMatch != null) {
        final second = tailMatch.group(0)!;
        final rest = next.substring(second.length);
        final before = prev.substring(0, prev.length - tail.length + m.start);
        final hyphenChar = prev[prev.length - 1];
        final joined = '$head$second';
        final hyphenated = '$head-$second';
        final useJoined =
            _vocabulary.contains(joined.toLowerCase()) ||
            (!_vocabulary.contains(hyphenated.toLowerCase()) &&
                hyphenChar != '-');
        return '$before${useJoined ? joined : hyphenated}$rest';
      }
    }
    return '$prev $next';
  }

  static bool _looksUnfinished(String text) {
    final t = text.trimRight();
    if (t.isEmpty) return false;
    if (_endsWithHyphen(t)) return true;
    final last = t[t.length - 1];
    return !'.!?:”"’)]…'.contains(last) &&
        RegExp(r'[\p{L},;]$', unicode: true).hasMatch(_tail(t));
  }

  static String _stripTocLeader(String line) {
    final m = _tocLeader.firstMatch(line);
    if (m == null) return line;
    final head = line.substring(0, m.start).trimRight();
    final page = m.group(1);
    return page == null ? head : '$head ($page)';
  }

  static String _normalizeChars(String s) => s
      .replaceAll(' ', ' ')
      .replaceAll('‑', '-') // non-breaking hyphen
      .replaceAll(RegExp('[​-‍﻿]'), '') // zero-width chars
      .replaceAllMapped(
        RegExp(r'‐(?=\p{L})', unicode: true),
        (_) => '-', // typographic hyphen inside a word
      );
}
