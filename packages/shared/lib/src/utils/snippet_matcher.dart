class SnippetMatch {
  const SnippetMatch({
    required this.startOffset,
    required this.endOffset,
    required this.matchedText,
  });

  final int startOffset;
  final int endOffset;
  final String matchedText;
}

/// Finds a reader-typed snippet inside book text while tolerating punctuation,
/// smart-quote, and whitespace differences between physical and virtual copies.
class SnippetMatcher {
  const SnippetMatcher._();

  static SnippetMatch? findMatch(
    String haystack,
    String needle, {
    int? preferredOffset,
  }) {
    final cleanNeedle = _normalizeTokens(needle);
    if (cleanNeedle.isEmpty) return null;

    final indexed = _indexAlphaNum(haystack);
    if (indexed.normalized.isEmpty) return null;

    final matches = <SnippetMatch>[];
    var searchFrom = 0;
    while (true) {
      final idx = indexed.normalized.indexOf(cleanNeedle, searchFrom);
      if (idx == -1) break;

      final endNormIdx = idx + cleanNeedle.length - 1;
      final origStart = indexed.originalIndices[idx];
      final origEnd = indexed.originalIndices[endNormIdx] + 1;

      matches.add(
        SnippetMatch(
          startOffset: origStart,
          endOffset: origEnd,
          matchedText: haystack.substring(origStart, origEnd),
        ),
      );
      searchFrom = idx + 1;
    }

    if (matches.isEmpty) return null;
    if (preferredOffset == null || matches.length == 1) {
      return matches.first;
    }

    matches.sort((a, b) {
      final distA = (a.endOffset - preferredOffset).abs();
      final distB = (b.endOffset - preferredOffset).abs();
      return distA.compareTo(distB);
    });
    return matches.first;
  }

  static String _normalizeTokens(String input) {
    final buffer = StringBuffer();
    var lastWasSpace = true;
    for (final rune in input.toLowerCase().runes) {
      if (_isAsciiAlphaNum(rune)) {
        buffer.writeCharCode(rune);
        lastWasSpace = false;
      } else if (!lastWasSpace) {
        buffer.write(' ');
        lastWasSpace = true;
      }
    }
    return buffer.toString().trim();
  }

  static ({String normalized, List<int> originalIndices}) _indexAlphaNum(
    String input,
  ) {
    final chars = <int>[];
    final origIdx = <int>[];
    var lastWasSpace = true;

    for (var i = 0; i < input.length; i++) {
      final lower = input[i].toLowerCase().codeUnitAt(0);
      if (_isAsciiAlphaNum(lower)) {
        chars.add(lower);
        origIdx.add(i);
        lastWasSpace = false;
      } else if (!lastWasSpace) {
        chars.add(32); // space
        origIdx.add(i);
        lastWasSpace = true;
      }
    }

    while (chars.isNotEmpty && chars.last == 32) {
      chars.removeLast();
      origIdx.removeLast();
    }

    return (
      normalized: String.fromCharCodes(chars),
      originalIndices: origIdx,
    );
  }

  static bool _isAsciiAlphaNum(int code) {
    return (code >= 48 && code <= 57) || (code >= 97 && code <= 122);
  }
}
