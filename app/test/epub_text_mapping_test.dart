import 'package:book_buddy_app/features/virtual_copy/epub_text_mapping.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // The chapter as stored: paragraphs split by blank lines, a list numbered
  // by the parser, and a picture marker.
  final stored = [
    'Attention is all you need',
    'The transformer dropped recurrence entirely. It relied on attention.',
    '1. Queries\n2. Keys\n3. Values',
    '￼',
    for (var i = 1; i <= 40; i++)
      'Paragraph $i explains how self-attention weighs every token against '
          'every other token in the sequence.',
  ].join('\n\n');
  // The same chapter as the EPUB renders it: other spacing, the list
  // numbered by CSS, curly punctuation.
  final rendered = TextKey(
    [
      'Attention is all you need',
      'The transformer dropped recurrence entirely. It relied on attention.',
      'Queries Keys Values',
      for (var i = 1; i <= 40; i++)
        'Paragraph $i explains how self‑attention weighs every token '
            'against every other token in the sequence.',
    ].join(' '),
  ).key;
  final chapter = ChapterAlignment(TextKey(stored), rendered);

  test('a rendered spot maps to the same words in the stored text', () {
    final at = rendered.indexOf('paragraph17explains');
    expect(
      chapter.charForRendered(at),
      stored.indexOf('Paragraph 17 explains'),
    );
    expect(chapter.charForRendered(0), 0);
    // Past the list, whose numbers only the stored text has.
    expect(
      chapter.charForRendered(rendered.indexOf('keysvalues')),
      stored.indexOf('Keys'),
    );
  });

  test('a stored spot maps to the same words when rendered', () {
    final at = stored.indexOf('weighs', stored.indexOf('Paragraph 30 '));
    expect(
      chapter.renderedForChar(at),
      rendered.indexOf('weighs', rendered.indexOf('paragraph30')),
    );
    // A spot between words goes to the next word.
    expect(
      chapter.renderedForChar(stored.indexOf(' It relied')),
      rendered.indexOf('itrelied'),
    );
    expect(chapter.renderedForChar(stored.length), rendered.length);
  });

  test('repeated text maps to the copy at the same spot', () {
    // Every paragraph ends with the same words.
    for (final n in [3, 20, 38]) {
      final at = stored.indexOf('every other', stored.indexOf('Paragraph $n '));
      final i = chapter.renderedForChar(at);
      expect(
        i,
        rendered.indexOf('everyother', rendered.indexOf('paragraph$n')),
      );
      expect(chapter.charForRendered(i), at);
    }
  });

  test('switching back and forth stays on the same spot', () {
    for (var i = 0; i < rendered.length; i += 97) {
      final there = chapter.charForRendered(i);
      final back = chapter.renderedForChar(there);
      expect(back, i, reason: 'rendered index $i');
    }
  });

  test('a selected range maps to the same words in the stored text', () {
    // "1. Queries Keys" selected: the stored list number is left out at the
    // start, and the range ends on the last word selected.
    final from = rendered.indexOf('queries');
    final to = from + 'querieskeys'.length;
    final range = chapter.storedRangeFor(from, to)!;
    expect(stored.substring(range.start, range.end), 'Queries\n2. Keys');
    expect(range.matches, 'querieskeys'.length);

    final p12 = rendered.indexOf('paragraph12');
    final words = chapter.storedRangeFor(
      p12,
      p12 + 'paragraph12explains'.length,
    )!;
    expect(stored.substring(words.start, words.end), 'Paragraph 12 explains');

    // A stored range drawn back on the page covers the same letters.
    final s = stored.indexOf('Paragraph 12 explains');
    expect(chapter.renderedForChar(s), p12);
    expect(
      chapter.renderedForChar(s + 'Paragraph 12 explains'.length),
      p12 + 'paragraph12explains'.length,
    );

    // Nothing in common: no range.
    expect(
      chapter.storedRangeFor(rendered.length, rendered.length + 4),
      isNull,
    );
  });
}
