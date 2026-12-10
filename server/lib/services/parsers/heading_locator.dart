/// Finds section headings inside a chapter's reading text.
///
/// Parsers know which lines are headings (PDF bookmarks or larger type,
/// EPUB/HTML heading tags) but not where they end up once the text has
/// been cleaned and joined. They pass the headings along as [HeadingHint]s,
/// and [locateHeadings] matches each hint to the paragraph that holds it.
/// The chapter text itself is never changed, so character offsets used by
/// highlights, bookmarks and summaries stay valid.
library;

/// A heading the parser saw, in reading order.
class HeadingHint {
  const HeadingHint(this.text, this.level);

  final String text;

  /// 1 for a section, 2 for a sub-section, and so on to [maxHeadingLevel].
  final int level;
}

/// A heading found in a chapter's text; offsets are relative to the
/// chapter text.
class LocatedHeading {
  const LocatedHeading({
    required this.title,
    required this.level,
    required this.start,
    required this.end,
  });

  final String title;
  final int level;
  final int start;
  final int end;

  Map<String, dynamic> toJson() => {
    'title': title,
    'level': level,
    'start': start,
    'end': end,
  };

  static LocatedHeading fromJson(Map<String, dynamic> json) => LocatedHeading(
    title: json['title'] as String,
    level: json['level'] as int,
    start: json['start'] as int,
    end: json['end'] as int,
  );
}

/// Deepest heading level kept: section, sub-section, sub-sub-section and
/// one more. Anything deeper is shown at this level.
const maxHeadingLevel = 4;

/// Headings are short; anything longer is a body paragraph.
const _maxHeadingLength = 160;

/// How far ahead in the hints a paragraph may match, so a hint that never
/// appears in the text (e.g. a bookmark for a figure) doesn't stop the
/// rest from being found.
const _lookahead = 6;

/// Letters and digits only, lower-cased: "Who Should Read this Book?" and
/// "WHO SHOULD READ THIS BOOK" compare equal.
String headingKey(String s) => s
    .toLowerCase()
    .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), '');

/// Matches [hints] (in reading order) to whole paragraphs of [text].
List<LocatedHeading> locateHeadings(String text, List<HeadingHint> hints) {
  if (hints.isEmpty || text.isEmpty) return const [];
  final keys = [for (final h in hints) headingKey(h.text)];
  final found = <LocatedHeading>[];
  var next = 0;

  final paragraph = RegExp(r'[^\n](?:[^\n]|\n(?!\n))*');
  for (final m in paragraph.allMatches(text)) {
    if (next >= hints.length) break;
    final raw = m.group(0)!;
    final trimmed = raw.trim();
    if (trimmed.isEmpty || trimmed.length > _maxHeadingLength) continue;
    final key = headingKey(trimmed);
    if (key.isEmpty) continue;
    final last = (next + _lookahead).clamp(0, hints.length);
    for (var j = next; j < last; j++) {
      if (keys[j] != key) continue;
      final lead = raw.length - raw.trimLeft().length;
      final start = m.start + lead;
      found.add(
        LocatedHeading(
          title: trimmed.replaceAll(RegExp(r'\s+'), ' '),
          level: hints[j].level.clamp(1, maxHeadingLevel),
          start: start,
          end: start + trimmed.length,
        ),
      );
      next = j + 1;
      break;
    }
  }
  return found;
}
