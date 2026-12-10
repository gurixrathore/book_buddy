import 'package:book_buddy_server/book_buddy_server.dart';
import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:test/test.dart';

/// Section headings inside chapters.
void main() {
  group('locateHeadings', () {
    const text =
        'Intro paragraph about the book.\n\n'
        'Who Should Read this Book?\n\n'
        'If you develop applications, this is for you.\n\n'
        'SCOPE OF THIS BOOK\n\n'
        'Scope paragraph.';

    test('matches hints to whole paragraphs, ignoring case and punctuation',
        () {
      final found = locateHeadings(text, const [
        HeadingHint('Who Should Read this Book?', 1),
        HeadingHint('Scope of this Book', 2),
      ]);
      expect(found.map((h) => h.title), [
        'Who Should Read this Book?',
        'SCOPE OF THIS BOOK',
      ]);
      expect(found.map((h) => h.level), [1, 2]);
      for (final h in found) {
        expect(text.substring(h.start, h.end), h.title);
      }
    });

    test('skips hints that never appear and ignores long paragraphs', () {
      final found = locateHeadings(text, const [
        HeadingHint('Figure 1-1. Not in the text', 1),
        HeadingHint('If you develop applications, this is for you.', 1),
        HeadingHint('Scope of this Book', 1),
      ]);
      // The body sentence matches (it's short), the missing one is skipped.
      expect(found.map((h) => h.title), [
        'If you develop applications, this is for you.',
        'SCOPE OF THIS BOOK',
      ]);
      final long = 'x' * 200;
      expect(locateHeadings(long, [HeadingHint(long, 1)]), isEmpty);
    });

    test('a heading appearing twice is only taken once, in order', () {
      final found = locateHeadings(
        'Summary\n\nBody.\n\nSummary\n\nMore.',
        const [HeadingHint('Summary', 1)],
      );
      expect(found.single.start, 0);
    });
  });

  group('PDF', () {
    final outline = [
      PdfOutlineItem(title: 'Cover', page: 1),
      PdfOutlineItem(
        title: 'About this Book',
        page: 15,
        children: [
          PdfOutlineItem(title: 'Who Should Read this Book?', page: 16),
          PdfOutlineItem(title: 'Scope of this Book', page: 17),
        ],
      ),
      PdfOutlineItem(
        title: 'Chapter 1. Reliable Applications',
        page: 23,
        children: [
          PdfOutlineItem(
            title: 'Reliability',
            page: 26,
            children: [PdfOutlineItem(title: 'Hardware faults', page: 27)],
          ),
        ],
      ),
    ];

    test('sections come from the bookmarks below each chapter', () {
      final about = PdfParser.sectionHintsFromOutline(
        outline,
        'About this Book',
        15,
        22,
      );
      expect(about.map((h) => (h.text, h.level)), [
        ('Who Should Read this Book?', 1),
        ('Scope of this Book', 1),
      ]);
      final ch1 = PdfParser.sectionHintsFromOutline(
        outline,
        'Chapter 1. Reliable Applications',
        23,
        40,
      );
      expect(ch1.map((h) => (h.text, h.level)), [
        ('Reliability', 1),
        ('Hardware faults', 2),
      ]);
      expect(
        PdfParser.sectionHintsFromOutline(outline, 'Cover', 1, 14),
        isEmpty,
      );
    });

    test('without section bookmarks, larger type marks the headings', () {
      final hints = PdfParser.sectionHintsFromType(
        [
          (text: 'CHAPTER 1', size: 30),
          (text: 'Reliable Applications', size: 30),
          (text: 'Reliability', size: 22.7),
          (text: 'Hardware faults', size: 18.9),
          (text: '12', size: 22),
        ],
        'Chapter 1. Reliable Applications',
      );
      expect(hints.map((h) => (h.text, h.level)), [
        ('Reliability', 1),
        ('Hardware faults', 2),
      ]);
    });

    test('the layout cleaner reports lines set in larger type', () {
      PdfLine line(String text, double y, double h) => PdfLine(
        text: text,
        xMin: 72,
        yMin: y,
        xMax: 300,
        yMax: y + h,
      );
      final cleaner = PdfLayoutCleaner([
        PdfPageLayout(
          width: 504,
          height: 661.5,
          blocks: [
            PdfBlock([line('Reliability', 100, 22.7)]),
            for (var i = 0; i < 6; i++)
              PdfBlock([
                line('Body text that runs on for a while, line $i.', 140 + i * 30, 14.2),
              ]),
          ],
        ),
      ]);
      expect(
        cleaner.largeLinesForPages(1, 1).map((l) => l.text),
        ['Reliability'],
      );
    });
  });

  group('EPUB and HTML', () {
    test('HTML headings inside a chapter become sections', () {
      final book = TxtHtmlParser.parseHtml('''
<html><body>
<h2>Chapter I. The Letter</h2>
<p>${'The letter arrived on a grey morning. ' * 6}</p>
<h3>The Envelope</h3>
<p>It was sealed with wax.</p>
<h4>The Seal</h4>
<p>A crest of two herons.</p>
<h2>Chapter II. The Ledger</h2>
<p>${'The ledger was kept in the mill office. ' * 6}</p>
</body></html>''');
      final ch1 = book.chapters.first;
      expect(ch1.title, 'Chapter I. The Letter');
      expect(ch1.headings.map((h) => (h.title, h.level)), [
        ('The Envelope', 1),
        ('The Seal', 2),
      ]);
      expect(book.chapters[1].headings, isEmpty);
    });

    test('EPUB chapter files: headings after the title are sections', () {
      final out = TxtHtmlParser.extractXhtmlChapterText('''
<html><body>
<h1>The Letter</h1><p>Opening.</p>
<h2>The Envelope</h2><p>Sealed.</p>
<h3>The Seal</h3><p>Herons.</p>
</body></html>''');
      expect(out.detectedHeading, 'The Letter');
      expect(out.hints.map((h) => (h.text, h.level)), [
        ('The Envelope', 1),
        ('The Seal', 2),
      ]);
    });
  });

  test('backfill finds headings in stored text even if it has drifted', () {
    final parsed = TxtHtmlParser.parseHtml('''
<html><body>
<h2>Chapter I. The Letter</h2>
<p>${'The letter arrived on a grey morning. ' * 6}</p>
<h3>The Envelope</h3><p>It was sealed.</p>
</body></html>''');
    // Stored by an older parser: different spacing before the heading.
    final stored =
        '${'The letter arrived on a grey morning. ' * 6}\n\n\n'
        '  The Envelope\n\nIt was sealed.';
    final found = ChapterBackfill.headingsForStoredChapter(
      parsed,
      index: 0,
      title: 'Chapter I. The Letter',
      storedText: stored,
    );
    expect(found.single.title, 'The Envelope');
    expect(stored.substring(found.single.start, found.single.end),
        'The Envelope');
    expect(
      ChapterBackfill.headingsForStoredChapter(
        parsed,
        index: 0,
        title: 'Some other chapter',
        storedText: stored,
      ),
      isEmpty,
    );
  });

  test('spoiler-safe slices only include headings before the bookmark', () {
    const text = 'Opening.\n\nFirst Section\n\nBody.\n\nSecond Section\n\nMore.';
    final chapter = VirtualChapter(
      id: 'c',
      userId: 'u',
      virtualCopyId: 'v',
      chapterIndex: 0,
      title: 'One',
      startCharOffset: 100,
      endCharOffset: 100 + text.length,
      wordCount: 8,
      extractedText: text,
      headings: [
        for (final h in locateHeadings(text, const [
          HeadingHint('First Section', 1),
          HeadingHint('Second Section', 1),
        ]))
          ChapterHeading(
            title: h.title,
            level: h.level,
            startCharOffset: 100 + h.start,
            endCharOffset: 100 + h.end,
          ),
      ],
    );
    final cut = 100 + text.indexOf('Body.') + 5;
    final slice = BookmarkPositionResolver.sliceChapter(
      chapter,
      spoilerSafe: true,
      maxCharOffset: cut,
    );
    expect(slice.headings.map((h) => h.title), ['First Section']);
    final full = BookmarkPositionResolver.sliceChapter(
      chapter,
      spoilerSafe: false,
    );
    expect(full.headings, hasLength(2));
    expect(ChapterContentSlice.fromJson(full.toJson()).headings.last.title,
        'Second Section');
  });

  group('deeper headings and lists', () {
    test('EPUB sub-sub-sections keep their levels', () {
      final out = TxtHtmlParser.extractXhtmlChapterText('''
<html><body><h1>Chapter</h1><p>Intro.</p>
<h2>Section</h2><p>a</p><h3>Sub</h3><p>b</p><h4>Sub-sub</h4><p>c</p>
<h5>Deeper</h5><p>d</p><h6>Deepest</h6><p>e</p></body></html>''');
      expect(out.hints.map((h) => (h.text, h.level)), [
        ('Section', 1),
        ('Sub', 2),
        ('Sub-sub', 3),
        ('Deeper', 4),
        ('Deepest', 4),
      ]);
    });

    test('PDF type sizes give one level each, largest first', () {
      final hints = PdfParser.sectionHintsFromType(const [
        (text: 'Big Section', size: 22.7),
        (text: 'Middle Part', size: 18.9),
        (text: 'Small Part', size: 16.1),
        (text: 'Another Big', size: 22.5),
      ], 'Chapter 1. Things');
      expect(hints.map((h) => (h.text, h.level)), [
        ('Big Section', 1),
        ('Middle Part', 2),
        ('Small Part', 3),
        ('Another Big', 1),
      ]);
    });

    test('PDF bookmarks three levels below the chapter are kept', () {
      final outline = [
        PdfOutlineItem(
          title: 'Chapter 1. Things',
          page: 1,
          children: [
            PdfOutlineItem(
              title: 'A',
              page: 1,
              children: [
                PdfOutlineItem(
                  title: 'B',
                  page: 2,
                  children: [PdfOutlineItem(title: 'C', page: 2)],
                ),
              ],
            ),
          ],
        ),
      ];
      final hints = PdfParser.sectionHintsFromOutline(
        outline,
        'Chapter 1. Things',
        1,
        3,
      );
      expect(hints.map((h) => (h.text, h.level)), [
        ('A', 1),
        ('B', 2),
        ('C', 3),
      ]);
    });

    test('HTML lists keep their bullets, numbers and nesting', () {
      final out = TxtHtmlParser.extractXhtmlChapterText('''
<html><body><h1>T</h1><p>Intro.</p>
<ul>
  <li>Alpha</li>
  <li><p>Beta</p><p>Beta more.</p>
    <ol start="3"><li>Three</li><li>Four <em>em</em></li></ol>
  </li>
</ul>
<ol><li>First</li><li>Second</li></ol>
<p>After.</p></body></html>''');
      final paragraphs = out.text
          .split('\n\n')
          .map((p) => p.replaceAll(RegExp(r'^ +'), ''))
          .toList();
      expect(paragraphs, [
        'T',
        'Intro.',
        '• Alpha',
        '• Beta',
        '\tBeta more.',
        '\t3. Three',
        '\t4. Four em',
        '1. First',
        '2. Second',
        'After.',
      ]);
    });
  });
}
