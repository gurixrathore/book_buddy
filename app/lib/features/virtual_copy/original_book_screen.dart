import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';

import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pdfrx/pdfrx.dart';

import '../../app/book_pages.dart';
import '../../core/api_client.dart';
import '../../core/widgets/error_state.dart';
import 'paged_pdf_layout.dart';
import 'pdf_chapter_mapping.dart';

/// The book in its original layout (PDF pages as published), with pages
/// past the reader's bookmark covered until they choose to read ahead.
class OriginalBookScreen extends ConsumerStatefulWidget {
  const OriginalBookScreen({
    super.key,
    required this.bookId,
    this.initialPdfPage,
  });

  final String bookId;

  /// PDF page to open at (1-based); defaults to the bookmark's page.
  final int? initialPdfPage;

  @override
  ConsumerState<OriginalBookScreen> createState() => _OriginalBookScreenState();
}

/// The last downloaded book file, so moving between the chapter view and
/// this one doesn't download it again.
({String key, Uint8List bytes})? _lastFile;

/// Last PDF page the reader can see without spoilers: the bookmark's
/// printed page moved by the PDF page offset. Without a bookmark, only the
/// pages before the book's page 1 (cover, contents, preface).
int spoilerSafePdfPageLimit({int? bookmarkPage, required int pdfPageOffset}) {
  final limit = (bookmarkPage ?? 0) + pdfPageOffset;
  return limit < 1 ? 1 : limit;
}

class _OriginalBookScreenState extends ConsumerState<OriginalBookScreen> {
  final _controller = PdfViewerController();
  Uint8List? _bytes;
  Object? _error;
  double? _progress;
  String? _loadingKey;
  bool _readAhead = false;
  int? _page;
  int? _pageCount;

  /// Pages one at a time, each filling the view.
  final _paged = PagedPdfLayout();
  late final _physics = PagedScrollPhysics(isFitted: _isFitted);
  DateTime _lastWheelTurn = DateTime(0);

  int? _currentPage() => _page;

  /// Whether a whole page fills the view (not zoomed in).
  bool _isFitted() =>
      !_controller.isReady ||
      PagedPdfLayout.isFitted(
        _controller.layout,
        _controller.viewSize,
        _controller.currentZoom,
      );

  int _pageOnScreen() => PagedPdfLayout.pageAt(
    _controller.layout,
    _controller.viewSize,
    _controller.value,
  );

  /// Shows page [pageNumber] filling the view.
  Future<void> _showPage(int pageNumber) async {
    if (!_controller.isReady) return;
    await _controller.goTo(
      PagedPdfLayout.matrixForPage(
        _controller.layout,
        _controller.viewSize,
        pageNumber,
      ),
      duration: const Duration(milliseconds: 250),
    );
  }

  void _turnPage(int by) {
    if (!_controller.isReady) return;
    final count = _controller.layout.pageLayouts.length;
    _showPage((_pageOnScreen() + by).clamp(1, count));
  }

  /// Fast flicks are turned into whole pages by [_physics]; a slow drag (or
  /// a pinch back out to the whole page) settles on the nearest page.
  void _onInteractionEnd(ScaleEndDetails details) {
    final pinch = details.pointerCount > 1;
    if (!pinch &&
        details.velocity.pixelsPerSecond.distance > _physics.minFlingVelocity) {
      return;
    }
    Future<void>.delayed(Duration(milliseconds: pinch ? 300 : 0), () {
      if (mounted && _controller.isReady && _isFitted()) {
        _showPage(_pageOnScreen());
      }
    });
  }

  /// Mouse wheel: turns pages while a page fills the view, pans when
  /// zoomed in.
  void _onPointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || !_controller.isReady) return;
    if (HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isMetaPressed) {
      return; // Zoom gestures stay with the viewer.
    }
    final d = event.scrollDelta;
    if (_isFitted()) {
      final amount = d.dy.abs() >= d.dx.abs() ? d.dy : d.dx;
      final now = DateTime.now();
      if (amount.abs() < 4 ||
          now.difference(_lastWheelTurn) < const Duration(milliseconds: 350)) {
        return;
      }
      _lastWheelTurn = now;
      _turnPage(amount.sign.toInt());
    } else {
      final moved = _controller.value.clone()
        ..translateByDouble(
          -d.dx / _controller.currentZoom,
          -d.dy / _controller.currentZoom,
          0,
          1,
        );
      _controller.value = _controller.calcMatrixForClampedToNearestBoundary(
        moved,
        viewSize: _controller.viewSize,
      );
    }
  }

  /// Arrow, page and space keys turn pages while a page fills the view.
  bool? _onKey(
    PdfViewerKeyHandlerParams params,
    LogicalKeyboardKey key,
    bool isRealKeyPress,
  ) {
    if (!_isFitted()) return null;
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

  /// The page whose middle is nearest the middle of the view.
  int? _pageInView(
    Rect visibleRect,
    List<Rect> pageRects,
    PdfViewerController controller,
  ) {
    if (pageRects.isEmpty) return null;
    var best = 0;
    for (var i = 1; i < pageRects.length; i++) {
      if ((pageRects[i].center.dx - visibleRect.center.dx).abs() <
          (pageRects[best].center.dx - visibleRect.center.dx).abs()) {
        best = i;
      }
    }
    return best + 1;
  }

  Future<void> _load(VirtualCopy copy) async {
    final key = '${copy.id}@${copy.updatedAt.toIso8601String()}';
    if (_loadingKey == key) return;
    _loadingKey = key;
    final cached = _lastFile;
    if (cached != null && cached.key == key) {
      setState(() => _bytes = cached.bytes);
      return;
    }
    setState(() {
      _bytes = null;
      _error = null;
      _progress = null;
    });
    try {
      final bytes = await ref
          .read(apiClientProvider)
          .downloadVirtualCopyFile(
            widget.bookId,
            onProgress: (got, total) {
              if (mounted && total > 0) {
                setState(() => _progress = got / total);
              }
            },
          );
      _lastFile = (key: key, bytes: bytes);
      if (mounted && _loadingKey == key) setState(() => _bytes = bytes);
    } catch (e) {
      // Stays failed until the reader retries.
      if (mounted && _loadingKey == key) setState(() => _error = e);
    }
  }

  Future<void> _enableReadAhead() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Show pages past your bookmark?'),
        content: const Text(
          'These are pages you haven’t reached yet and may include spoilers.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Stay spoiler-safe'),
          ),
          FilledButton(
            key: const Key('confirm_original_read_ahead'),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Show them'),
          ),
        ],
      ),
    );
    if (ok == true && mounted) setState(() => _readAhead = true);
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

    final page = _page;
    final printed = page == null ? null : page - offset;
    final theme = Theme.of(context);

    return Scaffold(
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
                      if (printed != null && printed >= 1) 'book page $printed',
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
            return const _Message('This book has no virtual copy yet.');
          }
          if (overview.virtualCopy.format != VirtualCopyFormat.pdf) {
            return const _Message(
              'Original pages are available for PDF books for now.',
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
          if (bytes == null) {
            return Center(
              child: SizedBox(
                width: 240,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    LinearProgressIndicator(value: _progress),
                    const SizedBox(height: 12),
                    const Text('Downloading the book…'),
                  ],
                ),
              ),
            );
          }
          final bookmarkPdfPage = book?.currentBookmark == null ? null : limit;
          final start = widget.initialPdfPage ?? bookmarkPdfPage ?? 1;
          return LayoutBuilder(
            builder: (context, constraints) {
              // Pages are laid out in slots of the view's shape.
              _paged.viewSize = constraints.biggest;
              return Listener(
                onPointerSignal: _onPointerSignal,
                child: _viewer(bytes, start, limit, theme),
              );
            },
          );
        },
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
          margin: 0,
          layoutPages: _paged.layoutPages,
          sizeDelegateProvider: PagedSizeDelegateProvider(
            currentPage: _currentPage,
          ),
          scrollPhysics: _physics,
          pageAnchor: PdfPageAnchor.center,
          pageAnchorEnd: PdfPageAnchor.center,
          calculateCurrentPageNumber: _pageInView,
          onInteractionEnd: _onInteractionEnd,
          // Wheel scrolling is done by _onPointerSignal; 0 (not null,
          // which turns the wheel into zoom) keeps pdfrx from moving.
          scrollByMouseWheel: 0,
          onKey: _onKey,
          textSelectionParams: const PdfTextSelectionParams(),
          onViewerReady: (document, controller) {
            setState(() {
              _pageCount = document.pages.length;
              _page = controller.pageNumber;
            });
          },
          onPageChanged: (n) => setState(() => _page = n),
          pageOverlaysBuilder: (context, pageRect, pdfPage) => [
            if (!_readAhead && pdfPage.pageNumber > limit)
              Positioned.fill(
                child: IgnorePointer(
                  child: _LockedPage(
                    key: Key('locked_page_${pdfPage.pageNumber}'),
                  ),
                ),
              ),
          ],
        ),
      );
}

class _LockedPage extends StatelessWidget {
  const _LockedPage({super.key});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // Near the top, so it shows while the page's start is on screen.
    return ColoredBox(
      color: scheme.surfaceContainerLow,
      child: Align(
        alignment: const Alignment(0, -0.7),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.lock_outline_rounded, color: scheme.outline),
              const SizedBox(height: 8),
              Text(
                'Past your bookmark',
                textAlign: TextAlign.center,
                style: TextStyle(color: scheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Message extends StatelessWidget {
  const _Message(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Text(text, textAlign: TextAlign.center),
    ),
  );
}
