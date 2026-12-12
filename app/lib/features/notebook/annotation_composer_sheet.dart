import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api_client.dart';
import 'annotation_style.dart';

/// What the composer is being opened for.
sealed class ComposerMode {
  const ComposerMode();
}

/// A line typed or pasted from a physical book.
class NewQuoteMode extends ComposerMode {
  const NewQuoteMode({this.pageNumber});
  final int? pageNumber;
}

/// A standalone note on a page, a chapter or the whole book.
class NewNoteMode extends ComposerMode {
  const NewNoteMode({
    this.pageNumber,
    this.chapterIndex,
    this.chapterLabel,
    this.startCharOffset,
    this.endCharOffset,
  });
  final int? pageNumber;

  /// Where in the virtual copy the note belongs (an EPUB page on screen),
  /// so it shows there again.
  final int? chapterIndex;
  final String? chapterLabel;
  final int? startCharOffset;
  final int? endCharOffset;
}

/// A passage selected in the virtual chapter text.
class VirtualHighlightMode extends ComposerMode {
  const VirtualHighlightMode({
    required this.text,
    required this.startCharOffset,
    required this.endCharOffset,
    required this.chapterIndex,
    this.pageNumber,
  });
  final String text;
  final int startCharOffset;
  final int endCharOffset;
  final int chapterIndex;

  /// The book's printed page, when selected on the original pages.
  final int? pageNumber;
}

/// A layered follow-up on an existing highlight or note.
class FollowUpMode extends ComposerMode {
  const FollowUpMode(this.parent);
  final Annotation parent;
}

class EditMode extends ComposerMode {
  const EditMode(this.annotation);
  final Annotation annotation;
}

class AnnotationComposerSheet extends ConsumerStatefulWidget {
  const AnnotationComposerSheet({
    super.key,
    required this.bookId,
    required this.mode,
  });

  final String bookId;
  final ComposerMode mode;

  static Future<Annotation?> show(
    BuildContext context, {
    required String bookId,
    required ComposerMode mode,
  }) {
    return showModalBottomSheet<Annotation>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (_) => AnnotationComposerSheet(bookId: bookId, mode: mode),
    );
  }

  @override
  ConsumerState<AnnotationComposerSheet> createState() =>
      _AnnotationComposerSheetState();
}

class _AnnotationComposerSheetState
    extends ConsumerState<AnnotationComposerSheet> {
  late final TextEditingController _quote;
  late final TextEditingController _note;
  late final TextEditingController _page;
  late final TextEditingController _chapter;
  late final TextEditingController _tags;
  HighlightColor _color = HighlightColor.amber;
  bool _saving = false;
  String? _error;

  ComposerMode get mode => widget.mode;

  bool get _isHighlight => switch (mode) {
    NewQuoteMode() || VirtualHighlightMode() => true,
    EditMode(:final annotation) => annotation.kind == AnnotationKind.highlight,
    _ => false,
  };

  /// Quote text can be typed (physical) but not changed for a selection.
  bool get _quoteEditable => switch (mode) {
    NewQuoteMode() => true,
    EditMode(:final annotation) =>
      annotation.kind == AnnotationKind.highlight,
    _ => false,
  };

  bool get _showLocation => switch (mode) {
    NewQuoteMode() || NewNoteMode() || EditMode() => true,
    _ => false,
  };

  @override
  void initState() {
    super.initState();
    final editing = mode is EditMode ? (mode as EditMode).annotation : null;
    _quote = TextEditingController(
      text: switch (mode) {
        VirtualHighlightMode(:final text) => text,
        _ => editing?.highlightedText ?? '',
      },
    );
    _note = TextEditingController(text: editing?.noteText ?? '');
    _page = TextEditingController(
      text: switch (mode) {
        NewQuoteMode(:final pageNumber) => pageNumber?.toString() ?? '',
        NewNoteMode(:final pageNumber) => pageNumber?.toString() ?? '',
        _ => editing?.pageNumber?.toString() ?? '',
      },
    );
    _chapter = TextEditingController(
      text: switch (mode) {
        NewNoteMode(:final chapterLabel) => chapterLabel ?? '',
        _ => editing?.chapterLabel ?? '',
      },
    );
    _tags = TextEditingController(
      text: editing == null ? '' : editing.tags.map((t) => '#$t').join(' '),
    );
    _color = editing?.color ?? HighlightColor.amber;
  }

  @override
  void dispose() {
    _quote.dispose();
    _note.dispose();
    _page.dispose();
    _chapter.dispose();
    _tags.dispose();
    super.dispose();
  }

  String get _title => switch (mode) {
    NewQuoteMode() => 'Highlight a line',
    NewNoteMode() => 'New note',
    VirtualHighlightMode() => 'Highlight',
    FollowUpMode() => 'Add a follow-up',
    EditMode(:final annotation) =>
      annotation.kind == AnnotationKind.highlight ? 'Edit highlight' : 'Edit note',
  };

  List<String> get _parsedTags => _tags.text
      .split(RegExp(r'[\s,]+'))
      .where((t) => t.trim().isNotEmpty)
      .toList();

  String? _clean(TextEditingController c) {
    final t = c.text.trim();
    return t.isEmpty ? null : t;
  }

  Future<void> _save() async {
    final quote = _clean(_quote);
    final note = _clean(_note);
    final pageText = _page.text.trim();
    final page = pageText.isEmpty ? null : int.tryParse(pageText);

    if (_isHighlight && quote == null) {
      setState(() => _error = 'Type or paste the line you want to keep.');
      return;
    }
    if (!_isHighlight && note == null) {
      setState(() => _error = 'Write something first.');
      return;
    }
    if (pageText.isNotEmpty && (page == null || page < 0)) {
      setState(() => _error = 'Page must be a number.');
      return;
    }

    setState(() {
      _saving = true;
      _error = null;
    });
    final api = ref.read(apiClientProvider);
    try {
      final Annotation result;
      switch (mode) {
        case EditMode(:final annotation):
          result = await api.updateAnnotation(widget.bookId, annotation.id, {
            if (_quoteEditable) 'highlightedText': quote,
            'noteText': note,
            'pageNumber': page,
            'chapterLabel': _clean(_chapter),
            if (_isHighlight) 'color': _color.wireValue,
            'tags': _parsedTags,
          });
        case VirtualHighlightMode(
          :final startCharOffset,
          :final endCharOffset,
          :final chapterIndex,
          :final pageNumber,
        ):
          result = await api.createAnnotation(
            widget.bookId,
            CreateAnnotationRequest(
              kind: AnnotationKind.highlight,
              highlightedText: quote,
              startCharOffset: startCharOffset,
              endCharOffset: endCharOffset,
              chapterIndex: chapterIndex,
              pageNumber: pageNumber,
              color: _color,
              noteText: note,
              tags: _parsedTags,
            ),
          );
        case FollowUpMode(:final parent):
          result = await api.createAnnotation(
            widget.bookId,
            CreateAnnotationRequest(
              kind: AnnotationKind.note,
              parentAnnotationId: parent.id,
              noteText: note,
              tags: _parsedTags,
            ),
          );
        case NewQuoteMode() || NewNoteMode():
          final spot = switch (mode) {
            NewNoteMode(:final startCharOffset?, :final endCharOffset?)
                when !_isHighlight =>
              (
                chapter: (mode as NewNoteMode).chapterIndex,
                start: startCharOffset,
                end: endCharOffset,
              ),
            _ => null,
          };
          result = await api.createAnnotation(
            widget.bookId,
            CreateAnnotationRequest(
              kind: _isHighlight ? AnnotationKind.highlight : AnnotationKind.note,
              highlightedText: _isHighlight ? quote : null,
              noteText: note,
              pageNumber: page,
              chapterIndex: spot?.chapter,
              startCharOffset: spot?.start,
              endCharOffset: spot?.end,
              chapterLabel: _clean(_chapter),
              color: _isHighlight ? _color : null,
              tags: _parsedTags,
            ),
          );
      }
      invalidateNotebook(ref, widget.bookId);
      if (mounted) Navigator.of(context).pop(result);
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = describeApiError(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final parent = mode is FollowUpMode ? (mode as FollowUpMode).parent : null;

    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom,
      ),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(_title, style: theme.textTheme.titleLarge),
            const SizedBox(height: 14),
            if (parent != null) ...[
              _ParentPreview(parent: parent),
              const SizedBox(height: 12),
            ],
            if (_isHighlight) ...[
              if (_quoteEditable)
                TextField(
                  key: const Key('composer_quote'),
                  controller: _quote,
                  minLines: 2,
                  maxLines: 6,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: const InputDecoration(
                    labelText: 'Line or passage',
                    hintText: 'Type or paste it exactly as printed',
                    border: OutlineInputBorder(),
                  ),
                )
              else
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: highlightSwatch(_color, dark: dark),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    _quote.text,
                    maxLines: 8,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyLarge,
                  ),
                ),
              const SizedBox(height: 12),
              Row(
                children: [
                  for (final c in HighlightColor.values)
                    Padding(
                      padding: const EdgeInsets.only(right: 10),
                      child: _Swatch(
                        color: c,
                        selected: c == _color,
                        onTap: () => setState(() => _color = c),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 14),
            ],
            if (_showLocation) ...[
              Row(
                children: [
                  SizedBox(
                    width: 110,
                    child: TextField(
                      key: const Key('composer_page'),
                      controller: _page,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: 'Page',
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: TextField(
                      key: const Key('composer_chapter'),
                      controller: _chapter,
                      decoration: const InputDecoration(
                        labelText: 'Chapter (optional)',
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
            ],
            TextField(
              key: const Key('composer_note'),
              controller: _note,
              minLines: _isHighlight ? 2 : 4,
              maxLines: 10,
              textCapitalization: TextCapitalization.sentences,
              decoration: InputDecoration(
                labelText: _isHighlight ? 'Margin note (optional)' : 'Note',
                hintText: 'Markdown and #tags work here',
                border: const OutlineInputBorder(),
                alignLabelWithHint: true,
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const Key('composer_tags'),
              controller: _tags,
              decoration: const InputDecoration(
                labelText: 'Tags',
                hintText: '#key-idea #quote',
                prefixIcon: Icon(Icons.sell_outlined),
                border: OutlineInputBorder(),
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 10),
              Text(
                _error!,
                key: const Key('composer_error'),
                style: TextStyle(color: theme.colorScheme.error),
              ),
            ],
            const SizedBox(height: 16),
            FilledButton.icon(
              key: const Key('composer_save'),
              onPressed: _saving ? null : _save,
              icon: _saving
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.check_rounded),
              label: const Text('Save'),
            ),
          ],
        ),
      ),
    );
  }
}

class _Swatch extends StatelessWidget {
  const _Swatch({
    required this.color,
    required this.selected,
    required this.onTap,
  });

  final HighlightColor color;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Semantics(
      label: '${highlightColorLabel(color)} highlight',
      selected: selected,
      button: true,
      child: InkWell(
        key: Key('swatch_${color.wireValue}'),
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: Container(
          width: 36,
          height: 36,
          decoration: BoxDecoration(
            color: highlightSwatch(color, dark: dark),
            shape: BoxShape.circle,
            border: Border.all(
              color: selected ? scheme.primary : scheme.outlineVariant,
              width: selected ? 3 : 1,
            ),
          ),
          child: selected
              ? Icon(Icons.check_rounded, size: 18, color: scheme.onSurface)
              : null,
        ),
      ),
    );
  }
}

class _ParentPreview extends StatelessWidget {
  const _ParentPreview({required this.parent});

  final Annotation parent;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final text = parent.highlightedText ?? parent.noteText ?? '';
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        border: Border(
          left: BorderSide(color: theme.colorScheme.primary, width: 3),
        ),
        color: theme.colorScheme.surfaceContainerHighest,
      ),
      child: Text(
        text,
        maxLines: 4,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.bodyMedium?.copyWith(fontStyle: FontStyle.italic),
      ),
    );
  }
}
