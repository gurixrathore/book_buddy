import 'dart:convert';
import 'dart:io';

import 'package:book_buddy_server/book_buddy_server.dart';
import 'package:book_buddy_server/services/ai/glossary_excerpts.dart';
import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:postgres/postgres.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

import 'fixtures/virtual_book_fixtures.dart';
import 'support/fake_ai_provider.dart';

/// Spoiler-free glossary: "Who is this again?" answers built only from the
/// text before the bookmark.
void main() {
  late ServerConfig config;
  late AppDatabase db;
  late Directory storageDir;
  late FakeAiProvider fakeAi;
  late Handler handler;

  const tenantAId = 'aaaa5555-5555-4555-8555-555555555555';
  const tenantBId = 'bbbb5555-5555-4555-8555-555555555555';

  // Chapter III, past the bookmark in these tests.
  const spoiler = 'long-lost father';

  setUpAll(() async {
    storageDir = await Directory.systemTemp.createTemp('bb_glossary_test_');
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
      displayName: 'Gail Glossary',
      email: 'gail-glossary@example.test',
      tier: SubscriptionTier.pro,
    );
    await users.upsertUser(
      id: tenantBId,
      displayName: 'Ivy Intruder',
      email: 'ivy-glossary@example.test',
      tier: SubscriptionTier.free,
    );
    final downloadStub = MockClient(
      (_) async => http.Response(
        buildGutenbergTxt(),
        200,
        headers: {'content-type': 'text/plain; charset=utf-8'},
      ),
    );
    final catalogStub = MockClient(
      (_) async => http.Response(jsonEncode({'totalItems': 0}), 200),
    );
    fakeAi = FakeAiProvider();
    handler = ApiRouter(
      config: config,
      database: db,
      discoveryService: BookDiscoveryService(httpClient: catalogStub),
      downloadClient: downloadStub,
      aiProviders: {'gemini': fakeAi},
    ).buildHandler();
  });

  setUp(() async {
    fakeAi.calls.clear();
    fakeAi.failWith = null;
    for (final table in ['books', 'user_settings', 'ai_usage_events']) {
      await db.pool.execute(
        Sql.named('DELETE FROM $table WHERE user_id IN (@a::uuid, @b::uuid)'),
        parameters: {'a': tenantAId, 'b': tenantBId},
      );
    }
  });

  tearDownAll(() async {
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

  Future<String> setUpBook() async {
    final res = await send(
      'POST',
      '/api/books',
      body: {
        'title': 'The Valley Mill',
        'authors': ['Mara Hart'],
        'totalPages': 120,
      },
    );
    expect(res.status, 201, reason: res.json.toString());
    final bookId = (res.json['book'] as Map<String, dynamic>)['id'] as String;
    final linked = await send(
      'POST',
      '/api/books/$bookId/virtual-copy/url',
      body: {
        'url': 'https://www.gutenberg.org/ebooks/4242.txt',
        'sourceType': 'gutenberg',
      },
    );
    expect(linked.status, 201, reason: linked.json.toString());
    final key = await send(
      'PUT',
      '/api/settings/ai',
      body: {'apiKey': 'AIzaTestKey-9Qa1'},
    );
    expect(key.status, 200);
    return bookId;
  }

  Future<void> bookmarkAt(String bookId, int page, String snippet) async {
    final res = await send(
      'POST',
      '/api/books/$bookId/bookmarks',
      body: {'pageNumber': page, 'anchorSnippet': snippet, 'shelve': false},
    );
    expect(res.status, anyOf(200, 201), reason: res.json.toString());
  }

  Future<({int status, Map<String, dynamic> json})> ask(
    String bookId,
    String term, {
    bool refresh = false,
  }) => send(
    'POST',
    '/api/books/$bookId/glossary',
    body: {'term': term, 'refresh': refresh},
  );

  test('answers only from passages before the bookmark, and caches', () async {
    final bookId = await setUpBook();
    await bookmarkAt(bookId, 60, 'found a ledger filled with names');

    final res = await ask(bookId, 'the Miller');
    expect(res.status, 201, reason: res.json.toString());
    final entry = GlossaryEntry.fromJson(
      res.json['entry'] as Map<String, dynamic>,
    );
    expect(entry.term, 'the Miller');
    // Once in chapter I and once in chapter II before the bookmark; the
    // mention in chapter III is past it.
    expect(entry.mentionCount, 2);
    expect(entry.firstChapterTitle, contains('Letter'));
    expect(entry.contentMarkdown, 'Summary #1');

    expect(fakeAi.calls, hasLength(1));
    final prompt = fakeAi.calls.single.prompt;
    expect(prompt, contains('who or what is "the Miller"'));
    expect(prompt, contains('folded it into his coat'));
    expect(prompt, isNot(contains(spoiler)));
    expect(prompt, isNot(contains('her own name')));

    final usage = await db.pool.execute(
      Sql.named('SELECT feature FROM ai_usage_events WHERE user_id = @a::uuid'),
      parameters: {'a': tenantAId},
    );
    expect(usage.map((r) => r.first), ['glossary']);

    // Asked again (any case or spacing): from storage, no new request.
    final again = await ask(bookId, '  the   miller ');
    expect(again.status, 200);
    expect(again.json['entry']['fromCache'], isTrue);
    expect(fakeAi.calls, hasLength(1));
  });

  test('a term not read yet gets an answer without asking the model', () async {
    final bookId = await setUpBook();
    await bookmarkAt(bookId, 60, 'found a ledger filled with names');

    final res = await ask(bookId, 'father');
    expect(res.status, 409);
    expect(res.json['code'], 'not_mentioned');
    expect(fakeAi.calls, isEmpty);
  });

  test(
    'looked-up terms are listed, and go stale when the bookmark moves on',
    () async {
      final bookId = await setUpBook();
      await bookmarkAt(bookId, 30, 'deliver it before nightfall');
      expect((await ask(bookId, 'Mara')).status, 201);

      var list = await send('GET', '/api/books/$bookId/glossary');
      expect(list.status, 200);
      var entries = (list.json['entries'] as List)
          .map((e) => GlossaryEntry.fromJson(e as Map<String, dynamic>))
          .toList();
      expect(entries.map((e) => e.term), ['Mara']);
      expect(entries.single.isStale, isFalse);

      await bookmarkAt(bookId, 60, 'found a ledger filled with names');
      list = await send('GET', '/api/books/$bookId/glossary');
      entries = (list.json['entries'] as List)
          .map((e) => GlossaryEntry.fromJson(e as Map<String, dynamic>))
          .toList();
      expect(entries.single.isStale, isTrue);

      // Asking again after moving on builds a fresh answer with more mentions.
      final fresh = await ask(bookId, 'Mara');
      expect(fresh.status, 201);
      expect(fresh.json['entry']['mentionCount'], greaterThan(1));
    },
  );

  test('needs a bookmark and a sensible term, and stays per reader', () async {
    final bookId = await setUpBook();
    final noBookmark = await ask(bookId, 'Mara');
    expect(noBookmark.status, 409);
    expect(noBookmark.json['code'], 'no_bookmark');

    await bookmarkAt(bookId, 60, 'found a ledger filled with names');
    expect((await ask(bookId, '   ')).status, 400);
    expect((await ask(bookId, 'x' * 81)).status, 400);

    expect((await ask(bookId, 'Mara')).status, 201);
    final other = await send(
      'GET',
      '/api/books/$bookId/glossary',
      tenantId: tenantBId,
    );
    expect(other.status, 404);
    final otherAsk = await send(
      'POST',
      '/api/books/$bookId/glossary',
      tenantId: tenantBId,
      body: {'term': 'Mara'},
    );
    expect(otherAsk.status, 404);
  });

  group('excerpts', () {
    SpoilerSafeContext contextOf(String text) =>
        SpoilerSafeContextBuilder.build(
          chapters: [
            VirtualChapter(
              id: 'c1',
              userId: tenantAId,
              virtualCopyId: 'v1',
              chapterIndex: 0,
              title: 'One',
              startCharOffset: 0,
              endCharOffset: text.length,
              wordCount: text.split(' ').length,
              extractedText: text,
            ),
          ],
          maxCharOffset: text.length,
        );

    test('match whole words, any case, and fall back to a surname', () {
      final ctx = contextOf(
        'Elena Ward met Wardrobe. Later ward elena said hi to WARD.',
      );
      expect(GlossaryExcerpts.find(ctx, 'Ward'), hasLength(3));
      expect(GlossaryExcerpts.find(ctx, 'elena ward'), hasLength(1));
      // No "Captain Ward" in the text: falls back to "Ward".
      expect(GlossaryExcerpts.find(ctx, 'Captain Ward'), hasLength(3));
      // A short last word is too vague to fall back on.
      expect(GlossaryExcerpts.find(ctx, 'Mr Hi'), isEmpty);
      expect(GlossaryExcerpts.keyOf(' “The  Miller”, '), 'the miller');
    });

    test('keep the first and latest mentions within the budget', () {
      final text = List.generate(
        60,
        (i) => 'Sentence $i mentions Orla here. ${'filler ' * 40}',
      ).join();
      final ctx = contextOf(text);
      final mentions = GlossaryExcerpts.find(ctx, 'Orla');
      expect(mentions, hasLength(60));
      final picked = GlossaryExcerpts.pick(mentions, maxChars: 6000);
      final joined = picked.map((e) => e.text).join('\n');
      expect(joined, contains('Sentence 0 mentions'));
      expect(joined, contains('Sentence 59 mentions'));
      final total = picked.fold<int>(0, (n, e) => n + e.text.length);
      expect(total, lessThanOrEqualTo(6000 + picked.length * 4));
    });
  });
}
