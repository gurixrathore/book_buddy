import 'package:book_buddy_app/app/app.dart';
import 'package:book_buddy_app/core/api_client.dart';
import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'support/fake_api_client.dart';

/// Milestone 6 widget tests: AI settings and spoiler-safe summary tabs.
void main() {
  final now = DateTime.utc(2026, 12, 10);
  const millId = '66666666-6666-4666-8666-666666666666';

  Book mill({bool linked = true, bool bookmarked = true}) => Book(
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
    currentBookmark: bookmarked
        ? Bookmark(
            id: 'bm-2',
            userId: UserAccount.localOwnerId,
            bookId: millId,
            pageNumber: 50,
            isCurrent: true,
            createdAt: now,
            updatedAt: now,
          )
        : null,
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

  testWidgets('Reading Hub → Summaries → "So far" recap renders as sections', (
    tester,
  ) async {
    final api = await pumpApp(tester, location: '/books/$millId');

    expect(find.textContaining('never past page 50'), findsOneWidget);
    await tester.tap(find.byKey(const Key('summaries_card')));
    await tester.pumpAndSettle();
    expect(
      find.text('Spoiler-safe: only uses text up to your bookmark on page 50.'),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const Key('tab_up_to_bookmark')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('generate_up_to_bookmark')));
    await tester.pumpAndSettle();

    expect(api.summaryRequests.single.scope, SummaryScope.upToBookmark);
    expect(api.summaryRequests.single.refresh, isFalse);
    final text = find.byKey(const Key('summary_text_up_to_bookmark'));
    expect(text, findsOneWidget);
    expect(
      find.descendant(of: text, matching: find.text('Story so far')),
      findsOneWidget,
    );
    expect(find.textContaining('through Chapter 2. The Ledger'), findsOneWidget);

    await tester.tap(find.byKey(const Key('regenerate_up_to_bookmark')));
    await tester.pumpAndSettle();
    expect(api.summaryRequests.last.refresh, isTrue);
    expect(find.textContaining('version 2'), findsOneWidget);

    // Back on the Reading Hub the card lists only what's ready.
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('Ready for page 50: so far.'), findsOneWidget);
  });

  testWidgets('A summary from an earlier bookmark is flagged and can update', (
    tester,
  ) async {
    final api = await pumpApp(
      tester,
      location: '/books/$millId/summaries',
      seed: (api) => api.summariesByBook[millId] = [
        Summary(
          id: 'old',
          userId: UserAccount.localOwnerId,
          bookId: millId,
          scope: SummaryScope.currentChapter,
          chapterTitle: 'Chapter 1. The Letter',
          contentMarkdown: 'Mara carries a **letter** to the mill.',
          createdAt: now,
          isStale: true,
        ),
      ],
    );

    expect(
      find.byKey(const Key('stale_banner_current_chapter')),
      findsOneWidget,
    );
    expect(find.textContaining('Chapter 1. The Letter'), findsOneWidget);
    await tester.tap(find.byKey(const Key('update_current_chapter')));
    await tester.pumpAndSettle();
    expect(api.summaryRequests.single.scope, SummaryScope.currentChapter);
    expect(find.byKey(const Key('stale_banner_current_chapter')), findsNothing);
    expect(find.textContaining('still burning'), findsOneWidget);
  });

  testWidgets('Missing API key points the reader to AI settings', (
    tester,
  ) async {
    final api = await pumpApp(
      tester,
      location: '/books/$millId/summaries',
      seed: (api) => api.summaryErrors[SummaryScope.currentChapter] = (
        412,
        'ai_invalidKey',
        'No Gemini API key yet. Add one in Settings → AI.',
      ),
    );
    await tester.tap(find.byKey(const Key('generate_current_chapter')));
    await tester.pumpAndSettle();
    expect(
      find.text('No Gemini API key yet. Add one in Settings → AI.'),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const Key('summary_error_action')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('ai_key_field')), findsOneWidget);
    expect(api.summaryRequests, hasLength(1));
  });

  testWidgets('No previous session shows the reason without a retry button', (
    tester,
  ) async {
    await pumpApp(
      tester,
      location: '/books/$millId/summaries?tab=last-session',
      seed: (api) => api.summaryErrors[SummaryScope.sessionDelta] = (
        409,
        'no_previous_session',
        'Save at least two bookmarks, moving forward, to get a last-session recap.',
      ),
    );
    await tester.tap(find.byKey(const Key('generate_session_delta')));
    await tester.pumpAndSettle();
    expect(find.textContaining('Save at least two bookmarks'), findsOneWidget);
    expect(find.byKey(const Key('summary_error_action')), findsNothing);
  });

  testWidgets('Settings: save a key, pick a model, test, and remove the key', (
    tester,
  ) async {
    final api = await pumpApp(tester, location: '/settings');
    expect(find.byKey(const Key('ai_key_missing')), findsOneWidget);
    // Nothing to test until a key exists.
    final testButton = find.byKey(const Key('test_ai_connection'));
    await tester.ensureVisible(testButton);
    expect(tester.widget<OutlinedButton>(testButton).onPressed, isNull);

    await tester.enterText(
      find.byKey(const Key('ai_key_field')),
      'AIzaMyKey-x9Qa',
    );
    await tester.tap(find.byKey(const Key('save_ai_key')));
    await tester.pumpAndSettle();
    expect(api.aiSettingsUpdates.single.apiKey, 'AIzaMyKey-x9Qa');
    expect(find.text('Your Gemini key is saved (…x9Qa)'), findsOneWidget);
    // The field is cleared so the key isn't left on screen.
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('ai_key_field')))
          .controller!
          .text,
      isEmpty,
    );

    await tester.tap(find.byKey(const Key('ai_model_dropdown')));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('Gemini 3.1 Pro (preview)').last);
    await tester.pumpAndSettle();
    expect(api.aiSettingsUpdates.last.preferredModel, 'gemini-3.1-pro-preview');

    await tester.ensureVisible(testButton);
    await tester.tap(testButton);
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Connected to gemini-3.7-flash (0.4 s)'),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const Key('remove_ai_key')));
    await tester.pumpAndSettle();
    expect(api.aiSettingsUpdates.last.clearApiKey, isTrue);
    expect(find.byKey(const Key('ai_key_missing')), findsOneWidget);
  });

  testWidgets('Summaries card asks for a virtual copy when none is linked', (
    tester,
  ) async {
    await pumpApp(
      tester,
      book: mill(linked: false),
      location: '/books/$millId',
    );
    expect(
      find.text('Link a virtual copy to get spoiler-safe AI summaries.'),
      findsOneWidget,
    );
  });
}
