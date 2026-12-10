import 'package:book_buddy_shared/book_buddy_shared.dart';

import 'spoiler_safe_context_builder.dart';

/// Prompt text for spoiler-safe summaries. Every prompt is built only from a
/// [SpoilerSafeContext] (or summaries of one), never from raw chapters.
class SummaryPrompts {
  const SummaryPrompts._();

  static const String system = '''
You are Book Buddy, a reading companion. The reader is partway through a book and you are given ONLY the part they have already read.

Rules:
- Use only the text provided. Do not use anything you may know about this book, its author, adaptations, sequels or reviews, even if you recognize it.
- Never reveal, hint at, foreshadow or speculate about anything that happens after the provided text. Do not mention the ending or how much of the book is left.
- For fiction, recap the story: who did what, what changed, and why it matters. For non-fiction, recap the key ideas, arguments and examples.
- Write clear Markdown: short paragraphs and "- " bullet points, **bold** for names or terms worth remembering. Use "##" headings only where asked.
- Do not open with phrases like "Here is a summary". Do not quote long passages.''';

  static String bookLine(Book book) {
    final authors = book.authors.isEmpty
        ? ''
        : ' by ${book.authors.join(', ')}';
    return 'Book: "${book.title}"$authors';
  }

  static String completeChapter(Book book, ContextChapter chapter) =>
      '''
${bookLine(book)}
Chapter: ${chapter.title}

Summarize this whole chapter for a reader who has just finished it, in 120–250 words: one sentence on what the chapter is about, then 3–6 bullets with the key events or ideas. No headings.

<chapter_text>
${chapter.text}
</chapter_text>''';

  static String partialChapter(Book book, ContextChapter chapter) =>
      '''
${bookLine(book)}
Chapter: ${chapter.title} (the reader stopped partway through; the text below ends exactly where they stopped)

Summarize what the reader has read of this chapter so far, in 80–200 words: one sentence of overview, then 2–5 bullets. End with one line starting "**Where you stopped:**" describing the last moment or point in the text. No headings. Do not guess how the chapter continues.

<chapter_text_so_far>
${chapter.text}
</chapter_text_so_far>''';

  static String rollup(
    Book book, {
    required List<({ContextChapter chapter, String summary})> parts,
    required String notes,
    required int bookmarkPage,
  }) {
    final sections = parts
        .map(
          (p) =>
              '### ${p.chapter.title}${p.chapter.isComplete ? '' : ' (read up to here)'}\n${p.summary.trim()}',
        )
        .join('\n\n');
    return '''
${bookLine(book)}
The reader's bookmark is on page $bookmarkPage. Below are summaries of every chapter they have read, in order; the last may be partial.

Write a cohesive recap of everything so far (300–600 words) using exactly these sections:
## Story so far   (use "## Key ideas so far" instead if the book is non-fiction)
A flowing recap that connects the chapters, not a chapter-by-chapter list.
## Key people & ideas
3–8 bullets: who or what matters and why, as of the bookmark.
## Where you left off
2–3 sentences on the situation or argument at the bookmark.
${notes.isEmpty ? '' : '''## From your notes
2–4 bullets connecting the reader's own highlights and notes below to the recap. Refer to them, don't just repeat them.
'''}
<chapter_summaries>
$sections
</chapter_summaries>
${notes.isEmpty ? '' : '\n<reader_notes>\n$notes\n</reader_notes>'}''';
  }

  static String singlePassSoFar(
    Book book,
    SpoilerSafeContext context, {
    required String notes,
    required int bookmarkPage,
  }) {
    final text = context.chapters
        .map((c) => '### ${c.title}\n${c.text}')
        .join('\n\n');
    return '''
${bookLine(book)}
The reader's bookmark is on page $bookmarkPage. The text below is everything they have read, ending exactly at the bookmark.

Write a recap of everything so far (200–500 words) using exactly these sections:
## Story so far   (use "## Key ideas so far" instead if the book is non-fiction)
## Key people & ideas
3–8 bullets.
## Where you left off
2–3 sentences.
${notes.isEmpty ? '' : '## From your notes\n2–4 bullets connecting the reader\'s own highlights and notes below to the recap.\n'}
<text_read_so_far>
$text
</text_read_so_far>
${notes.isEmpty ? '' : '\n<reader_notes>\n$notes\n</reader_notes>'}''';
  }

  static String sessionRecap(
    Book book,
    SpoilerSafeContext context, {
    required String notes,
    required int fromPage,
    required int toPage,
  }) {
    final text = context.chapters
        .map(
          (c) => '### ${c.title}${c.isComplete ? '' : ' (excerpt)'}\n${c.text}',
        )
        .join('\n\n');
    return '''
${bookLine(book)}
In their last reading session the reader went from page $fromPage to page $toPage. The text below is exactly what they read in that session.

Write a short "last time" recap to help them pick up again (120–300 words) using exactly these sections:
## Last session
What happened or what was argued, in order; bullets are fine.
## Where you left off
1–2 sentences on the moment or point where the text ends.
${notes.isEmpty ? '' : '## Your notes from the session\n1–3 bullets connecting the reader\'s highlights and notes below.\n'}
<session_text>
$text
</session_text>
${notes.isEmpty ? '' : '\n<reader_notes>\n$notes\n</reader_notes>'}''';
  }

  /// Formats the reader's spoiler-safe highlights/notes for a prompt.
  static String notes(List<Annotation> annotations) {
    final buf = StringBuffer();
    for (final a in annotations) {
      final reply = a.parentAnnotationId != null;
      final where = [
        if (a.pageNumber != null) 'p. ${a.pageNumber}',
        if (a.chapterLabel != null && a.chapterLabel!.isNotEmpty)
          a.chapterLabel!,
      ].join(', ');
      final quote = a.highlightedText?.trim();
      final note = a.noteText?.trim();
      final pieces = [
        if (quote != null && quote.isNotEmpty)
          'highlighted "${_clip(quote, 400)}"',
        if (note != null && note.isNotEmpty) 'note: ${_clip(note, 600)}',
      ];
      if (pieces.isEmpty) continue;
      buf.writeln(
        '${reply ? '  - follow-up' : '-'}${where.isEmpty ? '' : ' [$where]'} ${pieces.join(' — ')}',
      );
    }
    return buf.toString().trim();
  }

  static String _clip(String s, int max) =>
      s.length <= max ? s : '${s.substring(0, max)}…';
}
