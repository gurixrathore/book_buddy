import 'dart:async';

import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_epub_viewer/flutter_epub_viewer.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/book_pages.dart';
import '../../core/api_client.dart';
import '../../core/widgets/error_state.dart';
import '../glossary/glossary_sheet.dart';
import '../notebook/annotation_composer_sheet.dart';
import '../notebook/annotation_style.dart';
import '../notebook/annotation_threads_sheet.dart';
import 'epub_page_script.dart';
import 'epub_text_mapping.dart';
import 'original_book_common.dart';

/// An EPUB as its publisher styled it, one page at a time, with pages past
/// the reader's bookmark covered until they choose to read ahead. Selected
/// text can be highlighted, saved highlights are drawn on the page, and the
/// page's notes are a tap away.
class EpubBookScreen extends ConsumerStatefulWidget {
  const EpubBookScreen({
    super.key,
    required this.bookId,
    this.initialCharOffset,
  });

  final String bookId;

  /// Book-wide character to open at; defaults to the bookmark.
  final int? initialCharOffset;

  @override
  ConsumerState<EpubBookScreen> createState() => _EpubBookScreenState();
}

/// The last spot the bookmark allows (book-wide character), or 0 without
/// one.
int spoilerSafeCharLimit(VirtualCopyOverview overview) =>
    overview.currentAlignment?.resolvedCharOffset ?? 0;

/// The book page (of [totalPages]) holding character [charOffset] of
/// [totalChars], by its share of the text. Only the very end is the last
/// page, since saving a bookmark there marks the book finished.
int bookPageForChar(
  int charOffset, {
  required int totalChars,
  required int? totalPages,
}) {
  if (totalPages == null || totalPages <= 1 || totalChars <= 0) return 1;
  if (charOffset >= totalChars) return totalPages;
  final page = (charOffset / totalChars * totalPages).ceil();
  return page.clamp(1, totalPages - 1);
}

/// The chapter holding book-wide character [charOffset].
VirtualChapter? chapterForChar(List<VirtualChapter> chapters, int charOffset) {
  VirtualChapter? found;
  for (final ch in chapters) {
    if (ch.startCharOffset <= charOffset) found = ch;
  }
  return found ?? chapters.firstOrNull;
}

class _EpubBookScreenState extends ConsumerState<EpubBookScreen> {
  final _controller = EpubController();
  Uint8List? _bytes;
  Object? _error;
  double? _progress;
  String? _loadingKey;
  bool _readAhead = false;

  /// The viewer's page has our helpers and shows the starting spot.
  bool _positioned = false;

  /// Setting up has started. The viewer's "loaded" callback is epub.js's
  /// `displayed` event, which fires again whenever pages from another part
  /// of the book are shown: setting up again would jump back to the start.
  bool _settingUp = false;

  /// Spine index of each chapter's file.
  final _spineOf = <int, int>{};

  /// Lined-up text of chapters already looked at, by chapter index.
  final _alignments = <int, Future<ChapterAlignment>>{};

  /// The stored text of chapters already looked at, by chapter index.
  final _slices = <int, ChapterContentSlice>{};

  /// The text selected on the page, where it is, and where it sits in the
  /// view (for the Highlight button).
  ({String cfi, String text, Rect rect})? _selection;

  /// Highlights drawn on the pages: the CFI range of each, by a key that
  /// changes when the highlight does, and the highlight each range shows.
  final _drawn = <String, String>{};
  final _markOwners = <String, String>{};
  int _markRuns = 0;

  /// The last spot the bookmark allows (book-wide character).
  int _limit = 0;

  /// The page on screen: its chapter and where it starts (book-wide).
  VirtualChapter? _chapter;
  int? _pageChar;
  int? _pageEndChar;

  /// The book's page count, as of the last build.
  int? _totalPages;

  /// Set once the reader has been asked about moving the bookmark on
  /// leaving, so they are asked only once.
  bool _askedToMove = false;

  /// Where the page on screen ends (the bookmark's spot when saved here).
  int? get _pageEnd => _pageEndChar ?? _pageChar;

  /// The book page holding character [charOffset], by its share of the
  /// text.
  int _bookPageFor(VirtualCopyOverview overview, int charOffset) =>
      bookPageForChar(
        charOffset,
        totalChars: overview.chapters.lastOrNull?.endCharOffset ?? 0,
        totalPages: _totalPages,
      );

  /// Asks the glossary about the selected [text].
  Future<void> _whoIsThis(String text) async {
    _controller.clearSelection();
    if (!mounted) return;
    setState(() => _selection = null);
    await showGlossarySheet(context, bookId: widget.bookId, term: text);
  }

  /// Moves the bookmark to the end of the page on screen.
  Future<void> _bookmarkPage(VirtualCopyOverview overview) async {
    final end = _pageEnd;
    if (end == null) return;
    await saveReaderBookmark(
      context,
      ref,
      bookId: widget.bookId,
      pageNumber: _bookPageFor(overview, end),
      charOffset: end,
    );
  }

  /// On leaving a page past the bookmark, offers to move the bookmark there.
  Future<void> _onLeave() async {
    final overview = ref.read(virtualCopyProvider(widget.bookId)).valueOrNull;
    final end = _pageEnd;
    if (overview == null || end == null) return;
    setState(() => _askedToMove = true);
    final move = await askToMoveBookmark(context, _bookPageFor(overview, end));
    if (!mounted) return;
    if (move == null) {
      setState(() => _askedToMove = false);
      return;
    }
    if (move) await _bookmarkPage(overview);
    if (mounted) Navigator.of(context).maybePop();
  }

  int? _chapterPage;
  int? _chapterPages;
  int _relocations = 0;
  DateTime _lastWheelTurn = DateTime(0);
  final _focus = FocusNode();

  /// On macOS the viewer doesn't report selections, so they are asked for.
  Timer? _selectionPoll;
  bool _polling = false;

  void _startSelectionPoll() {
    if (defaultTargetPlatform != TargetPlatform.macOS) return;
    _selectionPoll ??= Timer.periodic(
      const Duration(milliseconds: 400),
      (_) => _pollSelection(),
    );
  }

  Future<void> _pollSelection() async {
    if (_polling || !_positioned || !mounted) return;
    _polling = true;
    try {
      final at = await _call('bbSelection');
      if (!mounted) return;
      if (at is Map) {
        final cfi = at['cfi'] as String;
        if (_selection?.cfi != cfi) {
          _onSelection(
            at['text'] as String,
            cfi,
            Rect.fromLTWH(
              (at['left'] as num).toDouble(),
              (at['top'] as num).toDouble(),
              (at['width'] as num).toDouble(),
              (at['height'] as num).toDouble(),
            ),
          );
        }
      } else {
        _clearSelection();
      }
    } catch (_) {
      // Asked again shortly.
    } finally {
      _polling = false;
    }
  }

  @override
  void dispose() {
    _selectionPoll?.cancel();
    _focus.dispose();
    super.dispose();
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

  /// A number from the viewer's page: on macOS every number comes back as
  /// a double.
  static int _int(Object? value) => (value as num).toInt();

  Future<dynamic> _call(String name, [List<dynamic> args = const []]) =>
      _controller.webViewController!
          .callAsync(name, args)
          .timeout(const Duration(seconds: 20));

  /// [chapter]'s stored text lined up with the same chapter as rendered.
  Future<ChapterAlignment> _alignment(VirtualChapter chapter) =>
      _alignments[chapter.chapterIndex] ??= () async {
        final slice = await ref.read(
          chapterSliceProvider((
            bookId: widget.bookId,
            chapterIndex: chapter.chapterIndex,
            // The whole chapter: the file itself is already on the device.
            readAhead: true,
          )).future,
        );
        _slices[chapter.chapterIndex] = slice;
        final rendered = await _call('bbChapterKey', [
          _spineOf[chapter.chapterIndex],
        ]);
        return ChapterAlignment(TextKey(slice.visibleText), rendered as String);
      }();

  /// Called once the book is open: installs the helpers, finds each
  /// chapter's file and shows the starting spot.
  Future<void> _onEpubLoaded(VirtualCopyOverview overview) async {
    if (_settingUp) return;
    _settingUp = true;
    try {
      await _call('eval', [epubPageScript]);
      final spine = (await _call('bbSpine') as List)
          .cast<Map<dynamic, dynamic>>();
      for (final ch in overview.chapters) {
        final path = ch.sourcePath;
        if (path == null) continue;
        for (final item in spine) {
          final url = item['url'] as String;
          if (url == path || url.endsWith('/$path')) {
            _spineOf[ch.chapterIndex] = _int(item['index']);
            break;
          }
        }
      }
      final limit = spoilerSafeCharLimit(overview);
      var start = widget.initialCharOffset ?? limit;
      if (!_readAhead && start > limit) start = limit;
      await _showChar(overview.chapters, start);
    } catch (_) {
      // Stays at the book's first page.
    }
    if (mounted) setState(() => _positioned = true);
    _startSelectionPoll();
    await _updatePosition(overview);
    await _refreshMarks(overview);
  }

  /// Shows the page holding book-wide character [charOffset].
  Future<void> _showChar(List<VirtualChapter> chapters, int charOffset) async {
    final chapter = chapterForChar(
      chapters.where((c) => _spineOf.containsKey(c.chapterIndex)).toList(),
      charOffset,
    );
    if (chapter == null) return;
    final alignment = await _alignment(chapter);
    final index = alignment.renderedForChar(
      (charOffset - chapter.startCharOffset).clamp(
        0,
        chapter.endCharOffset - chapter.startCharOffset,
      ),
    );
    await _call('bbDisplay', [_spineOf[chapter.chapterIndex], index]);
  }

  /// Works out where the page on screen starts in the stored text.
  Future<void> _updatePosition(VirtualCopyOverview overview) async {
    final token = ++_relocations;
    try {
      final at = await _call('bbPageStart');
      if (at is! Map || token != _relocations) return;
      final spineIndex = _int(at['index']);
      final chapterIndex = _spineOf.entries
          .where((e) => e.value == spineIndex)
          .firstOrNull
          ?.key;
      final chapter = overview.chapters
          .where((c) => c.chapterIndex == chapterIndex)
          .firstOrNull;
      if (chapter == null) {
        if (mounted) setState(() => _chapter = null);
        return;
      }
      final alignment = await _alignment(chapter);
      if (token != _relocations || !mounted) return;
      setState(() {
        _chapter = chapter;
        _pageChar =
            chapter.startCharOffset +
            alignment.charForRendered(_int(at['keyIndex']));
        final end = at['endKeyIndex'];
        _pageEndChar = end is num
            ? chapter.startCharOffset + alignment.charForRendered(end.toInt())
            : null;
      });
    } catch (_) {
      // Keeps the last known spot.
    }
  }

  /// Draws the reader's highlights in chapters this book shows, and takes
  /// away ones deleted or changed.
  Future<void> _refreshMarks(VirtualCopyOverview overview) async {
    if (!_positioned) return;
    final run = ++_markRuns;
    final annotations =
        ref.read(annotationsProvider(widget.bookId)).valueOrNull ??
        const <Annotation>[];
    final wanted = <String, Annotation>{
      for (final a in annotations)
        if (a.kind == AnnotationKind.highlight &&
            a.parentAnnotationId == null &&
            a.startCharOffset != null &&
            a.endCharOffset != null &&
            _spineOf.containsKey(a.chapterIndex))
          '${a.id}|${a.startCharOffset}|${a.endCharOffset}|${a.color?.name}': a,
    };
    try {
      for (final key in _drawn.keys.toList()) {
        if (wanted.containsKey(key)) continue;
        final cfi = _drawn.remove(key)!;
        _markOwners.remove(cfi);
        await _call('bbUnmark', [cfi]);
      }
      for (final MapEntry(:key, value: a) in wanted.entries) {
        if (_drawn.containsKey(key)) continue;
        final chapter = overview.chapters
            .where((c) => c.chapterIndex == a.chapterIndex)
            .firstOrNull;
        if (chapter == null) continue;
        final alignment = await _alignment(chapter);
        if (run != _markRuns || !mounted) return;
        final cfi = await _call('bbRangeCfi', [
          _spineOf[chapter.chapterIndex],
          alignment.renderedForChar(
            a.startCharOffset! - chapter.startCharOffset,
          ),
          alignment.renderedForChar(a.endCharOffset! - chapter.startCharOffset),
        ]);
        if (run != _markRuns || !mounted) return;
        if (cfi is! String) continue;
        final color = highlightSwatch(
          a.color ?? HighlightColor.amber,
          dark: false,
        );
        await _call('bbMark', [cfi, _cssColor(color)]);
        _drawn[key] = cfi;
        _markOwners[cfi] = a.id;
      }
    } catch (_) {
      // Tried again when the highlights next change.
    }
  }

  static String _cssColor(Color c) {
    String hex(double v) =>
        (v * 255).round().clamp(0, 255).toRadixString(16).padLeft(2, '0');
    return '#${hex(c.r)}${hex(c.g)}${hex(c.b)}';
  }

  void _onSelection(String text, String cfi, Rect rect) {
    if (!mounted) return;
    setState(() => _selection = (cfi: cfi, text: text, rect: rect));
  }

  void _clearSelection() {
    if (_selection == null) return;
    setState(() => _selection = null);
  }

  static final _closing = RegExp(r'''[.,;:!?)\]'"’”…]''');

  /// Opens the composer for the selected passage, as it is in the stored
  /// text.
  Future<void> _highlightSelection(VirtualCopyOverview overview) async {
    final selection = _selection;
    if (selection == null) return;
    void cannot() {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'This passage isn’t in the book’s text, so it can’t be '
            'highlighted.',
          ),
        ),
      );
    }

    try {
      final keys = await _call('bbRangeKeys', [selection.cfi]);
      if (keys is! Map) return cannot();
      final spineIndex = _int(keys['index']);
      final chapter = overview.chapters
          .where((c) => _spineOf[c.chapterIndex] == spineIndex)
          .firstOrNull;
      if (chapter == null) return cannot();
      final alignment = await _alignment(chapter);
      final slice = _slices[chapter.chapterIndex];
      final from = _int(keys['start']);
      final to = _int(keys['end']);
      final range = alignment.storedRangeFor(from, to);
      // Most of what was selected must be in the stored text.
      if (slice == null || range == null || range.matches * 2 < to - from) {
        return cannot();
      }
      final text = slice.visibleText;
      var end = range.end;
      if (_closing.hasMatch(
        selection.text.trimRight().characters.lastOrNull ?? '',
      )) {
        while (end < text.length && _closing.hasMatch(text[end])) {
          end++;
        }
      }
      final start = chapter.startCharOffset + range.start;
      if (!_readAhead && start > _limit) return;
      _controller.clearSelection();
      _clearSelection();
      if (!mounted) return;
      await AnnotationComposerSheet.show(
        context,
        bookId: widget.bookId,
        mode: VirtualHighlightMode(
          text: text.substring(range.start, end),
          startCharOffset: start,
          endCharOffset: chapter.startCharOffset + end,
          chapterIndex: chapter.chapterIndex,
        ),
      );
    } catch (_) {
      cannot();
    }
  }

  void _onAnnotationClicked(String cfi) {
    final id = _markOwners[cfi];
    if (id == null) return;
    final annotation = ref
        .read(annotationsProvider(widget.bookId))
        .valueOrNull
        ?.where((a) => a.id == id)
        .firstOrNull;
    if (annotation != null) _showNotes(only: annotation);
  }

  /// Highlights and notes on the page on screen (or just [only]), with a
  /// way to add a note on the page.
  Future<void> _showNotes({Annotation? only}) async {
    final chapter = _chapter;
    final pageStart = _pageChar;
    final pageEnd = _pageEndChar ?? pageStart;
    await showAnnotationThreadsSheet(
      context,
      bookId: widget.bookId,
      title: only != null ? 'Highlight' : 'Notes on this page',
      emptyText:
          'Select text and choose Highlight, or add a note on this page.',
      include: (a) {
        if (only != null) return a.id == only.id;
        final start = a.startCharOffset;
        if (start == null || pageStart == null || pageEnd == null) {
          return false;
        }
        final end = a.endCharOffset ?? start + 1;
        // A note kept on a page covers the page; a passage counts where
        // it starts, so it is listed once.
        return a.kind == AnnotationKind.note
            ? start < pageEnd && end > pageStart
            : start >= pageStart &&
                  start < (pageEnd > pageStart ? pageEnd : pageStart + 1);
      },
      footer: only != null || chapter == null || pageStart == null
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
                      chapterIndex: chapter.chapterIndex,
                      chapterLabel: chapter.title,
                      startCharOffset: pageStart,
                      endCharOffset: pageEnd != null && pageEnd > pageStart
                          ? pageEnd
                          : pageStart + 1,
                    ),
                  ),
                ),
              ),
            ),
    );
  }

  void _onRelocated(VirtualCopyOverview overview, EpubLocation location) {
    _selection = null;
    setState(() {
      _chapterPage = location.chapterPage;
      _chapterPages = location.chapterTotalPages;
    });
    if (_positioned) _updatePosition(overview);
  }

  bool get _canTurn => _positioned && _controller.webViewController != null;

  void _turnPage(int by) {
    if (!_canTurn) return;
    by > 0 ? _controller.next() : _controller.prev();
  }

  void _onPointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    final d = event.scrollDelta;
    final amount = d.dy.abs() >= d.dx.abs() ? d.dy : d.dx;
    final now = DateTime.now();
    if (amount.abs() < 4 ||
        now.difference(_lastWheelTurn) < const Duration(milliseconds: 350)) {
      return;
    }
    _lastWheelTurn = now;
    _turnPage(amount.sign.toInt());
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.arrowUp ||
        key == LogicalKeyboardKey.pageUp) {
      _turnPage(-1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight ||
        key == LogicalKeyboardKey.arrowDown ||
        key == LogicalKeyboardKey.pageDown ||
        key == LogicalKeyboardKey.space) {
      _turnPage(1);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  Future<void> _enableReadAhead() async {
    final ok = await confirmReadAhead(context);
    if (ok && mounted) setState(() => _readAhead = true);
  }

  Future<void> _showChapters(VirtualCopyOverview overview) async {
    final limit = spoilerSafeCharLimit(overview);
    final picked = await showModalBottomSheet<VirtualChapter>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => ListView(
        shrinkWrap: true,
        children: [
          for (final ch in overview.chapters)
            if (_spineOf.containsKey(ch.chapterIndex))
              ListTile(
                title: Text(ch.title),
                trailing: !_readAhead && ch.startCharOffset > limit
                    ? const Icon(Icons.lock_outline_rounded, size: 18)
                    : null,
                selected: _chapter?.chapterIndex == ch.chapterIndex,
                onTap: () => Navigator.pop(ctx, ch),
              ),
        ],
      ),
    );
    if (picked != null) {
      await _call('bbDisplay', [_spineOf[picked.chapterIndex], 0]);
    }
  }

  /// Switches to the chapter text at the start of the page on screen.
  void _openTextView(VirtualCopyOverview overview) {
    final at =
        _pageChar ?? widget.initialCharOffset ?? spoilerSafeCharLimit(overview);
    final chapter =
        (_pageChar != null ? _chapter : null) ??
        chapterForChar(overview.chapters, at);
    if (chapter == null) return;
    replaceBookPage(
      context,
      '/books/${widget.bookId}/chapters/${chapter.chapterIndex}?at=$at',
    );
  }

  @override
  Widget build(BuildContext context) {
    final overviewAsync = ref.watch(virtualCopyProvider(widget.bookId));
    final overview = overviewAsync.valueOrNull;
    final copy = overview?.virtualCopy;
    if (copy != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _load(copy);
      });
    }
    final theme = Theme.of(context);
    final page = _chapterPage;
    if (overview != null) _limit = spoilerSafeCharLimit(overview);
    ref.listen(annotationsProvider(widget.bookId), (_, _) {
      final current = ref.read(virtualCopyProvider(widget.bookId)).valueOrNull;
      if (current != null) _refreshMarks(current);
    });
    final pageLocked = !_readAhead && _pageChar != null && _pageChar! > _limit;
    _totalPages = ref
        .watch(bookDetailProvider(widget.bookId))
        .valueOrNull
        ?.totalPages;
    final pageStart = _pageChar;
    final pastBookmark = pageStart != null && pageStart > _limit;
    final bookmarkedHere =
        pageStart != null &&
        overview?.currentAlignment != null &&
        _limit >= pageStart &&
        _limit <= (_pageEnd ?? pageStart);

    return PopScope(
      canPop: _askedToMove || !pastBookmark,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _onLeave();
      },
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Original pages'),
          // Always there, so the viewer keeps its size when the first page
          // number arrives: a resize makes epub.js show its last place again,
          // undoing the jump to the reader's place.
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(20),
            child: Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text(
                page == null
                    ? ''
                    : [
                        if (_chapter != null) _chapter!.title,
                        'page $page of ${_chapterPages ?? '?'}',
                      ].join(' · '),
                overflow: TextOverflow.ellipsis,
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
                onPressed: _positioned ? () => _showChapters(overview) : null,
              ),
            if (overview != null && overview.chapters.isNotEmpty)
              IconButton(
                key: const Key('open_text_view'),
                tooltip: 'Text view',
                icon: const Icon(Icons.article_outlined),
                onPressed: () => _openTextView(overview),
              ),
            if (_bytes != null)
              IconButton(
                key: const Key('original_notes'),
                tooltip: 'Notes on this page',
                icon: const Icon(Icons.edit_note_rounded),
                onPressed: _pageChar == null || pageLocked ? null : _showNotes,
              ),
            if (_bytes != null)
              BookmarkPageButton(
                isBookmarked: bookmarkedHere,
                onPressed: overview == null || _pageEnd == null
                    ? null
                    : () => _bookmarkPage(overview),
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
            final locked = pageLocked;
            final selection = locked ? null : _selection;
            return Focus(
              focusNode: _focus,
              autofocus: true,
              onKeyEvent: _onKey,
              child: Listener(
                onPointerSignal: _onPointerSignal,
                child: Stack(
                  children: [
                    Positioned.fill(
                      child: EpubViewer(
                        epubController: _controller,
                        epubSource: EpubSource.fromData(bytes),
                        displaySettings: EpubDisplaySettings(
                          // One page at a time, as in the PDF view.
                          spread: EpubSpread.none,
                          flow: EpubFlow.paginated,
                          snap: true,
                        ),
                        onEpubLoaded: () => _onEpubLoaded(overview),
                        onRelocated: (location) =>
                            _onRelocated(overview, location),
                        onSelection: (text, cfi, rect, _) =>
                            _onSelection(text, cfi, rect),
                        onSelectionChanging: _clearSelection,
                        onDeselection: _clearSelection,
                        onAnnotationClicked: (cfi, _) =>
                            _onAnnotationClicked(cfi),
                      ),
                    ),
                    if (selection != null)
                      _HighlightButton(
                        selection: selection.rect,
                        onPressed: () => _highlightSelection(overview),
                        onWhoIsThis: isGlossaryTerm(selection.text)
                            ? () => _whoIsThis(selection.text)
                            : null,
                      ),
                    if (locked)
                      const Positioned.fill(
                        child: IgnorePointer(
                          child: LockedPage(key: Key('epub_locked_page')),
                        ),
                      ),
                    if (!_positioned)
                      Positioned.fill(
                        child: ColoredBox(
                          color: theme.colorScheme.surface,
                          child: const Center(
                            child: CircularProgressIndicator(),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

/// The Highlight button shown under (or, near the bottom, over) the
/// selected text.
class _HighlightButton extends StatelessWidget {
  const _HighlightButton({
    required this.selection,
    required this.onPressed,
    this.onWhoIsThis,
  });

  final Rect selection;
  final VoidCallback onPressed;

  /// Offered for short selections (a name or idea).
  final VoidCallback? onWhoIsThis;

  @override
  Widget build(BuildContext context) {
    return Positioned.fill(
      child: LayoutBuilder(
        builder: (context, box) {
          const height = 40.0;
          final width = onWhoIsThis == null ? 132.0 : 280.0;
          final below = selection.bottom + 8;
          final top = below + height <= box.maxHeight
              ? below
              : (selection.top - height - 8).clamp(0.0, box.maxHeight - height);
          final left = (selection.center.dx - width / 2).clamp(
            8.0,
            (box.maxWidth - width - 8).clamp(8.0, double.infinity),
          );
          return Stack(
            children: [
              Positioned(
                left: left,
                top: top,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    FilledButton.icon(
                      key: const Key('epub_highlight_selection'),
                      onPressed: onPressed,
                      icon: const Icon(Icons.border_color_rounded, size: 18),
                      label: const Text('Highlight'),
                    ),
                    if (onWhoIsThis != null) ...[
                      const SizedBox(width: 8),
                      FilledButton.tonalIcon(
                        key: const Key('epub_who_is_this'),
                        onPressed: onWhoIsThis,
                        icon: const Icon(Icons.person_search_rounded, size: 18),
                        label: const Text('Who is this?'),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
