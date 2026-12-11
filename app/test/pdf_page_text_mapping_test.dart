import 'package:book_buddy_app/features/virtual_copy/pdf_highlights.dart';
import 'package:book_buddy_app/features/virtual_copy/pdf_page_text_mapping.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdfrx/pdfrx.dart';

void main() {
  // The stored chapter, as the server's reader (Poppler) took it, with the
  // running head and page number dropped, and the next page's text after.
  const before = 'The end of the previous page, which is not this one. ';
  const stored =
      '${before}Reliable systems keep working when things go wrong. '
      'A fault is not a failure: the first is one part going wrong, the '
      'second is the whole system ceasing to work. We define efficiency '
      'by the profile of the load.\n\nNext page text follows here.';
  const chapterStart = 5000;
  final pageStart = chapterStart + before.length;
  final pageEnd = chapterStart + stored.indexOf('Next page');

  // The same page as the viewer (PDFium) reads it: a running head, broken
  // lines, a hyphenated word and an "fi" ligature.
  const page =
      '47 CHAPTER 1 Reliable, Scalable Systems\r\n'
      'Reliable systems keep working when things go wrong.\r\n'
      'A fault is not a failure: the ﬁrst is one part going wrong, the sec-\r\n'
      'ond is the whole system ceasing to work. We define efﬁciency\r\n'
      'by the profile of the load.';

  PdfPageTextMapping mapping({int? start, int slack = 3000}) =>
      PdfPageTextMapping(
        pageText: page,
        chapterText: stored,
        chapterStart: chapterStart,
        pageStart: start ?? pageStart,
        pageEnd: pageEnd,
        slack: slack,
      );

  String storedText(({int start, int end, int matches}) r) =>
      stored.substring(r.start - chapterStart, r.end - chapterStart);

  ({int start, int end}) pageSpan(String text) {
    final i = page.indexOf(text);
    return (start: i, end: i + text.length);
  }

  test('a selection on the page is the same words in the stored text', () {
    final m = mapping();
    final span = pageSpan('the ﬁrst is one part');
    expect(
      storedText(m.bookRangeFor(span.start, span.end)!),
      'the first is one part',
    );

    // Across a line break and a hyphenated word.
    final across = pageSpan('the sec-\r\nond is');
    expect(
      storedText(m.bookRangeFor(across.start, across.end)!),
      'the second is',
    );

    // Closing punctuation that was selected comes along.
    final sentence = pageSpan('when things go wrong.');
    expect(
      storedText(m.bookRangeFor(sentence.start, sentence.end)!),
      'when things go wrong.',
    );
  });

  test('the running head is not in the stored text', () {
    final m = mapping();
    final head = pageSpan('47 CHAPTER 1');
    expect(m.bookRangeFor(head.start, head.end), isNull);
  });

  test('a highlight in the stored text is drawn over the same words', () {
    final m = mapping();
    final from = chapterStart + stored.indexOf('efficiency');
    final r = m.pageRangesFor(from, from + 'efficiency'.length).single;
    expect(page.substring(r.start, r.end), 'efﬁciency');

    // Text on another page isn't drawn here.
    final next = chapterStart + stored.indexOf('Next page');
    expect(m.pageRangesFor(next, next + 9), isEmpty);
    final earlier = chapterStart + stored.indexOf('previous');
    expect(m.pageRangesFor(earlier, earlier + 8), isEmpty);
  });

  test('a page start that is only estimated still lines up', () {
    // 40 characters off, with a wide margin as when page starts are
    // unknown.
    final m = mapping(start: pageStart + 40, slack: 4000);
    final span = pageSpan('ceasing to work');
    expect(
      storedText(m.bookRangeFor(span.start, span.end)!),
      'ceasing to work',
    );
  });

  test('round trip: page to stored text and back', () {
    final m = mapping();
    for (final words in ['Reliable systems', 'whole system', 'the load']) {
      final span = pageSpan(words);
      final book = m.bookRangeFor(span.start, span.end)!;
      final back = m.pageRangesFor(book.start, book.end).single;
      expect(page.substring(back.start, back.end), words);
    }
  });

  test('a footnote read before the page still leaves the page in place', () {
    // PDFium can read a footnote first; the stored text has it last.
    const body =
        'Hardware faults are random and independent of each other: one '
        'machine failing does not imply that another will fail.';
    const note = 'i. Defined in the section on coping with load below.';
    const storedChapter = '$body\n\n$note\n\nThe next page starts here.';
    final m = PdfPageTextMapping(
      pageText:
          '$note\r\n'
          'Hardware faults are random and independent of each other: one\r\n'
          'machine failing does not imply that another will fail.\r\n'
          '12 | Chapter 1: Reliable Systems',
      chapterText: storedChapter,
      chapterStart: 0,
      pageStart: 0,
      pageEnd: storedChapter.indexOf('The next page'),
    );
    String pageOf(String stored) {
      final s = storedChapter.indexOf(stored);
      final r = m.pageRangesFor(s, s + stored.length).single;
      return m.pageText.substring(r.start, r.end);
    }

    expect(pageOf('independent of each other'), 'independent of each other');
    expect(pageOf('another will fail'), 'another will fail');
    expect(pageOf('coping with load'), 'coping with load');
    // The running foot is in no stored text.
    final foot = m.pageText.indexOf('12 | Chapter');
    expect(m.bookRangeFor(foot, m.pageText.length), isNull);
  });

  test('highlight boxes follow the lines', () {
    // Two lines of three characters (PDF coordinates: y up), with a line
    // break between that has no size.
    final rects = [
      const PdfRect(10, 700, 16, 690),
      const PdfRect(16, 700, 22, 690),
      const PdfRect(22, 700, 28, 690),
      const PdfRect(28, 700, 28, 700),
      const PdfRect(10, 686, 16, 676),
      const PdfRect(16, 686, 22, 676),
    ];
    final boxes = lineBoxes(rects, 1, 6);
    expect(boxes, hasLength(2));
    expect(boxes[0].left, 16);
    expect(boxes[0].right, 28);
    expect(boxes[1].left, 10);
    expect(boxes[1].right, 22);
  });
}
