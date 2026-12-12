import 'package:flutter/services.dart';

import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pdfrx/pdfrx.dart';

import '../../app/book_pages.dart';
import '../../core/api_client.dart';
import '../../core/widgets/error_state.dart';
import '../glossary/glossary_sheet.dart';
import '../notebook/annotation_composer_sheet.dart';
import '../notebook/annotation_style.dart';
import '../notebook/annotation_threads_sheet.dart';
import 'epub_book_screen.dart';
import 'original_book_common.dart';
import 'pdf_chapter_mapping.dart';
import 'pdf_highlights.dart';

/// The book in its original layout (PDF pages, or an EPUB as its publisher
/// styled it), with pages past the reader's bookmark covered until they
/// choose to read ahead.
class OriginalBookScreen extends ConsumerWidget {
  const OriginalBookScreen({
    super.key,
    required this.bookId,
    this.initialPdfPage,
    this.initialCharOffset,
  });

  final String bookId;

  /// PDF page to open at (1-based); defaults to the bookmark's page.
  final int? initialPdfPage;

  /// Book-wide character to open an EPUB at; defaults to the bookmark.
  final int? initialCharOffset;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final copy = ref.watch(virtualCopyProvider(bookId)).valueOrNull;
    if (copy?.virtualCopy.format == VirtualCopyFormat.epub) {
      return EpubBookScreen(
        bookId: bookId,
        initialCharOffset: initialCharOffset,
      );
    }
    return _PdfBookScreen(bookId: bookId, initialPdfPage: initialPdfPage);
  }
}

class _PdfBookScreen extends ConsumerStatefulWidget {
  const _PdfBookScreen({required this.bookId, this.initialPdfPage});

  final String bookId;
  final int? initialPdfPage;

  @override
  ConsumerState<_PdfBookScreen> createState() => _OriginalBookScreenState();
}

/// Last PDF page the reader can see without spoilers: the bookmark's
/// printed page moved by the PDF page offset. Without a bookmark, only the
/// pages before the book's page 1 (cover, contents, preface).
int spoilerSafePdfPageLimit({int? bookmarkPage, required int pdfPageOffset}) {
  final limit = (bookmarkPage ?? 0) + pdfPageOffset;
  return limit < 1 ? 1 : limit;
}

class _OriginalBookScreenState extends ConsumerState<_PdfBookScreen> {
  final _controller = PdfViewerController();
  Uint8List? _bytes;
  Object? _error;
  double? _progress;
  String? _loadingKey;
  bool _readAhead = false;
  int? _page;
  int? _pageCount;

  /// As of the last build: the last page readable without read-ahead, and
  /// how far PDF page numbers are ahead of the book's printed ones.
  int _limit = 1;
  int _pageOffset = 0;

  /// Pages lined up with the stored text, and the highlights drawn on them.
  PdfTextMapper? _mapper;
  final _mappedPages = <int, PdfMappedPage>{};
  final _marks = <int, List<PdfPageMark>>{};
  late final _paintCallbacks = <PdfViewerPagePaintCallback>[_paintMarks];

  bool _isLocked(int page) => !_readAhead && page > _limit;

  /// Set once the reader has been asked about moving the bookmark on
  /// leaving, so they are asked only once.
  bool _askedToMove = false;

  /// The book page on screen, when it has one (not the front matter).
  int? get _printedPage {
    final page = _page;
    if (page == null) return null;
    final printed = page - _pageOffset;
    return printed >= 1 ? printed : null;
  }

  /// Moves the bookmark to the end of the page on screen.
  Future<void> _bookmarkPage() async {
    final page = _page;
    final printed = _printedPage;
    if (page == null || printed == null) return;
    final onPage = chaptersOnPdfPage(
      _mapper?.chapters ?? const <VirtualChapter>[],
      page,
    );
    await saveReaderBookmark(
      context,
      ref,
      bookId: widget.bookId,
      pageNumber: printed,
      charOffset: onPage.isEmpty
          ? null
          : pdfPageCharRange(onPage.last, page).end,
    );
  }

  /// On leaving a page past the bookmark, offers to move the bookmark there.
  Future<void> _onLeave() async {
    final printed = _printedPage;
    if (printed == null) return;
    setState(() => _askedToMove = true);
    final move = await askToMoveBookmark(context, printed);
    if (!mounted) return;
    if (move == null) {
      setState(() => _askedToMove = false);
      return;
    }
    if (move) await _bookmarkPage();
    if (mounted) Navigator.of(context).maybePop();
  }

  PdfTextMapper _mapperFor(List<VirtualChapter> chapters) {
    final current = _mapper;
    if (current != null && identical(current.chapters, chapters)) {
      return current;
    }
    _mappedPages.clear();
    _marks.clear();
    return _mapper = PdfTextMapper(
      chapters: chapters,
      // The whole chapter, past the bookmark too: only to line pages up.
      chapterText: (i) => ref.read(
        chapterSliceProvider((
          bookId: widget.bookId,
          chapterIndex: i,
          readAhead: true,
        )).future,
      ),
    );
  }

  /// Lines up the page on screen and its neighbours, to draw their
  /// highlights.
  void _mapPagesNear(int? page) {
    final mapper = _mapper;
    if (page == null || mapper == null || !_controller.isReady) return;
    for (final n in [page, page + 1, page - 1]) {
      if (n < 1 || n > _controller.pageCount || _mappedPages.containsKey(n)) {
        continue;
      }
      mapper.page(_controller.pages[n - 1]).then((mapped) {
        if (!mounted || !identical(mapper, _mapper)) return;
        _mappedPages[n] = mapped;
        _refreshMarks();
      }, onError: (Object _) {});
    }
  }

  void _refreshMarks() {
    final annotations =
        ref.read(annotationsProvider(widget.bookId)).valueOrNull ??
        const <Annotation>[];
    _marks
      ..clear()
      ..addAll({
        for (final e in _mappedPages.entries) e.key: e.value.marks(annotations),
      });
    if (_controller.isReady) _controller.invalidate();
  }

  void _paintMarks(Canvas canvas, Rect pageRect, PdfPage page) {
    if (_isLocked(page.pageNumber)) return;
    final marks = _marks[page.pageNumber];
    if (marks == null) return;
    // Multiplied, so the print shows through as on a highlighter.
    final paint = Paint()..blendMode = BlendMode.multiply;
    for (final m in marks) {
      paint.color = highlightSwatch(
        m.annotation.color ?? HighlightColor.amber,
        dark: false,
      );
      for (final box in m.boxes) {
        canvas.drawRect(
          box.toRectInDocument(page: page, pageRect: pageRect).inflate(1),
          paint,
        );
      }
    }
  }

  /// The highlight at [position] (document coordinates), if any.
  PdfPageMark? _markAt(Offset position) {
    for (final MapEntry(key: n, value: marks) in _marks.entries) {
      if (_isLocked(n) || n > _controller.pageCount) continue;
      final pageRect = _controller.layout.pageLayouts[n - 1];
      if (!pageRect.contains(position)) continue;
      final page = _controller.pages[n - 1];
      for (final m in marks) {
        for (final box in m.boxes) {
          if (box
              .toRectInDocument(page: page, pageRect: pageRect)
              .inflate(2)
              .contains(position)) {
            return m;
          }
        }
      }
    }
    return null;
  }

  /// A tap on a highlight opens it, with its notes.
  bool _onGeneralTap(
    BuildContext context,
    PdfViewerController controller,
    PdfViewerGeneralTapHandlerDetails details,
  ) {
    if (details.type != PdfViewerGeneralTapType.tap ||
        details.tapOn == PdfViewerPart.selectedText) {
      return false;
    }
    final mark = _markAt(details.documentPosition);
    if (mark == null) return false;
    _showNotes(only: mark.annotation);
    return true;
  }

  /// Adds Highlight to the selected text's menu. Nothing is offered for
  /// text on covered pages.
  void _customizeMenu(
    PdfViewerContextMenuBuilderParams params,
    List<ContextMenuButtonItem> items,
  ) {
    final selection = params.textSelectionDelegate;
    if (!selection.hasSelectedText) return;
    final pages = [params.a?.page.pageNumber, params.b?.page.pageNumber];
    if (pages.nonNulls.any(_isLocked)) {
      items.clear();
      return;
    }
    items.insertAll(0, [
      ContextMenuButtonItem(
        label: 'Highlight',
        onPressed: () {
          params.dismissContextMenu();
          _highlightSelection(selection);
        },
      ),
      ContextMenuButtonItem(
        label: 'Who is this?',
        onPressed: () async {
          params.dismissContextMenu();
          final text = await selection.getSelectedText();
          if (!mounted) return;
          await showGlossarySheet(
            context,
            bookId: widget.bookId,
            term: isGlossaryTerm(text) ? text : null,
          );
        },
      ),
    ]);
  }

  Future<void> _highlightSelection(PdfTextSelectionDelegate selection) async {
    final mapper = _mapper;
    if (mapper == null || !_controller.isReady) return;
    final ranges = await selection.getSelectedTextRanges();
    if (!mounted || ranges.isEmpty) return;
    if (ranges.any((r) => _isLocked(r.pageNumber))) return;
    final spot = await mapper.spotFor(ranges, (n) => _controller.pages[n - 1]);
    if (!mounted) return;
    if (spot == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'This passage isn’t in the book’s text, so it can’t be '
            'highlighted.',
          ),
        ),
      );
      return;
    }
    final slice = await mapper.chapterText(spot.chapter.chapterIndex);
    if (!mounted) return;
    final printed = ranges.first.pageNumber - _pageOffset;
    await selection.clearTextSelection();
    if (!mounted) return;
    await AnnotationComposerSheet.show(
      context,
      bookId: widget.bookId,
      mode: VirtualHighlightMode(
        text: slice.visibleText.substring(
          spot.start - slice.startCharOffset,
          spot.end - slice.startCharOffset,
        ),
        startCharOffset: spot.start,
        endCharOffset: spot.end,
        chapterIndex: spot.chapter.chapterIndex,
        pageNumber: printed >= 1 ? printed : null,
      ),
    );
  }

  /// Highlights and notes on the page on screen (or just [only]), with a
  /// way to add a note on the page.
  Future<void> _showNotes({Annotation? only}) async {
    final page = _page;
    if (page == null) return;
    final printed = page - _pageOffset;
    final chapters = _mapper?.chapters ?? const <VirtualChapter>[];
    final onPage = {
      for (final ch in chaptersOnPdfPage(chapters, page))
        ch.chapterIndex: pdfPageCharRange(ch, page),
    };
    final drawn = {for (final m in _marks[page] ?? const []) m.annotation.id};
    await showAnnotationThreadsSheet(
      context,
      bookId: widget.bookId,
      title: only != null ? 'Highlight' : 'Notes on this page',
      emptyText:
          'Select text and choose Highlight, or add a note on this page.',
      include: (a) {
        if (only != null) return a.id == only.id;
        if (drawn.contains(a.id)) return true;
        final range = onPage[a.chapterIndex];
        final start = a.startCharOffset;
        if (range != null && start != null) {
          final end = a.endCharOffset ?? start + 1;
          if (start < range.end && end > range.start) return true;
        }
        return printed >= 1 && a.pageNumber == printed;
      },
      footer: only != null
          ? null
          : Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  key: const Key('add_page_note'),
                  icon: const Icon(Icons.note_add_outlined),
                  label: const Text('Add a note on this page'),
                  onPressed: () => AnnotationComposerSheet.show(
                    context,
                    bookId: widget.bookId,
                    mode: NewNoteMode(
                      pageNumber: printed >= 1 ? printed : null,
                    ),
                  ),
                ),
              ),
            ),
    );
  }

  /// Shows page [pageNumber]. pdfrx's paging keeps it filling the view.
  Future<void> _showPage(int pageNumber) async {
    if (!_controller.isReady) return;
    await _controller.goToPage(
      pageNumber: pageNumber,
      duration: const Duration(milliseconds: 250),
    );
  }

  void _turnPage(int by) {
    if (!_controller.isReady) return;
    final count = _controller.pageCount;
    _showPage(((_page ?? 1) + by).clamp(1, count));
  }

  /// Arrow, page and space keys turn pages while a page fills the view.
  bool? _onKey(
    PdfViewerKeyHandlerParams params,
    LogicalKeyboardKey key,
    bool isRealKeyPress,
  ) {
    // Zoomed in, the keys pan around the page instead.
    if (_controller.currentZoom > _controller.coverScale * 1.02) return null;
    if (key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.arrowUp ||
        key == LogicalKeyboardKey.pageUp) {
      _turnPage(-1);
      return true;
    }
    if (key == LogicalKeyboardKey.arrowRight ||
        key == LogicalKeyboardKey.arrowDown ||
        key == LogicalKeyboardKey.pageDown ||
        key == LogicalKeyboardKey.space) {
      _turnPage(1);
      return true;
    }
    return null;
  }

  Future<void> _load(VirtualCopy copy) async {
    final key = bookFileKey(copy);
    if (_loadingKey == key) return;
    _loadingKey = key;
    final cached = cachedBookFile(copy);
    if (cached != null) {
      setState(() => _bytes = cached);
      return;
    }
    setState(() {
      _bytes = null;
      _error = null;
      _progress = null;
    });
    try {
      final bytes = await downloadBookFile(
        ref,
        widget.bookId,
        copy,
        onProgress: (p) {
          if (mounted) setState(() => _progress = p);
        },
      );
      if (mounted && _loadingKey == key) setState(() => _bytes = bytes);
    } catch (e) {
      // Stays failed until the reader retries.
      if (mounted && _loadingKey == key) setState(() => _error = e);
    }
  }

  Future<void> _enableReadAhead() async {
    final ok = await confirmReadAhead(context);
    if (ok && mounted) setState(() => _readAhead = true);
  }

  Future<void> _showChapters(List<VirtualChapter> chapters, int limit) async {
    final page = await showModalBottomSheet<int>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => ListView(
        shrinkWrap: true,
        children: [
          for (final ch in chapters)
            if (ch.startPdfPage != null)
              ListTile(
                title: Text(ch.title),
                trailing: !_readAhead && ch.startPdfPage! > limit
                    ? const Icon(Icons.lock_outline_rounded, size: 18)
                    : Text('${ch.startPdfPage}'),
                selected:
                    _page != null &&
                    _page! >= ch.startPdfPage! &&
                    _page! <= (ch.endPdfPage ?? ch.startPdfPage!),
                onTap: () => Navigator.pop(ctx, ch.startPdfPage),
              ),
        ],
      ),
    );
    if (page != null) await _showPage(page);
  }

  /// Switches to the chapter text, near the page on screen.
  void _openTextView(List<VirtualChapter> chapters) {
    final page = _page ?? widget.initialPdfPage ?? 1;
    final chapter = chapterForPdfPage(chapters, page) ?? chapters.firstOrNull;
    if (chapter == null) return;
    final at = charForPdfPage(chapter, page);
    replaceBookPage(
      context,
      '/books/${widget.bookId}/chapters/${chapter.chapterIndex}?at=$at',
    );
  }

  @override
  Widget build(BuildContext context) {
    final overviewAsync = ref.watch(virtualCopyProvider(widget.bookId));
    final book = ref.watch(bookDetailProvider(widget.bookId)).valueOrNull;
    final overview = overviewAsync.valueOrNull;
    final copy = overview?.virtualCopy;
    final offset = copy?.pdfPageOffset ?? 0;
    final limit = spoilerSafePdfPageLimit(
      bookmarkPage: book?.currentBookmark?.pageNumber,
      pdfPageOffset: offset,
    );

    if (copy != null && copy.format == VirtualCopyFormat.pdf) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _load(copy);
      });
    }

    _limit = limit;
    _pageOffset = offset;
    if (overview != null) _mapperFor(overview.chapters);
    ref.listen(annotationsProvider(widget.bookId), (_, _) => _refreshMarks());

    final page = _page;
    final printed = page == null ? null : page - offset;
    final theme = Theme.of(context);
    final pastBookmark =
        page != null && page > limit && printed != null && printed >= 1;

    return PopScope(
      canPop: _askedToMove || !pastBookmark,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _onLeave();
      },
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Original pages'),
          bottom: page == null
              ? null
              : PreferredSize(
                  preferredSize: const Size.fromHeight(20),
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Text(
                      [
                        'PDF page $page of ${_pageCount ?? '?'}',
                        if (printed != null && printed >= 1)
                          'book page $printed',
                      ].join(' · '),
                      style: theme.textTheme.labelMedium,
                    ),
                  ),
                ),
          actions: [
            // Same order as the chapter text's bar: contents, then the
            // switch to the other view, so neither moves when switching.
            if (overview != null)
              IconButton(
                key: const Key('original_chapters'),
                tooltip: 'Chapters',
                icon: const Icon(Icons.toc_rounded),
                // Shown (disabled) while the pages load, so the buttons
                // after it don't shift.
                onPressed: _bytes == null
                    ? null
                    : () => _showChapters(overview.chapters, limit),
              ),
            if (overview != null && overview.chapters.isNotEmpty)
              IconButton(
                key: const Key('open_text_view'),
                tooltip: 'Text view',
                icon: const Icon(Icons.article_outlined),
                onPressed: () => _openTextView(overview.chapters),
              ),
            if (_bytes != null)
              IconButton(
                key: const Key('original_notes'),
                tooltip: 'Notes on this page',
                icon: const Icon(Icons.edit_note_rounded),
                onPressed: page == null || _isLocked(page) ? null : _showNotes,
              ),
            if (_bytes != null)
              BookmarkPageButton(
                isBookmarked:
                    printed != null &&
                    book?.currentBookmark?.pageNumber == printed,
                onPressed: printed == null || printed < 1
                    ? null
                    : _bookmarkPage,
              ),
            if (_bytes != null)
              IconButton(
                key: const Key('original_read_ahead'),
                tooltip: _readAhead
                    ? 'Hide pages past my bookmark'
                    : 'Show pages past my bookmark',
                icon: Icon(
                  _readAhead
                      ? Icons.visibility_off_outlined
                      : Icons.visibility_outlined,
                ),
                onPressed: _readAhead
                    ? () => setState(() => _readAhead = false)
                    : _enableReadAhead,
              ),
          ],
        ),
        body: overviewAsync.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (e, _) => ErrorState(
            title: 'Couldn’t load this book',
            error: e,
            onRetry: () => ref.invalidate(virtualCopyProvider(widget.bookId)),
          ),
          data: (overview) {
            if (overview == null) {
              return const CenteredMessage(
                'This book has no virtual copy yet.',
              );
            }
            if (overview.virtualCopy.format != VirtualCopyFormat.pdf) {
              return const CenteredMessage(
                'Original pages are available for PDF and EPUB books.',
              );
            }
            if (_error != null) {
              return ErrorState(
                title: 'Couldn’t download the book file',
                error: _error!,
                onRetry: () {
                  _loadingKey = null;
                  _load(overview.virtualCopy);
                },
              );
            }
            final bytes = _bytes;
            if (bytes == null) return BookDownloadProgress(progress: _progress);
            final bookmarkPdfPage = book?.currentBookmark == null
                ? null
                : limit;
            final start = widget.initialPdfPage ?? bookmarkPdfPage ?? 1;
            return _viewer(bytes, start, limit, theme);
          },
        ),
      ),
    );
  }

  Widget _viewer(Uint8List bytes, int start, int limit, ThemeData theme) =>
      PdfViewer.data(
        bytes,
        sourceName: 'book-${widget.bookId}.pdf',
        controller: _controller,
        initialPageNumber: _readAhead || start <= limit ? start : limit,
        params: PdfViewerParams(
          backgroundColor: theme.colorScheme.surfaceContainerHighest,
          // One page at a time, each fitting the view: flicks and wheel
          // notches turn a page, and zoomed in, panning stops at its edge.
          layoutStrategy: const SequentialPagesLayout(
            scrollDirection: Axis.horizontal,
            margin: 6,
            spacing: 0,
            fitMode: PdfFitMode.fit,
          ),
          paging: const PdfPaging(),
          onKey: _onKey,
          textSelectionParams: const PdfTextSelectionParams(
            // Highlight is in the menu, so show it once text is selected.
            showContextMenuAutomatically: true,
          ),
          customizeContextMenuItems: _customizeMenu,
          onGeneralTap: _onGeneralTap,
          pagePaintCallbacks: _paintCallbacks,
          onViewerReady: (document, controller) {
            setState(() {
              _pageCount = document.pages.length;
              _page = controller.pageNumber;
            });
            _mapPagesNear(controller.pageNumber);
          },
          onPageChanged: (n) {
            setState(() => _page = n);
            _mapPagesNear(n);
          },
          pageOverlaysBuilder: (context, pageRect, pdfPage) => [
            if (!_readAhead && pdfPage.pageNumber > limit)
              Positioned.fill(
                child: IgnorePointer(
                  child: LockedPage(
                    key: Key('locked_page_${pdfPage.pageNumber}'),
                  ),
                ),
              ),
          ],
        ),
      );
}
