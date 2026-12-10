import 'dart:async';

import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/api_client.dart';
import 'annotation_style.dart';

/// Full-text search over every highlight and note on the shelf.
class AnnotationSearchScreen extends ConsumerStatefulWidget {
  const AnnotationSearchScreen({super.key});

  @override
  ConsumerState<AnnotationSearchScreen> createState() =>
      _AnnotationSearchScreenState();
}

class _AnnotationSearchScreenState extends ConsumerState<AnnotationSearchScreen> {
  final _query = TextEditingController();
  Timer? _debounce;
  int _generation = 0;
  bool _loading = false;
  String? _error;
  List<AnnotationSearchHit>? _results;

  @override
  void dispose() {
    _debounce?.cancel();
    _query.dispose();
    super.dispose();
  }

  void _onChanged(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), () => _run(value));
  }

  Future<void> _run(String value) async {
    final raw = value.trim();
    if (raw.isEmpty) {
      setState(() {
        _results = null;
        _error = null;
        _loading = false;
      });
      return;
    }
    // "#tag" searches by tag; anything else is a keyword search.
    final isTag = RegExp(r'^#\S+$').hasMatch(raw);
    final generation = ++_generation;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final hits = await ref.read(apiClientProvider).searchAnnotations(
        query: isTag ? null : raw,
        tag: isTag ? raw.substring(1) : null,
      );
      if (!mounted || generation != _generation) return;
      setState(() {
        _results = hits;
        _loading = false;
      });
    } catch (e) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _error = describeApiError(e);
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final results = _results;
    return Scaffold(
      appBar: AppBar(
        title: TextField(
          key: const Key('annotation_search_field'),
          controller: _query,
          autofocus: true,
          onChanged: _onChanged,
          onSubmitted: _run,
          textInputAction: TextInputAction.search,
          decoration: const InputDecoration(
            hintText: 'Search all highlights & notes',
            border: InputBorder.none,
          ),
        ),
      ),
      body: Column(
        children: [
          if (_loading) const LinearProgressIndicator(),
          Expanded(
            child: _error != null
                ? Center(child: Text(_error!))
                : results == null
                ? const Padding(
                    padding: EdgeInsets.all(24),
                    child: Text(
                      'Search words or ideas across every book, or a #tag.',
                      textAlign: TextAlign.center,
                    ),
                  )
                : results.isEmpty
                ? const Center(child: Text('No matches.'))
                : ListView.builder(
                    padding: const EdgeInsets.all(12),
                    itemCount: results.length,
                    itemBuilder: (context, i) {
                      final hit = results[i];
                      final a = hit.annotation;
                      final dark = theme.brightness == Brightness.dark;
                      final location = annotationLocation(a);
                      return Card(
                        key: Key('search_hit_${a.id}'),
                        child: InkWell(
                          onTap: () => context.push('/books/${a.bookId}/notebook'),
                          child: Padding(
                            padding: const EdgeInsets.all(12),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  [hit.bookTitle, if (location.isNotEmpty) location]
                                      .join(' · '),
                                  style: theme.textTheme.labelLarge?.copyWith(
                                    color: theme.colorScheme.primary,
                                  ),
                                ),
                                const SizedBox(height: 6),
                                if (a.highlightedText != null)
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                      vertical: 4,
                                    ),
                                    color: highlightSwatch(
                                      a.color ?? HighlightColor.amber,
                                      dark: dark,
                                    ),
                                    child: Text(
                                      a.highlightedText!,
                                      maxLines: 4,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                if (a.noteText != null)
                                  Padding(
                                    padding: const EdgeInsets.only(top: 6),
                                    child: Text(
                                      a.noteText!,
                                      maxLines: 4,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                if (a.tags.isNotEmpty)
                                  Padding(
                                    padding: const EdgeInsets.only(top: 4),
                                    child: Text(
                                      a.tags.map((t) => '#$t').join(' '),
                                      style: theme.textTheme.bodySmall?.copyWith(
                                        color: theme.colorScheme.primary,
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
