import 'package:book_buddy_server/book_buddy_server.dart';
import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:test/test.dart';

/// Bold, italic, underlined and code text, kept as ranges of the text.
void main() {
  List<String> shown(String text, List<LocatedStyle> styles) => [
    for (final s in styles) '${s.kind.name}:${text.substring(s.start, s.end)}',
  ];

  group('HTML and EPUB', () {
    test('tags and inline CSS are recorded; the text is unchanged', () {
      final out = TxtHtmlParser.extractXhtmlChapterText('''
<html><body><h1>Notes</h1>
<p>Some <b>bold   text</b> and <em>italic <strong>both</strong></em>.</p>
<ul><li><code>SELECT *</code> runs a query</li></ul>
<p><span style="font-style: italic">css italic</span> and <u>under</u>.</p>
</body></html>''');
      final chapter = ParsedVirtualBook.fromDrafts(VirtualCopyFormat.epub, [
        RawChapterDraft(title: 'Notes', text: out.text, styleMarks: out.styles),
      ]).chapters.single;
      final text = chapter.extractedText;
      expect(text, contains('Some bold text and italic both.'));
      expect(shown(text, chapter.styles), [
        'bold:bold text',
        'italic:italic both',
        'bold:both',
        // The list bullet isn't part of the code.
        'code:SELECT *',
        'italic:css italic',
        'underline:under',
      ]);
    });

    test('marks are counted in non-space characters, so whitespace clean-up '
        "doesn't move them", () {
      const text = 'A  quick\n\n brown fox';
      // "quick" is non-space characters 1..6, "brown" 6..11.
      final placed = placeStyleMarks(text, const [
        StyleMark(TextStyleKind.italic, 1, 6),
        StyleMark(TextStyleKind.bold, 6, 11),
      ]);
      expect(shown(text, placed), ['italic:quick', 'bold:brown']);
    });

    test('runs of one kind that touch become one', () {
      const text = 'one two three';
      final merged = mergeStyles(text, const [
        LocatedStyle(TextStyleKind.italic, 4, 7),
        LocatedStyle(TextStyleKind.italic, 0, 3),
        LocatedStyle(TextStyleKind.bold, 8, 13),
      ]);
      expect(shown(text, merged), ['italic:one two', 'bold:three']);
    });
  });

  group('PDF', () {
    test('font names say which styles they are', () {
      expect(pdfFontStyleKinds('ZUDZEA+MinionPro'), isEmpty);
      expect(pdfFontStyleKinds('ZUDZEA+MinionPro-It'), {TextStyleKind.italic});
      expect(pdfFontStyleKinds('Times-BoldItalic'), {
        TextStyleKind.bold,
        TextStyleKind.italic,
      });
      expect(pdfFontStyleKinds('ZUDZEA+MyriadPro-SemiboldCond'), {
        TextStyleKind.bold,
      });
      expect(pdfFontStyleKinds('ZUDZEA+UbuntuMono'), {TextStyleKind.code});
      expect(pdfFontStyleKinds('CourierNewPSMT'), {TextStyleKind.code});
      // Ends in "it" but isn't italic.
      expect(pdfFontStyleKinds('ABCDEF+Summit'), isEmpty);
    });

    test('styled words are matched to the text however each side splits '
        'them, skipping words the text left out', () {
      const text =
          'Data systems have many components.\n\n'
          r'Run echo "$1,$2" now.';
      const plain = <TextStyleKind>{};
      const italic = {TextStyleKind.italic};
      const code = {TextStyleKind.code};
      final styles = alignStyledWords(text, const [
        StyledWord('Data', plain),
        StyledWord('systems', italic),
        StyledWord('have', plain),
        // A running header the text dropped.
        StyledWord('Chapter', plain),
        StyledWord('1', plain),
        StyledWord('many', plain),
        // Hyphenated across a line break.
        StyledWord('compo‐', italic),
        StyledWord('nents.', italic),
        StyledWord('Run', plain),
        StyledWord('echo', code),
        StyledWord(r'"$1', code),
        StyledWord(',', code),
        StyledWord(r'$2"', code),
        StyledWord('now.', plain),
      ]);
      expect(shown(text, styles), [
        'italic:systems',
        'italic:components.',
        r'code:echo "$1,$2"',
      ]);
    });

    test("a symbol keeps the PDF's style: a shell prompt isn't bold", () {
      const text = r'$ db_get 42';
      final styles = alignStyledWords(text, const [
        StyledWord(r'$', {TextStyleKind.code}),
        StyledWord('db_get', {TextStyleKind.code, TextStyleKind.bold}),
        StyledWord('42', {TextStyleKind.code, TextStyleKind.bold}),
      ]);
      expect(shown(text, styles), [r'code:$ db_get 42', 'bold:db_get 42']);
    });

    test('words are styled by the font run at the same place on the page', () {
      const bbox = '''
<page width="504.000000" height="661.500000">
<word xMin="72" yMin="100" xMax="100" yMax="112">Every</word>
<word xMin="104" yMin="100" xMax="150" yMax="112">correctly</word>
<word xMin="154" yMin="100" xMax="200" yMax="112">placed</word>
<word xMin="72" yMin="300" xMax="100" yMax="309">SELECT</word>
</page>''';
      // pdftohtml works at 1.5x, and lists text in its own order.
      const html = '''
<fontspec id="0" size="16" family="ZUDZEA+MinionPro" color="#231f20"/>
<fontspec id="1" size="16" family="ZUDZEA+MinionPro-It" color="#231f20"/>
<fontspec id="2" size="13" family="ZUDZEA+UbuntuMono" color="#000000"/>
<page number="1" position="absolute" top="0" left="0" height="992" width="756">
<text top="450" left="108" width="42" height="13" font="2"><b>SELECT</b></text>
<text top="150" left="108" width="48" height="18" font="0">Every </text>
<text top="150" left="156" width="69" height="18" font="1"><i>correctly</i></text>
<text top="150" left="225" width="75" height="18" font="0"> placed</text>
</page>''';
      final pages = PopplerPdfExtractor.styledWordsByPosition(bbox, html);
      expect(
        [for (final w in pages.single) '${w.text}:${w.kinds.length}'],
        ['Every:0', 'correctly:1', 'placed:0', 'SELECT:2'],
      );
      expect(pages.single[1].kinds, {TextStyleKind.italic});
      expect(pages.single[3].kinds, {TextStyleKind.code, TextStyleKind.bold});

      // Lines mostly in a code font are marked as such.
      final layout = PopplerPdfExtractor.parseBboxLayout('''
<page width="504.000000" height="661.500000">
<block><line xMin="72" yMin="100" xMax="200" yMax="112">
<word xMin="72" yMin="100" xMax="100" yMax="112">Every</word>
<word xMin="104" yMin="100" xMax="150" yMax="112">correctly</word>
<word xMin="154" yMin="100" xMax="200" yMax="112">placed</word>
</line></block>
<block><line xMin="72" yMin="300" xMax="100" yMax="309">
<word xMin="72" yMin="300" xMax="100" yMax="309">SELECT</word>
</line></block>
</page>''', styledPages: pages);
      expect(
        [for (final b in layout.single.blocks) b.lines.single.mono],
        [false, true],
      );
    });

    test('small code low on a page reads in its place, not as a footnote', () {
      PdfLine line(
        String text,
        double y, {
        double x = 72,
        double w = 360,
        double h = 12,
        bool mono = false,
      }) => PdfLine(
        text: text,
        xMin: x,
        yMin: y,
        xMax: x + w,
        yMax: y + h,
        mono: mono,
      );
      const prose =
          'Body text that runs right across the column and goes on for a '
          'while, as paragraphs do.';
      PdfLayoutCleaner cleaner({required bool mono}) => PdfLayoutCleaner([
        PdfPageLayout(
          width: 504,
          height: 661.5,
          blocks: [
            for (var y = 60.0; y < 340; y += 50)
              PdfBlock([line(prose, y), line(prose, y + 14)]),
            PdfBlock([line('This needs a query like the following:', 360)]),
            // Smaller type, low on the page.
            PdfBlock([
              line(
                'SELECT * FROM restaurants WHERE latitude > 51.4946',
                390,
                x: 89,
                w: 300,
                h: 8.5,
                mono: mono,
              ),
            ]),
            PdfBlock([line(prose, 420), line(prose, 434)]),
          ],
        ),
      ]);
      final asCode = cleaner(mono: true).textForPages(1, 1);
      expect(
        asCode,
        contains('like the following:\n\nSELECT * FROM restaurants'),
      );
      // In body type it would be taken for a footnote, at the page end.
      final asProse = cleaner(mono: false).textForPages(1, 1);
      expect(asProse, endsWith('latitude > 51.4946'));
    });
  });

  test('styling is moved onto stored text that has changed since', () {
    const fresh = 'A quick brown fox jumps.';
    const stored = 'Intro.\n\nA quick brown\nfox jumps.';
    final moved = relocateStyles(stored, fresh, const [
      LocatedStyle(TextStyleKind.italic, 2, 13),
    ]);
    expect(shown(stored, moved), ['italic:quick brown']);
  });

  test('spoiler-safe slices clip styling at the bookmark', () {
    const text = 'One two three four.';
    final chapter = VirtualChapter(
      id: 'c',
      userId: 'u',
      virtualCopyId: 'v',
      chapterIndex: 0,
      title: 'One',
      startCharOffset: 100,
      endCharOffset: 100 + text.length,
      wordCount: 4,
      extractedText: text,
      styles: const [
        TextStyleRun(
          kind: TextStyleKind.italic,
          startCharOffset: 104,
          endCharOffset: 113,
        ),
        TextStyleRun(
          kind: TextStyleKind.bold,
          startCharOffset: 114,
          endCharOffset: 118,
        ),
      ],
    );
    final slice = BookmarkPositionResolver.sliceChapter(
      chapter,
      spoilerSafe: true,
      maxCharOffset: 108,
    );
    expect(slice.visibleEndCharOffset, 108);
    expect(
      [
        for (final r in slice.styles)
          '${r.kind.name}:${r.startCharOffset}-${r.endCharOffset}',
      ],
      ['italic:104-108'],
    );
    final back = ChapterContentSlice.fromJson(
      BookmarkPositionResolver.sliceChapter(
        chapter,
        spoilerSafe: false,
      ).toJson(),
    );
    expect(back.styles.map((r) => r.kind), [
      TextStyleKind.italic,
      TextStyleKind.bold,
    ]);
  });
}
