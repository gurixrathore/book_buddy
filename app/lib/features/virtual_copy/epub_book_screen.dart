import 'dart:async';

import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_epub_viewer/flutter_epub_viewer.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/book_pages.dart';
import '../../core/api_client.dart';
import '../../core/widgets/error_state.dart';
import 'epub_page_script.dart';
import 'epub_text_mapping.dart';
import 'original_book_common.dart';

/// An EPUB as its publisher styled it, one page at a time, with pages past
/// the reader's bookmark covered until they choose to read ahead.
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

  /// The page on screen: its chapter and where it starts (book-wide).
  VirtualChapter? _chapter;
  int? _pageChar;
  int? _chapterPage;
  int? _chapterPages;
  int _relocations = 0;
  DateTime _lastWheelTurn = DateTime(0);
  final _focus = FocusNode();

  @override
  void dispose() {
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
            _spineOf[ch.chapterIndex] = item['index'] as int;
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
    await _updatePosition(overview);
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
      final spineIndex = at['index'] as int;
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
            alignment.charForRendered(at['keyIndex'] as int);
      });
    } catch (_) {
      // Keeps the last known spot.
    }
  }

  void _onRelocated(VirtualCopyOverview overview, EpubLocation location) {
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
            return const CenteredMessage('This book has no virtual copy yet.');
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
          final limit = spoilerSafeCharLimit(overview);
          final locked = !_readAhead && _pageChar != null && _pageChar! > limit;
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
                    ),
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
                        child: const Center(child: CircularProgressIndicator()),
                      ),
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
