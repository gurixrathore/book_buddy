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

/// Milestone 5: highlights, layered notes, auto-anchoring, references,
/// backlinks, full-text search and promoting cited books to the shelf.
void main() {
  late ServerConfig config;
  late AppDatabase db;
  late Handler handler;
  late Directory storageDir;
  late List<Uri> catalogRequests;

  const tenantAId = '77777777-7777-4777-8777-777777777777';
  const tenantBId = '88888888-8888-4888-8888-888888888888';

  setUpAll(() async {
    storageDir = await Directory.systemTemp.createTemp('bb_ann_test_');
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
      displayName: 'Nora Notes',
      email: 'nora@example.test',
      tier: SubscriptionTier.pro,
    );
    await users.upsertUser(
      id: tenantBId,
      displayName: 'Ivan Intruder',
      email: 'ivan@example.test',
      tier: SubscriptionTier.free,
    );

    catalogRequests = [];
    // Catalog lookups during promotion: answer "not found" so no cover
    // download is attempted and the test stays offline.
    final catalogStub = MockClient((req) async {
      catalogRequests.add(req.url);
      if (req.url.host.contains('googleapis')) {
        return http.Response(jsonEncode({'totalItems': 0}), 200);
      }
      return http.Response(jsonEncode({}), 200);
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
      discoveryService: BookDiscoveryService(httpClient: catalogStub),
      downloadClient: downloadStub,
    ).buildHandler();
  });

  setUp(() async {
    catalogRequests.clear();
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

  Future<Book> createBook(
    String title, {
    String tenantId = tenantAId,
    int? totalPages = 120,
    String? isbn13,
  }) async {
    final res = await send(
      'POST',
      '/api/books',
      tenantId: tenantId,
      body: {
        'title': title,
        'authors': ['Mara Hart'],
        'totalPages': ?totalPages,
        'isbn13': ?isbn13,
      },
    );
    expect(res.status, 201, reason: res.json.toString());
    return Book.fromJson(res.json['book'] as Map<String, dynamic>);
  }

  Future<void> linkGutenberg(String bookId) async {
    final res = await send(
      'POST',
      '/api/books/$bookId/virtual-copy/url',
      body: {
        'url': 'https://www.gutenberg.org/ebooks/4242.txt',
        'sourceType': 'gutenberg',
      },
    );
    expect(res.status, 201, reason: res.json.toString());
  }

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

  Future<Annotation> createAnnotation(
    String bookId,
    Map<String, dynamic> body, {
    int expectStatus = 201,
  }) async {
    final res = await send('POST', '/api/books/$bookId/annotations', body: body);
    expect(res.status, expectStatus, reason: res.json.toString());
    return Annotation.fromJson(res.json['annotation'] as Map<String, dynamic>);
  }

  Future<List<Annotation>> listAnnotations(String bookId, [String qs = '']) async {
    final res = await send('GET', '/api/books/$bookId/annotations$qs');
    expect(res.status, 200, reason: res.json.toString());
    return (res.json['annotations'] as List)
        .map((e) => Annotation.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  test('highlight selected in the virtual text stores exact offsets', () async {
    final book = await createBook('The Valley Mill');
    await linkGutenberg(book.id);
    final text = await fullTextOf(book.id);
    const quote = 'the miller was her long-lost father all along';
    final start = text.indexOf(quote);
    expect(start, greaterThan(0));

    final h = await createAnnotation(book.id, {
      'kind': 'highlight',
      'startCharOffset': start,
      'endCharOffset': start + quote.length,
      'color': 'rose',
      'noteText': 'Saw it coming #twist',
    });
    expect(h.highlightedText, quote);
    expect(h.startCharOffset, start);
    expect(h.endCharOffset, start + quote.length);
    expect(h.chapterIndex, 2);
    expect(h.color, HighlightColor.rose);
    expect(h.tags, ['twist']);

    // Out-of-range spans are rejected rather than stored.
    final bad = await send(
      'POST',
      '/api/books/${book.id}/annotations',
      body: {
        'kind': 'highlight',
        'startCharOffset': text.length + 10,
        'endCharOffset': text.length + 20,
      },
    );
    expect(bad.status, 422);
  });

  test('a note on a spot in the book keeps its place', () async {
    final book = await createBook('The Valley Mill');
    await linkGutenberg(book.id);
    final text = await fullTextOf(book.id);
    final start = text.indexOf('the miller was her long-lost father');
    expect(start, greaterThan(0));

    // A note on an EPUB page, which has no printed page number.
    final n = await createAnnotation(book.id, {
      'kind': 'note',
      'noteText': 'The reveal happens on this page',
      'chapterIndex': 2,
      'startCharOffset': start,
      'endCharOffset': start + 30,
    });
    expect(n.kind, AnnotationKind.note);
    expect(n.highlightedText, isNull);
    expect(n.chapterIndex, 2);
    expect(n.startCharOffset, start);
    expect(n.endCharOffset, start + 30);

    // A spot outside the text is not kept, but the note still is.
    final loose = await createAnnotation(book.id, {
      'kind': 'note',
      'noteText': 'Somewhere',
      'startCharOffset': text.length + 10,
      'endCharOffset': text.length + 20,
    });
    expect(loose.startCharOffset, isNull);
    expect(loose.endCharOffset, isNull);
  });

  test('physical quotes auto-anchor now and when a copy is linked later', () async {
    final book = await createBook('The Valley Mill');

    // Typed from the paper book before any virtual copy exists: curly
    // quotes, different case and spacing, plus a typo in the middle.
    final early = await createAnnotation(book.id, {
      'kind': 'highlight',
      'highlightedText':
          'Down below she found a LEDGER filled with names  she recognized. '
          'At the very bottom of the last page was her own name, freshly inked.',
      'pageNumber': 64,
      'chapterLabel': 'Ch. 2',
    });
    expect(early.startCharOffset, isNull);
    expect(early.color, HighlightColor.amber, reason: 'default swatch');

    final unfindable = await createAnnotation(book.id, {
      'kind': 'highlight',
      'highlightedText': 'A sentence that is not in this book at all.',
      'pageNumber': 10,
    });

    await linkGutenberg(book.id);
    final text = await fullTextOf(book.id);

    final list = await listAnnotations(book.id);
    final anchored = list.firstWhere((a) => a.id == early.id);
    expect(anchored.startCharOffset, text.indexOf('Down below she found'));
    expect(
      text.substring(anchored.startCharOffset!, anchored.endCharOffset!),
      endsWith('freshly inked'),
    );
    expect(anchored.chapterIndex, 1);
    expect(anchored.chapterLabel, 'Ch. 2');
    expect(
      list.firstWhere((a) => a.id == unfindable.id).startCharOffset,
      isNull,
    );

    // With the copy linked, new physical quotes anchor immediately.
    final now = await createAnnotation(book.id, {
      'kind': 'highlight',
      'highlightedText': '“The miller read the letter twice”',
      'pageNumber': 12,
    });
    expect(now.startCharOffset, text.indexOf('The miller read the letter'));
    expect(now.chapterIndex, 0);

    // Unlinking clears offsets but keeps the quote and page.
    expect((await send('DELETE', '/api/books/${book.id}/virtual-copy')).status, 200);
    final after = await listAnnotations(book.id);
    expect(after.every((a) => a.startCharOffset == null), isTrue);
    expect(after.firstWhere((a) => a.id == now.id).pageNumber, 12);
  });

  test('layered follow-ups thread under a highlight and delete with it', () async {
    final book = await createBook('Thinking in Systems');
    final root = await createAnnotation(book.id, {
      'kind': 'highlight',
      'highlightedText': 'A system is more than the sum of its parts.',
      'pageNumber': 11,
      'noteText': 'First read: obvious?',
    });
    final followUp = await createAnnotation(book.id, {
      'kind': 'note',
      'parentAnnotationId': root.id,
      'noteText': 'Second read: the *interconnections* are the point. #key-idea',
    });
    final nested = await createAnnotation(book.id, {
      'kind': 'note',
      'parentAnnotationId': followUp.id,
      'noteText': 'Third read: see feedback loops chapter.',
    });
    expect(followUp.parentAnnotationId, root.id);
    expect(followUp.tags, ['key-idea']);

    // A reply must stay inside the same book.
    final other = await createBook('Other');
    final cross = await send(
      'POST',
      '/api/books/${other.id}/annotations',
      body: {'kind': 'note', 'parentAnnotationId': root.id, 'noteText': 'x'},
    );
    expect(cross.status, 422);

    // Notes need text.
    final empty = await send(
      'POST',
      '/api/books/${book.id}/annotations',
      body: {'kind': 'note', 'noteText': '   '},
    );
    expect(empty.status, 422);

    // Editing a follow-up's text re-derives hashtags.
    final edited = await send(
      'PATCH',
      '/api/books/${book.id}/annotations/${followUp.id}',
      body: {'noteText': 'Rewritten #insight', 'tags': ['Quote']},
    );
    expect(edited.status, 200);
    expect(
      Annotation.fromJson(edited.json['annotation'] as Map<String, dynamic>).tags,
      ['quote', 'insight'],
    );

    expect(
      (await send('DELETE', '/api/books/${book.id}/annotations/${root.id}')).status,
      200,
    );
    final remaining = await listAnnotations(book.id);
    expect(remaining.map((a) => a.id), isNot(contains(nested.id)));
    expect(remaining, isEmpty);
  });

  test('standalone notes, tag and color filters, and full-text search', () async {
    final dune = await createBook('Dune');
    final systems = await createBook('Thinking in Systems');
    await createAnnotation(dune.id, {
      'kind': 'note',
      'noteText': 'The spice economy is a feedback loop. #economics',
      'pageNumber': 142,
    });
    await createAnnotation(dune.id, {
      'kind': 'highlight',
      'highlightedText': 'Fear is the mind-killer.',
      'color': 'sky',
      'tags': ['#Quote'],
    });
    await createAnnotation(systems.id, {
      'kind': 'highlight',
      'highlightedText': 'Balancing feedback loops are equilibrating structures.',
      'color': 'sage',
    });

    expect((await listAnnotations(dune.id, '?tag=economics')).single.pageNumber, 142);
    expect(
      (await listAnnotations(dune.id, '?color=sky')).single.highlightedText,
      'Fear is the mind-killer.',
    );
    expect((await listAnnotations(dune.id, '?tag=quote')).single.tags, ['quote']);

    // tsvector stemming: "loops" finds "loop", across books.
    final res = await send('GET', '/api/annotations/search?q=feedback%20loops');
    expect(res.status, 200);
    final hits = (res.json['results'] as List)
        .map((e) => AnnotationSearchHit.fromJson(e as Map<String, dynamic>))
        .toList();
    expect(hits.map((h) => h.bookTitle).toSet(), {'Dune', 'Thinking in Systems'});

    // Partial words still match via the ILIKE fallback.
    final partial = await send('GET', '/api/annotations/search?q=equilibr');
    expect((partial.json['results'] as List), hasLength(1));

    // Another tenant sees nothing.
    final otherTenant = await send(
      'GET',
      '/api/annotations/search?q=feedback',
      tenantId: tenantBId,
    );
    expect(otherTenant.json['results'], isEmpty);
    final peek = await send(
      'GET',
      '/api/books/${dune.id}/annotations',
      tenantId: tenantBId,
    );
    expect(peek.status, 404);
  });

  test('shelf cross-references produce bi-directional backlinks', () async {
    final dune = await createBook('Dune');
    final ecology = await createBook('Ecology Primer');
    final source = await createAnnotation(dune.id, {
      'kind': 'highlight',
      'highlightedText': 'The highest function of ecology is understanding consequences.',
      'pageNumber': 142,
    });
    final target = await createAnnotation(ecology.id, {
      'kind': 'note',
      'noteText': 'Consequences ripple through trophic levels.',
      'pageNumber': 30,
    });

    final created = await send(
      'POST',
      '/api/references',
      body: {
        'sourceBookId': dune.id,
        'sourceAnnotationId': source.id,
        'refType': 'shelf_book',
        'relationLabel': 'supports',
        'targetBookId': ecology.id,
        'targetAnnotationId': target.id,
        'targetPageNumber': 30,
        'note': 'Same idea, different book',
      },
    );
    expect(created.status, 201, reason: created.json.toString());
    final link = ReferenceLink.fromJson(
      created.json['reference'] as Map<String, dynamic>,
    );
    expect(link.targetBookTitle, 'Ecology Primer');
    expect(link.targetAnnotationPreview, startsWith('Consequences ripple'));

    // Outgoing: attached to the source highlight.
    final sourceView = (await listAnnotations(dune.id)).single;
    expect(sourceView.references.single.relationLabel, ReferenceRelation.supports);

    // Incoming: backlink on the target book, with the source passage.
    final back = await send('GET', '/api/books/${ecology.id}/backlinks');
    expect(back.status, 200);
    final backlink = Backlink.fromJson(
      (back.json['backlinks'] as List).single as Map<String, dynamic>,
    );
    expect(backlink.sourceBookTitle, 'Dune');
    expect(backlink.sourceAnnotation?.pageNumber, 142);
    expect(backlink.link.targetAnnotationId, target.id);

    // Book-level link (no source annotation) and an external web source.
    final bookLevel = await send(
      'POST',
      '/api/references',
      body: {
        'sourceBookId': ecology.id,
        'refType': 'shelf_book',
        'targetBookId': dune.id,
      },
    );
    expect(bookLevel.status, 201);
    final web = await send(
      'POST',
      '/api/references',
      body: {
        'sourceBookId': ecology.id,
        'refType': 'external_source',
        'relationLabel': 'background',
        'externalTitle': 'Trophic cascade',
        'externalUrl': 'https://en.wikipedia.org/wiki/Trophic_cascade',
      },
    );
    expect(web.status, 201);
    final bookRefs = await send('GET', '/api/books/${ecology.id}/references');
    expect((bookRefs.json['references'] as List), hasLength(2));
    expect(
      (await send('GET', '/api/books/${dune.id}/backlinks')).json['backlinks'],
      hasLength(1),
    );

    // Validation: bad URL scheme, target annotation from the wrong book,
    // another tenant's book.
    final badUrl = await send(
      'POST',
      '/api/references',
      body: {
        'sourceBookId': ecology.id,
        'refType': 'external_source',
        'externalUrl': 'javascript:alert(1)',
      },
    );
    expect(badUrl.status, 422);
    final wrongTarget = await send(
      'POST',
      '/api/references',
      body: {
        'sourceBookId': dune.id,
        'refType': 'shelf_book',
        'targetBookId': dune.id,
        'targetAnnotationId': target.id,
      },
    );
    expect(wrongTarget.status, 422);
    final foreign = await createBook('Private', tenantId: tenantBId);
    final crossTenant = await send(
      'POST',
      '/api/references',
      body: {
        'sourceBookId': dune.id,
        'refType': 'shelf_book',
        'targetBookId': foreign.id,
      },
    );
    expect(crossTenant.status, 422);

    // Deleting the target annotation keeps the link but drops the pointer.
    await send('DELETE', '/api/books/${ecology.id}/annotations/${target.id}');
    final kept = (await listAnnotations(dune.id)).single.references.single;
    expect(kept.targetAnnotationId, isNull);
    expect(kept.targetBookId, ecology.id);

    // Deleting the link removes the backlink.
    expect((await send('DELETE', '/api/references/${link.id}')).status, 200);
    expect(
      (await send('GET', '/api/books/${ecology.id}/backlinks')).json['backlinks'],
      isEmpty,
    );
  });

  test('cited external book is promoted onto the shelf in one tap', () async {
    final source = await createBook('Thinking, Fast and Slow');
    final note = await createAnnotation(source.id, {
      'kind': 'note',
      'noteText': 'Footnote 12 cites this.',
      'pageNumber': 88,
    });
    final created = await send(
      'POST',
      '/api/references',
      body: {
        'sourceBookId': source.id,
        'sourceAnnotationId': note.id,
        'refType': 'external_book',
        'relationLabel': 'cites',
        'externalTitle': 'Judgment under Uncertainty',
        'externalAuthors': 'Tversky, Amos; Kahneman, Daniel',
        'externalIsbn': '978-0-521-28414-1',
        'citationLocator': 'p. 1124',
      },
    );
    expect(created.status, 201, reason: created.json.toString());
    final refId = (created.json['reference'] as Map)['id'] as String;

    final promoted = await send('POST', '/api/references/$refId/promote');
    expect(promoted.status, 200, reason: promoted.json.toString());
    expect(promoted.json['alreadyOnShelf'], isFalse);
    final newBook = Book.fromJson(promoted.json['book'] as Map<String, dynamic>);
    expect(newBook.title, 'Judgment under Uncertainty');
    expect(newBook.isbn13, '9780521284141');
    expect(newBook.authors, ['Tversky, Amos', 'Kahneman, Daniel']);
    expect(catalogRequests, isNotEmpty, reason: 'looked up cover/details');

    final upgraded = ReferenceLink.fromJson(
      promoted.json['reference'] as Map<String, dynamic>,
    );
    expect(upgraded.refType, ReferenceType.shelfBook);
    expect(upgraded.targetBookId, newBook.id);
    expect(upgraded.externalTitle, 'Judgment under Uncertainty');

    // It now shows up as a backlink on the new shelf book.
    final back = await send('GET', '/api/books/${newBook.id}/backlinks');
    expect(Backlink.fromJson(
      (back.json['backlinks'] as List).single as Map<String, dynamic>,
    ).sourceBookTitle, 'Thinking, Fast and Slow');

    // Promoting a citation of a book already on the shelf reuses it.
    final again = await send(
      'POST',
      '/api/references',
      body: {
        'sourceBookId': source.id,
        'refType': 'external_book',
        'externalTitle': 'Judgment under Uncertainty (2nd mention)',
        'externalIsbn': '9780521284141',
      },
    );
    final second = await send(
      'POST',
      '/api/references/${(again.json['reference'] as Map)['id']}/promote',
    );
    expect(second.json['alreadyOnShelf'], isTrue);
    expect((second.json['book'] as Map)['id'], newBook.id);

    // Only external book citations can be promoted.
    final web = await send(
      'POST',
      '/api/references',
      body: {
        'sourceBookId': source.id,
        'refType': 'external_source',
        'externalUrl': 'https://example.org/paper',
      },
    );
    final bad = await send(
      'POST',
      '/api/references/${(web.json['reference'] as Map)['id']}/promote',
    );
    expect(bad.status, 422);
  });
}
