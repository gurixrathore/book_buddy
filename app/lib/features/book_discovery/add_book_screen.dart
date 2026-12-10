import 'dart:async';

import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/api_client.dart';
import '../../core/selected_book.dart';
import '../bookshelf/widgets/book_cover_artwork.dart';
import 'confirm_add_book_sheet.dart';
import 'isbn_scanner_tab.dart';
import 'manual_book_form.dart';

class AddBookScreen extends ConsumerStatefulWidget {
  const AddBookScreen({
    super.key,
    this.initialTab = 0,
    this.enableLiveCamera = true,
  });

  final int initialTab;
  final bool enableLiveCamera;

  @override
  ConsumerState<AddBookScreen> createState() => _AddBookScreenState();
}

class _AddBookScreenState extends ConsumerState<AddBookScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;
  final TextEditingController _searchController = TextEditingController();
  Timer? _debounce;

  /// Incremented for every search; replies for older searches are ignored so
  /// a slow earlier query can't overwrite results for what's typed now.
  int _searchGeneration = 0;

  bool _searching = false;
  String? _searchError;
  List<DiscoveredBook> _results = const [];
  String? _prefilledManualIsbn;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(
      length: 3,
      vsync: this,
      initialIndex: widget.initialTab.clamp(0, 2),
    );
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchController.dispose();
    _tabController.dispose();
    super.dispose();
  }

  void _onQueryChanged(String value) {
    _debounce?.cancel();
    if (value.trim().length < 2) {
      _searchGeneration++; // drop any in-flight reply
      setState(() {
        _results = const [];
        _searchError = null;
        _searching = false;
      });
      return;
    }
    _debounce = Timer(
      const Duration(milliseconds: 350),
      () => _performSearch(value),
    );
  }

  Future<void> _performSearch(String rawQuery) async {
    final query = rawQuery.trim();
    if (query.isEmpty) return;

    final generation = ++_searchGeneration;
    setState(() {
      _searching = true;
      _searchError = null;
    });

    try {
      final api = ref.read(apiClientProvider);
      final items = await api.searchCatalog(query);
      if (!mounted || generation != _searchGeneration) return;
      setState(() {
        _searching = false;
        _results = items;
      });
    } catch (e) {
      if (!mounted || generation != _searchGeneration) return;
      setState(() {
        _searching = false;
        _searchError = 'Catalog search failed: ${describeApiError(e)}';
      });
    }
  }

  Future<void> _onSelectDiscovered(DiscoveredBook discovered) async {
    final added = await ConfirmAddBookSheet.show(
      context,
      discovered: discovered,
    );
    if (added != null && mounted) {
      _handleBookAdded(added);
    }
  }

  void _handleBookAdded(Book book) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Added "${book.title}" to your bookshelf.')),
    );
    if (book.status == ReadingStatus.reading) {
      openBookOnShelf(context, ref, book.id);
    } else if (context.canPop()) {
      context.pop(book);
    } else {
      context.go('/');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Add a Book'),
        bottom: TabBar(
          controller: _tabController,
          tabs: const [
            Tab(icon: Icon(Icons.search_rounded), text: 'Search'),
            Tab(icon: Icon(Icons.qr_code_scanner_rounded), text: 'Scan ISBN'),
            Tab(icon: Icon(Icons.edit_note_rounded), text: 'Manual'),
          ],
        ),
      ),
      body: TabBarView(
        controller: _tabController,
        children: [
          _buildCatalogSearchTab(context),
          IsbnScannerTab(
            enableLiveCamera: widget.enableLiveCamera,
            onBookAdded: _handleBookAdded,
            onFallbackToManualWithIsbn: (isbn) {
              setState(() => _prefilledManualIsbn = isbn);
              _tabController.animateTo(2);
            },
          ),
          ManualBookForm(
            initialIsbn: _prefilledManualIsbn,
            onBookAdded: _handleBookAdded,
          ),
        ],
      ),
    );
  }

  Widget _buildCatalogSearchTab(BuildContext context) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
          child: TextField(
            key: const Key('catalog_search_field'),
            controller: _searchController,
            textInputAction: TextInputAction.search,
            onChanged: _onQueryChanged,
            onSubmitted: _performSearch,
            decoration: InputDecoration(
              hintText: 'Search by book title, author, or ISBN...',
              prefixIcon: const Icon(Icons.search_rounded),
              suffixIcon: _searchController.text.isNotEmpty
                  ? IconButton(
                      icon: const Icon(Icons.clear_rounded),
                      onPressed: () {
                        _searchController.clear();
                        _onQueryChanged('');
                      },
                    )
                  : null,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
              ),
            ),
          ),
        ),
        Expanded(
          child: _searching
              ? const Center(child: CircularProgressIndicator())
              : _searchError != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(_searchError!, textAlign: TextAlign.center),
                  ),
                )
              : _results.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(32),
                    child: Text(
                      _searchController.text.trim().length < 2
                          ? 'Search Google Books & Open Library to add books in seconds.'
                          : 'No matching books found. Try another query or use Manual entry.',
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.bodyMedium,
                    ),
                  ),
                )
              : ListView.separated(
                  padding: const EdgeInsets.all(16),
                  itemCount: _results.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 10),
                  itemBuilder: (context, index) {
                    final item = _results[index];
                    return Card(
                      child: ListTile(
                        contentPadding: const EdgeInsets.all(12),
                        onTap: () => _onSelectDiscovered(item),
                        leading: SizedBox(
                          width: 48,
                          height: 72,
                          child: BookCoverArtwork(
                            title: item.title,
                            authors: item.authors,
                            primaryImageUrl: item.coverUrl,
                            borderRadius: 6,
                          ),
                        ),
                        title: Text(
                          item.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                        subtitle: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (item.authors.isNotEmpty)
                              Padding(
                                padding: const EdgeInsets.only(top: 2),
                                child: Text(
                                  item.authors.join(', '),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            const SizedBox(height: 4),
                            Wrap(
                              spacing: 8,
                              children: [
                                if (item.totalPages != null)
                                  Text(
                                    '${item.totalPages} pages',
                                    style: Theme.of(
                                      context,
                                    ).textTheme.labelSmall,
                                  ),
                                if (item.publishedDate != null)
                                  Text(
                                    item.publishedDate!,
                                    style: Theme.of(
                                      context,
                                    ).textTheme.labelSmall,
                                  ),
                              ],
                            ),
                          ],
                        ),
                        trailing: const Icon(Icons.add_circle_outline_rounded),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }
}
