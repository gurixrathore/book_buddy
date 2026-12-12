import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api_client.dart';
import '../../core/widgets/markdown_lite.dart';

/// Longest name or idea the glossary takes (the server's limit).
const glossaryMaxTermLength = 80;

/// Whether [selected] text is short enough to ask the glossary about.
bool isGlossaryTerm(String selected) {
  final term = selected.trim();
  return term.isNotEmpty && term.length <= glossaryMaxTermLength;
}

/// "Who is this again?": asks about a name or idea using only what the
/// reader has read, up to their bookmark. Opens with [term] asked about
/// straight away when given.
Future<void> showGlossarySheet(
  BuildContext context, {
  required String bookId,
  String? term,
}) => showModalBottomSheet<void>(
  context: context,
  isScrollControlled: true,
  showDragHandle: true,
  builder: (_) => GlossarySheet(bookId: bookId, initialTerm: term),
);

class GlossarySheet extends ConsumerStatefulWidget {
  const GlossarySheet({super.key, required this.bookId, this.initialTerm});

  final String bookId;
  final String? initialTerm;

  @override
  ConsumerState<GlossarySheet> createState() => _GlossarySheetState();
}

class _GlossarySheetState extends ConsumerState<GlossarySheet> {
  late final _term = TextEditingController(
    text: widget.initialTerm?.trim().replaceAll(RegExp(r'\s+'), ' ') ?? '',
  );
  GlossaryEntry? _entry;
  Object? _error;
  bool _asking = false;

  @override
  void initState() {
    super.initState();
    if (_term.text.isNotEmpty) _ask();
  }

  @override
  void dispose() {
    _term.dispose();
    super.dispose();
  }

  Future<void> _ask([String? term]) async {
    if (term != null) _term.text = term;
    final text = _term.text.trim();
    if (text.isEmpty || _asking) return;
    setState(() {
      _asking = true;
      _error = null;
      _entry = null;
    });
    try {
      final entry = await ref
          .read(apiClientProvider)
          .lookupGlossary(widget.bookId, text);
      if (!mounted) return;
      setState(() => _entry = entry);
      ref.invalidate(glossaryProvider(widget.bookId));
    } catch (e) {
      if (mounted) setState(() => _error = e);
    } finally {
      if (mounted) setState(() => _asking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final earlier = ref.watch(glossaryProvider(widget.bookId)).valueOrNull;
    final entry = _entry;
    final error = _error;
    final others = [
      for (final e in earlier ?? const <GlossaryEntry>[])
        if (e.id != entry?.id) e,
    ];

    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.85,
        ),
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
          children: [
            Text('Who is this again?', style: theme.textTheme.titleLarge),
            const SizedBox(height: 4),
            Text(
              'Answers use only what you’ve read, up to your bookmark.',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 16),
            TextField(
              key: const Key('glossary_term'),
              controller: _term,
              autofocus: widget.initialTerm == null,
              maxLength: glossaryMaxTermLength,
              textInputAction: TextInputAction.search,
              onSubmitted: (_) => _ask(),
              decoration: InputDecoration(
                hintText: 'A name, place or idea',
                counterText: '',
                border: const OutlineInputBorder(),
                suffixIcon: IconButton(
                  key: const Key('glossary_ask'),
                  tooltip: 'Ask',
                  icon: const Icon(Icons.search_rounded),
                  onPressed: _asking ? null : _ask,
                ),
              ),
            ),
            const SizedBox(height: 16),
            if (_asking)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 24),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (error != null)
              _ErrorText(error: error)
            else if (entry != null)
              _EntryCard(entry: entry, onAskAgain: () => _ask(entry.term)),
            if (others.isNotEmpty) ...[
              const SizedBox(height: 20),
              Text('Looked up before', style: theme.textTheme.titleSmall),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final e in others)
                    ActionChip(
                      key: Key('glossary_earlier_${e.term}'),
                      label: Text(e.term),
                      avatar: e.isStale
                          ? const Icon(Icons.update_rounded, size: 18)
                          : null,
                      tooltip: e.isStale
                          ? 'From an earlier bookmark: ask again'
                          : null,
                      onPressed: () => e.isStale
                          ? _ask(e.term)
                          : setState(() {
                              _term.text = e.term;
                              _error = null;
                              _entry = e;
                            }),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _EntryCard extends StatelessWidget {
  const _EntryCard({required this.entry, required this.onAskAgain});

  final GlossaryEntry entry;
  final VoidCallback onAskAgain;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final where = entry.firstChapterTitle;
    final times = entry.mentionCount == 1
        ? 'Comes up once'
        : 'Comes up ${entry.mentionCount} times';
    return Card(
      key: const Key('glossary_entry'),
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              entry.term,
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 8),
            MarkdownLite(entry.contentMarkdown, selectable: true),
            const SizedBox(height: 12),
            Text(
              where == null ? times : '$times · first in $where',
              style: theme.textTheme.labelMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            if (entry.isStale) ...[
              const SizedBox(height: 8),
              TextButton.icon(
                onPressed: onAskAgain,
                icon: const Icon(Icons.update_rounded),
                label: const Text('Your bookmark has moved on: ask again'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _ErrorText extends StatelessWidget {
  const _ErrorText({required this.error});

  final Object error;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      key: const Key('glossary_error'),
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Text(
        describeApiError(error),
        style: theme.textTheme.bodyMedium?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}
