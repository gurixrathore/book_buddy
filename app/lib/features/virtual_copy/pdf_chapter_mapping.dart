import 'package:book_buddy_shared/book_buddy_shared.dart';

// Moving between the chapter text and a PDF's original pages. Chapters
// imported with page starts ([VirtualChapter.pdfPageStarts]) map exactly,
// both ways from the same list, so switching back and forth stays put.
// Otherwise a spot is estimated by its share of the way through the
// chapter's pages.

/// The chapter's page starts, if they cover every one of its pages.
List<int>? _starts(VirtualChapter chapter) {
  final start = chapter.startPdfPage;
  if (start == null) return null;
  final pages = (chapter.endPdfPage ?? start) - start + 1;
  final starts = chapter.pdfPageStarts;
  return starts.length == pages ? starts : null;
}

/// The chapter whose pages include PDF page [page], or null.
VirtualChapter? chapterForPdfPage(List<VirtualChapter> chapters, int page) {
  VirtualChapter? found;
  for (final ch in chapters) {
    final start = ch.startPdfPage;
    if (start == null || start > page) continue;
    // Later chapters win where one ends on the page the next starts on.
    if ((ch.endPdfPage ?? start) >= page) found = ch;
  }
  return found;
}

/// Where PDF page [page] starts in [chapter]'s text (book-wide).
int charForPdfPage(VirtualChapter chapter, int page) {
  final start = chapter.startPdfPage;
  if (start == null) return chapter.startCharOffset;
  final starts = _starts(chapter);
  if (starts != null) {
    return starts[(page - start).clamp(0, starts.length - 1)];
  }
  final pages = (chapter.endPdfPage ?? start) - start + 1;
  final share = ((page - start) / pages).clamp(0.0, 1.0);
  final length = chapter.endCharOffset - chapter.startCharOffset;
  return chapter.startCharOffset + (share * length).floor();
}

/// Which PDF page holds book-wide character [charOffset] of [chapter], or
/// null if the chapter's pages aren't known.
int? pdfPageForChar(VirtualChapter chapter, int charOffset) {
  final start = chapter.startPdfPage;
  if (start == null) return null;
  final starts = _starts(chapter);
  if (starts != null) {
    // The last page starting at or before it (later pages win ties, so
    // pages with nothing in the text, like full-page figures, are skipped).
    var i = 0;
    while (i + 1 < starts.length && starts[i + 1] <= charOffset) {
      i++;
    }
    return start + i;
  }
  final end = chapter.endPdfPage ?? start;
  final length = chapter.endCharOffset - chapter.startCharOffset;
  if (length <= 0) return start;
  final share = ((charOffset - chapter.startCharOffset) / length).clamp(
    0.0,
    1.0,
  );
  return (start + (share * (end - start + 1)).floor()).clamp(start, end);
}

/// The part of [chapter]'s text (book-wide offsets) on PDF page [page], and
/// whether it is exact (from the chapter's page starts) or estimated.
({int start, int end, bool exact}) pdfPageCharRange(
  VirtualChapter chapter,
  int page,
) {
  final start = charForPdfPage(chapter, page);
  final last = chapter.endPdfPage ?? chapter.startPdfPage ?? page;
  final end = page < last
      ? charForPdfPage(chapter, page + 1)
      : chapter.endCharOffset;
  return (
    start: start,
    end: end < start ? start : end,
    exact: _starts(chapter) != null,
  );
}

/// The chapters with text on PDF page [page] (one ending and the next
/// starting can share a page).
List<VirtualChapter> chaptersOnPdfPage(
  List<VirtualChapter> chapters,
  int page,
) => [
  for (final ch in chapters)
    if (ch.startPdfPage != null &&
        ch.startPdfPage! <= page &&
        (ch.endPdfPage ?? ch.startPdfPage!) >= page)
      ch,
];
