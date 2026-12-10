import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/api_client.dart';
import 'annotation_composer_sheet.dart';
import 'annotation_style.dart';
import 'reference_composer_sheet.dart';

/// Groups a flat list of annotations into threads: each top-level
/// highlight/note followed by its follow-ups (depth-first, oldest first).
List<({Annotation root, List<({Annotation note, int depth})> replies})>
threadAnnotations(List<Annotation> all) {
  final byParent = <String?, List<Annotation>>{};
  for (final a in all) {
    byParent.putIfAbsent(a.parentAnnotationId, () => []).add(a);
  }
  for (final list in byParent.values) {
    list.sort((a, b) => a.createdAt.compareTo(b.createdAt));
  }
  final ids = all.map((a) => a.id).toSet();
  // Roots keep the server's reading order; orphans (parent filtered out)
  // are shown as roots too.
  final roots = all
      .where((a) => a.parentAnnotationId == null || !ids.contains(a.parentAnnotationId))
      .toList();

  List<({Annotation note, int depth})> repliesOf(String id, int depth) => [
    for (final child in byParent[id] ?? const <Annotation>[]) ...[
      (note: child, depth: depth),
      ...repliesOf(child.id, depth + 1),
    ],
  ];

  return [for (final r in roots) (root: r, replies: repliesOf(r.id, 1))];
}

class AnnotationThreadCard extends ConsumerWidget {
  const AnnotationThreadCard({
    super.key,
    required this.bookId,
    required this.root,
    required this.replies,
    this.chapterTitles = const {},
    this.bookTitle,
  });

  final String bookId;
  final Annotation root;
  final List<({Annotation note, int depth})> replies;
  final Map<int, String> chapterTitles;

  /// Shown above the card in cross-shelf search results.
  final String? bookTitle;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    return Card(
      key: Key('annotation_${root.id}'),
      margin: const EdgeInsets.symmetric(vertical: 6),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 4, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (bookTitle != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 4, right: 10),
                child: Text(
                  bookTitle!,
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: theme.colorScheme.primary,
                  ),
                ),
              ),
            _AnnotationBody(
              bookId: bookId,
              annotation: root,
              chapterTitles: chapterTitles,
            ),
            for (final r in replies)
              Padding(
                padding: EdgeInsets.only(left: 14.0 * r.depth, top: 6),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    border: Border(
                      left: BorderSide(
                        color: theme.colorScheme.outlineVariant,
                        width: 2,
                      ),
                    ),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.only(left: 10),
                    child: _AnnotationBody(
                      bookId: bookId,
                      annotation: r.note,
                      chapterTitles: chapterTitles,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _AnnotationBody extends ConsumerWidget {
  const _AnnotationBody({
    required this.bookId,
    required this.annotation,
    required this.chapterTitles,
  });

  final String bookId;
  final Annotation annotation;
  final Map<int, String> chapterTitles;

  Future<void> _delete(BuildContext context, WidgetRef ref) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          annotation.kind == AnnotationKind.highlight
              ? 'Delete highlight?'
              : 'Delete note?',
        ),
        content: const Text(
          'Its follow-up notes and links are deleted too.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const Key('confirm_delete_annotation'),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await ref.read(apiClientProvider).deleteAnnotation(bookId, annotation.id);
      invalidateNotebook(ref, bookId);
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(describeApiError(e))),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final a = annotation;
    final location = annotationLocation(
      a,
      chapterTitle: a.startCharOffset != null && a.chapterIndex != null
          ? chapterTitles[a.chapterIndex]
          : null,
    );
    final canOpenInText = a.startCharOffset != null && a.chapterIndex != null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (a.highlightedText != null)
                    InkWell(
                      onTap: canOpenInText
                          ? () => context.push(
                              '/books/$bookId/chapters/${a.chapterIndex}',
                            )
                          : null,
                      child: Container(
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: highlightSwatch(
                            a.color ?? HighlightColor.amber,
                            dark: dark,
                          ),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          a.highlightedText!,
                          style: theme.textTheme.bodyLarge?.copyWith(height: 1.4),
                        ),
                      ),
                    ),
                  if (a.noteText != null)
                    Padding(
                      padding: EdgeInsets.only(
                        top: a.highlightedText != null ? 8 : 0,
                      ),
                      child: _MarkdownLite(a.noteText!),
                    ),
                ],
              ),
            ),
            PopupMenuButton<String>(
              key: Key('annotation_menu_${a.id}'),
              tooltip: 'More',
              onSelected: (value) async {
                switch (value) {
                  case 'followup':
                    await AnnotationComposerSheet.show(
                      context,
                      bookId: bookId,
                      mode: FollowUpMode(a),
                    );
                  case 'link':
                    await ReferenceComposerSheet.show(
                      context,
                      sourceBookId: bookId,
                      sourceAnnotation: a,
                    );
                  case 'edit':
                    await AnnotationComposerSheet.show(
                      context,
                      bookId: bookId,
                      mode: EditMode(a),
                    );
                  case 'delete':
                    if (context.mounted) await _delete(context, ref);
                }
              },
              itemBuilder: (_) => const [
                PopupMenuItem(
                  value: 'followup',
                  child: ListTile(
                    leading: Icon(Icons.reply_rounded),
                    title: Text('Add follow-up'),
                  ),
                ),
                PopupMenuItem(
                  value: 'link',
                  child: ListTile(
                    leading: Icon(Icons.add_link_rounded),
                    title: Text('Link to…'),
                  ),
                ),
                PopupMenuItem(
                  value: 'edit',
                  child: ListTile(
                    leading: Icon(Icons.edit_outlined),
                    title: Text('Edit'),
                  ),
                ),
                PopupMenuItem(
                  value: 'delete',
                  child: ListTile(
                    leading: Icon(Icons.delete_outline_rounded),
                    title: Text('Delete'),
                  ),
                ),
              ],
            ),
          ],
        ),
        if (location.isNotEmpty || a.tags.isNotEmpty || canOpenInText)
          Padding(
            padding: const EdgeInsets.only(top: 6, right: 10),
            child: Wrap(
              spacing: 8,
              runSpacing: 2,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (location.isNotEmpty)
                  Text(location, style: theme.textTheme.bodySmall),
                if (a.kind == AnnotationKind.highlight && !canOpenInText &&
                    a.highlightedText != null)
                  Text(
                    'Not found in the linked text',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.outline,
                    ),
                  ),
                for (final t in a.tags)
                  Text(
                    '#$t',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.primary,
                    ),
                  ),
              ],
            ),
          ),
        for (final link in a.references)
          ReferenceTile(link: link, sourceBookId: bookId),
      ],
    );
  }
}

/// One outgoing reference with its relationship badge and action.
class ReferenceTile extends ConsumerStatefulWidget {
  const ReferenceTile({
    super.key,
    required this.link,
    required this.sourceBookId,
  });

  final ReferenceLink link;
  final String sourceBookId;

  @override
  ConsumerState<ReferenceTile> createState() => _ReferenceTileState();
}

class _ReferenceTileState extends ConsumerState<ReferenceTile> {
  bool _promoting = false;

  ReferenceLink get link => widget.link;

  Future<void> _open() async {
    switch (link.refType) {
      case ReferenceType.shelfBook:
        if (link.targetBookId != null) {
          context.push('/books/${link.targetBookId}/notebook');
        }
      case ReferenceType.externalSource:
        final uri = link.externalUrl == null ? null : Uri.tryParse(link.externalUrl!);
        if (uri == null) return;
        final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
        if (!ok && mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Could not open that link.')),
          );
        }
      case ReferenceType.externalBook:
        break;
    }
  }

  Future<void> _promote() async {
    setState(() => _promoting = true);
    try {
      final result = await ref.read(apiClientProvider).promoteReference(link.id);
      ref.invalidate(bookshelfListProvider);
      invalidateNotebook(ref, widget.sourceBookId, otherBookId: result.book.id);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            result.alreadyOnShelf
                ? '“${result.book.title}” was already on your shelf — linked to it.'
                : 'Added “${result.book.title}” to your shelf.',
          ),
          action: SnackBarAction(
            label: 'Open',
            onPressed: () => context.push('/books/${result.book.id}'),
          ),
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(describeApiError(e))),
        );
      }
    } finally {
      if (mounted) setState(() => _promoting = false);
    }
  }

  Future<void> _remove() async {
    try {
      await ref.read(apiClientProvider).deleteReference(link.id);
      invalidateNotebook(ref, widget.sourceBookId, otherBookId: link.targetBookId);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(describeApiError(e))),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final relation = link.relationLabel ?? ReferenceRelation.related;
    final subtitleParts = <String>[
      if (link.targetAnnotationPreview != null) '“${link.targetAnnotationPreview}”',
      if (link.citationLocator != null) link.citationLocator!,
      if (link.refType == ReferenceType.externalSource &&
          link.externalUrl != null &&
          link.externalTitle != null)
        Uri.tryParse(link.externalUrl!)?.host ?? '',
      if (link.note != null) link.note!,
    ].where((s) => s.isNotEmpty).toList();

    return Padding(
      padding: const EdgeInsets.only(top: 6, right: 4),
      child: Material(
        color: theme.colorScheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          key: Key('reference_${link.id}'),
          borderRadius: BorderRadius.circular(10),
          onTap: _open,
          onLongPress: _remove,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(10, 8, 4, 8),
            child: Row(
              children: [
                Icon(referenceIcon(link.refType), size: 20),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          _Badge(relationLabel(relation)),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              referenceTitle(link),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                      if (subtitleParts.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(
                            subtitleParts.join(' · '),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall,
                          ),
                        ),
                    ],
                  ),
                ),
                if (link.refType == ReferenceType.externalBook)
                  _promoting
                      ? const Padding(
                          padding: EdgeInsets.all(12),
                          child: SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                        )
                      : TextButton(
                          key: Key('promote_${link.id}'),
                          onPressed: _promote,
                          child: const Text('Add to shelf'),
                        ),
                PopupMenuButton<String>(
                  tooltip: 'Link options',
                  icon: const Icon(Icons.more_vert_rounded, size: 18),
                  onSelected: (_) => _remove(),
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: 'remove', child: Text('Remove link')),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge(this.label);
  final String label;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: scheme.secondaryContainer,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        label,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
          color: scheme.onSecondaryContainer,
        ),
      ),
    );
  }
}

/// Small Markdown subset for notes: **bold**, *italic*, `code`, and
/// "- " bullet lines. Anything else is shown as written.
class _MarkdownLite extends StatelessWidget {
  const _MarkdownLite(this.source);
  final String source;

  static final _inline = RegExp(r'\*\*(.+?)\*\*|\*(.+?)\*|`(.+?)`');

  List<InlineSpan> _spans(String line, TextStyle base) {
    final spans = <InlineSpan>[];
    var last = 0;
    for (final m in _inline.allMatches(line)) {
      if (m.start > last) spans.add(TextSpan(text: line.substring(last, m.start)));
      if (m.group(1) != null) {
        spans.add(TextSpan(text: m.group(1), style: const TextStyle(fontWeight: FontWeight.w700)));
      } else if (m.group(2) != null) {
        spans.add(TextSpan(text: m.group(2), style: const TextStyle(fontStyle: FontStyle.italic)));
      } else {
        spans.add(TextSpan(text: m.group(3), style: base.copyWith(fontFamily: 'monospace')));
      }
      last = m.end;
    }
    if (last < line.length) spans.add(TextSpan(text: line.substring(last)));
    return spans;
  }

  @override
  Widget build(BuildContext context) {
    final base = Theme.of(context).textTheme.bodyMedium ?? const TextStyle();
    final lines = source.split('\n');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final line in lines)
          if (RegExp(r'^\s*[-*] ').hasMatch(line))
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('•  '),
                Expanded(
                  child: Text.rich(
                    TextSpan(
                      style: base,
                      children: _spans(line.replaceFirst(RegExp(r'^\s*[-*] '), ''), base),
                    ),
                  ),
                ),
              ],
            )
          else
            Text.rich(TextSpan(style: base, children: _spans(line, base))),
      ],
    );
  }
}
