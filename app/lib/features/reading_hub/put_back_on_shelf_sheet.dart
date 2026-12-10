import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api_client.dart';

class PutBackOnShelfSheet extends ConsumerStatefulWidget {
  const PutBackOnShelfSheet({
    super.key,
    required this.book,
  });

  final Book book;

  static Future<Bookmark?> show(BuildContext context, {required Book book}) {
    return showModalBottomSheet<Bookmark>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => PutBackOnShelfSheet(book: book),
    );
  }

  @override
  ConsumerState<PutBackOnShelfSheet> createState() =>
      _PutBackOnShelfSheetState();
}

class _PutBackOnShelfSheetState extends ConsumerState<PutBackOnShelfSheet> {
  late final TextEditingController _pageController;
  final TextEditingController _noteController = TextEditingController();
  final TextEditingController _snippetController = TextEditingController();

  late int _currentPageInput;
  bool _markFinished = false;
  bool _showAnchorField = false;
  bool _saving = false;
  String? _error;

  int get _previousPage => widget.book.currentBookmark?.pageNumber ?? 0;

  @override
  void initState() {
    super.initState();
    _currentPageInput = _previousPage;
    _pageController = TextEditingController(
      text: _currentPageInput > 0 ? '$_currentPageInput' : '',
    );
    _markFinished = widget.book.status == ReadingStatus.finished;
  }

  @override
  void dispose() {
    _pageController.dispose();
    _noteController.dispose();
    _snippetController.dispose();
    super.dispose();
  }

  void _setPage(int nextPage) {
    final maxPages = widget.book.totalPages;
    var clamped = nextPage < 0 ? 0 : nextPage;
    if (maxPages != null && maxPages > 0 && clamped > maxPages) {
      clamped = maxPages;
    }
    setState(() {
      _currentPageInput = clamped;
      _pageController.text = '$clamped';
      _pageController.selection = TextSelection.collapsed(
        offset: _pageController.text.length,
      );
      if (maxPages != null && clamped >= maxPages) {
        _markFinished = true;
      }
      _error = null;
    });
  }

  void _onPageTextChanged(String text) {
    final parsed = int.tryParse(text.trim());
    setState(() {
      _currentPageInput = parsed ?? 0;
      if (widget.book.totalPages != null &&
          parsed != null &&
          parsed >= widget.book.totalPages!) {
        _markFinished = true;
      }
      _error = null;
    });
  }

  Future<void> _saveBookmark() async {
    final parsed = int.tryParse(_pageController.text.trim());
    if (parsed == null || parsed < 0) {
      setState(() => _error = 'Please enter the page number you stopped on.');
      return;
    }
    final maxPages = widget.book.totalPages;
    if (maxPages != null && parsed > maxPages) {
      setState(
        () => _error =
            'Page $parsed exceeds this edition’s $maxPages total pages.',
      );
      return;
    }

    setState(() {
      _saving = true;
      _error = null;
    });

    try {
      final api = ref.read(apiClientProvider);
      final noteText = _noteController.text.trim();
      final snippetText = _snippetController.text.trim();
      final saved = await api.saveBookmark(
        widget.book.id,
        CreateBookmarkRequest(
          pageNumber: parsed,
          note: noteText.isEmpty ? null : noteText,
          anchorSnippet: snippetText.isEmpty ? null : snippetText,
          markFinished: _markFinished,
          shelve: true,
        ),
      );
      ref.invalidate(bookDetailProvider(widget.book.id));
      ref.invalidate(bookmarkHistoryProvider(widget.book.id));
      ref.invalidate(summariesProvider(widget.book.id));
      ref.invalidate(bookshelfListProvider);
      ref.invalidate(virtualCopyProvider(widget.book.id));
      ref.invalidate(chapterSliceProvider);

      if (!mounted) return;
      HapticFeedback.lightImpact();
      Navigator.of(context).pop(saved);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = 'Could not save bookmark: ${describeApiError(e)}';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final totalPages = widget.book.totalPages;
    final delta = _currentPageInput - _previousPage;
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    final scheme = Theme.of(context).colorScheme;

    return Padding(
      padding: EdgeInsets.fromLTRB(20, 20, 20, 20 + bottomInset),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.bookmark_add_rounded, color: scheme.primary),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Bookmark and Shelve',
                    style: Theme.of(context).textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                if (_previousPage > 0)
                  Chip(
                    visualDensity: VisualDensity.compact,
                    label: Text('Was p. $_previousPage'),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              'Save your stopping page in "${widget.book.title}" before shelving it.',
              style: Theme.of(context).textTheme.bodyMedium,
            ),
            const SizedBox(height: 18),
            Row(
              children: [
                IconButton.filledTonal(
                  tooltip: 'Previous page',
                  onPressed: _currentPageInput > 0
                      ? () => _setPage(_currentPageInput - 1)
                      : null,
                  icon: const Icon(Icons.remove_rounded),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextField(
                    key: const Key('bookmark_page_input'),
                    controller: _pageController,
                    keyboardType: TextInputType.number,
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                    onChanged: _onPageTextChanged,
                    decoration: InputDecoration(
                      labelText: totalPages != null
                          ? 'Stopped on Page (of $totalPages)'
                          : 'Stopped on Page',
                      border: const OutlineInputBorder(),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                IconButton.filledTonal(
                  tooltip: 'Next page',
                  onPressed:
                      (totalPages == null || _currentPageInput < totalPages)
                      ? () => _setPage(_currentPageInput + 1)
                      : null,
                  icon: const Icon(Icons.add_rounded),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                for (final step in const [5, 10, 25, 50])
                  ActionChip(
                    label: Text('+$step p.'),
                    onPressed: () => _setPage(_currentPageInput + step),
                  ),
                if (delta > 0)
                  Padding(
                    padding: const EdgeInsets.only(left: 4),
                    child: Text(
                      '+$delta pages this session',
                      style: Theme.of(context).textTheme.labelMedium?.copyWith(
                        color: scheme.primary,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
              ],
            ),
            if (totalPages != null && totalPages > 0) ...[
              const SizedBox(height: 8),
              Slider(
                value: _currentPageInput.clamp(0, totalPages).toDouble(),
                min: 0,
                max: totalPages.toDouble(),
                divisions: totalPages > 1 ? totalPages : 1,
                label: 'Page $_currentPageInput',
                onChanged: (v) => _setPage(v.round()),
              ),
            ],
            const SizedBox(height: 8),
            TextField(
              key: const Key('bookmark_note_input'),
              controller: _noteController,
              maxLines: 2,
              decoration: const InputDecoration(
                labelText: 'Quick Note or Thought (optional)',
                hintText: 'e.g. Right before the banquet chapter...',
                border: OutlineInputBorder(),
                prefixIcon: Icon(Icons.sticky_note_2_outlined),
              ),
            ),
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () =>
                    setState(() => _showAnchorField = !_showAnchorField),
                icon: Icon(
                  _showAnchorField
                      ? Icons.expand_less_rounded
                      : Icons.expand_more_rounded,
                  size: 18,
                ),
                label: const Text('Optional: Add last phrase read (for virtual copy alignment)'),
              ),
            ),
            if (_showAnchorField) ...[
              const SizedBox(height: 4),
              TextField(
                controller: _snippetController,
                decoration: const InputDecoration(
                  labelText: 'Last 4–10 words read on this page',
                  hintText: 'Pinpoints your exact paragraph in a linked ebook',
                  border: OutlineInputBorder(),
                  prefixIcon: Icon(Icons.format_quote_rounded),
                ),
              ),
            ],
            const SizedBox(height: 6),
            SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              title: const Text('Finished this book'),
              subtitle: const Text('Move book to your Finished shelf'),
              value: _markFinished,
              onChanged: (v) => setState(() {
                _markFinished = v;
                if (v && totalPages != null && _currentPageInput == 0) {
                  _setPage(totalPages);
                }
              }),
            ),
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(
                _error!,
                style: TextStyle(color: scheme.error),
              ),
            ],
            const SizedBox(height: 16),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: _saving ? null : () => Navigator.of(context).pop(),
                  child: const Text('Cancel'),
                ),
                const SizedBox(width: 8),
                FilledButton.icon(
                  key: const Key('save_bookmark_submit'),
                  onPressed: _saving ? null : _saveBookmark,
                  icon: _saving
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.bookmark_added_rounded),
                  label: const Text('Bookmark and Shelve'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
