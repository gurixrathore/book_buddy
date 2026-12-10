import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/book_pages.dart';
import '../../core/api_client.dart';
import '../../core/widgets/error_state.dart';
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
  final _scroll = ScrollController();
  final _listKey = GlobalKey();
  final _textKey = GlobalKey();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// The laid-out chapter text, for finding where a heading sits.
  RenderEditable? _textBox() {
    RenderEditable? find(RenderObject? node) {
      if (node is RenderEditable) return node;
      RenderEditable? found;
      node?.visitChildren((child) => found ??= find(child));
      return found;
    }

    return find(_textKey.currentContext?.findRenderObject());
  }

  /// Scroll offset that puts [heading] at the top of the reader, or null
  /// if the text isn't laid out yet.
  double? _scrollOffsetOf(ChapterContentSlice slice, ChapterHeading heading) {
    final text = _textBox();
    final list = _listKey.currentContext?.findRenderObject();
    if (text == null || list is! RenderBox || !_scroll.hasClients) {
      return null;
    }
    final caret = text.getLocalRectForCaret(
      TextPosition(offset: heading.startCharOffset - slice.startCharOffset),
    );
    final top = text.localToGlobal(caret.topLeft).dy;
    final listTop = list.localToGlobal(Offset.zero).dy;
    return _scroll.offset + top - listTop - 12;
  }

  /// The section the reader is in: the last heading at or above the top
  /// of the screen.
  ChapterHeading? _currentSection(ChapterContentSlice slice) {
    ChapterHeading? current;
    for (final h in slice.headings) {
      final offset = _scrollOffsetOf(slice, h);
      if (offset == null || offset > _scroll.offset + 24) break;
      current = h;
    }
    return current;
  }

  Future<void> _showSections(ChapterContentSlice slice) async {
    final current = _currentSection(slice);
    final picked = await showModalBottomSheet<ChapterHeading>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => _SectionList(
        title: slice.title,
        headings: slice.headings,
        current: current,
      ),
    );
    if (picked == null || !mounted) return;
    final target = _scrollOffsetOf(slice, picked);
    if (target == null) return;
    await _scroll.animateTo(
      target.clamp(0, _scroll.position.maxScrollExtent),
      duration: const Duration(milliseconds: 350),
      curve: Curves.easeInOutCubic,
    );
  }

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
    replaceBookPage(context, '/books/${widget.bookId}/chapters/$index');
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

  /// The chapter text as styled runs: section headings in heading type
  /// (with more room above than below), highlights with their colour.
  /// The text itself is untouched, so selection offsets still match the
  /// book's.
  TextSpan _buildSpans(
    ChapterContentSlice slice,
    List<Annotation> highlights,
    TextStyle? style,
    bool dark,
    TextTheme textTheme,
  ) {
    final text = slice.visibleText;
    final ranges = <({int start, int end, TextStyle style})>[];
    void add(int start, int end, TextStyle style) {
      start = start.clamp(0, text.length);
      end = end.clamp(start, text.length);
      if (end > start) ranges.add((start: start, end: end, style: style));
    }

    for (final h in slice.headings) {
      final start = h.startCharOffset - slice.startCharOffset;
      final end = h.endCharOffset - slice.startCharOffset;
      add(start, end, _headingStyle(h.level, textTheme));
      // The blank line before a heading is taller, the one after shorter.
      if (start >= 2 && text[start - 1] == '\n' && text[start - 2] == '\n') {
        add(start - 1, start, const TextStyle(height: 2.6));
      }
      if (end + 1 < text.length &&
          text[end] == '\n' &&
          text[end + 1] == '\n') {
        add(end + 1, end + 2, const TextStyle(height: 0.7));
      }
    }
    var cursor = 0;
    for (final h in highlights) {
      final start = (h.startCharOffset! - slice.startCharOffset).clamp(
        cursor,
        text.length,
      );
      final end = (h.endCharOffset! - slice.startCharOffset).clamp(
        start,
        text.length,
      );
      if (end <= start) continue;
      add(
        start,
        end,
        TextStyle(
          backgroundColor: highlightSwatch(
            h.color ?? HighlightColor.amber,
            dark: dark,
          ),
        ),
      );
      cursor = end;
    }

    // Cut the text wherever a range starts or ends, and give each piece
    // every style that covers it.
    final cuts = {0, text.length, for (final r in ranges) ...[r.start, r.end]}
        .toList()
      ..sort();
    final children = <TextSpan>[];
    for (var k = 0; k + 1 < cuts.length; k++) {
      final a = cuts[k];
      final b = cuts[k + 1];
      if (b <= a) continue;
      TextStyle? pieceStyle;
      for (final r in ranges) {
        if (r.start <= a && r.end >= b) {
          pieceStyle = pieceStyle?.merge(r.style) ?? r.style;
        }
      }
      children.add(TextSpan(text: text.substring(a, b), style: pieceStyle));
    }
    return TextSpan(style: style, children: children);
  }

  static TextStyle _headingStyle(int level, TextTheme textTheme) {
    final base = switch (level) {
      1 => textTheme.titleLarge?.copyWith(fontSize: 22),
      2 => textTheme.titleMedium?.copyWith(fontSize: 19),
      _ => textTheme.titleSmall?.copyWith(fontSize: 17),
    };
    return (base ?? const TextStyle()).copyWith(
      fontWeight: level == 1 ? FontWeight.w800 : FontWeight.w700,
      height: 1.3,
    );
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
          if (loadedSlice != null && loadedSlice.headings.isNotEmpty)
            IconButton(
              key: const Key('jump_to_section'),
              tooltip: 'Jump to section',
              onPressed: () => _showSections(loadedSlice),
              icon: const Icon(Icons.toc_rounded),
            ),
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
        error: (e, _) => ErrorState(
          title: 'Couldn’t load this chapter',
          error: e,
          onRetry: () => ref.invalidate(chapterSliceProvider(key)),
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
                key: _listKey,
                controller: _scroll,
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
                      key: _textKey,
                      builder: (context) {
                        final highlights = _visibleHighlights(slice, annotations);
                        return SelectableText.rich(
                          _buildSpans(
                            slice,
                            highlights,
                            bodyStyle,
                            theme.brightness == Brightness.dark,
                            theme.textTheme,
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

/// The chapter's sections, indented by level, with the one being read
/// marked. Picking one returns it.
class _SectionList extends StatelessWidget {
  const _SectionList({
    required this.title,
    required this.headings,
    required this.current,
  });

  final String title;
  final List<ChapterHeading> headings;
  final ChapterHeading? current;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.6,
      maxChildSize: 0.9,
      builder: (context, controller) => ListView(
        key: const Key('section_list'),
        controller: controller,
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
            child: Text(
              title,
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          for (final h in headings)
            ListTile(
              key: Key('section_${h.startCharOffset}'),
              dense: h.level > 1,
              selected: identical(h, current) ||
                  (current != null &&
                      h.startCharOffset == current!.startCharOffset),
              selectedTileColor: scheme.secondaryContainer,
              contentPadding: EdgeInsets.only(
                left: 24.0 + (h.level - 1) * 20,
                right: 24,
              ),
              title: Text(
                h.title,
                style: h.level == 1
                    ? const TextStyle(fontWeight: FontWeight.w600)
                    : null,
              ),
              onTap: () => Navigator.of(context).pop(h),
            ),
        ],
      ),
    );
  }
}
