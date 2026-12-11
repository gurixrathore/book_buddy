import 'dart:convert';
import 'dart:io';

import 'package:book_buddy_shared/book_buddy_shared.dart';

import 'parsed_book_models.dart';
import 'heading_locator.dart';
import 'image_locator.dart';
import 'pdf_layout.dart';
import 'poppler_pdf_extractor.dart';
import 'style_locator.dart';

/// PDF → chapters.
///
/// Primary path: Poppler (`pdftotext -bbox-layout`) for correct characters
/// and spacing, [PdfLayoutCleaner] to drop running headers/footers and fix
/// hyphenation, and the PDF outline (bookmarks) for chapter boundaries.
///
/// Fallback when Poppler isn't installed: a minimal pure-Dart extractor
/// ([parseBytesWithoutPoppler]) that handles simple PDFs only.
class PdfParser {
  const PdfParser._();

  static Future<ParsedVirtualBook> parse(
    List<int> bytes, {
    PopplerPdfExtractor? extractor,
  }) async {
    if (bytes.length < 5 ||
        latin1.decode(bytes.sublist(0, 5), allowInvalid: true) != '%PDF-') {
      throw const FormatException('Invalid PDF: missing %PDF- header');
    }
    final poppler = extractor ?? PopplerPdfExtractor();
    if (!await poppler.isAvailable()) {
      stderr.writeln(
        'WARNING: Poppler not found; using the basic PDF extractor. '
        'Install it with `brew install poppler` for accurate PDF text.',
      );
      return parseBytesWithoutPoppler(bytes);
    }
    final extracted = await poppler.extract(bytes);
    return fromLayout(
      extracted.pages,
      extracted.outline,
      styledPages: extracted.styledPages,
    );
  }

  /// Builds chapters from Poppler page layouts and (optional) outline.
  ///
  /// [styledPages] holds each page's words with their fonts' styles, used
  /// to recover bold, italic and code text.
  static ParsedVirtualBook fromLayout(
    List<PdfPageLayout> pages,
    List<PdfOutlineItem> outline, {
    List<List<StyledWord>> styledPages = const [],
  }) {
    final cleaner = PdfLayoutCleaner(pages);
    final pageCount = pages.length;

    final starts = chapterStartsFromOutline(outline, pageCount);
    // Bookmarks that go below chapter level list the sections; otherwise
    // fall back to lines set in larger type.
    final nestedOutline = outline.any((o) => o.children.isNotEmpty);
    List<HeadingHint> hintsFor(String title, int first, int last) =>
        nestedOutline
        ? sectionHintsFromOutline(
            outline,
            title,
            first,
            last,
            chapterStarts: {
              for (final s in starts) (title: s.title, page: s.page),
            },
          )
        : sectionHintsFromType(cleaner.largeLinesForPages(first, last), title);
    List<ImageHint> imagesFor(int first, int last) => [
      for (final f in cleaner.figuresForPages(first, last)) f.toHint(),
    ];
    List<StyledWord> wordsFor(int first, int last) => [
      for (var p = first; p <= last && p <= styledPages.length; p++)
        ...styledPages[p - 1],
    ];
    // Only when every page's words are known, so they line up with pages.
    List<List<String>> pageWordsFor(int first, int last) =>
        last > styledPages.length
        ? const []
        : [
            for (var p = first; p <= last; p++)
              [for (final w in styledPages[p - 1]) w.text],
          ];
    List<RawChapterDraft> drafts;
    if (starts.length >= 2) {
      drafts = [];
      if (starts.first.page > 1) {
        drafts.add(
          RawChapterDraft(
            title: 'Front matter',
            text: cleaner.textForPages(1, starts.first.page - 1),
            startPdfPage: 1,
            endPdfPage: starts.first.page - 1,
            imageHints: imagesFor(1, starts.first.page - 1),
            styleWords: wordsFor(1, starts.first.page - 1),
            pageWords: pageWordsFor(1, starts.first.page - 1),
          ),
        );
      }
      for (var i = 0; i < starts.length; i++) {
        final first = starts[i].page;
        final last = i + 1 < starts.length ? starts[i + 1].page - 1 : pageCount;
        drafts.add(
          RawChapterDraft(
            title: starts[i].title,
            text: cleaner.textForPages(first, last),
            startPdfPage: first,
            endPdfPage: last,
            headingHints: hintsFor(starts[i].title, first, last),
            imageHints: imagesFor(first, last),
            styleWords: wordsFor(first, last),
            pageWords: pageWordsFor(first, last),
          ),
        );
      }
    } else {
      final pageTexts = <({int pdfPage, String text})>[
        for (var p = 1; p <= pageCount; p++)
          (pdfPage: p, text: cleaner.textForPages(p, p)),
      ].where((pt) => pt.text.trim().isNotEmpty).toList();
      if (pageTexts.isEmpty) {
        throw const FormatException(
          'No selectable text found in PDF (scanned image-only PDFs require OCR).',
        );
      }
      drafts = [
        for (final d in _groupPagesIntoChapters(pageTexts))
          RawChapterDraft(
            title: d.title,
            text: d.text,
            startPdfPage: d.startPdfPage,
            endPdfPage: d.endPdfPage,
            imageHints: d.startPdfPage == null
                ? const []
                : imagesFor(d.startPdfPage!, d.endPdfPage ?? d.startPdfPage!),
            styleWords: d.startPdfPage == null
                ? const []
                : wordsFor(d.startPdfPage!, d.endPdfPage ?? d.startPdfPage!),
            pageWords: d.startPdfPage == null
                ? const []
                : pageWordsFor(
                    d.startPdfPage!,
                    d.endPdfPage ?? d.startPdfPage!,
                  ),
            headingHints: d.startPdfPage == null
                ? const []
                : sectionHintsFromType(
                    cleaner.largeLinesForPages(
                      d.startPdfPage!,
                      d.endPdfPage ?? d.startPdfPage!,
                    ),
                    d.title,
                  ),
          ),
      ];
    }

    if (drafts.every((d) => d.text.trim().isEmpty)) {
      throw const FormatException(
        'No selectable text found in PDF (scanned image-only PDFs require OCR).',
      );
    }
    return ParsedVirtualBook.fromDrafts(VirtualCopyFormat.pdf, drafts);
  }

  /// Section headings for the chapter that starts at the outline entry
  /// [chapterTitle]: that entry's descendants on pages [first]..[last],
  /// one level per depth below it. Entries that are chapters themselves
  /// (a part split into chapters) fall outside the page range.
  static List<HeadingHint> sectionHintsFromOutline(
    List<PdfOutlineItem> outline,
    String chapterTitle,
    int first,
    int last, {
    Set<({String title, int page})> chapterStarts = const {},
  }) {
    final flat = <({PdfOutlineItem item, int depth})>[];
    void flatten(List<PdfOutlineItem> items, int depth) {
      for (final item in items) {
        flat.add((item: item, depth: depth));
        flatten(item.children, depth + 1);
      }
    }

    flatten(outline, 0);
    final at = flat.indexWhere(
      (e) => e.item.title == chapterTitle && e.item.page == first,
    );
    if (at < 0) return const [];
    final depth = flat[at].depth;
    final hints = <HeadingHint>[];
    for (var i = at + 1; i < flat.length && flat[i].depth > depth; i++) {
      final e = flat[i];
      if (e.item.page < first || e.item.page > last) continue;
      // A sub-entry that starts a chapter itself (e.g. a part's first
      // chapter, sharing the part's page) isn't a section.
      if (chapterStarts.contains((title: e.item.title, page: e.item.page))) {
        continue;
      }
      hints.add(HeadingHint(e.item.title, e.depth - depth));
    }
    return hints;
  }

  static final RegExp _notASection = RegExp(
    r'^(?:chapter|part|appendix)\b|^[\divxlcdm.\s]+$',
    caseSensitive: false,
  );

  /// Section headings from lines set in larger type, for PDFs without
  /// section bookmarks. The chapter's own title (and "Chapter 3" labels)
  /// are left out; the largest remaining size is level 1, the rest level 2.
  static List<HeadingHint> sectionHintsFromType(
    List<({String text, double size})> lines,
    String chapterTitle,
  ) {
    final titleKey = headingKey(chapterTitle);
    final kept = [
      for (final l in lines)
        if (!_notASection.hasMatch(l.text.trim()) &&
            headingKey(l.text).isNotEmpty &&
            !titleKey.contains(headingKey(l.text)))
          l,
    ];
    if (kept.isEmpty) return const [];
    // One level per distinct type size, largest first (sizes within half a
    // point are the same size).
    final sizes = <double>[];
    for (final size in kept.map((l) => l.size).toList()..sort((a, b) => b.compareTo(a))) {
      if (sizes.isEmpty || sizes.last - size > 0.5) sizes.add(size);
    }
    int level(double size) =>
        sizes.indexWhere((s) => (s - size).abs() <= 0.5) + 1;
    return [
      for (final l in kept)
        HeadingHint(l.text, level(l.size).clamp(1, maxHeadingLevel)),
    ];
  }

  /// Picks chapter-level outline entries: top-level items, except that a
  /// top-level item covering a large share of the book (e.g. "Part II") is
  /// split into its children, keeping its own opening pages as an entry.
  static List<({String title, int page})> chapterStartsFromOutline(
    List<PdfOutlineItem> outline,
    int pageCount,
  ) {
    final picked = <({String title, int page})>[];

    void take(List<PdfOutlineItem> items, int endPageExclusive, int depth) {
      for (var i = 0; i < items.length; i++) {
        final item = items[i];
        if (item.page < 1 || item.page > pageCount) continue;
        final next = i + 1 < items.length ? items[i + 1].page : endPageExclusive;
        final span = next - item.page;
        if (item.children.isNotEmpty &&
            depth == 0 &&
            span > pageCount * 0.25) {
          picked.add((title: item.title, page: item.page));
          take(item.children, next, depth + 1);
        } else {
          picked.add((title: item.title, page: item.page));
        }
      }
    }

    take(outline, pageCount + 1, 0);
    picked.sort((a, b) => a.page.compareTo(b.page));
    // One chapter per start page: keep the most specific (last) title.
    final byPage = <int, ({String title, int page})>{};
    for (final p in picked) {
      byPage[p.page] = p;
    }
    return byPage.values.toList()..sort((a, b) => a.page.compareTo(b.page));
  }

  /// Minimal pure-Dart extractor, used only when Poppler is unavailable.
  static ParsedVirtualBook parseBytesWithoutPoppler(List<int> bytes) =>
      parseBytes(bytes);

  static final RegExp _chapterStartRegex = RegExp(
    r'^(?:chapter|part|book|section|prologue|epilogue)\b[^\n]{0,80}',
    caseSensitive: false,
  );

  @Deprecated('Use PdfParser.parse (Poppler) instead')
  static ParsedVirtualBook parseBytes(List<int> bytes) {
    final rawLatin1 = latin1.decode(bytes, allowInvalid: true);
    if (!rawLatin1.startsWith('%PDF-')) {
      throw const FormatException('Invalid PDF: missing %PDF- header');
    }

    final objects = _parseIndirectObjects(bytes, rawLatin1);
    final orderedPageIds = _resolveOrderedPageObjectIds(objects);

    final pageTexts = <({int pdfPage, String text})>[];
    for (var i = 0; i < orderedPageIds.length; i++) {
      final pageObj = objects[orderedPageIds[i]];
      if (pageObj == null) continue;
      final cmap = _collectPageCMap(pageObj.dict, objects);
      final contentBytes = _collectPageContentBytes(pageObj, objects);
      if (contentBytes.isEmpty) continue;

      final extracted = _extractTextFromContentStream(
        latin1.decode(contentBytes, allowInvalid: true),
        cmap,
      );
      final cleaned = ParsedVirtualBook.normalizeExtractedText(extracted);
      if (cleaned.isNotEmpty) {
        pageTexts.add((pdfPage: i + 1, text: cleaned));
      }
    }

    if (pageTexts.isEmpty) {
      throw const FormatException(
        'No selectable text found in PDF (scanned image-only PDFs require OCR).',
      );
    }

    final drafts = _groupPagesIntoChapters(pageTexts);
    return ParsedVirtualBook.fromDrafts(VirtualCopyFormat.pdf, drafts);
  }

  static List<RawChapterDraft> _groupPagesIntoChapters(
    List<({int pdfPage, String text})> pages,
  ) {
    final drafts = <RawChapterDraft>[];
    var currentTitle = 'Pages ${pages.first.pdfPage}';
    var startPage = pages.first.pdfPage;
    var lastPage = pages.first.pdfPage;
    final buffer = StringBuffer();
    var detectedHeadingCount = 0;

    for (final page in pages) {
      final firstLine = page.text.split('\n').first.trim();
      final isHeading =
          firstLine.length <= 85 && _chapterStartRegex.hasMatch(firstLine);

      if (isHeading && buffer.isNotEmpty) {
        drafts.add(
          RawChapterDraft(
            title: currentTitle,
            text: buffer.toString(),
            startPdfPage: startPage,
            endPdfPage: lastPage,
          ),
        );
        buffer.clear();
        currentTitle = firstLine;
        startPage = page.pdfPage;
        detectedHeadingCount++;
      } else if (isHeading && buffer.isEmpty) {
        currentTitle = firstLine;
        detectedHeadingCount++;
      } else if (detectedHeadingCount == 0 &&
          (page.pdfPage - startPage) >= 5 &&
          buffer.isNotEmpty) {
        // Group unheaded PDFs into 5-page sections with exact PDF page bounds
        drafts.add(
          RawChapterDraft(
            title: startPage == lastPage
                ? 'Page $startPage'
                : 'Pages $startPage–$lastPage',
            text: buffer.toString(),
            startPdfPage: startPage,
            endPdfPage: lastPage,
          ),
        );
        buffer.clear();
        startPage = page.pdfPage;
        currentTitle = 'Page ${page.pdfPage}';
      }

      buffer.writeln(page.text);
      buffer.writeln();
      lastPage = page.pdfPage;
    }

    if (buffer.toString().trim().isNotEmpty) {
      final finalTitle = detectedHeadingCount > 0
          ? currentTitle
          : (startPage == lastPage
                ? 'Page $startPage'
                : 'Pages $startPage–$lastPage');
      drafts.add(
        RawChapterDraft(
          title: finalTitle,
          text: buffer.toString(),
          startPdfPage: startPage,
          endPdfPage: lastPage,
        ),
      );
    }

    return drafts;
  }

  static Map<int, _PdfObject> _parseIndirectObjects(
    List<int> bytes,
    String raw,
  ) {
    final map = <int, _PdfObject>{};
    final objHeader = RegExp(r'(?:^|[\r\n\s])(\d+)\s+(\d+)\s+obj\b');

    for (final match in objHeader.allMatches(raw)) {
      final objNum = int.parse(match.group(1)!);
      final bodyStart = match.end;
      final endObjIdx = raw.indexOf('endobj', bodyStart);
      if (endObjIdx == -1) continue;

      final slice = raw.substring(bodyStart, endObjIdx);
      final streamKeywordMatch = RegExp(
        r'stream\r?\n',
      ).firstMatch(slice);

      if (streamKeywordMatch == null) {
        map[objNum] = _PdfObject(id: objNum, dict: slice.trim());
      } else {
        final dictPart = slice.substring(0, streamKeywordMatch.start).trim();
        final dataStart = bodyStart + streamKeywordMatch.end;
        final endStreamIdx = raw.lastIndexOf('endstream', endObjIdx);
        if (endStreamIdx > dataStart) {
          var dataEnd = endStreamIdx;
          if (dataEnd > dataStart && bytes[dataEnd - 1] == 0x0A) dataEnd--;
          if (dataEnd > dataStart && bytes[dataEnd - 1] == 0x0D) dataEnd--;
          final rawStream = bytes.sublist(dataStart, dataEnd);
          final decoded = _decodePdfStream(dictPart, rawStream);
          map[objNum] = _PdfObject(
            id: objNum,
            dict: dictPart,
            streamBytes: decoded,
          );
        } else {
          map[objNum] = _PdfObject(id: objNum, dict: dictPart);
        }
      }
    }

    // Unpack PDF 1.5+ compressed Object Streams (/Type /ObjStm)
    final objStreams = map.values
        .where(
          (o) =>
              o.streamBytes != null &&
              RegExp(r'/Type\s*/ObjStm\b').hasMatch(o.dict),
        )
        .toList();
    for (final stm in objStreams) {
      final firstMatch = RegExp(r'/First\s+(\d+)').firstMatch(stm.dict);
      final nMatch = RegExp(r'/N\s+(\d+)').firstMatch(stm.dict);
      if (firstMatch == null || nMatch == null) continue;
      final firstOffset = int.parse(firstMatch.group(1)!);
      final count = int.parse(nMatch.group(1)!);
      final text = latin1.decode(stm.streamBytes!, allowInvalid: true);
      if (firstOffset >= text.length) continue;

      final headerTokens = text
          .substring(0, firstOffset)
          .trim()
          .split(RegExp(r'\s+'));
      final entries = <({int id, int relOffset})>[];
      for (var i = 0; i + 1 < headerTokens.length && entries.length < count; i += 2) {
        final id = int.tryParse(headerTokens[i]);
        final off = int.tryParse(headerTokens[i + 1]);
        if (id != null && off != null) {
          entries.add((id: id, relOffset: off));
        }
      }
      for (var i = 0; i < entries.length; i++) {
        final start = firstOffset + entries[i].relOffset;
        final end = i + 1 < entries.length
            ? firstOffset + entries[i + 1].relOffset
            : text.length;
        if (start >= 0 && start < end && end <= text.length) {
          map.putIfAbsent(
            entries[i].id,
            () => _PdfObject(
              id: entries[i].id,
              dict: text.substring(start, end).trim(),
            ),
          );
        }
      }
    }

    return map;
  }

  static List<int> _decodePdfStream(String dict, List<int> rawStream) {
    if (RegExp(r'/Filter\s*(?:\[\s*)?/FlateDecode\b').hasMatch(dict)) {
      try {
        return zlib.decode(rawStream);
      } catch (_) {
        try {
          return ZLibDecoder(raw: true).convert(rawStream);
        } catch (_) {
          return rawStream;
        }
      }
    }
    return rawStream;
  }

  static List<int> _resolveOrderedPageObjectIds(Map<int, _PdfObject> objects) {
    int? rootPagesId;
    for (final obj in objects.values) {
      if (RegExp(r'/Type\s*/Catalog\b').hasMatch(obj.dict)) {
        final m = RegExp(r'/Pages\s+(\d+)\s+\d+\s+R').firstMatch(obj.dict);
        if (m != null) {
          rootPagesId = int.parse(m.group(1)!);
          break;
        }
      }
    }

    final result = <int>[];
    final visited = <int>{};

    void visit(int id) {
      if (!visited.add(id)) return;
      final obj = objects[id];
      if (obj == null) return;

      if (RegExp(r'/Type\s*/Page\b(?!s)').hasMatch(obj.dict)) {
        result.add(id);
        return;
      }

      final kidsIdx = obj.dict.indexOf('/Kids');
      if (kidsIdx != -1) {
        final openBracket = obj.dict.indexOf('[', kidsIdx);
        final closeBracket = openBracket != -1
            ? obj.dict.indexOf(']', openBracket)
            : -1;
        if (openBracket != -1 && closeBracket != -1) {
          final kidsSlice = obj.dict.substring(openBracket + 1, closeBracket);
          for (final ref in RegExp(r'(\d+)\s+\d+\s+R').allMatches(kidsSlice)) {
            visit(int.parse(ref.group(1)!));
          }
        }
      }
    }

    if (rootPagesId != null) {
      visit(rootPagesId);
    }

    if (result.isEmpty) {
      final pageObjs = objects.values
          .where((o) => RegExp(r'/Type\s*/Page\b(?!s)').hasMatch(o.dict))
          .map((o) => o.id)
          .toList()
        ..sort();
      return pageObjs;
    }

    return result;
  }

  static List<int> _collectPageContentBytes(
    _PdfObject pageObj,
    Map<int, _PdfObject> objects,
  ) {
    if (pageObj.streamBytes != null) return pageObj.streamBytes!;

    final contentsIdx = pageObj.dict.indexOf('/Contents');
    if (contentsIdx == -1) return const [];
    final tail = pageObj.dict.substring(contentsIdx + '/Contents'.length).trimLeft();

    final refs = <int>[];
    if (tail.startsWith('[')) {
      final close = tail.indexOf(']');
      final listBody = close != -1 ? tail.substring(1, close) : tail;
      for (final m in RegExp(r'(\d+)\s+\d+\s+R').allMatches(listBody)) {
        refs.add(int.parse(m.group(1)!));
      }
    } else {
      final single = RegExp(r'^(\d+)\s+\d+\s+R').firstMatch(tail);
      if (single != null) {
        refs.add(int.parse(single.group(1)!));
      }
    }

    final combined = <int>[];
    for (final id in refs) {
      final bytes = objects[id]?.streamBytes;
      if (bytes != null) {
        combined.addAll(bytes);
        combined.add(0x0A);
      }
    }
    return combined;
  }

  static Map<int, String> _collectPageCMap(
    String pageDict,
    Map<int, _PdfObject> objects,
  ) {
    final cmap = <int, String>{};
    for (final obj in objects.values) {
      final stream = obj.streamBytes;
      if (stream == null) continue;
      final text = latin1.decode(stream, allowInvalid: true);
      if (!text.contains('begincmap')) continue;
      _parseToUnicodeCMap(text, cmap);
    }
    return cmap;
  }

  static void _parseToUnicodeCMap(String cmapText, Map<int, String> out) {
    final bfCharBlocks = RegExp(
      r'beginbfchar(.*?)endbfchar',
      dotAll: true,
    ).allMatches(cmapText);
    for (final block in bfCharBlocks) {
      final pairs = RegExp(
        r'<([0-9A-Fa-f]+)>\s*<([0-9A-Fa-f]+)>',
      ).allMatches(block.group(1)!);
      for (final pair in pairs) {
        final src = int.tryParse(pair.group(1)!, radix: 16);
        final dst = _hexToUnicodeString(pair.group(2)!);
        if (src != null && dst.isNotEmpty) {
          out[src] = dst;
        }
      }
    }

    final bfRangeBlocks = RegExp(
      r'beginbfrange(.*?)endbfrange',
      dotAll: true,
    ).allMatches(cmapText);
    for (final block in bfRangeBlocks) {
      final ranges = RegExp(
        r'<([0-9A-Fa-f]+)>\s*<([0-9A-Fa-f]+)>\s*<([0-9A-Fa-f]+)>',
      ).allMatches(block.group(1)!);
      for (final r in ranges) {
        final start = int.tryParse(r.group(1)!, radix: 16);
        final end = int.tryParse(r.group(2)!, radix: 16);
        final targetStart = int.tryParse(r.group(3)!, radix: 16);
        if (start != null &&
            end != null &&
            targetStart != null &&
            end - start <= 512) {
          for (var code = start; code <= end; code++) {
            out[code] = String.fromCharCode(targetStart + (code - start));
          }
        }
      }
    }
  }

  static String _extractTextFromContentStream(
    String stream,
    Map<int, String> cmap,
  ) {
    final out = StringBuffer();
    final btBlocks = RegExp(r'\bBT\b(.*?)\bET\b', dotAll: true).allMatches(stream);
    final segments = btBlocks.isNotEmpty
        ? btBlocks.map((m) => m.group(1)!)
        : [stream];

    for (final seg in segments) {
      var i = 0;
      while (i < seg.length) {
        final ch = seg[i];
        if (ch == '(') {
          final parsed = _readPdfLiteralString(seg, i);
          out.write(_applyCMapIfNeeded(parsed.value, cmap));
          i = parsed.nextIndex;
          continue;
        }
        if (ch == '<' && (i + 1 >= seg.length || seg[i + 1] != '<')) {
          final close = seg.indexOf('>', i + 1);
          if (close != -1) {
            final hex = seg.substring(i + 1, close).replaceAll(RegExp(r'\s+'), '');
            out.write(_decodeHexToken(hex, cmap));
            i = close + 1;
            continue;
          }
        }
        if (ch == '[') {
          final close = _findClosingBracket(seg, i);
          if (close != -1) {
            final arrayBody = seg.substring(i + 1, close);
            out.write(_extractTjArray(arrayBody, cmap));
            i = close + 1;
            continue;
          }
        }
        // Line-advance operators inside BT..ET (`T*`, `TD`, `Td`, `'`, `"`)
        if (seg.startsWith('T*', i)) {
          out.write('\n');
          i += 2;
          continue;
        }
        if ((seg.startsWith('Td', i) || seg.startsWith('TD', i)) &&
            (i == 0 || _isPdfDelimiter(seg[i - 1])) &&
            (i + 2 >= seg.length || _isPdfDelimiter(seg[i + 2]))) {
          out.write('\n');
          i += 2;
          continue;
        }
        i++;
      }
      out.write('\n');
    }

    return out.toString();
  }

  static String _extractTjArray(String body, Map<int, String> cmap) {
    final buf = StringBuffer();
    var i = 0;
    while (i < body.length) {
      final ch = body[i];
      if (ch == '(') {
        final parsed = _readPdfLiteralString(body, i);
        buf.write(_applyCMapIfNeeded(parsed.value, cmap));
        i = parsed.nextIndex;
      } else if (ch == '<') {
        final close = body.indexOf('>', i + 1);
        if (close == -1) break;
        final hex = body.substring(i + 1, close).replaceAll(RegExp(r'\s+'), '');
        buf.write(_decodeHexToken(hex, cmap));
        i = close + 1;
      } else if (ch == '-' || _isDigit(ch)) {
        final numMatch = RegExp(r'^-?\d+(?:\.\d+)?').firstMatch(body.substring(i));
        if (numMatch != null) {
          final kern = double.tryParse(numMatch.group(0)!) ?? 0;
          if (kern < -180) {
            buf.write(' ');
          }
          i += numMatch.end;
        } else {
          i++;
        }
      } else {
        i++;
      }
    }
    return buf.toString();
  }

  static ({String value, int nextIndex}) _readPdfLiteralString(
    String src,
    int start,
  ) {
    final buf = StringBuffer();
    var depth = 0;
    var i = start;

    while (i < src.length) {
      final c = src[i];
      if (c == '\\') {
        if (i + 1 >= src.length) break;
        final next = src[i + 1];
        switch (next) {
          case 'n':
            buf.write('\n');
            i += 2;
          case 'r':
            buf.write('\r');
            i += 2;
          case 't':
            buf.write('\t');
            i += 2;
          case 'b':
          case 'f':
            i += 2;
          case '(':
          case ')':
          case '\\':
            buf.write(next);
            i += 2;
          case '\n':
            i += 2;
          case '\r':
            i += (i + 2 < src.length && src[i + 2] == '\n') ? 3 : 2;
          default:
            final oct = RegExp(r'^[0-7]{1,3}').firstMatch(src.substring(i + 1));
            if (oct != null) {
              buf.writeCharCode(int.parse(oct.group(0)!, radix: 8));
              i += 1 + oct.end;
            } else {
              buf.write(next);
              i += 2;
            }
        }
        continue;
      }
      if (c == '(') {
        if (depth > 0) buf.write('(');
        depth++;
      } else if (c == ')') {
        depth--;
        if (depth <= 0) {
          return (value: buf.toString(), nextIndex: i + 1);
        }
        buf.write(')');
      } else {
        buf.write(c);
      }
      i++;
    }

    return (value: buf.toString(), nextIndex: src.length);
  }

  static int _findClosingBracket(String src, int openIdx) {
    var parenDepth = 0;
    for (var i = openIdx + 1; i < src.length; i++) {
      final c = src[i];
      if (c == '\\') {
        i++;
        continue;
      }
      if (c == '(') parenDepth++;
      if (c == ')' && parenDepth > 0) parenDepth--;
      if (c == ']' && parenDepth == 0) return i;
    }
    return -1;
  }

  static String _decodeHexToken(String hex, Map<int, String> cmap) {
    if (hex.isEmpty) return '';
    if (hex.startsWith('FEFF') || hex.startsWith('feff')) {
      return _hexToUnicodeString(hex.substring(4));
    }
    final buf = StringBuffer();
    final step = (cmap.keys.any((k) => k > 0xFF) && hex.length % 4 == 0) ? 4 : 2;
    for (var i = 0; i + step <= hex.length; i += step) {
      final code = int.tryParse(hex.substring(i, i + step), radix: 16);
      if (code == null) continue;
      buf.write(cmap[code] ?? String.fromCharCode(code));
    }
    return buf.toString();
  }

  static String _applyCMapIfNeeded(String raw, Map<int, String> cmap) {
    if (cmap.isEmpty) return raw;
    // Only apply single-byte CMap if characters look unprintable
    final hasControl = raw.codeUnits.any((u) => u < 32 && u != 9 && u != 10 && u != 13);
    if (!hasControl) return raw;
    final buf = StringBuffer();
    for (final unit in raw.codeUnits) {
      buf.write(cmap[unit] ?? String.fromCharCode(unit));
    }
    return buf.toString();
  }

  static String _hexToUnicodeString(String hex) {
    final padded = hex.length.isOdd ? '0$hex' : hex;
    if (padded.length >= 4 && padded.length % 4 == 0) {
      final units = <int>[];
      for (var i = 0; i < padded.length; i += 4) {
        final code = int.tryParse(padded.substring(i, i + 4), radix: 16);
        if (code != null) units.add(code);
      }
      return String.fromCharCodes(units);
    }
    final units = <int>[];
    for (var i = 0; i < padded.length; i += 2) {
      final code = int.tryParse(padded.substring(i, i + 2), radix: 16);
      if (code != null) units.add(code);
    }
    return String.fromCharCodes(units);
  }

  static bool _isDigit(String c) {
    final code = c.codeUnitAt(0);
    return code >= 48 && code <= 57;
  }

  static bool _isPdfDelimiter(String c) {
    return c == ' ' ||
        c == '\n' ||
        c == '\r' ||
        c == '\t' ||
        c == ')' ||
        c == '>' ||
        c == ']';
  }
}

class _PdfObject {
  const _PdfObject({
    required this.id,
    required this.dict,
    this.streamBytes,
  });

  final int id;
  final String dict;
  final List<int>? streamBytes;
}
