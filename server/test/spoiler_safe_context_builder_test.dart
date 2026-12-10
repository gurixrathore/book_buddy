import 'dart:math';

import 'package:book_buddy_server/book_buddy_server.dart';
import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:test/test.dart';

/// Milestone 6: nothing past the bookmark may reach an AI prompt.
void main() {
  final now = DateTime.utc(2026, 12, 10);

  // Three chapters whose text is contiguous in the book. Every sentence
  // names its own position, so leaked text is easy to spot.
  final chapterTexts = [
    'One: the ledger opens. One: Mara counts the names. ',
    'Two: the river floods. Two: the bridge is lost at dusk. ',
    'Three: SECRET the traitor is Oren. Three: the end. ',
  ];
  final fullText = chapterTexts.join();
  late List<VirtualChapter> chapters;

  setUp(() {
    var offset = 0;
    chapters = [
      for (var i = 0; i < chapterTexts.length; i++)
        () {
          final ch = VirtualChapter(
            id: 'ch$i',
            userId: 'u',
            virtualCopyId: 'vc',
            chapterIndex: i,
            title: 'Chapter ${i + 1}',
            startCharOffset: offset,
            endCharOffset: offset + chapterTexts[i].length,
            wordCount: 10,
            extractedText: chapterTexts[i],
          );
          offset += chapterTexts[i].length;
          return ch;
        }(),
    ];
  });

  Annotation ann(
    String id, {
    String? parent,
    int? start,
    int? end,
    int? page,
    int? chapter,
    String? quote,
    String? note,
  }) => Annotation(
    id: id,
    userId: 'u',
    bookId: 'b',
    parentAnnotationId: parent,
    kind: quote != null ? AnnotationKind.highlight : AnnotationKind.note,
    highlightedText: quote,
    noteText: note,
    startCharOffset: start,
    endCharOffset: end,
    pageNumber: page,
    chapterIndex: chapter,
    tags: const [],
    createdAt: now,
    updatedAt: now,
  );

  test('kept text is exactly the book before the bookmark, for any cutoff', () {
    final rnd = Random(6);
    for (var i = 0; i < 500; i++) {
      final max = rnd.nextInt(fullText.length + 20);
      final min = rnd.nextBool() ? 0 : rnd.nextInt(max + 1);
      final ctx = SpoilerSafeContextBuilder.build(
        chapters: chapters,
        maxCharOffset: max,
        minCharOffset: min,
      );
      final clampedMax = max.clamp(0, fullText.length);
      final clampedMin = min.clamp(0, clampedMax);
      expect(
        ctx.chapters.map((c) => c.text).join(),
        fullText.substring(clampedMin, clampedMax),
        reason: 'min=$min max=$max',
      );
    }
  });

  test('mid-chapter bookmark cuts the chapter and drops later chapters', () {
    final cutoff = fullText.indexOf('Two: the bridge');
    final ctx = SpoilerSafeContextBuilder.build(
      chapters: chapters,
      maxCharOffset: cutoff,
    );
    expect(ctx.chapters.map((c) => c.chapterIndex), [0, 1]);
    expect(ctx.chapters[0].isComplete, isTrue);
    expect(ctx.chapters[1].isComplete, isFalse);
    expect(ctx.chapters[1].text, 'Two: the river floods. ');
    final all = ctx.chapters.map((c) => c.text).join();
    expect(all, isNot(contains('bridge')));
    expect(all, isNot(contains('SECRET')));
  });

  test('bookmark at a chapter boundary includes that chapter whole', () {
    final ctx = SpoilerSafeContextBuilder.build(
      chapters: chapters,
      maxCharOffset: chapters[1].endCharOffset,
    );
    expect(ctx.chapters.map((c) => c.isComplete), [true, true]);
  });

  test('annotations past the bookmark or without a position are left out', () {
    final cutoff = chapters[1].startCharOffset + 10; // inside chapter 2
    final secretStart = fullText.indexOf('SECRET');
    final ctx = SpoilerSafeContextBuilder.build(
      chapters: chapters,
      maxCharOffset: cutoff,
      bookmarkPage: 40,
      annotations: [
        ann('early', start: 5, end: 20, quote: 'the ledger opens'),
        ann('early-reply', parent: 'early', note: 'Mara is careful'),
        ann(
          'spoiler',
          start: secretStart,
          end: secretStart + 30,
          quote: 'SECRET',
        ),
        ann('spoiler-reply', parent: 'spoiler', note: 'Oren!? wow'),
        // Straddles the bookmark: starts before, ends after.
        ann('straddle', start: cutoff - 3, end: cutoff + 5, quote: 'straddle'),
        ann('page-ok', page: 40, quote: 'typed from page 40'),
        ann('page-ahead', page: 41, quote: 'typed from page 41'),
        ann('chapter-done', chapter: 0, note: 'chapter 1 thoughts'),
        ann('chapter-partial', chapter: 1, note: 'chapter 2 thoughts'),
        ann('floating', note: 'a note with no position'),
      ],
    );
    expect(ctx.annotations.map((a) => a.id).toSet(), {
      'early',
      'early-reply',
      'page-ok',
      'chapter-done',
    });
    expect(ctx.excludedAnnotationCount, 6);
  });

  test('session recap window excludes what was read before the session', () {
    final start = chapters[1].startCharOffset;
    final end = chapters[1].endCharOffset;
    final ctx = SpoilerSafeContextBuilder.build(
      chapters: chapters,
      minCharOffset: start,
      maxCharOffset: end,
      bookmarkPage: 60,
      sessionStartPage: 30,
      annotations: [
        ann('before', start: 5, end: 20, quote: 'old'),
        ann('during', start: start + 2, end: start + 12, quote: 'river'),
        ann('page-before', page: 29, quote: 'old page'),
        ann('page-during', page: 45, quote: 'new page'),
      ],
    );
    expect(ctx.chapters.single.text, chapterTexts[1]);
    expect(ctx.annotations.map((a) => a.id).toSet(), {'during', 'page-during'});
  });

  test('without a bookmark page, page-only quotes are left out', () {
    final ctx = SpoilerSafeContextBuilder.build(
      chapters: chapters,
      maxCharOffset: fullText.length,
      annotations: [ann('p', page: 1, quote: 'x')],
    );
    expect(ctx.annotations, isEmpty);
  });

  test('contents pages are recognised so they can be left out', () {
    for (final t in [
      'Table of Contents',
      'Contents',
      ' CONTENTS ',
      'table of  contents',
    ]) {
      expect(SummaryService.isContentsPage(t), isTrue, reason: t);
    }
    for (final t in [
      'Chapter 1. Contents of the Heart',
      'About this Book',
      'Copyright',
    ]) {
      expect(SummaryService.isContentsPage(t), isFalse, reason: t);
    }
  });

  test('verify() rejects a context that reaches past the bookmark', () {
    final bad = SpoilerSafeContext(
      maxCharOffset: 10,
      minCharOffset: 0,
      chapters: const [
        ContextChapter(
          chapterIndex: 0,
          title: 'x',
          text: 'abcdefghijkl',
          startCharOffset: 0,
          endCharOffset: 12,
          isComplete: false,
        ),
      ],
      annotations: const [],
      excludedAnnotationCount: 0,
    );
    expect(
      () => SpoilerSafeContextBuilder.verify(bad),
      throwsA(isA<SpoilerLeakError>()),
    );
  });
}
