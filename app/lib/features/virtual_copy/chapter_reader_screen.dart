import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/api_client.dart';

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

    return Scaffold(
      appBar: AppBar(
        title: Text(sliceAsync.valueOrNull?.title ?? 'Chapter'),
        actions: [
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
                    SelectableText(
                      slice.visibleText,
                      key: const Key('chapter_text'),
                      style: bodyStyle,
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
