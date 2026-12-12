import 'spoiler_safe_context_builder.dart';

/// One place a term comes up in the spoiler-safe text.
class GlossaryMention {
  const GlossaryMention({
    required this.chapter,
    required this.charOffset,
    required this.length,
  });

  final ContextChapter chapter;

  /// Book-wide offset of the mention.
  final int charOffset;
  final int length;
}

/// A stretch of text around one or more mentions, labelled by chapter.
class GlossaryExcerpt {
  const GlossaryExcerpt({
    required this.chapterTitle,
    required this.startCharOffset,
    required this.text,
  });

  final String chapterTitle;
  final int startCharOffset;
  final String text;
}

/// Finds where a name or idea comes up in what the reader has read, and
/// picks the passages a glossary answer is built from. Works only on a
/// [SpoilerSafeContext], so nothing past the bookmark can be picked.
class GlossaryExcerpts {
  const GlossaryExcerpts._();

  /// Lower case, single spaces, without surrounding punctuation or quotes.
  static String keyOf(String term) => term
      .trim()
      .replaceAll(RegExp(r'\s+'), ' ')
      .replaceAll(RegExp(r'^[^\p{L}\p{N}]+|[^\p{L}\p{N}]+$', unicode: true), '')
      .toLowerCase();

  /// Every mention of [term] as a whole word (case ignored, any spacing).
  /// A name of several words with no mentions falls back to its last word
  /// (a surname), when that is long enough to be telling.
  static List<GlossaryMention> find(SpoilerSafeContext context, String term) {
    final key = keyOf(term);
    if (key.isEmpty) return const [];
    final found = _findWords(context, key.split(' '));
    if (found.isNotEmpty) return found;
    final words = key.split(' ');
    if (words.length > 1 && _letters(words.last) >= 4) {
      return _findWords(context, [words.last]);
    }
    return const [];
  }

  static List<GlossaryMention> _findWords(
    SpoilerSafeContext context,
    List<String> words,
  ) {
    final pattern = RegExp(
      '(?<![\\p{L}\\p{N}])'
      '${words.map(RegExp.escape).join(r'\s+')}'
      '(?![\\p{L}\\p{N}])',
      caseSensitive: false,
      unicode: true,
    );
    return [
      for (final chapter in context.chapters)
        for (final m in pattern.allMatches(chapter.text))
          GlossaryMention(
            chapter: chapter,
            charOffset: chapter.startCharOffset + m.start,
            length: m.end - m.start,
          ),
    ];
  }

  static int _letters(String word) =>
      RegExp(r'[\p{L}\p{N}]', unicode: true).allMatches(word).length;

  /// Passages around [mentions]: the first few (how the term is
  /// introduced), the latest few (where things stand now) and some spread in
  /// between, about [radius] characters either side, merged where they
  /// overlap and kept within [maxChars] in all.
  static List<GlossaryExcerpt> pick(
    List<GlossaryMention> mentions, {
    int radius = 450,
    int maxChars = 24000,
    int first = 4,
    int last = 6,
    int between = 6,
  }) {
    if (mentions.isEmpty) return const [];
    final chosen = <int>{};
    for (var i = 0; i < mentions.length && i < first; i++) {
      chosen.add(i);
    }
    for (
      var i = mentions.length - 1;
      i >= 0 && i >= mentions.length - last;
      i--
    ) {
      chosen.add(i);
    }
    final middle = mentions.length - first - last;
    if (middle > 0) {
      for (var k = 1; k <= between; k++) {
        chosen.add(first + (middle * k / (between + 1)).floor());
      }
    }

    // Windows within each mention's chapter, merged where they meet.
    final windows = <({ContextChapter chapter, int start, int end})>[];
    for (final i in chosen.toList()..sort()) {
      final m = mentions[i];
      final ch = m.chapter;
      var start = m.charOffset - radius;
      var end = m.charOffset + m.length + radius;
      if (start < ch.startCharOffset) start = ch.startCharOffset;
      if (end > ch.endCharOffset) end = ch.endCharOffset;
      final previous = windows.lastOrNull;
      if (previous != null &&
          identical(previous.chapter, ch) &&
          start <= previous.end) {
        windows[windows.length - 1] = (
          chapter: ch,
          start: previous.start,
          end: end > previous.end ? end : previous.end,
        );
      } else {
        windows.add((chapter: ch, start: start, end: end));
      }
    }

    // Keep within the budget, giving up middle passages first.
    int total() => windows.fold(0, (n, w) => n + w.end - w.start);
    while (windows.length > 2 && total() > maxChars) {
      windows.removeAt(windows.length ~/ 2);
    }

    return [
      for (final w in windows)
        GlossaryExcerpt(
          chapterTitle: w.chapter.title,
          startCharOffset: w.start,
          text: _trimToWords(
            w.chapter.text.substring(
              w.start - w.chapter.startCharOffset,
              w.end - w.chapter.startCharOffset,
            ),
            cutStart: w.start > w.chapter.startCharOffset,
            cutEnd: w.end < w.chapter.endCharOffset,
          ),
        ),
    ];
  }

  /// Drops the partial words a window was cut through.
  static String _trimToWords(
    String text, {
    required bool cutStart,
    required bool cutEnd,
  }) {
    var out = text;
    if (cutStart) {
      final space = out.indexOf(RegExp(r'\s'));
      if (space > 0) out = '…${out.substring(space + 1)}';
    }
    if (cutEnd) {
      final space = out.lastIndexOf(RegExp(r'\s'));
      if (space > 0) out = '${out.substring(0, space)}…';
    }
    return out.trim();
  }
}
