import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/book_pages.dart';
import '../../core/api_client.dart';
import '../../core/widgets/error_state.dart';
import 'link_virtual_copy_sheet.dart';

/// Shows the linked virtual copy: where the current bookmark lands in the
/// text (with paragraph nudging), PDF page calibration, and the chapter list.
class VirtualCopyScreen extends ConsumerStatefulWidget {
  const VirtualCopyScreen({super.key, required this.bookId});

  final String bookId;

  @override
  ConsumerState<VirtualCopyScreen> createState() => _VirtualCopyScreenState();
}

class _VirtualCopyScreenState extends ConsumerState<VirtualCopyScreen> {
  bool _working = false;

  void _refreshAll() {
    ref.invalidate(virtualCopyProvider(widget.bookId));
    ref.invalidate(bookDetailProvider(widget.bookId));
    ref.invalidate(bookmarkHistoryProvider(widget.bookId));
    ref.invalidate(summariesProvider(widget.bookId));
    ref.invalidate(chapterSliceProvider);
  }

  Future<void> _guard(Future<void> Function() action) async {
    setState(() => _working = true);
    try {
      await action();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(describeApiError(e))));
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<void> _nudge(int direction) => _guard(() async {
    await ref.read(apiClientProvider).nudgeAlignment(widget.bookId, direction);
    _refreshAll();
  });

  Future<void> _calibrate(int offset) => _guard(() async {
    await ref
        .read(apiClientProvider)
        .calibratePdfOffset(widget.bookId, offset);
    _refreshAll();
  });

  Future<void> _replace() async {
    final book = await ref.read(bookDetailProvider(widget.bookId).future);
    if (!mounted) return;
    final linked = await LinkVirtualCopySheet.show(context, book: book);
    if (linked != null) _refreshAll();
  }

  Future<void> _unlink() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Unlink virtual copy?'),
        content: const Text(
          'The ebook file and its chapters are removed from Book Buddy. '
          'Your bookmarks stay, but lose their position in the text.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const Key('confirm_unlink'),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Unlink'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await _guard(() async {
      await ref.read(apiClientProvider).deleteVirtualCopy(widget.bookId);
      _refreshAll();
      ref.invalidate(bookshelfListProvider);
      if (!mounted) return;
      Navigator.of(context).maybePop();
    });
  }

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(virtualCopyProvider(widget.bookId));

    return Scaffold(
      appBar: AppBar(
        title: const Text('Virtual Copy'),
        actions: [
          if (async.valueOrNull != null)
            PopupMenuButton<String>(
              key: const Key('virtual_copy_menu'),
              onSelected: (v) => v == 'replace' ? _replace() : _unlink(),
              itemBuilder: (_) => const [
                PopupMenuItem(
                  value: 'replace',
                  child: Text('Replace with another edition'),
                ),
                PopupMenuItem(value: 'unlink', child: Text('Unlink')),
              ],
            ),
        ],
        bottom: _working
            ? const PreferredSize(
                preferredSize: Size.fromHeight(3),
                child: LinearProgressIndicator(minHeight: 3),
              )
            : null,
      ),
      body: async.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => ErrorState(
          title: 'Couldn’t load the virtual copy',
          error: e,
          onRetry: () => ref.invalidate(virtualCopyProvider(widget.bookId)),
        ),
        data: (overview) {
          if (overview == null) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.link_off_rounded, size: 48),
                    const SizedBox(height: 12),
                    const Text('No virtual copy is linked to this book yet.'),
                    const SizedBox(height: 16),
                    FilledButton.icon(
                      onPressed: _replace,
                      icon: const Icon(Icons.add_link_rounded),
                      label: const Text('Link a Virtual Copy'),
                    ),
                  ],
                ),
              ),
            );
          }
          return Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 860),
              child: RefreshIndicator(
                onRefresh: () async {
                  _refreshAll();
                  await ref.read(virtualCopyProvider(widget.bookId).future);
                },
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
                  children: [
                    _SourceSummaryCard(copy: overview.virtualCopy),
                    const SizedBox(height: 14),
                    _AlignmentCard(
                      alignment: overview.currentAlignment,
                      enabled: !_working,
                      onNudge: _nudge,
                    ),
                    if (overview.virtualCopy.format ==
                            VirtualCopyFormat.pdf ||
                        overview.virtualCopy.format ==
                            VirtualCopyFormat.epub) ...[
                      const SizedBox(height: 14),
                      OutlinedButton.icon(
                        key: const Key('open_original_pages'),
                        onPressed: () => openBookPage(
                          context,
                          '/books/${widget.bookId}/original',
                        ),
                        icon: Icon(
                          overview.virtualCopy.format == VirtualCopyFormat.pdf
                              ? Icons.picture_as_pdf_outlined
                              : Icons.menu_book_outlined,
                        ),
                        label: const Text('Read the original pages'),
                      ),
                    ],
                    if (overview.virtualCopy.format ==
                        VirtualCopyFormat.pdf) ...[
                      const SizedBox(height: 14),
                      _PdfCalibrationCard(
                        currentOffset: overview.virtualCopy.pdfPageOffset,
                        enabled: !_working,
                        onApply: _calibrate,
                      ),
                    ],
                    const SizedBox(height: 20),
                    Text(
                      'Chapters',
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 8),
                    for (final ch in overview.chapters)
                      _ChapterTile(
                        chapter: ch,
                        cutoff: overview.currentAlignment?.resolvedCharOffset,
                        onTap: () => openBookPage(context, '/books/${widget.bookId}/chapters/${ch.chapterIndex}',
                        ),
                      ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _SourceSummaryCard extends StatelessWidget {
  const _SourceSummaryCard({required this.copy});

  final VirtualCopy copy;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final source = switch (copy.sourceType) {
      VirtualCopySourceType.gutenberg => 'Project Gutenberg',
      VirtualCopySourceType.url => 'Web link',
      VirtualCopySourceType.localUpload => 'Uploaded file',
    };
    return Card(
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        leading: CircleAvatar(
          backgroundColor: scheme.secondaryContainer,
          child: Text(
            copy.format.wireValue.toUpperCase(),
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w800,
              color: scheme.onSecondaryContainer,
            ),
          ),
        ),
        title: Text(
          source,
          style: const TextStyle(fontWeight: FontWeight.w700),
        ),
        subtitle: Text(
          [
            if (copy.totalWords != null) '${_formatCount(copy.totalWords!)} words',
            if (copy.originUri != null) _shortOrigin(copy.originUri!),
          ].join(' · '),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
      ),
    );
  }

  static String _shortOrigin(String origin) {
    final uri = Uri.tryParse(origin);
    if (uri != null && uri.hasScheme && uri.host.isNotEmpty) {
      final last = uri.pathSegments.isNotEmpty ? uri.pathSegments.last : '';
      return last.isEmpty ? uri.host : '${uri.host}/…/$last';
    }
    return origin;
  }
}

class _AlignmentCard extends StatelessWidget {
  const _AlignmentCard({
    required this.alignment,
    required this.enabled,
    required this.onNudge,
  });

  final BookmarkAlignmentPreview? alignment;
  final bool enabled;
  final ValueChanged<int> onNudge;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final a = alignment;

    if (a == null) {
      return Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              Icon(Icons.bookmark_border_rounded, color: scheme.primary),
              const SizedBox(width: 12),
              const Expanded(
                child: Text(
                  'Save a bookmark and it will be matched to a spot in this text. '
                  'Until then, every chapter stays locked.',
                ),
              ),
            ],
          ),
        ),
      );
    }

    final method = switch (a.resolutionMethod) {
      'snippet' => 'Matched your anchor phrase',
      'pdf_page' => 'Matched by PDF page',
      'chapter' => 'Matched by chapter',
      'manual' => 'Adjusted by you',
      _ => 'Estimated from page progress',
    };
    final percent = (a.virtualProgressFraction * 100).round();

    return Card(
      key: const Key('alignment_card'),
      color: scheme.primaryContainer,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.bookmark_rounded, color: scheme.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Your bookmark lands in ${a.chapterTitle ?? 'the text'}',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w800,
                      color: scheme.onPrimaryContainer,
                    ),
                  ),
                ),
                Text(
                  '$percent%',
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: scheme.onPrimaryContainer,
                  ),
                ),
              ],
            ),
            if (a.endingPreviewSnippet != null &&
                a.endingPreviewSnippet!.isNotEmpty) ...[
              const SizedBox(height: 10),
              Text(
                'Last words before your bookmark:',
                style: theme.textTheme.labelMedium?.copyWith(
                  color: scheme.onPrimaryContainer.withValues(alpha: 0.8),
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '“${a.endingPreviewSnippet}”',
                key: const Key('alignment_snippet'),
                style: theme.textTheme.bodyLarge?.copyWith(
                  fontStyle: FontStyle.italic,
                  color: scheme.onPrimaryContainer,
                ),
              ),
            ],
            const SizedBox(height: 8),
            Text(
              '$method. If this isn’t where you stopped, move it a sentence at a time.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onPrimaryContainer.withValues(alpha: 0.85),
              ),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  key: const Key('nudge_back'),
                  onPressed: enabled ? () => onNudge(-1) : null,
                  icon: const Icon(Icons.keyboard_arrow_up_rounded),
                  label: const Text('Earlier'),
                ),
                OutlinedButton.icon(
                  key: const Key('nudge_forward'),
                  onPressed: enabled ? () => onNudge(1) : null,
                  icon: const Icon(Icons.keyboard_arrow_down_rounded),
                  label: const Text('Later'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _PdfCalibrationCard extends StatefulWidget {
  const _PdfCalibrationCard({
    required this.currentOffset,
    required this.enabled,
    required this.onApply,
  });

  final int currentOffset;
  final bool enabled;
  final ValueChanged<int> onApply;

  @override
  State<_PdfCalibrationCard> createState() => _PdfCalibrationCardState();
}

class _PdfCalibrationCardState extends State<_PdfCalibrationCard> {
  late int _offset = widget.currentOffset;

  @override
  void didUpdateWidget(covariant _PdfCalibrationCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.currentOffset != widget.currentOffset) {
      _offset = widget.currentOffset;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final sign = _offset >= 0 ? '+' : '−';
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'PDF page calibration',
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'PDFs often have cover and front-matter pages, so printed page 1 '
              'might be PDF page 15. Set the difference here.',
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                IconButton.outlined(
                  key: const Key('pdf_offset_minus'),
                  onPressed: widget.enabled
                      ? () => setState(() => _offset--)
                      : null,
                  icon: const Icon(Icons.remove_rounded),
                ),
                Expanded(
                  child: Text(
                    'PDF page = book page $sign ${_offset.abs()}',
                    key: const Key('pdf_offset_label'),
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodyLarge?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                IconButton.outlined(
                  key: const Key('pdf_offset_plus'),
                  onPressed: widget.enabled
                      ? () => setState(() => _offset++)
                      : null,
                  icon: const Icon(Icons.add_rounded),
                ),
              ],
            ),
            if (_offset != widget.currentOffset) ...[
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerRight,
                child: FilledButton(
                  key: const Key('pdf_offset_apply'),
                  onPressed: widget.enabled
                      ? () => widget.onApply(_offset)
                      : null,
                  child: const Text('Apply'),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _ChapterTile extends StatelessWidget {
  const _ChapterTile({
    required this.chapter,
    required this.cutoff,
    required this.onTap,
  });

  final VirtualChapter chapter;
  final int? cutoff;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final c = cutoff ?? 0;
    final IconData icon;
    final Color color;
    final String status;
    if (c >= chapter.endCharOffset) {
      icon = Icons.check_circle_rounded;
      color = scheme.primary;
      status = 'Read';
    } else if (c > chapter.startCharOffset) {
      icon = Icons.bookmark_rounded;
      color = scheme.tertiary;
      final pct =
          ((c - chapter.startCharOffset) /
                  (chapter.endCharOffset - chapter.startCharOffset) *
                  100)
              .round();
      status = 'You’re here · $pct% through';
    } else {
      icon = Icons.lock_outline_rounded;
      color = scheme.onSurfaceVariant;
      status = 'Ahead of your bookmark';
    }

    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: ListTile(
        key: Key('chapter_tile_${chapter.chapterIndex}'),
        leading: Icon(icon, color: color),
        title: Text(chapter.title, maxLines: 2, overflow: TextOverflow.ellipsis),
        subtitle: Text(
          '$status · ${_formatCount(chapter.wordCount)} words',
        ),
        trailing: const Icon(Icons.chevron_right_rounded),
        onTap: onTap,
      ),
    );
  }
}

String _formatCount(int n) {
  if (n >= 1000) {
    final k = n / 1000;
    return '${k.toStringAsFixed(k >= 100 ? 0 : 1)}k';
  }
  return '$n';
}
