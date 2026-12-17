import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:postgres/postgres.dart';

import '../../auth/tenant_context.dart';
import '../../db/database.dart';
import '../ai/ai_provider.dart';
import '../ai/ai_service.dart';
import '../ai/summary_service.dart';
import 'idea_text.dart';

/// Keeps `knowledge_embeddings` in step with each reader's shelf: one row
/// per book synopsis, ~400-word passage of a virtual copy, and highlight or
/// note, each embedded by the AI provider for searching by idea.
///
/// Rows are rebuilt only for books whose details, text or notes changed
/// (tracked in `knowledge_index_state`), and a row keeps its embedding while
/// its text is unchanged. Rows are written first and embedded afterwards in
/// the background, so keyword search works before embedding finishes (or
/// without an API key at all).
class IdeaIndexService {
  IdeaIndexService({
    required AppDatabase database,
    required this.ai,
    this.embedBatchSize = 20,
    this.rateLimitWait = const Duration(seconds: 65),
    this.maxRateLimitWaits = 20,
    this.paceAfterRateLimit = const Duration(seconds: 30),
    this.retryAfterFailure = const Duration(minutes: 10),
    this.retryAfterDailyQuota = const Duration(hours: 1),
    void Function(String message)? log,
  }) : _db = database,
       _log = log ?? stderr.writeln;

  final AppDatabase _db;
  final AiService ai;

  /// Pieces per embedding call. Twenty ~400-word passages are roughly 12,000
  /// tokens, well inside the 30,000 a minute of Gemini's free tier; fifty
  /// could use all of it at once.
  final int embedBatchSize;

  /// How long the background job waits when the provider says it is over
  /// its rate limit without saying for how long. It waits at most
  /// [maxRateLimitWaits] times in a row before giving up until the next round.
  final Duration rateLimitWait;
  final int maxRateLimitWaits;

  /// Once rate-limited, the pause between batches, which leaves the
  /// per-minute quota room for the reader's own searches.
  final Duration paceAfterRateLimit;

  /// How long after the background job gave up it starts again by itself:
  /// after an error that may pass (rate limits, network, database), and
  /// after running out of the provider's quota for the day.
  final Duration retryAfterFailure;
  final Duration retryAfterDailyQuota;
  final void Function(String message) _log;

  /// Per user: the refresh in progress, so refreshes run one at a time.
  /// Embedding is not behind it, so a search never waits for the model.
  final _locks = <String, Future<void>>{};

  /// Per user: the background job, and whether to run it again when done.
  final _jobs = <String, Future<void>>{};
  final _rerun = <String>{};

  /// Per user: when a job that gave up starts again.
  final _retries = <String, Timer>{};

  /// Per user: why embedding last stopped, cleared when it next succeeds.
  final _lastError = <String, String>{};

  static const _synopsis = 'book_synopsis';
  static const _passage = 'virtual_chunk';

  /// Bumped when the way passages are cut or chosen changes, so every book
  /// is rebuilt once (unchanged passages keep their embeddings).
  static const _passageVersion = 'p2';

  /// Front and back matter that says nothing about a book's ideas but
  /// matches almost any query: copyright and dedication pages, thanks,
  /// author bios, reference lists and indexes.
  static final _boilerplateTitle = RegExp(
    r'^\s*(copyright|dedication|acknowledge?ments?|about the authors?|'
    r'about the cover( illustration)?|references|bibliography|(the )?index|'
    r'(end)?notes|the end)\s*\.?\s*$',
    caseSensitive: false,
  );

  /// Chapters shorter than this many words before the first full-length
  /// one are title pages, and skipped.
  static const _minChapterWords = 60;

  /// Whether a chapter with [title] and [text] is left out of idea search.
  /// [afterBody]: a full-length chapter came earlier, so a short one is a
  /// real (if brief) chapter rather than a title page.
  static bool isBoilerplateChapter(
    String title,
    String text, {
    required bool afterBody,
  }) {
    if (SummaryService.isContentsPage(title)) return true;
    if (_boilerplateTitle.hasMatch(title)) return true;
    return !afterBody && _wordCount(text) < _minChapterWords;
  }

  static int _wordCount(String text) => RegExp(r'\S+').allMatches(text).length;

  static const _annotation = 'annotation';

  /// Whether a background job is embedding [tenant]'s shelf.
  bool isIndexing(TenantContext tenant) => _jobs.containsKey(tenant.userId);

  String? lastError(TenantContext tenant) => _lastError[tenant.userId];

  /// Completes when no background job is running for [tenant] (for tests).
  Future<void> whenIdle(TenantContext tenant) async {
    while (true) {
      final job = _jobs[tenant.userId];
      if (job == null) return;
      await job;
    }
  }

  /// Records that [tenant] searched by idea, which opts their shelf into
  /// background indexing from then on (see [scheduleIfOptedIn]).
  Future<void> optIn(TenantContext tenant) {
    return _db.withTenantTx(tenant, (tx) async {
      await tx.execute(
        Sql.named('''
          INSERT INTO user_settings (user_id, idea_search_started_at)
          VALUES (@userId::uuid, NOW())
          ON CONFLICT (user_id) DO UPDATE SET idea_search_started_at =
            COALESCE(user_settings.idea_search_started_at, NOW())
        '''),
        parameters: {'userId': tenant.userId},
      );
    });
  }

  /// Whether [tenant] has ever searched by idea. Until they have, nothing
  /// of theirs is sent to the embedding model.
  Future<bool> isOptedIn(TenantContext tenant) {
    return _db.withTenantTx(tenant, (tx) async {
      final rows = await tx.execute(
        Sql.named('''
          SELECT 1 FROM user_settings
          WHERE user_id = @userId::uuid
            AND idea_search_started_at IS NOT NULL
        '''),
        parameters: {'userId': tenant.userId},
      );
      return rows.isNotEmpty;
    });
  }

  /// [schedule], but only for a reader who has searched by idea: changes to
  /// a shelf never start indexing (and so never send its text to the
  /// embedding model) before the reader asks for idea search.
  Future<void> scheduleIfOptedIn(TenantContext tenant) async {
    if (!ai.canEmbed) return;
    if (await isOptedIn(tenant)) schedule(tenant);
  }

  /// Starts (or queues another round of) refreshing and embedding
  /// [tenant]'s shelf in the background. Does nothing when this server has
  /// no embedding provider. Callers make sure the reader opted in.
  void schedule(TenantContext tenant) {
    if (!ai.canEmbed) return;
    final userId = tenant.userId;
    _retries.remove(userId)?.cancel();
    if (_jobs.containsKey(userId)) {
      _rerun.add(userId);
      return;
    }
    Duration? retryIn;
    Future<void> run() async {
      do {
        _rerun.remove(userId);
        retryIn = null;
        try {
          await refresh(tenant);
          final stoppedBy = await embedPending(tenant);
          if (stoppedBy != null) retryIn = _retryDelay(stoppedBy);
        } on ServerException catch (e) {
          // A book deleted for good while its rows were being written;
          // the next round won't see it.
          if (e.code != '23503') _log('Idea index for $userId failed: $e');
          retryIn = retryAfterFailure;
        } catch (e, st) {
          retryIn = retryAfterFailure;
          _log('Idea index for $userId failed: $e\n$st');
        }
      } while (_rerun.contains(userId));
    }

    // A block body: returning the removed future would make the job wait
    // for itself.
    _jobs[userId] = run().whenComplete(() {
      _jobs.remove(userId);
      final delay = retryIn;
      if (delay == null) return;
      _log(
        'Idea index for $userId is unfinished; trying again in '
        '${delay.inMinutes} min.',
      );
      _retries[userId] = Timer(delay, () => schedule(tenant));
    });
  }

  /// How long to wait before starting again after [error], or null when
  /// trying again won't help until the reader changes something.
  Duration? _retryDelay(AiProviderException error) => switch (error.kind) {
    AiErrorKind.rateLimited =>
      error.dailyQuota ? retryAfterDailyQuota : retryAfterFailure,
    AiErrorKind.unavailable => retryAfterFailure,
    AiErrorKind.invalidKey ||
    AiErrorKind.unknownModel ||
    AiErrorKind.blocked => null,
  };

  /// Carries on with the shelf of every reader who has searched by idea:
  /// jobs and retries don't outlive the server. Called when it starts.
  Future<void> resumeAll() async {
    if (!ai.canEmbed) return;
    (await optedInReaders()).forEach(schedule);
  }

  /// Every reader who has searched by idea (see [isOptedIn]).
  Future<List<TenantContext>> optedInReaders() async {
    final rows = await _db.pool.execute(
      'SELECT user_id::text FROM user_settings '
      'WHERE idea_search_started_at IS NOT NULL',
    );
    return [for (final r in rows) TenantContext(userId: r[0] as String)];
  }

  Future<T> _serialized<T>(String userId, Future<T> Function() action) {
    final previous = _locks[userId] ?? Future<void>.value();
    final result = previous.then((_) => action());
    final done = result.then<void>((_) {}, onError: (_) {});
    _locks[userId] = done;
    done.whenComplete(() {
      if (identical(_locks[userId], done)) _locks.remove(userId);
    });
    return result;
  }

  /// Brings the rows of every book whose details, text or notes changed
  /// since it was last indexed up to date, and drops rows of deleted books.
  /// Embeds nothing. Cheap when nothing changed (one query).
  Future<void> refresh(TenantContext tenant) =>
      _serialized(tenant.userId, () => _refresh(tenant));

  Future<void> _refresh(TenantContext tenant) async {
    final userId = tenant.userId;
    final (books, stored) = await _db.withTenantTx(tenant, (tx) async {
      // Books removed from the shelf keep their rows until purged.
      await tx.execute(
        Sql.named('''
          DELETE FROM knowledge_embeddings ke
          USING books b
          WHERE ke.book_id = b.id AND ke.user_id = @userId::uuid
            AND b.deleted_at IS NOT NULL
        '''),
        parameters: {'userId': userId},
      );
      await tx.execute(
        Sql.named('''
          DELETE FROM knowledge_index_state s
          USING books b
          WHERE s.book_id = b.id AND s.user_id = @userId::uuid
            AND b.deleted_at IS NOT NULL
        '''),
        parameters: {'userId': userId},
      );
      final rows = await tx.execute(
        Sql.named('''
          SELECT
            b.id::text,
            md5(concat_ws('|', b.title, b.subtitle, b.authors::text,
                          b.description)) AS synopsis_sig,
            COALESCE((
              SELECT md5(concat_ws('|', vc.id, vc.updated_at,
                                   vc.total_char_length))
              FROM virtual_copies vc
              WHERE vc.book_id = b.id AND vc.user_id = b.user_id
                AND vc.parse_status = 'ready'
            ), '') AS text_sig,
            (
              SELECT md5(concat_ws('|', COUNT(*),
                                   MAX(GREATEST(a.updated_at, a.deleted_at))))
              FROM annotations a
              WHERE a.book_id = b.id AND a.user_id = b.user_id
            ) AS notes_sig
          FROM books b
          WHERE b.user_id = @userId::uuid AND b.deleted_at IS NULL
        '''),
        parameters: {'userId': userId},
      );
      final state = await tx.execute(
        Sql.named('''
          SELECT book_id::text, source_type, signature
          FROM knowledge_index_state WHERE user_id = @userId::uuid
        '''),
        parameters: {'userId': userId},
      );
      return (
        [
          for (final r in rows)
            (
              id: r[0] as String,
              sigs: {
                _synopsis: r[1] as String,
                _passage: '$_passageVersion:${r[2] as String}',
                _annotation: r[3] as String,
              },
            ),
        ],
        {for (final r in state) '${r[0]}/${r[1]}': r[2] as String},
      );
    });

    for (final book in books) {
      for (final MapEntry(key: type, value: sig) in book.sigs.entries) {
        if (stored['${book.id}/$type'] == sig) continue;
        await _rebuild(tenant, book.id, type, sig);
      }
    }
  }

  /// Rewrites the rows of one book and source type.
  Future<void> _rebuild(
    TenantContext tenant,
    String bookId,
    String type,
    String signature,
  ) async {
    await _db.withTenantTx(tenant, (tx) async {
      final params = {'userId': tenant.userId, 'bookId': bookId};
      final pieces = switch (type) {
        _synopsis => await _synopsisPieces(tx, params),
        _passage => await _passagePieces(tx, params),
        _ => await _annotationPieces(tx, params),
      };

      final existing = await tx.execute(
        Sql.named('''
          SELECT source_key, content_hash FROM knowledge_embeddings
          WHERE user_id = @userId::uuid AND book_id = @bookId::uuid
            AND source_type = @type
        '''),
        parameters: {...params, 'type': type},
      );
      final stored = {for (final r in existing) r[0] as String: r[1] as String};
      final keep = {for (final p in pieces) p.key};
      final gone = stored.keys.where((k) => !keep.contains(k)).toList();
      if (gone.isNotEmpty) {
        await tx.execute(
          Sql.named('''
            DELETE FROM knowledge_embeddings
            WHERE user_id = @userId::uuid AND book_id = @bookId::uuid
              AND source_type = @type AND source_key = ANY(@keys)
          '''),
          parameters: {
            ...params,
            'type': type,
            'keys': TypedValue(Type.textArray, gone),
          },
        );
      }
      for (final p in pieces) {
        if (stored[p.key] == p.hash) continue;
        await tx.execute(
          Sql.named('''
            INSERT INTO knowledge_embeddings (
              user_id, book_id, source_type, source_key, source_id,
              chapter_index, chapter_title, page_number,
              start_char_offset, end_char_offset, content, content_hash
            ) VALUES (
              @userId::uuid, @bookId::uuid, @type, @key, @sourceId::uuid,
              @chapterIndex, @chapterTitle, @page,
              @start, @end, @content, @hash
            )
            ON CONFLICT (user_id, book_id, source_type, source_key)
            DO UPDATE SET
              source_id = EXCLUDED.source_id,
              chapter_index = EXCLUDED.chapter_index,
              chapter_title = EXCLUDED.chapter_title,
              page_number = EXCLUDED.page_number,
              start_char_offset = EXCLUDED.start_char_offset,
              end_char_offset = EXCLUDED.end_char_offset,
              content = EXCLUDED.content,
              content_hash = EXCLUDED.content_hash,
              embedding = NULL,
              embedding_model = NULL,
              updated_at = NOW()
          '''),
          parameters: {
            ...params,
            'type': type,
            'key': p.key,
            'sourceId': p.sourceId,
            'chapterIndex': p.chapterIndex,
            'chapterTitle': p.chapterTitle,
            'page': p.pageNumber,
            'start': p.start,
            'end': p.end,
            'content': p.content,
            'hash': p.hash,
          },
        );
      }
      await tx.execute(
        Sql.named('''
          INSERT INTO knowledge_index_state (user_id, book_id, source_type,
                                             signature)
          VALUES (@userId::uuid, @bookId::uuid, @type, @sig)
          ON CONFLICT (user_id, book_id, source_type)
          DO UPDATE SET signature = EXCLUDED.signature, indexed_at = NOW()
        '''),
        parameters: {...params, 'type': type, 'sig': signature},
      );
    });
  }

  Future<List<_Piece>> _synopsisPieces(
    TxSession tx,
    Map<String, Object?> params,
  ) async {
    final rows = await tx.execute(
      Sql.named('''
        SELECT title, subtitle, authors, description FROM books
        WHERE user_id = @userId::uuid AND id = @bookId::uuid
      '''),
      parameters: params,
    );
    if (rows.isEmpty) return const [];
    final m = rows.first.toColumnMap();
    final authors = _authors(m['authors']);
    final subtitle = (m['subtitle'] as String?)?.trim();
    final description = (m['description'] as String?)?.trim();
    final content = [
      [
        m['title'] as String,
        if (subtitle != null && subtitle.isNotEmpty) subtitle,
      ].join(': '),
      if (authors.isNotEmpty) 'by ${authors.join(', ')}',
      if (description != null && description.isNotEmpty) '\n$description',
    ].join('\n');
    return [_Piece(key: '', content: content)];
  }

  Future<List<_Piece>> _passagePieces(
    TxSession tx,
    Map<String, Object?> params,
  ) async {
    final rows = await tx.execute(
      Sql.named('''
        SELECT ch.chapter_index, ch.title, ch.start_char_offset,
               ch.extracted_text
        FROM virtual_chapters ch
        JOIN virtual_copies vc ON vc.id = ch.virtual_copy_id
        WHERE vc.user_id = @userId::uuid AND vc.book_id = @bookId::uuid
          AND vc.parse_status = 'ready'
        ORDER BY ch.chapter_index
      '''),
      parameters: params,
    );
    final pieces = <_Piece>[];
    var afterBody = false;
    for (final r in rows) {
      final index = r[0] as int;
      final title = r[1] as String;
      final text = r[3] as String;
      // Contents pages list later chapters' titles, and front and back
      // matter match any query: neither is searchable.
      final skip = isBoilerplateChapter(title, text, afterBody: afterBody);
      if (!skip && _wordCount(text) >= _minChapterWords) afterBody = true;
      if (skip) continue;
      for (final c in IdeaText.chunk(text, chapterStart: r[2] as int)) {
        pieces.add(
          _Piece(
            key: '$index:${c.startCharOffset}',
            content: c.text,
            chapterIndex: index,
            chapterTitle: title,
            start: c.startCharOffset,
            end: c.endCharOffset,
          ),
        );
      }
    }
    return pieces;
  }

  Future<List<_Piece>> _annotationPieces(
    TxSession tx,
    Map<String, Object?> params,
  ) async {
    final rows = await tx.execute(
      Sql.named('''
        SELECT id::text, highlighted_text, note_text, chapter_index,
               chapter_label, page_number, start_char_offset, end_char_offset
        FROM annotations
        WHERE user_id = @userId::uuid AND book_id = @bookId::uuid
          AND deleted_at IS NULL
      '''),
      parameters: params,
    );
    return [
      for (final r in rows)
        if (_annotationText(r[1] as String?, r[2] as String?) case final text?)
          _Piece(
            key: r[0] as String,
            sourceId: r[0] as String,
            content: text,
            chapterIndex: r[3] as int?,
            chapterTitle: r[4] as String?,
            pageNumber: r[5] as int?,
            start: r[6] as int?,
            end: r[7] as int?,
          ),
    ];
  }

  static String? _annotationText(String? highlight, String? note) {
    final h = highlight?.trim() ?? '';
    final n = note?.trim() ?? '';
    if (h.isEmpty && n.isEmpty) return null;
    if (h.isEmpty) return n;
    if (n.isEmpty) return h;
    return '$h\n\nMy note: $n';
  }

  static List<String> _authors(Object? raw) {
    final decoded = raw is String ? jsonDecode(raw) : raw;
    return decoded is List ? decoded.map((e) => e.toString()).toList() : [];
  }

  /// Embeds every row of [tenant]'s shelf that has no embedding from the
  /// current model, [embedBatchSize] at a time. When the provider is over
  /// its rate limit it waits and goes on, more slowly; a used-up daily quota
  /// and other provider errors stop it (remembered for [lastError]). Returns
  /// the error that stopped it, or null when it finished. Run by the
  /// background job only; rows whose text changes meanwhile are left for the
  /// next round.
  Future<AiProviderException?> embedPending(TenantContext tenant) async {
    final model = ai.embeddingModel;
    var rateLimited = false;
    var waits = 0;
    while (true) {
      final rows = await _db.withTenantTx(tenant, (tx) async {
        return tx.execute(
          Sql.named('''
            SELECT ke.id::text, ke.content, ke.content_hash, ke.source_type,
                   ke.chapter_title, b.title
            FROM knowledge_embeddings ke
            JOIN books b ON b.id = ke.book_id
            WHERE ke.user_id = @userId::uuid AND b.deleted_at IS NULL
              AND (ke.embedding IS NULL OR ke.embedding_model <> @model)
            ORDER BY ke.source_type <> 'book_synopsis',
                     ke.source_type <> 'annotation', ke.created_at
            LIMIT @limit
          '''),
          parameters: {
            'userId': tenant.userId,
            'model': model,
            'limit': embedBatchSize,
          },
        );
      });
      if (rows.isEmpty) {
        _lastError.remove(tenant.userId);
        return null;
      }
      final EmbeddingResult result;
      try {
        result = await ai.embed(tenant, [
          for (final r in rows)
            EmbeddingInput(
              r[1] as String,
              title: switch (r[3] as String) {
                _synopsis => r[5] as String,
                _annotation => '${r[5]} — my highlight or note',
                _ => [r[5], r[4]].whereType<String>().join(' — '),
              },
            ),
        ], EmbeddingTask.document);
      } on AiProviderException catch (e) {
        if (e.kind == AiErrorKind.rateLimited &&
            !e.dailyQuota &&
            waits < maxRateLimitWaits) {
          rateLimited = true;
          waits++;
          // The second is for the provider's clock and ours differing.
          final asked = e.retryAfter;
          await Future<void>.delayed(
            asked == null ? rateLimitWait : asked + const Duration(seconds: 1),
          );
          continue;
        }
        _lastError[tenant.userId] = e.message;
        return e;
      }
      waits = 0;
      await _db.withTenantTx(tenant, (tx) async {
        for (var i = 0; i < rows.length; i++) {
          // Skipped if the text changed while it was being embedded.
          await tx.execute(
            Sql.named('''
              UPDATE knowledge_embeddings
              SET embedding = @vector::text::vector, embedding_model = @model
              WHERE id = @id::uuid AND content_hash = @hash
            '''),
            parameters: {
              'id': rows[i][0],
              'hash': rows[i][2],
              'vector': vectorLiteral(result.vectors[i]),
              'model': model,
            },
          );
        }
      });
      _lastError.remove(tenant.userId);
      if (rateLimited) await Future<void>.delayed(paceAfterRateLimit);
    }
  }

  /// How far [tenant]'s index has got.
  Future<IdeaIndexStatus> status(TenantContext tenant) async {
    final row = await _db.withTenantTx(tenant, (tx) async {
      final rows = await tx.execute(
        Sql.named('''
          SELECT COUNT(*)::int,
                 COUNT(*) FILTER (WHERE ke.embedding IS NOT NULL
                                    AND ke.embedding_model = @model)::int
          FROM knowledge_embeddings ke
          JOIN books b ON b.id = ke.book_id
          WHERE ke.user_id = @userId::uuid AND b.deleted_at IS NULL
        '''),
        parameters: {'userId': tenant.userId, 'model': ai.embeddingModel},
      );
      return rows.first;
    });
    return IdeaIndexStatus(
      totalPieces: row[0] as int,
      embeddedPieces: row[1] as int,
      indexing: isIndexing(tenant),
      lastError: lastError(tenant),
    );
  }

  /// pgvector's text form of [v].
  static String vectorLiteral(List<double> v) => '[${v.join(',')}]';
}

class _Piece {
  _Piece({
    required this.key,
    required this.content,
    this.sourceId,
    this.chapterIndex,
    this.chapterTitle,
    this.pageNumber,
    this.start,
    this.end,
  });

  final String key;
  final String content;
  final String? sourceId;
  final int? chapterIndex;
  final String? chapterTitle;
  final int? pageNumber;
  final int? start;
  final int? end;

  /// Changes whenever the text or what the embedding is given with it does.
  late final String hash = _fnv(
    '$content\u0000${chapterTitle ?? ''}\u0000$start\u0000$end\u0000$pageNumber',
  );

  /// 64-bit FNV-1a, hex. Only compared with itself, so any stable hash will
  /// do.
  static String _fnv(String s) {
    var h = 0xcbf29ce484222325;
    for (final unit in utf8.encode(s)) {
      h ^= unit;
      h *= 0x100000001b3; // Wraps at 64 bits.
    }
    return h.toUnsigned(64).toRadixString(16);
  }
}
