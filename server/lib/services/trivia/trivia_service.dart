import 'dart:convert';
import 'dart:math';

import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:postgres/postgres.dart';

import '../../auth/tenant_context.dart';
import '../../db/annotation_repository.dart';
import '../../db/book_repository.dart';
import '../../db/database.dart';
import '../ai/ai_provider.dart';
import '../ai/ai_service.dart';
import '../ai/spoiler_safe_context_builder.dart';
import '../ai/summary_prompts.dart';
import '../ai/summary_service.dart';
import 'trivia_parser.dart';
import 'trivia_prompts.dart';

/// Generates retention quizzes (cool-down after a session, warm-up before
/// resuming) strictly from text before the bookmark, and records answers.
class TriviaService {
  TriviaService({
    required AppDatabase database,
    required this.ai,
    required this.summaries,
    required this.books,
    required this.annotations,
    this.minChars = 600,
    Random? random,
  }) : _db = database,
       _random = random ?? Random();

  final AppDatabase _db;
  final AiService ai;

  /// Used for its reading-position loader (bookmark ↔ virtual copy).
  final SummaryService summaries;
  final BookRepository books;
  final AnnotationRepository annotations;
  final Random _random;

  /// Below this much readable text there's nothing worth quizzing on.
  final int minChars;

  Future<TriviaSession> generate(
    TenantContext tenant,
    String bookId,
    TriviaMode mode,
  ) async {
    final book = await books.getBookById(tenant, bookId);
    if (book == null) {
      throw const SummaryUnavailableException('not_found', 'Book not found');
    }
    final pos = await summaries.loadPosition(tenant, book);
    final allAnnotations =
        await annotations.listForBook(tenant, bookId) ?? const <Annotation>[];
    final model = await ai.preferredModel(tenant);

    final int min;
    final int fromPage;
    final String prompt;
    final SpoilerSafeContext ctx;

    if (mode == TriviaMode.preShelf) {
      final prev = pos.previous;
      final prevOffset = pos.previousOffset;
      if (prev != null && prevOffset != null && prevOffset >= pos.cutoff) {
        throw const SummaryUnavailableException(
          'no_new_reading',
          'Your bookmark hasn’t moved forward since last time, so there’s '
              'nothing new to quiz you on.',
        );
      }
      min = prev == null ? 0 : (prevOffset ?? 0);
      fromPage = prev?.pageNumber ?? 1;
      ctx = SpoilerSafeContextBuilder.build(
        chapters: pos.chapters,
        minCharOffset: min,
        maxCharOffset: pos.cutoff,
        annotations: allAnnotations,
        bookmarkPage: pos.current.pageNumber,
        sessionStartPage: prev?.pageNumber,
      );
      _requireEnough(ctx);
      final sample = TriviaPrompts.sample(ctx);
      prompt = TriviaPrompts.coolDown(
        book,
        excerpts: sample.excerpts,
        sampled: sample.sampled,
        notes: SummaryPrompts.notes(ctx.annotations),
        fromPage: fromPage,
        toPage: pos.current.pageNumber,
        count: _countFor(ctx),
      );
    } else {
      min = 0;
      fromPage = 1;
      ctx = SpoilerSafeContextBuilder.build(
        chapters: pos.chapters,
        maxCharOffset: pos.cutoff,
        annotations: allAnnotations,
        bookmarkPage: pos.current.pageNumber,
      );
      _requireEnough(ctx);
      // Cached whole-chapter summaries, only for chapters fully read.
      final complete = {
        for (final c in ctx.chapters)
          if (c.isComplete) c.chapterIndex,
      };
      final chapterSummaries = [
        for (final c in pos.chapters)
          if (complete.contains(c.chapterIndex) &&
              (c.cachedFullSummary?.trim().isNotEmpty ?? false))
            (title: c.title, summary: c.cachedFullSummary!),
      ];
      final sample = TriviaPrompts.sample(
        ctx,
        budgetChars: chapterSummaries.isEmpty ? 60000 : 40000,
        recentShare: 0.5,
      );
      prompt = TriviaPrompts.warmUp(
        book,
        chapterSummaries: chapterSummaries,
        excerpts: sample.excerpts,
        notes: SummaryPrompts.notes(ctx.annotations),
        previouslyMissed: await _previouslyMissed(tenant, bookId),
        bookmarkPage: pos.current.pageNumber,
        count: _countFor(ctx),
      );
    }

    final questions = await _askForQuestions(tenant, prompt, _countFor(ctx));
    return _store(
      tenant,
      book: book,
      bookmarkId: pos.current.id,
      mode: mode,
      start: min,
      end: pos.cutoff,
      fromPage: fromPage,
      toPage: pos.current.pageNumber,
      model: model,
      questions: questions,
    );
  }

  /// Newest first, without questions.
  Future<List<TriviaSession>?> history(
    TenantContext tenant,
    String bookId,
  ) async {
    if (await books.getBookById(tenant, bookId) == null) return null;
    final rows = await _db.withTenantTx(tenant, (tx) {
      return tx.execute(
        Sql.named('''
          SELECT $_sessionColumns FROM trivia_sessions s
          WHERE s.user_id = @userId::uuid AND s.book_id = @bookId::uuid
          ORDER BY s.created_at DESC LIMIT 30
        '''),
        parameters: {'userId': tenant.userId, 'bookId': bookId},
      );
    });
    return rows.map((r) => _mapSession(r, const [])).toList();
  }

  Future<TriviaSession?> getSession(
    TenantContext tenant,
    String sessionId,
  ) async {
    return _db.withTenantTx(tenant, (tx) => _load(tx, tenant, sessionId));
  }

  /// Records the first answer to [questionId]; later answers are ignored.
  /// Returns null if the session or question doesn't exist for [tenant].
  /// Throws [FormatException] for an option index out of range.
  Future<TriviaSession?> answer(
    TenantContext tenant,
    String sessionId,
    String questionId,
    int selectedIndex,
  ) {
    return _db.withTenantTx(tenant, (tx) async {
      final q = await tx.execute(
        Sql.named('''
          SELECT jsonb_array_length(q.options)
          FROM trivia_questions q
          JOIN trivia_sessions s ON s.id = q.session_id
          WHERE q.id = @questionId::uuid AND s.id = @sessionId::uuid
            AND s.user_id = @userId::uuid
          FOR UPDATE OF q
        '''),
        parameters: {
          'questionId': questionId,
          'sessionId': sessionId,
          'userId': tenant.userId,
        },
      );
      if (q.isEmpty) return null;
      final optionCount = q.first.first as int;
      if (selectedIndex < 0 || selectedIndex >= optionCount) {
        throw FormatException(
          'selectedOptionIndex must be between 0 and ${optionCount - 1}',
        );
      }
      await tx.execute(
        Sql.named('''
          UPDATE trivia_questions
          SET selected_option_index = @selected, answered_at = NOW()
          WHERE id = @questionId::uuid AND selected_option_index IS NULL
        '''),
        parameters: {'questionId': questionId, 'selected': selectedIndex},
      );
      await tx.execute(
        Sql.named('''
          UPDATE trivia_sessions s SET
            correct_count = agg.correct,
            completed_at = CASE
              WHEN agg.answered = s.total_questions
                THEN COALESCE(s.completed_at, NOW())
              ELSE NULL END
          FROM (
            SELECT
              count(*) FILTER (WHERE selected_option_index = correct_option_index) AS correct,
              count(selected_option_index) AS answered
            FROM trivia_questions WHERE session_id = @sessionId::uuid
          ) agg
          WHERE s.id = @sessionId::uuid AND s.user_id = @userId::uuid
        '''),
        parameters: {'sessionId': sessionId, 'userId': tenant.userId},
      );
      return _load(tx, tenant, sessionId);
    });
  }

  // ---------------------------------------------------------------------------

  void _requireEnough(SpoilerSafeContext ctx) {
    final chars = ctx.chapters.fold<int>(0, (n, c) => n + c.text.trim().length);
    if (chars < minChars) {
      throw const SummaryUnavailableException(
        'too_little_read',
        'There’s only a few lines to go on. Read a bit more, then try a quiz.',
      );
    }
  }

  static int _countFor(SpoilerSafeContext ctx) {
    final chars = ctx.chapters.fold<int>(0, (n, c) => n + c.text.length);
    return chars < 6000 ? TriviaParser.minQuestions : TriviaParser.maxQuestions;
  }

  Future<List<ParsedTriviaQuestion>> _askForQuestions(
    TenantContext tenant,
    String prompt,
    int count,
  ) async {
    TriviaFormatException? lastError;
    for (var attempt = 0; attempt < 2; attempt++) {
      final completion = await ai.generate(
        tenant,
        feature: 'trivia',
        systemInstruction: TriviaPrompts.system,
        prompt: prompt,
        jsonSchema: TriviaParser.schema,
      );
      try {
        return TriviaParser.parse(
          completion.text,
          random: _random,
          limit: count,
        );
      } on TriviaFormatException catch (e) {
        lastError = e;
      }
    }
    throw AiProviderException(
      AiErrorKind.unavailable,
      'Gemini’s quiz didn’t come out right (${lastError?.message}). Try again.',
    );
  }

  Future<List<String>> _previouslyMissed(
    TenantContext tenant,
    String bookId,
  ) async {
    final rows = await _db.withTenantTx(tenant, (tx) {
      return tx.execute(
        Sql.named('''
          SELECT q.chapter_label, max(q.answered_at) AS last_missed
          FROM trivia_questions q
          JOIN trivia_sessions s ON s.id = q.session_id
          WHERE s.user_id = @userId::uuid AND s.book_id = @bookId::uuid
            AND q.selected_option_index IS NOT NULL
            AND q.selected_option_index <> q.correct_option_index
            AND q.chapter_label IS NOT NULL
          GROUP BY q.chapter_label
          ORDER BY last_missed DESC
          LIMIT 4
        '''),
        parameters: {'userId': tenant.userId, 'bookId': bookId},
      );
    });
    return rows.map((r) => r.first as String).toList();
  }

  Future<TriviaSession> _store(
    TenantContext tenant, {
    required Book book,
    required String bookmarkId,
    required TriviaMode mode,
    required int start,
    required int end,
    required int fromPage,
    required int toPage,
    required String model,
    required List<ParsedTriviaQuestion> questions,
  }) {
    return _db.withTenantTx(tenant, (tx) async {
      final inserted = await tx.execute(
        Sql.named('''
          INSERT INTO trivia_sessions (
            user_id, book_id, bookmark_id, mode, start_char_offset,
            end_char_offset, from_page, to_page, model_id, total_questions
          ) VALUES (
            @userId::uuid, @bookId::uuid, @bookmarkId::uuid, @mode, @start,
            @end, @fromPage, @toPage, @model, @total
          ) RETURNING id::text
        '''),
        parameters: {
          'userId': tenant.userId,
          'bookId': book.id,
          'bookmarkId': bookmarkId,
          'mode': mode.wireValue,
          'start': start,
          'end': end,
          'fromPage': fromPage,
          'toPage': toPage,
          'model': model,
          'total': questions.length,
        },
      );
      final sessionId = inserted.first.first as String;
      for (var i = 0; i < questions.length; i++) {
        final q = questions[i];
        await tx.execute(
          Sql.named('''
            INSERT INTO trivia_questions (
              session_id, question_order, question_text, options,
              correct_option_index, explanation, chapter_label
            ) VALUES (
              @sessionId::uuid, @order, @text, @options::jsonb,
              @correct, @explanation, @chapter
            )
          '''),
          parameters: {
            'sessionId': sessionId,
            'order': i,
            'text': q.question,
            'options': jsonEncode(q.options),
            'correct': q.correctIndex,
            'explanation': q.explanation,
            'chapter': q.chapter,
          },
        );
      }
      return (await _load(tx, tenant, sessionId))!;
    });
  }

  static const _sessionColumns = '''
    s.id::text, s.user_id::text, s.book_id::text, s.bookmark_id::text,
    s.mode, s.start_char_offset, s.end_char_offset, s.from_page, s.to_page,
    s.model_id, s.total_questions, s.correct_count, s.completed_at,
    s.created_at
  ''';

  Future<TriviaSession?> _load(
    TxSession tx,
    TenantContext tenant,
    String sessionId,
  ) async {
    final rows = await tx.execute(
      Sql.named('''
        SELECT $_sessionColumns FROM trivia_sessions s
        WHERE s.id = @id::uuid AND s.user_id = @userId::uuid
      '''),
      parameters: {'id': sessionId, 'userId': tenant.userId},
    );
    if (rows.isEmpty) return null;
    final qRows = await tx.execute(
      Sql.named('''
        SELECT id::text, question_order, question_text, options,
               correct_option_index, selected_option_index, explanation,
               chapter_label
        FROM trivia_questions WHERE session_id = @id::uuid
        ORDER BY question_order
      '''),
      parameters: {'id': sessionId},
    );
    final questions = qRows.map((r) {
      final m = r.toColumnMap();
      final selected = m['selected_option_index'] as int?;
      final options = m['options'];
      final answered = selected != null;
      return TriviaQuestion(
        id: m['id'] as String,
        sessionId: sessionId,
        questionOrder: m['question_order'] as int,
        questionText: m['question_text'] as String,
        options: (options is String ? jsonDecode(options) : options)
            .cast<String>()
            .toList(),
        // The answer and explanation stay hidden until the reader answers.
        correctOptionIndex: answered ? m['correct_option_index'] as int : null,
        selectedOptionIndex: selected,
        explanation: answered ? m['explanation'] as String? : null,
        chapterLabel: m['chapter_label'] as String?,
      );
    }).toList();
    return _mapSession(rows.first, questions);
  }

  static TriviaSession _mapSession(
    ResultRow row,
    List<TriviaQuestion> questions,
  ) {
    final m = row.toColumnMap();
    return TriviaSession(
      id: m['id'] as String,
      userId: m['user_id'] as String,
      bookId: m['book_id'] as String,
      bookmarkId: m['bookmark_id'] as String?,
      mode: TriviaMode.fromWire(m['mode'] as String?),
      startCharOffset: m['start_char_offset'] as int?,
      endCharOffset: m['end_char_offset'] as int?,
      fromPage: m['from_page'] as int?,
      toPage: m['to_page'] as int?,
      modelId: m['model_id'] as String?,
      totalQuestions: m['total_questions'] as int,
      correctCount: m['correct_count'] as int,
      completedAt: m['completed_at'] as DateTime?,
      createdAt: m['created_at'] as DateTime,
      questions: questions,
    );
  }
}
