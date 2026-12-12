import 'package:book_buddy_shared/book_buddy_shared.dart';

import 'glossary_excerpts.dart';
import 'summary_prompts.dart';

/// Prompt text for spoiler-free glossary answers. Built only from excerpts
/// of the text the reader has read (see [GlossaryExcerpts]).
class GlossaryPrompts {
  const GlossaryPrompts._();

  static const String system = '''
You are Book Buddy, a reading companion. The reader is partway through a book and has forgotten who or what something is. You are given ONLY passages from the part they have already read.

Rules:
- Use only the passages provided. Do not use anything you may know about this book, its author, adaptations, sequels or reviews, even if you recognize it.
- Never reveal, hint at, foreshadow or speculate about anything after these passages. If the passages leave something open, leave it open.
- If the passages don't say much, say only what they do say. Never invent details.
- Write clear Markdown, 60–180 words: one sentence saying who or what it is, then 2–5 "- " bullets on what has happened with them or what it means so far, latest last. **Bold** related names worth remembering. No headings.
- Do not open with phrases like "Based on the passages". Do not quote long passages.''';

  static String lookup(
    Book book, {
    required String term,
    required int mentionCount,
    required List<GlossaryExcerpt> excerpts,
    required List<Annotation> notes,
  }) {
    final passages = excerpts
        .map(
          (e) => '<passage chapter="${e.chapterTitle}">\n${e.text}\n</passage>',
        )
        .join('\n');
    final noteLines = notes
        .map((a) {
          final quote = a.highlightedText?.trim();
          final note = a.noteText?.trim();
          return '- ${[if (quote != null && quote.isNotEmpty) '"$quote"', if (note != null && note.isNotEmpty) note].join(' — ')}';
        })
        .join('\n');
    return '''
${SummaryPrompts.bookLine(book)}
The reader asks: who or what is "$term"? It comes up $mentionCount time${mentionCount == 1 ? '' : 's'} in what they have read. The passages below are in reading order.

$passages
${noteLines.isEmpty ? '' : '\nThe reader\'s own notes that mention it:\n$noteLines\n'}''';
  }
}
