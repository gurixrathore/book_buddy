import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:postgres/postgres.dart';

import '../../auth/tenant_context.dart';
import '../../db/book_repository.dart';
import '../../db/database.dart';
import '../ai/ai_provider.dart';
import '../ai/ai_service.dart';
import 'idea_index_service.dart';
import 'idea_text.dart';

/// Finds books on a reader's shelf by a described idea (SPEC 7.1).
///
/// Hybrid retrieval: pgvector cosine similarity over embedded synopses,
/// passages and notes, fused with PostgreSQL full-text matches by Reciprocal
/// Rank Fusion, then grouped into books. Without an API key (or while
/// nothing is embedded yet) it falls back to the full-text matches alone.
///
/// Spoiler boundary: unless the reader asks to include unread passages, a
/// passage counts only if it ends at or before the book's current bookmark
/// (finished books count as read). Unread passages never leave the database
/// as text; they are only counted, so the reader can choose to see them.
/// Synopses and the reader's own highlights and notes are always searched.
class IdeaSearchService {
  IdeaSearchService({
    required AppDatabase database,
    required this.ai,
    required this.index,
    required this.books,
  }) : _db = database;

  final AppDatabase _db;
  final AiService ai;
  final IdeaIndexService index;
  final BookRepository books;

  /// Candidates taken from each of the vector and keyword searches.
  static const _candidates = 60;

  /// Reciprocal Rank Fusion constant.
  static const _rrfK = 60;

  /// Meaning-only matches further than this below the best similarity are
  /// dropped, so weakly related books don't fill the results. Embedding
  /// similarities bunch closely (with gemini-embedding-2 a good match may
  /// score 0.61 and noise 0.58), so the window is narrow.
  static const _similarityWindow = 0.035;

  static const _maxBooks = 12;
  static const _matchesPerBook = 3;

  /// The fast model that checks which candidate books really discuss the
  /// idea. Embedding similarities bunch closely, so a query nothing on the
  /// shelf is about still has near neighbours; the check drops those.
  static const relevanceModel = 'gemini-3.5-flash-lite';

  /// Ratings from the relevance check, by prompt, so repeating a search
  /// (or the app searching again when indexing finishes with nothing new)
  /// doesn't ask again.
  final _checkCache = <String, Map<int, int>>{};
  static const _checkCacheSize = 100;

  /// Recent query vectors, so repeating or refining a search (or flipping
  /// "include unread") doesn't call the model again.
  final _queryCache = <String, List<double>>{};
  static const _queryCacheSize = 200;

  /// Searches [tenant]'s shelf for [query]. Never throws for AI problems:
  /// those come back as [IdeaSearchResponse.notice] with keyword results.
  Future<IdeaSearchResponse> search(
    TenantContext tenant,
    String query, {
    bool includeUnread = false,
  }) async {
    final q = query.trim();
    // Searching by idea is what opts the shelf into indexing.
    await index.optIn(tenant);
    await index.refresh(tenant);
    var status = await index.status(tenant);

    String? notice;
    List<double>? queryVector;
    if (!ai.canEmbed) {
      notice =
          'Matching by meaning is not available on this server, so '
          'these results match your words only.';
    } else if (status.embeddedPieces == 0) {
      notice = status.totalPieces == 0
          ? null
          : status.lastError != null
          ? 'Couldn’t read your shelf for ideas: ${status.lastError} '
                'These results match your words only.'
          : 'Your shelf is still being read for ideas, so these results '
                'match your words only for now.';
    } else {
      try {
        queryVector = await _queryVector(tenant, q);
      } on AiProviderException catch (e) {
        notice = '${e.message} These results match your words only.';
      }
    }

    final hits = await _db.withTenantTx(tenant, (tx) async {
      final base = {'userId': tenant.userId, 'limit': _candidates};
      final keyword = await _keywordHits(tx, {
        ...base,
        'q': q,
        'includeUnread': includeUnread,
      });
      if (queryVector == null) {
        return (keyword: keyword, vector: <_Hit>[], hidden: <_Hit>[]);
      }
      final vParams = {
        ...base,
        'model': ai.embeddingModel,
        'vector': IdeaIndexService.vectorLiteral(queryVector),
      };
      // Let the HNSW scan look past rows the WHERE clause drops.
      await tx.execute('SET LOCAL hnsw.ef_search = 200');
      await tx.execute("SET LOCAL hnsw.iterative_scan = 'relaxed_order'");
      final vector = await _vectorHits(tx, {
        ...vParams,
        'includeUnread': includeUnread,
      });
      final hidden = includeUnread
          ? <_Hit>[]
          : await _vectorHits(tx, {
              ...vParams,
              'limit': 20,
              'includeUnread': false,
            }, unreadOnly: true);
      return (keyword: keyword, vector: vector, hidden: hidden);
    });

    // Fuse: each list contributes 1 / (k + rank).
    final fused = <String, _Fused>{};
    final bestSim = hits.vector.isEmpty ? 0.0 : hits.vector.first.similarity!;
    var rank = 0;
    for (final h in hits.vector) {
      rank++;
      if (h.similarity! < bestSim - _similarityWindow) break;
      fused.putIfAbsent(h.id, () => _Fused(h)).add(1 / (_rrfK + rank), true);
    }
    rank = 0;
    for (final h in hits.keyword) {
      rank++;
      fused.putIfAbsent(h.id, () => _Fused(h)).add(1 / (_rrfK + rank), false);
    }

    final byBook = <String, List<_Fused>>{};
    for (final f in fused.values) {
      byBook.putIfAbsent(f.hit.bookId, () => []).add(f);
    }
    final ranked = <_RankedBook>[];
    for (final MapEntry(key: bookId, value: pieces) in byBook.entries) {
      pieces.sort((a, b) => b.score.compareTo(a.score));
      // The best piece counts most; more good pieces lift a book a little.
      var score = 0.0;
      for (var i = 0; i < pieces.length && i < _matchesPerBook; i++) {
        score += pieces[i].score / (1 << (i * 2));
      }
      ranked.add(_RankedBook(bookId, score, pieces));
    }
    ranked.sort((a, b) => b.score.compareTo(a.score));

    final topPiece = fused.values.isEmpty
        ? 1.0
        : fused.values.map((f) => f.score).reduce(math.max);
    final topBook = ranked.isEmpty ? 1.0 : ranked.first.score;
    var candidates = <_Candidate>[];
    for (final r in ranked.take(_maxBooks)) {
      final book = await books.getBookById(tenant, r.bookId);
      if (book == null) continue;
      candidates.add(
        _Candidate(
          ranked: r,
          book: book,
          relevance: r.score / topBook,
          matches: [
            for (final f in r.pieces.take(_matchesPerBook))
              IdeaMatch(
                sourceType: IdeaSourceType.fromWire(f.hit.sourceType),
                snippet: IdeaText.snippet(f.hit.content, q),
                relevance: f.score / topPiece,
                matchedBy: f.byMeaning && f.byWords
                    ? IdeaMatchKind.both
                    : f.byWords
                    ? IdeaMatchKind.words
                    : IdeaMatchKind.meaning,
                chapterIndex: f.hit.chapterIndex,
                chapterTitle: f.hit.chapterTitle,
                pageNumber: f.hit.pageNumber,
                annotationId: f.hit.sourceType == 'annotation'
                    ? f.hit.sourceId
                    : null,
                startCharOffset: f.hit.start,
                endCharOffset: f.hit.end,
              ),
          ],
        ),
      );
    }
    final checked = await _keepRelevant(tenant, q, candidates);
    if (checked != null) candidates = checked;

    // Unread passages that would have made the cut, per book: at least as
    // close as the weakest meaning match still shown. When the check left
    // no meaning matches, only unread passages clearly closer than anything
    // readable count.
    final weakest = candidates
        .expand((c) => c.ranked.pieces)
        .where((f) => f.byMeaning)
        .map((f) => f.hit.similarity!)
        .fold<double?>(null, (m, s) => m == null ? s : math.min(m, s));
    final hiddenFloor =
        weakest ??
        (checked == null
            ? bestSim - _similarityWindow
            : bestSim + _similarityWindow);
    final hiddenPerBook = <String, int>{};
    for (final h in hits.hidden) {
      if (h.similarity! >= hiddenFloor) {
        hiddenPerBook.update(h.bookId, (n) => n + 1, ifAbsent: () => 1);
      }
    }

    final results = [
      for (final c in candidates)
        IdeaBookResult(
          book: c.book,
          relevance: c.relevance,
          hiddenUnreadCount: hiddenPerBook[c.book.id] ?? 0,
          matches: c.matches,
        ),
    ];

    // Embed whatever is new in the background for next time.
    if (ai.canEmbed && !status.complete) {
      index.schedule(tenant);
      status = await index.status(tenant);
    }

    return IdeaSearchResponse(
      query: q,
      results: results,
      semantic: queryVector != null,
      includeUnread: includeUnread,
      hiddenUnreadCount: hiddenPerBook.values.fold(0, (a, b) => a + b),
      indexStatus: status,
      notice: notice,
    );
  }

  /// Asks the reader's model which of [candidates] actually discuss [q],
  /// judging only what the reader would see (titles, authors and the shown
  /// snippets, so nothing past a bookmark unless they asked for it).
  /// Returns the books rated related, best first, or null when the check
  /// couldn't run (no key, rate limit, bad answer): then the results stand
  /// as retrieved.
  Future<List<_Candidate>?> _keepRelevant(
    TenantContext tenant,
    String q,
    List<_Candidate> candidates,
  ) async {
    if (q.isEmpty || candidates.isEmpty) return null;
    final prompt = relevancePrompt(q, [
      for (final c in candidates)
        (
          title: c.book.title,
          authors: c.book.authors,
          snippets: [for (final m in c.matches) m.snippet],
        ),
    ]);
    Map<int, int>? ratings = _checkCache.remove(prompt);
    if (ratings == null) {
      try {
        final completion = await ai.generate(
          tenant,
          feature: 'idea_search',
          systemInstruction: _relevanceInstruction,
          prompt: prompt,
          modelOverride: relevanceModel,
          temperature: 0,
          maxOutputTokens: 1024,
          jsonSchema: _relevanceSchema,
        );
        ratings = parseRatings(completion.text, candidates.length);
      } on AiProviderException catch (e) {
        stderr.writeln('Idea search relevance check skipped: ${e.message}');
        return null;
      } on FormatException catch (e) {
        stderr.writeln('Idea search relevance check unreadable: $e');
        return null;
      }
    }
    _checkCache[prompt] = ratings;
    if (_checkCache.length > _checkCacheSize) {
      _checkCache.remove(_checkCache.keys.first);
    }
    final kept = [
      for (var i = 0; i < candidates.length; i++)
        // A book the model skipped is kept as loosely related.
        if ((ratings[i] ?? 1) > 0) (i: i, rating: ratings[i] ?? 1),
    ]..sort((a, b) => b.rating != a.rating ? b.rating - a.rating : a.i - b.i);
    return [
      for (final k in kept)
        candidates[k.i].withRelevance(
          (k.rating + candidates[k.i].relevance) / 4,
        ),
    ];
  }

  static const _relevanceInstruction =
      'You check search results for a reader looking for an idea on their '
      'own bookshelf. For each numbered book, judge from its title, authors '
      'and excerpts whether it discusses the idea the reader describes. '
      'Rate 3 when an excerpt discusses the idea directly; 2 when the book '
      'is clearly about the idea or a close part of it; 1 when it is on a '
      'related topic but not the idea itself; 0 when it is unrelated. '
      'Sharing a few words or a broad field (such as computing) is not '
      'enough for more than 0. Rate every book.';

  static const _relevanceSchema = {
    'type': 'object',
    'properties': {
      'ratings': {
        'type': 'array',
        'items': {
          'type': 'object',
          'properties': {
            'book': {'type': 'integer'},
            'rating': {'type': 'integer', 'minimum': 0, 'maximum': 3},
          },
          'required': ['book', 'rating'],
        },
      },
    },
    'required': ['ratings'],
  };

  /// The relevance-check prompt: the idea, then numbered books with what
  /// the reader would see of each.
  static String relevancePrompt(
    String q,
    List<({String title, List<String> authors, List<String> snippets})> books,
  ) {
    final buf = StringBuffer('Idea: $q\n\nBooks:\n');
    for (var i = 0; i < books.length; i++) {
      final b = books[i];
      buf.write('[$i] "${b.title}"');
      if (b.authors.isNotEmpty) buf.write(' by ${b.authors.join(', ')}');
      buf.writeln();
      for (final s in b.snippets) {
        final text = s.replaceAll(RegExp(r'\s+'), ' ').trim();
        if (text.isNotEmpty) buf.writeln('  - $text');
      }
    }
    return buf.toString();
  }

  /// Ratings by book number from the model's JSON answer; ratings for
  /// unknown books or out of range are ignored. Throws [FormatException]
  /// for an answer that isn't the expected JSON.
  static Map<int, int> parseRatings(String text, int books) {
    final json = jsonDecode(text);
    final list = json is Map<String, dynamic> ? json['ratings'] : null;
    if (list is! List) throw FormatException('No ratings in: $text');
    final ratings = <int, int>{};
    for (final item in list) {
      if (item is! Map) continue;
      final book = item['book'];
      final rating = item['rating'];
      if (book is int && rating is int && book >= 0 && book < books) {
        ratings[book] = rating.clamp(0, 3);
      }
    }
    return ratings;
  }

  Future<List<double>> _queryVector(TenantContext tenant, String q) async {
    final key =
        '${tenant.userId}\u0000${ai.embeddingModel}\u0000'
        '${q.toLowerCase()}';
    final cached = _queryCache.remove(key);
    if (cached != null) return _queryCache[key] = cached;
    final result = await ai.embed(tenant, [
      EmbeddingInput(q),
    ], EmbeddingTask.query);
    _queryCache[key] = result.vectors.single;
    if (_queryCache.length > _queryCacheSize) {
      _queryCache.remove(_queryCache.keys.first);
    }
    return result.vectors.single;
  }

  /// Rows of the reader's shelf, each flagged `unread` when it is a passage
  /// past the book's current bookmark (and the book isn't finished).
  static const _rowsSql = '''
    SELECT ke.*,
           (ke.source_type = 'virtual_chunk'
              AND b.status <> 'finished'
              AND ke.end_char_offset > COALESCE(bm.resolved_char_offset, 0))
             AS unread
    FROM knowledge_embeddings ke
    JOIN books b ON b.id = ke.book_id AND b.user_id = ke.user_id
    LEFT JOIN bookmarks bm
      ON bm.book_id = b.id AND bm.user_id = b.user_id
     AND bm.is_current = TRUE AND bm.deleted_at IS NULL
    WHERE ke.user_id = @userId::uuid AND b.deleted_at IS NULL
  ''';

  /// Columns of a hit. The text of unread rows is only selected when the
  /// reader asked to include them.
  static const _hitColumns = '''
    id::text, book_id::text, source_type, source_id::text, chapter_index,
    chapter_title, page_number, start_char_offset, end_char_offset,
    CASE WHEN unread AND NOT @includeUnread THEN '' ELSE content END
      AS content
  ''';

  Future<List<_Hit>> _keywordHits(
    TxSession tx,
    Map<String, Object?> params,
  ) async {
    final rows = await tx.execute(
      Sql.named('''
        WITH r AS ($_rowsSql), q AS (
          SELECT websearch_to_tsquery('english', @q) AS tsq
        )
        SELECT $_hitColumns, NULL::float8
        FROM r, q
        WHERE r.search_tsv @@ q.tsq AND (@includeUnread OR NOT r.unread)
        ORDER BY ts_rank_cd(r.search_tsv, q.tsq, 32) DESC
        LIMIT @limit
      '''),
      parameters: params,
    );
    return rows.map(_Hit.fromRow).toList();
  }

  /// Nearest rows to the query vector: readable ones, or with [unreadOnly]
  /// only the unread passages (whose text stays empty).
  Future<List<_Hit>> _vectorHits(
    TxSession tx,
    Map<String, Object?> params, {
    bool unreadOnly = false,
  }) async {
    final filter = unreadOnly ? 'r.unread' : '(@includeUnread OR NOT r.unread)';
    final rows = await tx.execute(
      Sql.named('''
        WITH r AS ($_rowsSql
          AND ke.embedding IS NOT NULL AND ke.embedding_model = @model)
        SELECT $_hitColumns,
               1 - (r.embedding <=> @vector::text::vector) AS similarity
        FROM r
        WHERE $filter
        ORDER BY r.embedding <=> @vector::text::vector
        LIMIT @limit
      '''),
      parameters: params,
    );
    return rows.map(_Hit.fromRow).toList();
  }
}

class _Hit {
  const _Hit({
    required this.id,
    required this.bookId,
    required this.sourceType,
    required this.sourceId,
    required this.chapterIndex,
    required this.chapterTitle,
    required this.pageNumber,
    required this.start,
    required this.end,
    required this.content,
    required this.similarity,
  });

  factory _Hit.fromRow(ResultRow r) => _Hit(
    id: r[0] as String,
    bookId: r[1] as String,
    sourceType: r[2] as String,
    sourceId: r[3] as String?,
    chapterIndex: r[4] as int?,
    chapterTitle: r[5] as String?,
    pageNumber: r[6] as int?,
    start: r[7] as int?,
    end: r[8] as int?,
    content: r[9] as String,
    similarity: (r[10] as num?)?.toDouble(),
  );

  final String id;
  final String bookId;
  final String sourceType;
  final String? sourceId;
  final int? chapterIndex;
  final String? chapterTitle;
  final int? pageNumber;
  final int? start;
  final int? end;
  final String content;
  final double? similarity;
}

class _RankedBook {
  _RankedBook(this.bookId, this.score, this.pieces);

  final String bookId;
  final double score;
  final List<_Fused> pieces;
}

class _Candidate {
  const _Candidate({
    required this.ranked,
    required this.book,
    required this.relevance,
    required this.matches,
  });

  final _RankedBook ranked;
  final Book book;
  final double relevance;
  final List<IdeaMatch> matches;

  _Candidate withRelevance(double value) => _Candidate(
    ranked: ranked,
    book: book,
    relevance: value,
    matches: matches,
  );
}

class _Fused {
  _Fused(this.hit);

  _Hit hit;
  double score = 0;
  bool byMeaning = false;
  bool byWords = false;

  void add(double s, bool meaning) {
    score += s;
    if (meaning) {
      byMeaning = true;
    } else {
      byWords = true;
    }
  }
}
