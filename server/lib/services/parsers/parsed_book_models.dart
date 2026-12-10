import 'package:book_buddy_shared/book_buddy_shared.dart';

import 'heading_locator.dart';

class RawChapterDraft {
  const RawChapterDraft({
    required this.title,
    required this.text,
    this.startPdfPage,
    this.endPdfPage,
    this.headingHints = const [],
  });

  final String title;
  final String text;
  final int? startPdfPage;
  final int? endPdfPage;

  /// Section headings inside the chapter, in reading order.
  final List<HeadingHint> headingHints;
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
      final cleaned = normalizeExtractedText(draft.text);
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
