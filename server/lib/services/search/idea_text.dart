/// A piece of a chapter's text, with book-wide offsets
/// `[startCharOffset, endCharOffset)`.
class TextChunk {
  const TextChunk({
    required this.startCharOffset,
    required this.endCharOffset,
    required this.text,
  });

  final int startCharOffset;
  final int endCharOffset;
  final String text;
}

/// Splitting book text into overlapping passages for embedding, and picking
/// the part of a passage to show for a search.
class IdeaText {
  const IdeaText._();

  static final RegExp _word = RegExp(r'\S+');

  /// Splits [text] (a chapter starting at book-wide offset [chapterStart])
  /// into passages of about [wordsPerChunk] words, each sharing
  /// [overlapWords] words with the one before, so an idea that straddles a
  /// boundary is still whole in one passage. A short tail joins the passage
  /// before it.
  static List<TextChunk> chunk(
    String text, {
    int chapterStart = 0,
    int wordsPerChunk = 400,
    int overlapWords = 60,
  }) {
    assert(overlapWords < wordsPerChunk);
    final words = _word.allMatches(text).toList();
    if (words.isEmpty) return const [];
    final step = wordsPerChunk - overlapWords;
    final chunks = <TextChunk>[];
    for (var first = 0; first < words.length; first += step) {
      var last = first + wordsPerChunk - 1;
      // Fold a tail shorter than a quarter passage into this one.
      if (last + 1 + wordsPerChunk ~/ 4 >= words.length) {
        last = words.length - 1;
      }
      final start = words[first].start;
      final end = words[last].end;
      chunks.add(
        TextChunk(
          startCharOffset: chapterStart + start,
          endCharOffset: chapterStart + end,
          text: text.substring(start, end),
        ),
      );
      if (last == words.length - 1) break;
    }
    return chunks;
  }

  static final RegExp _sentenceEnd = RegExp(r'(?<=[.!?…])\s+|\n\s*\n');
  static final RegExp _term = RegExp(r"[\p{L}\p{N}']+", unicode: true);
  static const _stopWords = {
    'a',
    'an',
    'and',
    'are',
    'as',
    'at',
    'be',
    'about',
    'by',
    'for',
    'from',
    'how',
    'i',
    'in',
    'is',
    'it',
    'of',
    'on',
    'or',
    'that',
    'the',
    'this',
    'to',
    'was',
    'what',
    'when',
    'where',
    'which',
    'who',
    'why',
    'with',
    'idea',
    'ideas',
    'book',
    'books',
    'remember',
    'read',
    'reading',
  };

  /// Lower-case words of [query] worth looking for (no stop words).
  static Set<String> queryTerms(String query) => {
    for (final m in _term.allMatches(query.toLowerCase()))
      if (m[0]!.length > 2 && !_stopWords.contains(m[0])) m[0]!,
  };

  /// The start of [word] shared by its other forms (loops → loop,
  /// reinforcing → reinforc).
  static String stem(String word) {
    final w = word.toLowerCase();
    for (final suffix in const ['ing', 'ed', 'es', 'ly', 's']) {
      if (w.length - suffix.length >= 4 && w.endsWith(suffix)) {
        return w.substring(0, w.length - suffix.length);
      }
    }
    return w;
  }

  /// About [maxLength] characters of [text]: the run of sentences sharing
  /// the most words (or word stems) with [query], else the start.
  static String snippet(String text, String query, {int maxLength = 320}) {
    final clean = text.replaceAll(RegExp(r'[ \t]+'), ' ').trim();
    if (clean.length <= maxLength) return clean;
    final terms = queryTerms(query);
    final sentences = <({int start, int end})>[];
    var pos = 0;
    for (final m in _sentenceEnd.allMatches(clean)) {
      if (m.start > pos) sentences.add((start: pos, end: m.start));
      pos = m.end;
    }
    if (pos < clean.length) sentences.add((start: pos, end: clean.length));

    int score(String s) {
      final lower = s.toLowerCase();
      var n = 0;
      for (final t in terms) {
        if (lower.contains(stem(t))) n++;
      }
      return n;
    }

    var bestStart = 0;
    var bestScore = 0;
    for (var i = 0; i < sentences.length && terms.isNotEmpty; i++) {
      // Score the window of sentences starting here that fits.
      var total = 0;
      for (var j = i; j < sentences.length; j++) {
        if (sentences[j].end - sentences[i].start > maxLength && j > i) break;
        total += score(clean.substring(sentences[j].start, sentences[j].end));
      }
      if (total > bestScore) {
        bestScore = total;
        bestStart = sentences[i].start;
      }
    }
    var end = bestStart + maxLength;
    if (end >= clean.length) {
      end = clean.length;
    } else {
      // Cut at a word boundary.
      final space = clean.lastIndexOf(' ', end);
      if (space > bestStart + maxLength ~/ 2) end = space;
    }
    final piece = clean.substring(bestStart, end).trim();
    return '${bestStart > 0 ? '… ' : ''}$piece${end < clean.length ? ' …' : ''}';
  }
}
