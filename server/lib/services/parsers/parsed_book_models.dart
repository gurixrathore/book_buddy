import 'package:book_buddy_shared/book_buddy_shared.dart';

import 'heading_locator.dart';
import 'image_locator.dart';
import 'page_locator.dart';
import 'style_locator.dart';

class RawChapterDraft {
  const RawChapterDraft({
    required this.title,
    required this.text,
    this.startPdfPage,
    this.endPdfPage,
    this.headingHints = const [],
    this.imageHints = const [],
    this.styleMarks = const [],
    this.styleWords = const [],
    this.pageWords = const [],
    this.sourcePath,
  });

  final String title;
  final String text;
  final int? startPdfPage;
  final int? endPdfPage;

  /// Section headings inside the chapter, in reading order.
  final List<HeadingHint> headingHints;

  /// Images, in reading order; [text] holds an [imageMarker] where each
  /// one goes.
  final List<ImageHint> imageHints;

  /// Styled text, counted in non-space characters of [text] (HTML/EPUB).
  final List<StyleMark> styleMarks;

  /// The chapter's words with their fonts' styles, to be matched to the
  /// cleaned text (PDF).
  final List<StyledWord> styleWords;

  /// The words of each PDF page from [startPdfPage] to [endPdfPage], to
  /// find where each page starts in the cleaned text (PDF).
  final List<List<String>> pageWords;

  /// The file in the book the text comes from (EPUB).
  final String? sourcePath;
}

class ParsedChapterRecord {
  const ParsedChapterRecord({
    required this.chapterIndex,
    required this.title,
    required this.extractedText,
    required this.startCharOffset,
    required this.endCharOffset,
    required this.wordCount,
    this.startPdfPage,
    this.endPdfPage,
    this.headings = const [],
    this.images = const [],
    this.styles = const [],
    this.pdfPageStarts = const [],
    this.sourcePath,
  });

  final int chapterIndex;
  final String title;
  final String extractedText;
  final int startCharOffset;
  final int endCharOffset;
  final int wordCount;
  final int? startPdfPage;
  final int? endPdfPage;

  /// Section headings, with offsets relative to [extractedText].
  final List<LocatedHeading> headings;

  /// Images, with offsets relative to [extractedText].
  final List<LocatedImage> images;

  /// Bold, italic, underlined and code text, relative to [extractedText].
  final List<LocatedStyle> styles;

  /// Where each PDF page from [startPdfPage] on starts in [extractedText];
  /// empty when unknown (not a PDF).
  final List<int> pdfPageStarts;

  /// The file in the book [extractedText] comes from (EPUB); null for
  /// other formats.
  final String? sourcePath;
}

class ParsedVirtualBook {
  const ParsedVirtualBook({
    required this.format,
    required this.chapters,
    required this.totalCharLength,
    required this.totalWords,
  });

  final VirtualCopyFormat format;
  final List<ParsedChapterRecord> chapters;
  final int totalCharLength;
  final int totalWords;

  /// Builds contiguous character-offset chapters so for every chapter:
  /// `endCharOffset - startCharOffset == extractedText.length`.
  factory ParsedVirtualBook.fromDrafts(
    VirtualCopyFormat format,
    List<RawChapterDraft> drafts,
  ) {
    final chapters = <ParsedChapterRecord>[];
    var cursor = 0;
    var totalWords = 0;

    for (final draft in drafts) {
      final placed = placeImages(
        draft.text,
        draft.imageHints,
        normalizeExtractedText,
      );
      final cleaned = placed.text;
      if (cleaned.isEmpty) continue;

      final words = countWords(cleaned);
      final idx = chapters.length;
      final start = cursor;
      final end = start + cleaned.length;

      chapters.add(
        ParsedChapterRecord(
          chapterIndex: idx,
          title: draft.title.trim().isEmpty
              ? 'Section ${idx + 1}'
              : draft.title.trim(),
          extractedText: cleaned,
          startCharOffset: start,
          endCharOffset: end,
          wordCount: words,
          startPdfPage: draft.startPdfPage,
          endPdfPage: draft.endPdfPage,
          headings: locateHeadings(cleaned, draft.headingHints),
          images: placed.images,
          styles: mergeStyles(cleaned, [
            ...placeStyleMarks(cleaned, draft.styleMarks),
            ...alignStyledWords(cleaned, draft.styleWords),
          ]),
          pdfPageStarts: locatePageStarts(cleaned, draft.pageWords),
          sourcePath: draft.sourcePath,
        ),
      );

      cursor = end;
      totalWords += words;
    }

    if (chapters.isEmpty) {
      throw const FormatException(
        'No readable text could be extracted from this virtual copy.',
      );
    }

    return ParsedVirtualBook(
      format: format,
      chapters: chapters,
      totalCharLength: cursor,
      totalWords: totalWords,
    );
  }

  static String normalizeExtractedText(String raw) {
    final unix = raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    final lines = unix.split('\n').map((l) => l.trimRight()).toList();
    final collapsed = lines.join('\n').replaceAll(RegExp(r'\n{3,}'), '\n\n');
    return collapsed.trim();
  }

  static int countWords(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return 0;
    return trimmed.split(RegExp(r'\s+')).length;
  }
}
