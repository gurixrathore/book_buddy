import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../features/book_discovery/add_book_screen.dart';
import '../features/bookshelf/bookshelf_screen.dart';
import '../features/notebook/annotation_search_screen.dart';
import '../features/notebook/notebook_screen.dart';
import '../features/reading_hub/reading_hub_screen.dart';
import '../features/settings/settings_screen.dart';
import '../features/summaries/summaries_screen.dart';
import '../features/trivia/trivia_screen.dart';
import '../features/virtual_copy/chapter_reader_screen.dart';
import '../features/virtual_copy/virtual_copy_screen.dart';

final appRouterProvider = Provider<GoRouter>((ref) {
  return GoRouter(
    initialLocation: '/',
    routes: [
      GoRoute(
        path: '/',
        builder: (context, state) => const BookshelfScreen(),
      ),
      GoRoute(
        path: '/add-book',
        builder: (context, state) {
          final tabParam = state.uri.queryParameters['tab'];
          final initialTab = switch (tabParam) {
            'scan' => 1,
            'manual' => 2,
            _ => 0,
          };
          return AddBookScreen(initialTab: initialTab);
        },
      ),
      GoRoute(
        path: '/books/:bookId',
        builder: (context, state) {
          final bookId = state.pathParameters['bookId']!;
          return ReadingHubScreen(bookId: bookId);
        },
        routes: [
          GoRoute(
            path: 'virtual-copy',
            builder: (context, state) => VirtualCopyScreen(
              bookId: state.pathParameters['bookId']!,
            ),
          ),
          GoRoute(
            path: 'summaries',
            builder: (context, state) => SummariesScreen(
              bookId: state.pathParameters['bookId']!,
              initialTab: switch (state.uri.queryParameters['tab']) {
                'so-far' => 1,
                'last-session' => 2,
                _ => 0,
              },
            ),
          ),
          GoRoute(
            path: 'trivia',
            builder: (context, state) => TriviaScreen(
              bookId: state.pathParameters['bookId']!,
              mode: state.uri.queryParameters['mode'] == 'cool-down'
                  ? TriviaMode.preShelf
                  : TriviaMode.preResume,
            ),
          ),
          GoRoute(
            path: 'notebook',
            builder: (context, state) => NotebookScreen(
              bookId: state.pathParameters['bookId']!,
            ),
          ),
          GoRoute(
            path: 'chapters/:chapterIndex',
            builder: (context, state) => ChapterReaderScreen(
              bookId: state.pathParameters['bookId']!,
              chapterIndex:
                  int.tryParse(state.pathParameters['chapterIndex']!) ?? 0,
            ),
          ),
        ],
      ),
      GoRoute(
        path: '/search-notes',
        builder: (context, state) => const AnnotationSearchScreen(),
      ),
      GoRoute(
        path: '/settings',
        builder: (context, state) => const SettingsScreen(),
      ),
    ],
  );
});
