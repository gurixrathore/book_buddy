import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/book_pages.dart';
import '../../core/api_client.dart';
import '../../core/widgets/markdown_lite.dart';

/// Spoiler-safe AI summaries for one book: the current chapter, everything
/// so far, and the last reading session.
class SummariesScreen extends ConsumerWidget {
  const SummariesScreen({super.key, required this.bookId, this.initialTab = 0});

  final String bookId;
  final int initialTab;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final book = ref.watch(bookDetailProvider(bookId)).valueOrNull;
    final page = book?.currentBookmark?.pageNumber;
    return DefaultTabController(
      length: 3,
      initialIndex: initialTab,
      child: Scaffold(
        appBar: AppBar(
          title: Text(
            book == null ? 'Summaries' : 'Summaries · ${book.title}',
            overflow: TextOverflow.ellipsis,
          ),
          bottom: const TabBar(
            tabs: [
              Tab(key: Key('tab_current_chapter'), text: 'This chapter'),
              Tab(key: Key('tab_up_to_bookmark'), text: 'So far'),
              Tab(key: Key('tab_session_delta'), text: 'Last session'),
            ],
          ),
        ),
        body: Column(
          children: [
            Material(
              color: Theme.of(context).colorScheme.surfaceContainerHighest,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 8,
                ),
                child: Row(
                  children: [
                    const Icon(Icons.shield_moon_outlined, size: 18),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        page == null
                            ? 'Summaries only use text before your bookmark.'
                            : 'Spoiler-safe: only uses text up to your bookmark on page $page.',
                        key: const Key('spoiler_safe_banner'),
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            Expanded(
              child: TabBarView(
                children: [
                  for (final scope in SummaryScope.values)
                    _SummaryTab(bookId: bookId, scope: scope),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SummaryTab extends ConsumerStatefulWidget {
  const _SummaryTab({required this.bookId, required this.scope});

  final String bookId;
  final SummaryScope scope;

  @override
  ConsumerState<_SummaryTab> createState() => _SummaryTabState();
}

class _SummaryTabState extends ConsumerState<_SummaryTab>
    with AutomaticKeepAliveClientMixin {
  bool _busy = false;
  Object? _error;

  @override
  bool get wantKeepAlive => true;

  String get _scopeKey => widget.scope.wireValue;

  Future<void> _generate({required bool refresh}) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref
          .read(apiClientProvider)
          .generateSummary(widget.bookId, widget.scope, refresh: refresh);
      ref.invalidate(summariesProvider(widget.bookId));
    } catch (e) {
      if (mounted) setState(() => _error = e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final summariesAsync = ref.watch(summariesProvider(widget.bookId));
    final existing = summariesAsync.valueOrNull
        ?.where((s) => s.scope == widget.scope)
        .firstOrNull;

    final children = <Widget>[];
    if (_error != null) {
      children.add(
        _ErrorCard(
          error: _error!,
          bookId: widget.bookId,
          onRetry: () => _generate(refresh: false),
        ),
      );
      children.add(const SizedBox(height: 12));
    }

    if (_busy) {
      children.add(_GeneratingCard(scope: widget.scope));
    } else if (summariesAsync.isLoading && existing == null) {
      children.add(
        const Padding(
          padding: EdgeInsets.all(32),
          child: Center(child: CircularProgressIndicator()),
        ),
      );
    } else if (existing == null) {
      children.add(
        _EmptyCard(
          scope: widget.scope,
          onGenerate: () => _generate(refresh: false),
        ),
      );
    } else {
      children.add(
        _SummaryCard(
          summary: existing,
          scopeKey: _scopeKey,
          onUpdate: () => _generate(refresh: false),
          onRegenerate: () => _generate(refresh: true),
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: () async => ref.invalidate(summariesProvider(widget.bookId)),
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
        children: [
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: children,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

({String title, String blurb, IconData icon, String action}) _copyFor(
  SummaryScope scope,
) => switch (scope) {
  SummaryScope.currentChapter => (
    title: 'This chapter',
    blurb:
        'A summary of the chapter you’re in, up to your bookmark (or the whole '
        'chapter if you’ve finished it).',
    icon: Icons.bookmark_outline_rounded,
    action: 'Summarize this chapter',
  ),
  SummaryScope.upToBookmark => (
    title: 'Everything so far',
    blurb:
        'A recap of every chapter up to your bookmark, including your own '
        'highlights and notes. The first one for a long book can take a minute.',
    icon: Icons.auto_stories_outlined,
    action: 'Recap everything so far',
  ),
  SummaryScope.sessionDelta => (
    title: 'Last session',
    blurb:
        'What you read between your previous bookmark and this one, to help '
        'you pick up where you left off.',
    icon: Icons.history_rounded,
    action: 'Recap my last session',
  ),
};

class _EmptyCard extends StatelessWidget {
  const _EmptyCard({required this.scope, required this.onGenerate});

  final SummaryScope scope;
  final VoidCallback onGenerate;

  @override
  Widget build(BuildContext context) {
    final copy = _copyFor(scope);
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(copy.icon, color: theme.colorScheme.primary),
                const SizedBox(width: 8),
                Text(
                  copy.title,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(copy.blurb),
            const SizedBox(height: 16),
            FilledButton.icon(
              key: Key('generate_${scope.wireValue}'),
              onPressed: onGenerate,
              icon: const Icon(Icons.auto_awesome_rounded),
              label: Text(copy.action),
            ),
          ],
        ),
      ),
    );
  }
}

class _GeneratingCard extends StatelessWidget {
  const _GeneratingCard({required this.scope});

  final SummaryScope scope;

  @override
  Widget build(BuildContext context) {
    return Card(
      key: const Key('summary_generating'),
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          children: [
            const CircularProgressIndicator(),
            const SizedBox(height: 16),
            Text(
              scope == SummaryScope.upToBookmark
                  ? 'Summarizing each chapter you’ve read, then writing the recap…'
                  : 'Summarizing…',
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }
}

class _SummaryCard extends StatelessWidget {
  const _SummaryCard({
    required this.summary,
    required this.scopeKey,
    required this.onUpdate,
    required this.onRegenerate,
  });

  final Summary summary;
  final String scopeKey;
  final VoidCallback onUpdate;
  final VoidCallback onRegenerate;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final meta = <String>[
      if (summary.scope == SummaryScope.currentChapter &&
          summary.chapterTitle != null)
        summary.chapterTitle!,
      if (summary.scope != SummaryScope.currentChapter &&
          summary.chapterTitle != null)
        'through ${summary.chapterTitle}',
      if (summary.modelId != null) summary.modelId!,
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (summary.isStale)
          Card(
            key: Key('stale_banner_$scopeKey'),
            color: scheme.tertiaryContainer,
            child: ListTile(
              leading: Icon(
                Icons.update_rounded,
                color: scheme.onTertiaryContainer,
              ),
              title: const Text('Written for an earlier bookmark'),
              subtitle: const Text(
                'You’ve read on since. Update to include it.',
              ),
              trailing: FilledButton.tonal(
                key: Key('update_$scopeKey'),
                onPressed: onUpdate,
                child: const Text('Update'),
              ),
            ),
          ),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (meta.isNotEmpty) ...[
                  Text(
                    meta.join(' · '),
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
                MarkdownLite(
                  summary.contentMarkdown,
                  key: Key('summary_text_$scopeKey'),
                  selectable: true,
                ),
                const SizedBox(height: 16),
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton.icon(
                    key: Key('regenerate_$scopeKey'),
                    onPressed: onRegenerate,
                    icon: const Icon(Icons.refresh_rounded),
                    label: const Text('Regenerate'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _ErrorCard extends StatelessWidget {
  const _ErrorCard({
    required this.error,
    required this.bookId,
    required this.onRetry,
  });

  final Object error;
  final String bookId;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final code = apiErrorCode(error);
    final scheme = Theme.of(context).colorScheme;
    final (String label, VoidCallback action)? fix = switch (code) {
      'ai_invalidKey' => ('Open AI settings', () => context.push('/settings')),
      'no_virtual_copy' => (
        'Link a virtual copy',
        () => openBookPage(context, '/books/$bookId/virtual-copy'),
      ),
      'no_bookmark' ||
      'no_previous_session' ||
      'nothing_read' ||
      'session_too_long' => null,
      _ => ('Try again', onRetry),
    };
    return Card(
      key: const Key('summary_error'),
      color: scheme.errorContainer,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.info_outline_rounded,
                  color: scheme.onErrorContainer,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    describeApiError(error),
                    style: TextStyle(color: scheme.onErrorContainer),
                  ),
                ),
              ],
            ),
            if (fix != null) ...[
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerRight,
                child: FilledButton.tonal(
                  key: const Key('summary_error_action'),
                  onPressed: fix.$2,
                  child: Text(fix.$1),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
