import 'package:book_buddy_shared/book_buddy_shared.dart';

import 'bookmark_position_resolver.dart';

class AnchoredSpan {
  const AnchoredSpan({
    required this.chapterIndex,
    required this.startCharOffset,
    required this.endCharOffset,
  });

  final int chapterIndex;
  final int startCharOffset;
  final int endCharOffset;
}

/// Finds where a quoted passage sits in a linked virtual copy.
///
/// Quotes typed from a physical book are rarely perfect, so matching is
/// tolerant: punctuation, case and whitespace are ignored, and when the
/// whole passage can't be found the opening and closing words are matched
/// separately. When a passage occurs more than once, the occurrence
/// nearest the quote's page number wins.
class AnnotationAnchorer {
  AnnotationAnchorer({
    required this.chapters,
    required this.format,
    this.totalPages,
    this.pdfPageOffset = 0,
  }) : fullText = chapters.map((c) => c.extractedText ?? '').join();

  final List<VirtualChapter> chapters;
  final VirtualCopyFormat format;
  final int? totalPages;
  final int pdfPageOffset;
  final String fullText;

  static const _edgeWords = 6;

  AnchoredSpan? anchorQuote(String quote, {int? pageNumber}) {
    final clean = quote.trim();
    if (clean.length < 4 || fullText.isEmpty) return null;
    final preferred = _expectedOffset(pageNumber);

    final whole = SnippetMatcher.findMatch(
      fullText,
      clean,
      preferredOffset: preferred,
    );
    if (whole != null) return _span(whole.startOffset, whole.endOffset);

    final words = clean.split(RegExp(r'\s+'));
    if (words.length < _edgeWords * 2) return null;
    final head = words.take(_edgeWords).join(' ');
    final tail = words.skip(words.length - _edgeWords).join(' ');

    final headMatch = SnippetMatcher.findMatch(
      fullText,
      head,
      preferredOffset: preferred,
    );
    if (headMatch == null) return null;

    // The tail must follow the head within a span close to the quote's
    // own length (allowing for typos and skipped words).
    final windowEnd = (headMatch.startOffset + clean.length * 2 + 200).clamp(
      0,
      fullText.length,
    );
    final window = fullText.substring(headMatch.endOffset, windowEnd);
    final tailMatch = SnippetMatcher.findMatch(window, tail);
    if (tailMatch == null) return null;
    return _span(
      headMatch.startOffset,
      headMatch.endOffset + tailMatch.endOffset,
    );
  }

  /// Validates a span selected directly in the chapter text.
  AnchoredSpan? spanFromOffsets(int start, int end) {
    final s = start.clamp(0, fullText.length);
    final e = end.clamp(0, fullText.length);
    if (e <= s) return null;
    return _span(s, e);
  }

  String textFor(AnchoredSpan span) =>
      fullText.substring(span.startCharOffset, span.endCharOffset);

  int? _expectedOffset(int? pageNumber) {
    if (pageNumber == null || pageNumber <= 0) return null;
    return BookmarkPositionResolver.resolve(
      format: format,
      chaptersWithText: chapters,
      pageNumber: pageNumber,
      totalPages: totalPages,
      pdfPageOffset: pdfPageOffset,
    ).resolvedCharOffset;
  }

  AnchoredSpan _span(int start, int end) {
    var chapterIndex = chapters.first.chapterIndex;
    for (final c in chapters) {
      if (start >= c.startCharOffset) chapterIndex = c.chapterIndex;
    }
    return AnchoredSpan(
      chapterIndex: chapterIndex,
      startCharOffset: start,
      endCharOffset: end,
    );
  }
}
