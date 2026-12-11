import 'package:book_buddy_server/services/parsers/page_locator.dart';
import 'package:test/test.dart';

/// Finding where each PDF page starts in a chapter's cleaned text.
void main() {
  List<String> words(String s) => s.split(RegExp(r'\s+'));

  test('a paragraph that runs onto the next page splits where the page '
      'does; running heads are skipped', () {
    const text =
        'Chapter 1 Reliability\n\n'
        'Faults are not failures, and a fault-tolerant system keeps '
        'working when parts of it fail.\n\n'
        'Hardware faults come first.';
    final starts = locatePageStarts(text, [
      words(
        'Chapter 1 Reliability Faults are not failures, and a '
        'fault-tolerant system',
      ),
      // The page's running head and number, then the rest of the sentence.
      words(
        'Reliability | 5 keeps working when parts of it fail. '
        'Hardware faults come first.',
      ),
    ]);
    expect(starts, [0, text.indexOf('keeps working')]);
  });

  test('words split differently by the PDF still match', () {
    const text = r'The components fail. Replication helps $1,$2 each.';
    final starts = locatePageStarts(text, [
      words('The compo‐ nents fail.'),
      words(r'Replication helps $1 , $2 each.'),
    ]);
    expect(starts, [0, text.indexOf('Replication')]);
  });

  test('a page with nothing in the text starts where the next one does', () {
    const text = 'First page words are here. Third page words are here.';
    final starts = locatePageStarts(text, [
      words('First page words are here.'),
      words('Port 1 Port 2 Network switch'), // diagram labels only
      words('Third page words are here.'),
    ]);
    expect(starts, [0, text.indexOf('Third'), text.indexOf('Third')]);
  });

  test('a page of fewer words than a run still counts', () {
    const text = 'Body text of page one goes on. Part II Distributed Data';
    final starts = locatePageStarts(text, [
      words('Body text of page one goes on.'),
      words('Part II'),
      words('Distributed Data'),
    ]);
    expect(starts, [0, text.indexOf('Part'), text.indexOf('Distributed')]);
  });

  test('a blank last page starts at the end; starts never go back', () {
    const text = 'Only words on the first page here.';
    final starts = locatePageStarts(text, [
      words('Only words on the first page here.'),
      const <String>[],
    ]);
    expect(starts, [0, text.length]);
    expect(locatePageStarts(text, const []), isEmpty);
  });

  test('page starts move onto text stored by an older parser', () {
    const fresh = 'Page one text is here.\n\nPage two text follows on.';
    const stored = 'Page one text is here. Page two text follows on.';
    final starts = [0, fresh.indexOf('Page two')];
    expect(relocatePageStarts(stored, fresh, starts), [
      0,
      stored.indexOf('Page two'),
    ]);
  });
}
