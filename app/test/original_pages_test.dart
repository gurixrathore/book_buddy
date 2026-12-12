import 'package:book_buddy_app/app/app.dart';
import 'package:book_buddy_app/core/api_client.dart';
import 'package:book_buddy_app/features/virtual_copy/chapter_reader_screen.dart';
import 'package:book_buddy_app/features/virtual_copy/epub_book_screen.dart';
import 'package:book_buddy_app/features/virtual_copy/original_book_screen.dart';
import 'package:book_buddy_app/features/virtual_copy/pdf_chapter_mapping.dart';
import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'support/fake_api_client.dart';

/// Reading a PDF book in its original page layout.
void main() {
  final now = DateTime.utc(2026, 12, 10);
  const bookId = '44444444-4444-4444-8444-444444444444';

  test('pages past the bookmark are spoiler-locked', () {
    expect(spoilerSafePdfPageLimit(bookmarkPage: 8, pdfPageOffset: 19), 27);
    // No bookmark yet: only the pages before the book's page 1.
    expect(spoilerSafePdfPageLimit(pdfPageOffset: 19), 19);
    expect(spoilerSafePdfPageLimit(pdfPageOffset: 0), 1);
  });

  test('a bookmark saved in the EPUB pages gets a book page by its share '
      'of the text', () {
    expect(bookPageForChar(500, totalChars: 1000, totalPages: 200), 100);
    expect(bookPageForChar(0, totalChars: 1000, totalPages: 200), 1);
    // Only the very end is the last page (that marks the book finished).
    expect(bookPageForChar(999, totalChars: 1000, totalPages: 200), 199);
    expect(bookPageForChar(1000, totalChars: 1000, totalPages: 200), 200);
    // Without a page count, page 1.
    expect(bookPageForChar(500, totalChars: 1000, totalPages: null), 1);
  });

  test('a bookmark saved from a reader view sends its spot in the text', () {
    const request = CreateBookmarkRequest(
      pageNumber: 12,
      charOffset: 3456,
      shelve: false,
    );
    final json = request.toJson();
    expect(json['charOffset'], 3456);
    expect(CreateBookmarkRequest.fromJson(json).charOffset, 3456);
    expect(
      const CreateBookmarkRequest(pageNumber: 1).toJson(),
      isNot(contains('charOffset')),
    );
  });

  Future<FakeBookBuddyApiClient> openChapter(
    WidgetTester tester, {
    required VirtualCopyFormat format,
    String? longChapter,
    List<int> pageStarts = const [],
  }) async {
    tester.view.physicalSize = const Size(800, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final api = FakeBookBuddyApiClient([
      Book(
        id: bookId,
        userId: UserAccount.localOwnerId,
        title: 'Data Systems',
        authors: const ['A. Author'],
        totalPages: 600,
        medium: BookMedium.physical,
        status: ReadingStatus.reading,
        createdAt: now,
        updatedAt: now,
        hasVirtualCopy: true,
        currentBookmark: Bookmark(
          id: 'bm',
          userId: UserAccount.localOwnerId,
          bookId: bookId,
          pageNumber: 8,
          isCurrent: true,
          createdAt: now,
          updatedAt: now,
        ),
      ),
    ]);
    final base = api.buildOverviewFor(bookId);
    final copy = base.virtualCopy;
    api.copies[bookId] = base;
    api.overviewOverrides[bookId] = VirtualCopyOverview(
      virtualCopy: VirtualCopy(
        id: copy.id,
        userId: copy.userId,
        bookId: bookId,
        sourceType: VirtualCopySourceType.localUpload,
        format: format,
        parseStatus: 'ready',
        totalCharLength: copy.totalCharLength,
        totalWords: copy.totalWords,
        pdfPageOffset: 19,
        createdAt: now,
        updatedAt: now,
      ),
      chapters: [
        for (final (i, ch) in base.chapters.indexed)
          VirtualChapter(
            id: ch.id,
            userId: ch.userId,
            virtualCopyId: ch.virtualCopyId,
            chapterIndex: ch.chapterIndex,
            title: ch.title,
            startCharOffset: i == 0 && longChapter != null
                ? 0
                : ch.startCharOffset,
            endCharOffset: i == 0 && longChapter != null
                ? longChapter.length
                : ch.endCharOffset,
            wordCount: ch.wordCount,
            startPdfPage: [23, 47, 89][i % 3],
            endPdfPage: [46, 88, 120][i % 3],
            pdfPageStarts: i == 0 ? pageStarts : const [],
            sourcePath: format == VirtualCopyFormat.epub
                ? 'OEBPS/Text/chapter-$i.html'
                : null,
          ),
      ],
      currentAlignment: base.currentAlignment,
    );
    if (longChapter != null) {
      api.sliceOverrides[0] = ChapterContentSlice(
        chapterIndex: 0,
        title: 'Long chapter',
        visibleText: longChapter,
        isTruncatedAtBookmark: false,
        isLockedBeyondBookmark: false,
        startCharOffset: 0,
        visibleEndCharOffset: longChapter.length,
        fullEndCharOffset: longChapter.length,
      );
    }
    await tester.pumpWidget(
      ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(api)],
        child: const BookBuddyApp(),
      ),
    );
    await tester.pumpAndSettle();
    return api;
  }

  void go(WidgetTester tester, String location) =>
      GoRouter.of(tester.element(find.byType(Scaffold).first)).push(location);

  testWidgets('a PDF chapter opens its original pages at the bookmark', (
    tester,
  ) async {
    await openChapter(tester, format: VirtualCopyFormat.pdf);
    go(tester, '/books/$bookId/chapters/0');
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('open_original_pages')));
    await tester.pumpAndSettle();
    // Bookmark page 8 + offset 19 is inside chapter 0 (pages 23-46).
    expect(
      tester
          .widget<OriginalBookScreen>(find.byType(OriginalBookScreen))
          .initialPdfPage,
      27,
    );
    // The fake has no file to give, so the download fails with a retry.
    expect(find.text('Couldn’t download the book file'), findsOneWidget);
  });

  testWidgets('other chapters open at their first page', (tester) async {
    await openChapter(tester, format: VirtualCopyFormat.pdf);
    go(tester, '/books/$bookId/chapters/1');
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('open_original_pages')));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<OriginalBookScreen>(find.byType(OriginalBookScreen))
          .initialPdfPage,
      47,
    );
  });

  testWidgets('plain-text books have no original pages', (tester) async {
    await openChapter(tester, format: VirtualCopyFormat.txt);
    go(tester, '/books/$bookId/chapters/0');
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('open_original_pages')), findsNothing);

    go(tester, '/books/$bookId/original');
    await tester.pumpAndSettle();
    expect(
      find.text('Original pages are available for PDF and EPUB books.'),
      findsOneWidget,
    );
  });

  testWidgets('an EPUB chapter opens its original pages at the chapter', (
    tester,
  ) async {
    final api = await openChapter(tester, format: VirtualCopyFormat.epub);
    final chapter = api.overviewOverrides[bookId]!.chapters[1];
    go(tester, '/books/$bookId/chapters/1');
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('open_original_pages')));
    await tester.pumpAndSettle();
    expect(find.byType(ChapterReaderScreen), findsNothing);
    expect(find.byType(EpubBookScreen), findsOneWidget);
    expect(
      tester
          .widget<OriginalBookScreen>(find.byType(OriginalBookScreen))
          .initialCharOffset,
      chapter.startCharOffset,
    );
  });

  testWidgets('an EPUB switches back and forth at the same spot', (
    tester,
  ) async {
    final api = await openChapter(tester, format: VirtualCopyFormat.epub);
    final chapter = api.overviewOverrides[bookId]!.chapters[1];
    final spot = chapter.startCharOffset + 5;
    go(tester, '/books/$bookId/original?at=$spot');
    await tester.pumpAndSettle();
    // Contents first, then the switch, as in the chapter text's bar.
    double x(String key) => tester.getCenter(find.byKey(Key(key))).dx;
    expect(x('original_chapters'), lessThan(x('open_text_view')));

    for (var round = 0; round < 3; round++) {
      await tester.tap(find.byKey(const Key('open_text_view')));
      await tester.pumpAndSettle();
      final reader = tester.widget<ChapterReaderScreen>(
        find.byType(ChapterReaderScreen),
      );
      expect(reader.chapterIndex, 1);
      expect(reader.initialCharOffset, spot);

      await tester.tap(find.byKey(const Key('open_original_pages')));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<OriginalBookScreen>(find.byType(OriginalBookScreen))
            .initialCharOffset,
        spot,
        reason: 'round ${round + 1}',
      );
    }
  });

  test('pages and chapter text map to each other', () {
    final chapter = VirtualChapter(
      id: 'c',
      userId: 'u',
      virtualCopyId: 'v',
      chapterIndex: 4,
      title: 'Chapter 1',
      startCharOffset: 1000,
      endCharOffset: 25000,
      wordCount: 4000,
      startPdfPage: 23,
      endPdfPage: 46,
    );
    final next = VirtualChapter(
      id: 'd',
      userId: 'u',
      virtualCopyId: 'v',
      chapterIndex: 5,
      title: 'Chapter 2',
      startCharOffset: 25000,
      endCharOffset: 50000,
      wordCount: 4000,
      startPdfPage: 46,
      endPdfPage: 88,
    );
    expect(chapterForPdfPage([chapter, next], 30), chapter);
    // The page one chapter ends and the next starts on goes to the next.
    expect(chapterForPdfPage([chapter, next], 46), next);
    expect(chapterForPdfPage([chapter, next], 5), isNull);

    expect(charForPdfPage(chapter, 23), 1000);
    expect(pdfPageForChar(chapter, 1000), 23);
    expect(pdfPageForChar(chapter, 24999), 46);
    // There and back lands on the same page.
    for (var page = 23; page <= 46; page++) {
      expect(pdfPageForChar(chapter, charForPdfPage(chapter, page)), page);
    }
  });

  test('recorded page starts map exactly, both ways', () {
    // Pages 23-27; page 25 is a full-page figure with no text of its own.
    final chapter = VirtualChapter(
      id: 'c',
      userId: 'u',
      virtualCopyId: 'v',
      chapterIndex: 4,
      title: 'Chapter 1',
      startCharOffset: 1000,
      endCharOffset: 6000,
      wordCount: 800,
      startPdfPage: 23,
      endPdfPage: 27,
      pdfPageStarts: const [1000, 1730, 2950, 2950, 5100],
    );
    expect(charForPdfPage(chapter, 24), 1730);
    expect(charForPdfPage(chapter, 27), 5100);
    expect(pdfPageForChar(chapter, 1729), 23);
    expect(pdfPageForChar(chapter, 1730), 24);
    expect(pdfPageForChar(chapter, 2949), 24);
    // The figure page is skipped for the page its text continues on.
    expect(pdfPageForChar(chapter, 2950), 26);
    expect(pdfPageForChar(chapter, 5999), 27);
    for (final page in [23, 24, 26, 27]) {
      expect(pdfPageForChar(chapter, charForPdfPage(chapter, page)), page);
    }
    // Page starts that don't cover every page fall back to estimates.
    final partial = VirtualChapter(
      id: 'c',
      userId: 'u',
      virtualCopyId: 'v',
      chapterIndex: 4,
      title: 'Chapter 1',
      startCharOffset: 1000,
      endCharOffset: 6000,
      wordCount: 800,
      startPdfPage: 23,
      endPdfPage: 27,
      pdfPageStarts: const [1000, 1730],
    );
    expect(charForPdfPage(partial, 24), 2000);
  });

  testWidgets('switching back and forth stays on the same page', (
    tester,
  ) async {
    final text = [
      for (var i = 1; i <= 80; i++)
        'Paragraph $i. A system must keep working correctly even when '
            'things go wrong, and this sentence pads the paragraph out.',
    ].join('\n\n');
    // Pages 23-46, each starting partway into a line.
    final starts = [
      0,
      for (var p = 1; p < 24; p++)
        text.indexOf('keep working', text.indexOf('Paragraph ${p * 3 + 1}.')),
    ];
    await openChapter(
      tester,
      format: VirtualCopyFormat.pdf,
      longChapter: text,
      pageStarts: starts,
    );
    go(tester, '/books/$bookId/original?page=35');
    await tester.pumpAndSettle();

    for (var round = 0; round < 3; round++) {
      await tester.tap(find.byKey(const Key('open_text_view')));
      await tester.pumpAndSettle();
      final reader = tester.widget<ChapterReaderScreen>(
        find.byType(ChapterReaderScreen),
      );
      expect(reader.initialCharOffset, starts[35 - 23]);

      await tester.tap(find.byKey(const Key('open_original_pages')));
      await tester.pumpAndSettle();
      final original = tester.widget<OriginalBookScreen>(
        find.byType(OriginalBookScreen),
      );
      expect(original.initialPdfPage, 35, reason: 'round ${round + 1}');
    }

    // Scrolled by hand, the page whose text is at the top opens.
    await tester.tap(find.byKey(const Key('open_text_view')));
    await tester.pumpAndSettle();
    await tester.drag(find.byType(ChapterReaderScreen), const Offset(0, -1000));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('open_original_pages')));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<OriginalBookScreen>(find.byType(OriginalBookScreen))
          .initialPdfPage,
      inInclusiveRange(37, 38),
    );
  });

  testWidgets('the original pages switch back to the chapter text', (
    tester,
  ) async {
    await openChapter(tester, format: VirtualCopyFormat.pdf);
    go(tester, '/books/$bookId/original?page=30');
    await tester.pumpAndSettle();

    // Contents first, then the switch, as in the chapter text's bar.
    double x(String key) => tester.getCenter(find.byKey(Key(key))).dx;
    expect(x('original_chapters'), lessThan(x('open_text_view')));

    await tester.tap(find.byKey(const Key('open_text_view')));
    await tester.pumpAndSettle();
    expect(find.byType(OriginalBookScreen), findsNothing);
    final reader = tester.widget<ChapterReaderScreen>(
      find.byType(ChapterReaderScreen),
    );
    expect(reader.chapterIndex, 0);
  });

  testWidgets('the chapter text opens partway down, and the original '
      'pages open at the page being read', (tester) async {
    final text = [
      for (var i = 1; i <= 80; i++)
        'Paragraph $i. A system must keep working correctly even when '
            'things go wrong, and this sentence pads the paragraph out.',
    ].join('\n\n');
    await openChapter(tester, format: VirtualCopyFormat.pdf, longChapter: text);
    // Halfway through chapter 0 (PDF pages 23-46).
    go(tester, '/books/$bookId/chapters/0?at=${text.indexOf('Paragraph 41.')}');
    await tester.pumpAndSettle();
    final scroll = tester.state<ScrollableState>(
      find
          .descendant(
            of: find.byType(ChapterReaderScreen),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(scroll.position.pixels, greaterThan(0));
    expect(
      scroll.position.pixels,
      // Halfway down the whole text, not just the scrollable range.
      closeTo(
        (scroll.position.maxScrollExtent + scroll.position.viewportDimension) /
            2,
        300,
      ),
    );

    await tester.tap(find.byKey(const Key('open_original_pages')));
    await tester.pumpAndSettle();
    expect(find.byType(ChapterReaderScreen), findsNothing);
    final page = tester
        .widget<OriginalBookScreen>(find.byType(OriginalBookScreen))
        .initialPdfPage!;
    expect(page, inInclusiveRange(33, 37));
  });
}
