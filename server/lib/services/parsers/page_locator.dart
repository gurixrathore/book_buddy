/// Where each PDF page starts in a chapter's cleaned text.
///
/// The cleaned text joins paragraphs across pages, drops running heads and
/// diagram labels, and moves footnotes, so page breaks aren't kept in it.
/// Instead each page's words are matched, in order, to the text's words
/// (as for styling); a page starts at its first words found there.
library;

import 'heading_locator.dart' show headingKey;
import 'style_locator.dart';

/// How many words in a row must come from a page before it counts as
/// started, so a stray match can't move a page start.
const _confirmRun = 3;

/// Start offsets in [text] (one per page, in order) of the pages whose
/// words are [pageWords]. The first page starts at 0; a page with no words
/// found in the text (a full-page figure, a blank page) starts where the
/// next one does, and starts never go backwards.
List<int> locatePageStarts(String text, List<List<String>> pageWords) {
  if (pageWords.isEmpty) return const [];
  final source = StringBuffer();
  final pageOf = <int>[];
  final keyedWords = List.filled(pageWords.length, 0);
  for (final (p, words) in pageWords.indexed) {
    for (final w in words) {
      final key = headingKey(w);
      if (key.isEmpty) continue;
      source.write(key);
      pageOf.addAll(List.filled(key.length, p));
      keyedWords[p]++;
    }
  }

  final target = textWords(text);
  final starts = List<int?>.filled(pageWords.length, null);
  var confirmed = 0; // the latest page found to have started
  int? runPage;
  var runStart = 0;
  var runLength = 0;
  alignWords(
    source.toString(),
    target,
    onMatch: (i, at) {
      final page = pageOf[at];
      if (page != runPage) {
        runPage = page;
        runStart = target[i].start;
        runLength = 0;
      }
      runLength++;
      final needed = keyedWords[page] < _confirmRun
          ? keyedWords[page]
          : _confirmRun;
      if (page > confirmed && runLength >= needed && starts[page] == null) {
        starts[page] = runStart;
        confirmed = page;
      }
    },
  );

  final out = List.filled(pageWords.length, 0);
  var next = text.length;
  for (var p = pageWords.length - 1; p >= 1; p--) {
    next = starts[p] ?? next;
    out[p] = next;
  }
  // Never backwards (a later page found before an earlier one).
  for (var p = 1; p < out.length; p++) {
    if (out[p] < out[p - 1]) out[p] = out[p - 1];
  }
  return out;
}

/// [pageStarts] of [from] (text parsed afresh) moved onto [text] (the same
/// chapter as stored by an earlier version of the parser).
List<int> relocatePageStarts(String text, String from, List<int> pageStarts) {
  if (pageStarts.isEmpty) return const [];
  return locatePageStarts(text, [
    for (final (p, start) in pageStarts.indexed)
      [
        for (final w in textWords(
          from.substring(
            start,
            p + 1 < pageStarts.length ? pageStarts[p + 1] : from.length,
          ),
        ))
          w.word,
      ],
  ]);
}
