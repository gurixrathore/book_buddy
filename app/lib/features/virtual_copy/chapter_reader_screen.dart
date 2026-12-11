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
import 'pdf_chapter_mapping.dart';

/// Spoiler-guarded chapter text. Text past the current bookmark is only
/// fetched from the server after the reader explicitly opts in.
class ChapterReaderScreen extends ConsumerStatefulWidget {
  const ChapterReaderScreen({
    super.key,
    required this.bookId,
    required this.chapterIndex,
    this.initialCharOffset,
  });

  final String bookId;
  final int chapterIndex;

  /// Book-wide character to open at (e.g. coming from the original pages);
  /// null opens at the chapter's start.
  final int? initialCharOffset;

  @override
  ConsumerState<ChapterReaderScreen> createState() =>
      _ChapterReaderScreenState();
}

class _ChapterReaderScreenState extends ConsumerState<ChapterReaderScreen> {
  bool _readAhead = false;
  bool _openedAtStart = false;

  /// Where [widget.initialCharOffset] put the reader: switching back to the
  /// original pages without scrolling returns to that exact spot.
  ({double scroll, int char})? _landed;
  final _scroll = ScrollController();
  final _listKey = GlobalKey();

  /// One per block of text between pictures, in order.
  final _textKeys = <GlobalKey>[];
  GlobalKey _textKeyAt(int i) {
    while (_textKeys.length <= i) {
      _textKeys.add(GlobalKey());
    }
    return _textKeys[i];
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// The laid-out text of block [i], for finding where a heading sits.
  RenderEditable? _textBox(int i) {
    RenderEditable? find(RenderObject? node) {
      if (node is RenderEditable) return node;
      RenderEditable? found;
      node?.visitChildren((child) => found ??= find(child));
      return found;
    }

    return i < _textKeys.length
        ? find(_textKeys[i].currentContext?.findRenderObject())
        : null;
  }

  /// Scroll offset that puts [heading] at the top of the reader, or null
  /// if the text isn't laid out yet.
  double? _scrollOffsetOf(ChapterContentSlice slice, ChapterHeading heading) =>
      _scrollOffsetAt(slice, heading.startCharOffset);

  /// Scroll offset that puts book-wide character [charOffset] at the top of
  /// the reader, or null if the text isn't laid out yet.
  double? _scrollOffsetAt(ChapterContentSlice slice, int charOffset) {
    final at = charOffset - slice.startCharOffset;
    final blocks = _textBlocks(slice);
    final i = blocks.lastIndexWhere((b) => b.from <= at);
    if (i < 0) return null;
    final text = _textBox(i);
    final list = _listKey.currentContext?.findRenderObject();
    if (text == null || list is! RenderBox || !_scroll.hasClients) {
      return null;
    }
    final caret = text.getLocalRectForCaret(
      TextPosition(
        offset: (at - blocks[i].from).clamp(0, blocks[i].to - blocks[i].from),
      ),
    );
    final top = text.localToGlobal(caret.topLeft).dy;
    final listTop = list.localToGlobal(Offset.zero).dy;
    return _scroll.offset + top - listTop - 12;
  }

  /// Book-wide character at the end of the reader's top line, or null
  /// before layout. The line's end, so a PDF page starting mid-line counts
  /// as on screen.
  int? _charAtTop(ChapterContentSlice slice) {
    final list = _listKey.currentContext?.findRenderObject();
    if (list is! RenderBox || !list.hasSize) return null;
    final point = list.localToGlobal(const Offset(0, 24));
    final blocks = _textBlocks(slice);
    for (var i = blocks.length - 1; i >= 0; i--) {
      final text = _textBox(i);
      if (text == null || !text.hasSize) continue;
      if (text.localToGlobal(Offset.zero).dy > point.dy) continue;
      final origin = text.localToGlobal(Offset.zero);
      final at = text.getPositionForPoint(
        Offset(origin.dx + text.size.width - 1, point.dy),
      );
      return slice.startCharOffset + blocks[i].from + at.offset;
    }
    return blocks.isEmpty ? null : slice.startCharOffset + blocks.first.from;
  }

  /// Scrolls to [widget.initialCharOffset] once the chapter is laid out.
  void _openAtStartOffset(ChapterContentSlice slice, [int tries = 3]) {
    final at = widget.initialCharOffset;
    if (_openedAtStart || at == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _openedAtStart) return;
      final target = _scrollOffsetAt(
        slice,
        at.clamp(slice.startCharOffset, slice.visibleEndCharOffset),
      );
      if (target == null) {
        if (tries > 0) _openAtStartOffset(slice, tries - 1);
        return;
      }
      _openedAtStart = true;
      _scroll.jumpTo(target.clamp(0, _scroll.position.maxScrollExtent));
      _landed = (scroll: _scroll.offset, char: at);
    });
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

  /// The PDF page that the "Original pages" button opens: the bookmark's
  /// page when it's in this chapter, else the chapter's first page. Null
  /// unless the book is a PDF that knows where the chapter starts.
  int? _originalPageFor(VirtualCopyOverview? overview) {
    if (overview?.virtualCopy.format != VirtualCopyFormat.pdf) return null;
    final chapter = overview!.chapters
        .where((c) => c.chapterIndex == widget.chapterIndex)
        .firstOrNull;
    final start = chapter?.startPdfPage;
    if (start == null) return null;
    final bookmark = ref
        .watch(bookDetailProvider(widget.bookId))
        .valueOrNull
        ?.currentBookmark;
    if (bookmark == null) return start;
    final page = bookmark.pageNumber + overview.virtualCopy.pdfPageOffset;
    final end = chapter!.endPdfPage ?? start;
    return page >= start && page <= end ? page : start;
  }

  /// Where an EPUB's "Original pages" button opens: the bookmark when it's
  /// in this chapter, else the chapter's start (book-wide characters). Null
  /// unless the book is an EPUB that knows the chapter's file.
  int? _originalCharFor(VirtualCopyOverview? overview) {
    if (overview?.virtualCopy.format != VirtualCopyFormat.epub) return null;
    final chapter = overview!.chapters
        .where((c) => c.chapterIndex == widget.chapterIndex)
        .firstOrNull;
    if (chapter == null || chapter.sourcePath == null) return null;
    final bookmark = overview.currentAlignment?.resolvedCharOffset;
    return bookmark != null &&
            bookmark >= chapter.startCharOffset &&
            bookmark < chapter.endCharOffset
        ? bookmark
        : chapter.startCharOffset;
  }

  /// The spot being read, to open the original pages at: where switching
  /// here landed if the reader hasn't scrolled since, else the top of the
  /// screen once scrolled. Null at the chapter's top when not opened at a
  /// spot.
  int? _spotForSwitch(ChapterContentSlice? slice) {
    final landed = _landed;
    if (landed != null &&
        _scroll.hasClients &&
        (_scroll.offset - landed.scroll).abs() < 2) {
      return landed.char;
    }
    final scrolled = _scroll.hasClients && _scroll.offset > 1;
    // Opened at a spot it couldn't show (text past the bookmark): still
    // the spot to go back to.
    if (!scrolled && landed == null) return widget.initialCharOffset;
    return slice == null || !scrolled ? null : _charAtTop(slice);
  }

  /// Switches to the original pages: at the spot being read, else at
  /// [fallbackPage] (PDF) or [fallbackChar] (EPUB).
  void _openOriginal(
    VirtualCopyOverview overview,
    ChapterContentSlice? slice, {
    int? fallbackPage,
    int? fallbackChar,
  }) {
    final at = _spotForSwitch(slice);
    if (fallbackChar != null) {
      replaceBookPage(
        context,
        '/books/${widget.bookId}/original?at=${at ?? fallbackChar}',
      );
      return;
    }
    var page = fallbackPage ?? 1;
    final chapter = overview.chapters
        .where((c) => c.chapterIndex == widget.chapterIndex)
        .firstOrNull;
    if (chapter != null && at != null) {
      page = pdfPageForChar(chapter, at) ?? page;
    }
    replaceBookPage(context, '/books/${widget.bookId}/original?page=$page');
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
    TextTheme textTheme, {
    int from = 0,
    int? to,
  }) {
    final text = slice.visibleText;
    final end = to ?? text.length;
    final ranges = <({int start, int end, TextStyle style})>[];
    void add(int start, int end, TextStyle style) {
      start = start.clamp(0, text.length);
      end = end.clamp(start, text.length);
      if (end > start) ranges.add((start: start, end: end, style: style));
    }

    // The book's own styling first, so headings and highlights win.
    for (final r in slice.styles) {
      add(
        r.startCharOffset - slice.startCharOffset,
        r.endCharOffset - slice.startCharOffset,
        _bookStyle(r.kind, style),
      );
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
    // every style that covers it. Only [from]..[end] is built.
    final cuts = {
      from,
      end,
      for (final r in ranges) ...[r.start, r.end],
    }.where((c) => c >= from && c <= end).toList()..sort();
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

  /// Bold, italic, underlined or code text, as the book sets it. Code is a
  /// little smaller, as monospaced type looks larger than body type.
  static TextStyle _bookStyle(TextStyleKind kind, TextStyle? body) =>
      switch (kind) {
        TextStyleKind.bold => const TextStyle(fontWeight: FontWeight.w700),
        TextStyleKind.italic => const TextStyle(fontStyle: FontStyle.italic),
        TextStyleKind.underline => const TextStyle(
          decoration: TextDecoration.underline,
        ),
        TextStyleKind.code => TextStyle(
          fontFamily: 'monospace',
          fontFamilyFallback: const ['Menlo', 'Roboto Mono', 'Courier'],
          fontSize: (body?.fontSize ?? 16) * 0.9,
        ),
      };

  static TextStyle _headingStyle(int level, TextTheme textTheme) {
    // Each level a step down: size, then weight, then italics.
    final (base, weight) = switch (level) {
      1 => (textTheme.titleLarge?.copyWith(fontSize: 22), FontWeight.w800),
      2 => (textTheme.titleMedium?.copyWith(fontSize: 19.5), FontWeight.w700),
      3 => (textTheme.titleSmall?.copyWith(fontSize: 18), FontWeight.w700),
      _ => (
        textTheme.titleSmall?.copyWith(fontSize: 17, fontStyle: FontStyle.italic),
        FontWeight.w600,
      ),
    };
    return (base ?? const TextStyle()).copyWith(fontWeight: weight, height: 1.3);
  }

  /// [base]: where [editable]'s text starts in the chapter's visible text.
  Future<void> _highlightSelection(
    ChapterContentSlice slice,
    EditableTextState editable,
    int base,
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
        startCharOffset: slice.startCharOffset + base + start,
        endCharOffset: slice.startCharOffset + base + end,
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

  /// A list item: optional tabs (one per level below the first), a
  /// bullet or number, then the item's text.
  static final _listItem = RegExp(
    r'^ *(\t*) *(?:([•◦▪‣·●○■])|(\d{1,3}[.)])) +(?=\S)',
  );

  /// A later paragraph of a list item: tabs only.
  static final _listContinuation = RegExp(r'^ *(\t+) *(?=\S)');

  static final _paragraph = RegExp(r'[^\n](?:[^\n]|\n(?!\n))*');

  /// The visible text cut into blocks: runs of ordinary paragraphs, and
  /// each list item on its own (to indent it under its marker). Pictures
  /// go above the block they come before; a last empty block carries
  /// pictures at the very end.
  List<_TextBlock> _textBlocks(ChapterContentSlice slice) {
    final text = slice.visibleText;
    final headingStarts = {
      for (final h in slice.headings) h.startCharOffset - slice.startCharOffset,
    };
    final images = [...slice.images];
    var nextImage = 0;
    final blocks = <_TextBlock>[];
    for (final m in _paragraph.allMatches(text)) {
      final para = m.group(0)!;
      if (para.trim().isEmpty) continue;
      final lead = para.length - para.trimLeft().length;
      final pictures = <ChapterImage>[];
      while (nextImage < images.length &&
          images[nextImage].startCharOffset - slice.startCharOffset <=
              m.start + lead) {
        pictures.add(images[nextImage++]);
      }
      final isHeading = headingStarts.contains(m.start + lead);
      final item = isHeading ? null : _listItem.firstMatch(para);
      final continuation = isHeading || item != null
          ? null
          : _listContinuation.firstMatch(para);
      if (item != null) {
        blocks.add(
          _TextBlock(
            from: m.start + item.end,
            to: m.end,
            images: pictures,
            depth: item.group(1)!.length + 1,
            marker: item.group(2) ?? item.group(3),
          ),
        );
      } else if (continuation != null) {
        blocks.add(
          _TextBlock(
            from: m.start + continuation.end,
            to: m.end,
            images: pictures,
            depth: continuation.group(1)!.length,
          ),
        );
      } else if (blocks.isNotEmpty &&
          blocks.last.depth == 0 &&
          pictures.isEmpty) {
        blocks.last.to = m.end;
      } else {
        blocks.add(_TextBlock(from: m.start, to: m.end, images: pictures));
      }
    }
    if (nextImage < images.length || blocks.isEmpty) {
      blocks.add(
        _TextBlock(
          from: text.length,
          to: text.length,
          images: images.sublist(nextImage),
        ),
      );
    }
    return blocks;
  }

  /// A block of text, indented and marked if it's a list item, with the
  /// gap above it that the paragraph break would have made.
  Widget _textBlockView(
    ChapterContentSlice slice,
    List<Annotation> annotations,
    TextStyle? bodyStyle,
    ThemeData theme,
    List<_TextBlock> blocks,
    int k,
  ) {
    final block = blocks[k];
    final previous = k > 0 ? blocks[k - 1] : null;
    final lineHeight = (bodyStyle?.fontSize ?? 17) * (bodyStyle?.height ?? 1.6);
    // Items of one list sit close together; anything else is a paragraph
    // apart. A picture brings its own space.
    final gap = previous == null || block.images.isNotEmpty
        ? 0.0
        : previous.depth > 0 && block.depth > 0
        ? (block.marker == null ? 6.0 : 4.0)
        : lineHeight;
    final text = _chapterText(
      slice,
      annotations,
      bodyStyle,
      theme,
      k,
      block.from,
      block.to,
    );
    const step = 24.0;
    const markerWidth = 32.0;
    Widget body;
    if (block.depth == 0) {
      body = text;
    } else if (block.marker == null) {
      body = Padding(
        padding: EdgeInsets.only(left: (block.depth - 1) * step + markerWidth),
        child: text,
      );
    } else {
      body = Padding(
        padding: EdgeInsets.only(left: (block.depth - 1) * step),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: markerWidth,
              child: Text(
                block.marker!,
                key: Key('list_marker_$k'),
                softWrap: false,
                overflow: TextOverflow.visible,
                style: bodyStyle?.copyWith(
                  color: theme.colorScheme.primary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            Expanded(child: text),
          ],
        ),
      );
    }
    return Padding(
      padding: EdgeInsets.only(top: gap),
      child: body,
    );
  }

  Widget _chapterText(
    ChapterContentSlice slice,
    List<Annotation> annotations,
    TextStyle? bodyStyle,
    ThemeData theme,
    int block,
    int from,
    int to,
  ) {
    final highlights = _visibleHighlights(slice, annotations);
    return KeyedSubtree(
      key: _textKeyAt(block),
      child: SelectableText.rich(
        _buildSpans(
          slice,
          highlights,
          bodyStyle,
          theme.brightness == Brightness.dark,
          theme.textTheme,
          from: from,
          to: to,
        ),
        key: Key(block == 0 ? 'chapter_text' : 'chapter_text_$block'),
        contextMenuBuilder: (context, editable) {
          final sel = editable.textEditingValue.selection;
          final selStart = slice.startCharOffset + from + sel.start;
          final selEnd = slice.startCharOffset + from + sel.end;
          final touched = highlights
              .where(
                (h) =>
                    h.startCharOffset! < selEnd && h.endCharOffset! > selStart,
              )
              .firstOrNull;
          return AdaptiveTextSelectionToolbar.buttonItems(
            anchors: editable.contextMenuAnchors,
            buttonItems: [
              if (!sel.isCollapsed)
                ContextMenuButtonItem(
                  label: 'Highlight',
                  onPressed: () => _highlightSelection(slice, editable, from),
                ),
              if (touched != null)
                ContextMenuButtonItem(
                  label: 'View note',
                  onPressed: () {
                    editable.hideToolbar();
                    _showChapterNotes(annotations, slice, only: touched);
                  },
                ),
              ...editable.contextMenuButtonItems,
            ],
          );
        },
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
    final overview = ref.watch(virtualCopyProvider(widget.bookId)).valueOrNull;
    final chapterCount = overview?.chapters.length;
    final pdfPage = _originalPageFor(overview);
    final epubChar = _originalCharFor(overview);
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
          // Always takes its slot (greyed out without sections), so the
          // buttons after it stay put, as in the original pages' bar.
          IconButton(
            key: const Key('jump_to_section'),
            tooltip: 'Jump to section',
            onPressed: loadedSlice != null && loadedSlice.headings.isNotEmpty
                ? () => _showSections(loadedSlice)
                : null,
            icon: const Icon(Icons.toc_rounded),
          ),
          if (pdfPage != null || epubChar != null)
            IconButton(
              key: const Key('open_original_pages'),
              tooltip: 'Original pages',
              onPressed: () => _openOriginal(
                overview!,
                loadedSlice,
                fallbackPage: pdfPage,
                fallbackChar: epubChar,
              ),
              icon: Icon(
                pdfPage != null
                    ? Icons.picture_as_pdf_outlined
                    : Icons.menu_book_outlined,
              ),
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
          final blocks = _textBlocks(slice);
          _openAtStartOffset(slice);
          return Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: _WholeChapterList(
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
                    for (final (k, block) in blocks.indexed) ...[
                      for (final image in block.images)
                        _ChapterPicture(
                          key: Key('chapter_image_${image.index}'),
                          url: ref
                              .read(apiClientProvider)
                              .chapterImageUrl(
                                widget.bookId,
                                slice.chapterIndex,
                                image.index,
                              ),
                          image: image,
                        ),
                      if (block.to > block.from)
                        _textBlockView(
                          slice,
                          annotations,
                          bodyStyle,
                          theme,
                          blocks,
                          k,
                        ),
                    ],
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

/// A picture in the chapter, full width (never more than twice its own
/// size), keeping its shape while it loads. Tap to open it full screen.
class _ChapterPicture extends StatelessWidget {
  const _ChapterPicture({super.key, required this.url, required this.image});

  final String url;
  final ChapterImage image;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final ratio = image.aspectRatio;
    Widget picture = Image.network(
      url,
      fit: BoxFit.contain,
      loadingBuilder: (context, child, progress) => progress == null
          ? child
          : ColoredBox(color: scheme.surfaceContainerHighest),
      errorBuilder: (context, _, _) => ColoredBox(
        color: scheme.surfaceContainerHighest,
        child: Center(
          child: Icon(
            Icons.broken_image_outlined,
            color: scheme.onSurfaceVariant,
          ),
        ),
      ),
    );
    picture = ratio != null
        ? AspectRatio(aspectRatio: ratio, child: picture)
        : SizedBox(height: 200, child: picture);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 16),
      child: Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: image.width == null ? double.infinity : image.width! * 2,
          ),
          child: Semantics(
            image: true,
            label: image.alt ?? 'Picture',
            child: Material(
              // Pictures are drawn on white, as on the page.
              color: Colors.white,
              clipBehavior: Clip.antiAlias,
              borderRadius: BorderRadius.circular(8),
              child: InkWell(
                onTap: () => Navigator.of(context, rootNavigator: true).push(
                  MaterialPageRoute<void>(
                    fullscreenDialog: true,
                    builder: (_) => _PictureViewer(url: url, alt: image.alt),
                  ),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(6),
                  child: picture,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A picture on its own, to pinch and pan.
class _PictureViewer extends StatelessWidget {
  const _PictureViewer({required this.url, this.alt});

  final String url;
  final String? alt;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      key: const Key('picture_viewer'),
      backgroundColor: Colors.white,
      appBar: AppBar(
        backgroundColor: Colors.white,
        foregroundColor: Colors.black87,
        title: alt == null ? null : Text(alt!),
      ),
      body: InteractiveViewer(
        maxScale: 6,
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Image.network(
              url,
              fit: BoxFit.contain,
              errorBuilder: (context, _, _) => const Icon(
                Icons.broken_image_outlined,
                size: 48,
                color: Colors.black38,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Like a [ListView], but lays out every child up front: headings far down
/// the chapter (past a picture) need a position for "Jump to section".
class _WholeChapterList extends StatelessWidget {
  const _WholeChapterList({
    super.key,
    required this.controller,
    required this.padding,
    required this.children,
  });

  final ScrollController controller;
  final EdgeInsets padding;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    controller: controller,
    padding: padding,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    ),
  );
}

/// A stretch of the chapter's visible text shown as one selectable block.
class _TextBlock {
  _TextBlock({
    required this.from,
    required this.to,
    required this.images,
    this.depth = 0,
    this.marker,
  });

  /// Range in the visible text (for a list item, after its marker).
  final int from;
  int to;

  /// Pictures shown just above the block.
  final List<ChapterImage> images;

  /// 0 for ordinary paragraphs; 1 for a list item, 2 for one nested in it,
  /// and so on.
  final int depth;

  /// The item's bullet or number; null for ordinary paragraphs and for a
  /// list item's later paragraphs.
  final String? marker;
}
