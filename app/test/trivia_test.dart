import 'package:book_buddy_app/app/app.dart';
import 'package:book_buddy_app/core/api_client.dart';
import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'support/fake_api_client.dart';

/// Milestone 7 widget tests: retention quizzes.
void main() {
  final now = DateTime.utc(2026, 12, 10);
  const millId = '77777777-7777-4777-8777-777777777777';

  Book mill({bool linked = true}) => Book(
    id: millId,
    userId: UserAccount.localOwnerId,
    title: 'The Valley Mill',
    authors: const ['Mara Hart'],
    totalPages: 120,
    medium: BookMedium.physical,
    status: ReadingStatus.reading,
    createdAt: now,
    updatedAt: now,
    hasVirtualCopy: linked,
    currentBookmark: Bookmark(
      id: 'bm-1',
      userId: UserAccount.localOwnerId,
      bookId: millId,
      pageNumber: 30,
      isCurrent: true,
      createdAt: now,
      updatedAt: now,
    ),
  );

  UserAiSettings withKey() => UserAiSettings(
    userId: UserAccount.localOwnerId,
    preferredProvider: 'gemini',
    preferredModel: AiModels.defaultGeminiModel,
    hasByokKey: true,
    hasServerFallbackKey: false,
    updatedAt: now,
  );

  Future<FakeBookBuddyApiClient> pumpApp(
    WidgetTester tester, {
    Book? book,
    String? location,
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
    if (location != null) {
      GoRouter.of(tester.element(find.byType(Scaffold).first)).push(location);
      await tester.pumpAndSettle();
    }
    return api;
  }

  testWidgets('Warm-up: answer each question, see feedback, then the score', (
    tester,
  ) async {
    final api = await pumpApp(tester, location: '/books/$millId');
    expect(
      find.textContaining('before picking up from page 30'),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const Key('start_warm_up')));
    await tester.pumpAndSettle();
    expect(api.triviaRequests.single.mode, TriviaMode.preResume);
    expect(find.text('Warm-up quiz'), findsOneWidget);
    expect(find.text('1 / 3'), findsOneWidget);
    expect(find.byKey(const Key('trivia_feedback')), findsNothing);

    // Q1: right (answer is option 1).
    await tester.tap(find.byKey(const Key('trivia_option_1')));
    await tester.pumpAndSettle();
    expect(find.text('Right!'), findsOneWidget);
    expect(find.text('Because the text says so (0).'), findsOneWidget);
    // Answered options can't be changed.
    await tester.tap(find.byKey(const Key('trivia_option_0')));
    await tester.pumpAndSettle();
    expect(find.text('Right!'), findsOneWidget);
    await tester.tap(find.byKey(const Key('trivia_next')));
    await tester.pumpAndSettle();

    // Q2: wrong (answer is option 2).
    expect(find.text('2 / 3'), findsOneWidget);
    await tester.tap(find.byKey(const Key('trivia_option_0')));
    await tester.pumpAndSettle();
    expect(find.text('Not quite.'), findsOneWidget);
    expect(find.byIcon(Icons.check_circle_rounded), findsOneWidget);
    expect(find.byIcon(Icons.cancel_rounded), findsOneWidget);
    await tester.tap(find.byKey(const Key('trivia_next')));
    await tester.pumpAndSettle();

    // Q3: right, then the score.
    await tester.tap(find.byKey(const Key('trivia_option_0')));
    await tester.pumpAndSettle();
    expect(find.text('See score'), findsOneWidget);
    await tester.tap(find.byKey(const Key('trivia_next')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('trivia_score_text')), findsOneWidget);
    expect(find.text('2/3'), findsOneWidget);
    expect(find.text('To revisit'), findsOneWidget);
    expect(find.textContaining('Answer: Option C1'), findsOneWidget);

    // Back on the hub, the score shows in the card.
    await tester.tap(find.byKey(const Key('trivia_done')));
    await tester.pumpAndSettle();
    expect(find.text('Recent: 2/3'), findsOneWidget);
  });

  testWidgets('Shelving after reading on offers a cool-down quiz', (
    tester,
  ) async {
    final api = await pumpApp(
      tester,
      location: '/books/$millId',
      seed: (api) => api.aiSettings = withKey(),
    );
    await tester.tap(find.text('Bookmark and Shelve').last);
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('bookmark_page_input')), '70');
    await tester.tap(find.byKey(const Key('save_bookmark_submit')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('cool_down_offer')), findsOneWidget);
    expect(find.textContaining('pages 30–70'), findsOneWidget);
    await tester.tap(find.byKey(const Key('cool_down_start')));
    await tester.pumpAndSettle();
    expect(api.triviaRequests.single.mode, TriviaMode.preShelf);
    expect(find.text('Cool-down quiz'), findsOneWidget);
    expect(find.byKey(const Key('trivia_question')), findsOneWidget);
  });

  testWidgets('No cool-down offer without an AI key', (tester) async {
    final api = await pumpApp(tester, location: '/books/$millId');
    await tester.tap(find.text('Bookmark and Shelve').last);
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('bookmark_page_input')), '70');
    await tester.tap(find.byKey(const Key('save_bookmark_submit')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('cool_down_offer')), findsNothing);
    expect(find.textContaining('Bookmarked Page 70'), findsOneWidget);
    expect(api.triviaRequests, isEmpty);
  });

  testWidgets('Skipping the cool-down is one tap', (tester) async {
    final api = await pumpApp(
      tester,
      location: '/books/$millId',
      seed: (api) => api.aiSettings = withKey(),
    );
    await tester.tap(find.text('Bookmark and Shelve').last);
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('bookmark_page_input')), '70');
    await tester.tap(find.byKey(const Key('save_bookmark_submit')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('cool_down_skip')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('cool_down_offer')), findsNothing);
    expect(find.textContaining('Bookmarked Page 70'), findsOneWidget);
    expect(api.triviaRequests, isEmpty);
  });

  testWidgets('Quiz errors explain the problem and point to the fix', (
    tester,
  ) async {
    final api = await pumpApp(
      tester,
      location: '/books/$millId/trivia?mode=cool-down',
      seed: (api) => api.triviaError = (
        412,
        'ai_invalidKey',
        'No Gemini API key yet. Add one in Settings → AI.',
      ),
    );
    expect(
      find.text('No Gemini API key yet. Add one in Settings → AI.'),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const Key('trivia_error_action')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('ai_key_field')), findsOneWidget);
    expect(api.triviaRequests, hasLength(1));
  });

  testWidgets('"Nothing new" needs no retry button', (tester) async {
    await pumpApp(
      tester,
      location: '/books/$millId/trivia?mode=cool-down',
      seed: (api) => api.triviaError = (
        409,
        'no_new_reading',
        'Your bookmark hasn’t moved forward since last time.',
      ),
    );
    expect(find.byKey(const Key('trivia_error')), findsOneWidget);
    expect(find.byKey(const Key('trivia_error_action')), findsNothing);
  });

  testWidgets('Quiz card asks for a virtual copy when none is linked', (
    tester,
  ) async {
    await pumpApp(
      tester,
      book: mill(linked: false),
      location: '/books/$millId',
    );
    expect(
      find.text('Link a virtual copy to quiz yourself on what you’ve read.'),
      findsOneWidget,
    );
    expect(find.byKey(const Key('start_warm_up')), findsNothing);
  });
}
