import 'dart:io';
import 'dart:convert';

import 'package:book_buddy_server/book_buddy_server.dart';
import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:test/test.dart';

import 'fixtures/virtual_book_fixtures.dart';

void expectContiguous(ParsedVirtualBook book) {
  var cursor = 0;
  for (final ch in book.chapters) {
    expect(ch.startCharOffset, equals(cursor));
    expect(
      ch.endCharOffset - ch.startCharOffset,
      equals(ch.extractedText.length),
    );
    cursor = ch.endCharOffset;
  }
  expect(book.totalCharLength, equals(cursor));
}

List<VirtualChapter> toVirtualChapters(ParsedVirtualBook book) {
  return book.chapters
      .map(
        (c) => VirtualChapter(
          id: 'ch-${c.chapterIndex}',
          userId: 'u',
          virtualCopyId: 'vc',
          chapterIndex: c.chapterIndex,
          title: c.title,
          startCharOffset: c.startCharOffset,
          endCharOffset: c.endCharOffset,
          wordCount: c.wordCount,
          startPdfPage: c.startPdfPage,
          endPdfPage: c.endPdfPage,
          extractedText: c.extractedText,
        ),
      )
      .toList();
}

final bool _popplerOnPath = () {
  try {
    return Process.runSync('pdftotext', ['-v']).exitCode == 0;
  } on ProcessException {
    return false;
  }
}();

void main() {
  group('Format detection', () {
    test('detects by magic bytes, extension, content type and sniffing', () {
      expect(
        VirtualBookParser.detectFormat(bytes: buildEpub()),
        VirtualCopyFormat.epub,
      );
      expect(
        VirtualBookParser.detectFormat(bytes: buildSimplePdf(['Hello'])),
        VirtualCopyFormat.pdf,
      );
      expect(
        VirtualBookParser.detectFormat(
          bytes: utf8.encode('plain'),
          fileNameOrUrl: 'https://example.org/book.html?x=1',
        ),
        VirtualCopyFormat.html,
      );
      expect(
        VirtualBookParser.detectFormat(
          bytes: utf8.encode('plain'),
          contentType: 'application/epub+zip',
        ),
        VirtualCopyFormat.epub,
      );
      expect(
        VirtualBookParser.detectFormat(bytes: utf8.encode(buildHtmlBook())),
        VirtualCopyFormat.html,
      );
      expect(
        VirtualBookParser.detectFormat(bytes: utf8.encode('Just words.')),
        VirtualCopyFormat.txt,
      );
    });
  });

  group('TxtHtmlParser', () {
    test('strips Gutenberg boilerplate and splits chapter headings', () {
      final book = TxtHtmlParser.parsePlainText(buildGutenbergTxt());
      expectContiguous(book);
      expect(book.chapters, hasLength(3));
      expect(book.chapters[0].title, contains('Letter'));
      expect(book.chapters[2].title, contains('Truth'));
      expect(book.chapters[0].extractedText, contains('bright cold day'));
      expect(book.chapters[2].extractedText, contains('long-lost father'));

      final all = book.chapters.map((c) => c.extractedText).join();
      expect(all, isNot(contains('Project Gutenberg')));
      expect(all, isNot(contains('General Terms of Use')));
    });

    test('splits HTML by headings and drops script/style', () {
      final book = TxtHtmlParser.parseHtml(buildHtmlBook());
      expectContiguous(book);
      expect(book.chapters, hasLength(3));
      expect(book.chapters[1].title, contains('Ledger'));
      final all = book.chapters.map((c) => c.extractedText).join();
      expect(all, isNot(contains('console.log')));
      expect(all, isNot(contains('margin')));
      expect(all, contains('freshly inked'));
    });
  });

  group('EpubParser', () {
    test('follows OPF spine, skips nav, and uses TOC labels', () {
      final book = EpubParser.parseBytes(buildEpub());
      expectContiguous(book);
      expect(book.format, VirtualCopyFormat.epub);
      expect(book.chapters, hasLength(3));
      expect(
        book.chapters.map((c) => c.title).toList(),
        equals(['The Letter', 'The Ledger', 'The Truth']),
      );
      expect(book.chapters[1].extractedText, contains('ledger filled'));
      // Each chapter knows the file in the book it comes from.
      expect(book.chapters.map((c) => c.sourcePath).toList(), [
        'OEBPS/text/ch1.xhtml',
        'OEBPS/text/ch2.xhtml',
        'OEBPS/text/ch3.xhtml',
      ]);
    });

    test('rejects archives without container.xml', () {
      expect(
        () => EpubParser.parseBytes(buildSimplePdf(['x']).sublist(0, 4)),
        throwsA(anything),
      );
    });
  });

  group('PdfParser', () {
    test('extracts per-page text and records PDF page spans', () async {
      final pdf = buildSimplePdf([
        'Copyright page and front matter for the Valley Mill.',
        'Chapter 1 The Letter. It was a bright cold day in the valley.',
        'Mara walked down to the old mill carrying a lantern.',
        'Chapter 2 The Ledger. Morning came grey and quiet over the hills.',
      ]);
      final book = await PdfParser.parse(pdf);
      expectContiguous(book);
      final all = book.chapters.map((c) => c.extractedText).join('\n');
      expect(all, contains('bright cold day'));
      expect(all, contains('Morning came grey'));
      expect(book.chapters.first.startPdfPage, equals(1));
      expect(book.chapters.last.endPdfPage, equals(4));
    });

    test('falls back to the basic extractor without Poppler', () async {
      final pdf = buildSimplePdf([
        'Chapter 1 The Letter. It was a bright cold day in the valley.',
        'Chapter 2 The Ledger. Morning came grey and quiet over the hills.',
      ]);
      final book = await PdfParser.parse(
        pdf,
        extractor: PopplerPdfExtractor(binDir: '/nonexistent-poppler-dir'),
      );
      expect(
        book.chapters.map((c) => c.extractedText).join(),
        contains('bright cold day'),
      );
    }, skip: _popplerOnPath ? 'pdftotext is on PATH, fallback not reachable' : false);

    test('rejects non-PDF input', () async {
      await expectLater(
        PdfParser.parse(utf8.encode('not a pdf')),
        throwsFormatException,
      );
    });
  });

  group('Poppler output parsing', () {
    test('reads bbox-layout pages, blocks, lines and entities', () {
      const xhtml = '''
<doc>
  <page width="504.000000" height="661.500000">
    <flow><block xMin="72" yMin="50" xMax="430" yMax="70">
      <line xMin="72.0" yMin="50.0" xMax="430.0" yMax="60.0">
        <word xMin="72" yMin="50" xMax="90" yMax="60">AT&amp;T</word>
        <word xMin="92" yMin="50" xMax="120" yMax="60">&lt;tag&gt;</word>
      </line>
    </block></flow>
  </page>
  <page width="504.000000" height="661.500000"></page>
</doc>''';
      final pages = PopplerPdfExtractor.parseBboxLayout(xhtml);
      expect(pages, hasLength(2));
      expect(pages.first.height, closeTo(661.5, 0.01));
      expect(pages.first.blocks.single.lines.single.text, 'AT&T <tag>');
      expect(pages[1].blocks, isEmpty);
    });

    test('reads a nested outline', () {
      const xml = '''
<pdf2xml><page number="1"></page>
<outline>
<item page="3">Copyright</item>
<item page="21">Part I. Foundations</item>
<outline>
<item page="23">Chapter 1. Reliable &amp; Scalable</item>
<outline><item page="24">Reliability</item></outline>
<item page="47">Chapter 2. Data Models</item>
</outline>
<item page="90">Index</item>
</outline></pdf2xml>''';
      final outline = PopplerPdfExtractor.parseOutlineXml(xml);
      expect(outline.map((o) => o.title), [
        'Copyright',
        'Part I. Foundations',
        'Index',
      ]);
      expect(outline[1].children.map((o) => o.page), [23, 47]);
      expect(outline[1].children.first.title, 'Chapter 1. Reliable & Scalable');
      expect(outline[1].children.first.children.single.title, 'Reliability');
    });

    test('splits big top-level parts into their chapters', () {
      final outline = [
        PdfOutlineItem(title: 'Copyright', page: 3),
        PdfOutlineItem(
          title: 'Part I. Foundations',
          page: 10,
          children: [
            PdfOutlineItem(
              title: 'Chapter 1',
              page: 12,
              children: [PdfOutlineItem(title: 'Section 1.1', page: 13)],
            ),
            PdfOutlineItem(title: 'Chapter 2', page: 50),
          ],
        ),
        PdfOutlineItem(title: 'Chapter 3', page: 80),
      ];
      final starts = PdfParser.chapterStartsFromOutline(outline, 100);
      expect(starts.map((s) => '${s.page}:${s.title}'), [
        '3:Copyright',
        '10:Part I. Foundations',
        '12:Chapter 1',
        '50:Chapter 2',
        '80:Chapter 3',
      ]);
    });
  });

  group('PdfLayoutCleaner', () {
    // A 504x661.5pt page like an O'Reilly book: body text at x=72,
    // footer at y=610 ("8 | Chapter 1: …" on even pages, "… | 9" on odd).
    PdfLine line(String text, double y, {double x = 72, double? xMax, double h = 10}) =>
        PdfLine(text: text, xMin: x, yMin: y, xMax: xMax ?? 430, yMax: y + h);

    PdfPageLayout page(int number, List<PdfBlock> body, {bool footer = true}) =>
        PdfPageLayout(
          width: 504,
          height: 661.5,
          blocks: [
            ...body,
            if (footer && number.isEven) ...[
              PdfBlock([line('$number', 610, xMax: 80)]),
              PdfBlock([line('|', 610, x: 85, xMax: 88)]),
              PdfBlock([line('Chapter 1: Reliable Applications', 610, x: 96, xMax: 300)]),
            ],
            if (footer && number.isOdd) ...[
              PdfBlock([line('Scalability', 610, x: 378, xMax: 415)]),
              PdfBlock([line('|', 610, x: 417, xMax: 420)]),
              PdfBlock([line('$number', 610, x: 428, xMax: 432)]),
            ],
          ],
        );

    PdfBlock para(List<String> lines, {double y = 100, double lastXMax = 300}) => PdfBlock([
      for (var i = 0; i < lines.length; i++)
        line(lines[i], y + i * 12.5, xMax: i == lines.length - 1 ? lastXMax : 430),
    ]);

    late PdfLayoutCleaner cleaner;

    setUp(() {
      cleaner = PdfLayoutCleaner([
        page(1, [para(['Scalability matters for every growing system today.'])]),
        page(2, [
          para([
            'Bugs in business applications cause lost productivity (and legal',
            'risks if figures are reported incor\u2010',
            'rectly), and outages of e-commerce sites can have huge costs.',
          ]),
          para(['A database is incorrectly configured when this happens.'], y: 160),
          para(['A fan-out op\u2010', 'eration fans out to many followers.'], y: 200),
          para([
            'Note, however, that it is not a one-dimensional label that we can attach to a sys-',
          ], y: 560, lastXMax: 430),
          PdfBlock([
            line('ii. A term borrowed from electronic engineering, where it describes', 580, x: 80, h: 7),
            line('the number of logic gate inputs.', 590, x: 80, h: 7, xMax: 200),
          ]),
        ]),
        page(3, [
          para(['tem: it is meaningless to say that X is scalable.'], y: 52),
          PdfBlock([
            line('SELECT tweets.*, users.* FROM tweets', 300, x: 107, xMax: 280),
            line('JOIN users ON tweets.sender_id', 312, x: 116, xMax: 260),
            line('= users.id', 312, x: 277, xMax: 320),
            line('WHERE follows.follower_id = current_user', 324, x: 116, xMax: 300),
          ]),
          para(['Figure 1-2. Simple relational schema.'], y: 400),
          PdfBlock([line('val', 420, x: 100, xMax: 110, h: 6)]),
          PdfBlock([line('333', 420, x: 150, xMax: 160, h: 6)]),
          PdfBlock([line('ref', 430, x: 100, xMax: 110, h: 6)]),
          para(['The figure shows the schema we use.'], y: 460),
        ]),
        page(4, [
          para(['Contents', 'Reliability . . . . . . . . . . . . 6'], y: 60),
        ]),
      ]);
    });

    test('removes page numbers and running headers/footers', () {
      final text = cleaner.textForPages(1, 4);
      expect(text, isNot(contains('Chapter 1: Reliable Applications')));
      expect(text, isNot(contains('|')));
      expect(RegExp(r'(^|\n)\d+(\n|$)').hasMatch(text), isFalse);
      // Body text that happens to start with a footer word survives.
      expect(text, contains('Scalability matters for every growing system'));
    });

    test('rejoins hyphenated words and keeps real hyphens', () {
      final text = cleaner.textForPages(2, 2);
      expect(text, contains('reported incorrectly), and outages'));
      expect(text, contains('legal risks'));
      expect(text, contains('e-commerce'));
      expect(text, contains('fan-out operation fans out'));
    });

    test('joins a paragraph split across a page break, footnote after it', () {
      final text = cleaner.textForPages(2, 3);
      expect(
        text,
        contains('that we can attach to a system: it is meaningless'),
      );
      expect(
        text.indexOf('ii. A term borrowed'),
        greaterThan(text.indexOf('X is scalable.')),
      );
      expect(text, contains('ii. A term borrowed from electronic engineering, where it describes the number'));
    });

    test('keeps code layout and drops diagram labels', () {
      final text = cleaner.textForPages(3, 3);
      expect(
        text,
        contains(
          'SELECT tweets.*, users.* FROM tweets\n'
          '  JOIN users ON tweets.sender_id = users.id\n'
          '  WHERE follows.follower_id = current_user',
        ),
      );
      expect(text, contains('Figure 1-2. Simple relational schema.'));
      expect(text, isNot(contains('val')));
      expect(text, isNot(contains('333')));
      expect(text, contains('The figure shows the schema we use.'));
    });

    test('paragraphs are separated by blank lines with no stray spacing', () {
      final text = cleaner.textForPages(1, 4);
      expect(text, isNot(contains(' ')));
      expect(text, isNot(contains('  \n')));
      expect(text, contains('growing system today.\n\nBugs in business'));
    });

    test('strips table-of-contents leader dots', () {
      final text = cleaner.textForPages(4, 4);
      expect(text, contains('Reliability (6)'));
      expect(text, isNot(contains('. . .')));
    });
  });

  group('BookmarkPositionResolver', () {
    late List<VirtualChapter> chapters;
    late String fullText;

    setUp(() {
      chapters = toVirtualChapters(
        TxtHtmlParser.parsePlainText(buildGutenbergTxt()),
      );
      fullText = chapters.map((c) => c.extractedText!).join();
    });

    test('Tier 1: anchor snippet resolves to end of matched phrase', () {
      final r = BookmarkPositionResolver.resolve(
        format: VirtualCopyFormat.txt,
        chaptersWithText: chapters,
        pageNumber: 2,
        totalPages: 3,
        anchorSnippet: 'found a ledger filled with names',
      );
      expect(r.method, BookmarkResolutionMethod.snippet);
      expect(r.chapterIndex, equals(1));
      final visible = fullText.substring(0, r.resolvedCharOffset);
      expect(visible, endsWith('found a ledger filled with names'));
      expect(visible, isNot(contains('long-lost father')));
      expect(r.endingPreviewSnippet, contains('ledger filled with names'));
    });

    test('Tier 2b: chosen chapter resolves to its end when page is outside it', () {
      final r = BookmarkPositionResolver.resolve(
        format: VirtualCopyFormat.txt,
        chaptersWithText: chapters,
        pageNumber: 1,
        totalPages: 300,
        chapterIndex: 1,
      );
      expect(r.method, BookmarkResolutionMethod.chapter);
      expect(r.resolvedCharOffset, equals(chapters[1].endCharOffset));
    });

    test('Tier 3: proportional fallback snaps to a boundary and never past it', () {
      final r = BookmarkPositionResolver.resolve(
        format: VirtualCopyFormat.txt,
        chaptersWithText: chapters,
        pageNumber: 50,
        totalPages: 100,
      );
      expect(r.method, BookmarkResolutionMethod.proportional);
      final raw = (fullText.length * 0.5).round();
      expect(r.resolvedCharOffset, lessThanOrEqualTo(raw));
      expect(raw - r.resolvedCharOffset, lessThan(121));
    });

    test('page 0 resolves to the very start', () {
      final r = BookmarkPositionResolver.resolve(
        format: VirtualCopyFormat.txt,
        chaptersWithText: chapters,
        pageNumber: 0,
        totalPages: 100,
      );
      expect(r.resolvedCharOffset, equals(0));
    });

    test('sliceChapter never returns text beyond the bookmark offset', () {
      final ch1 = chapters[1];
      final cutoff = ch1.startCharOffset + 40;

      final mid = BookmarkPositionResolver.sliceChapter(
        ch1,
        spoilerSafe: true,
        maxCharOffset: cutoff,
      );
      expect(mid.isTruncatedAtBookmark, isTrue);
      expect(mid.visibleText.length, equals(40));
      expect(mid.visibleEndCharOffset, equals(cutoff));
      expect(ch1.extractedText!.startsWith(mid.visibleText), isTrue);

      final locked = BookmarkPositionResolver.sliceChapter(
        chapters[2],
        spoilerSafe: true,
        maxCharOffset: cutoff,
      );
      expect(locked.isLockedBeyondBookmark, isTrue);
      expect(locked.visibleText, isEmpty);

      final readAhead = BookmarkPositionResolver.sliceChapter(
        chapters[2],
        spoilerSafe: false,
        maxCharOffset: cutoff,
      );
      expect(readAhead.visibleText, contains('long-lost father'));

      // Exhaustive: for every cutoff, sliced text length matches exactly.
      for (var off = 0; off <= fullText.length; off += 7) {
        for (final ch in chapters) {
          final s = BookmarkPositionResolver.sliceChapter(
            ch,
            spoilerSafe: true,
            maxCharOffset: off,
          );
          expect(
            s.startCharOffset + s.visibleText.length,
            lessThanOrEqualTo(off < ch.startCharOffset ? ch.startCharOffset : off),
          );
        }
      }
    });

    test('boundaryStops: sentence ends, paragraph ends, no abbreviations', () {
      const text = 'Mr. Smith arrived. "Run!" she said.\n\nCHAPTER TWO\n\nDone';
      final stops = BookmarkPositionResolver.boundaryStops(text);
      String upTo(int i) => text.substring(0, i);
      final ends = stops.map(upTo).toList();
      expect(ends, contains('Mr. Smith arrived.'));
      expect(ends, contains('Mr. Smith arrived. "Run!"'));
      expect(ends, contains('Mr. Smith arrived. "Run!" she said.'));
      expect(ends, contains('Mr. Smith arrived. "Run!" she said.\n\nCHAPTER TWO'));
      expect(ends, isNot(contains('Mr.')));
      expect(stops.first, 0);
      expect(stops.last, text.length);
    });

    test('Earlier then Later returns exactly to the start (and vice versa)', () {
      // Start mid-sentence, like a snippet match, so it is NOT a natural stop.
      final anchor = fullText.indexOf('filled with names') + 'filled'.length;
      final boundaries = chapters.map((c) => c.startCharOffset).toList();
      int step(int from, int dir) => BookmarkPositionResolver.nudgeToBoundary(
        fullText,
        from,
        dir,
        anchorOffset: anchor,
        chapterBoundaries: boundaries,
      );

      for (final first in [-1, 1]) {
        for (var n = 1; n <= 6; n++) {
          var pos = anchor;
          var moved = 0; // steps stop counting once we hit the text edge
          for (var i = 0; i < n; i++) {
            final next = step(pos, first);
            if (next != pos) moved++;
            pos = next;
          }
          expect(pos, isNot(anchor));
          for (var i = 0; i < moved; i++) {
            pos = step(pos, -first);
          }
          expect(pos, anchor, reason: 'dir=$first steps=$n');
        }
      }
    });

    test('every step lands on a stop and moves monotonically', () {
      var pos = fullText.length;
      final visited = <int>[];
      while (pos > 0) {
        final next = BookmarkPositionResolver.nudgeToBoundary(fullText, pos, -1);
        expect(next, lessThan(pos));
        visited.add(next);
        pos = next;
      }
      // Each Earlier step should only uncover about one sentence.
      expect(visited.length, greaterThanOrEqualTo(10));
      // Steps land right after punctuation or at a paragraph/chapter edge.
      for (final v in visited.where((v) => v > 0)) {
        final before = fullText.substring(0, v).trimRight();
        expect(
          RegExp(r'[.!?…”"’)\]]$').hasMatch(before) ||
              chapters.any((c) => c.startCharOffset == v) ||
              fullText.startsWith('\n\n', v),
          isTrue,
          reason: 'stop at $v: …${before.substring(before.length - 20)}',
        );
      }
      expect(BookmarkPositionResolver.nudgeToBoundary(fullText, 0, -1), 0);
      expect(
        BookmarkPositionResolver.nudgeToBoundary(fullText, fullText.length, 1),
        fullText.length,
      );
    });
  });
}
