import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:postgres/postgres.dart';

import '../../auth/tenant_context.dart';
import '../../db/annotation_repository.dart';
import '../../db/book_repository.dart';
import '../../db/database.dart';
import 'ai_service.dart';
import 'glossary_excerpts.dart';
import 'glossary_prompts.dart';
import 'spoiler_safe_context_builder.dart';
import 'summary_service.dart';

/// Spoiler-free "Who is this again?" answers: built only from passages
/// before the reader's bookmark that mention the term, and kept per term
/// and bookmark position in `glossary_entries`.
///
/// Problems the reader can fix are thrown as [SummaryUnavailableException]
/// (`no_virtual_copy`, `no_bookmark`, plus `bad_term` and `not_mentioned`).
class GlossaryService {
  GlossaryService({
    required AppDatabase database,
    required this.ai,
    required this.books,
    required this.annotations,
    required this.summaries,
  }) : _db = database;

  final AppDatabase _db;
  final AiService ai;
  final BookRepository books;
  final AnnotationRepository annotations;

  /// Supplies the reader's position (the same bookmark cut-off summaries
  /// use).
  final SummaryService summaries;

  /// The terms looked up in this book, newest first: the latest answer per
  /// term that isn't past the bookmark, flagged stale once the bookmark has
  /// moved on. Null if the book doesn't exist.
  Future<List<GlossaryEntry>?> list(TenantContext tenant, String bookId) async {
    final book = await books.getBookById(tenant, bookId);
    if (book == null) return null;
    int cutoff;
    try {
      cutoff = (await summaries.loadPosition(tenant, book)).cutoff;
    } on SummaryUnavailableException {
      return const [];
    }
    final rows = await _db.withTenantTx(tenant, (tx) {
      return tx.execute(
        Sql.named('''
          SELECT * FROM (
            SELECT DISTINCT ON (term_key) $_columns
            FROM glossary_entries
            WHERE user_id = @userId::uuid AND book_id = @bookId::uuid
              AND max_char_offset <= @cutoff
            ORDER BY term_key, max_char_offset DESC, created_at DESC
          ) latest
          ORDER BY created_at DESC
        '''),
        parameters: {
          'userId': tenant.userId,
          'bookId': bookId,
          'cutoff': cutoff,
        },
      );
    });
    return [
      for (final r in rows)
        () {
          final e = _mapRow(r);
          return e.copyWith(isStale: e.maxCharOffset != cutoff);
        }(),
    ];
  }

  Future<GlossaryEntry> lookup(
    TenantContext tenant,
    String bookId,
    String term, {
    bool refresh = false,
  }) async {
    final cleanTerm = term.trim().replaceAll(RegExp(r'\s+'), ' ');
    final key = GlossaryExcerpts.keyOf(cleanTerm);
    if (key.isEmpty || key.length > 80) {
      throw const SummaryUnavailableException(
        'bad_term',
        'Ask about a name or idea of up to 80 characters.',
      );
    }
    final book = await books.getBookById(tenant, bookId);
    if (book == null) {
      throw const SummaryUnavailableException('not_found', 'Book not found');
    }
    final pos = await summaries.loadPosition(tenant, book);
    final model = await ai.preferredModel(tenant);

    if (!refresh) {
      final cached = await _findStored(tenant, bookId, key, pos.cutoff, model);
      if (cached != null) return cached.copyWith(fromCache: true);
    }

    final allAnnotations =
        await annotations.listForBook(tenant, bookId) ?? const <Annotation>[];
    final context = SpoilerSafeContextBuilder.build(
      chapters: pos.chapters,
      maxCharOffset: pos.cutoff,
      annotations: allAnnotations,
      bookmarkPage: pos.current.pageNumber,
    );
    final mentions = GlossaryExcerpts.find(context, cleanTerm);
    if (mentions.isEmpty) {
      throw SummaryUnavailableException(
        'not_mentioned',
        '“$cleanTerm” doesn’t come up before your bookmark.',
      );
    }

    final words = RegExp(
      '(?<![\\p{L}\\p{N}])${key.split(' ').map(RegExp.escape).join(r'\s+')}'
      '(?![\\p{L}\\p{N}])',
      caseSensitive: false,
      unicode: true,
    );
    final notes = [
      for (final a in context.annotations)
        if (words.hasMatch(a.highlightedText ?? '') ||
            words.hasMatch(a.noteText ?? ''))
          a,
    ].take(12).toList();

    final completion = await ai.generate(
      tenant,
      feature: 'glossary',
      systemInstruction: GlossaryPrompts.system,
      prompt: GlossaryPrompts.lookup(
        book,
        term: cleanTerm,
        mentionCount: mentions.length,
        excerpts: GlossaryExcerpts.pick(mentions),
        notes: notes,
      ),
    );

    final firstMention = mentions.first;
    final rows = await _db.withTenantTx(tenant, (tx) {
      return tx.execute(
        Sql.named('''
          INSERT INTO glossary_entries (
            user_id, book_id, term, term_key, max_char_offset, mention_count,
            first_char_offset, first_chapter_index, first_chapter_title,
            content_markdown, model_id
          ) VALUES (
            @userId::uuid, @bookId::uuid, @term, @key, @max, @count,
            @firstOffset, @firstChapter, @firstTitle, @text, @model
          )
          RETURNING $_columns
        '''),
        parameters: {
          'userId': tenant.userId,
          'bookId': bookId,
          'term': cleanTerm,
          'key': key,
          'max': pos.cutoff,
          'count': mentions.length,
          'firstOffset': firstMention.charOffset,
          'firstChapter': firstMention.chapter.chapterIndex,
          'firstTitle': firstMention.chapter.title,
          'text': completion.text,
          'model': model,
        },
      );
    });
    return _mapRow(rows.first);
  }

  Future<GlossaryEntry?> _findStored(
    TenantContext tenant,
    String bookId,
    String key,
    int cutoff,
    String model,
  ) async {
    final rows = await _db.withTenantTx(tenant, (tx) {
      return tx.execute(
        Sql.named('''
          SELECT $_columns FROM glossary_entries
          WHERE user_id = @userId::uuid AND book_id = @bookId::uuid
            AND term_key = @key AND max_char_offset = @cutoff
            AND model_id = @model
          ORDER BY created_at DESC LIMIT 1
        '''),
        parameters: {
          'userId': tenant.userId,
          'bookId': bookId,
          'key': key,
          'cutoff': cutoff,
          'model': model,
        },
      );
    });
    return rows.isEmpty ? null : _mapRow(rows.first);
  }

  static const _columns = '''
    id::text, book_id::text, term, term_key, max_char_offset, mention_count,
    first_char_offset, first_chapter_index, first_chapter_title,
    content_markdown, model_id, created_at
  ''';

  static GlossaryEntry _mapRow(ResultRow row) {
    final m = row.toColumnMap();
    return GlossaryEntry(
      id: m['id'] as String,
      bookId: m['book_id'] as String,
      term: m['term'] as String,
      contentMarkdown: m['content_markdown'] as String,
      maxCharOffset: m['max_char_offset'] as int,
      mentionCount: m['mention_count'] as int,
      firstCharOffset: m['first_char_offset'] as int?,
      firstChapterIndex: m['first_chapter_index'] as int?,
      firstChapterTitle: m['first_chapter_title'] as String?,
      modelId: m['model_id'] as String?,
      createdAt: m['created_at'] as DateTime,
    );
  }
}
