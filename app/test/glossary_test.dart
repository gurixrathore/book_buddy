import 'package:book_buddy_app/app/app.dart';
import 'package:book_buddy_app/core/api_client.dart';
import 'package:book_buddy_app/features/glossary/glossary_sheet.dart';
import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'support/fake_api_client.dart';

/// "Who is this again?": spoiler-free lookups of names and ideas.
void main() {
  final now = DateTime.utc(2026, 12, 11);
  const millId = '66666666-6666-4666-8666-666666666666';

  Book mill({bool bookmarked = true}) => Book(
    id: millId,
    userId: UserAccount.localOwnerId,
    title: 'The Valley Mill',
    authors: const ['Mara Hart'],
    totalPages: 120,
    medium: BookMedium.physical,
    status: ReadingStatus.reading,
    createdAt: now,
    updatedAt: now,
    hasVirtualCopy: true,
    currentBookmark: bookmarked
        ? Bookmark(
            id: 'bm-1',
            userId: UserAccount.localOwnerId,
            bookId: millId,
            pageNumber: 50,
            isCurrent: true,
            createdAt: now,
            updatedAt: now,
          )
        : null,
  );

  Future<FakeBookBuddyApiClient> openBook(
    WidgetTester tester, {
    Book? book,
    void Function(FakeBookBuddyApiClient api)? seed,
  }) async {
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final api = FakeBookBuddyApiClient([book ?? mill()]);
    seed?.call(api);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(api)],
        child: const BookBuddyApp(),
      ),
    );
    await tester.pumpAndSettle();
    GoRouter.of(
      tester.element(find.byType(Scaffold).first),
    ).push('/books/$millId');
    await tester.pumpAndSettle();
    return api;
  }

  testWidgets('the book page looks up a name and lists it afterwards', (
    tester,
  ) async {
    final api = await openBook(tester);
    expect(
      find.text('Look up a name, place or idea, using only what you’ve read.'),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const Key('glossary_card')));
    await tester.pumpAndSettle();
    expect(
      find.text('Answers use only what you’ve read, up to your bookmark.'),
      findsOneWidget,
    );
    await tester.enterText(
      find.byKey(const Key('glossary_term')),
      'the miller',
    );
    await tester.tap(find.byKey(const Key('glossary_ask')));
    await tester.pumpAndSettle();

    expect(api.glossaryRequests.single.term, 'the miller');
    final entry = find.byKey(const Key('glossary_entry'));
    expect(entry, findsOneWidget);
    expect(
      find.descendant(
        of: entry,
        matching: find.textContaining('Comes up 3 times · first in Chapter 1'),
      ),
      findsOneWidget,
    );

    // Closed and back on the book page, the card lists the lookup.
    Navigator.of(tester.element(entry)).pop();
    await tester.pumpAndSettle();
    expect(find.text('Looked up: the miller'), findsOneWidget);
  });

  testWidgets('a name not read yet says so, and earlier lookups reopen', (
    tester,
  ) async {
    final api = await openBook(
      tester,
      seed: (api) => api.glossaryByBook[millId] = [
        GlossaryEntry(
          id: 'gl-old',
          bookId: millId,
          term: 'Mara',
          contentMarkdown: '**Mara** carries the letter.',
          maxCharOffset: 300,
          mentionCount: 4,
          createdAt: now,
        ),
      ],
    );
    api.glossaryError = (
      409,
      'not_mentioned',
      '“father” doesn’t come up before your bookmark.',
    );

    await tester.tap(find.byKey(const Key('glossary_card')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('glossary_term')), 'father');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(
      find.text('“father” doesn’t come up before your bookmark.'),
      findsOneWidget,
    );

    // An earlier lookup shows without asking again.
    await tester.tap(find.byKey(const Key('glossary_earlier_Mara')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('glossary_entry')), findsOneWidget);
    expect(find.textContaining('carries the letter'), findsOneWidget);
    expect(api.glossaryRequests, hasLength(1));
  });

  testWidgets('without a bookmark the card says to save one first', (
    tester,
  ) async {
    await openBook(tester, book: mill(bookmarked: false));
    expect(
      find.text(
        'Save a bookmark, then look up names and ideas without spoilers.',
      ),
      findsOneWidget,
    );
  });

  test('only short selections are offered as terms', () {
    expect(isGlossaryTerm('  Mara  '), isTrue);
    expect(isGlossaryTerm('   '), isFalse);
    expect(isGlossaryTerm('x' * 81), isFalse);
  });
}
