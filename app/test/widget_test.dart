import 'package:book_buddy_app/app/app.dart';
import 'package:book_buddy_app/core/api_client.dart';
import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'support/fake_api_client.dart';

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
      fakeApi.bookmarksByBook[mill.id] = [bm];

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
      expect(find.text('Your bookmark lands in Chapter 2'), findsOneWidget);
      expect(find.textContaining('filled with names'), findsWidgets);

      // Chapter 2 is truncated exactly at the bookmark
      await tester.tap(find.byKey(const Key('chapter_tile_1')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('bookmark_divider')), findsOneWidget);
      expect(find.text('She found a ledger filled with names'), findsOneWidget);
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
    final fakeApi =
        FakeBookBuddyApiClient(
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
