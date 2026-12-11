import 'package:book_buddy_app/app/app.dart';
import 'package:book_buddy_app/core/api_client.dart';
import 'package:book_buddy_app/features/bookshelf/widgets/idea_search_results.dart';
import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_api_client.dart';

final _now = DateTime.utc(2026, 12, 1);

Book _book(String id, String title, String description) => Book(
  id: id,
  userId: UserAccount.localOwnerId,
  title: title,
  authors: const ['A. Writer'],
  description: description,
  medium: BookMedium.ebook,
  status: ReadingStatus.reading,
  createdAt: _now,
  updatedAt: _now,
);

final _cities = _book(
  '11111111-1111-4111-8111-111111111111',
  'Systems of the Street',
  'How feedback loops shape traffic in growing cities.',
);
final _garden = _book(
  '22222222-2222-4222-8222-222222222222',
  'Garden Notes',
  'Planting roses and pruning hedges.',
);

Future<FakeBookBuddyApiClient> _pumpShelf(
  WidgetTester tester, {
  FakeBookBuddyApiClient? api,
}) async {
  tester.view.physicalSize = const Size(900, 1000);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final fake = api ?? FakeBookBuddyApiClient([_cities, _garden]);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(fake)],
      child: const BookBuddyApp(),
    ),
  );
  await tester.pumpAndSettle();
  return fake;
}

Future<void> _searchIdea(WidgetTester tester, String idea) async {
  await tester.enterText(find.byKey(const Key('shelf_search_field')), idea);
  await tester.testTextInput.receiveAction(TextInputAction.search);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('the search field switches to searching by idea', (tester) async {
    final api = await _pumpShelf(tester);
    expect(find.text('Reading'), findsOneWidget);

    await tester.tap(find.byKey(const Key('idea_mode_toggle')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('idea_search_intro')), findsOneWidget);
    // Status filters belong to the title/author filter only.
    expect(find.text('Reading'), findsNothing);

    // Typing alone doesn't search: each search asks the AI.
    await tester.enterText(
      find.byKey(const Key('shelf_search_field')),
      'urban feedback loops',
    );
    await tester.pumpAndSettle();
    expect(api.ideaSearches, isEmpty);

    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(api.ideaSearches.single.query, 'urban feedback loops');
    expect(api.ideaSearches.single.includeUnread, isFalse);
    expect(find.byKey(Key('idea_result_${_cities.id}')), findsOneWidget);
    expect(find.byKey(Key('idea_result_${_garden.id}')), findsNothing);
    expect(find.text('About this book'), findsOneWidget);

    // Back to filtering: the grid and filters return.
    await tester.tap(find.byKey(const Key('idea_mode_toggle')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('idea_results')), findsNothing);
    expect(find.text('Reading'), findsOneWidget);
    expect(find.byKey(Key('book_card_${_garden.id}')), findsOneWidget);
  });

  testWidgets('an example idea searches straight away', (tester) async {
    final api = await _pumpShelf(tester);
    await tester.tap(find.byKey(const Key('idea_mode_toggle')));
    await tester.pumpAndSettle();
    await tester.tap(find.text(ideaSearchExamples[1]));
    await tester.pumpAndSettle();
    expect(api.ideaSearches.single.query, ideaSearchExamples[1]);
    expect(find.byKey(Key('idea_result_${_cities.id}')), findsOneWidget);
  });

  testWidgets('unread matches stay hidden until the reader confirms', (
    tester,
  ) async {
    final api = FakeBookBuddyApiClient([_cities]);
    api.ideaSearch = (query, includeUnread) => IdeaSearchResponse(
      query: query,
      semantic: true,
      includeUnread: includeUnread,
      hiddenUnreadCount: includeUnread ? 0 : 2,
      indexStatus: const IdeaIndexStatus(totalPieces: 4, embeddedPieces: 4),
      results: [
        IdeaBookResult(
          book: _cities,
          relevance: 1,
          hiddenUnreadCount: includeUnread ? 0 : 2,
          matches: [
            IdeaMatch(
              sourceType: includeUnread
                  ? IdeaSourceType.passage
                  : IdeaSourceType.annotation,
              snippet: includeUnread
                  ? 'The ending: the loop was the city all along.'
                  : 'My note on traffic loops.',
              relevance: 1,
              matchedBy: IdeaMatchKind.meaning,
              chapterIndex: 4,
              chapterTitle: 'Chapter Five',
              pageNumber: includeUnread ? null : 12,
            ),
          ],
        ),
      ],
    );
    await _pumpShelf(tester, api: api);
    await tester.tap(find.byKey(const Key('idea_mode_toggle')));
    await tester.pumpAndSettle();
    await _searchIdea(tester, 'loops');

    expect(find.text('Your highlight or note · p. 12'), findsOneWidget);
    expect(find.textContaining('2 strong matches'), findsOneWidget);
    expect(find.textContaining('the loop was the city'), findsNothing);

    // Cancelling keeps them hidden.
    await tester.tap(find.byKey(const Key('idea_show_unread')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(api.ideaSearches.last.includeUnread, isFalse);

    await tester.tap(find.byKey(const Key('idea_show_unread')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('confirm_idea_include_unread')));
    await tester.pumpAndSettle();
    expect(api.ideaSearches.last.includeUnread, isTrue);
    expect(find.text('Chapter Five'), findsOneWidget);
    expect(find.byKey(const Key('idea_including_unread')), findsOneWidget);

    // A new search starts spoiler-safe again.
    await _searchIdea(tester, 'traffic');
    expect(api.ideaSearches.last.includeUnread, isFalse);
  });

  testWidgets('shows indexing progress and why meaning search is off', (
    tester,
  ) async {
    final api = FakeBookBuddyApiClient([_cities]);
    api.ideaSearch = (query, includeUnread) => IdeaSearchResponse(
      query: query,
      semantic: false,
      includeUnread: false,
      indexStatus: const IdeaIndexStatus(
        totalPieces: 10,
        embeddedPieces: 0,
        lastError: 'No Gemini API key yet.',
      ),
      notice: 'No Gemini API key yet. These results match your words only.',
      results: const [],
    );
    await _pumpShelf(tester, api: api);
    await tester.tap(find.byKey(const Key('idea_mode_toggle')));
    await tester.pumpAndSettle();
    await _searchIdea(tester, 'survivorship bias');
    expect(find.byKey(const Key('idea_search_notice')), findsOneWidget);
    expect(find.byKey(const Key('idea_no_matches')), findsOneWidget);
    // Stopped on an error: no progress bar promising more.
    expect(find.byKey(const Key('idea_index_progress')), findsNothing);
  });

  testWidgets('polls while the shelf is indexed, then searches again', (
    tester,
  ) async {
    final api = FakeBookBuddyApiClient([_cities]);
    api.ideaIndexStatus = const IdeaIndexStatus(
      totalPieces: 10,
      embeddedPieces: 4,
      indexing: true,
    );
    await _pumpShelf(tester, api: api);
    await tester.tap(find.byKey(const Key('idea_mode_toggle')));
    await tester.pumpAndSettle();
    await _searchIdea(tester, 'feedback');
    expect(find.byKey(const Key('idea_index_progress')), findsOneWidget);
    expect(find.textContaining('40%'), findsOneWidget);

    api.ideaIndexStatus = const IdeaIndexStatus(
      totalPieces: 10,
      embeddedPieces: 10,
    );
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(api.ideaSearches, hasLength(2));
    expect(find.byKey(const Key('idea_index_progress')), findsNothing);
  });

  test('highlightTerms bolds the query words and their forms', () {
    final span = highlightTerms(
      'Feedback loops reinforce themselves.',
      'loop reinforcing',
      const TextStyle(),
    );
    final bold = span.children!
        .cast<TextSpan>()
        .where((s) => s.style?.fontWeight == FontWeight.w700)
        .map((s) => s.text)
        .toList();
    expect(bold, ['loops', 'reinforce']);
  });
}
