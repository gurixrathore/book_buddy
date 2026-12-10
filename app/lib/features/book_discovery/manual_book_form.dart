import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api_client.dart';

class ManualBookForm extends ConsumerStatefulWidget {
  const ManualBookForm({
    super.key,
    required this.onBookAdded,
    this.initialIsbn,
  });

  final ValueChanged<Book> onBookAdded;
  final String? initialIsbn;

  @override
  ConsumerState<ManualBookForm> createState() => _ManualBookFormState();
}

class _ManualBookFormState extends ConsumerState<ManualBookForm> {
  final _formKey = GlobalKey<FormState>();
  final _titleController = TextEditingController();
  final _subtitleController = TextEditingController();
  final _authorsController = TextEditingController();
  late final TextEditingController _isbnController;
  final _pagesController = TextEditingController();
  final _coverUrlController = TextEditingController();
  final _descriptionController = TextEditingController();

  BookMedium _medium = BookMedium.physical;
  ReadingStatus _status = ReadingStatus.toRead;
  bool _submitting = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _isbnController = TextEditingController(text: widget.initialIsbn ?? '');
  }

  @override
  void didUpdateWidget(covariant ManualBookForm oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialIsbn != null &&
        widget.initialIsbn != oldWidget.initialIsbn &&
        widget.initialIsbn!.isNotEmpty) {
      _isbnController.text = widget.initialIsbn!;
    }
  }

  @override
  void dispose() {
    _titleController.dispose();
    _subtitleController.dispose();
    _authorsController.dispose();
    _isbnController.dispose();
    _pagesController.dispose();
    _coverUrlController.dispose();
    _descriptionController.dispose();
    super.dispose();
  }

  Future<void> _saveManualBook() async {
    if (!_formKey.currentState!.validate()) return;

    final rawIsbn = _isbnController.text.trim();
    String? isbn13;
    String? isbn10;
    if (rawIsbn.isNotEmpty) {
      final clean = IsbnUtils.normalize(rawIsbn);
      if (IsbnUtils.isValidIsbn13(clean)) {
        isbn13 = clean;
      } else if (IsbnUtils.isValidIsbn10(clean)) {
        isbn10 = clean;
        isbn13 = IsbnUtils.toIsbn13(clean);
      }
    }

    final pagesText = _pagesController.text.trim();
    final totalPages = pagesText.isNotEmpty ? int.tryParse(pagesText) : null;

    final authors = _authorsController.text
        .split(',')
        .map((a) => a.trim())
        .where((a) => a.isNotEmpty)
        .toList();

    setState(() {
      _submitting = true;
      _error = null;
    });

    try {
      final api = ref.read(apiClientProvider);
      final created = await api.createBook(
        CreateBookRequest(
          title: _titleController.text.trim(),
          subtitle: _nonEmpty(_subtitleController.text),
          authors: authors,
          isbn13: isbn13,
          isbn10: isbn10,
          totalPages: totalPages,
          coverUrl: _nonEmpty(_coverUrlController.text),
          description: _nonEmpty(_descriptionController.text),
          medium: _medium,
          status: _status,
        ),
      );
      ref.invalidate(bookshelfListProvider);
      if (!mounted) return;
      widget.onBookAdded(created);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _error = 'Could not save book: ${describeApiError(e)}';
      });
    }
  }

  static String? _nonEmpty(String value) {
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  @override
  Widget build(BuildContext context) {
    return Form(
      key: _formKey,
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          TextFormField(
            key: const Key('manual_title_field'),
            controller: _titleController,
            decoration: const InputDecoration(
              labelText: 'Book Title *',
              border: OutlineInputBorder(),
            ),
            validator: (v) =>
                (v == null || v.trim().isEmpty) ? 'Title is required' : null,
          ),
          const SizedBox(height: 12),
          TextFormField(
            controller: _subtitleController,
            decoration: const InputDecoration(
              labelText: 'Subtitle (optional)',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          TextFormField(
            key: const Key('manual_authors_field'),
            controller: _authorsController,
            decoration: const InputDecoration(
              labelText: 'Author(s) (comma-separated)',
              hintText: 'e.g. Frank Herbert',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: TextFormField(
                  key: const Key('manual_isbn_field'),
                  controller: _isbnController,
                  decoration: const InputDecoration(
                    labelText: 'ISBN (optional)',
                    border: OutlineInputBorder(),
                  ),
                  validator: (v) {
                    final trimmed = v?.trim() ?? '';
                    if (trimmed.isEmpty) return null;
                    return IsbnUtils.isValidIsbn(trimmed)
                        ? null
                        : 'Invalid ISBN check digit';
                  },
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: TextFormField(
                  key: const Key('manual_pages_field'),
                  controller: _pagesController,
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  decoration: const InputDecoration(
                    labelText: 'Total Pages',
                    border: OutlineInputBorder(),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          TextFormField(
            controller: _coverUrlController,
            decoration: const InputDecoration(
              labelText: 'Cover Image URL (optional)',
              hintText: 'https://...',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 14),
          SegmentedButton<BookMedium>(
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
          const SizedBox(height: 12),
          SegmentedButton<ReadingStatus>(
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
          const SizedBox(height: 12),
          TextFormField(
            controller: _descriptionController,
            maxLines: 3,
            decoration: const InputDecoration(
              labelText: 'Synopsis / Notes (optional)',
              border: OutlineInputBorder(),
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ],
          const SizedBox(height: 18),
          FilledButton.icon(
            key: const Key('manual_save_button'),
            onPressed: _submitting ? null : _saveManualBook,
            icon: const Icon(Icons.check_rounded),
            label: const Text('Save to Bookshelf'),
          ),
        ],
      ),
    );
  }
}
