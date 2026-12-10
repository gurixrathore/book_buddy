import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api_client.dart';
import '../bookshelf/widgets/book_cover_artwork.dart';

class ConfirmAddBookSheet extends ConsumerStatefulWidget {
  const ConfirmAddBookSheet({
    super.key,
    required this.discovered,
    this.existingShelfBook,
  });

  final DiscoveredBook discovered;
  final Book? existingShelfBook;

  static Future<Book?> show(
    BuildContext context, {
    required DiscoveredBook discovered,
    Book? existingShelfBook,
  }) {
    return showModalBottomSheet<Book>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => ConfirmAddBookSheet(
        discovered: discovered,
        existingShelfBook: existingShelfBook,
      ),
    );
  }

  @override
  ConsumerState<ConfirmAddBookSheet> createState() =>
      _ConfirmAddBookSheetState();
}

class _ConfirmAddBookSheetState extends ConsumerState<ConfirmAddBookSheet> {
  late final TextEditingController _pagesController;
  BookMedium _medium = BookMedium.physical;
  ReadingStatus _status = ReadingStatus.toRead;
  bool _submitting = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _pagesController = TextEditingController(
      text: widget.discovered.totalPages?.toString() ?? '',
    );
  }

  @override
  void dispose() {
    _pagesController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final pagesText = _pagesController.text.trim();
    int? totalPages;
    if (pagesText.isNotEmpty) {
      totalPages = int.tryParse(pagesText);
      if (totalPages == null || totalPages <= 0) {
        setState(() => _error = 'Enter a valid positive total page count.');
        return;
      }
    }

    setState(() {
      _submitting = true;
      _error = null;
    });

    try {
      final api = ref.read(apiClientProvider);
      final created = await api.createBook(
        CreateBookRequest(
          title: widget.discovered.title,
          subtitle: widget.discovered.subtitle,
          authors: widget.discovered.authors,
          description: widget.discovered.description,
          googleBooksId: widget.discovered.googleBooksId,
          isbn13: widget.discovered.isbn13,
          isbn10: widget.discovered.isbn10,
          coverUrl: widget.discovered.coverUrl,
          totalPages: totalPages,
          medium: _medium,
          status: _status,
        ),
      );
      ref.invalidate(bookshelfListProvider);
      if (!mounted) return;
      Navigator.of(context).pop(created);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _error = 'Could not add the book: ${describeApiError(e)}';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final d = widget.discovered;
    final existing = widget.existingShelfBook;
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;

    return Padding(
      padding: EdgeInsets.fromLTRB(20, 20, 20, 20 + bottomInset),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (existing != null) ...[
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.tertiaryContainer,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.bookmark_added_rounded,
                      color: Theme.of(context).colorScheme.onTertiaryContainer,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Already on your shelf ("${existing.title}").',
                        style: TextStyle(
                          color: Theme.of(
                            context,
                          ).colorScheme.onTertiaryContainer,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: () => Navigator.of(context).pop(existing),
                      child: const Text('Open'),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
            ],
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 84,
                  height: 126,
                  child: BookCoverArtwork(
                    title: d.title,
                    authors: d.authors,
                    primaryImageUrl: d.coverUrl,
                    medium: _medium,
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        d.title,
                        style: Theme.of(context).textTheme.titleMedium
                            ?.copyWith(fontWeight: FontWeight.w700),
                      ),
                      if (d.subtitle != null && d.subtitle!.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(
                          d.subtitle!,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                      if (d.authors.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        Text(
                          d.authors.join(', '),
                          style: Theme.of(context).textTheme.bodyMedium
                              ?.copyWith(fontWeight: FontWeight.w500),
                        ),
                      ],
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        children: [
                          if (d.isbn13 != null)
                            Chip(
                              visualDensity: VisualDensity.compact,
                              label: Text('ISBN ${d.isbn13}'),
                            ),
                          if (d.publishedDate != null)
                            Chip(
                              visualDensity: VisualDensity.compact,
                              label: Text(d.publishedDate!),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 18),
            TextField(
              controller: _pagesController,
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              decoration: const InputDecoration(
                labelText: 'Total Pages (adjust to match your edition)',
                hintText: 'e.g. 352',
                border: OutlineInputBorder(),
                prefixIcon: Icon(Icons.auto_stories_outlined),
              ),
            ),
            const SizedBox(height: 14),
            Text(
              'Format',
              style: Theme.of(context).textTheme.labelLarge,
            ),
            const SizedBox(height: 6),
            SizedBox(
              width: double.infinity,
              child: SegmentedButton<BookMedium>(
                segments: const [
                  ButtonSegment(
                    value: BookMedium.physical,
                    icon: Icon(Icons.menu_book_rounded),
                    label: Text('Physical Book'),
                  ),
                  ButtonSegment(
                    value: BookMedium.ebook,
                    icon: Icon(Icons.tablet_mac_rounded),
                    label: Text('Ebook'),
                  ),
                ],
                selected: {_medium},
                onSelectionChanged: (s) => setState(() => _medium = s.first),
              ),
            ),
            const SizedBox(height: 14),
            Text(
              'Shelf Placement',
              style: Theme.of(context).textTheme.labelLarge,
            ),
            const SizedBox(height: 6),
            SizedBox(
              width: double.infinity,
              child: SegmentedButton<ReadingStatus>(
                segments: const [
                  ButtonSegment(
                    value: ReadingStatus.toRead,
                    icon: Icon(Icons.shelves),
                    label: Text('On Shelf'),
                  ),
                  ButtonSegment(
                    value: ReadingStatus.reading,
                    icon: Icon(Icons.play_arrow_rounded),
                    label: Text('Reading Now'),
                  ),
                ],
                selected: {_status},
                onSelectionChanged: (s) => setState(() => _status = s.first),
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
            const SizedBox(height: 20),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: _submitting
                      ? null
                      : () => Navigator.of(context).pop(),
                  child: const Text('Cancel'),
                ),
                const SizedBox(width: 8),
                FilledButton.icon(
                  onPressed: _submitting ? null : _submit,
                  icon: _submitting
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.add_rounded),
                  label: Text(
                    existing != null ? 'Add Another Copy' : 'Add to Bookshelf',
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
