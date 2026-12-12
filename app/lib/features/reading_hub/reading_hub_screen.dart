import 'dart:math' as math;

import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/appearance.dart';
import '../../app/book_pages.dart';
import '../../core/api_client.dart';
import '../../core/keyboard_shortcuts.dart';
import '../../core/selected_book.dart';
import '../../core/widgets/error_state.dart';
import '../bookshelf/widgets/book_cover_artwork.dart';
import '../glossary/glossary_sheet.dart';
import '../virtual_copy/link_virtual_copy_sheet.dart';
import 'edit_book_sheet.dart';
import 'put_back_on_shelf_sheet.dart';

class ReadingHubScreen extends ConsumerStatefulWidget {
  const ReadingHubScreen({
    super.key,
    required this.bookId,
    this.inHomePane = false,
  });

  final String bookId;

  /// Shown in the book panel of the home screen (beside the shelf when the
  /// window is wide, in its place when narrow) rather than as its own page.
  final bool inHomePane;

  @override
  ConsumerState<ReadingHubScreen> createState() => _ReadingHubScreenState();
}

class _ReadingHubScreenState extends ConsumerState<ReadingHubScreen> {
  bool _synopsisExpanded = false;

  Future<void> _openPutBackOnShelf(Book book) async {
    final previousPage = book.currentBookmark?.pageNumber ?? 0;
    final saved = await PutBackOnShelfSheet.show(context, book: book);
    if (saved != null &&
        mounted &&
        book.hasVirtualCopy &&
        saved.pageNumber > previousPage &&
        await _aiReady()) {
      if (!mounted) return;
      final start = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          key: const Key('cool_down_offer'),
          icon: const Icon(Icons.psychology_alt_rounded),
          title: const Text('Quick cool-down quiz?'),
          content: Text(
            'A few questions on pages $previousPage–${saved.pageNumber} to '
            'help today’s reading stick. Takes about a minute.',
          ),
          actions: [
            TextButton(
              key: const Key('cool_down_skip'),
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('Skip'),
            ),
            FilledButton(
              key: const Key('cool_down_start'),
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('Start quiz'),
            ),
          ],
        ),
      );
      if (start == true && mounted) {
        openBookPage(context, '/books/${book.id}/trivia?mode=cool-down');
        return;
      }
    }
    if (saved != null && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Bookmarked Page ${saved.pageNumber} and shelved.'),
          action: book.hasVirtualCopy
              ? SnackBarAction(
                  label: 'Check position',
                  onPressed: () =>
                      openBookPage(context, '/books/${book.id}/virtual-copy'),
                )
              : null,
        ),
      );
    }
  }

  /// Whether a Gemini key is set, so a quiz can actually be generated.
  Future<bool> _aiReady() async {
    try {
      return (await ref.read(aiSettingsProvider.future)).isConfigured;
    } catch (_) {
      return false;
    }
  }

  Future<void> _pickUpToRead(Book book) async {
    try {
      await ref
          .read(apiClientProvider)
          .updateBook(book.id, const UpdateBookRequest(status: ReadingStatus.reading));
      ref.invalidate(bookDetailProvider(book.id));
      ref.invalidate(bookshelfListProvider);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            book.currentBookmark != null
                ? 'Picked up "${book.title}" — resume from Page ${book.currentBookmark!.pageNumber}.'
                : 'Started reading "${book.title}".',
          ),
          action: book.hasVirtualCopy && book.currentBookmark != null
              ? SnackBarAction(
                  label: 'Warm-up quiz',
                  onPressed: () => openBookPage(
                    context,
                    '/books/${book.id}/trivia?mode=warm-up',
                  ),
                )
              : null,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Could not update reading state: ${describeApiError(e)}',
          ),
        ),
      );
    }
  }

  Future<void> _openVirtualCopy(Book book) async {
    if (book.hasVirtualCopy) {
      await openBookPage(context, '/books/${book.id}/virtual-copy');
      return;
    }
    final linked = await LinkVirtualCopySheet.show(context, book: book);
    if (linked == null || !mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          'Linked ${linked.virtualCopy.format.wireValue.toUpperCase()} with '
          '${linked.chapters.length} chapters.',
        ),
      ),
    );
    await openBookPage(context, '/books/${book.id}/virtual-copy');
  }

  Future<void> _openEditBook(Book book) async {
    final outcome = await EditBookSheet.show(context, book: book);
    if (!mounted) return;
    if (outcome == EditBookOutcome.deleted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Removed "${book.title}" from your bookshelf.')),
      );
      if (widget.inHomePane) {
        _close();
      } else if (context.canPop()) {
        context.pop();
      } else {
        context.go('/');
      }
    }
  }

  Future<void> _deleteBookmark(Book book, Bookmark bm) async {
    try {
      await ref.read(apiClientProvider).deleteBookmark(book.id, bm.id);
      ref.invalidate(bookDetailProvider(book.id));
      ref.invalidate(bookmarkHistoryProvider(book.id));
      ref.invalidate(summariesProvider(book.id));
      ref.invalidate(bookshelfListProvider);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Removed checkpoint at Page ${bm.pageNumber}.')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Could not delete bookmark: ${describeApiError(e)}'),
        ),
      );
    }
  }

  /// App bar for the loading and error views; keeps the Close button when
  /// shown beside the shelf.
  PreferredSizeWidget _plainAppBar() => AppBar(
    title: const Text('Reading Hub'),
    automaticallyImplyLeading: !widget.inHomePane,
    leading: _leading(),
    actions: [?_shelfToggle(), const SizedBox(width: 8)],
  );

  bool get _besideShelf =>
      widget.inHomePane &&
      MediaQuery.sizeOf(context).width >= splitPaneMinWidth;

  void _close() => closeSelectedBook(ref);

  /// Close (two-panel view) or Back to the shelf (one panel); null when
  /// this is its own page and the usual back button applies.
  Widget? _leading() {
    if (!widget.inHomePane) return null;
    return _besideShelf
        ? IconButton(
            key: const Key('close_split_book'),
            tooltip: withShortcut('Close', 'Esc', command: false),
            icon: const Icon(Icons.close_rounded),
            onPressed: _close,
          )
        : BackButton(key: const Key('back_to_shelf'), onPressed: _close);
  }

  Widget? _shelfToggle() {
    if (!_besideShelf) return null;
    final hidden = ref.watch(shelfHiddenProvider);
    return IconButton(
      key: const Key('toggle_shelf'),
      tooltip: withShortcut(hidden ? 'Show shelf' : 'Hide shelf', r'\'),
      icon: Icon(
        hidden ? Icons.view_sidebar_outlined : Icons.open_in_full_rounded,
      ),
      onPressed: () => ref.read(shelfHiddenProvider.notifier).set(!hidden),
    );
  }

  /// Appearance, unless the shelf beside this page already shows it.
  Widget? _appearanceButton() {
    if (_besideShelf && !ref.watch(shelfHiddenProvider)) return null;
    return IconButton(
      key: const Key('hub_appearance_button'),
      tooltip: 'Appearance',
      icon: const Icon(Icons.palette_outlined),
      onPressed: () => showAppearanceSheet(context),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bookAsync = ref.watch(bookDetailProvider(widget.bookId));
    final historyAsync = ref.watch(bookmarkHistoryProvider(widget.bookId));
    final apiClient = ref.watch(apiClientProvider);

    return bookAsync.when(
      loading: () => Scaffold(
        appBar: _plainAppBar(),
        body: const Center(child: CircularProgressIndicator()),
      ),
      error: (err, _) {
        if (widget.inHomePane && apiErrorStatus(err) == 404) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _close();
          });
        }
        return Scaffold(
          appBar: _plainAppBar(),
          body: ErrorState(
            title: 'Couldn’t load this book',
            error: err,
            onRetry: () {
              ref.invalidate(bookDetailProvider(widget.bookId));
              ref.invalidate(bookmarkHistoryProvider(widget.bookId));
              ref.invalidate(summariesProvider(widget.bookId));
            },
          ),
        );
      },
      data: (book) {
        final cachedCoverUrl = apiClient.resolveBookCoverUrl(book);
        return Scaffold(
          appBar: AppBar(
            automaticallyImplyLeading: !widget.inHomePane,
            leading: _leading(),
            title: Text(
              book.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            actions: [
              ?_shelfToggle(),
              ?_appearanceButton(),
              IconButton(
                tooltip: 'Edit Book Details',
                icon: const Icon(Icons.edit_outlined),
                onPressed: () => _openEditBook(book),
              ),
              const SizedBox(width: 8),
            ],
          ),
          floatingActionButton: FloatingActionButton.extended(
            heroTag: 'bookmark_and_shelve_fab',
            key: const Key('hub_shelve_fab'),
            onPressed: () => _openPutBackOnShelf(book),
            icon: const Icon(Icons.bookmark_add_rounded),
            label: const Text('Bookmark and Shelve'),
          ),
          body: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 860),
              child: RefreshIndicator(
                onRefresh: () async {
                  ref.invalidate(bookDetailProvider(widget.bookId));
                  ref.invalidate(bookmarkHistoryProvider(widget.bookId));
                  ref.invalidate(summariesProvider(widget.bookId));
                  await ref.read(bookDetailProvider(widget.bookId).future);
                },
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 96),
                  children: [
                    _ResumeHeroCard(
                      book: book,
                      onPickUpToRead: () => _pickUpToRead(book),
                      onPutBackOnShelf: () => _openPutBackOnShelf(book),
                      onSetTotalPages: () => _openEditBook(book),
                    ),
                    const SizedBox(height: 16),
                    _BookHeaderCard(
                      book: book,
                      cachedCoverUrl: cachedCoverUrl,
                      synopsisExpanded: _synopsisExpanded,
                      onToggleSynopsis: () => setState(
                        () => _synopsisExpanded = !_synopsisExpanded,
                      ),
                      onEdit: () => _openEditBook(book),
                    ),
                    const SizedBox(height: 16),
                    _VirtualCompanionStatusCard(
                      book: book,
                      onTap: () => _openVirtualCopy(book),
                    ),
                    const SizedBox(height: 8),
                    _NotebookCard(bookId: book.id),
                    const SizedBox(height: 8),
                    _SummariesCard(book: book),
                    const SizedBox(height: 8),
                    _GlossaryCard(book: book),
                    const SizedBox(height: 12),
                    _QuizCard(book: book),
                    const SizedBox(height: 20),
                    _BookmarkTimelineSection(
                      book: book,
                      historyAsync: historyAsync,
                      onDeleteBookmark: (bm) => _deleteBookmark(book, bm),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _ResumeHeroCard extends StatelessWidget {
  const _ResumeHeroCard({
    required this.book,
    required this.onPickUpToRead,
    required this.onPutBackOnShelf,
    required this.onSetTotalPages,
  });

  final Book book;
  final VoidCallback onPickUpToRead;
  final VoidCallback onPutBackOnShelf;
  final VoidCallback onSetTotalPages;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final bm = book.currentBookmark;
    final progress = book.progressFraction;
    final totalPages = book.totalPages;

    final String headline;
    if (bm == null) {
      headline = 'Ready to begin reading';
    } else if (book.status == ReadingStatus.finished) {
      headline = 'Finished on Page ${bm.pageNumber}';
    } else {
      headline = 'You last left off on Page ${bm.pageNumber}';
    }

    return Container(
      key: const Key('resume_hero_card'),
      decoration: BoxDecoration(
        // Warm peach deepening toward terracotta at the top left, easing
        // into soft gold at the bottom right, at a true 45°.
        gradient: LinearGradient(
          transform: const _DiagonalGradient(),
          stops: const [0, 0.45, 1],
          colors: [
            Color.lerp(scheme.primaryContainer, scheme.primary, 0.14)!,
            scheme.primaryContainer,
            Color.lerp(scheme.primaryContainer, scheme.tertiaryContainer, 0.7)!,
          ],
        ),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: scheme.primary.withValues(alpha: 0.2),
        ),
      ),
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                bm == null
                    ? Icons.play_circle_outline_rounded
                    : book.status == ReadingStatus.finished
                    ? Icons.emoji_events_rounded
                    : Icons.bookmark_rounded,
                color: scheme.primary,
              ),
              const SizedBox(width: 8),
              Text(
                _statusLabel(book.status),
                style: Theme.of(context).textTheme.labelLarge?.copyWith(
                  color: scheme.primary,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const Spacer(),
              if (bm != null)
                Text(
                  _relativeTime(bm.createdAt),
                  style: Theme.of(context).textTheme.labelMedium?.copyWith(
                    color: scheme.onPrimaryContainer.withValues(alpha: 0.75),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            headline,
            style: Theme.of(context).textTheme.headlineSmall?.copyWith(
              color: scheme.onPrimaryContainer,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 8),
          if (bm != null) ...[
            if (totalPages != null && totalPages > 0) ...[
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'Page ${bm.pageNumber} of $totalPages (${((progress ?? 0) * 100).round()}%)',
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: scheme.onPrimaryContainer,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (totalPages > bm.pageNumber)
                    Text(
                      '${totalPages - bm.pageNumber} pages left',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: scheme.onPrimaryContainer.withValues(alpha: 0.8),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: LinearProgressIndicator(
                  value: progress ?? 0,
                  minHeight: 8,
                ),
              ),
            ] else
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  style: TextButton.styleFrom(
                    padding: EdgeInsets.zero,
                    visualDensity: VisualDensity.compact,
                  ),
                  onPressed: onSetTotalPages,
                  icon: const Icon(Icons.add_rounded, size: 16),
                  label: const Text('Set edition page count to track % progress'),
                ),
              ),
            if (bm.note != null && bm.note!.trim().isNotEmpty) ...[
              const SizedBox(height: 12),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: scheme.surface.withValues(alpha: 0.72),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.sticky_note_2_outlined,
                      size: 18,
                      color: scheme.primary,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        bm.note!,
                        style: Theme.of(context).textTheme.bodyMedium,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ] else
            Text(
              'Pick up your copy and dive in. When you stop reading, save a bookmark before putting it back on the shelf.',
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: scheme.onPrimaryContainer.withValues(alpha: 0.85),
              ),
            ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              if (book.status == ReadingStatus.toRead ||
                  book.status == ReadingStatus.paused)
                FilledButton.icon(
                  key: const Key('resume_reading_button'),
                  onPressed: onPickUpToRead,
                  icon: const Icon(Icons.play_arrow_rounded),
                  label: Text(bm == null ? 'Start Reading' : 'Resume Reading'),
                ),
              if (book.status == ReadingStatus.reading)
                FilledButton.icon(
                  key: const Key('put_back_on_shelf_button'),
                  onPressed: onPutBackOnShelf,
                  icon: const Icon(Icons.bookmark_add_rounded),
                  label: const Text('Bookmark and Shelve'),
                )
              else
                OutlinedButton.icon(
                  key: const Key('put_back_on_shelf_button'),
                  onPressed: onPutBackOnShelf,
                  icon: const Icon(Icons.bookmark_add_rounded),
                  label: const Text('Bookmark and Shelve'),
                ),
            ],
          ),
        ],
      ),
    );
  }

  static String _statusLabel(ReadingStatus status) {
    return switch (status) {
      ReadingStatus.toRead => 'ON SHELF',
      ReadingStatus.reading => 'READING NOW',
      ReadingStatus.paused => 'ON SHELF',
      ReadingStatus.finished => 'FINISHED',
    };
  }
}

/// Turns a left-to-right gradient into a 45° one that still runs from the
/// top-left corner to the bottom-right corner. A plain topLeft→bottomRight
/// gradient on a wide card is nearly horizontal.
class _DiagonalGradient extends GradientTransform {
  const _DiagonalGradient();

  @override
  Matrix4 transform(Rect bounds, {TextDirection? textDirection}) {
    final c = bounds.center;
    // At 45° the corners are (width + height) / √2 apart along the gradient.
    final scale = (bounds.width + bounds.height) / (math.sqrt2 * bounds.width);
    return Matrix4.translationValues(c.dx, c.dy, 0)
      ..rotateZ(math.pi / 4)
      ..scaleByDouble(scale, scale, 1, 1)
      ..translateByDouble(-c.dx, -c.dy, 0, 1);
  }
}

class _BookHeaderCard extends StatelessWidget {
  const _BookHeaderCard({
    required this.book,
    required this.cachedCoverUrl,
    required this.synopsisExpanded,
    required this.onToggleSynopsis,
    required this.onEdit,
  });

  final Book book;
  final String? cachedCoverUrl;
  final bool synopsisExpanded;
  final VoidCallback onToggleSynopsis;
  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 90,
                  height: 136,
                  child: BookCoverArtwork(
                    title: book.title,
                    authors: book.authors,
                    primaryImageUrl: cachedCoverUrl,
                    fallbackImageUrl: book.coverUrl,
                    medium: book.medium,
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        book.title,
                        style: Theme.of(context).textTheme.titleMedium
                            ?.copyWith(fontWeight: FontWeight.w700),
                      ),
                      if (book.subtitle != null &&
                          book.subtitle!.trim().isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(
                          book.subtitle!,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                      if (book.authors.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        Text(
                          book.authors.join(', '),
                          style: Theme.of(context).textTheme.bodyMedium
                              ?.copyWith(fontWeight: FontWeight.w600),
                        ),
                      ],
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        children: [
                          Chip(
                            visualDensity: VisualDensity.compact,
                            avatar: Icon(
                              book.medium == BookMedium.ebook
                                  ? Icons.tablet_mac_rounded
                                  : Icons.menu_book_rounded,
                              size: 16,
                            ),
                            label: Text(
                              book.medium == BookMedium.ebook
                                  ? 'Ebook'
                                  : 'Physical',
                            ),
                          ),
                          if (book.totalPages != null)
                            Chip(
                              visualDensity: VisualDensity.compact,
                              label: Text('${book.totalPages} pages'),
                            ),
                          if (book.isbn13 != null)
                            Chip(
                              visualDensity: VisualDensity.compact,
                              label: Text('ISBN ${book.isbn13}'),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
            if (book.description != null &&
                book.description!.trim().isNotEmpty) ...[
              const SizedBox(height: 14),
              const Divider(height: 1),
              const SizedBox(height: 12),
              Text(
                book.description!,
                maxLines: synopsisExpanded ? null : 3,
                overflow: synopsisExpanded ? null : TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodySmall,
              ),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  style: TextButton.styleFrom(
                    padding: EdgeInsets.zero,
                    visualDensity: VisualDensity.compact,
                  ),
                  onPressed: onToggleSynopsis,
                  child: Text(synopsisExpanded ? 'Show less' : 'Read synopsis'),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _VirtualCompanionStatusCard extends ConsumerWidget {
  const _VirtualCompanionStatusCard({required this.book, required this.onTap});

  final Book book;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final alignment = book.hasVirtualCopy
        ? ref.watch(virtualCopyProvider(book.id)).valueOrNull?.currentAlignment
        : null;

    final String subtitle;
    if (!book.hasVirtualCopy) {
      subtitle =
          'Link an EPUB, PDF, TXT or free public-domain edition to line up '
          'your bookmarks with the text, spoiler-free.';
    } else if (alignment?.chapterTitle != null) {
      subtitle = 'Bookmark lands in ${alignment!.chapterTitle}. '
          'Tap to check the position or browse chapters.';
    } else {
      subtitle = 'Tap to browse chapters and check your bookmark position.';
    }

    return Card(
      child: ListTile(
        key: const Key('virtual_copy_card'),
        onTap: onTap,
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        leading: CircleAvatar(
          backgroundColor: scheme.secondaryContainer,
          child: Icon(
            book.hasVirtualCopy
                ? Icons.auto_stories_rounded
                : Icons.add_link_rounded,
            color: scheme.onSecondaryContainer,
          ),
        ),
        title: Text(
          book.hasVirtualCopy ? 'Virtual Copy Linked' : 'Link a Virtual Copy',
          style: const TextStyle(fontWeight: FontWeight.w700),
        ),
        subtitle: Text(subtitle),
        trailing: const Icon(Icons.chevron_right_rounded),
      ),
    );
  }
}

class _NotebookCard extends ConsumerWidget {
  const _NotebookCard({required this.bookId});

  final String bookId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final annotations = ref.watch(annotationsProvider(bookId)).valueOrNull;
    final backlinks = ref.watch(backlinksProvider(bookId)).valueOrNull ?? const [];
    final highlights = annotations
            ?.where((a) => a.kind == AnnotationKind.highlight)
            .length ??
        0;
    final notes = annotations
            ?.where((a) => a.kind == AnnotationKind.note)
            .length ??
        0;
    final parts = <String>[
      if (highlights > 0) '$highlights highlight${highlights == 1 ? '' : 's'}',
      if (notes > 0) '$notes note${notes == 1 ? '' : 's'}',
      if (backlinks.isNotEmpty)
        'referenced from ${backlinks.length} place${backlinks.length == 1 ? '' : 's'}',
    ];

    return Card(
      child: ListTile(
        key: const Key('notebook_card'),
        onTap: () => openBookPage(context, '/books/$bookId/notebook'),
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        leading: CircleAvatar(
          backgroundColor: scheme.tertiaryContainer,
          child: Icon(Icons.edit_note_rounded, color: scheme.onTertiaryContainer),
        ),
        title: const Text(
          'Notebook',
          style: TextStyle(fontWeight: FontWeight.w700),
        ),
        subtitle: Text(
          parts.isEmpty
              ? 'Highlight lines, jot notes, and link to other books.'
              : parts.join(' · '),
        ),
        trailing: const Icon(Icons.chevron_right_rounded),
      ),
    );
  }
}

class _SummariesCard extends ConsumerWidget {
  const _SummariesCard({required this.book});

  final Book book;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final summaries = ref.watch(summariesProvider(book.id)).valueOrNull;
    const labels = {
      SummaryScope.currentChapter: 'this chapter',
      SummaryScope.upToBookmark: 'so far',
      SummaryScope.sessionDelta: 'last session',
    };
    final ready = [
      for (final scope in SummaryScope.values)
        if (summaries?.any((s) => s.scope == scope && !s.isStale) ?? false)
          labels[scope]!,
    ];
    final subtitle = !book.hasVirtualCopy
        ? 'Link a virtual copy to get spoiler-safe AI summaries.'
        : book.currentBookmark == null
        ? 'Save a bookmark, then catch up without spoilers.'
        : ready.isNotEmpty
        ? 'Ready for page ${book.currentBookmark!.pageNumber}: '
              '${ready.join(', ')}.'
        : 'Catch up on this chapter, everything so far, or your last '
              'session — never past page ${book.currentBookmark!.pageNumber}.';

    return Card(
      child: ListTile(
        key: const Key('summaries_card'),
        onTap: () => openBookPage(context, '/books/${book.id}/summaries'),
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        leading: CircleAvatar(
          backgroundColor: scheme.secondaryContainer,
          child: Icon(
            Icons.auto_awesome_rounded,
            color: scheme.onSecondaryContainer,
          ),
        ),
        title: const Text(
          'Summaries',
          style: TextStyle(fontWeight: FontWeight.w700),
        ),
        subtitle: Text(subtitle),
        trailing: const Icon(Icons.chevron_right_rounded),
      ),
    );
  }
}

class _GlossaryCard extends ConsumerWidget {
  const _GlossaryCard({required this.book});

  final Book book;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final ready = book.hasVirtualCopy && book.currentBookmark != null;
    final looked = ready
        ? ref.watch(glossaryProvider(book.id)).valueOrNull ??
              const <GlossaryEntry>[]
        : const <GlossaryEntry>[];
    final subtitle = !book.hasVirtualCopy
        ? 'Link a virtual copy to look up names and ideas without spoilers.'
        : book.currentBookmark == null
        ? 'Save a bookmark, then look up names and ideas without spoilers.'
        : looked.isEmpty
        ? 'Look up a name, place or idea, using only what you’ve read.'
        : 'Looked up: ${looked.take(4).map((e) => e.term).join(', ')}'
              '${looked.length > 4 ? '…' : ''}';

    return Card(
      child: ListTile(
        key: const Key('glossary_card'),
        onTap: () => showGlossarySheet(context, bookId: book.id),
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        leading: CircleAvatar(
          backgroundColor: scheme.tertiaryContainer,
          child: Icon(
            Icons.person_search_rounded,
            color: scheme.onTertiaryContainer,
          ),
        ),
        title: const Text(
          'Who is this again?',
          style: TextStyle(fontWeight: FontWeight.w700),
        ),
        subtitle: Text(subtitle),
        trailing: const Icon(Icons.chevron_right_rounded),
      ),
    );
  }
}

class _QuizCard extends ConsumerWidget {
  const _QuizCard({required this.book});

  final Book book;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final ready = book.hasVirtualCopy && book.currentBookmark != null;
    final history = ready
        ? ref.watch(triviaHistoryProvider(book.id)).valueOrNull
        : null;
    final completed = (history ?? const <TriviaSession>[])
        .where((s) => s.isCompleted)
        .take(5)
        .toList();
    final subtitle = !book.hasVirtualCopy
        ? 'Link a virtual copy to quiz yourself on what you’ve read.'
        : book.currentBookmark == null
        ? 'Save a bookmark, then quiz yourself on what you’ve read.'
        : completed.isEmpty
        ? 'Check what you remember before picking up from '
              'page ${book.currentBookmark!.pageNumber}.'
        : 'Recent: ${completed.map((s) => '${s.correctCount}/${s.totalQuestions}').join(' · ')}';

    return Card(
      key: const Key('quiz_card'),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                CircleAvatar(
                  backgroundColor: scheme.tertiaryContainer,
                  child: Icon(
                    Icons.psychology_alt_rounded,
                    color: scheme.onTertiaryContainer,
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Retention quiz',
                        style: TextStyle(fontWeight: FontWeight.w700),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        key: const Key('quiz_card_subtitle'),
                        style: Theme.of(context).textTheme.bodyMedium,
                      ),
                    ],
                  ),
                ),
              ],
            ),
            if (ready) ...[
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.end,
                children: [
                  OutlinedButton.icon(
                    key: const Key('start_cool_down'),
                    onPressed: () => openBookPage(
                      context,
                      '/books/${book.id}/trivia?mode=cool-down',
                    ),
                    icon: const Icon(Icons.history_edu_rounded),
                    label: const Text('Last session'),
                  ),
                  FilledButton.tonalIcon(
                    key: const Key('start_warm_up'),
                    onPressed: () => openBookPage(
                      context,
                      '/books/${book.id}/trivia?mode=warm-up',
                    ),
                    icon: const Icon(Icons.local_fire_department_rounded),
                    label: const Text('Warm-up before resuming'),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _BookmarkTimelineSection extends ConsumerWidget {
  const _BookmarkTimelineSection({
    required this.book,
    required this.historyAsync,
    required this.onDeleteBookmark,
  });

  final Book book;
  final AsyncValue<List<Bookmark>> historyAsync;
  final ValueChanged<Bookmark> onDeleteBookmark;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Bookmark History',
          style: Theme.of(
            context,
          ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 10),
        historyAsync.when(
          loading: () => const Padding(
            padding: EdgeInsets.all(16),
            child: Center(child: CircularProgressIndicator()),
          ),
          error: (err, _) => ErrorState(
            title: 'Couldn’t load bookmark history',
            error: err,
            compact: true,
            onRetry: () => ref.invalidate(bookmarkHistoryProvider(book.id)),
          ),
          data: (bookmarks) {
            if (bookmarks.isEmpty) {
              return Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Row(
                    children: [
                      Icon(
                        Icons.history_edu_rounded,
                        color: scheme.onSurfaceVariant,
                      ),
                      const SizedBox(width: 12),
                      const Expanded(
                        child: Text(
                          'No bookmarks recorded yet. Your reading sessions will appear here.',
                        ),
                      ),
                    ],
                  ),
                ),
              );
            }

            return Column(
              children: [
                for (var i = 0; i < bookmarks.length; i++)
                  _BookmarkHistoryTile(
                    bookmark: bookmarks[i],
                    olderBookmark: i + 1 < bookmarks.length
                        ? bookmarks[i + 1]
                        : null,
                    totalPages: book.totalPages,
                    onDelete: () => onDeleteBookmark(bookmarks[i]),
                  ),
              ],
            );
          },
        ),
      ],
    );
  }
}

class _BookmarkHistoryTile extends StatelessWidget {
  const _BookmarkHistoryTile({
    required this.bookmark,
    required this.olderBookmark,
    required this.totalPages,
    required this.onDelete,
  });

  final Bookmark bookmark;
  final Bookmark? olderBookmark;
  final int? totalPages;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final prevPage = olderBookmark?.pageNumber ?? 0;
    final delta = bookmark.pageNumber - prevPage;

    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              margin: const EdgeInsets.only(top: 2),
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: bookmark.isCurrent
                    ? scheme.primaryContainer
                    : scheme.surfaceContainerHighest,
                shape: BoxShape.circle,
              ),
              child: Icon(
                bookmark.isCurrent
                    ? Icons.bookmark_rounded
                    : Icons.bookmark_border_rounded,
                size: 18,
                color: bookmark.isCurrent
                    ? scheme.primary
                    : scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        totalPages != null
                            ? 'Page ${bookmark.pageNumber} of $totalPages'
                            : 'Page ${bookmark.pageNumber}',
                        style: Theme.of(context).textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      if (bookmark.isCurrent)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: scheme.primary,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            'Current',
                            style: Theme.of(context).textTheme.labelSmall
                                ?.copyWith(
                                  color: scheme.onPrimary,
                                  fontWeight: FontWeight.w700,
                                ),
                          ),
                        ),
                      if (delta > 0)
                        Text(
                          '+$delta pages',
                          style: Theme.of(context).textTheme.labelSmall
                              ?.copyWith(
                                color: scheme.primary,
                                fontWeight: FontWeight.w700,
                              ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 3),
                  Text(
                    _relativeTime(bookmark.createdAt),
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  if (bookmark.note != null &&
                      bookmark.note!.trim().isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      bookmark.note!,
                      style: Theme.of(context).textTheme.bodyMedium,
                    ),
                  ],
                  if (bookmark.anchorSnippet != null &&
                      bookmark.anchorSnippet!.trim().isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      '“${bookmark.anchorSnippet!}”',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        fontStyle: FontStyle.italic,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            IconButton(
              tooltip: 'Delete checkpoint',
              icon: const Icon(Icons.close_rounded, size: 18),
              onPressed: onDelete,
            ),
          ],
        ),
      ),
    );
  }
}

String _relativeTime(DateTime timestamp) {
  final diff = DateTime.now().toUtc().difference(timestamp.toUtc());
  if (diff.inSeconds < 60) return 'Just now';
  if (diff.inMinutes < 60) {
    final m = diff.inMinutes;
    return '$m ${m == 1 ? 'minute' : 'minutes'} ago';
  }
  if (diff.inHours < 24) {
    final h = diff.inHours;
    return '$h ${h == 1 ? 'hour' : 'hours'} ago';
  }
  if (diff.inDays < 30) {
    final d = diff.inDays;
    return '$d ${d == 1 ? 'day' : 'days'} ago';
  }
  final local = timestamp.toLocal();
  final month = local.month.toString().padLeft(2, '0');
  final day = local.day.toString().padLeft(2, '0');
  return '${local.year}-$month-$day';
}
