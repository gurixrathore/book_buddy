import 'dart:convert';
import 'dart:io';

import 'package:book_buddy_server/book_buddy_server.dart';
import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:postgres/postgres.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

import 'fixtures/virtual_book_fixtures.dart';
import 'support/fake_ai_provider.dart';
import 'support/fake_embedding_provider.dart';

/// Searching the shelf by idea (SPEC 7.1): indexing, hybrid search,
/// the spoiler boundary and tenant isolation.
void main() {
  late ServerConfig config;
  late AppDatabase db;
  late Directory storageDir;
  late FakeEmbeddingProvider embedder;
  late FakeAiProvider generator;
  late ApiRouter router;
  late Handler handler;

  const tenantAId = 'aaaa9999-9999-4999-8999-999999999999';
  const tenantBId = 'bbbb9999-9999-4999-8999-999999999999';
  const tenantA = TenantContext(userId: tenantAId);

  setUpAll(() async {
    storageDir = await Directory.systemTemp.createTemp('bb_idea_test_');
    config = ServerConfig.fromEnvironment(
      allowTestTenantHeader: true,
      overrides: {
        'BOOK_BUDDY_STORAGE_DIR': storageDir.path,
        'GEMINI_API_KEY': '',
      },
    );
    db = AppDatabase.open(config);
    await MigrationRunner(
      database: db,
      migrationsDir: 'migrations',
    ).runPendingMigrations();
    final users = UserRepository(db);
    await users.upsertUser(
      id: tenantAId,
      displayName: 'Ida Idea',
      email: 'ida@example.test',
      tier: SubscriptionTier.pro,
    );
    await users.upsertUser(
      id: tenantBId,
      displayName: 'Bo Other',
      email: 'bo@example.test',
      tier: SubscriptionTier.free,
    );
    embedder = FakeEmbeddingProvider();
    generator = FakeAiProvider();
    router = ApiRouter(
      config: config,
      database: db,
      discoveryService: BookDiscoveryService(
        httpClient: MockClient(
          (_) async => http.Response(jsonEncode({'totalItems': 0}), 200),
        ),
      ),
      downloadClient: MockClient(
        (_) async => http.Response(
          buildGutenbergTxt(),
          200,
          headers: {'content-type': 'text/plain; charset=utf-8'},
        ),
      ),
      aiProviders: {'gemini': generator},
      embeddingProviders: {'gemini': embedder},
    );
    handler = router.buildHandler();
  });

  setUp(() async {
    await router.ideaIndex.whenIdle(tenantA);
    embedder.calls.clear();
    embedder.failWith = null;
    embedder.failTimes = null;
    generator.calls.clear();
    generator.failWith = null;
    generator.jsonAnswer = null;
    for (final table in ['books', 'user_settings', 'ai_usage_events']) {
      await db.pool.execute(
        Sql.named('DELETE FROM $table WHERE user_id IN (@a::uuid, @b::uuid)'),
        parameters: {'a': tenantAId, 'b': tenantBId},
      );
    }
  });

  tearDownAll(() async {
    await router.ideaIndex.whenIdle(tenantA);
    await db.pool.execute(
      Sql.named('DELETE FROM users WHERE id IN (@a::uuid, @b::uuid)'),
      parameters: {'a': tenantAId, 'b': tenantBId},
    );
    await db.close();
    await storageDir.delete(recursive: true);
  });

  Future<({int status, Map<String, dynamic> json})> send(
    String method,
    String path, {
    String tenantId = tenantAId,
    Map<String, dynamic>? body,
  }) async {
    final res = await handler(
      Request(
        method,
        Uri.parse('http://localhost$path'),
        headers: {
          'content-type': 'application/json',
          'x-test-user-id': tenantId,
        },
        body: body != null ? jsonEncode(body) : null,
      ),
    );
    final text = await res.readAsString();
    return (
      status: res.statusCode,
      json: text.isEmpty
          ? <String, dynamic>{}
          : jsonDecode(text) as Map<String, dynamic>,
    );
  }

  Future<void> saveKey() async {
    final res = await send(
      'PUT',
      '/api/settings/ai',
      body: {'apiKey': 'AIzaTestKey-7Qa1'},
    );
    expect(res.status, 200, reason: res.json.toString());
  }

  Future<String> addBook(
    String title, {
    String? description,
    bool link = false,
    String tenantId = tenantAId,
  }) async {
    final res = await send(
      'POST',
      '/api/books',
      tenantId: tenantId,
      body: {
        'title': title,
        'authors': ['A. Writer'],
        'totalPages': 120,
        'description': ?description,
      },
    );
    expect(res.status, 201, reason: res.json.toString());
    final id = (res.json['book'] as Map<String, dynamic>)['id'] as String;
    if (link) {
      final linked = await send(
        'POST',
        '/api/books/$id/virtual-copy/url',
        tenantId: tenantId,
        body: {
          'url': 'https://www.gutenberg.org/ebooks/4242.txt',
          'sourceType': 'gutenberg',
        },
      );
      expect(linked.status, 201, reason: linked.json.toString());
    }
    return id;
  }

  Future<void> bookmarkAt(String bookId, int page, String snippet) async {
    final res = await send(
      'POST',
      '/api/books/$bookId/bookmarks',
      body: {'pageNumber': page, 'anchorSnippet': snippet},
    );
    expect(res.status, anyOf(200, 201), reason: res.json.toString());
  }

  Future<IdeaSearchResponse> search(
    String q, {
    bool includeUnread = false,
    String tenantId = tenantAId,
    String? rawExpect,
  }) async {
    final res = await send(
      'GET',
      '/api/search/ideas?q=${Uri.encodeQueryComponent(q)}'
          '${includeUnread ? '&includeUnread=true' : ''}',
      tenantId: tenantId,
    );
    expect(res.status, 200, reason: res.json.toString());
    return IdeaSearchResponse.fromJson(
      res.json['search'] as Map<String, dynamic>,
    );
  }

  Future<String> rawSearch(String q) async {
    final res = await handler(
      Request(
        'GET',
        Uri.parse(
          'http://localhost/api/search/ideas?q=${Uri.encodeQueryComponent(q)}',
        ),
        headers: {'x-test-user-id': tenantAId},
      ),
    );
    return res.readAsString();
  }

  /// Builds and embeds tenant A's index, as the background job would.
  Future<void> indexShelf() async {
    router.ideaIndex.schedule(tenantA);
    await router.ideaIndex.whenIdle(tenantA);
  }

  /// A relevance-check answer rating each numbered book in the prompt by
  /// its title.
  String Function(String) rateByTitle(Map<String, int> ratings) {
    return (prompt) {
      final books = RegExp(r'^\[(\d+)\] "([^"]*)"', multiLine: true);
      return jsonEncode({
        'ratings': [
          for (final m in books.allMatches(prompt))
            {'book': int.parse(m[1]!), 'rating': ratings[m[2]] ?? 0},
        ],
      });
    };
  }

  group('idea search helpers', () {
    test('skips front and back matter but keeps short real chapters', () {
      const body = 'word ';
      final long = body * 80;
      bool skip(String title, String text, {bool afterBody = true}) =>
          IdeaIndexService.isBoilerplateChapter(
            title,
            text,
            afterBody: afterBody,
          );
      for (final title in [
        'copyright',
        'Dedication',
        'Acknowledgments',
        'About the authors',
        'about the cover illustration',
        'references',
        'Bibliography',
        'Index',
        'Notes',
        'THE END',
        'Table of Contents',
      ]) {
        expect(skip(title, long), isTrue, reason: title);
      }
      for (final title in [
        'preface',
        'about this book',
        '3 Indexing pipeline: Creating a knowledge base',
        'appendix A Discovering graphs',
        'Chapter 4. Notes from underground',
      ]) {
        expect(skip(title, long), isFalse, reason: title);
      }
      // A title page before the book starts; a short chapter after it.
      expect(skip("Sutskever's List", body * 30, afterBody: false), isTrue);
      expect(skip('CHAPTER III. The Truth', body * 30), isFalse);
    });

    test('reads the relevance ratings and ignores stray entries', () {
      final ratings = IdeaSearchService.parseRatings(
        jsonEncode({
          'ratings': [
            {'book': 0, 'rating': 3},
            {'book': 1, 'rating': 9},
            {'book': 7, 'rating': 2},
            {'book': '2', 'rating': 1},
            'junk',
          ],
        }),
        3,
      );
      expect(ratings, {0: 3, 1: 3});
      expect(
        () => IdeaSearchService.parseRatings('Summary #1', 3),
        throwsFormatException,
      );
      expect(
        () => IdeaSearchService.parseRatings('{"scores": []}', 3),
        throwsFormatException,
      );
    });
  });

  group('IdeaText', () {
    test('chunks overlap, keep book-wide offsets and fold short tails', () {
      final words = List.generate(1000, (i) => 'w$i').join(' ');
      final chunks = IdeaText.chunk(
        words,
        chapterStart: 500,
        wordsPerChunk: 400,
        overlapWords: 60,
      );
      expect(chunks, hasLength(3));
      for (final c in chunks) {
        expect(
          words.substring(c.startCharOffset - 500, c.endCharOffset - 500),
          c.text,
        );
      }
      expect(chunks[0].text, startsWith('w0 '));
      expect(chunks[1].text, startsWith('w340 '));
      expect(chunks[0].text, contains('w399'));
      // 1000 words: the last 20 after w980 fold into the third passage.
      expect(chunks[2].text, startsWith('w680 '));
      expect(chunks[2].text, endsWith('w999'));
      expect(IdeaText.chunk('   '), isEmpty);
    });

    test('snippet centres on the sentences sharing the query words', () {
      final text = [
        for (var i = 0; i < 20; i++) 'Filler sentence number $i is here.',
        'Survivorship bias hides the planes that never came back.',
        for (var i = 0; i < 20; i++) 'More filler $i follows on.',
      ].join(' ');
      final s = IdeaText.snippet(text, 'survivorship bias', maxLength: 120);
      expect(s, contains('Survivorship bias'));
      expect(s, startsWith('… '));
      expect(s.length, lessThanOrEqualTo(126));
    });
  });

  group('Gemini embeddings', () {
    test('sends the task in the text for gemini-embedding-2', () async {
      late Map<String, dynamic> sent;
      final provider = GeminiAiProvider(
        httpClient: MockClient((req) async {
          expect(
            req.url.path,
            endsWith('models/gemini-embedding-2:batchEmbedContents'),
          );
          expect(req.headers['x-goog-api-key'], 'k');
          sent = jsonDecode(req.body) as Map<String, dynamic>;
          return http.Response(
            jsonEncode({
              'embeddings': [
                {
                  'values': [3, 4],
                },
                {
                  'values': [0, 2],
                },
              ],
            }),
            200,
          );
        }),
        retryDelays: const [],
        log: (_) {},
      );
      final result = await provider.embed(
        apiKey: 'k',
        model: 'gemini-embedding-2',
        inputs: const [
          EmbeddingInput('feedback loops', title: 'Cities — Ch. 1'),
          EmbeddingInput('no title'),
        ],
        task: EmbeddingTask.document,
        dimensions: 768,
      );
      final requests = sent['requests'] as List<dynamic>;
      final first = requests.first as Map<String, dynamic>;
      expect(first['model'], 'models/gemini-embedding-2');
      expect(first['outputDimensionality'], 768);
      expect(first.containsKey('taskType'), isFalse);
      expect(
        jsonEncode(first['content']),
        contains('title: Cities — Ch. 1 | text: feedback loops'),
      );
      expect(jsonEncode(requests[1]), contains('title: none | text: no title'));
      // Vectors come back unit length.
      expect(result.vectors.first, [0.6, 0.8]);
      expect(result.vectors[1], [0.0, 1.0]);
    });

    test('uses taskType and title for gemini-embedding-001 queries', () async {
      late Map<String, dynamic> sent;
      final provider = GeminiAiProvider(
        httpClient: MockClient((req) async {
          sent = jsonDecode(req.body) as Map<String, dynamic>;
          return http.Response(
            jsonEncode({
              'embeddings': [
                {
                  'values': [1, 0],
                },
              ],
            }),
            200,
          );
        }),
        retryDelays: const [],
        log: (_) {},
      );
      await provider.embed(
        apiKey: 'k',
        model: 'gemini-embedding-001',
        inputs: const [EmbeddingInput('urban loops')],
        task: EmbeddingTask.query,
        dimensions: 768,
      );
      final first = (sent['requests'] as List<dynamic>).first as Map;
      expect(first['taskType'], 'RETRIEVAL_QUERY');
      expect(jsonEncode(first['content']), contains('"text":"urban loops"'));
    });

    test('maps errors like text generation does', () async {
      final provider = GeminiAiProvider(
        httpClient: MockClient(
          (_) async => http.Response(
            jsonEncode({
              'error': {'message': 'quota', 'status': 'RESOURCE_EXHAUSTED'},
            }),
            429,
          ),
        ),
        retryDelays: const [],
        log: (_) {},
      );
      await expectLater(
        () => provider.embed(
          apiKey: 'k',
          model: 'gemini-embedding-2',
          inputs: const [EmbeddingInput('x')],
          task: EmbeddingTask.query,
          dimensions: 768,
        ),
        throwsA(
          isA<AiProviderException>().having(
            (e) => e.kind,
            'kind',
            AiErrorKind.rateLimited,
          ),
        ),
      );
    });
  });

  group('search by idea', () {
    test('finds a book by meaning from its description', () async {
      await saveKey();
      final cities = await addBook(
        'Systems of the Street',
        description:
            'How self-reinforcing feedback loops shape traffic in growing '
            'cities.',
      );
      await addBook(
        'Garden Notes',
        description: 'Planting roses, pruning hedges and composting.',
      );
      await indexShelf();

      final status = await router.ideaIndex.status(tenantA);
      expect(status.totalPieces, 2);
      expect(status.embeddedPieces, 2);

      final res = await search('compounding cycles in urban life');
      expect(res.semantic, isTrue);
      expect(res.notice, isNull);
      expect(res.results.first.book.id, cities);
      final match = res.results.first.matches.first;
      expect(match.sourceType, IdeaSourceType.bookSynopsis);
      expect(match.matchedBy, IdeaMatchKind.meaning);
      expect(match.snippet, contains('feedback loops'));
      expect(
        res.results.map((r) => r.book.title),
        isNot(contains('Garden Notes')),
      );
      // Queries are embedded as queries; passages as documents.
      expect(embedder.calls.last.task, EmbeddingTask.query);
      expect(embedder.calls.first.task, EmbeddingTask.document);
      expect(embedder.calls.first.inputs.first.title, isNotEmpty);
    });

    test(
      'hides passages past the bookmark until asked, without their text',
      () async {
        await saveKey();
        final bookId = await addBook('The Valley Mill', link: true);
        // Read up to the end of chapter one only.
        await bookmarkAt(bookId, 10, 'lit the stove');
        await indexShelf();

        const idea = 'a parent kept secret from his child';
        final safe = await search(idea);
        expect(safe.includeUnread, isFalse);
        expect(safe.hiddenUnreadCount, greaterThan(0));
        final raw = await rawSearch(idea);
        expect(raw, isNot(contains('long-lost')));
        expect(raw, isNot(contains('secret ending')));
        for (final r in safe.results) {
          for (final m in r.matches) {
            if (m.sourceType == IdeaSourceType.passage) {
              expect(m.chapterIndex, isNot(2));
            }
          }
        }

        final all = await search(idea, includeUnread: true);
        expect(all.hiddenUnreadCount, 0);
        final passages = all.results.single.matches
            .where((m) => m.sourceType == IdeaSourceType.passage)
            .toList();
        expect(passages.first.snippet, contains('long-lost father'));
        expect(passages.first.chapterTitle, contains('The Truth'));
        expect(passages.first.startCharOffset, isNotNull);
      },
    );

    test('keeps only books the model rates as related, best first', () async {
      await saveKey();
      final cities = await addBook(
        'Systems of the Street',
        description:
            'How self-reinforcing feedback loops shape traffic in growing '
            'cities.',
      );
      await addBook(
        'Loop Knitting',
        description: 'Knitting loops and stitches for winter scarves.',
      );
      await addBook(
        'Street Birds',
        description: 'Sparrows and pigeons of the city street.',
      );
      await indexShelf();

      // Without a usable answer the check is skipped: everything retrieved.
      final unchecked = await search('loops');
      expect(
        unchecked.results.map((r) => r.book.title),
        containsAll(['Systems of the Street', 'Loop Knitting']),
      );

      generator.jsonAnswer = rateByTitle({
        'Systems of the Street': 3,
        'Street Birds': 1,
        'Loop Knitting': 0,
      });
      final checked = await search('loops');
      final titles = checked.results.map((r) => r.book.title).toList();
      expect(checked.results.first.book.id, cities);
      expect(titles, isNot(contains('Loop Knitting')));
      if (titles.contains('Street Birds')) {
        expect(titles.indexOf('Street Birds'), greaterThan(0));
      }
      final call = generator.calls.last;
      expect(call.model, IdeaSearchService.relevanceModel);
      expect(call.prompt, contains('Idea: loops\n'));
      expect(call.prompt, contains('"Loop Knitting" by A. Writer'));
      final usage = await db.pool.execute(
        Sql.named('''
          SELECT COUNT(*) FROM ai_usage_events
          WHERE user_id = @u::uuid AND feature = 'idea_search'
        '''),
        parameters: {'u': tenantAId},
      );
      // One usage row per check, including the skipped one above.
      expect(usage.single[0], generator.calls.length);

      // The same search again uses the saved ratings.
      final calls = generator.calls.length;
      await search('loops');
      expect(generator.calls.length, calls);
    });

    test('never shows the check passages past the bookmark', () async {
      await saveKey();
      final bookId = await addBook('The Valley Mill', link: true);
      await bookmarkAt(bookId, 10, 'lit the stove');
      await indexShelf();
      generator.jsonAnswer = rateByTitle({'The Valley Mill': 3});

      const idea = 'a parent kept secret from his child';
      await search(idea);
      expect(generator.calls, isNotEmpty);
      expect(generator.allPrompts, isNot(contains('long-lost')));

      // Only once the reader asks to include unread passages.
      final all = await search(idea, includeUnread: true);
      expect(generator.calls.last.prompt, contains('long-lost'));
      expect(all.results.single.book.id, bookId);
    });

    test('keeps the results when the check fails', () async {
      await saveKey();
      await addBook(
        'Systems of the Street',
        description: 'Feedback loops shape traffic in growing cities.',
      );
      await indexShelf();
      generator.failWith = const AiProviderException(
        AiErrorKind.rateLimited,
        'Gemini quota or rate limit reached.',
      );
      final res = await search('feedback loops in cities');
      expect(res.results.single.book.title, 'Systems of the Street');
      expect(res.notice, isNull);
    });

    test('finished books count as read', () async {
      await saveKey();
      final bookId = await addBook('The Valley Mill', link: true);
      await send('PATCH', '/api/books/$bookId', body: {'status': 'finished'});
      await indexShelf();
      final res = await search('a parent kept secret from his child');
      expect(res.hiddenUnreadCount, 0);
      expect(
        res.results.single.matches.map((m) => m.snippet).join(),
        contains('long-lost father'),
      );
    });

    test('searches highlights and notes, and follows their edits', () async {
      await saveKey();
      final bookId = await addBook('Plain Book');
      final created = await send(
        'POST',
        '/api/books/$bookId/annotations',
        body: {
          'kind': 'note',
          'noteText': 'Traffic jams grow worse the more roads a city builds.',
          'pageNumber': 12,
        },
      );
      expect(created.status, 201, reason: created.json.toString());
      final annotationId =
          (created.json['annotation'] as Map<String, dynamic>)['id'] as String;
      await indexShelf();

      var res = await search('urban feedback loops');
      final note = res.results.single.matches.firstWhere(
        (m) => m.sourceType == IdeaSourceType.annotation,
      );
      expect(note.annotationId, annotationId);
      expect(note.pageNumber, 12);

      final before = embedder.textsEmbedded;
      await send('DELETE', '/api/books/$bookId/annotations/$annotationId');
      await router.ideaIndex.whenIdle(tenantA);
      res = await search('urban feedback loops');
      expect(
        res.results
            .expand((r) => r.matches)
            .where((m) => m.sourceType == IdeaSourceType.annotation),
        isEmpty,
      );
      // Only the query was embedded again: the synopsis kept its vector.
      expect(embedder.textsEmbedded - before, lessThanOrEqualTo(1));
    });

    test('falls back to matching words without an API key', () async {
      final bookId = await addBook('The Valley Mill', link: true);
      // Chapter two read; chapter three (which also says "ledger") not.
      await bookmarkAt(bookId, 90, 'Nobody in the valley');
      // No key: the background job can't embed anything.
      await indexShelf();
      expect(embedder.calls, isEmpty);

      final res = await search('ledger');
      expect(res.semantic, isFalse);
      expect(res.notice, contains('match your words only'));
      final match = res.results.single.matches.first;
      expect(match.matchedBy, IdeaMatchKind.words);
      expect(match.snippet, contains('ledger'));
      final status = await router.ideaIndex.status(tenantA);
      expect(status.embeddedPieces, 0);
      expect(status.lastError, contains('API key'));
    });

    test('drops deleted books and keeps tenants apart', () async {
      await saveKey();
      final mine = await addBook(
        'Systems of the Street',
        description: 'Feedback loops in city traffic.',
      );
      await addBook(
        'Their Book',
        description: 'Feedback loops in city traffic.',
        tenantId: tenantBId,
      );
      await indexShelf();
      final other = await search('feedback loops', tenantId: tenantBId);
      expect(other.results.single.book.title, 'Their Book');
      expect((await search('feedback loops')).results.single.book.id, mine);

      await send('DELETE', '/api/books/$mine');
      await router.ideaIndex.whenIdle(tenantA);
      expect((await search('feedback loops')).results, isEmpty);
      final rows = await db.pool.execute(
        Sql.named(
          'SELECT COUNT(*) FROM knowledge_embeddings WHERE book_id = @b::uuid',
        ),
        parameters: {'b': mine},
      );
      expect(rows.first.first, 0);
    });

    test('waits out rate limits and keeps going', () async {
      await saveKey();
      await addBook('Systems', description: 'Feedback loops.');
      await addBook('Garden', description: 'Roses.');
      await router.ideaIndex.refresh(tenantA);
      await db.pool.execute(
        Sql.named(
          'UPDATE knowledge_embeddings SET embedding = NULL '
          'WHERE user_id = @a::uuid',
        ),
        parameters: {'a': tenantAId},
      );
      embedder
        ..failWith = const AiProviderException(
          AiErrorKind.rateLimited,
          'slow down',
        )
        ..failTimes = 2;
      final patient = IdeaIndexService(
        database: db,
        ai: router.ai,
        embedBatchSize: 1,
        rateLimitWait: const Duration(milliseconds: 10),
        paceAfterRateLimit: const Duration(milliseconds: 10),
      );
      await patient.embedPending(tenantA);
      final status = await patient.status(tenantA);
      expect(status.complete, isTrue);
      expect(status.lastError, isNull);

      // Other errors stop it, and are reported.
      await db.pool.execute(
        Sql.named(
          'UPDATE knowledge_embeddings SET embedding = NULL '
          'WHERE user_id = @a::uuid',
        ),
        parameters: {'a': tenantAId},
      );
      embedder
        ..failWith = const AiProviderException(AiErrorKind.invalidKey, 'bad')
        ..failTimes = null;
      await patient.embedPending(tenantA);
      expect((await patient.status(tenantA)).lastError, 'bad');
    });

    test('waits as long as the provider asks', () async {
      await saveKey();
      await addBook('Systems', description: 'Feedback loops.');
      embedder
        ..failWith = const AiProviderException(
          AiErrorKind.rateLimited,
          'slow down',
          retryAfter: Duration.zero,
        )
        ..failTimes = 1;
      final index = IdeaIndexService(
        database: db,
        ai: router.ai,
        // Would time the test out if it were used.
        rateLimitWait: const Duration(minutes: 5),
        paceAfterRateLimit: Duration.zero,
      );
      await index.refresh(tenantA);
      expect(await index.embedPending(tenantA), isNull);
      expect((await index.status(tenantA)).complete, isTrue);
    });

    group('when the background job gives up', () {
      IdeaIndexService service() => IdeaIndexService(
        database: db,
        ai: router.ai,
        retryAfterFailure: const Duration(milliseconds: 50),
        retryAfterDailyQuota: const Duration(milliseconds: 50),
        log: (_) {},
      );

      Future<void> waitUntilComplete(IdeaIndexService index) async {
        for (var i = 0; i < 100; i++) {
          if ((await index.status(tenantA)).complete) return;
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        fail('the index never finished');
      }

      for (final (name, error) in [
        (
          'a used-up daily quota',
          const AiProviderException(
            AiErrorKind.rateLimited,
            'daily quota used up',
            dailyQuota: true,
          ),
        ),
        (
          'a network error',
          const AiProviderException(AiErrorKind.unavailable, 'offline'),
        ),
      ]) {
        test('it starts again by itself after $name', () async {
          await saveKey();
          await addBook('Systems', description: 'Feedback loops.');
          embedder
            ..failWith = error
            ..failTimes = 2;
          final index = service()..schedule(tenantA);
          await index.whenIdle(tenantA);
          // One call, not a wait-and-retry loop.
          expect(embedder.calls, hasLength(1));
          expect(index.lastError(tenantA), error.message);

          await waitUntilComplete(index);
          await index.whenIdle(tenantA);
          expect(embedder.calls, hasLength(3));
          expect(index.lastError(tenantA), isNull);
        });
      }

      test('it leaves a rejected key alone', () async {
        await saveKey();
        await addBook('Systems', description: 'Feedback loops.');
        embedder.failWith = const AiProviderException(
          AiErrorKind.invalidKey,
          'bad key',
        );
        final index = service()..schedule(tenantA);
        await index.whenIdle(tenantA);
        await Future<void>.delayed(const Duration(milliseconds: 200));
        expect(embedder.calls, hasLength(1));
      });

      // resumeAll itself isn't run here: it would index the shelves of any
      // real readers in the development database with the fake embedder.
      test('a restarted server resumes only opted-in readers', () async {
        Future<bool> resumed() async => (await service().optedInReaders()).any(
          (t) => t.userId == tenantAId,
        );
        await saveKey();
        expect(await resumed(), isFalse);
        await service().optIn(tenantA);
        expect(await resumed(), isTrue);
      });
    });

    test('sends nothing to the model before the first idea search', () async {
      await saveKey();
      final bookId = await addBook(
        'The Valley Mill',
        description: 'A family secret.',
        link: true,
      );
      final note = await send(
        'POST',
        '/api/books/$bookId/annotations',
        body: {'kind': 'note', 'noteText': 'Who is the father?'},
      );
      expect(note.status, 201, reason: note.json.toString());
      // Give the after-change check time to run.
      await Future<void>.delayed(const Duration(milliseconds: 300));
      await router.ideaIndex.whenIdle(tenantA);
      expect(await router.ideaIndex.isOptedIn(tenantA), isFalse);
      expect(embedder.calls, isEmpty);

      // Asking for progress isn't searching: still nothing embedded.
      final status = await send('GET', '/api/search/ideas/status');
      expect(status.status, 200);
      await router.ideaIndex.whenIdle(tenantA);
      expect(embedder.calls, isEmpty);

      // The first search opts in and indexes the shelf...
      await search('a parent kept secret');
      await router.ideaIndex.whenIdle(tenantA);
      expect(await router.ideaIndex.isOptedIn(tenantA), isTrue);
      expect(embedder.calls, isNotEmpty);
      expect((await router.ideaIndex.status(tenantA)).complete, isTrue);

      // ...and from then on changes are indexed without another search.
      embedder.calls.clear();
      await addBook('Systems of the Street', description: 'Traffic loops.');
      for (var i = 0; i < 40 && embedder.calls.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      await router.ideaIndex.whenIdle(tenantA);
      expect(
        embedder.calls.expand((c) => c.inputs).map((i) => i.title),
        contains('Systems of the Street'),
      );
    });

    test('rejects an empty idea', () async {
      final res = await send('GET', '/api/search/ideas?q=%20');
      expect(res.status, 400);
    });

    test('status endpoint reports progress', () async {
      await saveKey();
      await addBook('Systems', description: 'Loops.');
      Future<IdeaIndexStatus> status() async {
        final res = await send('GET', '/api/search/ideas/status');
        expect(res.status, 200);
        return IdeaIndexStatus.fromJson(
          res.json['status'] as Map<String, dynamic>,
        );
      }

      // Counted, but not embedded until the reader searches by idea.
      var current = await status();
      expect(current.totalPieces, 1);
      await router.ideaIndex.whenIdle(tenantA);
      expect((await status()).embeddedPieces, 0);

      await router.ideaIndex.optIn(tenantA);
      current = await status();
      expect(current.totalPieces, 1);
      await router.ideaIndex.whenIdle(tenantA);
      expect((await status()).complete, isTrue);
    });
  });
}
