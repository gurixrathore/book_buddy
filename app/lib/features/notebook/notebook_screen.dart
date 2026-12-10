import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/book_pages.dart';
import '../../core/api_client.dart';
import '../../core/widgets/error_state.dart';
import 'annotation_composer_sheet.dart';
import 'annotation_style.dart';
import 'annotation_thread_card.dart';
import 'reference_composer_sheet.dart';

/// A book's commonplace notebook: highlights, notes, links out, and
/// backlinks from other books.
class NotebookScreen extends ConsumerStatefulWidget {
  const NotebookScreen({super.key, required this.bookId});

  final String bookId;

  @override
  ConsumerState<NotebookScreen> createState() => _NotebookScreenState();
}

class _NotebookScreenState extends ConsumerState<NotebookScreen> {
  final _search = TextEditingController();
  HighlightColor? _color;
  String? _tag;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  bool _matches(Annotation a) {
    final q = _search.text.trim().toLowerCase();
    if (_color != null && a.color != _color) return false;
    if (_tag != null && !a.tags.contains(_tag)) return false;
    if (q.isEmpty) return true;
    return (a.highlightedText ?? '').toLowerCase().contains(q) ||
        (a.noteText ?? '').toLowerCase().contains(q) ||
        a.tags.any((t) => t.contains(q.replaceFirst('#', '')));
  }

  bool get _filtering =>
      _search.text.trim().isNotEmpty || _color != null || _tag != null;

  Future<void> _add() async {
    final book = ref.read(bookDetailProvider(widget.bookId)).valueOrNull;
    final page = book?.currentBookmark?.pageNumber;
    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              key: const Key('add_quote'),
              leading: const Icon(Icons.format_quote_rounded),
              title: const Text('Highlight a line from the book'),
              subtitle: const Text('Type or paste it with its page number'),
              onTap: () => Navigator.pop(ctx, 'quote'),
            ),
            ListTile(
              key: const Key('add_note'),
              leading: const Icon(Icons.edit_note_rounded),
              title: const Text('Write a note'),
              onTap: () => Navigator.pop(ctx, 'note'),
            ),
            if (book?.hasVirtualCopy ?? false)
              ListTile(
                key: const Key('add_in_text'),
                leading: const Icon(Icons.menu_book_rounded),
                title: const Text('Highlight in the virtual copy'),
                subtitle: const Text('Select text while reading a chapter'),
                onTap: () => Navigator.pop(ctx, 'text'),
              ),
            ListTile(
              key: const Key('add_book_link'),
              leading: const Icon(Icons.add_link_rounded),
              title: const Text('Link this book to…'),
              onTap: () => Navigator.pop(ctx, 'link'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || choice == null) return;
    switch (choice) {
      case 'quote':
        await AnnotationComposerSheet.show(
          context,
          bookId: widget.bookId,
          mode: NewQuoteMode(pageNumber: page),
        );
      case 'note':
        await AnnotationComposerSheet.show(
          context,
          bookId: widget.bookId,
          mode: NewNoteMode(pageNumber: page),
        );
      case 'text':
        openBookPage(context, '/books/${widget.bookId}/virtual-copy');
      case 'link':
        await ReferenceComposerSheet.show(context, sourceBookId: widget.bookId);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final book = ref.watch(bookDetailProvider(widget.bookId)).valueOrNull;
    final annotationsAsync = ref.watch(annotationsProvider(widget.bookId));
    final bookRefs =
        ref.watch(bookReferencesProvider(widget.bookId)).valueOrNull ?? const [];
    final backlinks =
        ref.watch(backlinksProvider(widget.bookId)).valueOrNull ?? const [];
    final chapters = book?.hasVirtualCopy == true
        ? ref.watch(virtualCopyProvider(widget.bookId)).valueOrNull?.chapters
        : null;
    final chapterTitles = {
      for (final c in chapters ?? const <VirtualChapter>[]) c.chapterIndex: c.title,
    };

    return Scaffold(
      appBar: AppBar(
        title: Text(book == null ? 'Notebook' : '${book.title} · Notebook'),
      ),
      floatingActionButton: FloatingActionButton.extended(
        key: const Key('notebook_add'),
        onPressed: _add,
        icon: const Icon(Icons.add_rounded),
        label: const Text('Add'),
      ),
      body: RefreshIndicator(
        onRefresh: () async {
          invalidateNotebook(ref, widget.bookId);
          await ref.read(annotationsProvider(widget.bookId).future);
        },
        child: annotationsAsync.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (e, _) => ListView(
            children: [
              ErrorState(
                title: 'Couldn’t load your notes',
                error: e,
                onRetry: () =>
                    ref.invalidate(annotationsProvider(widget.bookId)),
              ),
            ],
          ),
          data: (all) {
            final tags = {for (final a in all) ...a.tags}.toList()..sort();
            final threads = threadAnnotations(all).where((t) {
              if (!_filtering) return true;
              return _matches(t.root) || t.replies.any((r) => _matches(r.note));
            }).toList();

            return ListView(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 96),
              children: [
                TextField(
                  key: const Key('notebook_search'),
                  controller: _search,
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    hintText: 'Search this notebook',
                    prefixIcon: const Icon(Icons.search_rounded),
                    suffixIcon: _search.text.isEmpty
                        ? null
                        : IconButton(
                            icon: const Icon(Icons.clear_rounded),
                            onPressed: () => setState(_search.clear),
                          ),
                    border: const OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                if (all.isNotEmpty)
                  SizedBox(
                    height: 48,
                    child: ListView(
                      scrollDirection: Axis.horizontal,
                      children: [
                        for (final c in HighlightColor.values)
                          Padding(
                            padding: const EdgeInsets.only(right: 6, top: 6),
                            child: FilterChip(
                              key: Key('filter_color_${c.wireValue}'),
                              avatar: CircleAvatar(
                                backgroundColor: highlightSwatch(
                                  c,
                                  dark: theme.brightness == Brightness.dark,
                                ),
                              ),
                              label: Text(highlightColorLabel(c)),
                              selected: _color == c,
                              onSelected: (on) => setState(() => _color = on ? c : null),
                            ),
                          ),
                        for (final t in tags)
                          Padding(
                            padding: const EdgeInsets.only(right: 6, top: 6),
                            child: FilterChip(
                              key: Key('filter_tag_$t'),
                              label: Text('#$t'),
                              selected: _tag == t,
                              onSelected: (on) => setState(() => _tag = on ? t : null),
                            ),
                          ),
                      ],
                    ),
                  ),
                const SizedBox(height: 4),
                if (all.isEmpty)
                  const _EmptyNotebook()
                else if (threads.isEmpty)
                  const Padding(
                    padding: EdgeInsets.all(24),
                    child: Text('Nothing matches.', textAlign: TextAlign.center),
                  ),
                for (final t in threads)
                  AnnotationThreadCard(
                    bookId: widget.bookId,
                    root: t.root,
                    replies: t.replies,
                    chapterTitles: chapterTitles,
                  ),
                if (bookRefs.isNotEmpty && !_filtering) ...[
                  _SectionHeader('Links from this book'),
                  for (final link in bookRefs)
                    ReferenceTile(link: link, sourceBookId: widget.bookId),
                ],
                if (backlinks.isNotEmpty && !_filtering) ...[
                  _SectionHeader('Referenced from', key: const Key('backlinks_header')),
                  for (final b in backlinks) _BacklinkTile(backlink: b),
                ],
              ],
            );
          },
        ),
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 20, 4, 4),
      child: Text(text, style: Theme.of(context).textTheme.titleMedium),
    );
  }
}

class _BacklinkTile extends StatelessWidget {
  const _BacklinkTile({required this.backlink});
  final Backlink backlink;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final source = backlink.sourceAnnotation;
    final where = [
      backlink.sourceBookTitle,
      if (source?.pageNumber != null) 'p. ${source!.pageNumber}',
    ].join(', ');
    final relation = backlink.link.relationLabel ?? ReferenceRelation.related;
    final preview = source?.highlightedText ?? source?.noteText;
    final aimedAt = backlink.link.targetAnnotationPreview ??
        (backlink.link.targetPageNumber != null
            ? 'p. ${backlink.link.targetPageNumber}'
            : null);

    return Card(
      key: Key('backlink_${backlink.link.id}'),
      margin: const EdgeInsets.symmetric(vertical: 4),
      child: ListTile(
        leading: const Icon(Icons.subdirectory_arrow_left_rounded),
        title: Text('${relationLabel(relation)} · from $where'),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (preview != null)
              Text(
                '“$preview”',
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(fontStyle: FontStyle.italic),
              ),
            if (aimedAt != null)
              Text(
                'About: $aimedAt',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall,
              ),
            if (backlink.link.note != null)
              Text(backlink.link.note!, style: theme.textTheme.bodySmall),
          ],
        ),
        onTap: () => openBookPage(context, '/books/${backlink.link.sourceBookId}/notebook'),
      ),
    );
  }
}

class _EmptyNotebook extends StatelessWidget {
  const _EmptyNotebook();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 40, 24, 24),
      child: Column(
        children: [
          Icon(Icons.auto_stories_outlined, size: 48, color: theme.colorScheme.primary),
          const SizedBox(height: 12),
          Text('No highlights or notes yet', style: theme.textTheme.titleMedium),
          const SizedBox(height: 6),
          const Text(
            'Tap Add to keep a line from the book, jot a note, or link this book to another.',
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }
}
