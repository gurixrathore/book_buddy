import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:book_buddy_server/book_buddy_server.dart';
import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:postgres/postgres.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

void main() {
  group('BookDiscoveryService (Google Books + Open Library)', () {
    test('enriches missing Google Books pageCount and cover from Open Library on ISBN lookup', () async {
      final mockHttp = MockClient((request) async {
        if (request.url.host == 'www.googleapis.com') {
          return http.Response(
            jsonEncode({
              'items': [
                {
                  'id': 'gb_123',
                  'volumeInfo': {
                    'title': 'The Pragmatic Programmer',
                    'authors': ['David Thomas', 'Andrew Hunt'],
                    'description': 'Your journey to mastery.',
                    'industryIdentifiers': [
                      {'type': 'ISBN_10', 'identifier': '0135957052'},
                    ],
                  },
                },
              ],
            }),
            200,
          );
        }
        if (request.url.host == 'openlibrary.org' &&
            request.url.path == '/api/books') {
          return http.Response(
            jsonEncode({
              'ISBN:9780135957059': {
                'title': 'The Pragmatic Programmer',
                'number_of_pages': 352,
                'cover': {
                  'large': 'http://covers.openlibrary.org/b/id/999-L.jpg',
                },
              },
            }),
            200,
          );
        }
        return http.Response('Not Found', 404);
      });

      final service = BookDiscoveryService(httpClient: mockHttp);
      final book = await service.lookupByIsbn('0-13-595705-2');

      expect(book, isNotNull);
      expect(book!.googleBooksId, equals('gb_123'));
      expect(book.isbn10, equals('0135957052'));
      expect(book.isbn13, equals('9780135957059'));
      expect(book.totalPages, equals(352));
      expect(book.coverUrl, startsWith('https://'));
      expect(book.source, equals('google_books+open_library'));
    });

    test('falls back to Open Library search when Google Books fails or is empty', () async {
      final mockHttp = MockClient((request) async {
        if (request.url.host == 'www.googleapis.com') {
          return http.Response('Service Unavailable', 503);
        }
        if (request.url.host == 'openlibrary.org' &&
            request.url.path == '/search.json') {
          return http.Response(
            jsonEncode({
              'docs': [
                {
                  'key': '/works/OL123W',
                  'title': 'Meditations',
                  'author_name': ['Marcus Aurelius'],
                  'isbn': ['9780812968255'],
                  'number_of_pages_median': 254,
                  'first_publish_year': 180,
                  'cover_i': 4242,
                },
              ],
            }),
            200,
          );
        }
        return http.Response('Not Found', 404);
      });

      final service = BookDiscoveryService(httpClient: mockHttp);
      final results = await service.searchBooks('Meditations');

      expect(results, hasLength(1));
      expect(results.first.title, equals('Meditations'));
      expect(results.first.authors, equals(['Marcus Aurelius']));
      expect(results.first.totalPages, equals(254));
      expect(results.first.source, equals('open_library'));
      expect(
        results.first.coverUrl,
        equals('https://covers.openlibrary.org/b/id/4242-L.jpg'),
      );
    });
  });

  group('Discovery, Cover Cache & Shelf Search Endpoints', () {
    late Directory tempStorage;
    late AppDatabase db;
    late Handler handler;

    const tenantAId = '33333333-3333-4333-8333-333333333333';
    const tenantBId = '44444444-4444-4444-8444-444444444444';
    final fakeJpegBytes = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10]);

    setUpAll(() async {
      tempStorage = await Directory.systemTemp.createTemp('book_buddy_covers_');
      final config = ServerConfig.fromEnvironment(
        overrides: {'BOOK_BUDDY_STORAGE_DIR': tempStorage.path},
        allowTestTenantHeader: true,
      );
      db = AppDatabase.open(config);
      await MigrationRunner(
        database: db,
        migrationsDir: 'migrations',
      ).runPendingMigrations();

      final users = UserRepository(db);
      await users.upsertUser(id: tenantAId, displayName: 'Tenant A');
      await users.upsertUser(id: tenantBId, displayName: 'Tenant B');

      final mockHttp = MockClient((request) async {
        if (request.url.toString() == 'https://covers.example.test/dune.jpg') {
          return http.Response.bytes(
            fakeJpegBytes,
            200,
            headers: {'content-type': 'image/jpeg'},
          );
        }
        if (request.url.host == 'www.googleapis.com') {
          return http.Response(
            jsonEncode({
              'items': [
                {
                  'id': 'gb_dune',
                  'volumeInfo': {
                    'title': 'Dune',
                    'authors': ['Frank Herbert'],
                    'pageCount': 412,
                    'industryIdentifiers': [
                      {'type': 'ISBN_13', 'identifier': '9780441172719'},
                    ],
                    'imageLinks': {
                      'thumbnail': 'http://books.google.com/dune.jpg&edge=curl',
                    },
                  },
                },
              ],
            }),
            200,
          );
        }
        return http.Response('{}', 200);
      });

      final discovery = BookDiscoveryService(httpClient: mockHttp);
      final coverCache = CoverCacheService(
        storage: TenantStorage(tempStorage.path),
        httpClient: mockHttp,
      );

      handler = ApiRouter(
        config: config,
        database: db,
        discoveryService: discovery,
        coverCacheService: coverCache,
      ).buildHandler();
    });

    tearDownAll(() async {
      await db.pool.execute(
        Sql.named('DELETE FROM users WHERE id IN (@a::uuid, @b::uuid)'),
        parameters: {'a': tenantAId, 'b': tenantBId},
      );
      await db.close();
      if (tempStorage.existsSync()) {
        await tempStorage.delete(recursive: true);
      }
    });

    test('caches cover per tenant, updates metadata, searches shelf, and isolates ISBN shelf match', () async {
      // 1. Tenant A creates Dune with a remote cover URL
      final createReq = Request(
        'POST',
        Uri.parse('http://localhost/api/books'),
        headers: {
          'content-type': 'application/json',
          'x-test-user-id': tenantAId,
        },
        body: jsonEncode({
          'title': 'Dune',
          'authors': ['Frank Herbert'],
          'isbn13': '978-0-441-17271-9',
          'totalPages': 412,
          'coverUrl': 'https://covers.example.test/dune.jpg',
        }),
      );
      final createRes = await handler(createReq);
      expect(createRes.statusCode, equals(201));
      final createdJson =
          jsonDecode(await createRes.readAsString()) as Map<String, dynamic>;
      final createdBook = Book.fromJson(
        createdJson['book'] as Map<String, dynamic>,
      );
      expect(createdBook.cachedCoverPath, isNotNull);
      expect(createdBook.cachedCoverPath, contains(tenantAId));

      // 2. Fetch cached cover bytes via GET /api/books/<id>/cover
      final coverRes = await handler(
        Request(
          'GET',
          Uri.parse('http://localhost/api/books/${createdBook.id}/cover'),
          headers: {'x-test-user-id': tenantAId},
        ),
      );
      expect(coverRes.statusCode, equals(200));
      expect(coverRes.headers['content-type'], equals('image/jpeg'));
      final servedBytes = await coverRes.read().expand((b) => b).toList();
      expect(servedBytes, equals(fakeJpegBytes));

      // Tenant B cannot fetch Tenant A's cover
      final forbiddenCover = await handler(
        Request(
          'GET',
          Uri.parse('http://localhost/api/books/${createdBook.id}/cover'),
          headers: {'x-test-user-id': tenantBId},
        ),
      );
      expect(forbiddenCover.statusCode, equals(404));

      // 3. PATCH /api/books/<id> updates totalPages to match physical edition
      final patchRes = await handler(
        Request(
          'PATCH',
          Uri.parse('http://localhost/api/books/${createdBook.id}'),
          headers: {
            'content-type': 'application/json',
            'x-test-user-id': tenantAId,
          },
          body: jsonEncode({'totalPages': 688, 'status': 'reading'}),
        ),
      );
      expect(patchRes.statusCode, equals(200));
      final patchedBook = Book.fromJson(
        (jsonDecode(await patchRes.readAsString())
                as Map<String, dynamic>)['book']
            as Map<String, dynamic>,
      );
      expect(patchedBook.totalPages, equals(688));
      expect(patchedBook.status, equals(ReadingStatus.reading));

      // 4. ISBN lookup reports existingShelfBook for Tenant A, but null for Tenant B
      final isbnARes = await handler(
        Request(
          'GET',
          Uri.parse('http://localhost/api/discovery/isbn/978-0-441-17271-9'),
          headers: {'x-test-user-id': tenantAId},
        ),
      );
      final isbnAJson =
          jsonDecode(await isbnARes.readAsString()) as Map<String, dynamic>;
      expect(isbnAJson['result'], isNotNull);
      expect(isbnAJson['existingShelfBook'], isNotNull);

      final isbnBRes = await handler(
        Request(
          'GET',
          Uri.parse('http://localhost/api/discovery/isbn/978-0-441-17271-9'),
          headers: {'x-test-user-id': tenantBId},
        ),
      );
      final isbnBJson =
          jsonDecode(await isbnBRes.readAsString()) as Map<String, dynamic>;
      expect(isbnBJson['result'], isNotNull);
      expect(isbnBJson['existingShelfBook'], isNull);

      // 5. Shelf search `?q=Herbert` finds Dune for Tenant A
      final searchRes = await handler(
        Request(
          'GET',
          Uri.parse('http://localhost/api/books?q=Herbert'),
          headers: {'x-test-user-id': tenantAId},
        ),
      );
      final searchJson =
          jsonDecode(await searchRes.readAsString()) as Map<String, dynamic>;
      expect(searchJson['books'] as List<dynamic>, hasLength(1));
    });
  });
}
