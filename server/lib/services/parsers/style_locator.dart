/// Bold, italic, underlined and code text inside a chapter.
///
/// Styling is kept apart from the chapter text, as ranges, so the text and
/// every offset into it stay exactly as they are. Parsers report styling
/// in one of two ways:
///
/// * HTML and EPUB know exactly which text a `<b>` or `<em>` covers. They
///   count the non-space characters written before and inside it
///   ([StyleMark]); whitespace clean-up can't change those counts, so
///   [placeStyleMarks] finds the same characters in the final text.
/// * PDFs only say which font each word is set in, in a separate pass
///   over the file. [alignStyledWords] matches those words, in order, to
///   the words of the cleaned text.
library;

import 'package:book_buddy_shared/book_buddy_shared.dart';

import 'heading_locator.dart' show headingKey;
import 'image_locator.dart' show imageMarker;

/// Styled text by non-space character count: [start] non-space
/// characters come before it, and it ends after [end] of them.
class StyleMark {
  const StyleMark(this.kind, this.start, this.end);

  final TextStyleKind kind;
  final int start;
  final int end;

  StyleMark shift(int by) => StyleMark(kind, start + by, end + by);
}

/// A word as the PDF sets it, with its font's styles.
class StyledWord {
  const StyledWord(this.text, this.kinds);

  final String text;
  final Set<TextStyleKind> kinds;
}

/// A word of a chapter's text: where it is, and its letters and digits.
typedef TextWord = ({int start, int end, String key, String word});

/// The words of [text], in order.
List<TextWord> textWords(String text) => [
  for (final m in _word.allMatches(text))
    (
      start: m.start,
      end: m.end,
      key: headingKey(m.group(0)!),
      word: m.group(0)!,
    ),
];

/// Finds the words of a chapter's text, in order, in [source]: the letters
/// and digits of the PDF's own words, run together in the PDF's order.
/// Words the PDF doesn't have where expected are skipped, as are PDF words
/// the text dropped (running heads, diagram labels).
///
/// [onMatch] gets each found word's index in [target] and where its
/// letters start in [source]. [onSymbol] gets words with no letters or
/// digits ("$", "—") and how far into [source] matching had got.
void alignWords(
  String source,
  List<TextWord> target, {
  required void Function(int i, int at) onMatch,
  void Function(int i, int reached)? onSymbol,
}) {
  var j = 0;
  for (var i = 0; i < target.length; i++) {
    final key = target[i].key;
    if (key.isEmpty) {
      onSymbol?.call(i, j);
      continue;
    }
    var at = source.startsWith(key, j) ? j : -1;
    if (at < 0) {
      // Skip ahead to where this word and the next few appear together.
      final probe = StringBuffer();
      var taken = 0;
      for (var n = i; n < target.length && taken < 4; n++) {
        if (target[n].key.isEmpty) continue;
        probe.write(target[n].key);
        taken++;
      }
      final end = (j + _searchAhead + probe.length).clamp(0, source.length);
      final found = source.substring(j, end).indexOf(probe.toString());
      if (found >= 0) at = j + found;
    }
    if (at < 0) continue;
    onMatch(i, at);
    j = at + key.length;
  }
}

/// Styled text in a chapter; offsets relative to the chapter text.
class LocatedStyle {
  const LocatedStyle(this.kind, this.start, this.end);

  final TextStyleKind kind;
  final int start;
  final int end;

  Map<String, dynamic> toJson() => {'k': kind.wireValue, 's': start, 'e': end};

  static LocatedStyle? fromJson(Map<String, dynamic> json) {
    final kind = TextStyleKind.fromWire(json['k'] as String?);
    return kind == null
        ? null
        : LocatedStyle(kind, json['s'] as int, json['e'] as int);
  }

  @override
  bool operator ==(Object other) =>
      other is LocatedStyle &&
      other.kind == kind &&
      other.start == start &&
      other.end == end;

  @override
  int get hashCode => Object.hash(kind, start, end);

  @override
  String toString() => '${kind.name}($start-$end)';
}

bool _isSpace(String ch) => ch.trim().isEmpty;

/// Builds text while counting its non-space characters (image markers
/// aren't text and don't count), so styling can be recorded as
/// [StyleMark]s.
class CountingBuffer implements StringSink {
  final StringBuffer _buffer = StringBuffer();
  int _nonSpace = 0;

  int get nonSpace => _nonSpace;
  int get length => _buffer.length;
  bool get isEmpty => _buffer.isEmpty;
  bool get isNotEmpty => _buffer.isNotEmpty;

  @override
  void write(Object? object) {
    final s = '$object';
    for (var i = 0; i < s.length; i++) {
      final ch = s[i];
      if (ch != imageMarker && !_isSpace(ch)) _nonSpace++;
    }
    _buffer.write(s);
  }

  @override
  void writeAll(Iterable<Object?> objects, [String separator = '']) =>
      write(objects.join(separator));

  @override
  void writeCharCode(int charCode) => write(String.fromCharCode(charCode));

  @override
  void writeln([Object? object = '']) => write('$object\n');

  void clear() {
    _buffer.clear();
    _nonSpace = 0;
  }

  @override
  String toString() => _buffer.toString();
}

/// Non-space characters in [text], not counting image markers.
int countNonSpace(String text) {
  var n = 0;
  for (var i = 0; i < text.length; i++) {
    final ch = text[i];
    if (ch != imageMarker && !_isSpace(ch)) n++;
  }
  return n;
}

/// The styles of an HTML element, from its tag and inline `style`.
Set<TextStyleKind> htmlStyleKinds(String tag, String? style) {
  final kinds = <TextStyleKind>{
    if (const {'b', 'strong'}.contains(tag)) TextStyleKind.bold,
    if (const {'i', 'em', 'cite', 'dfn', 'var'}.contains(tag))
      TextStyleKind.italic,
    if (const {'u', 'ins'}.contains(tag)) TextStyleKind.underline,
    if (const {'code', 'kbd', 'samp', 'tt', 'pre'}.contains(tag))
      TextStyleKind.code,
  };
  final css = (style ?? '').toLowerCase().replaceAll(' ', '');
  if (RegExp(r'font-weight:(bold|[6-9]00)').hasMatch(css)) {
    kinds.add(TextStyleKind.bold);
  }
  if (RegExp(r'font-style:(italic|oblique)').hasMatch(css)) {
    kinds.add(TextStyleKind.italic);
  }
  if (css.contains('text-decoration:underline')) {
    kinds.add(TextStyleKind.underline);
  }
  return kinds;
}

/// The styles a PDF font's name says it has, e.g. "ABCDEF+MinionPro-It"
/// is italic and "UbuntuMono" is code.
Set<TextStyleKind> pdfFontStyleKinds(String family) {
  final name = family.contains('+')
      ? family.substring(family.indexOf('+') + 1)
      : family;
  return {
    if (RegExp(
      r'bold|semibold|demi|black|heavy',
      caseSensitive: false,
    ).hasMatch(name))
      TextStyleKind.bold,
    // "Italic", or "It" as its own part of the name ("-It", "BoldIt").
    if (RegExp(r'italic|oblique', caseSensitive: false).hasMatch(name) ||
        RegExp(r'It($|[^a-z])').hasMatch(name))
      TextStyleKind.italic,
    if (RegExp(
      r'mono|courier|consolas|menlo|typewriter|code',
      caseSensitive: false,
    ).hasMatch(name))
      TextStyleKind.code,
  };
}

final _listMarker = RegExp(r'(?:[•◦▪]|\d+\.) ');

/// [marks] (counted in the text before clean-up) as ranges of [text].
List<LocatedStyle> placeStyleMarks(String text, List<StyleMark> marks) {
  if (marks.isEmpty) return const [];
  // Offset of each non-space character.
  final positions = <int>[
    for (var i = 0; i < text.length; i++)
      if (text[i] != imageMarker && !_isSpace(text[i])) i,
  ];
  final out = <LocatedStyle>[];
  for (final m in marks) {
    final start = m.start.clamp(0, positions.length);
    final end = m.end.clamp(start, positions.length);
    if (end <= start) continue;
    var from = positions[start];
    // A list item's marker is written with its first text; it isn't styled.
    final marker = _listMarker.matchAsPrefix(text, from);
    if (marker != null) from = marker.end;
    if (from >= positions[end - 1] + 1) continue;
    out.add(LocatedStyle(m.kind, from, positions[end - 1] + 1));
  }
  return mergeStyles(text, out);
}

final _word = RegExp(r'\S+');

/// How far ahead (in letters and digits) to look for a word the text
/// skipped to: diagram labels, running headers and footnotes are in the
/// PDF but not in the text where they appear.
const _searchAhead = 4000;

/// Styles for the words of [text], matched in order to [words] (which may
/// hold words the text left out, and lack words the text added).
///
/// Matching is by letters and digits only, so it doesn't matter how each
/// side splits words: the PDF's "compo‐" "nents" or "$1" "," "$2" match
/// the text's "components" and "$1,$2".
List<LocatedStyle> alignStyledWords(String text, List<StyledWord> words) {
  if (words.every((w) => w.kinds.isEmpty)) return const [];
  // The PDF's letters and digits, and the styles of each.
  final source = StringBuffer();
  final sourceKinds = <Set<TextStyleKind>>[];
  // Words with no letters or digits ("$", "—"), by where they fall.
  final symbols = <int, List<StyledWord>>{};
  for (final w in words) {
    final key = headingKey(w.text);
    if (key.isEmpty) {
      symbols.putIfAbsent(sourceKinds.length, () => []).add(w);
    }
    source.write(key);
    for (var n = 0; n < key.length; n++) {
      sourceKinds.add(w.kinds);
    }
  }
  final target = textWords(text);

  final kindsOf = List<Set<TextStyleKind>>.filled(target.length, const {});
  alignWords(
    source.toString(),
    target,
    onSymbol: (i, j) {
      // Styled like the same symbol at this point in the PDF, if any.
      for (final w in symbols[j] ?? const <StyledWord>[]) {
        if (w.text == target[i].word) {
          kindsOf[i] = w.kinds;
          break;
        }
      }
    },
    onMatch: (i, at) {
      // A style counts when it covers at least half the word.
      final key = target[i].key;
      final counts = <TextStyleKind, int>{};
      for (var n = at; n < at + key.length; n++) {
        for (final k in sourceKinds[n]) {
          counts[k] = (counts[k] ?? 0) + 1;
        }
      }
      kindsOf[i] = {
        for (final e in counts.entries)
          if (e.value * 2 >= key.length) e.key,
      };
    },
  );

  // Runs of words that share a style.
  final out = <LocatedStyle>[];
  for (final kind in TextStyleKind.values) {
    int? runStart;
    var runEnd = 0;
    for (var i = 0; i < target.length; i++) {
      if (kindsOf[i].contains(kind)) {
        runStart ??= target[i].start;
        runEnd = target[i].end;
      } else if (runStart != null) {
        out.add(LocatedStyle(kind, runStart, runEnd));
        runStart = null;
      }
    }
    if (runStart != null) out.add(LocatedStyle(kind, runStart, runEnd));
  }
  return mergeStyles(text, out);
}

/// [styles] of [from] (text parsed afresh) moved onto [text] (the same
/// chapter as stored by an earlier version of the parser), word by word.
List<LocatedStyle> relocateStyles(
  String text,
  String from,
  List<LocatedStyle> styles,
) {
  if (styles.isEmpty) return const [];
  final words = [
    for (final m in _word.allMatches(from))
      StyledWord(m.group(0)!, {
        for (final s in styles)
          if (s.start < m.end && s.end > m.start) s.kind,
      }),
  ];
  return alignStyledWords(text, words);
}

/// Sorted by start; runs of one kind that touch, or are only whitespace
/// apart, become one.
List<LocatedStyle> mergeStyles(String text, List<LocatedStyle> styles) {
  final byKind = <TextStyleKind, List<LocatedStyle>>{};
  for (final s in styles) {
    if (s.end > s.start) byKind.putIfAbsent(s.kind, () => []).add(s);
  }
  final out = <LocatedStyle>[];
  for (final runs in byKind.values) {
    runs.sort((a, b) => a.start.compareTo(b.start));
    var current = runs.first;
    for (final r in runs.skip(1)) {
      final gap = r.start <= current.end
          ? ''
          : text.substring(current.end, r.start);
      if (gap.trim().isEmpty && !gap.contains('\n\n')) {
        if (r.end > current.end) {
          current = LocatedStyle(current.kind, current.start, r.end);
        }
      } else {
        out.add(current);
        current = r;
      }
    }
    out.add(current);
  }
  out.sort((a, b) {
    final byStart = a.start.compareTo(b.start);
    return byStart != 0 ? byStart : a.kind.index.compareTo(b.kind.index);
  });
  return out;
}
