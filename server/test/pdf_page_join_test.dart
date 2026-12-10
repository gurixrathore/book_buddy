import 'package:book_buddy_server/book_buddy_server.dart';
import 'package:test/test.dart';

/// Paragraphs that carry on across a PDF page break.
void main() {
  PdfLine line(String text, double y) =>
      PdfLine(text: text, xMin: 72, yMin: y, xMax: 430, yMax: y + 12);
  PdfPageLayout page(List<String> paragraphs) => PdfPageLayout(
    width: 504,
    height: 661.5,
    blocks: [
      for (var i = 0; i < paragraphs.length; i++)
        PdfBlock([line(paragraphs[i], 80.0 + i * 40)]),
    ],
  );

  String read(String endOfPage, String startOfNext) => PdfLayoutCleaner([
    page(['Some opening text that runs on for a while.', endOfPage]),
    page([startOfNext, 'Another paragraph after that one.']),
  ]).textForPages(1, 2);

  test('a sentence cut after a closing bracket is joined back together', () {
    final text = read(
      '2. We will then go into the problems with distributed systems (Chapter 8)',
      'and what it means to achieve consensus (Chapter 9).',
    );
    expect(
      text,
      contains('(Chapter 8) and what it means to achieve consensus'),
    );
  });

  test('a bracket after a full stop ends the paragraph', () {
    final text = read(
      'This is covered elsewhere. (See Chapter 2.)',
      'and so a new paragraph starts here in lowercase.',
    );
    expect(text, contains('(See Chapter 2.)\n\nand so a new paragraph'));
  });

  test('a capitalised next page is never joined on', () {
    final text = read(
      'A note about systems (Chapter 8)',
      'Then a new paragraph starts on the next page.',
    );
    expect(text, contains('(Chapter 8)\n\nThen a new paragraph'));
  });
}
