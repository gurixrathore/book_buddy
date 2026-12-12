// Pieces shared by the original pages of PDFs and EPUBs.

import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api_client.dart';

/// The last downloaded book file, so moving between the chapter text and
/// the original pages doesn't download it again.
({String key, Uint8List bytes})? _lastFile;

/// Identifies one upload of a book file.
String bookFileKey(VirtualCopy copy) =>
    '${copy.id}@${copy.updatedAt.toIso8601String()}';

/// The book's file, from the last download if it was this one.
Future<Uint8List> downloadBookFile(
  WidgetRef ref,
  String bookId,
  VirtualCopy copy, {
  void Function(double progress)? onProgress,
}) async {
  final key = bookFileKey(copy);
  final cached = _lastFile;
  if (cached != null && cached.key == key) return cached.bytes;
  final bytes = await ref
      .read(apiClientProvider)
      .downloadVirtualCopyFile(
        bookId,
        onProgress: (got, total) {
          if (total > 0) onProgress?.call(got / total);
        },
      );
  _lastFile = (key: key, bytes: bytes);
  return bytes;
}

/// The file downloaded for [copy] already, if it was.
Uint8List? cachedBookFile(VirtualCopy copy) {
  final cached = _lastFile;
  return cached != null && cached.key == bookFileKey(copy)
      ? cached.bytes
      : null;
}

/// Asks before showing pages past the bookmark.
Future<bool> confirmReadAhead(BuildContext context) async =>
    await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Show pages past your bookmark?'),
        content: const Text(
          'These are pages you haven’t reached yet and may include spoilers.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Stay spoiler-safe'),
          ),
          FilledButton(
            key: const Key('confirm_original_read_ahead'),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Show them'),
          ),
        ],
      ),
    ) ==
    true;

/// Moves the book's bookmark to the page on screen: book page
/// [pageNumber], ending at [charOffset] in the virtual copy's text when
/// known. The book stays in reading. True when saved.
Future<bool> saveReaderBookmark(
  BuildContext context,
  WidgetRef ref, {
  required String bookId,
  required int pageNumber,
  int? charOffset,
}) async {
  final messenger = ScaffoldMessenger.of(context);
  try {
    await ref
        .read(apiClientProvider)
        .saveBookmark(
          bookId,
          CreateBookmarkRequest(
            pageNumber: pageNumber,
            charOffset: charOffset,
            shelve: false,
          ),
        );
  } catch (e) {
    messenger.showSnackBar(
      SnackBar(
        content: Text('Couldn’t save the bookmark: ${describeApiError(e)}'),
      ),
    );
    return false;
  }
  ref.invalidate(bookDetailProvider(bookId));
  ref.invalidate(bookmarkHistoryProvider(bookId));
  ref.invalidate(summariesProvider(bookId));
  ref.invalidate(bookshelfListProvider);
  ref.invalidate(virtualCopyProvider(bookId));
  ref.invalidate(chapterSliceProvider);
  messenger.showSnackBar(
    SnackBar(content: Text('Bookmarked page $pageNumber')),
  );
  return true;
}

/// Asks, on leaving a page past the bookmark, whether to move the bookmark
/// there: true to move it, false to leave it, null (dismissed) to stay on
/// the page.
Future<bool?> askToMoveBookmark(BuildContext context, int pageNumber) =>
    showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Move your bookmark to page $pageNumber?'),
        content: const Text(
          'You’re past your bookmark. Moving it keeps summaries, quizzes and '
          'these pages spoiler-safe up to here.',
        ),
        actions: [
          TextButton(
            key: const Key('keep_bookmark'),
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Keep it where it is'),
          ),
          FilledButton(
            key: const Key('move_bookmark'),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Move bookmark'),
          ),
        ],
      ),
    );

/// The app bar button that bookmarks the page on screen. Filled while the
/// bookmark is on this page.
class BookmarkPageButton extends StatelessWidget {
  const BookmarkPageButton({
    super.key,
    required this.isBookmarked,
    required this.onPressed,
  });

  final bool isBookmarked;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => IconButton(
    key: const Key('bookmark_page'),
    tooltip: isBookmarked ? 'Bookmarked here' : 'Bookmark this page',
    icon: Icon(
      isBookmarked ? Icons.bookmark_rounded : Icons.bookmark_add_outlined,
    ),
    onPressed: onPressed,
  );
}

/// Covers a page past the bookmark.
class LockedPage extends StatelessWidget {
  const LockedPage({super.key});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // Near the top, so it shows while the page's start is on screen.
    return ColoredBox(
      color: scheme.surfaceContainerLow,
      child: Align(
        alignment: const Alignment(0, -0.7),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.lock_outline_rounded, color: scheme.outline),
              const SizedBox(height: 8),
              Text(
                'Past your bookmark',
                textAlign: TextAlign.center,
                style: TextStyle(color: scheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The download's progress bar.
class BookDownloadProgress extends StatelessWidget {
  const BookDownloadProgress({super.key, this.progress});

  final double? progress;

  @override
  Widget build(BuildContext context) => Center(
    child: SizedBox(
      width: 240,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          LinearProgressIndicator(value: progress),
          const SizedBox(height: 12),
          const Text('Downloading the book…'),
        ],
      ),
    ),
  );
}

class CenteredMessage extends StatelessWidget {
  const CenteredMessage(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Text(text, textAlign: TextAlign.center),
    ),
  );
}
