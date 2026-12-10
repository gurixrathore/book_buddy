import 'dart:convert';
import 'dart:io';

import 'pdf_layout.dart';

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

  Future<({List<PdfPageLayout> pages, List<PdfOutlineItem> outline})> extract(
    List<int> pdfBytes,
  ) async {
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
      final pages = parseBboxLayout(text.stdout as String);

      var outline = <PdfOutlineItem>[];
      try {
        final pdftohtml = await _tool('pdftohtml');
        final xml = await Process.run(
          pdftohtml,
          ['-xml', '-i', '-q', '-stdout', '-f', '1', '-l', '1', file.path],
          stdoutEncoding: utf8,
          workingDirectory: tmp.path,
        );
        if (xml.exitCode == 0) outline = parseOutlineXml(xml.stdout as String);
      } on PopplerUnavailableException {
        // Outline is optional; chapters fall back to heading detection.
      }
      return (pages: pages, outline: outline);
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
  static List<PdfPageLayout> parseBboxLayout(String xhtml) {
    final pages = <PdfPageLayout>[];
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
      } else if (tag == '</line>') {
        if (words != null && words.isNotEmpty) {
          (blockLines ??= []).add(
            PdfLine(
              text: words.join(' '),
              xMin: lx0,
              yMin: ly0,
              xMax: lx1,
              yMax: ly1,
            ),
          );
        }
        words = null;
      } else if (m.group(7) != null) {
        words?.add(_unescape(m.group(7)!));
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
