import 'package:book_buddy_shared/book_buddy_shared.dart';

import '../ai/spoiler_safe_context_builder.dart';
import '../ai/summary_prompts.dart';

/// A passage of already-read text for a quiz prompt.
class TriviaExcerpt {
  const TriviaExcerpt(this.chapterTitle, this.text);
  final String chapterTitle;
  final String text;
}

class TriviaPrompts {
  const TriviaPrompts._();

  static const String system = '''
You are Book Buddy, a reading companion that writes short multiple-choice quizzes to help a reader remember what they have read. You are given ONLY text the reader has already read.

Rules:
- Every question must be answerable from the provided material alone. Do not use anything you may know about this book, its author, adaptations or reviews.
- Never ask about, hint at or reveal anything after the provided text.
- Ask about things worth remembering: key events, ideas, arguments, people, causes and consequences. Avoid trivial details (exact numbers, minor names) unless they matter.
- Each question has exactly 4 options: one clearly correct, three plausible distractors drawn from the same material. Don't use "All of the above" or "None of the above".
- "explanation": 1–2 sentences saying why the answer is right, grounded in the text.
- "chapter": the title of the chapter where the answer is found, copied from the material.''';

  /// Cool-down: what was just read in the last session.
  static String coolDown(
    Book book, {
    required List<TriviaExcerpt> excerpts,
    required bool sampled,
    required String notes,
    required int fromPage,
    required int toPage,
    required int count,
  }) =>
      '''
${SummaryPrompts.bookLine(book)}
The reader just finished a session, reading from page $fromPage to page $toPage, and is about to shelve the book.

Write $count questions about what they read in this session, to help it stick.${notes.isEmpty ? '' : ' Make at least one question about a passage the reader highlighted or noted (listed under reader_notes); they marked those as important.'}
${sampled ? 'The session was long, so the text below is a selection of passages from it.\n' : ''}
${_material(excerpts)}
${notes.isEmpty ? '' : '\n<reader_notes>\n$notes\n</reader_notes>'}''';

  /// Warm-up: everything up to the bookmark, before resuming.
  static String warmUp(
    Book book, {
    required List<({String title, String summary})> chapterSummaries,
    required List<TriviaExcerpt> excerpts,
    required String notes,
    required List<String> previouslyMissed,
    required int bookmarkPage,
    required int count,
  }) {
    final summaries = chapterSummaries
        .map((c) => '### ${c.title}\n${c.summary.trim()}')
        .join('\n\n');
    return '''
${SummaryPrompts.bookLine(book)}
The reader is about to resume this book from page $bookmarkPage, possibly after a break. Write $count questions that check how much they remember of everything read so far.

Mix questions across the book so far, with more on the most recent chapters (they lead straight into where the reader resumes).${previouslyMissed.isEmpty ? '' : '\nIn earlier quizzes the reader missed questions about: ${previouslyMissed.join('; ')}. Include one question revisiting that material if it appears below.'}
${notes.isEmpty ? '' : 'Where it fits, ask about something the reader highlighted or noted.\n'}
${summaries.isEmpty ? '' : '<chapter_summaries>\n$summaries\n</chapter_summaries>\n'}
${_material(excerpts)}
${notes.isEmpty ? '' : '\n<reader_notes>\n$notes\n</reader_notes>'}''';
  }

  static String _material(List<TriviaExcerpt> excerpts) {
    final body = excerpts
        .map((e) => '### ${e.chapterTitle}\n${e.text.trim()}')
        .join('\n\n[…]\n\n');
    return '<text_read>\n$body\n</text_read>';
  }

  /// Picks passages from [context] totalling about [budgetChars].
  ///
  /// When everything fits, it is returned whole. Otherwise roughly
  /// [pieceChars]-long passages are taken, evenly spaced, or — with
  /// [recentShare] > 0 — with that share of them from the last 30% of the
  /// text. Passages start at a paragraph or sentence boundary when one is
  /// near. All text comes from the (spoiler-safe) context pieces.
  static ({List<TriviaExcerpt> excerpts, bool sampled}) sample(
    SpoilerSafeContext context, {
    int budgetChars = 60000,
    int pieceChars = 4000,
    double recentShare = 0,
  }) {
    final pieces = context.chapters.where((c) => c.text.trim().isNotEmpty);
    final total = pieces.fold<int>(0, (n, c) => n + c.text.length);
    if (total <= budgetChars) {
      return (
        excerpts: [for (final c in pieces) TriviaExcerpt(c.title, c.text)],
        sampled: false,
      );
    }

    final count = (budgetChars / pieceChars).floor().clamp(1, 50);
    final recentCount = (count * recentShare).round();
    final evenCount = count - recentCount;
    final recentStart = (total * 0.7).floor();
    final starts = <int>[
      for (var i = 0; i < evenCount; i++)
        ((total - pieceChars) * i / (evenCount == 1 ? 1 : evenCount - 1))
            .floor(),
      for (var i = 0; i < recentCount; i++)
        recentStart +
            ((total - pieceChars - recentStart) * (i + 1) / (recentCount + 1))
                .floor(),
    ]..sort();

    // Map book-window positions to (piece, local offset).
    final flat = pieces.toList();
    final excerpts = <TriviaExcerpt>[];
    var lastEnd = -1;
    for (final globalStart in starts) {
      var offset = globalStart < lastEnd ? lastEnd : globalStart;
      for (final c in flat) {
        if (offset >= c.text.length) {
          offset -= c.text.length;
          continue;
        }
        final start = _snapForward(c.text, offset);
        final end = (start + pieceChars).clamp(0, c.text.length);
        if (end - start > pieceChars ~/ 4) {
          excerpts.add(TriviaExcerpt(c.title, c.text.substring(start, end)));
        }
        break;
      }
      lastEnd = globalStart + pieceChars;
    }
    return (excerpts: excerpts, sampled: true);
  }

  static int _snapForward(String text, int offset) {
    final limit = (offset + 400).clamp(0, text.length);
    final para = text.indexOf('\n\n', offset);
    if (para != -1 && para < limit) return para + 2;
    final sentence = text.indexOf('. ', offset);
    if (sentence != -1 && sentence < limit) return sentence + 2;
    return offset;
  }
}
