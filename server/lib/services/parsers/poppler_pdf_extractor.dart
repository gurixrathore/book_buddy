import 'dart:convert';
import 'dart:io';

import 'package:book_buddy_shared/book_buddy_shared.dart';

import 'pdf_layout.dart';
import 'style_locator.dart';

/// Thrown when the Poppler command-line tools can't be found or fail.
class PopplerUnavailableException implements Exception {
  const PopplerUnavailableException(this.message);
  final String message;
  @override
  String toString() => 'PopplerUnavailableException: $message';
}

/// Runs Poppler's `pdftotext -bbox-layout` (positioned words grouped into
/// lines/blocks, with correct font encodings) and `pdftohtml -xml` (for the
/// document outline / bookmarks).
///
/// Install with `brew install poppler` (macOS) or `apt install poppler-utils`.
/// Set `BOOK_BUDDY_POPPLER_BIN` to the directory holding the binaries if
/// they aren't on PATH.
class PopplerPdfExtractor {
  PopplerPdfExtractor({String? binDir})
    : _binDir = binDir ?? Platform.environment['BOOK_BUDDY_POPPLER_BIN'];

  final String? _binDir;
  static final Map<String, String?> _resolved = {};

  static const _searchDirs = ['/opt/homebrew/bin', '/usr/local/bin', '/usr/bin'];

  Future<String> _tool(String name) async {
    final cacheKey = '${_binDir ?? ''}::$name';
    if (_resolved.containsKey(cacheKey)) {
      final hit = _resolved[cacheKey];
      if (hit == null) throw PopplerUnavailableException('$name not found');
      return hit;
    }
    final candidates = [
      if (_binDir != null) '$_binDir/$name',
      name,
      for (final d in _searchDirs) '$d/$name',
    ];
    for (final c in candidates) {
      try {
        final r = await Process.run(c, const ['-v']);
        // Poppler prints its version to stderr and exits 0 (or 99 on old builds).
        if ('${r.stdout}${r.stderr}'.toLowerCase().contains('poppler') ||
            r.exitCode == 0) {
          _resolved[cacheKey] = c;
          return c;
        }
      } on ProcessException {
        continue;
      }
    }
    _resolved[cacheKey] = null;
    throw PopplerUnavailableException(
      '$name not found. Install Poppler (brew install poppler) or set '
      'BOOK_BUDDY_POPPLER_BIN.',
    );
  }

  Future<bool> isAvailable() async {
    try {
      await _tool('pdftotext');
      return true;
    } on PopplerUnavailableException {
      return false;
    }
  }

  /// Renders the region ([x], [y], [width], [height] in points from the
  /// top left) of PDF page [page] of [pdfPath] to a PNG at [outPath].
  Future<void> renderRegion(
    String pdfPath, {
    required int page,
    required double x,
    required double y,
    required double width,
    required double height,
    required String outPath,
    int dpi = 144,
  }) async {
    final pdftoppm = await _tool('pdftoppm');
    int px(double points) => (points * dpi / 72).round();
    if (!outPath.endsWith('.png')) {
      throw ArgumentError.value(outPath, 'outPath', 'must end in .png');
    }
    final result = await Process.run(pdftoppm, [
      '-f', '$page', '-l', '$page',
      '-r', '$dpi',
      '-x', '${px(x)}', '-y', '${px(y)}',
      '-W', '${px(width)}', '-H', '${px(height)}',
      '-png', '-singlefile',
      pdfPath,
      // pdftoppm adds the extension itself.
      outPath.substring(0, outPath.length - 4),
    ]);
    if (result.exitCode != 0) {
      throw FormatException(
        'Could not render page $page (pdftoppm exit ${result.exitCode}): '
        '${result.stderr}'.trim(),
      );
    }
  }

  Future<
    ({
      List<PdfPageLayout> pages,
      List<PdfOutlineItem> outline,
      List<List<StyledWord>> styledPages,
    })
  >
  extract(List<int> pdfBytes) async {
    final pdftotext = await _tool('pdftotext');
    final tmp = await Directory.systemTemp.createTemp('bb_pdf_');
    try {
      final file = File('${tmp.path}/input.pdf');
      await file.writeAsBytes(pdfBytes, flush: true);

      final text = await Process.run(
        pdftotext,
        ['-bbox-layout', '-enc', 'UTF-8', '-q', file.path, '-'],
        stdoutEncoding: utf8,
      );
      if (text.exitCode != 0) {
        throw FormatException(
          'Could not read this PDF (pdftotext exit ${text.exitCode}): '
          '${text.stderr}'.trim(),
        );
      }

      // The outline, and the font of every run of text (for bold, italic
      // and code). Both optional.
      var outline = <PdfOutlineItem>[];
      var styledPages = <List<StyledWord>>[];
      try {
        final pdftohtml = await _tool('pdftohtml');
        final xml = await Process.run(
          pdftohtml,
          ['-xml', '-i', '-q', '-stdout', file.path],
          stdoutEncoding: utf8,
          workingDirectory: tmp.path,
        );
        if (xml.exitCode == 0) {
          outline = parseOutlineXml(xml.stdout as String);
          styledPages = styledWordsByPosition(
            text.stdout as String,
            xml.stdout as String,
          );
        }
      } on PopplerUnavailableException {
        // Chapters fall back to heading detection; no text styling.
      }
      final pages = parseBboxLayout(
        text.stdout as String,
        styledPages: styledPages,
      );
      return (pages: pages, outline: outline, styledPages: styledPages);
    } finally {
      await tmp.delete(recursive: true);
    }
  }

  static final _pageRe = RegExp(r'<page width="([\d.]+)" height="([\d.]+)"');
  static final _tagRe = RegExp(
    r'<page width="([\d.]+)" height="([\d.]+)"|<block\b|</block>|'
    r'<line xMin="([\d.]+)" yMin="([\d.]+)" xMax="([\d.]+)" yMax="([\d.]+)"|</line>|'
    r'<word[^>]*>([^<]*)</word>',
  );

  /// Parses `pdftotext -bbox-layout` XHTML into pages → blocks → lines.
  ///
  /// [styledPages] (from [styledWordsByPosition] over the same [xhtml])
  /// marks the lines set in a code font.
  static List<PdfPageLayout> parseBboxLayout(
    String xhtml, {
    List<List<StyledWord>> styledPages = const [],
  }) {
    final pages = <PdfPageLayout>[];
    var wordIndex = 0;
    var codeWords = 0;
    double? w, h;
    List<PdfBlock>? blocks;
    List<PdfLine>? blockLines;
    List<String>? words;
    late double lx0, ly0, lx1, ly1;

    void closePage() {
      if (blocks != null) {
        pages.add(PdfPageLayout(width: w!, height: h!, blocks: blocks));
      }
    }

    for (final m in _tagRe.allMatches(xhtml)) {
      final tag = m.group(0)!;
      if (m.group(1) != null) {
        closePage();
        w = double.parse(m.group(1)!);
        h = double.parse(m.group(2)!);
        blocks = [];
        wordIndex = 0;
      } else if (tag == '<block') {
        blockLines = [];
      } else if (tag == '</block>') {
        if (blockLines != null && blockLines.isNotEmpty && blocks != null) {
          blocks.add(PdfBlock(blockLines));
        }
        blockLines = null;
      } else if (m.group(3) != null) {
        lx0 = double.parse(m.group(3)!);
        ly0 = double.parse(m.group(4)!);
        lx1 = double.parse(m.group(5)!);
        ly1 = double.parse(m.group(6)!);
        words = [];
        codeWords = 0;
      } else if (tag == '</line>') {
        if (words != null && words.isNotEmpty) {
          (blockLines ??= []).add(
            PdfLine(
              text: words.join(' '),
              xMin: lx0,
              yMin: ly0,
              xMax: lx1,
              yMax: ly1,
              mono: codeWords * 2 > words.length,
            ),
          );
        }
        words = null;
      } else if (m.group(7) != null) {
        words?.add(_unescape(m.group(7)!));
        final page = pages.length;
        if (page < styledPages.length &&
            wordIndex < styledPages[page].length &&
            styledPages[page][wordIndex].kinds.contains(TextStyleKind.code)) {
          codeWords++;
        }
        wordIndex++;
      }
    }
    closePage();
    if (pages.isEmpty && _pageRe.hasMatch(xhtml) == false) {
      throw const FormatException('Unexpected pdftotext output');
    }
    return pages;
  }

  static final _outlineTokenRe = RegExp(
    r'<outline>|</outline>|<item page="(\d+)">(.*?)</item>',
    dotAll: true,
  );

  /// Parses the nested `<outline>` from `pdftohtml -xml -i -stdout`.
  static List<PdfOutlineItem> parseOutlineXml(String xml) {
    final start = xml.indexOf('<outline>');
    if (start == -1) return [];
    final root = <PdfOutlineItem>[];
    final stack = <List<PdfOutlineItem>>[];
    List<PdfOutlineItem>? current;

    for (final m in _outlineTokenRe.allMatches(xml, start)) {
      final tok = m.group(0)!;
      if (tok == '<outline>') {
        if (current == null) {
          current = root;
        } else {
          stack.add(current);
          current = current.isNotEmpty ? current.last.children : current;
        }
      } else if (tok == '</outline>') {
        if (stack.isEmpty) break;
        current = stack.removeLast();
      } else {
        final title = _unescape(
          m.group(2)!.replaceAll(RegExp(r'<[^>]+>'), ''),
        ).replaceAll(RegExp(r'\s+'), ' ').trim();
        final page = int.tryParse(m.group(1)!);
        if (page != null && title.isNotEmpty) {
          current?.add(PdfOutlineItem(title: title, page: page));
        }
      }
    }
    return root;
  }

  static final _styleTokenRe = RegExp(
    r'<fontspec id="(\d+)"[^>]*family="([^"]*)"|'
    r'<page number="(\d+)"[^>]*width="([\d.]+)"|'
    r'<text top="([\d.-]+)" left="([\d.-]+)" width="([\d.]+)" '
    r'height="([\d.]+)" font="(\d+)"[^>]*>(.*?)</text>',
  );
  static final _inlineTagRe = RegExp(r'<(/?)([a-z]+)[^>]*>');
  static final _wordBoxRe = RegExp(
    r'<page width="([\d.]+)"|<word xMin="([\d.-]+)" yMin="([\d.-]+)" '
    r'xMax="([\d.-]+)" yMax="([\d.-]+)">([^<]*)</word>',
  );

  /// Each page's words (index 0 is page 1), in the order `pdftotext`
  /// reads them from [bboxXhtml], styled by the font `pdftohtml -xml`
  /// ([htmlXml]) reports at the same place on the page. Going by position
  /// keeps the words in the text's own order: the two tools order text
  /// around figures and side-by-side columns differently.
  static List<List<StyledWord>> styledWordsByPosition(
    String bboxXhtml,
    String htmlXml,
  ) {
    // Styled runs per page, in pdftohtml's units (pixels at 1.5×).
    final fonts = <String, Set<TextStyleKind>>{};
    final runs = <List<({Rect box, Set<TextStyleKind> kinds})>>[];
    final htmlWidths = <double>[];
    List<({Rect box, Set<TextStyleKind> kinds})>? pageRuns;
    for (final m in _styleTokenRe.allMatches(htmlXml)) {
      if (m.group(1) != null) {
        fonts[m.group(1)!] = pdfFontStyleKinds(m.group(2)!);
      } else if (m.group(3) != null) {
        final number = int.parse(m.group(3)!);
        while (runs.length < number) {
          runs.add([]);
          htmlWidths.add(0);
        }
        pageRuns = runs[number - 1];
        htmlWidths[number - 1] = double.parse(m.group(4)!);
      } else if (pageRuns != null) {
        final top = double.parse(m.group(5)!);
        final left = double.parse(m.group(6)!);
        final width = double.parse(m.group(7)!);
        final height = double.parse(m.group(8)!);
        final base = fonts[m.group(9)] ?? const <TextStyleKind>{};
        // Poppler marks italic and bold inside a run with <i> and <b>;
        // each part gets its share of the run's width.
        final inner = m.group(10)!;
        final parts = <(String, Set<TextStyleKind>)>[];
        var bold = 0, italic = 0, at = 0;
        void part(String raw) {
          final t = _unescape(raw);
          if (t.isEmpty) return;
          parts.add((t, {
            ...base,
            if (bold > 0) TextStyleKind.bold,
            if (italic > 0) TextStyleKind.italic,
          }));
        }

        for (final t in _inlineTagRe.allMatches(inner)) {
          part(inner.substring(at, t.start));
          at = t.end;
          final delta = t.group(1)!.isEmpty ? 1 : -1;
          if (t.group(2) == 'b') bold += delta;
          if (t.group(2) == 'i') italic += delta;
        }
        part(inner.substring(at));
        final chars = parts.fold<int>(0, (n, p) => n + p.$1.length);
        var x = left;
        for (final (t, kinds) in parts) {
          final w = chars == 0 ? width : width * t.length / chars;
          if (kinds.isNotEmpty) {
            pageRuns.add((
              box: Rect.fromLTWH(x, top, w, height),
              kinds: kinds,
            ));
          }
          x += w;
        }
      }
    }

    final pages = <List<StyledWord>>[];
    List<StyledWord>? words;
    var scale = 1.0;
    for (final m in _wordBoxRe.allMatches(bboxXhtml)) {
      if (m.group(1) != null) {
        words = [];
        pages.add(words);
        final i = pages.length - 1;
        final htmlWidth = i < htmlWidths.length ? htmlWidths[i] : 0.0;
        scale = htmlWidth > 0 ? htmlWidth / double.parse(m.group(1)!) : 1.5;
        continue;
      }
      if (words == null) continue;
      final cx = (double.parse(m.group(2)!) + double.parse(m.group(4)!)) / 2;
      final cy = (double.parse(m.group(3)!) + double.parse(m.group(5)!)) / 2;
      var kinds = const <TextStyleKind>{};
      final i = pages.length - 1;
      if (i < runs.length) {
        for (final r in runs[i]) {
          if (r.box.contains(cx * scale, cy * scale)) {
            kinds = r.kinds;
            break;
          }
        }
      }
      words.add(StyledWord(_unescape(m.group(6)!), kinds));
    }
    return pages;
  }

  static String _unescape(String s) => s
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll('&apos;', "'")
      .replaceAllMapped(
        RegExp(r'&#(x?)([0-9a-fA-F]+);'),
        (m) => String.fromCharCode(
          int.parse(m.group(2)!, radix: m.group(1)!.isEmpty ? 10 : 16),
        ),
      )
      .replaceAll('&amp;', '&');
}

/// A box on a page.
class Rect {
  const Rect.fromLTWH(this.left, this.top, this.width, this.height);

  final double left;
  final double top;
  final double width;
  final double height;

  bool contains(double x, double y) =>
      x >= left && x <= left + width && y >= top && y <= top + height;
}
