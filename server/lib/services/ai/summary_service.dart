import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:postgres/postgres.dart';

import '../../auth/tenant_context.dart';
import '../../db/annotation_repository.dart';
import '../../db/book_repository.dart';
import '../../db/bookmark_repository.dart';
import '../../db/database.dart';
import '../../db/virtual_copy_repository.dart';
import '../alignment/bookmark_position_resolver.dart';
import 'ai_service.dart';
import 'spoiler_safe_context_builder.dart';
import 'summary_prompts.dart';

/// A problem the reader can fix (no virtual copy, no bookmark, …).
class SummaryUnavailableException implements Exception {
  const SummaryUnavailableException(this.code, this.message);

  /// Machine-readable reason for the app: `no_virtual_copy`, `no_bookmark`,
  /// `nothing_read`, `no_previous_session`, `session_too_long`.
  final String code;
  final String message;
}

/// Where the reader is, resolved against the virtual copy.
class _ReadingPosition {
  const _ReadingPosition({
    required this.book,
    required this.chapters,
    required this.current,
    required this.cutoff,
    this.previous,
    this.previousOffset,
  });

  final Book book;
  final List<VirtualChapter> chapters;
  final Bookmark current;
  final int cutoff;
  final Bookmark? previous;
  final int? previousOffset;
}

/// Builds spoiler-safe summaries (current chapter, everything so far, last
/// session), caching whole-chapter summaries on `virtual_chapters` and every
/// result in `summaries`.
class SummaryService {
  SummaryService({
    required AppDatabase database,
    required this.ai,
    required this.books,
    required this.bookmarks,
    required this.virtualCopies,
    required this.annotations,
    this.chapterConcurrency = 4,
    this.maxSinglePassChars = 400000,
  }) : _db = database;

  final AppDatabase _db;
  final AiService ai;
  final BookRepository books;
  final BookmarkRepository bookmarks;
  final VirtualCopyRepository virtualCopies;
  final AnnotationRepository annotations;

  /// Chapter summaries generated in parallel for a "so far" rollup.
  final int chapterConcurrency;

  /// Up to this many characters, "so far" and session recaps send the text in
  /// one request instead of summarizing chapter by chapter.
  final int maxSinglePassChars;

  /// Latest stored summary per scope, flagged stale if the bookmark moved.
  /// Returns null if the book doesn't exist.
  Future<List<Summary>?> latest(TenantContext tenant, String bookId) async {
    final book = await books.getBookById(tenant, bookId);
    if (book == null) return null;
    _ReadingPosition? pos;
    try {
      pos = await _position(tenant, book);
    } on SummaryUnavailableException {
      pos = null;
    }
    final rows = await _db.withTenantTx(tenant, (tx) {
      return tx.execute(
        Sql.named('''
          SELECT DISTINCT ON (scope) $_columns
          FROM summaries
          WHERE user_id = @userId::uuid AND book_id = @bookId::uuid
          ORDER BY scope, created_at DESC
        '''),
        parameters: {'userId': tenant.userId, 'bookId': bookId},
      );
    });
    return [
      for (final r in rows)
        () {
          final s = _mapRow(r);
          // Never show a summary built past the current bookmark (the reader
          // may have moved it back).
          if (pos == null || (s.maxCharOffset ?? 0) > pos.cutoff) return null;
          return s.copyWith(isStale: !_matches(s, pos));
        }(),
    ].whereType<Summary>().toList();
  }

  Future<Summary> generate(
    TenantContext tenant,
    String bookId,
    SummaryScope scope, {
    bool refresh = false,
  }) async {
    final book = await books.getBookById(tenant, bookId);
    if (book == null) {
      throw const SummaryUnavailableException('not_found', 'Book not found');
    }
    final pos = await _position(tenant, book);
    final model = await ai.preferredModel(tenant);

    final window = _windowFor(scope, pos);
    if (!refresh) {
      final cached = await _findStored(tenant, bookId, scope, window, model);
      if (cached != null) return cached.copyWith(fromCache: true);
    }

    final allAnnotations =
        await annotations.listForBook(tenant, bookId) ?? const <Annotation>[];

    final ({String text, int? chapterIndex, String? chapterTitle, int covered})
    result;
    switch (scope) {
      case SummaryScope.currentChapter:
        result = await _currentChapter(tenant, pos, window, model);
      case SummaryScope.upToBookmark:
        result = await _soFar(tenant, pos, allAnnotations, model, refresh);
      case SummaryScope.sessionDelta:
        result = await _session(tenant, pos, window, allAnnotations);
    }

    return _store(
      tenant,
      bookId: bookId,
      bookmarkId: pos.current.id,
      scope: scope,
      window: window,
      chapterIndex: result.chapterIndex,
      chapterTitle: result.chapterTitle,
      covered: result.covered,
      text: result.text,
      model: model,
    );
  }

  // --- scopes ---------------------------------------------------------------

  Future<({String text, int? chapterIndex, String? chapterTitle, int covered})>
  _currentChapter(
    TenantContext tenant,
    _ReadingPosition pos,
    ({int min, int max}) window,
    String model,
  ) async {
    final ctx = SpoilerSafeContextBuilder.build(
      chapters: pos.chapters,
      minCharOffset: window.min,
      maxCharOffset: window.max,
    );
    if (ctx.chapters.isEmpty || ctx.isEmpty) {
      throw const SummaryUnavailableException(
        'nothing_read',
        'There is no text before your bookmark in this chapter yet.',
      );
    }
    final piece = ctx.chapters.last;
    final text = piece.isComplete
        ? await _chapterSummary(tenant, pos, piece, model, refresh: false)
        : (await ai.generate(
            tenant,
            feature: 'summary',
            systemInstruction: SummaryPrompts.system,
            prompt: SummaryPrompts.partialChapter(pos.book, piece),
          )).text;
    return (
      text: text,
      chapterIndex: piece.chapterIndex,
      chapterTitle: piece.title,
      covered: 1,
    );
  }

  Future<({String text, int? chapterIndex, String? chapterTitle, int covered})>
  _soFar(
    TenantContext tenant,
    _ReadingPosition pos,
    List<Annotation> allAnnotations,
    String model,
    bool refresh,
  ) async {
    final ctx = SpoilerSafeContextBuilder.build(
      chapters: pos.chapters,
      maxCharOffset: pos.cutoff,
      annotations: allAnnotations,
      bookmarkPage: pos.current.pageNumber,
    );
    if (ctx.isEmpty) {
      throw const SummaryUnavailableException(
        'nothing_read',
        'Your bookmark is at the very start of the book.',
      );
    }
    final notes = SummaryPrompts.notes(ctx.annotations);
    final last = ctx.chapters.last;
    final totalChars = ctx.chapters.fold<int>(0, (n, c) => n + c.text.length);

    String text;
    if (ctx.chapters.length == 1 || totalChars <= maxSinglePassChars ~/ 8) {
      // Short so far: one request over the text itself.
      text = (await ai.generate(
        tenant,
        feature: 'summary',
        systemInstruction: SummaryPrompts.system,
        prompt: SummaryPrompts.singlePassSoFar(
          pos.book,
          ctx,
          notes: notes,
          bookmarkPage: pos.current.pageNumber,
        ),
      )).text;
    } else {
      // Long: summarize each chapter (cached when whole), then roll up.
      final parts = <({ContextChapter chapter, String summary})>[];
      for (var i = 0; i < ctx.chapters.length; i += chapterConcurrency) {
        final batch = ctx.chapters.skip(i).take(chapterConcurrency);
        parts.addAll(
          await Future.wait(
            batch.map((piece) async {
              final summary = piece.isComplete
                  ? await _chapterSummary(
                      tenant,
                      pos,
                      piece,
                      model,
                      refresh: refresh,
                    )
                  : (await ai.generate(
                      tenant,
                      feature: 'summary',
                      systemInstruction: SummaryPrompts.system,
                      prompt: SummaryPrompts.partialChapter(pos.book, piece),
                    )).text;
              return (chapter: piece, summary: summary);
            }),
          ),
        );
      }
      text = (await ai.generate(
        tenant,
        feature: 'summary',
        systemInstruction: SummaryPrompts.system,
        prompt: SummaryPrompts.rollup(
          pos.book,
          parts: parts,
          notes: notes,
          bookmarkPage: pos.current.pageNumber,
        ),
      )).text;
    }
    return (
      text: text,
      chapterIndex: last.chapterIndex,
      chapterTitle: last.title,
      covered: ctx.chapters.length,
    );
  }

  Future<({String text, int? chapterIndex, String? chapterTitle, int covered})>
  _session(
    TenantContext tenant,
    _ReadingPosition pos,
    ({int min, int max}) window,
    List<Annotation> allAnnotations,
  ) async {
    final previous = pos.previous;
    if (previous == null || window.min >= window.max) {
      throw const SummaryUnavailableException(
        'no_previous_session',
        'Save at least two bookmarks, moving forward, to get a last-session recap.',
      );
    }
    final ctx = SpoilerSafeContextBuilder.build(
      chapters: pos.chapters,
      minCharOffset: window.min,
      maxCharOffset: window.max,
      annotations: allAnnotations,
      bookmarkPage: pos.current.pageNumber,
      sessionStartPage: previous.pageNumber,
    );
    final chars = ctx.chapters.fold<int>(0, (n, c) => n + c.text.length);
    if (chars > maxSinglePassChars) {
      throw const SummaryUnavailableException(
        'session_too_long',
        'That session covers too much of the book for a recap. Try "So far" instead.',
      );
    }
    final completion = await ai.generate(
      tenant,
      feature: 'summary',
      systemInstruction: SummaryPrompts.system,
      prompt: SummaryPrompts.sessionRecap(
        pos.book,
        ctx,
        notes: SummaryPrompts.notes(ctx.annotations),
        fromPage: previous.pageNumber,
        toPage: pos.current.pageNumber,
      ),
    );
    return (
      text: completion.text,
      chapterIndex: ctx.chapters.isEmpty
          ? null
          : ctx.chapters.last.chapterIndex,
      chapterTitle: ctx.chapters.isEmpty ? null : ctx.chapters.last.title,
      covered: ctx.chapters.length,
    );
  }

  /// Summary of one whole (already read) chapter, cached on the chapter row.
  Future<String> _chapterSummary(
    TenantContext tenant,
    _ReadingPosition pos,
    ContextChapter piece,
    String model, {
    required bool refresh,
  }) async {
    assert(piece.isComplete);
    final chapter = pos.chapters.firstWhere(
      (c) => c.chapterIndex == piece.chapterIndex,
    );
    final cached = chapter.cachedFullSummary;
    if (!refresh && cached != null && cached.trim().isNotEmpty) return cached;
    final completion = await ai.generate(
      tenant,
      feature: 'summary',
      systemInstruction: SummaryPrompts.system,
      prompt: SummaryPrompts.completeChapter(pos.book, piece),
    );
    await _db.withTenantTx(tenant, (tx) {
      return tx.execute(
        Sql.named('''
          UPDATE virtual_chapters
          SET cached_full_summary = @summary, cached_summary_model = @model
          WHERE user_id = @userId::uuid AND id = @id::uuid
        '''),
        parameters: {
          'userId': tenant.userId,
          'id': chapter.id,
          'summary': completion.text,
          'model': model,
        },
      );
    });
    return completion.text;
  }

  // --- position & storage ---------------------------------------------------

  Future<_ReadingPosition> _position(TenantContext tenant, Book book) async {
    final allChapters = await virtualCopies.getChaptersWithText(
      tenant,
      book.id,
    );
    if (allChapters.isEmpty) {
      throw const SummaryUnavailableException(
        'no_virtual_copy',
        'Link a virtual copy (ebook) of this book to get summaries.',
      );
    }
    final marks = await bookmarks.listBookmarks(tenant, book.id);
    final current = marks.where((b) => b.isCurrent).firstOrNull;
    if (current == null) {
      throw const SummaryUnavailableException(
        'no_bookmark',
        'Save a bookmark first so summaries know where you are.',
      );
    }
    var cutoff = current.resolvedCharOffset;
    if (cutoff == null) {
      final preview = await virtualCopies.realignCurrentBookmarkIfPresent(
        tenant,
        book.id,
      );
      cutoff = preview?.resolvedCharOffset;
    }
    if (cutoff == null) {
      throw const SummaryUnavailableException(
        'no_bookmark',
        'Your bookmark could not be matched to the virtual copy yet.',
      );
    }

    final previous = marks
        .where((b) => !b.isCurrent && b.createdAt.isBefore(current.createdAt))
        .firstOrNull;
    int? previousOffset = previous?.resolvedCharOffset;
    if (previous != null && previousOffset == null) {
      final overview = await virtualCopies.getOverview(tenant, book.id);
      if (overview != null) {
        previousOffset = BookmarkPositionResolver.resolve(
          format: overview.virtualCopy.format,
          chaptersWithText: allChapters,
          pageNumber: previous.pageNumber,
          totalPages: book.totalPages,
          pdfPageOffset: overview.virtualCopy.pdfPageOffset,
          chapterIndex: previous.chapterIndex,
          anchorSnippet: previous.anchorSnippet,
        ).resolvedCharOffset;
      }
    }

    return _ReadingPosition(
      book: book,
      // A contents page lists every later chapter's title, which can give
      // away the plot, so it never goes into a prompt.
      chapters: allChapters.where((c) => !isContentsPage(c.title)).toList(),
      current: current,
      cutoff: cutoff,
      previous: previous,
      previousOffset: previousOffset,
    );
  }

  static final RegExp _contentsTitle = RegExp(
    r'^\s*(table\s+of\s+)?contents\s*$',
    caseSensitive: false,
  );

  /// True for "Contents" / "Table of Contents" sections.
  static bool isContentsPage(String title) => _contentsTitle.hasMatch(title);

  ({int min, int max}) _windowFor(SummaryScope scope, _ReadingPosition pos) {
    switch (scope) {
      case SummaryScope.currentChapter:
        // The chapter the bookmark is in; a bookmark exactly at a chapter's
        // end counts as finishing that chapter.
        var start = 0;
        for (final c in pos.chapters) {
          if (c.startCharOffset < pos.cutoff) start = c.startCharOffset;
        }
        return (min: start, max: pos.cutoff);
      case SummaryScope.upToBookmark:
        return (min: 0, max: pos.cutoff);
      case SummaryScope.sessionDelta:
        final from = pos.previousOffset ?? pos.cutoff;
        return (min: from < pos.cutoff ? from : pos.cutoff, max: pos.cutoff);
    }
  }

  bool _matches(Summary s, _ReadingPosition pos) {
    final w = _windowFor(s.scope, pos);
    return s.maxCharOffset == w.max && (s.minCharOffset ?? 0) == w.min;
  }

  Future<Summary?> _findStored(
    TenantContext tenant,
    String bookId,
    SummaryScope scope,
    ({int min, int max}) window,
    String model,
  ) async {
    final rows = await _db.withTenantTx(tenant, (tx) {
      return tx.execute(
        Sql.named('''
          SELECT $_columns FROM summaries
          WHERE user_id = @userId::uuid AND book_id = @bookId::uuid
            AND scope = @scope AND max_char_offset = @max
            AND COALESCE(min_char_offset, 0) = @min AND model_id = @model
          ORDER BY created_at DESC LIMIT 1
        '''),
        parameters: {
          'userId': tenant.userId,
          'bookId': bookId,
          'scope': scope.wireValue,
          'max': window.max,
          'min': window.min,
          'model': model,
        },
      );
    });
    return rows.isEmpty ? null : _mapRow(rows.first);
  }

  Future<Summary> _store(
    TenantContext tenant, {
    required String bookId,
    required String bookmarkId,
    required SummaryScope scope,
    required ({int min, int max}) window,
    required int? chapterIndex,
    required String? chapterTitle,
    required int covered,
    required String text,
    required String model,
  }) async {
    final rows = await _db.withTenantTx(tenant, (tx) {
      return tx.execute(
        Sql.named('''
          INSERT INTO summaries (
            user_id, book_id, bookmark_id, scope, min_char_offset,
            max_char_offset, chapter_index, chapter_title,
            covered_chapter_count, content_markdown, model_id
          ) VALUES (
            @userId::uuid, @bookId::uuid, @bookmarkId::uuid, @scope, @min,
            @max, @chapterIndex, @chapterTitle, @covered, @text, @model
          )
          RETURNING $_columns
        '''),
        parameters: {
          'userId': tenant.userId,
          'bookId': bookId,
          'bookmarkId': bookmarkId,
          'scope': scope.wireValue,
          'min': window.min,
          'max': window.max,
          'chapterIndex': chapterIndex,
          'chapterTitle': chapterTitle,
          'covered': covered,
          'text': text,
          'model': model,
        },
      );
    });
    return _mapRow(rows.first);
  }

  static const _columns = '''
    id::text, user_id::text, book_id::text, bookmark_id::text, scope,
    min_char_offset, max_char_offset, chapter_index, chapter_title,
    covered_chapter_count, content_markdown, model_id, created_at
  ''';

  static Summary _mapRow(ResultRow row) {
    final m = row.toColumnMap();
    return Summary(
      id: m['id'] as String,
      userId: m['user_id'] as String,
      bookId: m['book_id'] as String,
      bookmarkId: m['bookmark_id'] as String?,
      scope: SummaryScope.fromWire(m['scope'] as String?),
      minCharOffset: m['min_char_offset'] as int?,
      maxCharOffset: m['max_char_offset'] as int?,
      chapterIndex: m['chapter_index'] as int?,
      chapterTitle: m['chapter_title'] as String?,
      coveredChapterCount: m['covered_chapter_count'] as int?,
      contentMarkdown: m['content_markdown'] as String,
      modelId: m['model_id'] as String?,
      createdAt: m['created_at'] as DateTime,
    );
  }
}
