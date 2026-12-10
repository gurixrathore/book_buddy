import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/api_client.dart';
import 'widgets/book_cover_artwork.dart';

enum ShelfSortOrder {
  recentlyRead('Recently Read'),
  titleAsc('Title (A–Z)'),
  progressDesc('Progress (%)');

  const ShelfSortOrder(this.label);
  final String label;
}

final selectedShelfFilterProvider = StateProvider<ShelfFilter>(
  (ref) => ShelfFilter.all,
);

final shelfSearchQueryProvider = StateProvider<String>((ref) => '');

final shelfSortOrderProvider = StateProvider<ShelfSortOrder>(
  (ref) => ShelfSortOrder.recentlyRead,
);

class BookshelfScreen extends ConsumerStatefulWidget {
  const BookshelfScreen({super.key});

  @override
  ConsumerState<BookshelfScreen> createState() => _BookshelfScreenState();
}

class _BookshelfScreenState extends ConsumerState<BookshelfScreen> {
  final TextEditingController _searchController = TextEditingController();

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  List<Book> _sortBooks(List<Book> raw, ShelfSortOrder order) {
    final sorted = [...raw];
    switch (order) {
      case ShelfSortOrder.recentlyRead:
        sorted.sort((a, b) {
          final aDate = a.lastReadAt ?? a.updatedAt;
          final bDate = b.lastReadAt ?? b.updatedAt;
          return bDate.compareTo(aDate);
        });
      case ShelfSortOrder.titleAsc:
        sorted.sort(
          (a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()),
        );
      case ShelfSortOrder.progressDesc:
        sorted.sort((a, b) {
          final aProg = a.progressFraction ?? -1.0;
          final bProg = b.progressFraction ?? -1.0;
          return bProg.compareTo(aProg);
        });
    }
    return sorted;
  }

  @override
  Widget build(BuildContext context) {
    final selectedFilter = ref.watch(selectedShelfFilterProvider);
    final searchQuery = ref.watch(shelfSearchQueryProvider);
    final sortOrder = ref.watch(shelfSortOrderProvider);
    final query = BookshelfQuery(
      filter: selectedFilter,
      searchQuery: searchQuery,
    );

    final booksAsync = ref.watch(bookshelfListProvider(query));
    final healthAsync = ref.watch(serverHealthProvider);
    final apiClient = ref.watch(apiClientProvider);

    // Phones: the full action row leaves the title too little room, so the
    // sync status shrinks to an icon and Scan/Settings move to a menu.
    final compact = MediaQuery.sizeOf(context).width < 600;

    return Scaffold(
      appBar: AppBar(
        title: const Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.auto_stories_rounded),
            SizedBox(width: 10),
            Flexible(
              child: Text(
                'Book Buddy',
                key: Key('shelf_title'),
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
          ],
        ),
        actions: [
          _HealthBadge(healthAsync: healthAsync, compact: compact),
          if (!compact) const SizedBox(width: 4),
          IconButton(
            key: const Key('search_notes_button'),
            tooltip: 'Search highlights & notes',
            icon: const Icon(Icons.manage_search_rounded),
            onPressed: () => context.push('/search-notes'),
          ),
          if (!compact)
            IconButton(
              tooltip: 'Scan ISBN Barcode',
              icon: const Icon(Icons.qr_code_scanner_rounded),
              onPressed: () => context.push('/add-book?tab=scan'),
            ),
          PopupMenuButton<ShelfSortOrder>(
            tooltip: 'Sort Bookshelf',
            icon: const Icon(Icons.sort_rounded),
            initialValue: sortOrder,
            onSelected: (order) =>
                ref.read(shelfSortOrderProvider.notifier).state = order,
            itemBuilder: (context) => [
              for (final order in ShelfSortOrder.values)
                PopupMenuItem(
                  value: order,
                  child: Row(
                    children: [
                      Icon(
                        order == sortOrder
                            ? Icons.radio_button_checked_rounded
                            : Icons.radio_button_unchecked_rounded,
                        size: 18,
                      ),
                      const SizedBox(width: 8),
                      Text(order.label),
                    ],
                  ),
                ),
            ],
          ),
          if (compact)
            PopupMenuButton<String>(
              key: const Key('shelf_more_menu'),
              tooltip: 'More',
              onSelected: (route) => context.push(route),
              itemBuilder: (context) => const [
                PopupMenuItem(
                  value: '/add-book?tab=scan',
                  child: ListTile(
                    leading: Icon(Icons.qr_code_scanner_rounded),
                    title: Text('Scan ISBN Barcode'),
                    contentPadding: EdgeInsets.zero,
                  ),
                ),
                PopupMenuItem(
                  value: '/settings',
                  child: ListTile(
                    leading: Icon(Icons.tune_rounded),
                    title: Text('Settings'),
                    contentPadding: EdgeInsets.zero,
                  ),
                ),
              ],
            )
          else
            IconButton(
              tooltip: 'Settings',
              icon: const Icon(Icons.tune_rounded),
              onPressed: () => context.push('/settings'),
            ),
          SizedBox(width: compact ? 4 : 8),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        key: const Key('add_book_fab'),
        onPressed: () => context.push('/add-book'),
        icon: const Icon(Icons.add_rounded),
        label: const Text('Add Book'),
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: TextField(
              key: const Key('shelf_search_field'),
              controller: _searchController,
              onChanged: (value) =>
                  ref.read(shelfSearchQueryProvider.notifier).state = value,
              decoration: InputDecoration(
                isDense: true,
                hintText: 'Filter your shelf by title, author, or ISBN...',
                prefixIcon: const Icon(Icons.search_rounded),
                suffixIcon: searchQuery.isNotEmpty
                    ? IconButton(
                        icon: const Icon(Icons.clear_rounded),
                        onPressed: () {
                          _searchController.clear();
                          ref.read(shelfSearchQueryProvider.notifier).state =
                              '';
                        },
                      )
                    : null,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
            ),
          ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Row(
              children: [
                _FilterChipItem(
                  label: 'All Books',
                  selected: selectedFilter == ShelfFilter.all,
                  onSelected: () =>
                      ref.read(selectedShelfFilterProvider.notifier).state =
                          ShelfFilter.all,
                ),
                const SizedBox(width: 8),
                _FilterChipItem(
                  label: 'Reading',
                  selected: selectedFilter == ShelfFilter.reading,
                  onSelected: () =>
                      ref.read(selectedShelfFilterProvider.notifier).state =
                          ShelfFilter.reading,
                ),
                const SizedBox(width: 8),
                _FilterChipItem(
                  label: 'On Shelf',
                  selected: selectedFilter == ShelfFilter.onShelf,
                  onSelected: () =>
                      ref.read(selectedShelfFilterProvider.notifier).state =
                          ShelfFilter.onShelf,
                ),
                const SizedBox(width: 8),
                _FilterChipItem(
                  label: 'Finished',
                  selected: selectedFilter == ShelfFilter.finished,
                  onSelected: () =>
                      ref.read(selectedShelfFilterProvider.notifier).state =
                          ShelfFilter.finished,
                ),
              ],
            ),
          ),
          Expanded(
            child: booksAsync.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (err, _) => Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.cloud_off_rounded, size: 48),
                      const SizedBox(height: 12),
                      Text(
                        'Could not load bookshelf',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      const SizedBox(height: 6),
                      Text(
                        '$err',
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                      const SizedBox(height: 16),
                      FilledButton.tonalIcon(
                        onPressed: () {
                          ref.invalidate(serverHealthProvider);
                          ref.invalidate(bookshelfListProvider(query));
                        },
                        icon: const Icon(Icons.refresh_rounded),
                        label: const Text('Retry'),
                      ),
                    ],
                  ),
                ),
              ),
              data: (rawBooks) {
                final books = _sortBooks(rawBooks, sortOrder);
                if (books.isEmpty) {
                  return Center(
                    child: Padding(
                      padding: const EdgeInsets.all(32),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.menu_book_rounded,
                            size: 56,
                            color: Theme.of(context).colorScheme.primary,
                          ),
                          const SizedBox(height: 16),
                          Text(
                            'Your bookshelf is waiting',
                            style: Theme.of(context).textTheme.headlineSmall,
                          ),
                          const SizedBox(height: 8),
                          const Text(
                            'Add books by scanning an ISBN barcode or searching by title.',
                            textAlign: TextAlign.center,
                          ),
                          const SizedBox(height: 20),
                          Wrap(
                            spacing: 12,
                            runSpacing: 10,
                            alignment: WrapAlignment.center,
                            children: [
                              FilledButton.icon(
                                onPressed: () => context.push('/add-book'),
                                icon: const Icon(Icons.search_rounded),
                                label: const Text('Search Books'),
                              ),
                              OutlinedButton.icon(
                                onPressed: () =>
                                    context.push('/add-book?tab=scan'),
                                icon: const Icon(Icons.qr_code_scanner_rounded),
                                label: const Text('Scan ISBN'),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  );
                }

                return LayoutBuilder(
                  builder: (context, constraints) {
                    final crossAxisCount = (constraints.maxWidth / 200)
                        .floor()
                        .clamp(2, 6);
                    return GridView.builder(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 88),
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: crossAxisCount,
                        childAspectRatio: 0.60,
                        crossAxisSpacing: 16,
                        mainAxisSpacing: 16,
                      ),
                      itemCount: books.length,
                      itemBuilder: (context, index) {
                        final book = books[index];
                        return _BookCoverCard(
                          book: book,
                          cachedCoverUrl: apiClient.resolveBookCoverUrl(book),
                        );
                      },
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _FilterChipItem extends StatelessWidget {
  const _FilterChipItem({
    required this.label,
    required this.selected,
    required this.onSelected,
  });

  final String label;
  final bool selected;
  final VoidCallback onSelected;

  @override
  Widget build(BuildContext context) {
    return ChoiceChip(
      label: Text(label),
      selected: selected,
      onSelected: (_) => onSelected(),
    );
  }
}

class _HealthBadge extends StatelessWidget {
  const _HealthBadge({required this.healthAsync, this.compact = false});

  final AsyncValue<ServerHealthStatus> healthAsync;

  /// Icon only, for narrow screens; the full status stays in the tooltip.
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return healthAsync.when(
      loading: () => const SizedBox.shrink(),
      error: (_, _) => _badge(
        message: 'Server offline',
        icon: Icons.error_outline,
        color: null,
        label: 'Offline',
      ),
      data: (health) => _badge(
        message: health.isOnline
            ? 'Connected to Postgres${health.pgvectorEnabled ? ' (pgvector ready)' : ''}'
            : (health.errorMessage ?? 'Server offline'),
        icon: health.isOnline ? Icons.check_circle_rounded : Icons.cloud_off,
        color: health.isOnline ? Colors.green : Colors.orange,
        label: health.isOnline ? 'Synced' : 'Offline',
      ),
    );
  }

  Widget _badge({
    required String message,
    required IconData icon,
    required Color? color,
    required String label,
  }) {
    return Tooltip(
      message: message,
      child: compact
          ? Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Icon(icon, size: 20, color: color, semanticLabel: label),
            )
          : Chip(
              visualDensity: VisualDensity.compact,
              avatar: Icon(icon, size: 16, color: color),
              label: Text(label),
            ),
    );
  }
}

class _BookCoverCard extends StatelessWidget {
  const _BookCoverCard({required this.book, required this.cachedCoverUrl});

  final Book book;
  final String? cachedCoverUrl;

  @override
  Widget build(BuildContext context) {
    final bookmark = book.currentBookmark;
    final progress = book.progressFraction;
    final scheme = Theme.of(context).colorScheme;

    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => context.push('/books/${book.id}'),
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    BookCoverArtwork(
                      title: book.title,
                      authors: book.authors,
                      primaryImageUrl: cachedCoverUrl,
                      fallbackImageUrl: book.coverUrl,
                      medium: book.medium,
                      borderRadius: 10,
                    ),
                    Positioned(
                      top: 6,
                      right: 6,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (book.hasVirtualCopy)
                            Container(
                              margin: const EdgeInsets.only(right: 4),
                              padding: const EdgeInsets.all(4),
                              decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: 0.65),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: const Tooltip(
                                message: 'Virtual copy linked',
                                child: Icon(
                                  Icons.auto_awesome_rounded,
                                  size: 14,
                                  color: Colors.amberAccent,
                                ),
                              ),
                            ),
                          Container(
                            padding: const EdgeInsets.all(4),
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.65),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Icon(
                              book.medium == BookMedium.ebook
                                  ? Icons.tablet_mac_rounded
                                  : Icons.menu_book_rounded,
                              size: 14,
                              color: Colors.white,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              Text(
                book.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(
                  context,
                ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
              ),
              if (book.authors.isNotEmpty) ...[
                const SizedBox(height: 2),
                Text(
                  book.authors.join(', '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
              const SizedBox(height: 6),
              if (bookmark != null)
                Text(
                  book.totalPages != null
                      ? 'Page ${bookmark.pageNumber} of ${book.totalPages}'
                      : 'Page ${bookmark.pageNumber}',
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: scheme.primary,
                    fontWeight: FontWeight.w600,
                  ),
                )
              else if (book.status == ReadingStatus.finished)
                Text(
                  'Finished',
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: Colors.green.shade700,
                    fontWeight: FontWeight.w700,
                  ),
                )
              else if (book.totalPages != null)
                Text(
                  '${book.totalPages} pages',
                  style: Theme.of(context).textTheme.labelSmall,
                ),
              if (progress != null) ...[
                const SizedBox(height: 4),
                LinearProgressIndicator(
                  value: progress,
                  borderRadius: BorderRadius.circular(4),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
