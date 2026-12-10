import 'dart:convert';

import 'package:book_buddy_server/book_buddy_server.dart';
import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:postgres/postgres.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

void main() {
  late ServerConfig config;
  late AppDatabase db;
  late Handler handler;
  late UserRepository userRepo;

  const tenantAId = '11111111-1111-4111-8111-111111111111';
  const tenantBId = '22222222-2222-4222-8222-222222222222';

  setUpAll(() async {
    config = ServerConfig.fromEnvironment(allowTestTenantHeader: true);
    db = AppDatabase.open(config);

    final runner = MigrationRunner(
      database: db,
      migrationsDir: 'migrations',
    );
    await runner.runPendingMigrations();

    userRepo = UserRepository(db);
    await userRepo.upsertUser(
      id: tenantAId,
      displayName: 'Alice Reader',
      email: 'alice@example.test',
      tier: SubscriptionTier.pro,
    );
    await userRepo.upsertUser(
      id: tenantBId,
      displayName: 'Bob Reader',
      email: 'bob@example.test',
      tier: SubscriptionTier.free,
    );

    handler = ApiRouter(config: config, database: db).buildHandler();
  });

  setUp(() async {
    await db.pool.execute(
      Sql.named('''
        DELETE FROM books
        WHERE user_id IN (@a::uuid, @b::uuid)
      '''),
      parameters: {'a': tenantAId, 'b': tenantBId},
    );
  });

  tearDownAll(() async {
    await db.pool.execute(
      Sql.named('''
        DELETE FROM users
        WHERE id IN (@a::uuid, @b::uuid)
      '''),
      parameters: {'a': tenantAId, 'b': tenantBId},
    );
    await db.close();
  });

  Future<({int status, Map<String, dynamic> json})> sendJson(
    String method,
    String path, {
    String? tenantId,
    Map<String, dynamic>? body,
  }) async {
    final headers = <String, String>{
      'content-type': 'application/json',
      'x-test-user-id': ?tenantId,
    };
    final req = Request(
      method,
      Uri.parse('http://localhost$path'),
      headers: headers,
      body: body != null ? jsonEncode(body) : null,
    );
    final res = await handler(req);
    final decoded = jsonDecode(await res.readAsString()) as Map<String, dynamic>;
    return (status: res.statusCode, json: decoded);
  }

  test('GET /health confirms Postgres connection and pgvector extension', () async {
    final res = await sendJson('GET', '/health');
    expect(res.status, equals(200));
    expect(res.json['status'], equals('ok'));
    expect(res.json['pgvectorEnabled'], isTrue);
  });

  test('GET /api/me defaults to seeded personal owner when no header sent', () async {
    final res = await sendJson('GET', '/api/me');
    expect(res.status, equals(200));
    final user = UserAccount.fromJson(res.json['user'] as Map<String, dynamic>);
    expect(user.id, equals(UserAccount.localOwnerId));
    expect(user.subscriptionTier, equals(SubscriptionTier.owner));
  });

  test('enforces strict multi-tenant isolation and atomic current-bookmark history', () async {
    // 1. Tenant A adds a book
    final createRes = await sendJson(
      'POST',
      '/api/books',
      tenantId: tenantAId,
      body: {
        'title': 'Thinking in Systems',
        'authors': ['Donella H. Meadows'],
        'isbn13': '978-1-60358-055-7',
        'totalPages': 240,
        'medium': 'physical',
      },
    );
    expect(createRes.status, equals(201));
    final bookA = Book.fromJson(createRes.json['book'] as Map<String, dynamic>);
    expect(bookA.userId, equals(tenantAId));
    expect(bookA.isbn13, equals('9781603580557'));

    // 2. Tenant A saves bookmark #1 (page 48), then bookmark #2 (page 96)
    final bm1Res = await sendJson(
      'POST',
      '/api/books/${bookA.id}/bookmarks',
      tenantId: tenantAId,
      body: {'pageNumber': 48, 'note': 'Feedback loops intro'},
    );
    expect(bm1Res.status, equals(201));

    final bm2Res = await sendJson(
      'POST',
      '/api/books/${bookA.id}/bookmarks',
      tenantId: tenantAId,
      body: {'pageNumber': 96, 'note': 'Resilience & hierarchy'},
    );
    expect(bm2Res.status, equals(201));

    // Verify Tenant A sees currentBookmark == page 96 and 2 history items
    final getARes = await sendJson(
      'GET',
      '/api/books/${bookA.id}',
      tenantId: tenantAId,
    );
    expect(getARes.status, equals(200));
    final refreshedBookA = Book.fromJson(
      getARes.json['book'] as Map<String, dynamic>,
    );
    expect(refreshedBookA.status, equals(ReadingStatus.paused));
    expect(refreshedBookA.currentBookmark?.pageNumber, equals(96));
    expect(refreshedBookA.progressFraction, closeTo(96 / 240, 0.0001));

    // Confirm bookmarked-and-shelved book appears under `?status=on_shelf`
    final onShelfRes = await sendJson(
      'GET',
      '/api/books?status=on_shelf',
      tenantId: tenantAId,
    );
    expect(onShelfRes.status, equals(200));
    expect(onShelfRes.json['books'] as List<dynamic>, hasLength(1));

    final historyRes = await sendJson(
      'GET',
      '/api/books/${bookA.id}/bookmarks',
      tenantId: tenantAId,
    );
    final history = (historyRes.json['bookmarks'] as List<dynamic>)
        .map((e) => Bookmark.fromJson(e as Map<String, dynamic>))
        .toList();
    expect(history, hasLength(2));
    final currentBm = history.where((b) => b.isCurrent).single;
    expect(currentBm.pageNumber, equals(96));

    // Tenant B cannot delete Tenant A's bookmark
    final deleteBmByB = await sendJson(
      'DELETE',
      '/api/books/${bookA.id}/bookmarks/${currentBm.id}',
      tenantId: tenantBId,
    );
    expect(deleteBmByB.status, equals(404));

    // Tenant A undoes/deletes bookmark #2 (page 96) -> bookmark #1 (page 48) becomes current again
    final undoBmRes = await sendJson(
      'DELETE',
      '/api/books/${bookA.id}/bookmarks/${currentBm.id}',
      tenantId: tenantAId,
    );
    expect(undoBmRes.status, equals(200));

    final afterUndoBook = Book.fromJson(
      (await sendJson('GET', '/api/books/${bookA.id}', tenantId: tenantAId))
              .json['book']
          as Map<String, dynamic>,
    );
    expect(afterUndoBook.currentBookmark?.pageNumber, equals(48));

    // 3. Tenant B cannot list, read, bookmark, or delete Tenant A's book
    final listBRes = await sendJson('GET', '/api/books', tenantId: tenantBId);
    expect(listBRes.status, equals(200));
    expect(listBRes.json['books'] as List<dynamic>, isEmpty);

    final getBRes = await sendJson(
      'GET',
      '/api/books/${bookA.id}',
      tenantId: tenantBId,
    );
    expect(getBRes.status, equals(404));

    final hijackBmRes = await sendJson(
      'POST',
      '/api/books/${bookA.id}/bookmarks',
      tenantId: tenantBId,
      body: {'pageNumber': 200},
    );
    expect(hijackBmRes.status, equals(404));

    final deleteBRes = await sendJson(
      'DELETE',
      '/api/books/${bookA.id}',
      tenantId: tenantBId,
    );
    expect(deleteBRes.status, equals(404));
  });

  test('TenantStorage namespaces directories by userId and rejects traversal', () {
    const storage = TenantStorage('/tmp/book_buddy_storage');
    const tenant = TenantContext(userId: tenantAId);
    final dir = storage.bookDirectory(tenant, 'book-123');
    expect(
      dir.path,
      equals('/tmp/book_buddy_storage/users/$tenantAId/books/book-123'),
    );
    expect(
      () => storage.bookDirectory(tenant, '../escape'),
      throwsArgumentError,
    );
  });
}
