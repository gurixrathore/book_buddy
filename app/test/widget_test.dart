import 'package:book_buddy_app/app/app.dart';
import 'package:book_buddy_app/core/api_client.dart';
import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

class FakeBookBuddyApiClient implements BookBuddyApiClient {
  FakeBookBuddyApiClient(this._books, {this.catalogResults = const []});

  final List<Book> _books;
  final List<DiscoveredBook> catalogResults;
  final Map<String, List<Bookmark>> _bookmarksByBook = {};

  @override
  String get baseUrl => 'http://127.0.0.1:18085';

  @override
  Future<ServerHealthStatus> checkHealth() async {
    return const ServerHealthStatus(isOnline: true, pgvectorEnabled: true);
  }

  @override
  Future<UserAccount> getMe() async {
    final now = DateTime.utc(2026, 12, 9);
    return UserAccount(
      id: UserAccount.localOwnerId,
      displayName: 'Personal Reader',
      authProvider: 'local_owner',
      subscriptionTier: SubscriptionTier.owner,
      subscriptionStatus: SubscriptionStatus.active,
      createdAt: now,
      updatedAt: now,
    );
  }

  /// Per-query artificial latency, to reproduce out-of-order replies.
  final Map<String, Duration> searchDelays = {};

  @override
  Future<List<DiscoveredBook>> searchCatalog(String query) async {
    final delay = searchDelays[query];
    if (delay != null) await Future<void>.delayed(delay);
    final q = query.toLowerCase();
    return catalogResults
        .where((b) => b.title.toLowerCase().contains(q))
        .toList();
  }

  @override
  Future<IsbnLookupResponse> lookupIsbn(String isbn) async {
    final clean = IsbnUtils.normalize(isbn);
    final match = catalogResults
        .where((b) => b.isbn13 == clean || b.isbn10 == clean)
        .firstOrNull;
    final existing = _books
        .where((b) => b.isbn13 == clean || b.isbn10 == clean)
        .firstOrNull;
    return IsbnLookupResponse(
      isbn: clean,
      result: match,
      existingShelfBook: existing,
    );
  }

  @override
  Future<List<Book>> listBooks({
    ShelfFilter filter = ShelfFilter.all,
    String? searchQuery,
  }) async {
    var result = _books.toList();
    switch (filter) {
      case ShelfFilter.all:
        break;
      case ShelfFilter.reading:
        result = result
            .where((b) => b.status == ReadingStatus.reading)
            .toList();
      case ShelfFilter.onShelf:
        result = result
            .where(
              (b) =>
                  b.status == ReadingStatus.toRead ||
                  b.status == ReadingStatus.paused,
            )
            .toList();
      case ShelfFilter.finished:
        result = result
            .where((b) => b.status == ReadingStatus.finished)
            .toList();
    }
    final q = searchQuery?.trim().toLowerCase() ?? '';
    if (q.isNotEmpty) {
      result = result
          .where(
            (b) =>
                b.title.toLowerCase().contains(q) ||
                b.authors.any((a) => a.toLowerCase().contains(q)),
          )
          .toList();
    }
    return result;
  }

  @override
  Future<Book> createBook(CreateBookRequest request) async {
    final now = DateTime.utc(2026, 12, 9, 17);
    final created = Book(
      id: '22222222-2222-4222-8222-222222222222',
      userId: UserAccount.localOwnerId,
      title: request.title,
      subtitle: request.subtitle,
      authors: request.authors,
      description: request.description,
      googleBooksId: request.googleBooksId,
      isbn13: request.isbn13,
      isbn10: request.isbn10,
      coverUrl: request.coverUrl,
      totalPages: request.totalPages,
      medium: request.medium,
      status: request.status,
      createdAt: now,
      updatedAt: now,
    );
    _books.add(created);
    return created;
  }

  @override
  Future<Book> getBook(String bookId) async {
    return _books.firstWhere((b) => b.id == bookId);
  }

  @override
  Future<Book> updateBook(String bookId, UpdateBookRequest request) async {
    final idx = _books.indexWhere((b) => b.id == bookId);
    final existing = _books[idx];
    final updated = Book(
      id: existing.id,
      userId: existing.userId,
      title: request.title ?? existing.title,
      authors: request.authors ?? existing.authors,
      totalPages: request.totalPages ?? existing.totalPages,
      medium: request.medium ?? existing.medium,
      status: request.status ?? existing.status,
      createdAt: existing.createdAt,
      updatedAt: DateTime.utc(2026, 12, 9, 18),
      currentBookmark: existing.currentBookmark,
    );
    _books[idx] = updated;
    return updated;
  }

  @override
  Future<void> deleteBook(String bookId) async {
    _books.removeWhere((b) => b.id == bookId);
  }

  @override
  Future<List<Bookmark>> listBookmarks(String bookId) async {
    return _bookmarksByBook[bookId] ?? const [];
  }

  @override
  Future<Bookmark> saveBookmark(
    String bookId,
    CreateBookmarkRequest request,
  ) async {
    final idx = _books.indexWhere((b) => b.id == bookId);
    final book = _books[idx];
    final now = DateTime.now().toUtc();
    final history = (_bookmarksByBook[bookId] ?? const [])
        .map(
          (bm) => Bookmark(
            id: bm.id,
            userId: bm.userId,
            bookId: bm.bookId,
            pageNumber: bm.pageNumber,
            progressFraction: bm.progressFraction,
            note: bm.note,
            anchorSnippet: bm.anchorSnippet,
            isCurrent: false,
            createdAt: bm.createdAt,
            updatedAt: now,
          ),
        )
        .toList();

    final created = Bookmark(
      id: 'bm-${history.length + 1}',
      userId: UserAccount.localOwnerId,
      bookId: bookId,
      pageNumber: request.pageNumber,
      progressFraction: book.totalPages != null && book.totalPages! > 0
          ? (request.pageNumber / book.totalPages!).clamp(0.0, 1.0)
          : null,
      note: request.note,
      anchorSnippet: request.anchorSnippet,
      isCurrent: true,
      createdAt: now,
      updatedAt: now,
    );
    _bookmarksByBook[bookId] = [created, ...history];

    final nextStatus = request.markFinished
        ? ReadingStatus.finished
        : request.shelve
        ? ReadingStatus.paused
        : ReadingStatus.reading;

    _books[idx] = Book(
      id: book.id,
      userId: book.userId,
      title: book.title,
      authors: book.authors,
      totalPages: book.totalPages,
      medium: book.medium,
      status: nextStatus,
      lastReadAt: now,
      createdAt: book.createdAt,
      updatedAt: now,
      currentBookmark: created,
    );
    return created;
  }

  @override
  Future<void> deleteBookmark(String bookId, String bookmarkId) async {
    final list = [...?_bookmarksByBook[bookId]]
      ..removeWhere((b) => b.id == bookmarkId);
    _bookmarksByBook[bookId] = list;
  }

  @override
  String? resolveBookCoverUrl(Book book) => null;

  // --- Virtual copies (in-memory) ---
  static const chapterTexts = [
    'Mara walked down to the old mill carrying a lantern.',
    'She found a ledger filled with names she recognised.',
    'The miller was her long-lost father all along.',
  ];
  final Map<String, VirtualCopyOverview> _copies = {};
  int _cutoff = 0;

  List<FreeEbookCandidate> freeEbooks = const [
    FreeEbookCandidate(
      gutenbergId: 4242,
      title: 'The Valley Mill',
      authors: ['Hart, Mara'],
      txtUrl: 'https://www.gutenberg.org/ebooks/4242.txt.utf-8',
      downloadCount: 1200,
    ),
  ];
  String? lastLinkedUrl;

  VirtualCopyOverview _buildOverview(String bookId) {
    final now = DateTime.utc(2026, 12, 9);
    var start = 0;
    final chapters = <VirtualChapter>[];
    for (var i = 0; i < chapterTexts.length; i++) {
      final end = start + chapterTexts[i].length;
      chapters.add(
        VirtualChapter(
          id: 'ch$i',
          userId: UserAccount.localOwnerId,
          virtualCopyId: 'vc-$bookId',
          chapterIndex: i,
          title: 'Chapter ${i + 1}',
          startCharOffset: start,
          endCharOffset: end,
          wordCount: chapterTexts[i].split(' ').length,
        ),
      );
      start = end;
    }
    final hasBookmark = (_bookmarksByBook[bookId] ?? const []).isNotEmpty;
    final ch = chapters.lastWhere(
      (c) => c.startCharOffset < _cutoff,
      orElse: () => chapters.first,
    );
    return VirtualCopyOverview(
      virtualCopy: VirtualCopy(
        id: 'vc-$bookId',
        userId: UserAccount.localOwnerId,
        bookId: bookId,
        sourceType: VirtualCopySourceType.gutenberg,
        format: VirtualCopyFormat.txt,
        parseStatus: 'ready',
        totalCharLength: start,
        totalWords: 27,
        createdAt: now,
        updatedAt: now,
      ),
      chapters: chapters,
      currentAlignment: hasBookmark
          ? BookmarkAlignmentPreview(
              resolvedCharOffset: _cutoff,
              totalCharLength: start,
              resolutionMethod: 'snippet',
              chapterIndex: ch.chapterIndex,
              chapterTitle: ch.title,
              endingPreviewSnippet: chapterTexts
                  .join()
                  .substring(0, _cutoff)
                  .split(' ')
                  .reversed
                  .take(4)
                  .toList()
                  .reversed
                  .join(' '),
            )
          : null,
    );
  }

  void _markLinked(String bookId) {
    final idx = _books.indexWhere((b) => b.id == bookId);
    final b = _books[idx];
    _books[idx] = Book(
      id: b.id,
      userId: b.userId,
      title: b.title,
      authors: b.authors,
      totalPages: b.totalPages,
      medium: b.medium,
      status: b.status,
      createdAt: b.createdAt,
      updatedAt: b.updatedAt,
      currentBookmark: b.currentBookmark,
      hasVirtualCopy: true,
    );
    // Snippet-style alignment: end of "ledger filled with names"
    final full = chapterTexts.join();
    final anchor = 'ledger filled with names';
    _cutoff = full.indexOf(anchor) + anchor.length;
    _copies[bookId] = _buildOverview(bookId);
  }

  int freeEbookFailuresRemaining = 0;

  @override
  Future<List<FreeEbookCandidate>> listFreeEbooks(String bookId) async {
    if (freeEbookFailuresRemaining > 0) {
      freeEbookFailuresRemaining--;
      throw Exception('Project Gutenberg search timed out after 25s.');
    }
    return freeEbooks;
  }

  @override
  Future<VirtualCopyOverview?> getVirtualCopy(String bookId) async =>
      _copies.containsKey(bookId) ? _buildOverview(bookId) : null;

  @override
  Future<VirtualCopyOverview> linkVirtualCopyUrl(
    String bookId,
    String url, {
    VirtualCopySourceType sourceType = VirtualCopySourceType.url,
  }) async {
    lastLinkedUrl = url;
    _markLinked(bookId);
    return _buildOverview(bookId);
  }

  @override
  Future<VirtualCopyOverview> uploadVirtualCopy(
    String bookId, {
    required String fileName,
    required List<int> bytes,
  }) async {
    _markLinked(bookId);
    return _buildOverview(bookId);
  }

  @override
  Future<void> deleteVirtualCopy(String bookId) async {
    _copies.remove(bookId);
  }

  @override
  Future<VirtualCopyOverview> calibratePdfOffset(
    String bookId,
    int offset,
  ) async => _buildOverview(bookId);

  @override
  Future<BookmarkAlignmentPreview> nudgeAlignment(
    String bookId,
    int direction,
  ) async {
    _cutoff = (direction > 0)
        ? chapterTexts[0].length + chapterTexts[1].length
        : chapterTexts[0].length;
    return _buildOverview(bookId).currentAlignment!;
  }

  @override
  Future<ChapterContentSlice> getChapterSlice(
    String bookId,
    int chapterIndex, {
    bool readAhead = false,
  }) async {
    final ch = _buildOverview(bookId).chapters[chapterIndex];
    final text = chapterTexts[chapterIndex];
    final locked = !readAhead && _cutoff <= ch.startCharOffset;
    final truncated =
        !readAhead && !locked && _cutoff < ch.endCharOffset;
    final visible = locked
        ? ''
        : truncated
        ? text.substring(0, _cutoff - ch.startCharOffset)
        : text;
    return ChapterContentSlice(
      chapterIndex: chapterIndex,
      title: ch.title,
      visibleText: visible,
      isTruncatedAtBookmark: locked || truncated,
      isLockedBeyondBookmark: locked,
      startCharOffset: ch.startCharOffset,
      visibleEndCharOffset: ch.startCharOffset + visible.length,
      fullEndCharOffset: ch.endCharOffset,
    );
  }
}

void main() {
  testWidgets(
    'Tap cover -> save bookmark at page 68 -> return to shelf -> tap cover -> shows Page 68 resume banner',
    (WidgetTester tester) async {
      final now = DateTime.utc(2026, 12, 9);
      final dune = Book(
        id: '11111111-1111-4111-8111-111111111111',
        userId: UserAccount.localOwnerId,
        title: 'Dune',
        authors: const ['Frank Herbert'],
        totalPages: 412,
        medium: BookMedium.physical,
        status: ReadingStatus.toRead,
        createdAt: now,
        updatedAt: now,
      );

      final fakeApi = FakeBookBuddyApiClient([dune]);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [apiClientProvider.overrideWithValue(fakeApi)],
          child: const BookBuddyApp(),
        ),
      );
      await tester.pumpAndSettle();

      // 1. Tap book cover on shelf to open Reading Hub
      await tester.tap(find.text('Dune').first);
      await tester.pumpAndSettle();

      expect(find.text('Ready to begin reading'), findsOneWidget);

      // 2. Open Put Back on Shelf sheet & save bookmark at page 68
      await tester.tap(find.byKey(const Key('put_back_on_shelf_button')));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const Key('bookmark_page_input')),
        '68',
      );
      await tester.enterText(
        find.byKey(const Key('bookmark_note_input')),
        'Paul arrives on Arrakis',
      );
      await tester.ensureVisible(find.byKey(const Key('save_bookmark_submit')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('save_bookmark_submit')));
      await tester.pumpAndSettle();

      expect(find.text('You last left off on Page 68'), findsOneWidget);
      expect(find.text('Paul arrives on Arrakis'), findsWidgets);

      // 3. Return to Bookshelf -> verify cover shows Page 68 of 412 -> re-open cover
      await tester.pageBack();
      await tester.pumpAndSettle();

      expect(find.text('Page 68 of 412'), findsOneWidget);

      await tester.tap(find.text('Dune').first);
      await tester.pumpAndSettle();

      expect(find.text('You last left off on Page 68'), findsOneWidget);
    },
  );

  testWidgets(
    'Link free Gutenberg edition -> see bookmark alignment -> spoiler-safe chapters',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1200, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final now = DateTime.utc(2026, 12, 9);
      final bm = Bookmark(
        id: 'bm-1',
        userId: UserAccount.localOwnerId,
        bookId: '33333333-3333-4333-8333-333333333333',
        pageNumber: 2,
        anchorSnippet: 'ledger filled with names',
        isCurrent: true,
        createdAt: now,
        updatedAt: now,
      );
      final mill = Book(
        id: '33333333-3333-4333-8333-333333333333',
        userId: UserAccount.localOwnerId,
        title: 'The Valley Mill',
        authors: const ['Mara Hart'],
        totalPages: 3,
        medium: BookMedium.physical,
        status: ReadingStatus.paused,
        createdAt: now,
        updatedAt: now,
        currentBookmark: bm,
      );
      final fakeApi = FakeBookBuddyApiClient([mill]);
      fakeApi._bookmarksByBook[mill.id] = [bm];

      await tester.pumpWidget(
        ProviderScope(
          overrides: [apiClientProvider.overrideWithValue(fakeApi)],
          child: const BookBuddyApp(),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('The Valley Mill').first);
      await tester.pumpAndSettle();

      // Reading Hub -> Link a Virtual Copy
      expect(find.text('Link a Virtual Copy'), findsOneWidget);
      await tester.tap(find.byKey(const Key('virtual_copy_card')));
      await tester.pumpAndSettle();

      // Gutenberg suggestion -> Link
      final suggestion = find.byKey(const Key('free_ebook_4242'));
      expect(suggestion, findsOneWidget);
      await tester.tap(
        find.descendant(of: suggestion, matching: find.text('Link')),
      );
      await tester.pumpAndSettle();
      expect(fakeApi.lastLinkedUrl, contains('4242.txt'));

      // Virtual copy screen: alignment lands in Chapter 2
      expect(find.byKey(const Key('alignment_card')), findsOneWidget);
      expect(
        find.text('Your bookmark lands in Chapter 2'),
        findsOneWidget,
      );
      expect(find.textContaining('filled with names'), findsWidgets);

      // Chapter 2 is truncated exactly at the bookmark
      await tester.tap(find.byKey(const Key('chapter_tile_1')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('bookmark_divider')), findsOneWidget);
      expect(
        find.text('She found a ledger filled with names'),
        findsOneWidget,
      );
      expect(find.textContaining('recognised'), findsNothing);

      // Chapter 3 is locked until the reader opts in
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('chapter_tile_2')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('chapter_locked')), findsOneWidget);
      expect(find.textContaining('long-lost father'), findsNothing);

      await tester.tap(find.byKey(const Key('read_ahead_button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('confirm_read_ahead')));
      await tester.pumpAndSettle();
      expect(find.textContaining('long-lost father'), findsOneWidget);
    },
  );

  testWidgets('Gutenberg timeout shows Retry, and Retry loads suggestions', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final now = DateTime.utc(2026, 12, 9);
    final mill = Book(
      id: '44444444-4444-4444-8444-444444444444',
      userId: UserAccount.localOwnerId,
      title: 'The Valley Mill',
      authors: const ['Mara Hart'],
      totalPages: 3,
      medium: BookMedium.physical,
      status: ReadingStatus.toRead,
      createdAt: now,
      updatedAt: now,
    );
    final fakeApi = FakeBookBuddyApiClient([mill])
      ..freeEbookFailuresRemaining = 1;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(fakeApi)],
        child: const BookBuddyApp(),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('The Valley Mill').first);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('virtual_copy_card')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('free_ebooks_error')), findsOneWidget);
    expect(find.byKey(const Key('free_ebook_4242')), findsNothing);

    await tester.tap(find.byKey(const Key('free_ebooks_retry')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('free_ebooks_error')), findsNothing);
    expect(find.byKey(const Key('free_ebook_4242')), findsOneWidget);
  });

  testWidgets('A slow, older search reply never replaces newer results', (
    WidgetTester tester,
  ) async {
    final fakeApi = FakeBookBuddyApiClient(
      [],
      catalogResults: const [
        DiscoveredBook(title: 'Mathematics for Database Design'),
        DiscoveredBook(title: 'Mathematical Puzzles'),
      ],
    )
      ..searchDelays['Mathematic'] = const Duration(seconds: 2)
      ..searchDelays['Mathematics for Database'] = const Duration(
        milliseconds: 300,
      );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(fakeApi)],
        child: const BookBuddyApp(),
      ),
    );
    await tester.pumpAndSettle();
    GoRouter.of(tester.element(find.byType(Scaffold).first)).go('/add-book');
    await tester.pumpAndSettle();

    final field = find.byKey(const Key('catalog_search_field'));
    await tester.enterText(field, 'Mathematic');
    await tester.pump(const Duration(milliseconds: 400)); // slow search starts
    await tester.enterText(field, 'Mathematics for Database');
    await tester.pump(const Duration(milliseconds: 400)); // fast search starts
    await tester.pump(const Duration(milliseconds: 400)); // fast reply arrives
    expect(find.text('Mathematics for Database Design'), findsWidgets);
    expect(find.text('Mathematical Puzzles'), findsNothing);

    await tester.pump(const Duration(seconds: 3)); // stale slow reply arrives
    await tester.pumpAndSettle();
    expect(find.text('Mathematics for Database Design'), findsWidgets);
    expect(find.text('Mathematical Puzzles'), findsNothing);
  });
}
