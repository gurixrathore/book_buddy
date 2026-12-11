import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../features/notebook/notebook_screen.dart';
import '../features/summaries/summaries_screen.dart';
import '../features/trivia/trivia_screen.dart';
import '../features/virtual_copy/chapter_reader_screen.dart';
import '../features/virtual_copy/original_book_screen.dart';
import '../features/virtual_copy/virtual_copy_screen.dart';

/// The page for a book location below `/books/:bookId/` (virtual copy,
/// summaries, quiz, notebook, a chapter), or null for anything else.
/// Shared by the app router and the book panel on the home screen.
Widget? bookPageFor(Uri uri) {
  final s = uri.pathSegments;
  if (s.length < 3 || s[0] != 'books') return null;
  final bookId = s[1];
  final q = uri.queryParameters;
  return switch (s[2]) {
    'virtual-copy' when s.length == 3 => VirtualCopyScreen(bookId: bookId),
    'summaries' when s.length == 3 => SummariesScreen(
      bookId: bookId,
      initialTab: switch (q['tab']) {
        'so-far' => 1,
        'last-session' => 2,
        _ => 0,
      },
    ),
    'trivia' when s.length == 3 => TriviaScreen(
      bookId: bookId,
      mode: q['mode'] == 'cool-down'
          ? TriviaMode.preShelf
          : TriviaMode.preResume,
    ),
    'notebook' when s.length == 3 => NotebookScreen(bookId: bookId),
    'original' when s.length == 3 => OriginalBookScreen(
      bookId: bookId,
      initialPdfPage: int.tryParse(q['page'] ?? ''),
      initialCharOffset: int.tryParse(q['at'] ?? ''),
    ),
    'chapters' when s.length == 4 => ChapterReaderScreen(
      bookId: bookId,
      chapterIndex: int.tryParse(s[3]) ?? 0,
      initialCharOffset: int.tryParse(q['at'] ?? ''),
    ),
    _ => null,
  };
}

/// Whether [location] is a reader, of chapters or of the original pages
/// (the shelf hides for them).
bool isChapterLocation(String? location) =>
    location != null &&
    RegExp(r'^/books/[^/]+/(chapters/|original)').hasMatch(location);

/// Marks the book panel on the home screen, so that book pages open inside
/// it instead of covering the whole window.
class BookPaneScope extends InheritedWidget {
  const BookPaneScope({super.key, required this.bookId, required super.child});

  final String bookId;

  static BookPaneScope? maybeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<BookPaneScope>();

  @override
  bool updateShouldNotify(BookPaneScope oldWidget) =>
      oldWidget.bookId != bookId;
}

MaterialPageRoute<T>? _paneRoute<T>(BuildContext context, String location) {
  final scope = BookPaneScope.maybeOf(context);
  if (scope == null) return null;
  final uri = Uri.parse(location);
  final segments = uri.pathSegments;
  // Pages of another book open as their own page.
  if (segments.length < 2 || segments[1] != scope.bookId) return null;
  final page = bookPageFor(uri);
  if (page == null) return null;
  return MaterialPageRoute<T>(
    settings: RouteSettings(name: location),
    builder: (_) => page,
  );
}

/// Opens a book page: inside the book panel when there is one, otherwise
/// as a full page through the app router.
Future<T?> openBookPage<T extends Object?>(
  BuildContext context,
  String location,
) {
  final route = _paneRoute<T>(context, location);
  if (route != null) return Navigator.of(context).push(route);
  return context.push<T>(location);
}

/// Replaces the current book page (e.g. moving to the next chapter).
void replaceBookPage(BuildContext context, String location) {
  final route = _paneRoute<Object?>(context, location);
  if (route != null) {
    Navigator.of(context).pushReplacement(route);
  } else {
    context.pushReplacement(location);
  }
}
