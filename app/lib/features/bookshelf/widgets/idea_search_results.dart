import 'dart:async';

import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/api_client.dart';
import '../../../core/widgets/error_state.dart';
import 'book_cover_artwork.dart';

/// The shelf is searched by idea instead of filtered by title/author/ISBN.
final shelfIdeaModeProvider = StateProvider<bool>((ref) => false);

/// The idea last submitted (searches run on submit, not on every key).
final shelfIdeaQueryProvider = StateProvider<String>((ref) => '');

/// The reader chose to include passages past their bookmarks.
final shelfIdeaIncludeUnreadProvider = StateProvider<bool>((ref) => false);

/// Ideas to try when nothing has been searched yet.
const ideaSearchExamples = [
  'survivorship bias',
  'feedback loops in cities',
  'a character who hides their past',
];

/// Books on the shelf matching a described idea, each with the passages,
/// notes or description that matched.
class IdeaSearchResults extends ConsumerStatefulWidget {
  const IdeaSearchResults({
    super.key,
    required this.onOpenBook,
    required this.onTryExample,
  });

  final void Function(Book book) onOpenBook;

  /// Puts an example idea in the search field and searches for it.
  final void Function(String idea) onTryExample;

  @override
  ConsumerState<IdeaSearchResults> createState() => _IdeaSearchResultsState();
}

class _IdeaSearchResultsState extends ConsumerState<IdeaSearchResults> {
  /// Polls the index while the server is still reading the shelf, then
  /// searches again so the results gain matches by meaning.
  Timer? _poll;
  IdeaIndexStatus? _liveStatus;

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  void _watchIndex(IdeaSearchResponse response, IdeaSearchKey key) {
    final status = response.indexStatus;
    final busy = !status.complete && status.lastError == null;
    if (!busy) {
      _poll?.cancel();
      _poll = null;
      return;
    }
    _poll ??= Timer.periodic(const Duration(seconds: 4), (_) async {
      try {
        final live = await ref.read(apiClientProvider).getIdeaIndexStatus();
        if (!mounted) return;
        setState(() => _liveStatus = live);
        if (live.complete || live.lastError != null || !live.indexing) {
          _poll?.cancel();
          _poll = null;
          _liveStatus = null;
          ref.invalidate(ideaSearchProvider(key));
        }
      } catch (_) {
        // Try again on the next tick.
      }
    });
  }

  Future<void> _confirmIncludeUnread() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Include unread passages?'),
        content: const Text(
          'Matches from parts of your books past your bookmark may '
          'give away what happens next.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const Key('confirm_idea_include_unread'),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Show them'),
          ),
        ],
      ),
    );
    if (ok == true && mounted) {
      ref.read(shelfIdeaIncludeUnreadProvider.notifier).state = true;
    }
  }

  @override
  Widget build(BuildContext context) {
    final query = ref.watch(shelfIdeaQueryProvider).trim();
    final includeUnread = ref.watch(shelfIdeaIncludeUnreadProvider);
    if (query.isEmpty) {
      return _IdeaIntro(onTryExample: widget.onTryExample);
    }
    final key = (query: query, includeUnread: includeUnread);
    final async = ref.watch(ideaSearchProvider(key));
    return async.when(
      loading: () => const Center(
        key: Key('idea_search_loading'),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(),
            SizedBox(height: 12),
            Text('Looking through your shelf…'),
          ],
        ),
      ),
      error: (err, _) => ErrorState(
        title: 'Couldn’t search your shelf',
        error: err,
        onRetry: () => ref.invalidate(ideaSearchProvider(key)),
      ),
      data: (response) {
        _watchIndex(response, key);
        return _ResultsList(
          response: response,
          status: _liveStatus ?? response.indexStatus,
          onOpenBook: widget.onOpenBook,
          onIncludeUnread: _confirmIncludeUnread,
          onHideUnread: () =>
              ref.read(shelfIdeaIncludeUnreadProvider.notifier).state = false,
        );
      },
    );
  }
}

class _IdeaIntro extends StatelessWidget {
  const _IdeaIntro({required this.onTryExample});

  final void Function(String idea) onTryExample;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      key: const Key('idea_search_intro'),
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(32),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.lightbulb_outline_rounded,
                size: 48,
                color: theme.colorScheme.primary,
              ),
              const SizedBox(height: 12),
              Text(
                'Search your shelf by idea',
                style: theme.textTheme.titleMedium,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              Text(
                'Describe something you remember reading, even without the '
                'exact words. Book Buddy looks through descriptions, your '
                'ebooks up to your bookmarks, and your highlights and notes.',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  for (final example in ideaSearchExamples)
                    ActionChip(
                      label: Text(example),
                      onPressed: () => onTryExample(example),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ResultsList extends ConsumerWidget {
  const _ResultsList({
    required this.response,
    required this.status,
    required this.onOpenBook,
    required this.onIncludeUnread,
    required this.onHideUnread,
  });

  final IdeaSearchResponse response;
  final IdeaIndexStatus status;
  final void Function(Book book) onOpenBook;
  final VoidCallback onIncludeUnread;
  final VoidCallback onHideUnread;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final apiClient = ref.watch(apiClientProvider);
    final notices = <Widget>[
      if (!status.complete && status.lastError == null)
        _Notice(
          key: const Key('idea_index_progress'),
          icon: Icons.auto_stories_rounded,
          text:
              'Reading your shelf for ideas… '
              '${(status.progress * 100).round()}%. '
              'Results get better as it finishes.',
          progress: status.progress,
        ),
      if (response.notice != null)
        _Notice(
          key: const Key('idea_search_notice'),
          icon: Icons.info_outline_rounded,
          text: response.notice!,
        ),
      if (response.hiddenUnreadCount > 0 && !response.includeUnread)
        _Notice(
          key: const Key('idea_hidden_unread'),
          icon: Icons.visibility_off_outlined,
          text: response.hiddenUnreadCount == 1
              ? '1 strong match is past your bookmark.'
              : '${response.hiddenUnreadCount} strong matches are past your '
                    'bookmarks.',
          action: TextButton(
            key: const Key('idea_show_unread'),
            onPressed: onIncludeUnread,
            child: const Text('Show them'),
          ),
        ),
      if (response.includeUnread)
        _Notice(
          key: const Key('idea_including_unread'),
          icon: Icons.visibility_outlined,
          text: 'Including passages past your bookmarks.',
          action: TextButton(
            key: const Key('idea_hide_unread'),
            onPressed: onHideUnread,
            child: const Text('Hide them'),
          ),
        ),
    ];

    if (response.results.isEmpty) {
      return ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 88),
        children: [
          ...notices,
          Padding(
            key: const Key('idea_no_matches'),
            padding: const EdgeInsets.all(32),
            child: Column(
              children: [
                Icon(
                  Icons.search_off_rounded,
                  size: 40,
                  color: scheme.onSurfaceVariant,
                ),
                const SizedBox(height: 12),
                Text(
                  'Nothing on your shelf matches “${response.query}” yet.',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.titleSmall,
                ),
                const SizedBox(height: 6),
                Text(
                  'Link ebooks and add highlights or notes to give the '
                  'search more to go on.',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ],
      );
    }

    return ListView.builder(
      key: const Key('idea_results'),
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 88),
      itemCount: notices.length + response.results.length,
      itemBuilder: (context, index) {
        if (index < notices.length) return notices[index];
        final result = response.results[index - notices.length];
        return _BookResultCard(
          result: result,
          query: response.query,
          coverUrl: apiClient.resolveBookCoverUrl(result.book),
          onOpenBook: () => onOpenBook(result.book),
        );
      },
    );
  }
}

class _Notice extends StatelessWidget {
  const _Notice({
    super.key,
    required this.icon,
    required this.text,
    this.action,
    this.progress,
  });

  final IconData icon;
  final String text;
  final Widget? action;
  final double? progress;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(icon, size: 18, color: scheme.onSurfaceVariant),
                  const SizedBox(width: 10),
                  Expanded(child: Text(text, style: theme.textTheme.bodySmall)),
                  ?action,
                ],
              ),
              if (progress != null) ...[
                const SizedBox(height: 6),
                LinearProgressIndicator(value: progress),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _BookResultCard extends StatelessWidget {
  const _BookResultCard({
    required this.result,
    required this.query,
    required this.coverUrl,
    required this.onOpenBook,
  });

  final IdeaBookResult result;
  final String query;
  final String? coverUrl;
  final VoidCallback onOpenBook;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final book = result.book;
    return Card(
      key: Key('idea_result_${book.id}'),
      margin: const EdgeInsets.only(bottom: 12),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            key: Key('idea_open_book_${book.id}'),
            onTap: onOpenBook,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                children: [
                  SizedBox(
                    width: 44,
                    height: 66,
                    child: BookCoverArtwork(
                      title: book.title,
                      authors: book.authors,
                      primaryImageUrl: coverUrl,
                      fallbackImageUrl: book.coverUrl,
                      medium: book.medium,
                      borderRadius: 6,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          book.title,
                          style: theme.textTheme.titleSmall,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        if (book.authors.isNotEmpty)
                          Text(
                            book.authors.join(', '),
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        if (result.hiddenUnreadCount > 0)
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: Text(
                              '+${result.hiddenUnreadCount} past your '
                              'bookmark',
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  const Icon(Icons.chevron_right_rounded),
                ],
              ),
            ),
          ),
          for (final match in result.matches)
            _MatchTile(book: book, match: match, query: query),
        ],
      ),
    );
  }
}

class _MatchTile extends StatelessWidget {
  const _MatchTile({
    required this.book,
    required this.match,
    required this.query,
  });

  final Book book;
  final IdeaMatch match;
  final String query;

  String get _label => switch (match.sourceType) {
    IdeaSourceType.bookSynopsis => 'About this book',
    IdeaSourceType.annotation =>
      match.pageNumber != null
          ? 'Your highlight or note · p. ${match.pageNumber}'
          : 'Your highlight or note',
    IdeaSourceType.passage => match.chapterTitle ?? 'Passage',
  };

  IconData get _icon => switch (match.sourceType) {
    IdeaSourceType.bookSynopsis => Icons.info_outline_rounded,
    IdeaSourceType.annotation => Icons.sticky_note_2_outlined,
    IdeaSourceType.passage => Icons.menu_book_rounded,
  };

  /// Where tapping the match goes, or null for the book itself.
  String? get _location => switch (match.sourceType) {
    IdeaSourceType.passage when match.chapterIndex != null =>
      '/books/${book.id}/chapters/${match.chapterIndex}'
          '${match.startCharOffset != null ? '?at=${match.startCharOffset}' : ''}',
    IdeaSourceType.annotation => '/books/${book.id}/notebook',
    _ => null,
  };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final location = _location;
    return InkWell(
      onTap: location == null ? null : () => context.push(location),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Icon(_icon, size: 16, color: scheme.primary),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _label,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: scheme.primary,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text.rich(
                    highlightTerms(
                      match.snippet,
                      query,
                      theme.textTheme.bodySmall!,
                    ),
                    maxLines: 5,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The start of [word] shared by its other forms (loops → loop,
/// reinforcing → reinforc).
String ideaStem(String word) {
  final w = word.toLowerCase();
  for (final suffix in const ['ing', 'ed', 'es', 'ly', 's']) {
    if (w.length - suffix.length >= 4 && w.endsWith(suffix)) {
      return w.substring(0, w.length - suffix.length);
    }
  }
  return w;
}

/// [text] with the words of [query] (or other forms of them) in bold.
TextSpan highlightTerms(String text, String query, TextStyle style) {
  final stems = RegExp(
    r"[\p{L}\p{N}']{3,}",
    unicode: true,
  ).allMatches(query).map((m) => ideaStem(m[0]!)).toSet();
  if (stems.isEmpty) return TextSpan(text: text, style: style);
  final pattern = RegExp(
    '(${stems.map(RegExp.escape).join('|')})'
    r"[\p{L}\p{N}']*",
    caseSensitive: false,
    unicode: true,
  );
  final spans = <TextSpan>[];
  var pos = 0;
  for (final m in pattern.allMatches(text)) {
    // Only whole words: the match must start a word.
    if (m.start > 0 &&
        RegExp(r"[\p{L}\p{N}']", unicode: true).hasMatch(text[m.start - 1])) {
      continue;
    }
    if (m.start > pos) spans.add(TextSpan(text: text.substring(pos, m.start)));
    spans.add(
      TextSpan(
        text: m[0],
        style: const TextStyle(fontWeight: FontWeight.w700),
      ),
    );
    pos = m.end;
  }
  if (pos < text.length) spans.add(TextSpan(text: text.substring(pos)));
  return TextSpan(style: style, children: spans);
}
