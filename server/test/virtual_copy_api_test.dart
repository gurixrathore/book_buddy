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

void main() {
  late ServerConfig config;
  late AppDatabase db;
  late Handler handler;
  late Directory storageDir;

  const tenantAId = '55555555-5555-4555-8555-555555555555';
  const tenantBId = '66666666-6666-4666-8666-666666666666';

  setUpAll(() async {
    storageDir = await Directory.systemTemp.createTemp('bb_vc_test_');
    config = ServerConfig.fromEnvironment(
      allowTestTenantHeader: true,
      overrides: {'BOOK_BUDDY_STORAGE_DIR': storageDir.path},
    );
    db = AppDatabase.open(config);
    await MigrationRunner(
      database: db,
      migrationsDir: 'migrations',
    ).runPendingMigrations();

    final users = UserRepository(db);
    await users.upsertUser(
      id: tenantAId,
      displayName: 'Vera Virtual',
      email: 'vera@example.test',
      tier: SubscriptionTier.pro,
    );
    await users.upsertUser(
      id: tenantBId,
      displayName: 'Otto Other',
      email: 'otto@example.test',
      tier: SubscriptionTier.free,
    );

    final gutendexStub = MockClient((req) async {
      expect(req.url.host, 'gutendex.com');
      return http.Response(
        jsonEncode({
          'results': [
            {
              'id': 4242,
              'title': 'The Valley Mill',
              'authors': [
                {'name': 'Hart, Mara'},
              ],
              'copyright': false,
              'download_count': 1200,
              'formats': {
                'application/epub+zip':
                    'https://www.gutenberg.org/ebooks/4242.epub3.images',
                'text/plain; charset=utf-8':
                    'https://www.gutenberg.org/ebooks/4242.txt.utf-8',
              },
            },
            {
              'id': 9999,
              'title': 'Copyrighted Sequel',
              'copyright': true,
              'formats': {'text/plain': 'https://x.test/a.txt'},
            },
          ],
        }),
        200,
      );
    });

    final downloadStub = MockClient((req) async {
      if (req.url.path.endsWith('.txt')) {
        return http.Response(
          buildGutenbergTxt(),
          200,
          headers: {'content-type': 'text/plain; charset=utf-8'},
        );
      }
      return http.Response('not found', 404);
    });

    handler = ApiRouter(
      config: config,
      database: db,
      gutendexService: GutendexService(httpClient: gutendexStub),
      downloadClient: downloadStub,
    ).buildHandler();
  });

  setUp(() async {
    await db.pool.execute(
      Sql.named('DELETE FROM books WHERE user_id IN (@a::uuid, @b::uuid)'),
      parameters: {'a': tenantAId, 'b': tenantBId},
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
    List<int>? rawBody,
  }) async {
    final req = Request(
      method,
      Uri.parse('http://localhost$path'),
      headers: {
        'content-type': rawBody != null
            ? 'application/octet-stream'
            : 'application/json',
        'x-test-user-id': tenantId,
      },
      body: rawBody ?? (body != null ? jsonEncode(body) : null),
    );
    final res = await handler(req);
    final text = await res.readAsString();
    return (
      status: res.statusCode,
      json: text.isEmpty
          ? <String, dynamic>{}
          : jsonDecode(text) as Map<String, dynamic>,
    );
  }

  Future<Book> createBook({int totalPages = 3}) async {
    final res = await send(
      'POST',
      '/api/books',
      body: {
        'title': 'The Valley Mill',
        'authors': ['Mara Hart'],
        'totalPages': totalPages,
        'medium': 'physical',
      },
    );
    expect(res.status, 201);
    return Book.fromJson(res.json['book'] as Map<String, dynamic>);
  }

  test('suggests only public-domain Gutenberg editions', () async {
    final book = await createBook();
    final res = await send('GET', '/api/books/${book.id}/free-ebooks');
    expect(res.status, 200);
    final candidates = (res.json['candidates'] as List)
        .map((e) => FreeEbookCandidate.fromJson(e as Map<String, dynamic>))
        .toList();
    expect(candidates, hasLength(1));
    expect(candidates.single.gutenbergId, 4242);
    expect(candidates.single.preferredFormat, VirtualCopyFormat.epub);
  });

  test('reports a slow or failing Gutenberg search as 503, not "no results"', () async {
    final book = await createBook();
    final slow = ApiRouter(
      config: config,
      database: db,
      gutendexService: GutendexService(
        timeout: const Duration(milliseconds: 50),
        httpClient: MockClient((_) async {
          await Future<void>.delayed(const Duration(milliseconds: 300));
          return http.Response('{"results": []}', 200);
        }),
      ),
    ).buildHandler();
    final res = await slow(
      Request(
        'GET',
        Uri.parse('http://localhost/api/books/${book.id}/free-ebooks'),
        headers: {'x-test-user-id': tenantAId},
      ),
    );
    expect(res.statusCode, 503);
    expect(await res.readAsString(), contains('timed out'));

    final down = ApiRouter(
      config: config,
      database: db,
      gutendexService: GutendexService(
        httpClient: MockClient((_) async => http.Response('oops', 502)),
      ),
    ).buildHandler();
    final res2 = await down(
      Request(
        'GET',
        Uri.parse('http://localhost/api/books/${book.id}/free-ebooks'),
        headers: {'x-test-user-id': tenantAId},
      ),
    );
    expect(res2.statusCode, 503);
  });

  test('links a Gutenberg TXT by URL, aligns bookmark, and slices spoiler-safe', () async {
    final book = await createBook();

    // Bookmark first (before linking) with an anchor phrase from chapter 2
    final bm = await send(
      'POST',
      '/api/books/${book.id}/bookmarks',
      body: {
        'pageNumber': 2,
        'anchorSnippet': 'found a ledger filled with names',
        'shelve': false,
      },
    );
    expect(bm.status, 201);
    expect(bm.json['alignment'], isNull);

    final link = await send(
      'POST',
      '/api/books/${book.id}/virtual-copy/url',
      body: {
        'url': 'https://www.gutenberg.org/ebooks/4242.txt',
        'sourceType': 'gutenberg',
      },
    );
    expect(link.status, 201, reason: link.json.toString());
    final overview = VirtualCopyOverview.fromJson(
      link.json['overview'] as Map<String, dynamic>,
    );
    expect(overview.virtualCopy.format, VirtualCopyFormat.txt);
    expect(overview.virtualCopy.sourceType, VirtualCopySourceType.gutenberg);
    expect(overview.chapters, hasLength(3));
    expect(overview.chapters.every((c) => c.extractedText == null), isTrue);

    // Linking retroactively aligned the existing current bookmark
    final align = overview.currentAlignment!;
    expect(align.resolutionMethod, 'snippet');
    expect(align.chapterIndex, 1);
    expect(align.endingPreviewSnippet, contains('ledger filled with names'));

    // Book now reports a virtual copy
    final bookRes = await send('GET', '/api/books/${book.id}');
    expect(bookRes.json['book']['hasVirtualCopy'], isTrue);

    // Spoiler-safe: chapter 2 truncated at the anchor, chapter 3 locked
    final ch2 = ChapterContentSlice.fromJson(
      (await send('GET', '/api/books/${book.id}/chapters/1')).json['chapter']
          as Map<String, dynamic>,
    );
    expect(ch2.isTruncatedAtBookmark, isTrue);
    expect(ch2.visibleText, endsWith('found a ledger filled with names'));

    final ch3 = ChapterContentSlice.fromJson(
      (await send('GET', '/api/books/${book.id}/chapters/2')).json['chapter']
          as Map<String, dynamic>,
    );
    expect(ch3.isLockedBeyondBookmark, isTrue);
    expect(ch3.visibleText, isEmpty);

    // Explicit read-ahead opt-in shows the rest
    final ch3Ahead = await send(
      'GET',
      '/api/books/${book.id}/chapters/2?readAhead=true',
    );
    expect(
      ch3Ahead.json['chapter']['visibleText'],
      contains('long-lost father'),
    );

    // Nudge forward one paragraph/sentence, then back
    final fwd = await send(
      'POST',
      '/api/books/${book.id}/alignment/nudge',
      body: {'direction': 1},
    );
    expect(fwd.status, 200);
    final fwdOffset = fwd.json['alignment']['resolvedCharOffset'] as int;
    expect(fwdOffset, greaterThan(align.resolvedCharOffset));

    expect(fwd.json['alignment']['resolutionMethod'], 'manual');

    // Later x3 then Earlier x4 lands exactly back on the original anchor
    for (var i = 0; i < 3; i++) {
      await send(
        'POST',
        '/api/books/${book.id}/alignment/nudge',
        body: {'direction': 1},
      );
    }
    var back = fwd;
    for (var i = 0; i < 4; i++) {
      back = await send(
        'POST',
        '/api/books/${book.id}/alignment/nudge',
        body: {'direction': -1},
      );
    }
    expect(
      back.json['alignment']['resolvedCharOffset'],
      align.resolvedCharOffset,
    );
    // ...and one more Earlier then Later also returns to it.
    await send(
      'POST',
      '/api/books/${book.id}/alignment/nudge',
      body: {'direction': -1},
    );
    final again = await send(
      'POST',
      '/api/books/${book.id}/alignment/nudge',
      body: {'direction': 1},
    );
    expect(
      again.json['alignment']['resolvedCharOffset'],
      align.resolvedCharOffset,
    );

    final bad = await send(
      'POST',
      '/api/books/${book.id}/alignment/nudge',
      body: {'direction': 5},
    );
    expect(bad.status, 400);

    // New bookmark auto-aligns on save
    final bm2 = await send(
      'POST',
      '/api/books/${book.id}/bookmarks',
      body: {'pageNumber': 3, 'shelve': true},
    );
    expect(bm2.status, 201);
    expect(bm2.json['alignment'], isNotNull);
    final bm2Saved = Bookmark.fromJson(
      bm2.json['bookmark'] as Map<String, dynamic>,
    );
    expect(bm2Saved.resolvedCharOffset, isNotNull);

    // Unlink removes the virtual copy and clears alignments
    final del = await send('DELETE', '/api/books/${book.id}/virtual-copy');
    expect(del.status, 200);
    final gone = await send('GET', '/api/books/${book.id}/virtual-copy');
    expect(gone.status, 404);
  });

  test('a bookmark saved from a reader view lands on its exact spot', () async {
    final book = await createBook();
    final link = await send(
      'POST',
      '/api/books/${book.id}/virtual-copy/url',
      body: {
        'url': 'https://www.gutenberg.org/ebooks/4242.txt',
        'sourceType': 'gutenberg',
      },
    );
    expect(link.status, 201, reason: link.json.toString());

    // The spot just after "ledger filled with names" in the stored text.
    final chapters = <String>[];
    for (var i = 0; i < 3; i++) {
      final res = await send(
        'GET',
        '/api/books/${book.id}/chapters/$i?readAhead=true',
      );
      chapters.add(res.json['chapter']['visibleText'] as String);
    }
    final text = chapters.join();
    const phrase = 'ledger filled with names';
    final spot = text.indexOf(phrase) + phrase.length;
    expect(spot, greaterThan(phrase.length));

    final bm = await send(
      'POST',
      '/api/books/${book.id}/bookmarks',
      body: {'pageNumber': 2, 'charOffset': spot, 'shelve': false},
    );
    expect(bm.status, 201, reason: bm.json.toString());
    final saved = Bookmark.fromJson(bm.json['bookmark'] as Map<String, dynamic>);
    expect(saved.anchorSnippet, endsWith(phrase));
    expect(saved.resolvedCharOffset, spot);
    expect(saved.resolutionMethod?.wireValue, 'snippet');

    // Kept reading: not put back on the shelf.
    final bookRes = await send('GET', '/api/books/${book.id}');
    expect(bookRes.json['book']['status'], 'reading');
  });

  test('uploads EPUB bytes directly and replaces an existing copy', () async {
    final book = await createBook(totalPages: 30);

    final up = await send(
      'POST',
      '/api/books/${book.id}/virtual-copy/upload?fileName=valley.epub',
      rawBody: buildEpub(),
    );
    expect(up.status, 201, reason: up.json.toString());
    final overview = VirtualCopyOverview.fromJson(
      up.json['overview'] as Map<String, dynamic>,
    );
    expect(overview.virtualCopy.format, VirtualCopyFormat.epub);
    expect(
      overview.chapters.map((c) => c.title),
      ['The Letter', 'The Ledger', 'The Truth'],
    );
    expect(File(overview.virtualCopy.storedFilePath!).existsSync(), isTrue);
    expect(
      overview.virtualCopy.storedFilePath,
      contains('users/$tenantAId/'),
    );

    // Re-upload as HTML replaces it
    final html = await send(
      'POST',
      '/api/books/${book.id}/virtual-copy/upload?fileName=valley.html',
      rawBody: utf8.encode(buildHtmlBook()),
    );
    expect(html.status, 201);
    final got = await send('GET', '/api/books/${book.id}/virtual-copy');
    expect(got.json['overview']['virtualCopy']['format'], 'html');
  });

  test('serves the book file to its owner only', () async {
    final book = await createBook(totalPages: 30);
    Future<Response> fetch(String tenantId) async => handler(
      Request(
        'GET',
        Uri.parse('http://localhost/api/books/${book.id}/virtual-copy/file'),
        headers: {'x-test-user-id': tenantId},
      ),
    );
    expect((await fetch(tenantAId)).statusCode, 404);

    final epub = buildEpub();
    final up = await send(
      'POST',
      '/api/books/${book.id}/virtual-copy/upload?fileName=valley.epub',
      rawBody: epub,
    );
    expect(up.status, 201, reason: up.json.toString());

    final res = await fetch(tenantAId);
    expect(res.statusCode, 200);
    expect(res.headers['content-type'], 'application/epub+zip');
    expect(res.headers['content-length'], '${epub.length}');
    expect(await res.read().expand((b) => b).toList(), epub);
    expect((await fetch(tenantBId)).statusCode, 404);
  });

  test('rejects corrupt/empty uploads and bad URLs with clear errors', () async {
    final book = await createBook();

    final corrupt = await send(
      'POST',
      '/api/books/${book.id}/virtual-copy/upload?fileName=broken.epub',
      rawBody: [0x50, 0x4B, 0x03, 0x04, 1, 2, 3, 4, 5],
    );
    expect(corrupt.status, 422);

    final empty = await send(
      'POST',
      '/api/books/${book.id}/virtual-copy/upload?fileName=x.txt',
      rawBody: const [],
    );
    expect(empty.status, 400);

    final badUrl = await send(
      'POST',
      '/api/books/${book.id}/virtual-copy/url',
      body: {'url': 'ftp://example.org/book.txt'},
    );
    expect(badUrl.status, 400);

    final notFound = await send(
      'POST',
      '/api/books/${book.id}/virtual-copy/url',
      body: {'url': 'https://example.org/missing.epub'},
    );
    expect(notFound.status, 502);
  });

  test('PDF chapters record where each page starts, and older imports '
      'get them filled in', () async {
    final book = await createBook(totalPages: 4);
    final up = await send(
      'POST',
      '/api/books/${book.id}/virtual-copy/upload?fileName=valley.pdf',
      rawBody: buildSimplePdf([
        'Chapter 1 The Letter. It was a bright cold day in the valley.',
        'The letter went on for another page about the old mill.',
        'Chapter 2 The Ledger. Morning came grey and quiet over the hills.',
      ]),
    );
    expect(up.status, 201, reason: up.json.toString());

    Future<List<VirtualChapter>> chapters() async =>
        VirtualCopyOverview.fromJson(
          (await send(
                'GET',
                '/api/books/${book.id}/virtual-copy',
              )).json['overview']
              as Map<String, dynamic>,
        ).chapters;
    Future<String> textOf(
      VirtualChapter ch,
    ) async => ChapterContentSlice.fromJson(
      (await send(
            'GET',
            '/api/books/${book.id}/chapters/${ch.chapterIndex}?readAhead=true',
          )).json['chapter']
          as Map<String, dynamic>,
    ).visibleText;

    final first = (await chapters()).firstWhere(
      (c) => c.title.contains('Letter'),
    );
    expect((first.startPdfPage, first.endPdfPage), (1, 2));
    final text = await textOf(first);
    expect(first.pdfPageStarts, [
      first.startCharOffset,
      first.startCharOffset + text.indexOf('The letter went on'),
    ]);

    await db.pool.execute(
      Sql.named(
        'UPDATE virtual_chapters SET pdf_page_starts = NULL '
        'WHERE user_id = @u::uuid',
      ),
      parameters: {'u': tenantAId},
    );
    expect((await chapters()).first.pdfPageStarts, isEmpty);
    await ChapterBackfill(db, onlyUserId: tenantAId, log: (_) {}).run();
    expect(
      (await chapters())
          .firstWhere((c) => c.title.contains('Letter'))
          .pdfPageStarts,
      first.pdfPageStarts,
    );
  });
  test('EPUB chapters record the file they come from, and older imports '
      'get it filled in', () async {
    final book = await createBook(totalPages: 3);
    final up = await send(
      'POST',
      '/api/books/${book.id}/virtual-copy/upload?fileName=valley.epub',
      rawBody: buildEpub(),
    );
    expect(up.status, 201, reason: up.json.toString());

    Future<List<String?>> sources() async => [
      for (final ch in VirtualCopyOverview.fromJson(
        (await send(
              'GET',
              '/api/books/${book.id}/virtual-copy',
            )).json['overview']
            as Map<String, dynamic>,
      ).chapters)
        ch.sourcePath,
    ];
    const expected = [
      'OEBPS/text/ch1.xhtml',
      'OEBPS/text/ch2.xhtml',
      'OEBPS/text/ch3.xhtml',
    ];
    expect(await sources(), expected);

    await db.pool.execute(
      Sql.named(
        'UPDATE virtual_chapters SET source_path = NULL '
        'WHERE user_id = @u::uuid',
      ),
      parameters: {'u': tenantAId},
    );
    expect(await sources(), [null, null, null]);
    await ChapterBackfill(db, onlyUserId: tenantAId, log: (_) {}).run();
    expect(await sources(), expected);
  });
  test('PDF calibration re-aligns via page offset', () async {
    final book = await createBook(totalPages: 3);
    final pdf = buildSimplePdf([
      'Front matter and copyright notice for this edition only.',
      'Chapter 1 The Letter. It was a bright cold day in the valley.',
      'Chapter 2 The Ledger. Morning came grey and quiet over the hills.',
      'Chapter 3 The Truth. The miller was her long-lost father.',
    ]);
    final up = await send(
      'POST',
      '/api/books/${book.id}/virtual-copy/upload?fileName=valley.pdf',
      rawBody: pdf,
    );
    expect(up.status, 201, reason: up.json.toString());

    await send(
      'POST',
      '/api/books/${book.id}/bookmarks',
      body: {'pageNumber': 1, 'shelve': false},
    );
    final before = await send('GET', '/api/books/${book.id}/virtual-copy');
    final beforeOffset =
        before.json['overview']['currentAlignment']['resolvedCharOffset']
            as int;
    expect(
      before.json['overview']['currentAlignment']['resolutionMethod'],
      'pdf_page',
    );

    final cal = await send(
      'POST',
      '/api/books/${book.id}/virtual-copy/calibrate',
      body: {'pdfPageOffset': 1},
    );
    expect(cal.status, 200);
    final after = VirtualCopyOverview.fromJson(
      cal.json['overview'] as Map<String, dynamic>,
    );
    expect(after.virtualCopy.pdfPageOffset, 1);
    expect(
      after.currentAlignment!.resolvedCharOffset,
      greaterThan(beforeOffset),
    );

    final badCal = await send(
      'POST',
      '/api/books/${book.id}/virtual-copy/calibrate',
      body: {'pdfPageOffset': 'one'},
    );
    expect(badCal.status, 400);
  });

  test('tenant B can never read or modify tenant A virtual copies', () async {
    final book = await createBook();
    final up = await send(
      'POST',
      '/api/books/${book.id}/virtual-copy/upload?fileName=v.txt',
      rawBody: utf8.encode(buildGutenbergTxt()),
    );
    expect(up.status, 201);

    final asB = [
      await send('GET', '/api/books/${book.id}/virtual-copy', tenantId: tenantBId),
      await send(
        'GET',
        '/api/books/${book.id}/chapters/0?readAhead=true',
        tenantId: tenantBId,
      ),
      await send(
        'POST',
        '/api/books/${book.id}/virtual-copy/upload?fileName=v.txt',
        tenantId: tenantBId,
        rawBody: utf8.encode('hijack'),
      ),
      await send(
        'DELETE',
        '/api/books/${book.id}/virtual-copy',
        tenantId: tenantBId,
      ),
      await send(
        'GET',
        '/api/books/${book.id}/free-ebooks',
        tenantId: tenantBId,
      ),
    ];
    for (final r in asB) {
      expect(r.status, 404);
    }

    final stillThere = await send('GET', '/api/books/${book.id}/virtual-copy');
    expect(stillThere.status, 200);
  });

  test('chapters carry their section headings, and older imports get '
      'them filled in', () async {
    final book = await createBook(totalPages: 30);
    final up = await send(
      'POST',
      '/api/books/${book.id}/virtual-copy/upload?fileName=sections.html',
      rawBody: utf8.encode('''
<html><body>
<h2>Chapter I. The Letter</h2>
<p>${'The letter arrived on a grey morning. ' * 6}</p>
<h3>The Envelope</h3>
<p>It was sealed with wax.</p>
<h4>The Seal</h4>
<p>A crest of two herons.</p>
<h2>Chapter II. The Ledger</h2>
<p>${'The ledger was kept in the mill office. ' * 6}</p>
</body></html>'''),
    );
    expect(up.status, 201, reason: up.json.toString());

    Future<List<ChapterHeading>> headings() async {
      final res = await send(
        'GET',
        '/api/books/${book.id}/chapters/0?readAhead=true',
      );
      final slice = ChapterContentSlice.fromJson(
        res.json['chapter'] as Map<String, dynamic>,
      );
      for (final h in slice.headings) {
        expect(
          slice.visibleText.substring(
            h.startCharOffset - slice.startCharOffset,
            h.endCharOffset - slice.startCharOffset,
          ),
          h.title,
        );
      }
      return slice.headings;
    }

    expect((await headings()).map((h) => (h.title, h.level)), [
      ('The Envelope', 1),
      ('The Seal', 2),
    ]);

    // As if imported before headings existed: the startup backfill
    // re-reads the stored file and fills them in.
    await db.pool.execute(
      Sql.named(
        'UPDATE virtual_chapters SET headings = NULL WHERE user_id = @u::uuid',
      ),
      parameters: {'u': tenantAId},
    );
    expect(await headings(), isEmpty);
    await ChapterBackfill(db, onlyUserId: tenantAId, log: (_) {}).run();
    expect((await headings()).map((h) => h.title), ['The Envelope', 'The Seal']);
  });

  test('chapters carry their pictures, served from the book file, and '
      'older imports get them filled in', () async {
    final book = await createBook(totalPages: 30);
    final up = await send(
      'POST',
      '/api/books/${book.id}/virtual-copy/upload?fileName=valley.epub',
      rawBody: buildEpub(withImages: true),
    );
    expect(up.status, 201, reason: up.json.toString());

    Future<List<ChapterImage>> images() async {
      final res = await send(
        'GET',
        '/api/books/${book.id}/chapters/0?readAhead=true',
      );
      return ChapterContentSlice.fromJson(
        res.json['chapter'] as Map<String, dynamic>,
      ).images;
    }

    final found = await images();
    expect(found.single.index, 0);
    expect(found.single.aspectRatio, 1.5);

    final res = await handler(
      Request(
        'GET',
        Uri.parse('http://localhost/api/books/${book.id}/chapters/0/images/0'),
        headers: {'x-test-user-id': tenantAId},
      ),
    );
    expect(res.statusCode, 200);
    expect(res.headers['content-type'], 'image/png');
    expect(await res.read().expand((b) => b).toList(), fakePng(600, 400));
    // Another user can't fetch it; a missing picture is a 404.
    final asB = await handler(
      Request(
        'GET',
        Uri.parse('http://localhost/api/books/${book.id}/chapters/0/images/0'),
        headers: {'x-test-user-id': tenantBId},
      ),
    );
    expect(asB.statusCode, 404);
    expect(
      (await send('GET', '/api/books/${book.id}/chapters/0/images/9')).status,
      404,
    );

    await db.pool.execute(
      Sql.named(
        'UPDATE virtual_chapters SET images = NULL WHERE user_id = @u::uuid',
      ),
      parameters: {'u': tenantAId},
    );
    expect(await images(), isEmpty);
    await ChapterBackfill(db, onlyUserId: tenantAId, log: (_) {}).run();
    expect(
      (await images()).single.startCharOffset,
      found.single.startCharOffset,
    );
  });

  test('chapters carry the book\'s styling, and older imports get it '
      'filled in', () async {
    final book = await createBook(totalPages: 30);
    final up = await send(
      'POST',
      '/api/books/${book.id}/virtual-copy/upload?fileName=valley.epub',
      rawBody: buildEpub(withStyles: true),
    );
    expect(up.status, 201, reason: up.json.toString());

    Future<List<String>> styled() async {
      final res = await send(
        'GET',
        '/api/books/${book.id}/chapters/0?readAhead=true',
      );
      final slice = ChapterContentSlice.fromJson(
        res.json['chapter'] as Map<String, dynamic>,
      );
      return [
        for (final r in slice.styles)
          '${r.kind.name}:${slice.visibleText.substring(r.startCharOffset - slice.startCharOffset, r.endCharOffset - slice.startCharOffset)}',
      ];
    }

    expect(await styled(), ['italic:bright cold day', 'bold:old mill']);

    await db.pool.execute(
      Sql.named(
        'UPDATE virtual_chapters SET styles = NULL WHERE user_id = @u::uuid',
      ),
      parameters: {'u': tenantAId},
    );
    expect(await styled(), isEmpty);
    await ChapterBackfill(db, onlyUserId: tenantAId, log: (_) {}).run();
    expect(await styled(), ['italic:bright cold day', 'bold:old mill']);
  });
}
