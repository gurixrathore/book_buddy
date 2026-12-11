import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:pdfrx/pdfrx.dart';

import 'pdf_chapter_mapping.dart';
import 'pdf_page_text_mapping.dart';

/// A highlight on one PDF page: its annotation and the boxes (one per line)
/// it covers, in PDF page coordinates.
class PdfPageMark {
  const PdfPageMark(this.annotation, this.boxes);
  final Annotation annotation;
  final List<PdfRect> boxes;
}

/// Where a selection on PDF pages is in the stored text: one chapter's
/// book-wide [start]..[end].
typedef PdfSelectionSpot = ({VirtualChapter chapter, int start, int end});

/// A PDF page's text, as the viewer reads it, lined up with the stored text
/// of each chapter on the page.
class PdfMappedPage {
  PdfMappedPage(this.text, this.chapters);

  final PdfPageText text;
  final List<({VirtualChapter chapter, PdfPageTextMapping mapping})> chapters;

  int get pageNumber => text.pageNumber;

  /// The highlights among [annotations] that show on this page.
  List<PdfPageMark> marks(List<Annotation> annotations) => [
    for (final a in annotations)
      if (a.kind == AnnotationKind.highlight &&
          a.parentAnnotationId == null &&
          a.startCharOffset != null &&
          a.endCharOffset != null)
        for (final c in chapters)
          if (c.chapter.chapterIndex == a.chapterIndex)
            if (c.mapping.pageRangesFor(a.startCharOffset!, a.endCharOffset!)
                case final runs when runs.isNotEmpty)
              PdfPageMark(a, [
                for (final r in runs)
                  ...lineBoxes(text.charRects, r.start, r.end),
              ]),
  ];
}

/// Boxes covering characters [start]..[end] of a page, one per line run.
List<PdfRect> lineBoxes(List<PdfRect> charRects, int start, int end) {
  final boxes = <PdfRect>[];
  PdfRect? box;
  for (var i = start; i < end && i < charRects.length; i++) {
    final r = charRects[i];
    if (r.width <= 0 && r.height <= 0) continue; // line breaks and the like
    final current = box;
    if (current != null && _sameLine(current, r)) {
      box = current.merge(r);
    } else {
      if (current != null) boxes.add(current);
      box = r;
    }
  }
  if (box != null) boxes.add(box);
  return boxes;
}

/// Whether [r] continues the line of [box]: mostly the same height band,
/// and not far back to the left (which starts a new line or column).
bool _sameLine(PdfRect box, PdfRect r) {
  final overlap =
      (box.top < r.top ? box.top : r.top) -
      (box.bottom > r.bottom ? box.bottom : r.bottom);
  final smaller = box.height < r.height ? box.height : r.height;
  return overlap > smaller * 0.5 && r.left >= box.left - smaller;
}

/// Lines up PDF pages with the stored chapter text, each page once.
class PdfTextMapper {
  PdfTextMapper({required this.chapters, required this.chapterText});

  final List<VirtualChapter> chapters;

  /// A chapter's whole stored text.
  final Future<ChapterContentSlice> Function(int chapterIndex) chapterText;

  final _pages = <int, Future<PdfMappedPage>>{};

  /// [page]'s text lined up with its chapters' text.
  Future<PdfMappedPage> page(PdfPage page) =>
      _pages[page.pageNumber] ??= _map(page);

  Future<PdfMappedPage> _map(PdfPage page) async {
    final text = await page.loadStructuredText(ensureLoaded: true);
    final mapped = [
      for (final ch in chaptersOnPdfPage(chapters, page.pageNumber))
        (
          chapter: ch,
          mapping: await _mapping(text.fullText, ch, page.pageNumber),
        ),
    ];
    return PdfMappedPage(text, mapped);
  }

  Future<PdfPageTextMapping> _mapping(
    String pageText,
    VirtualChapter chapter,
    int pageNumber,
  ) async {
    final slice = await chapterText(chapter.chapterIndex);
    final range = pdfPageCharRange(chapter, pageNumber);
    return PdfPageTextMapping(
      pageText: pageText,
      chapterText: slice.visibleText,
      chapterStart: slice.startCharOffset,
      pageStart: range.start,
      pageEnd: range.end,
      // Without page starts, where the page is in the chapter is a guess.
      slack: range.exact ? 6000 : 10000,
    );
  }

  /// Where the selected [ranges] are in the stored text: the chapter most
  /// of the selection matches, from its first to its last matched
  /// character. Null if none of it is found.
  Future<PdfSelectionSpot?> spotFor(
    List<PdfPageTextRange> ranges,
    PdfPage Function(int pageNumber) pageOf,
  ) async {
    final found =
        <int, ({VirtualChapter chapter, int start, int end, int matches})>{};
    for (final range in ranges) {
      final mapped = await page(pageOf(range.pageNumber));
      for (final c in mapped.chapters) {
        final r = c.mapping.bookRangeFor(range.start, range.end);
        if (r == null) continue;
        final i = c.chapter.chapterIndex;
        final before = found[i];
        found[i] = before == null
            ? (
                chapter: c.chapter,
                start: r.start,
                end: r.end,
                matches: r.matches,
              )
            : (
                chapter: c.chapter,
                start: before.start < r.start ? before.start : r.start,
                end: before.end > r.end ? before.end : r.end,
                matches: before.matches + r.matches,
              );
      }
    }
    if (found.isEmpty) return null;
    final best = found.values.reduce((a, b) => b.matches > a.matches ? b : a);
    return (chapter: best.chapter, start: best.start, end: best.end);
  }
}
