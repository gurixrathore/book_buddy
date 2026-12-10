import 'package:book_buddy_shared/book_buddy_shared.dart';

/// A piece of one chapter's text that is safe to show the AI.
class ContextChapter {
  const ContextChapter({
    required this.chapterIndex,
    required this.title,
    required this.text,
    required this.startCharOffset,
    required this.endCharOffset,
    required this.isComplete,
  });

  final int chapterIndex;
  final String title;
  final String text;

  /// Book-wide offsets of [text]: `[startCharOffset, endCharOffset)`.
  final int startCharOffset;
  final int endCharOffset;

  /// True when the whole chapter is included (not cut by the bookmark or
  /// the session start).
  final bool isComplete;
}

/// Everything an AI prompt may contain for one request.
class SpoilerSafeContext {
  const SpoilerSafeContext({
    required this.maxCharOffset,
    required this.minCharOffset,
    required this.chapters,
    required this.annotations,
    required this.excludedAnnotationCount,
  });

  /// Nothing at or past this book-wide offset is included.
  final int maxCharOffset;

  /// Nothing before this offset is included (session recaps), else 0.
  final int minCharOffset;

  final List<ContextChapter> chapters;

  /// Reader highlights/notes positioned inside the window, parents before
  /// their follow-ups.
  final List<Annotation> annotations;

  /// Annotations left out because they're past the bookmark (or before the
  /// session) or have no position to check.
  final int excludedAnnotationCount;

  bool get isEmpty => chapters.every((c) => c.text.trim().isEmpty);
}

/// Thrown if a built context would contain text past the bookmark. This is a
/// programming error, so it is an [Error] and is never caught by handlers
/// that map exceptions to HTTP responses.
class SpoilerLeakError extends Error {
  SpoilerLeakError(this.message);
  final String message;
  @override
  String toString() => 'SpoilerLeakError: $message';
}

/// Cuts a book's virtual-copy text and the reader's annotations down to what
/// the reader has already read, so an AI prompt can never include spoilers.
///
/// Text is kept only in `[minCharOffset, maxCharOffset)`. An annotation is
/// kept only if its position is provably inside that window:
/// * anchored to the virtual copy → its whole span must be inside;
/// * otherwise, its page must be within the pages read (≤ bookmark page,
///   and ≥ the session's starting page for recaps);
/// * otherwise, its chapter must be one the window fully covers.
/// Annotations with no position at all are left out. A follow-up note is
/// kept only when its root highlight/note is.
class SpoilerSafeContextBuilder {
  const SpoilerSafeContextBuilder._();

  static SpoilerSafeContext build({
    required List<VirtualChapter> chapters,
    required int maxCharOffset,
    int minCharOffset = 0,
    List<Annotation> annotations = const [],
    int? bookmarkPage,
    int? sessionStartPage,
  }) {
    if (maxCharOffset < 0) maxCharOffset = 0;
    if (minCharOffset < 0) minCharOffset = 0;
    if (minCharOffset > maxCharOffset) minCharOffset = maxCharOffset;

    final sorted = [...chapters]
      ..sort((a, b) => a.startCharOffset.compareTo(b.startCharOffset));

    final pieces = <ContextChapter>[];
    for (final ch in sorted) {
      final text = ch.extractedText ?? '';
      // A chapter's text starts at its start offset; trust the text length
      // over the stored end offset if the two ever disagree.
      final chStart = ch.startCharOffset;
      final chEnd = chStart + text.length;
      final from = minCharOffset > chStart ? minCharOffset : chStart;
      final to = maxCharOffset < chEnd ? maxCharOffset : chEnd;
      if (to <= from) continue;
      pieces.add(
        ContextChapter(
          chapterIndex: ch.chapterIndex,
          title: ch.title,
          text: text.substring(from - chStart, to - chStart),
          startCharOffset: from,
          endCharOffset: to,
          isComplete: from == chStart && to == chEnd,
        ),
      );
    }

    final fullyCovered = {
      for (final p in pieces)
        if (p.isComplete) p.chapterIndex,
    };

    bool rootAllowed(Annotation a) {
      final start = a.startCharOffset;
      final end = a.endCharOffset;
      if (start != null && end != null) {
        return start >= minCharOffset && end <= maxCharOffset && end >= start;
      }
      final page = a.pageNumber;
      if (page != null) {
        if (bookmarkPage == null || page > bookmarkPage) return false;
        if (sessionStartPage != null && page < sessionStartPage) return false;
        return true;
      }
      final chapter = a.chapterIndex;
      if (chapter != null) return fullyCovered.contains(chapter);
      return false;
    }

    final byId = {for (final a in annotations) a.id: a};
    Annotation rootOf(Annotation a) {
      var current = a;
      final seen = <String>{};
      while (current.parentAnnotationId != null &&
          byId.containsKey(current.parentAnnotationId) &&
          seen.add(current.id)) {
        current = byId[current.parentAnnotationId]!;
      }
      return current;
    }

    final kept = <Annotation>[];
    for (final a in annotations) {
      final root = rootOf(a);
      // Orphaned follow-ups (parent missing) are judged on their own.
      if (rootAllowed(root) &&
          (identical(root, a) || rootAllowed(a) || _unpositioned(a))) {
        kept.add(a);
      }
    }
    kept.sort((a, b) {
      final ra = rootOf(a), rb = rootOf(b);
      final byPos = _sortKey(ra).compareTo(_sortKey(rb));
      if (byPos != 0) return byPos;
      if (ra.id != rb.id) return ra.id.compareTo(rb.id);
      return a.createdAt.compareTo(b.createdAt);
    });

    final context = SpoilerSafeContext(
      maxCharOffset: maxCharOffset,
      minCharOffset: minCharOffset,
      chapters: pieces,
      annotations: kept,
      excludedAnnotationCount: annotations.length - kept.length,
    );
    verify(context);
    return context;
  }

  /// Re-checks the invariants of a built context. Always on (not an
  /// `assert`), so a regression fails loudly instead of leaking spoilers.
  static void verify(SpoilerSafeContext context) {
    for (final c in context.chapters) {
      if (c.endCharOffset > context.maxCharOffset ||
          c.startCharOffset < context.minCharOffset ||
          c.startCharOffset + c.text.length != c.endCharOffset) {
        throw SpoilerLeakError(
          'Chapter ${c.chapterIndex} piece [${c.startCharOffset}, '
          '${c.endCharOffset}) is outside [${context.minCharOffset}, '
          '${context.maxCharOffset})',
        );
      }
    }
    for (final a in context.annotations) {
      final end = a.endCharOffset;
      if (end != null && end > context.maxCharOffset) {
        throw SpoilerLeakError(
          'Annotation ${a.id} ends at $end, past ${context.maxCharOffset}',
        );
      }
    }
  }

  static bool _unpositioned(Annotation a) =>
      a.startCharOffset == null &&
      a.endCharOffset == null &&
      a.pageNumber == null &&
      a.chapterIndex == null;

  static int _sortKey(Annotation a) =>
      a.startCharOffset ??
      (a.pageNumber != null ? a.pageNumber! * 1000 : 1 << 30);
}
