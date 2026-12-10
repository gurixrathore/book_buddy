import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api_client.dart';

enum EditBookOutcome { updated, deleted }

class EditBookSheet extends ConsumerStatefulWidget {
  const EditBookSheet({super.key, required this.book});

  final Book book;

  static Future<EditBookOutcome?> show(
    BuildContext context, {
    required Book book,
  }) {
    return showModalBottomSheet<EditBookOutcome>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => EditBookSheet(book: book),
    );
  }

  @override
  ConsumerState<EditBookSheet> createState() => _EditBookSheetState();
}

class _EditBookSheetState extends ConsumerState<EditBookSheet> {
  late final TextEditingController _titleController;
  late final TextEditingController _authorsController;
  late final TextEditingController _pagesController;
  late final TextEditingController _coverUrlController;
  late BookMedium _medium;
  late ReadingStatus _status;

  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _titleController = TextEditingController(text: widget.book.title);
    _authorsController = TextEditingController(
      text: widget.book.authors.join(', '),
    );
    _pagesController = TextEditingController(
      text: widget.book.totalPages?.toString() ?? '',
    );
    _coverUrlController = TextEditingController(
      text: widget.book.coverUrl ?? '',
    );
    _medium = widget.book.medium;
    _status = widget.book.status;
  }

  @override
  void dispose() {
    _titleController.dispose();
    _authorsController.dispose();
    _pagesController.dispose();
    _coverUrlController.dispose();
    super.dispose();
  }

  Future<void> _saveChanges() async {
    final title = _titleController.text.trim();
    if (title.isEmpty) {
      setState(() => _error = 'Book title cannot be empty.');
      return;
    }

    int? totalPages;
    final pagesRaw = _pagesController.text.trim();
    if (pagesRaw.isNotEmpty) {
      totalPages = int.tryParse(pagesRaw);
      if (totalPages == null || totalPages <= 0) {
        setState(() => _error = 'Total pages must be a positive number.');
        return;
      }
    }

    final authors = _authorsController.text
        .split(',')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();

    setState(() {
      _saving = true;
      _error = null;
    });

    try {
      final api = ref.read(apiClientProvider);
      await api.updateBook(
        widget.book.id,
        UpdateBookRequest(
          title: title,
          authors: authors,
          totalPages: totalPages,
          coverUrl: _coverUrlController.text.trim().isEmpty
              ? null
              : _coverUrlController.text.trim(),
          medium: _medium,
          status: _status,
        ),
      );
      ref.invalidate(bookDetailProvider(widget.book.id));
      ref.invalidate(bookmarkHistoryProvider(widget.book.id));
      ref.invalidate(summariesProvider(widget.book.id));
      ref.invalidate(bookshelfListProvider);

      if (!mounted) return;
      Navigator.of(context).pop(EditBookOutcome.updated);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = 'Could not update the book: ${describeApiError(e)}';
      });
    }
  }

  Future<void> _confirmDelete() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Remove from Bookshelf?'),
        content: Text(
          'Remove "${widget.book.title}" and its reading checkpoints from your bookshelf?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _saving = true);
    try {
      await ref.read(apiClientProvider).deleteBook(widget.book.id);
      ref.invalidate(bookshelfListProvider);
      if (!mounted) return;
      Navigator.of(context).pop(EditBookOutcome.deleted);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = 'Could not remove the book: ${describeApiError(e)}';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;

    return Padding(
      padding: EdgeInsets.fromLTRB(20, 20, 20, 20 + bottomInset),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Edit Book Details',
                    style: Theme.of(context).textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Remove Book',
                  color: Theme.of(context).colorScheme.error,
                  onPressed: _saving ? null : _confirmDelete,
                  icon: const Icon(Icons.delete_outline_rounded),
                ),
              ],
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _titleController,
              decoration: const InputDecoration(
                labelText: 'Title',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _authorsController,
              decoration: const InputDecoration(
                labelText: 'Author(s) (comma-separated)',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _pagesController,
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              decoration: const InputDecoration(
                labelText: 'Total Pages (edition page count)',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _coverUrlController,
              decoration: const InputDecoration(
                labelText: 'Cover Image URL',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 14),
            SegmentedButton<BookMedium>(
              segments: const [
                ButtonSegment(
                  value: BookMedium.physical,
                  icon: Icon(Icons.menu_book_rounded),
                  label: Text('Physical'),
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
            DropdownButtonFormField<ReadingStatus>(
              initialValue: _status,
              decoration: const InputDecoration(
                labelText: 'Reading Status',
                border: OutlineInputBorder(),
              ),
              items: const [
                DropdownMenuItem(
                  value: ReadingStatus.toRead,
                  child: Text('On Shelf (To Read)'),
                ),
                DropdownMenuItem(
                  value: ReadingStatus.reading,
                  child: Text('Currently Reading'),
                ),
                DropdownMenuItem(
                  value: ReadingStatus.paused,
                  child: Text('Paused'),
                ),
                DropdownMenuItem(
                  value: ReadingStatus.finished,
                  child: Text('Finished'),
                ),
              ],
              onChanged: (v) {
                if (v != null) setState(() => _status = v);
              },
            ),
            if (_error != null) ...[
              const SizedBox(height: 10),
              Text(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
            const SizedBox(height: 18),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: _saving ? null : () => Navigator.of(context).pop(),
                  child: const Text('Cancel'),
                ),
                const SizedBox(width: 8),
                FilledButton.icon(
                  onPressed: _saving ? null : _saveChanges,
                  icon: const Icon(Icons.save_rounded),
                  label: const Text('Save Changes'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
