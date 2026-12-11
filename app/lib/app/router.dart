import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'book_pages.dart';

import '../features/book_discovery/add_book_screen.dart';
import '../features/bookshelf/bookshelf_screen.dart';
import '../features/notebook/annotation_search_screen.dart';
import '../features/reading_hub/reading_hub_screen.dart';
import '../features/settings/settings_screen.dart';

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
          for (final path in const [
            'virtual-copy',
            'summaries',
            'trivia',
            'notebook',
            'chapters/:chapterIndex',
            'original',
          ])
            GoRoute(
              path: path,
              builder: (context, state) => bookPageFor(state.uri)!,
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
