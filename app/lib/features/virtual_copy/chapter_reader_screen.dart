import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/api_client.dart';
import '../notebook/annotation_composer_sheet.dart';
import '../notebook/annotation_style.dart';
import '../notebook/annotation_thread_card.dart';

/// Spoiler-guarded chapter text. Text past the current bookmark is only
/// fetched from the server after the reader explicitly opts in.
class ChapterReaderScreen extends ConsumerStatefulWidget {
  const ChapterReaderScreen({
    super.key,
    required this.bookId,
    required this.chapterIndex,
  });

  final String bookId;
  final int chapterIndex;

  @override
  ConsumerState<ChapterReaderScreen> createState() =>
      _ChapterReaderScreenState();
}

class _ChapterReaderScreenState extends ConsumerState<ChapterReaderScreen> {
  bool _readAhead = false;

  Future<void> _enableReadAhead() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Read past your bookmark?'),
        content: const Text(
          'This shows text you haven’t reached yet and may include spoilers.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Stay spoiler-safe'),
          ),
          FilledButton(
            key: const Key('confirm_read_ahead'),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Show it'),
          ),
        ],
      ),
    );
    if (ok == true && mounted) setState(() => _readAhead = true);
  }

  void _goToChapter(int index) {
    context.pushReplacement('/books/${widget.bookId}/chapters/$index');
  }

  /// Top-level highlights that overlap the visible part of this chapter.
  List<Annotation> _visibleHighlights(
    ChapterContentSlice slice,
    List<Annotation> all,
  ) {
    return all
        .where(
          (a) =>
              a.kind == AnnotationKind.highlight &&
              a.parentAnnotationId == null &&
              a.startCharOffset != null &&
              a.endCharOffset != null &&
              a.startCharOffset! < slice.visibleEndCharOffset &&
              a.endCharOffset! > slice.startCharOffset,
        )
        .toList()
      ..sort((a, b) => a.startCharOffset!.compareTo(b.startCharOffset!));
  }

  TextSpan _buildSpans(
    ChapterContentSlice slice,
    List<Annotation> highlights,
    TextStyle? style,
    bool dark,
  ) {
    final text = slice.visibleText;
    final children = <TextSpan>[];
    var cursor = 0;
    for (final h in highlights) {
      final start = (h.startCharOffset! - slice.startCharOffset).clamp(cursor, text.length);
      final end = (h.endCharOffset! - slice.startCharOffset).clamp(start, text.length);
      if (end <= start) continue;
      if (start > cursor) children.add(TextSpan(text: text.substring(cursor, start)));
      children.add(
        TextSpan(
          text: text.substring(start, end),
          style: TextStyle(
            backgroundColor: highlightSwatch(
              h.color ?? HighlightColor.amber,
              dark: dark,
            ),
          ),
        ),
      );
      cursor = end;
    }
    if (cursor < text.length) children.add(TextSpan(text: text.substring(cursor)));
    return TextSpan(style: style, children: children);
  }

  Future<void> _highlightSelection(
    ChapterContentSlice slice,
    EditableTextState editable,
  ) async {
    final value = editable.textEditingValue;
    final sel = value.selection;
    editable.hideToolbar();
    if (!sel.isValid || sel.isCollapsed) return;
    var start = sel.start;
    var end = sel.end;
    final text = value.text;
    // Don't store leading/trailing whitespace from a sloppy drag.
    while (start < end && text[start].trim().isEmpty) {
      start++;
    }
    while (end > start && text[end - 1].trim().isEmpty) {
      end--;
    }
    if (end <= start) return;
    await AnnotationComposerSheet.show(
      context,
      bookId: widget.bookId,
      mode: VirtualHighlightMode(
        text: text.substring(start, end),
        startCharOffset: slice.startCharOffset + start,
        endCharOffset: slice.startCharOffset + end,
        chapterIndex: slice.chapterIndex,
      ),
    );
  }

  Future<void> _showChapterNotes(
    List<Annotation> all,
    ChapterContentSlice slice, {
    Annotation? only,
  }) async {
    final threads = threadAnnotations(all).where((t) {
      if (only != null) return t.root.id == only.id;
      final a = t.root;
      return a.chapterIndex == slice.chapterIndex &&
          (a.startCharOffset == null ||
              a.startCharOffset! < slice.visibleEndCharOffset);
    }).toList();
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.6,
        maxChildSize: 0.95,
        builder: (ctx, controller) => Consumer(
          builder: (ctx, ref, _) {
            // Re-read so edits made from the sheet show up immediately.
            final fresh = ref.watch(annotationsProvider(widget.bookId)).valueOrNull ?? all;
            final ids = threads.map((t) => t.root.id).toSet();
            final live = threadAnnotations(fresh).where((t) => ids.contains(t.root.id)).toList();
            return ListView(
              controller: controller,
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 24),
              children: [
                Padding(
                  padding: const EdgeInsets.all(8),
                  child: Text(
                    only != null ? 'Highlight' : 'Notes in this chapter',
                    style: Theme.of(ctx).textTheme.titleLarge,
                  ),
                ),
                if (live.isEmpty)
                  const Padding(
                    padding: EdgeInsets.all(16),
                    child: Text(
                      'Select text and tap Highlight to keep a passage.',
                    ),
                  ),
                for (final t in live)
                  AnnotationThreadCard(
                    bookId: widget.bookId,
                    root: t.root,
                    replies: t.replies,
                  ),
              ],
            );
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final key = (
      bookId: widget.bookId,
      chapterIndex: widget.chapterIndex,
      readAhead: _readAhead,
    );
    final sliceAsync = ref.watch(chapterSliceProvider(key));
    final chapterCount =
        ref.watch(virtualCopyProvider(widget.bookId)).valueOrNull?.chapters.length;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final annotations =
        ref.watch(annotationsProvider(widget.bookId)).valueOrNull ?? const <Annotation>[];
    final loadedSlice = sliceAsync.valueOrNull;
    final chapterNoteCount = loadedSlice == null
        ? 0
        : annotations
              .where(
                (a) =>
                    a.parentAnnotationId == null &&
                    a.chapterIndex == loadedSlice.chapterIndex &&
                    (a.startCharOffset == null ||
                        a.startCharOffset! < loadedSlice.visibleEndCharOffset),
              )
              .length;

    return Scaffold(
      appBar: AppBar(
        title: Text(sliceAsync.valueOrNull?.title ?? 'Chapter'),
        actions: [
          if (loadedSlice != null)
            IconButton(
              key: const Key('chapter_notes_button'),
              tooltip: 'Notes in this chapter',
              onPressed: () => _showChapterNotes(annotations, loadedSlice),
              icon: Badge(
                isLabelVisible: chapterNoteCount > 0,
                label: Text('$chapterNoteCount'),
                child: const Icon(Icons.edit_note_rounded),
              ),
            ),
          if (_readAhead)
            IconButton(
              key: const Key('disable_read_ahead'),
              tooltip: 'Hide text past my bookmark',
              icon: const Icon(Icons.visibility_off_outlined),
              onPressed: () => setState(() => _readAhead = false),
            ),
        ],
      ),
      body: sliceAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text(
              'Could not load this chapter: ${describeApiError(e)}',
              textAlign: TextAlign.center,
            ),
          ),
        ),
        data: (slice) {
          final bodyStyle = theme.textTheme.bodyLarge?.copyWith(
            height: 1.6,
            fontSize: 17,
          );
          return Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 40),
                children: [
                  Text(
                    slice.title,
                    style: theme.textTheme.headlineSmall?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 18),
                  if (slice.isLockedBeyondBookmark)
                    _LockedNotice(onReadAhead: _enableReadAhead)
                  else ...[
                    Builder(
                      builder: (context) {
                        final highlights = _visibleHighlights(slice, annotations);
                        return SelectableText.rich(
                          _buildSpans(
                            slice,
                            highlights,
                            bodyStyle,
                            theme.brightness == Brightness.dark,
                          ),
                          key: const Key('chapter_text'),
                          contextMenuBuilder: (context, editable) {
                            final sel = editable.textEditingValue.selection;
                            final selStart = slice.startCharOffset + sel.start;
                            final selEnd = slice.startCharOffset + sel.end;
                            final touched = highlights
                                .where(
                                  (h) =>
                                      h.startCharOffset! < selEnd &&
                                      h.endCharOffset! > selStart,
                                )
                                .firstOrNull;
                            return AdaptiveTextSelectionToolbar.buttonItems(
                              anchors: editable.contextMenuAnchors,
                              buttonItems: [
                                if (!sel.isCollapsed)
                                  ContextMenuButtonItem(
                                    label: 'Highlight',
                                    onPressed: () =>
                                        _highlightSelection(slice, editable),
                                  ),
                                if (touched != null)
                                  ContextMenuButtonItem(
                                    label: 'View note',
                                    onPressed: () {
                                      editable.hideToolbar();
                                      _showChapterNotes(
                                        annotations,
                                        slice,
                                        only: touched,
                                      );
                                    },
                                  ),
                                ...editable.contextMenuButtonItems,
                              ],
                            );
                          },
                        );
                      },
                    ),
                    if (slice.isTruncatedAtBookmark) ...[
                      const SizedBox(height: 20),
                      Row(
                        children: [
                          Expanded(child: Divider(color: scheme.primary)),
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.bookmark_rounded,
                                  size: 18,
                                  color: scheme.primary,
                                ),
                                const SizedBox(width: 4),
                                Text(
                                  'Your bookmark',
                                  key: const Key('bookmark_divider'),
                                  style: theme.textTheme.labelLarge?.copyWith(
                                    color: scheme.primary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          Expanded(child: Divider(color: scheme.primary)),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Center(
                        child: TextButton.icon(
                          key: const Key('read_ahead_button'),
                          onPressed: _enableReadAhead,
                          icon: const Icon(Icons.visibility_outlined),
                          label: const Text('Continue reading past bookmark'),
                        ),
                      ),
                    ],
                  ],
                  const SizedBox(height: 28),
                  Row(
                    children: [
                      if (widget.chapterIndex > 0)
                        OutlinedButton.icon(
                          onPressed: () =>
                              _goToChapter(widget.chapterIndex - 1),
                          icon: const Icon(Icons.chevron_left_rounded),
                          label: const Text('Previous'),
                        ),
                      const Spacer(),
                      if (chapterCount != null &&
                          widget.chapterIndex + 1 < chapterCount)
                        OutlinedButton.icon(
                          onPressed: () =>
                              _goToChapter(widget.chapterIndex + 1),
                          icon: const Icon(Icons.chevron_right_rounded),
                          label: const Text('Next'),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class _LockedNotice extends StatelessWidget {
  const _LockedNotice({required this.onReadAhead});

  final VoidCallback onReadAhead;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      key: const Key('chapter_locked'),
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        children: [
          Icon(Icons.lock_outline_rounded, size: 36, color: scheme.primary),
          const SizedBox(height: 10),
          const Text(
            'This chapter comes after your bookmark, so it’s hidden to avoid spoilers.',
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 12),
          OutlinedButton(
            key: const Key('read_ahead_button'),
            onPressed: onReadAhead,
            child: const Text('Read ahead anyway'),
          ),
        ],
      ),
    );
  }
}
