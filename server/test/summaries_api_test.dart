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

/// Milestone 6: AI settings, spoiler-safe summaries, caching and recaps.
void main() {
  late ServerConfig config;
  late AppDatabase db;
  late Directory storageDir;
  late FakeAiProvider fakeAi;
  late Handler handler;
  late Handler chapterByChapterHandler;

  const tenantAId = 'aaaa6666-6666-4666-8666-666666666666';
  const tenantBId = 'bbbb6666-6666-4666-8666-666666666666';

  // Text the reader has NOT reached in most tests.
  const spoiler = 'long-lost father';

  setUpAll(() async {
    storageDir = await Directory.systemTemp.createTemp('bb_ai_test_');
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
      displayName: 'Sam Summary',
      email: 'sam@example.test',
      tier: SubscriptionTier.pro,
    );
    await users.upsertUser(
      id: tenantBId,
      displayName: 'Ivy Intruder',
      email: 'ivy@example.test',
      tier: SubscriptionTier.free,
    );

    final downloadStub = MockClient((req) async {
      return http.Response(
        buildGutenbergTxt(),
        200,
        headers: {'content-type': 'text/plain; charset=utf-8'},
      );
    });
    final catalogStub = MockClient(
      (_) async => http.Response(jsonEncode({'totalItems': 0}), 200),
    );
    fakeAi = FakeAiProvider();
    ApiRouter router({int? singlePass}) => ApiRouter(
      config: config,
      database: db,
      discoveryService: BookDiscoveryService(httpClient: catalogStub),
      downloadClient: downloadStub,
      aiProviders: {'gemini': fakeAi},
      summarySinglePassChars: singlePass,
    );
    handler = router().buildHandler();
    // Forces "so far" to summarize chapter by chapter even for the tiny
    // fixture book.
    chapterByChapterHandler = router(singlePass: 8).buildHandler();
  });

  setUp(() async {
    fakeAi.calls.clear();
    fakeAi.failWith = null;
    await db.pool.execute(
      Sql.named('DELETE FROM books WHERE user_id IN (@a::uuid, @b::uuid)'),
      parameters: {'a': tenantAId, 'b': tenantBId},
    );
    await db.pool.execute(
      Sql.named(
        'DELETE FROM user_settings WHERE user_id IN (@a::uuid, @b::uuid)',
      ),
      parameters: {'a': tenantAId, 'b': tenantBId},
    );
    await db.pool.execute(
      Sql.named('DELETE FROM ai_usage_events WHERE user_id = @a::uuid'),
      parameters: {'a': tenantAId},
    );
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
    Handler? via,
  }) async {
    final res = await (via ?? handler)(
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

  Future<String> setUpBook({bool link = true}) async {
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
    if (link) {
      final linked = await send(
        'POST',
        '/api/books/$bookId/virtual-copy/url',
        body: {
          'url': 'https://www.gutenberg.org/ebooks/4242.txt',
          'sourceType': 'gutenberg',
        },
      );
      expect(linked.status, 201, reason: linked.json.toString());
    }
    return bookId;
  }

  Future<int?> bookmarkAt(String bookId, int page, String snippet) async {
    final res = await send(
      'POST',
      '/api/books/$bookId/bookmarks',
      body: {'pageNumber': page, 'anchorSnippet': snippet},
    );
    expect(res.status, anyOf(200, 201), reason: res.json.toString());
    final rows = await db.pool.execute(
      Sql.named('''
        SELECT resolved_char_offset FROM bookmarks
        WHERE book_id = @b::uuid AND is_current
      '''),
      parameters: {'b': bookId},
    );
    return rows.first.first as int?;
  }

  Future<void> saveKey([String key = 'AIzaTestKey-9Qa1']) async {
    final res = await send('PUT', '/api/settings/ai', body: {'apiKey': key});
    expect(res.status, 200, reason: res.json.toString());
  }

  Future<({int status, Map<String, dynamic> json})> summarize(
    String bookId,
    String scope, {
    bool refresh = false,
    Handler? via,
  }) => send(
    'POST',
    '/api/books/$bookId/summaries',
    body: {'scope': scope, 'refresh': refresh},
    via: via,
  );

  Future<String> fullTextOf(String bookId) async {
    final rows = await db.pool.execute(
      Sql.named('''
        SELECT string_agg(c.extracted_text, '' ORDER BY c.chapter_index)
        FROM virtual_chapters c
        JOIN virtual_copies v ON v.id = c.virtual_copy_id
        WHERE v.book_id = @b::uuid
      '''),
      parameters: {'b': bookId},
    );
    return rows.first.first as String;
  }

  group('AI settings', () {
    test('saving a key stores it encrypted and never returns it', () async {
      final initial = await send('GET', '/api/settings/ai');
      expect(initial.status, 200);
      final s0 = UserAiSettings.fromJson(
        initial.json['settings'] as Map<String, dynamic>,
      );
      expect(s0.hasByokKey, isFalse);
      expect(s0.isConfigured, isFalse);
      expect(s0.preferredModel, 'gemini-3.7-flash');
      expect(
        s0.availableModels.map((m) => m.id),
        contains('gemini-3.1-pro-preview'),
      );

      final saved = await send(
        'PUT',
        '/api/settings/ai',
        body: {
          'apiKey': 'AIzaSecret-abcd',
          'preferredModel': 'gemini-3.5-flash-lite',
        },
      );
      expect(saved.status, 200);
      expect(jsonEncode(saved.json), isNot(contains('AIzaSecret')));
      final s1 = UserAiSettings.fromJson(
        saved.json['settings'] as Map<String, dynamic>,
      );
      expect(s1.hasByokKey, isTrue);
      expect(s1.byokKeyHint, '…abcd');
      expect(s1.preferredModel, 'gemini-3.5-flash-lite');

      final stored = await db.pool.execute(
        Sql.named(
          'SELECT encrypted_byok_api_key FROM user_settings WHERE user_id = @a::uuid',
        ),
        parameters: {'a': tenantAId},
      );
      final cipherText = stored.first.first as String;
      expect(cipherText, startsWith('v1:'));
      expect(cipherText, isNot(contains('AIzaSecret')));

      // The key is what reaches the provider.
      final test = await send('POST', '/api/settings/ai/test');
      expect(test.json['result']['ok'], isTrue, reason: test.json.toString());
      expect(fakeAi.calls.single.apiKey, 'AIzaSecret-abcd');
      expect(fakeAi.calls.single.model, 'gemini-3.5-flash-lite');

      final cleared = await send(
        'PUT',
        '/api/settings/ai',
        body: {'clearApiKey': true},
      );
      expect(cleared.json['settings']['hasByokKey'], isFalse);
      // Other users are unaffected and can't see it.
      final other = await send('GET', '/api/settings/ai', tenantId: tenantBId);
      expect(other.json['settings']['hasByokKey'], isFalse);
    });

    test('unknown models and blank keys are rejected', () async {
      final badModel = await send(
        'PUT',
        '/api/settings/ai',
        body: {'preferredModel': 'gemini-1.0-ancient'},
      );
      expect(badModel.status, 400);
      final blankKey = await send(
        'PUT',
        '/api/settings/ai',
        body: {'apiKey': '   '},
      );
      expect(blankKey.status, 400);
    });

    test('connection test reports a rejected key without failing', () async {
      await saveKey();
      fakeAi.failWith = const AiProviderException(
        AiErrorKind.invalidKey,
        'Gemini rejected the API key. Check it in Settings.',
      );
      final res = await send('POST', '/api/settings/ai/test');
      expect(res.status, 200);
      expect(res.json['result']['ok'], isFalse);
      expect(res.json['result']['message'], contains('rejected'));
    });
  });

  group('summaries', () {
    test('without a key the app is told to add one', () async {
      final bookId = await setUpBook();
      await bookmarkAt(bookId, 50, 'Mara found the lantern still burning');
      final res = await summarize(bookId, 'current_chapter');
      expect(res.status, 412);
      expect(res.json['code'], 'ai_invalidKey');
      expect(fakeAi.calls, isEmpty);
    });

    test('clear errors when there is no virtual copy or bookmark', () async {
      await saveKey();
      final noCopy = await setUpBook(link: false);
      await bookmarkAt(noCopy, 10, 'anything');
      final r1 = await summarize(noCopy, 'up_to_bookmark');
      expect(r1.status, 409);
      expect(r1.json['code'], 'no_virtual_copy');

      final noMark = await setUpBook();
      final r2 = await summarize(noMark, 'up_to_bookmark');
      expect(r2.status, 409);
      expect(r2.json['code'], 'no_bookmark');
      expect(fakeAi.calls, isEmpty);
    });

    test(
      'current chapter stops at the bookmark and is reused until refresh',
      () async {
        await saveKey();
        final bookId = await setUpBook();
        final cutoff = await bookmarkAt(
          bookId,
          50,
          'Mara found the lantern still burning on the windowsill',
        );
        final text = await fullTextOf(bookId);

        final first = await summarize(bookId, 'current_chapter');
        expect(first.status, 201, reason: first.json.toString());
        final summary = Summary.fromJson(
          first.json['summary'] as Map<String, dynamic>,
        );
        expect(summary.chapterTitle, contains('Ledger'));
        expect(summary.maxCharOffset, cutoff);
        expect(summary.contentMarkdown, 'Summary #1');

        final prompt = fakeAi.calls.single.prompt;
        expect(prompt, contains('Morning came grey'));
        expect(prompt, isNot(contains('door to the cellar')));
        expect(prompt, isNot(contains(spoiler)));
        expect(prompt, isNot(contains('bright cold day'))); // previous chapter
        expect(
          fakeAi.calls.single.system,
          contains('Do not use anything you may know'),
        );
        // Everything in the prompt's chapter text is before the bookmark.
        final body = RegExp(
          r'<chapter_text_so_far>\n([\s\S]*)\n</chapter_text_so_far>',
        ).firstMatch(prompt)!.group(1)!;
        expect(text.indexOf(body) + body.length, cutoff);

        final again = await summarize(bookId, 'current_chapter');
        expect(again.status, 200);
        expect(again.json['summary']['fromCache'], isTrue);
        expect(fakeAi.calls, hasLength(1));

        final refreshed = await summarize(
          bookId,
          'current_chapter',
          refresh: true,
        );
        expect(refreshed.status, 201);
        expect(fakeAi.calls, hasLength(2));

        final usage = await db.pool.execute(
          Sql.named('''
          SELECT count(*), bool_and(used_byok), min(feature)
          FROM ai_usage_events WHERE user_id = @a::uuid
        '''),
          parameters: {'a': tenantAId},
        );
        expect(usage.first[0], 2);
        expect(usage.first[1], isTrue);
        expect(usage.first[2], 'summary');
      },
    );

    test(
      '"so far" caches whole chapters and never sends later text or notes',
      () async {
        await saveKey();
        final bookId = await setUpBook();
        final text = await fullTextOf(bookId);

        Future<void> note(String quote, {String? noteText}) async {
          final start = text.indexOf(quote);
          expect(start, greaterThanOrEqualTo(0), reason: quote);
          final res = await send(
            'POST',
            '/api/books/$bookId/annotations',
            body: {
              'kind': 'highlight',
              'startCharOffset': start,
              'endCharOffset': start + quote.length,
              'color': 'amber',
              'noteText': ?noteText,
            },
          );
          expect(res.status, 201, reason: res.json.toString());
        }

        await note(
          'carrying a lantern and a letter',
          noteText: 'Why a lantern in daylight?',
        );
        await note(spoiler, noteText: 'I KNEW IT');

        await bookmarkAt(bookId, 50, 'Mara found the lantern still burning');
        final first = await summarize(
          bookId,
          'up_to_bookmark',
          via: chapterByChapterHandler,
        );
        expect(first.status, 201, reason: first.json.toString());
        expect(first.json['summary']['coveredChapterCount'], 2);

        // Chapter 1 (complete) + chapter 2 (partial) + rollup.
        expect(fakeAi.calls, hasLength(3));
        final rollup = fakeAi.calls.last.prompt;
        expect(rollup, contains('<chapter_summaries>'));
        expect(rollup, contains('Why a lantern in daylight?'));
        expect(fakeAi.allPrompts, isNot(contains(spoiler)));
        expect(fakeAi.allPrompts, isNot(contains('I KNEW IT')));
        expect(fakeAi.allPrompts, isNot(contains('door to the cellar')));

        final cached = await db.pool.execute(
          Sql.named('''
          SELECT c.chapter_index, c.cached_full_summary
          FROM virtual_chapters c JOIN virtual_copies v ON v.id = c.virtual_copy_id
          WHERE v.book_id = @b::uuid ORDER BY c.chapter_index
        '''),
          parameters: {'b': bookId},
        );
        expect(cached.map((r) => r[1]).toList(), ['Summary #1', null, null]);

        // Read further: chapter 1's summary is reused, chapter 2 now whole.
        fakeAi.calls.clear();
        await bookmarkAt(bookId, 80, 'Nobody in the valley had ever suspected');
        final second = await summarize(
          bookId,
          'up_to_bookmark',
          via: chapterByChapterHandler,
        );
        expect(second.status, 201);
        final chapterPrompts = fakeAi.calls
            .where((c) => c.prompt.contains('<chapter_text>'))
            .map((c) => c.prompt)
            .toList();
        expect(chapterPrompts, hasLength(1)); // only chapter 2
        expect(chapterPrompts.single, contains('Morning came grey'));
        expect(
          fakeAi.allPrompts,
          isNot(contains('This sentence must never be shown')),
        );
        // The spoiler highlight is now behind the bookmark? No: it starts
        // in the first sentence of chapter 3, before "Nobody in the valley".
        expect(fakeAi.calls.last.prompt, contains('I KNEW IT'));
      },
    );

    test(
      'chapter summaries never reach the app through the chapter list',
      () async {
        await saveKey();
        final bookId = await setUpBook();
        await bookmarkAt(bookId, 80, 'Nobody in the valley had ever suspected');
        await summarize(bookId, 'up_to_bookmark', via: chapterByChapterHandler);
        // Move back to chapter 1; the cached chapter 2 summary must not leak.
        await bookmarkAt(bookId, 5, 'Mara walked down to the old mill');
        final overview = await send('GET', '/api/books/$bookId/virtual-copy');
        expect(jsonEncode(overview.json), isNot(contains('Summary #')));
        final list = await send('GET', '/api/books/$bookId/summaries');
        expect(list.json['summaries'], isEmpty);
      },
    );

    test(
      'last-session recap covers only the pages read in that session',
      () async {
        await saveKey();
        final bookId = await setUpBook();

        final none = await summarize(bookId, 'session_delta');
        expect(none.status, 409);

        await bookmarkAt(bookId, 30, 'The miller read the letter twice');
        final onlyOne = await summarize(bookId, 'session_delta');
        expect(onlyOne.status, 409);
        expect(onlyOne.json['code'], 'no_previous_session');

        await bookmarkAt(bookId, 70, 'Down below she found a ledger');
        final res = await summarize(bookId, 'session_delta');
        expect(res.status, 201, reason: res.json.toString());
        final prompt = fakeAi.calls.single.prompt;
        expect(prompt, contains('from page 30 to page 70'));
        expect(prompt, contains('Morning came grey'));
        expect(
          prompt,
          isNot(contains('bright cold day')),
        ); // before the session
        expect(prompt, isNot(contains('freshly inked'))); // after the bookmark
        expect(prompt, isNot(contains(spoiler)));
      },
    );

    test(
      'stored summaries are listed and flagged stale after reading on',
      () async {
        await saveKey();
        final bookId = await setUpBook();
        await bookmarkAt(bookId, 50, 'Mara found the lantern still burning');
        await summarize(bookId, 'current_chapter');
        await summarize(bookId, 'up_to_bookmark');

        var list = await send('GET', '/api/books/$bookId/summaries');
        var items = (list.json['summaries'] as List)
            .map((e) => Summary.fromJson(e as Map<String, dynamic>))
            .toList();
        expect(items.map((s) => s.scope).toSet(), {
          SummaryScope.currentChapter,
          SummaryScope.upToBookmark,
        });
        expect(items.every((s) => !s.isStale), isTrue);

        await bookmarkAt(bookId, 70, 'Down below she found a ledger');
        list = await send('GET', '/api/books/$bookId/summaries');
        items = (list.json['summaries'] as List)
            .map((e) => Summary.fromJson(e as Map<String, dynamic>))
            .toList();
        expect(items.every((s) => s.isStale), isTrue);

        final intruder = await send(
          'GET',
          '/api/books/$bookId/summaries',
          tenantId: tenantBId,
        );
        expect(intruder.status, 404);
        final intruderGen = await summarize(bookId, 'current_chapter').then(
          (_) => send(
            'POST',
            '/api/books/$bookId/summaries',
            tenantId: tenantBId,
            body: {'scope': 'current_chapter'},
          ),
        );
        expect(intruderGen.status, 404);
      },
    );

    test('rejects an unknown scope', () async {
      final bookId = await setUpBook();
      final res = await summarize(bookId, 'whole_book');
      expect(res.status, 400);
    });
  });
}
