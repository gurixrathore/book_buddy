import 'package:book_buddy_shared/book_buddy_shared.dart';

class ResolvedBookmarkAlignment {
  const ResolvedBookmarkAlignment({
    required this.resolvedCharOffset,
    required this.totalCharLength,
    required this.method,
    required this.chapterIndex,
    required this.chapterTitle,
    required this.endingPreviewSnippet,
  });

  final int resolvedCharOffset;
  final int totalCharLength;
  final BookmarkResolutionMethod method;
  final int chapterIndex;
  final String chapterTitle;
  final String endingPreviewSnippet;

  BookmarkAlignmentPreview toPreview() {
    return BookmarkAlignmentPreview(
      resolvedCharOffset: resolvedCharOffset,
      totalCharLength: totalCharLength,
      resolutionMethod: method.wireValue,
      chapterIndex: chapterIndex,
      chapterTitle: chapterTitle,
      endingPreviewSnippet: endingPreviewSnippet,
    );
  }
}

/// Resolves physical/ebook bookmarks to an exact character cutoff inside a
/// linked virtual copy and enforces hard spoiler-safe substring slicing.
class BookmarkPositionResolver {
  const BookmarkPositionResolver._();

  /// The last words of [text] before [offset] (about [maxChars] long,
  /// starting at a word), used as a bookmark's anchor phrase so it resolves
  /// back to [offset]. Null when there are too few letters to match on.
  static String? anchorBefore(String text, int offset, {int maxChars = 80}) {
    final end = offset.clamp(0, text.length);
    var start = (end - maxChars).clamp(0, end);
    if (start > 0 && !_isSpace(text.codeUnitAt(start - 1))) {
      // Skip the cut word.
      while (start < end && !_isSpace(text.codeUnitAt(start))) {
        start++;
      }
    }
    final words = text.substring(start, end).trim().split(RegExp(r'\s+'));
    final snippet = words.where((w) => w.isNotEmpty).join(' ');
    final letters = RegExp(r'[\p{L}\p{N}]', unicode: true)
        .allMatches(snippet)
        .length;
    return letters >= 8 ? snippet : null;
  }

  static bool _isSpace(int unit) =>
      unit == 0x20 || unit == 0x0A || unit == 0x0D || unit == 0x09;

  static ResolvedBookmarkAlignment resolve({
    required VirtualCopyFormat format,
    required List<VirtualChapter> chaptersWithText,
    required int pageNumber,
    int? totalPages,
    int pdfPageOffset = 0,
    int? chapterIndex,
    String? anchorSnippet,
    int? overrideCharOffset,
  }) {
    if (chaptersWithText.isEmpty) {
      throw ArgumentError('chaptersWithText must not be empty');
    }

    final fullText = chaptersWithText
        .map((c) => c.extractedText ?? '')
        .join();
    final totalChars = fullText.length;

    if (pageNumber <= 0 || totalChars == 0) {
      final first = chaptersWithText.first;
      return ResolvedBookmarkAlignment(
        resolvedCharOffset: 0,
        totalCharLength: totalChars,
        method: BookmarkResolutionMethod.proportional,
        chapterIndex: first.chapterIndex,
        chapterTitle: first.title,
        endingPreviewSnippet: '',
      );
    }

    final int? expectedOffset = (totalPages != null && totalPages > 0)
        ? ((pageNumber / totalPages).clamp(0.0, 1.0) * totalChars).round()
        : null;

    // 0. Explicit manual Earlier/Later nudge override
    if (overrideCharOffset != null) {
      final clamped = overrideCharOffset.clamp(0, totalChars);
      return _buildResult(
        fullText: fullText,
        chapters: chaptersWithText,
        offset: clamped,
        method: BookmarkResolutionMethod.manual,
      );
    }

    // Tier 1: Exact fuzzy anchor snippet match
    final cleanSnippet = anchorSnippet?.trim();
    if (cleanSnippet != null && cleanSnippet.length >= 4) {
      final match = SnippetMatcher.findMatch(
        fullText,
        cleanSnippet,
        preferredOffset: expectedOffset,
      );
      if (match != null) {
        return _buildResult(
          fullText: fullText,
          chapters: chaptersWithText,
          offset: match.endOffset.clamp(0, totalChars),
          method: BookmarkResolutionMethod.snippet,
        );
      }
    }

    // Tier 2a: Calibrated PDF page mapping
    if (format == VirtualCopyFormat.pdf) {
      final pdfChapters = chaptersWithText
          .where((c) => c.startPdfPage != null && c.endPdfPage != null)
          .toList();
      if (pdfChapters.isNotEmpty) {
        final maxPdfPage = pdfChapters.last.endPdfPage!;
        final targetPdfPage = (pageNumber + pdfPageOffset).clamp(1, maxPdfPage);
        VirtualChapter chosen = pdfChapters.first;
        for (final ch in pdfChapters) {
          if (targetPdfPage >= ch.startPdfPage! &&
              targetPdfPage <= ch.endPdfPage!) {
            chosen = ch;
            break;
          }
          if (ch.startPdfPage! <= targetPdfPage) {
            chosen = ch;
          }
        }
        final spanPages =
            (chosen.endPdfPage! - chosen.startPdfPage! + 1).clamp(1, 100000);
        final pagePosInChapter =
            (targetPdfPage - chosen.startPdfPage! + 1).clamp(1, spanPages);
        final ratio = pagePosInChapter / spanPages;
        final rawOffset =
            chosen.startCharOffset +
            ((chosen.endCharOffset - chosen.startCharOffset) * ratio).round();
        return _buildResult(
          fullText: fullText,
          chapters: chaptersWithText,
          offset: _snapToWordOrSentenceBoundary(fullText, rawOffset),
          method: BookmarkResolutionMethod.pdfPage,
        );
      }
    }

    // Tier 2b: User-confirmed chapter from Table of Contents
    if (chapterIndex != null) {
      final matchingChapter = chaptersWithText
          .where((c) => c.chapterIndex == chapterIndex)
          .firstOrNull;
      if (matchingChapter != null) {
        final int targetOffset;
        if (expectedOffset != null &&
            expectedOffset > matchingChapter.startCharOffset &&
            expectedOffset <= matchingChapter.endCharOffset) {
          targetOffset = _snapToWordOrSentenceBoundary(
            fullText,
            expectedOffset,
          );
        } else {
          targetOffset = matchingChapter.endCharOffset;
        }
        return _buildResult(
          fullText: fullText,
          chapters: chaptersWithText,
          offset: targetOffset,
          method: BookmarkResolutionMethod.chapter,
        );
      }
    }

    // Tier 3: Proportional page ratio fallback
    final proportionalRaw =
        expectedOffset ?? (pageNumber * 1650).clamp(0, totalChars);
    final snapped = _snapToWordOrSentenceBoundary(fullText, proportionalRaw);
    return _buildResult(
      fullText: fullText,
      chapters: chaptersWithText,
      offset: snapped,
      method: BookmarkResolutionMethod.proportional,
    );
  }

  /// Hard-truncates [chapter] at [maxCharOffset] when [spoilerSafe] is true.
  /// Guarantees zero characters from `offset > maxCharOffset` are returned.
  static ChapterContentSlice sliceChapter(
    VirtualChapter chapter, {
    required bool spoilerSafe,
    int? maxCharOffset,
  }) {
    final text = chapter.extractedText ?? '';
    // Only headings that are wholly visible (never one past the bookmark).
    List<ChapterHeading> headingsUpTo(int visibleEnd) => [
      for (final h in chapter.headings)
        if (h.endCharOffset <= visibleEnd) h,
    ];
    // A picture at the very end of the chapter shows once all of the
    // chapter does.
    List<ChapterImage> imagesUpTo(int visibleEnd) => [
      for (final i in chapter.images)
        if (i.startCharOffset < visibleEnd ||
            visibleEnd == chapter.endCharOffset)
          i,
    ];
    // Styling clipped to the visible text.
    List<TextStyleRun> stylesUpTo(int visibleEnd) => [
      for (final r in chapter.styles)
        if (r.startCharOffset < visibleEnd)
          r.endCharOffset <= visibleEnd
              ? r
              : TextStyleRun(
                  kind: r.kind,
                  startCharOffset: r.startCharOffset,
                  endCharOffset: visibleEnd,
                ),
    ];
    if (!spoilerSafe || maxCharOffset == null) {
      return ChapterContentSlice(
        chapterIndex: chapter.chapterIndex,
        title: chapter.title,
        visibleText: text,
        isTruncatedAtBookmark: false,
        isLockedBeyondBookmark: false,
        startCharOffset: chapter.startCharOffset,
        visibleEndCharOffset: chapter.endCharOffset,
        fullEndCharOffset: chapter.endCharOffset,
        headings: headingsUpTo(chapter.endCharOffset),
        images: imagesUpTo(chapter.endCharOffset),
        styles: stylesUpTo(chapter.endCharOffset),
      );
    }

    if (maxCharOffset <= chapter.startCharOffset) {
      return ChapterContentSlice(
        chapterIndex: chapter.chapterIndex,
        title: chapter.title,
        visibleText: '',
        isTruncatedAtBookmark: true,
        isLockedBeyondBookmark: true,
        startCharOffset: chapter.startCharOffset,
        visibleEndCharOffset: chapter.startCharOffset,
        fullEndCharOffset: chapter.endCharOffset,
        headings: headingsUpTo(chapter.startCharOffset),
        images: imagesUpTo(chapter.startCharOffset),
        styles: stylesUpTo(chapter.startCharOffset),
      );
    }

    if (maxCharOffset < chapter.endCharOffset) {
      final keepLen = (maxCharOffset - chapter.startCharOffset).clamp(
        0,
        text.length,
      );
      return ChapterContentSlice(
        chapterIndex: chapter.chapterIndex,
        title: chapter.title,
        visibleText: text.substring(0, keepLen),
        isTruncatedAtBookmark: true,
        isLockedBeyondBookmark: false,
        startCharOffset: chapter.startCharOffset,
        visibleEndCharOffset: chapter.startCharOffset + keepLen,
        fullEndCharOffset: chapter.endCharOffset,
        headings: headingsUpTo(chapter.startCharOffset + keepLen),
        images: imagesUpTo(chapter.startCharOffset + keepLen),
        styles: stylesUpTo(chapter.startCharOffset + keepLen),
      );
    }

    return ChapterContentSlice(
      chapterIndex: chapter.chapterIndex,
      title: chapter.title,
      visibleText: text,
      isTruncatedAtBookmark: false,
      isLockedBeyondBookmark: false,
      startCharOffset: chapter.startCharOffset,
      visibleEndCharOffset: chapter.endCharOffset,
      fullEndCharOffset: chapter.endCharOffset,
      headings: headingsUpTo(chapter.endCharOffset),
      images: imagesUpTo(chapter.endCharOffset),
      styles: stylesUpTo(chapter.endCharOffset),
    );
  }

  static final RegExp _abbreviation = RegExp(
    r'(?:^|[\s(])(?:Mr|Mrs|Ms|Dr|St|Jr|Sr|Prof|vs|etc|e\.g|i\.e|[A-Z])$',
  );

  /// Every position where the reader could plausibly have stopped: right
  /// after a sentence (`.`, `!`, `?`, `…`, optionally followed by closing
  /// quotes/brackets), at the end of a paragraph or heading line, at chapter
  /// boundaries, plus the text start/end and any [extraStops].
  ///
  /// The result is sorted and de-duplicated, so stepping through it is
  /// exactly reversible.
  static List<int> boundaryStops(
    String text, {
    Iterable<int> extraStops = const [],
  }) {
    final stops = <int>{0, text.length};
    const enders = {'.', '!', '?', '…'};
    const closers = {'"', "'", '”', '’', ')', ']', '»'};

    for (var i = 1; i <= text.length; i++) {
      final atEnd = i == text.length;
      final next = atEnd ? '' : text[i];
      final nextIsBreak = atEnd || next == ' ' || next == '\n' || next == '\t';
      if (!nextIsBreak) continue;

      final prev = text[i - 1];
      // End of a non-empty line followed by a blank line (paragraph/heading).
      if (next == '\n' &&
          i + 1 < text.length &&
          text[i + 1] == '\n' &&
          prev != '\n') {
        stops.add(i);
        continue;
      }

      // Walk back over closing quotes/brackets to the punctuation mark.
      var j = i - 1;
      while (j > 0 && closers.contains(text[j])) {
        j--;
      }
      if (!enders.contains(text[j])) continue;
      if (text[j] == '.') {
        final lineStart = text.lastIndexOf(RegExp(r'\s'), j - 1) + 1;
        final word = text.substring(lineStart.clamp(0, j), j);
        if (_abbreviation.hasMatch(word)) continue;
      }
      stops.add(i);
    }

    for (final extra in extraStops) {
      if (extra >= 0 && extra <= text.length) stops.add(extra);
    }
    return stops.toList()..sort();
  }

  /// Steps [currentOffset] to the previous (`direction < 0`) or next
  /// (`direction > 0`) stop from [boundaryStops].
  ///
  /// Because all stops come from one fixed, sorted list (which includes the
  /// bookmark's own matched position via [anchorOffset]), stepping Earlier
  /// then Later always returns to exactly where you started.
  static int nudgeToBoundary(
    String fullText,
    int currentOffset,
    int direction, {
    int? anchorOffset,
    Iterable<int> chapterBoundaries = const [],
  }) {
    if (fullText.isEmpty || direction == 0) {
      return currentOffset.clamp(0, fullText.length);
    }
    final current = currentOffset.clamp(0, fullText.length);
    final stops = boundaryStops(
      fullText,
      extraStops: [?anchorOffset, ...chapterBoundaries],
    );

    if (direction < 0) {
      for (var k = stops.length - 1; k >= 0; k--) {
        if (stops[k] < current) return stops[k];
      }
      return 0;
    }
    for (final stop in stops) {
      if (stop > current) return stop;
    }
    return fullText.length;
  }

  static String extractTrailingPreview(String fullText, int cutoffOffset) {
    if (cutoffOffset <= 0 || fullText.isEmpty) return '';
    final end = cutoffOffset.clamp(0, fullText.length);
    final windowStart = (end - 140).clamp(0, end);
    final rawWindow = fullText
        .substring(windowStart, end)
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (rawWindow.isEmpty) return '';
    final words = rawWindow.split(' ');
    if (words.length <= 15) {
      return windowStart > 0 ? '…$rawWindow' : rawWindow;
    }
    return '…${words.sublist(words.length - 15).join(' ')}';
  }

  static ResolvedBookmarkAlignment _buildResult({
    required String fullText,
    required List<VirtualChapter> chapters,
    required int offset,
    required BookmarkResolutionMethod method,
  }) {
    final clamped = offset.clamp(0, fullText.length);
    VirtualChapter containing = chapters.first;
    for (final ch in chapters) {
      if (clamped >= ch.startCharOffset && clamped <= ch.endCharOffset) {
        containing = ch;
        break;
      }
      if (ch.startCharOffset <= clamped) {
        containing = ch;
      }
    }

    return ResolvedBookmarkAlignment(
      resolvedCharOffset: clamped,
      totalCharLength: fullText.length,
      method: method,
      chapterIndex: containing.chapterIndex,
      chapterTitle: containing.title,
      endingPreviewSnippet: extractTrailingPreview(fullText, clamped),
    );
  }

  static int _snapToWordOrSentenceBoundary(String text, int rawOffset) {
    if (rawOffset <= 0) return 0;
    if (rawOffset >= text.length) return text.length;

    // Look back up to 120 chars for a clean sentence end (`.` / `!` / `?` / `\n`)
    final lookbackMin = (rawOffset - 120).clamp(0, rawOffset);
    for (var i = rawOffset; i > lookbackMin; i--) {
      final prev = text[i - 1];
      if (prev == '.' || prev == '!' || prev == '?' || prev == '\n') {
        return i;
      }
    }
    // Otherwise snap back to nearest whitespace so we never cut a word in half
    for (var i = rawOffset; i > (rawOffset - 40).clamp(0, rawOffset); i--) {
      if (text[i - 1] == ' ' || text[i - 1] == '\n') {
        return i - 1;
      }
    }
    return rawOffset;
  }
}
