import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/api_client.dart';
import '../../core/keyboard_shortcuts.dart';
import '../../core/selected_book.dart';
import '../../core/widgets/error_state.dart';
import '../../app/appearance.dart';
import '../../app/book_pages.dart';
import '../reading_hub/reading_hub_screen.dart';
import 'widgets/book_cover_artwork.dart';
import 'widgets/idea_search_results.dart';
import 'widgets/shelf_banners.dart';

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
  /// One panel key per opened book, so its page stack survives rotation.
  final _paneKeys = <String, GlobalKey<_BookPaneState>>{};

  final TextEditingController _searchController = TextEditingController();
  final _searchFocus = FocusNode(debugLabel: 'shelf search');
  /// Holds keyboard focus for the shortcuts. Skipped by arrow-key and Tab
  /// navigation: it spans the whole screen, so its centre would otherwise
  /// count as a neighbour of the covers.
  final _homeFocus = FocusNode(debugLabel: 'home', skipTraversal: true);

  /// Keyboard focus for each cover in the grid, so arrow keys can start
  /// from one.
  final _coverFocus = <String, FocusNode>{};

  /// The book most recently open; arrow keys on the grid start from it.
  String? _lastOpenedId;

  FocusNode _coverFocusFor(String bookId) => _coverFocus.putIfAbsent(
    bookId,
    () => FocusNode(debugLabel: 'cover $bookId'),
  );
  final _listScroll = ScrollController();

  /// The books as currently shown (filtered and sorted), for ↑/↓.
  List<Book> _visibleBooks = const [];

  @override
  void dispose() {
    _searchController.dispose();
    _searchFocus.dispose();
    _homeFocus.dispose();
    for (final node in _coverFocus.values) {
      node.dispose();
    }
    _listScroll.dispose();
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
    final ideaMode = ref.watch(shelfIdeaModeProvider);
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
    final width = MediaQuery.sizeOf(context).width;
    final split = width >= splitPaneMinWidth;
    final selectedId = ref.watch(selectedBookProvider);
    // Beside an open book the shelf is a narrow list, with a phone-style
    // app bar to match.
    final besideBook = split && selectedId != null;
    final compact = width < 600 || besideBook;
    // The reader takes the whole window; otherwise the reader's choice.
    final hideShelf =
        selectedId != null &&
        (ref.watch(shelfHiddenProvider) || ref.watch(readerOpenProvider));

    void openBook(Book book) => selectBook(ref, book.id);

    final shelf = Scaffold(
      appBar: AppBar(
        title: const Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _AppIcon(),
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
          // Beside an open book there's room for it; on phones it's in the
          // menu.
          if (!compact || besideBook)
            IconButton(
              key: const Key('appearance_button'),
              tooltip: 'Appearance',
              icon: const Icon(Icons.palette_outlined),
              onPressed: () => showAppearanceSheet(context),
            ),
          if (compact)
            PopupMenuButton<String>(
              key: const Key('shelf_more_menu'),
              tooltip: 'More',
              onSelected: (route) => route == 'appearance'
                  ? showAppearanceSheet(context)
                  : context.push(route),
              itemBuilder: (context) => [
                const PopupMenuItem(
                  value: '/add-book?tab=scan',
                  child: ListTile(
                    leading: Icon(Icons.qr_code_scanner_rounded),
                    title: Text('Scan ISBN Barcode'),
                    contentPadding: EdgeInsets.zero,
                  ),
                ),
                if (!besideBook)
                  const PopupMenuItem(
                    value: 'appearance',
                    child: ListTile(
                      leading: Icon(Icons.palette_outlined),
                      title: Text('Appearance'),
                      contentPadding: EdgeInsets.zero,
                    ),
                  ),
                const PopupMenuItem(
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
        heroTag: 'add_book_fab',
        onPressed: () => context.push('/add-book'),
        icon: const Icon(Icons.add_rounded),
        label: const Text('Add Book'),
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ShelfBanners(listFailed: booksAsync.hasError),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: TextField(
              key: const Key('shelf_search_field'),
              controller: _searchController,
              focusNode: _searchFocus,
              onChanged: (value) {
                // Ideas are searched on submit: each search asks the AI.
                if (ideaMode) return;
                ref.read(shelfSearchQueryProvider.notifier).state = value;
              },
              textInputAction: ideaMode ? TextInputAction.search : null,
              onSubmitted: (value) {
                if (ideaMode) _searchIdea(value);
              },
              decoration: InputDecoration(
                isDense: true,
                hintText: ideaMode
                    ? (besideBook
                          ? 'Describe an idea'
                          : 'Describe an idea you remember reading…')
                    : besideBook
                    ? withShortcut('Filter your shelf', 'F')
                    : withShortcut(
                        'Filter your shelf by title, author, or ISBN...',
                        'F',
                      ),
                prefixIcon: Icon(
                  ideaMode
                      ? Icons.lightbulb_outline_rounded
                      : Icons.search_rounded,
                ),
                suffixIcon: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (searchQuery.isNotEmpty ||
                        (ideaMode && _searchController.text.isNotEmpty))
                      IconButton(
                        icon: const Icon(Icons.clear_rounded),
                        onPressed: () {
                          _searchController.clear();
                          ref.read(shelfSearchQueryProvider.notifier).state =
                              '';
                          ref.read(shelfIdeaQueryProvider.notifier).state = '';
                        },
                      ),
                    IconButton(
                      key: const Key('idea_mode_toggle'),
                      tooltip: ideaMode
                          ? 'Filter by title, author or ISBN'
                          : 'Search by idea',
                      isSelected: ideaMode,
                      icon: const Icon(Icons.lightbulb_outline_rounded),
                      selectedIcon: const Icon(Icons.lightbulb_rounded),
                      onPressed: () => _setIdeaMode(!ideaMode),
                    ),
                  ],
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
            ),
          ),
          if (!ideaMode)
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
          if (ideaMode)
            Expanded(
              child: IdeaSearchResults(
                onOpenBook: openBook,
                onTryExample: (idea) {
                  _searchController.text = idea;
                  _searchIdea(idea);
                },
              ),
            )
          else
          Expanded(
            child: booksAsync.when(
              loading: () => const _ShelfSkeleton(),
              error: (err, _) => ErrorState(
                title: 'Couldn’t load your bookshelf',
                error: err,
                onRetry: () {
                  ref.invalidate(serverHealthProvider);
                  ref.invalidate(bookshelfListProvider(query));
                },
              ),
              data: (rawBooks) {
                final books = _sortBooks(rawBooks, sortOrder);
                final narrowed =
                    searchQuery.trim().isNotEmpty ||
                    selectedFilter != ShelfFilter.all;
                if (books.isEmpty && narrowed) {
                  return Center(
                    key: const Key('shelf_no_matches'),
                    child: Padding(
                      padding: const EdgeInsets.all(32),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.search_off_rounded,
                            size: 48,
                            color: Theme.of(context).colorScheme.outline,
                          ),
                          const SizedBox(height: 12),
                          Text(
                            searchQuery.trim().isNotEmpty
                                ? 'No books match “${searchQuery.trim()}”.'
                                : 'No books here yet.',
                            textAlign: TextAlign.center,
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                          const SizedBox(height: 12),
                          TextButton(
                            onPressed: () {
                              _searchController.clear();
                              ref.read(shelfSearchQueryProvider.notifier).state =
                                  '';
                              ref
                                      .read(selectedShelfFilterProvider.notifier)
                                      .state =
                                  ShelfFilter.all;
                            },
                            child: const Text('Show all books'),
                          ),
                        ],
                      ),
                    ),
                  );
                }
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

                _visibleBooks = books;
                if (besideBook) {
                  return ListView.builder(
                    key: const Key('shelf_list'),
                    controller: _listScroll,
                    padding: const EdgeInsets.fromLTRB(12, 4, 12, 88),
                    itemExtent: _BookListTile.extent,
                    itemCount: books.length,
                    itemBuilder: (context, index) {
                      final book = books[index];
                      return _BookListTile(
                        book: book,
                        cachedCoverUrl: apiClient.resolveBookCoverUrl(book),
                        selected: book.id == selectedId,
                        onTap: () => openBook(book),
                      );
                    },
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
                          focusNode: _coverFocusFor(book.id),
                          cachedCoverUrl: apiClient.resolveBookCoverUrl(book),
                          selected: book.id == selectedId,
                          onTap: () => openBook(book),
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

    // One selection drives both layouts, so rotating keeps the same book
    // (and the page open inside it): two panels when wide, the book alone
    // (or the shelf when nothing is selected) when narrow.
    final pane = selectedId == null
        ? null
        : _BookPane(
            key: _paneKeys.putIfAbsent(
              selectedId,
              GlobalKey<_BookPaneState>.new,
            ),
            bookId: selectedId,
          );

    if (!split) {
      return _withShortcuts(
        _backClosesBook(_BookOverShelf(shelf: shelf, book: pane), selectedId),
        split: false,
        bookId: selectedId,
      );
    }

    final body = _SplitLayout(
      shelf: shelf,
      pane: pane,
      hideShelf: hideShelf,
    );
    // Always wrapped (Back simply leaves the app when no book is open), so
    // opening or closing a book doesn't rebuild the panels mid-animation.
    return _withShortcuts(
      _backClosesBook(body, selectedId),
      split: true,
      bookId: selectedId,
    );
  }

  /// Searches the shelf for the idea typed in the search field.
  void _searchIdea(String idea) {
    ref.read(shelfIdeaIncludeUnreadProvider.notifier).state = false;
    ref.read(shelfIdeaQueryProvider.notifier).state = idea.trim();
  }

  /// Switches the search field between filtering the shelf by title,
  /// author or ISBN and searching it by idea. Starts each afresh.
  void _setIdeaMode(bool on) {
    _searchController.clear();
    ref.read(shelfSearchQueryProvider.notifier).state = '';
    ref.read(shelfIdeaQueryProvider.notifier).state = '';
    ref.read(shelfIdeaModeProvider.notifier).state = on;
    _searchFocus.requestFocus();
  }

  /// Steps back from the open book: out of the page open inside it, else
  /// back to the shelf.
  void _stepBack(String bookId) {
    final paneNavigator = _paneKeys[bookId]?.currentState?.navigator;
    if (paneNavigator != null && paneNavigator.canPop()) {
      paneNavigator.pop();
    } else {
      closeSelectedBook(ref);
    }
  }

  /// ⌘F search · Esc back · ⌘\ hide/show shelf · ↑/↓ previous/next book.
  Widget _withShortcuts(
    Widget child, {
    required bool split,
    required String? bookId,
  }) {
    final besideBook = split && bookId != null;
    if (bookId != null) _lastOpenedId = bookId;
    // The cover grid is on screen (no book open).
    final onGrid = bookId == null;
    return CallbackShortcuts(
      bindings: {
        commandKey(LogicalKeyboardKey.keyF): () {
          // In one panel the shelf is underneath the book.
          if (!split && bookId != null) return;
          if (besideBook && ref.read(shelfHiddenProvider)) {
            // The hidden shelf can't take focus until it's back.
            ref.read(shelfHiddenProvider.notifier).set(false);
            WidgetsBinding.instance.addPostFrameCallback(
              (_) => _searchFocus.requestFocus(),
            );
          } else {
            _searchFocus.requestFocus();
          }
        },
        const SingleActivator(LogicalKeyboardKey.escape): () {
          if (textFieldHasFocus || (onGrid && _focusedCover() != null)) {
            // Back to the home screen, so the shortcuts keep working.
            _homeFocus.requestFocus();
          } else if (bookId != null) {
            _stepBack(bookId);
          }
        },
        if (onGrid)
          for (final (key, direction) in const [
            (LogicalKeyboardKey.arrowUp, TraversalDirection.up),
            (LogicalKeyboardKey.arrowDown, TraversalDirection.down),
            (LogicalKeyboardKey.arrowLeft, TraversalDirection.left),
            (LogicalKeyboardKey.arrowRight, TraversalDirection.right),
          ])
            SingleActivator(key): () => _moveCoverFocus(direction),
        if (besideBook) ...{
          commandKey(LogicalKeyboardKey.backslash): () {
            final hidden = ref.read(shelfHiddenProvider);
            ref.read(shelfHiddenProvider.notifier).set(!hidden);
          },
          const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
              _moveSelection(bookId, -1),
          const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
              _moveSelection(bookId, 1),
        },
      },
      // Keeps keyboard focus on the home screen so the shortcuts work
      // before anything has been clicked.
      child: Focus(focusNode: _homeFocus, autofocus: true, child: child),
    );
  }

  /// The id of the cover with keyboard focus, if any.
  String? _focusedCover() {
    for (final MapEntry(:key, :value) in _coverFocus.entries) {
      if (value.hasPrimaryFocus) return key;
    }
    return null;
  }

  /// Arrow keys on the cover grid: the first press focuses a cover (the
  /// book last open, else the first). After that ←/→ step through the
  /// books in shelf order, wrapping between rows and from the last book
  /// back to the first; ↑/↓ move to the cover above or below. Focus never
  /// leaves the grid.
  void _moveCoverFocus(TraversalDirection direction) {
    final books = _visibleBooks;
    if (books.isEmpty) return;
    final focused = _focusedCover();
    final String? target;
    if (focused == null) {
      target = books.any((b) => b.id == _lastOpenedId)
          ? _lastOpenedId
          : books.first.id;
    } else {
      final index = books.indexWhere((b) => b.id == focused);
      target = switch (direction) {
        // Wraps around: past the last book back to the first, and back.
        TraversalDirection.right => books[(index + 1) % books.length].id,
        TraversalDirection.left =>
          books[(index - 1 + books.length) % books.length].id,
        TraversalDirection.up || TraversalDirection.down => _coverInColumn(
          focused,
          down: direction == TraversalDirection.down,
        ),
      };
    }
    if (target == null) return;
    final node = _coverFocusFor(target)..requestFocus();
    final context = node.context;
    if (context != null) {
      Scrollable.ensureVisible(
        context,
        alignmentPolicy: direction == TraversalDirection.up
            ? ScrollPositionAlignmentPolicy.keepVisibleAtStart
            : ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
        duration: const Duration(milliseconds: 160),
      );
    }
  }

  /// The cover in the next row up or down nearest to [fromId]'s column.
  String? _coverInColumn(String fromId, {required bool down}) {
    Rect? rectOf(String id) {
      final box = _coverFocus[id]?.context?.findRenderObject();
      if (box is! RenderBox || !box.attached) return null;
      return box.localToGlobal(Offset.zero) & box.size;
    }

    final from = rectOf(fromId);
    if (from == null) return null;
    String? best;
    (double, double)? bestScore;
    for (final book in _visibleBooks) {
      final rect = rectOf(book.id);
      if (rect == null) continue;
      final inDirection = down
          ? rect.top >= from.bottom - 1
          : rect.bottom <= from.top + 1;
      if (!inDirection) continue;
      // Nearest row first, then nearest column.
      final score = (
        (down ? rect.top - from.bottom : from.top - rect.bottom).abs(),
        (rect.center.dx - from.center.dx).abs(),
      );
      if (bestScore == null ||
          score.$1 < bestScore.$1 - 1 ||
          (score.$1 <= bestScore.$1 + 1 && score.$2 < bestScore.$2)) {
        best = book.id;
        bestScore = score;
      }
    }
    return best;
  }

  /// Opens the book [delta] places from [bookId] in the shelf as shown,
  /// wrapping around the ends of the list, and scrolls to keep it in view.
  void _moveSelection(String bookId, int delta) {
    final books = _visibleBooks;
    if (books.isEmpty) return;
    final index = books.indexWhere((b) => b.id == bookId);
    final next = index < 0
        ? 0
        : (index + delta + books.length) % books.length;
    if (next == index) return;
    selectBook(ref, books[next].id);
    if (!_listScroll.hasClients) return;
    final position = _listScroll.position;
    final top = 4 + next * _BookListTile.extent;
    final bottom = top + _BookListTile.extent;
    final target = top < position.pixels
        ? top
        : bottom > position.pixels + position.viewportDimension
        ? bottom - position.viewportDimension + 88
        : null;
    if (target == null) return;
    _listScroll.animateTo(
      target.clamp(0, position.maxScrollExtent),
      duration: const Duration(milliseconds: 160),
      curve: Curves.easeOut,
    );
  }

  /// Android's Back (and the back gesture) steps back through the pages
  /// open in the book panel, then closes the book, rather than leaving the
  /// app.
  Widget _backClosesBook(Widget child, String? bookId) {
    return PopScope(
      canPop: bookId == null,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop || bookId == null) return;
        _stepBack(bookId);
      },
      child: child,
    );
  }
}

/// Two panels (landscape, desktop). With no book open the shelf uses the
/// whole window; opening one slides the book panel in from the right, and
/// closing slides it back out. The shelf narrows only once the panel has
/// finished arriving (and widens as soon as it starts leaving), so its
/// covers rearrange once instead of shuffling while things move.
class _SplitLayout extends StatefulWidget {
  const _SplitLayout({
    required this.shelf,
    required this.pane,
    required this.hideShelf,
  });

  final Widget shelf;
  final Widget? pane;
  final bool hideShelf;

  @override
  State<_SplitLayout> createState() => _SplitLayoutState();
}

class _SplitLayoutState extends State<_SplitLayout> {
  static const _slideDuration = Duration(milliseconds: 300);
  /// Beside a book the shelf is a list, so it needs far less room.
  static double narrowShelfWidth(double window) =>
      (window * 0.3).clamp(320.0, 420.0);

  /// The book in the panel; kept while the panel slides away.
  late Widget? _shownPane = widget.pane;

  /// Whether the shelf is laid out at its narrow, two-panel width.
  late bool _shelfNarrow = widget.pane != null;

  @override
  void didUpdateWidget(_SplitLayout oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.pane != null) {
      _shownPane = widget.pane;
    } else if (oldWidget.pane != null) {
      _shelfNarrow = false;
    }
  }

  void _panelSettled() {
    if (!mounted) return;
    setState(() {
      if (widget.pane == null) {
        _shownPane = null;
      } else {
        _shelfNarrow = true;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final narrowShelf = narrowShelfWidth(width);
        final open = widget.pane != null;
        final hidden = open && widget.hideShelf;
        final panelLeft = !open
            ? width
            : hidden
            ? 0.0
            : narrowShelf;
        final shown = _shownPane;
        return Stack(
          key: const Key('split_pane'),
          children: [
            Positioned(
              left: 0,
              top: 0,
              bottom: 0,
              width: _shelfNarrow ? narrowShelf : width,
              // "Hide shelf" slides it out to the left at its own width,
              // so nothing reflows while it moves.
              child: AnimatedSlide(
                key: const Key('shelf_panel'),
                offset: Offset(hidden ? -1 : 0, 0),
                duration: const Duration(milliseconds: 260),
                curve: Curves.easeInOutCubic,
                child: ExcludeFocus(excluding: hidden, child: widget.shelf),
              ),
            ),
            AnimatedPositioned(
              key: const Key('book_panel'),
              left: panelLeft,
              top: 0,
              bottom: 0,
              width: open ? width - panelLeft : width - narrowShelf,
              duration: _slideDuration,
              curve: Curves.easeInOutCubic,
              onEnd: _panelSettled,
              child: shown == null
                  ? const SizedBox.shrink()
                  : DecoratedBox(
                      position: DecorationPosition.foreground,
                      decoration: BoxDecoration(
                        border: Border(
                          left: BorderSide(color: scheme.outlineVariant),
                        ),
                      ),
                      child: Material(
                        elevation: 6,
                        child: _BookPaneSwitcher(child: shown),
                      ),
                    ),
            ),
          ],
        );
      },
    );
  }
}

/// Swaps one book for another in the open panel. Pages inside a book slide
/// sideways; a newly picked book rises into place (fading in, lifting
/// slightly and growing to full size), like a book taken off the shelf,
/// while the previous one sinks away.
class _BookPaneSwitcher extends StatelessWidget {
  const _BookPaneSwitcher({required this.child});

  final Widget child;

  static const _openDuration = Duration(milliseconds: 340);
  static const _closeDuration = Duration(milliseconds: 220);

  @override
  Widget build(BuildContext context) {
    return AnimatedSwitcher(
      duration: _openDuration,
      reverseDuration: _closeDuration,
      switchInCurve: Curves.easeOutCubic,
      switchOutCurve: Curves.easeInCubic,
      layoutBuilder: (current, previous) => Stack(
        fit: StackFit.expand,
        children: [...previous, ?current],
      ),
      transitionBuilder: _riseIntoPlace,
      child: child,
    );
  }
}

/// The book's own entrance: fades in, lifts slightly and grows to full
/// size. Run in reverse, it sinks away.
Widget _riseIntoPlace(Widget child, Animation<double> animation) {
  return FadeTransition(
    opacity: animation,
    child: SlideTransition(
      position: Tween(
        begin: const Offset(0, 0.04),
        end: Offset.zero,
      ).animate(animation),
      child: ScaleTransition(
        scale: Tween(begin: 0.97, end: 1.0).animate(animation),
        child: child,
      ),
    ),
  );
}

/// One panel (portrait): the open book rises over the shelf and sinks back
/// to reveal it. The shelf stays underneath, so it keeps its scroll
/// position and search while a book is open.
class _BookOverShelf extends StatefulWidget {
  const _BookOverShelf({required this.shelf, required this.book});

  final Widget shelf;
  final Widget? book;

  @override
  State<_BookOverShelf> createState() => _BookOverShelfState();
}

class _BookOverShelfState extends State<_BookOverShelf>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final CurvedAnimation _animation;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: _BookPaneSwitcher._openDuration,
      reverseDuration: _BookPaneSwitcher._closeDuration,
      // Already open (app launch, rotation): no entrance.
      value: widget.book == null ? 0 : 1,
    )..addStatusListener((_) => setState(() {}));
    _animation = CurvedAnimation(
      parent: _controller,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );
  }

  /// The book on screen; kept while it sinks away after closing.
  late Widget? _shown = widget.book;

  @override
  void didUpdateWidget(_BookOverShelf oldWidget) {
    super.didUpdateWidget(oldWidget);
    final book = widget.book;
    if (book != null) {
      if (oldWidget.book == null) _controller.forward(from: 0);
      _shown = book;
    } else if (oldWidget.book != null) {
      _controller.reverse().whenCompleteOrCancel(() {
        if (mounted && widget.book == null) setState(() => _shown = null);
      });
    }
  }

  @override
  void dispose() {
    _animation.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final shown = _shown;
    final covered = shown != null && _controller.isCompleted;
    return Stack(
      fit: StackFit.expand,
      children: [
        Offstage(
          offstage: covered,
          child: TickerMode(
            enabled: !covered,
            child: ExcludeFocus(excluding: widget.book != null, child: widget.shelf),
          ),
        ),
        if (shown != null) _riseIntoPlace(shown, _animation),
      ],
    );
  }
}

/// The open book on the home screen, with its own page stack so chapters,
/// notes, summaries and quizzes open inside it. Kept under a global key, so
/// rotating between one and two panels keeps whatever page is open.
class _BookPane extends ConsumerStatefulWidget {
  const _BookPane({super.key, required this.bookId});

  final String bookId;

  @override
  ConsumerState<_BookPane> createState() => _BookPaneState();
}

class _BookPaneState extends ConsumerState<_BookPane> {
  final _navigatorKey = GlobalKey<NavigatorState>();
  late final _observer = _ReaderObserver(
    (open) => Future.microtask(() {
      if (mounted) ref.read(readerOpenProvider.notifier).state = open;
    }),
  );

  NavigatorState? get navigator => _navigatorKey.currentState;

  @override
  Widget build(BuildContext context) {
    final location = '/books/${widget.bookId}';
    return BookPaneScope(
      bookId: widget.bookId,
      // Its own messenger: snackbars from the book stay with the book
      // instead of also appearing under the shelf.
      child: ScaffoldMessenger(
        child: Navigator(
          key: _navigatorKey,
          observers: [_observer],
          onGenerateInitialRoutes: (_, _) => [
            MaterialPageRoute<void>(
              settings: RouteSettings(name: location),
              builder: (_) =>
                  ReadingHubScreen(bookId: widget.bookId, inHomePane: true),
            ),
          ],
        ),
      ),
    );
  }
}

/// Reports whether the top page of the book panel is the chapter reader.
class _ReaderObserver extends NavigatorObserver {
  _ReaderObserver(this.onReaderOpen);

  final void Function(bool open) onReaderOpen;

  void _top(Route<dynamic>? route) =>
      onReaderOpen(isChapterLocation(route?.settings.name));

  // Sheets and dialogs over a page don't change which page is showing.
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route is PageRoute) _top(route);
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route is PageRoute) _top(previousRoute);
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route is PageRoute) _top(previousRoute);
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) =>
      _top(newRoute);
}

/// Placeholder covers while the shelf loads.
class _ShelfSkeleton extends StatelessWidget {
  const _ShelfSkeleton();

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.surfaceContainerHighest;
    return LayoutBuilder(
      builder: (context, constraints) {
        final crossAxisCount = (constraints.maxWidth / 200).floor().clamp(2, 6);
        return GridView.builder(
          key: const Key('shelf_loading'),
          physics: const NeverScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 88),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: crossAxisCount,
            childAspectRatio: 0.60,
            crossAxisSpacing: 16,
            mainAxisSpacing: 16,
          ),
          itemCount: crossAxisCount * 2,
          itemBuilder: (context, _) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: color,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const SizedBox.expand(),
                ),
              ),
              const SizedBox(height: 8),
              FractionallySizedBox(
                widthFactor: 0.8,
                child: Container(height: 12, color: color),
              ),
              const SizedBox(height: 6),
              FractionallySizedBox(
                widthFactor: 0.5,
                child: Container(height: 10, color: color),
              ),
            ],
          ),
        );
      },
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

/// One row of the shelf shown as a list beside an open book.
class _BookListTile extends StatelessWidget {
  const _BookListTile({
    required this.book,
    required this.cachedCoverUrl,
    required this.onTap,
    required this.selected,
  });

  /// Row height, padding included (fixed, so ↑/↓ can scroll precisely).
  static const extent = 92.0;

  final Book book;
  final String? cachedCoverUrl;
  final VoidCallback onTap;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final bookmark = book.currentBookmark;
    final progress = book.progressFraction;
    final status = bookmark != null
        ? (book.totalPages != null
              ? 'Page ${bookmark.pageNumber} of ${book.totalPages}'
              : 'Page ${bookmark.pageNumber}')
        : book.status == ReadingStatus.finished
        ? 'Finished'
        : book.totalPages != null
        ? '${book.totalPages} pages'
        : null;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Material(
        key: Key('book_card_${book.id}'),
        color: selected ? scheme.secondaryContainer : Colors.transparent,
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            child: Row(
              children: [
                AspectRatio(
                  aspectRatio: 2 / 3,
                  child: BookCoverArtwork(
                    title: book.title,
                    authors: book.authors,
                    primaryImageUrl: cachedCoverUrl,
                    fallbackImageUrl: book.coverUrl,
                    medium: book.medium,
                    borderRadius: 6,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        book.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      if (book.authors.isNotEmpty)
                        Text(
                          book.authors.join(', '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall,
                        ),
                      if (status != null) ...[
                        const SizedBox(height: 4),
                        Row(
                          children: [
                            Text(
                              status,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: bookmark != null
                                    ? scheme.primary
                                    : book.status == ReadingStatus.finished
                                    ? Colors.green.shade700
                                    : null,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            if (progress != null) ...[
                              const SizedBox(width: 8),
                              Expanded(
                                child: LinearProgressIndicator(
                                  value: progress,
                                  borderRadius: BorderRadius.circular(4),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
                if (book.hasVirtualCopy)
                  Padding(
                    padding: const EdgeInsets.only(left: 6),
                    child: Tooltip(
                      message: 'Virtual copy linked',
                      child: Icon(
                        Icons.auto_awesome_rounded,
                        size: 16,
                        color: scheme.tertiary,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _BookCoverCard extends StatelessWidget {
  const _BookCoverCard({
    required this.book,
    this.focusNode,
    required this.cachedCoverUrl,
    required this.onTap,
    this.selected = false,
  });

  final Book book;
  final String? cachedCoverUrl;
  final VoidCallback onTap;
  final FocusNode? focusNode;

  /// Open beside the shelf (wide layout).
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final bookmark = book.currentBookmark;
    final progress = book.progressFraction;
    final scheme = Theme.of(context).colorScheme;

    return Card(
      key: Key('book_card_${book.id}'),
      clipBehavior: Clip.antiAlias,
      shape: selected
          ? RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(color: scheme.primary, width: 2.5),
            )
          : null,
      child: InkWell(
        focusNode: focusNode,
        onTap: onTap,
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

/// Book Buddy's own icon, beside the title in the shelf's app bar.
class _AppIcon extends StatelessWidget {
  const _AppIcon();

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      key: const Key('shelf_app_icon'),
      // The same corner radius as the macOS icon (186 of 824 units).
      borderRadius: BorderRadius.circular(28 * 186 / 824),
      child: Image.asset(
        'assets/images/app_icon.png',
        width: 28,
        height: 28,
        filterQuality: FilterQuality.medium,
        // The title beside it already says the name.
        excludeFromSemantics: true,
      ),
    );
  }
}
