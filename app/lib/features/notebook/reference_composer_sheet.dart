import 'dart:async';

import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api_client.dart';
import 'annotation_style.dart';

/// Links a highlight/note (or the whole book) to another shelf book, an
/// external book, or a web source.
class ReferenceComposerSheet extends ConsumerStatefulWidget {
  const ReferenceComposerSheet({
    super.key,
    required this.sourceBookId,
    this.sourceAnnotation,
  });

  final String sourceBookId;
  final Annotation? sourceAnnotation;

  static Future<ReferenceLink?> show(
    BuildContext context, {
    required String sourceBookId,
    Annotation? sourceAnnotation,
  }) {
    return showModalBottomSheet<ReferenceLink>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (_) => ReferenceComposerSheet(
        sourceBookId: sourceBookId,
        sourceAnnotation: sourceAnnotation,
      ),
    );
  }

  @override
  ConsumerState<ReferenceComposerSheet> createState() =>
      _ReferenceComposerSheetState();
}

class _ReferenceComposerSheetState
    extends ConsumerState<ReferenceComposerSheet> {
  ReferenceType _type = ReferenceType.shelfBook;
  ReferenceRelation _relation = ReferenceRelation.related;

  // Shelf book
  String? _targetBookId;
  String? _targetAnnotationId;
  final _targetPage = TextEditingController();

  // External book
  final _catalogQuery = TextEditingController();
  Timer? _debounce;
  int _searchGeneration = 0;
  bool _searching = false;
  List<DiscoveredBook> _catalogResults = const [];
  DiscoveredBook? _pickedBook;
  final _extTitle = TextEditingController();
  final _extAuthors = TextEditingController();
  final _locator = TextEditingController();

  // Web source
  final _url = TextEditingController();
  final _sourceTitle = TextEditingController();

  final _note = TextEditingController();
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _debounce?.cancel();
    for (final c in [
      _targetPage,
      _catalogQuery,
      _extTitle,
      _extAuthors,
      _locator,
      _url,
      _sourceTitle,
      _note,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  void _onCatalogQueryChanged(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 450), () async {
      final q = value.trim();
      if (q.length < 3) {
        setState(() => _catalogResults = const []);
        return;
      }
      final generation = ++_searchGeneration;
      setState(() => _searching = true);
      try {
        final results = await ref.read(apiClientProvider).searchCatalog(q);
        if (!mounted || generation != _searchGeneration) return;
        setState(() {
          _catalogResults = results.take(6).toList();
          _searching = false;
        });
      } catch (_) {
        if (!mounted || generation != _searchGeneration) return;
        setState(() => _searching = false);
      }
    });
  }

  void _pickCatalogBook(DiscoveredBook b) {
    setState(() {
      _pickedBook = b;
      _extTitle.text = b.title;
      _extAuthors.text = b.authors.join('; ');
      _catalogResults = const [];
      _catalogQuery.clear();
    });
  }

  String? _clean(TextEditingController c) {
    final t = c.text.trim();
    return t.isEmpty ? null : t;
  }

  Future<void> _save() async {
    String? error;
    switch (_type) {
      case ReferenceType.shelfBook:
        if (_targetBookId == null) error = 'Pick a book from your shelf.';
      case ReferenceType.externalBook:
        if (_clean(_extTitle) == null) error = 'Search for the book or type its title.';
      case ReferenceType.externalSource:
        final url = _clean(_url);
        if (url == null && _clean(_sourceTitle) == null) {
          error = 'Add a link or a title.';
        } else if (url != null) {
          final uri = Uri.tryParse(url);
          if (uri == null || !(uri.isScheme('http') || uri.isScheme('https'))) {
            error = 'Links must start with http:// or https://';
          }
        }
    }
    final pageText = _targetPage.text.trim();
    if (_type == ReferenceType.shelfBook &&
        pageText.isNotEmpty &&
        int.tryParse(pageText) == null) {
      error = 'Page must be a number.';
    }
    if (error != null) {
      setState(() => _error = error);
      return;
    }

    setState(() {
      _saving = true;
      _error = null;
    });
    final picked = _pickedBook;
    final request = CreateReferenceRequest(
      sourceBookId: widget.sourceBookId,
      sourceAnnotationId: widget.sourceAnnotation?.id,
      refType: _type,
      relationLabel: _relation,
      targetBookId: _type == ReferenceType.shelfBook ? _targetBookId : null,
      targetAnnotationId: _type == ReferenceType.shelfBook
          ? _targetAnnotationId
          : null,
      targetPageNumber: _type == ReferenceType.shelfBook && pageText.isNotEmpty
          ? int.parse(pageText)
          : null,
      citationLocator: _type == ReferenceType.externalBook ? _clean(_locator) : null,
      externalTitle: switch (_type) {
        ReferenceType.externalBook => _clean(_extTitle),
        ReferenceType.externalSource => _clean(_sourceTitle),
        ReferenceType.shelfBook => null,
      },
      externalAuthors: _type == ReferenceType.externalBook ? _clean(_extAuthors) : null,
      externalIsbn: _type == ReferenceType.externalBook
          ? (picked?.isbn13 ?? picked?.isbn10)
          : null,
      externalGoogleBooksId: _type == ReferenceType.externalBook
          ? picked?.googleBooksId
          : null,
      externalUrl: _type == ReferenceType.externalSource ? _clean(_url) : null,
      note: _clean(_note),
    );

    try {
      final link = await ref.read(apiClientProvider).createReference(request);
      invalidateNotebook(ref, widget.sourceBookId, otherBookId: link.targetBookId);
      if (mounted) Navigator.of(context).pop(link);
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = describeApiError(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final source = widget.sourceAnnotation;

    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              source == null ? 'Link this book' : 'Link this passage',
              style: theme.textTheme.titleLarge,
            ),
            if (source != null) ...[
              const SizedBox(height: 6),
              Text(
                source.highlightedText ?? source.noteText ?? '',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(fontStyle: FontStyle.italic),
              ),
            ],
            const SizedBox(height: 14),
            SegmentedButton<ReferenceType>(
              key: const Key('reference_type'),
              segments: const [
                ButtonSegment(
                  value: ReferenceType.shelfBook,
                  icon: Icon(Icons.menu_book_rounded),
                  label: Text('My shelf'),
                ),
                ButtonSegment(
                  value: ReferenceType.externalBook,
                  icon: Icon(Icons.library_add_outlined),
                  label: Text('Other book'),
                ),
                ButtonSegment(
                  value: ReferenceType.externalSource,
                  icon: Icon(Icons.link_rounded),
                  label: Text('Web'),
                ),
              ],
              selected: {_type},
              showSelectedIcon: false,
              onSelectionChanged: (s) => setState(() {
                _type = s.first;
                _error = null;
              }),
            ),
            const SizedBox(height: 16),
            ...switch (_type) {
              ReferenceType.shelfBook => _shelfFields(),
              ReferenceType.externalBook => _externalBookFields(),
              ReferenceType.externalSource => _webFields(),
            },
            const SizedBox(height: 14),
            Text('How it connects', style: theme.textTheme.labelLarge),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final r in ReferenceRelation.values)
                  ChoiceChip(
                    key: Key('relation_${r.wireValue}'),
                    label: Text(relationLabel(r)),
                    selected: r == _relation,
                    onSelected: (_) => setState(() => _relation = r),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            TextField(
              key: const Key('reference_note'),
              controller: _note,
              minLines: 1,
              maxLines: 4,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(
                labelText: 'Why it’s connected (optional)',
                border: OutlineInputBorder(),
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 10),
              Text(
                _error!,
                key: const Key('reference_error'),
                style: TextStyle(color: theme.colorScheme.error),
              ),
            ],
            const SizedBox(height: 16),
            FilledButton.icon(
              key: const Key('reference_save'),
              onPressed: _saving ? null : _save,
              icon: _saving
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.add_link_rounded),
              label: const Text('Add link'),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _shelfFields() {
    final booksAsync = ref.watch(bookshelfListProvider(const BookshelfQuery()));
    final books = (booksAsync.valueOrNull ?? const <Book>[])
        .where((b) => b.id != widget.sourceBookId || widget.sourceAnnotation != null)
        .toList();
    final targetAnnotations = _targetBookId == null
        ? const <Annotation>[]
        : (ref.watch(annotationsProvider(_targetBookId!)).valueOrNull ??
              const <Annotation>[]);

    return [
      if (booksAsync.isLoading)
        const LinearProgressIndicator()
      else
        DropdownButtonFormField<String>(
          key: const Key('reference_target_book'),
          initialValue: _targetBookId,
          isExpanded: true,
          decoration: const InputDecoration(
            labelText: 'Book on your shelf',
            border: OutlineInputBorder(),
          ),
          items: [
            for (final b in books)
              DropdownMenuItem(
                value: b.id,
                child: Text(b.title, overflow: TextOverflow.ellipsis),
              ),
          ],
          onChanged: (id) => setState(() {
            _targetBookId = id;
            _targetAnnotationId = null;
          }),
        ),
      const SizedBox(height: 12),
      TextField(
        key: const Key('reference_target_page'),
        controller: _targetPage,
        keyboardType: TextInputType.number,
        decoration: const InputDecoration(
          labelText: 'Page in that book (optional)',
          border: OutlineInputBorder(),
        ),
      ),
      if (targetAnnotations.isNotEmpty) ...[
        const SizedBox(height: 12),
        DropdownButtonFormField<String?>(
          key: const Key('reference_target_annotation'),
          initialValue: _targetAnnotationId,
          isExpanded: true,
          decoration: const InputDecoration(
            labelText: 'A specific highlight or note (optional)',
            border: OutlineInputBorder(),
          ),
          items: [
            const DropdownMenuItem<String?>(value: null, child: Text('None')),
            for (final a in targetAnnotations.where((a) => a.parentAnnotationId == null))
              DropdownMenuItem<String?>(
                value: a.id,
                child: Text(
                  a.highlightedText ?? a.noteText ?? '',
                  overflow: TextOverflow.ellipsis,
                ),
              ),
          ],
          onChanged: (id) => setState(() => _targetAnnotationId = id),
        ),
      ],
    ];
  }

  List<Widget> _externalBookFields() {
    return [
      TextField(
        key: const Key('reference_catalog_search'),
        controller: _catalogQuery,
        onChanged: _onCatalogQueryChanged,
        decoration: InputDecoration(
          labelText: 'Search books',
          prefixIcon: const Icon(Icons.search_rounded),
          suffixIcon: _searching
              ? const Padding(
                  padding: EdgeInsets.all(14),
                  child: SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                )
              : null,
          border: const OutlineInputBorder(),
        ),
      ),
      for (final b in _catalogResults)
        ListTile(
          contentPadding: EdgeInsets.zero,
          dense: true,
          leading: const Icon(Icons.menu_book_outlined),
          title: Text(b.title, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: b.authors.isEmpty
              ? null
              : Text(b.authors.join(', '), maxLines: 1, overflow: TextOverflow.ellipsis),
          onTap: () => _pickCatalogBook(b),
        ),
      const SizedBox(height: 12),
      TextField(
        key: const Key('reference_ext_title'),
        controller: _extTitle,
        decoration: const InputDecoration(
          labelText: 'Title',
          border: OutlineInputBorder(),
        ),
      ),
      const SizedBox(height: 12),
      TextField(
        controller: _extAuthors,
        decoration: const InputDecoration(
          labelText: 'Author(s)',
          border: OutlineInputBorder(),
        ),
      ),
      const SizedBox(height: 12),
      TextField(
        controller: _locator,
        decoration: const InputDecoration(
          labelText: 'Page / chapter cited (optional)',
          border: OutlineInputBorder(),
        ),
      ),
    ];
  }

  List<Widget> _webFields() {
    return [
      TextField(
        key: const Key('reference_url'),
        controller: _url,
        keyboardType: TextInputType.url,
        autocorrect: false,
        decoration: const InputDecoration(
          labelText: 'Link',
          hintText: 'https://',
          border: OutlineInputBorder(),
        ),
      ),
      const SizedBox(height: 12),
      TextField(
        key: const Key('reference_source_title'),
        controller: _sourceTitle,
        decoration: const InputDecoration(
          labelText: 'Title (optional)',
          border: OutlineInputBorder(),
        ),
      ),
    ];
  }
}
