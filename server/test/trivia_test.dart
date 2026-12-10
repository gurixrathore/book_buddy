import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:book_buddy_server/book_buddy_server.dart';
import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:postgres/postgres.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

import 'fixtures/virtual_book_fixtures.dart';
import 'support/fake_ai_provider.dart';

String quizJson(int n, {String prefix = 'Q'}) => jsonEncode({
  'questions': [
    for (var i = 0; i < n; i++)
      {
        'question': '$prefix$i: what did Mara carry?',
        'options': ['A lantern $i', 'A sword $i', 'A map $i', 'A cat $i'],
        'correctIndex': 0,
        'explanation': 'She carried a lantern.',
        'chapter': 'CHAPTER I. The Letter',
      },
  ],
});

/// Milestone 7: retention trivia.
void main() {
  group('TriviaParser', () {
    test('keeps valid questions and tracks the right answer through the '
        'shuffle', () {
      for (var seed = 0; seed < 20; seed++) {
        final qs = TriviaParser.parse(quizJson(5), random: Random(seed));
        expect(qs, hasLength(5));
        for (var i = 0; i < 5; i++) {
          expect(qs[i].options[qs[i].correctIndex], 'A lantern $i');
          expect(qs[i].options.toSet(), hasLength(4));
        }
      }
    });

    test('drops malformed and duplicate questions, caps at five', () {
      final raw = jsonEncode({
        'questions': [
          {
            'question': 'ok 1',
            'options': ['a', 'b', 'c', 'd'],
            'correctIndex': 2,
            'explanation': 'x',
            'chapter': 'c',
          },
          {
            'question': 'bad index',
            'options': ['a', 'b', 'c', 'd'],
            'correctIndex': 4,
            'explanation': 'x',
          },
          {
            'question': 'too few',
            'options': ['a', 'b'],
            'correctIndex': 0,
            'explanation': 'x',
          },
          {
            'question': 'dupe options',
            'options': ['a', 'A', 'c', 'd'],
            'correctIndex': 0,
            'explanation': 'x',
          },
          {
            'question': 'OK 1',
            'options': ['a', 'b', 'c', 'd'],
            'correctIndex': 0,
            'explanation': 'x',
          },
          {
            'question': '',
            'options': ['a', 'b', 'c', 'd'],
            'correctIndex': 0,
          },
          for (var i = 2; i <= 8; i++)
            {
              'question': 'ok $i',
              'options': ['a', 'b', 'c', 'd'],
              'correctIndex': 1,
              'explanation': 'x',
            },
        ],
      });
      final qs = TriviaParser.parse(raw, random: Random(1));
      expect(qs.map((q) => q.question), [
        'ok 1',
        'ok 2',
        'ok 3',
        'ok 4',
        'ok 5',
      ]);
      expect(qs.first.options[qs.first.correctIndex], 'c');
    });

    test('accepts a fenced answer; rejects junk and too few questions', () {
      expect(TriviaParser.parse('```json\n${quizJson(3)}\n```'), hasLength(3));
      expect(
        () => TriviaParser.parse('not json'),
        throwsA(isA<TriviaFormatException>()),
      );
      expect(
        () => TriviaParser.parse(quizJson(2)),
        throwsA(isA<TriviaFormatException>()),
      );
    });
  });

  group('TriviaPrompts.sample', () {
    ContextChapter ch(int i, String text) => ContextChapter(
      chapterIndex: i,
      title: 'Chapter $i',
      text: text,
      startCharOffset: 0,
      endCharOffset: text.length,
      isComplete: true,
    );

    test('returns everything when it fits, passages otherwise', () {
      final small = SpoilerSafeContext(
        minCharOffset: 0,
        annotations: const [],
        excludedAnnotationCount: 0,
        maxCharOffset: 10,
        chapters: [ch(1, 'short text.')],
      );
      final s = TriviaPrompts.sample(small);
      expect(s.sampled, isFalse);
      expect(s.excerpts.single.text, 'short text.');

      final sentence = List.generate(
        2000,
        (i) => 'Sentence $i ends here. ',
      ).join();
      final big = SpoilerSafeContext(
        minCharOffset: 0,
        annotations: const [],
        excludedAnnotationCount: 0,
        maxCharOffset: sentence.length * 2,
        chapters: [
          ch(1, sentence),
          ch(2, sentence.replaceAll('Sentence', 'Line')),
        ],
      );
      final sampled = TriviaPrompts.sample(
        big,
        budgetChars: 8000,
        pieceChars: 1000,
        recentShare: 0.5,
      );
      expect(sampled.sampled, isTrue);
      final total = sampled.excerpts.fold<int>(0, (n, e) => n + e.text.length);
      expect(total, lessThanOrEqualTo(8000));
      // Every passage is real text from the context.
      for (final e in sampled.excerpts) {
        expect(
          sentence.contains(e.text) ||
              sentence.replaceAll('Sentence', 'Line').contains(e.text),
          isTrue,
        );
      }
      // Recent weighting: more passages from the second chapter.
      final recent = sampled.excerpts.where(
        (e) => e.chapterTitle == 'Chapter 2',
      );
      expect(recent.length, greaterThan(sampled.excerpts.length ~/ 2));
    }, skip: false);
  });

  group('API', () {
    late ServerConfig config;
    late AppDatabase db;
    late Directory storageDir;
    late FakeAiProvider fakeAi;
    late Handler handler;

    const tenantAId = 'aaaa7777-7777-4777-8777-777777777777';
    const tenantBId = 'bbbb7777-7777-4777-8777-777777777777';
    const spoiler = 'long-lost father';

    setUpAll(() async {
      storageDir = await Directory.systemTemp.createTemp('bb_trivia_test_');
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
        displayName: 'Quinn Quiz',
        email: 'quinn@example.test',
        tier: SubscriptionTier.pro,
      );
      await users.upsertUser(
        id: tenantBId,
        displayName: 'Ivy Intruder',
        email: 'ivy7@example.test',
        tier: SubscriptionTier.free,
      );
      fakeAi = FakeAiProvider();
      handler = ApiRouter(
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
        aiProviders: {'gemini': fakeAi},
        triviaMinChars: 100,
      ).buildHandler();
    });

    setUp(() async {
      fakeAi.calls.clear();
      fakeAi.failWith = null;
      fakeAi.jsonAnswer = (_) => quizJson(5);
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
      await send('PUT', '/api/settings/ai', body: {'apiKey': 'AIzaTest-7777'});
      final res = await send(
        'POST',
        '/api/books',
        body: {
          'title': 'The Valley Mill',
          'authors': ['Mara Hart'],
          'totalPages': 120,
        },
      );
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
      return bookId;
    }

    Future<void> bookmarkAt(String bookId, int page, String snippet) async {
      final res = await send(
        'POST',
        '/api/books/$bookId/bookmarks',
        body: {'pageNumber': page, 'anchorSnippet': snippet},
      );
      expect(res.status, anyOf(200, 201), reason: res.json.toString());
    }

    Future<({int status, Map<String, dynamic> json})> quiz(
      String bookId,
      String mode,
    ) => send('POST', '/api/books/$bookId/trivia', body: {'mode': mode});

    test('cool-down covers only the session just read', () async {
      final bookId = await setUpBook();
      await bookmarkAt(bookId, 30, 'The miller read the letter twice');
      await bookmarkAt(bookId, 70, 'Down below she found a ledger');

      final res = await quiz(bookId, 'pre_shelf');
      expect(res.status, 201, reason: res.json.toString());
      final session = TriviaSession.fromJson(
        res.json['session'] as Map<String, dynamic>,
      );
      expect(session.mode, TriviaMode.preShelf);
      expect(session.fromPage, 30);
      expect(session.toPage, 70);
      expect(session.totalQuestions, 3); // short session → 3 questions
      expect(session.questions, hasLength(3));
      // Answers stay hidden until answered.
      expect(
        session.questions.every((q) => q.correctOptionIndex == null),
        isTrue,
      );
      expect(jsonEncode(res.json), isNot(contains('She carried a lantern')));

      final prompt = fakeAi.calls.single.prompt;
      expect(prompt, contains('from page 30 to page 70'));
      expect(prompt, contains('Morning came grey'));
      expect(prompt, isNot(contains('bright cold day')));
      expect(prompt, isNot(contains('freshly inked')));
      expect(prompt, isNot(contains(spoiler)));

      final usage = await db.pool.execute(
        Sql.named(
          'SELECT feature FROM ai_usage_events WHERE user_id = @a::uuid',
        ),
        parameters: {'a': tenantAId},
      );
      expect(usage.single.first, 'trivia');
    });

    test(
      'warm-up covers everything up to the bookmark, never past it',
      () async {
        final bookId = await setUpBook();
        await bookmarkAt(bookId, 70, 'Down below she found a ledger');
        final res = await quiz(bookId, 'pre_resume');
        expect(res.status, 201, reason: res.json.toString());
        final prompt = fakeAi.calls.single.prompt;
        expect(prompt, contains('resume this book from page 70'));
        expect(prompt, contains('bright cold day'));
        expect(prompt, contains('Morning came grey'));
        expect(prompt, isNot(contains('freshly inked')));
        expect(prompt, isNot(contains(spoiler)));
      },
    );

    test('answering reveals the answer, counts the first pick only, and '
        'completes the quiz', () async {
      final bookId = await setUpBook();
      await bookmarkAt(bookId, 70, 'Down below she found a ledger');
      final created = TriviaSession.fromJson(
        (await quiz(bookId, 'pre_resume')).json['session']
            as Map<String, dynamic>,
      );

      // Find the right answer from storage (the API hides it).
      final rows = await db.pool.execute(
        Sql.named('''
          SELECT id::text, correct_option_index FROM trivia_questions
          WHERE session_id = @s::uuid ORDER BY question_order
        '''),
        parameters: {'s': created.id},
      );
      final correct = {for (final r in rows) r[0] as String: r[1] as int};

      Future<TriviaSession> answer(String qid, int index) async {
        final res = await send(
          'POST',
          '/api/trivia/${created.id}/answers',
          body: {'questionId': qid, 'selectedOptionIndex': index},
        );
        expect(res.status, 200, reason: res.json.toString());
        return TriviaSession.fromJson(
          res.json['session'] as Map<String, dynamic>,
        );
      }

      final ids = created.questions.map((q) => q.id).toList();
      var s = await answer(ids[0], correct[ids[0]]!);
      expect(s.questions[0].isCorrect, isTrue);
      expect(s.questions[0].explanation, 'She carried a lantern.');
      expect(s.questions[1].correctOptionIndex, isNull);
      expect(s.correctCount, 1);
      expect(s.isCompleted, isFalse);

      // Changing an answer later doesn't count.
      s = await answer(ids[0], (correct[ids[0]]! + 1) % 4);
      expect(s.questions[0].selectedOptionIndex, correct[ids[0]]);

      final wrong = (correct[ids[1]]! + 1) % 4;
      s = await answer(ids[1], wrong);
      expect(s.questions[1].isCorrect, isFalse);
      expect(s.questions[1].correctOptionIndex, correct[ids[1]]);
      for (final id in ids.skip(2)) {
        s = await answer(id, correct[id]!);
      }
      expect(s.isCompleted, isTrue);
      expect(s.correctCount, ids.length - 1);

      final bad = await send(
        'POST',
        '/api/trivia/${created.id}/answers',
        body: {'questionId': ids[0], 'selectedOptionIndex': 9},
      );
      expect(bad.status, 400);

      final history = await send('GET', '/api/books/$bookId/trivia');
      final list = history.json['sessions'] as List;
      expect(list.single['correctCount'], ids.length - 1);
      expect(list.single['completedAt'], isNotNull);

      // A missed chapter is revisited in the next warm-up.
      fakeAi.calls.clear();
      await quiz(bookId, 'pre_resume');
      expect(
        fakeAi.calls.single.prompt,
        contains('the reader missed questions'),
      );
    });

    test('other readers cannot see or answer a quiz', () async {
      final bookId = await setUpBook();
      await bookmarkAt(bookId, 70, 'Down below she found a ledger');
      final created = (await quiz(bookId, 'pre_resume')).json['session'] as Map;
      final qid = (created['questions'] as List).first['id'];

      expect(
        (await send(
          'GET',
          '/api/trivia/${created['id']}',
          tenantId: tenantBId,
        )).status,
        404,
      );
      expect(
        (await send(
          'POST',
          '/api/trivia/${created['id']}/answers',
          tenantId: tenantBId,
          body: {'questionId': qid, 'selectedOptionIndex': 0},
        )).status,
        404,
      );
      expect(
        (await send(
          'GET',
          '/api/books/$bookId/trivia',
          tenantId: tenantBId,
        )).status,
        404,
      );
    });

    test('explains why a quiz can\'t be made', () async {
      final bookId = await setUpBook();
      final noBookmark = await quiz(bookId, 'pre_shelf');
      expect(noBookmark.status, 409);
      expect(noBookmark.json['code'], 'no_bookmark');

      await bookmarkAt(bookId, 70, 'Down below she found a ledger');
      await bookmarkAt(bookId, 30, 'The miller read the letter twice');
      final backwards = await quiz(bookId, 'pre_shelf');
      expect(backwards.json['code'], 'no_new_reading');

      expect((await quiz(bookId, 'sideways')).status, 400);
      expect(fakeAi.calls, isEmpty);
    });

    test('a malformed AI answer is retried once, then reported', () async {
      final bookId = await setUpBook();
      await bookmarkAt(bookId, 70, 'Down below she found a ledger');
      var n = 0;
      fakeAi.jsonAnswer = (_) => n++ == 0 ? 'oops' : quizJson(4);
      final ok = await quiz(bookId, 'pre_resume');
      expect(ok.status, 201);
      expect(fakeAi.calls, hasLength(2));

      fakeAi.jsonAnswer = (_) => quizJson(1);
      final failed = await quiz(bookId, 'pre_resume');
      expect(failed.status, 502);
      expect(failed.json['code'], 'ai_unavailable');
    });
  });
}
