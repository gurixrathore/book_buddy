import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';

import '../auth/auth_middleware.dart';
import '../auth/tenant_context.dart';
import '../auth/tenant_storage.dart';
import '../config/server_config.dart';
import '../db/annotation_repository.dart';
import '../db/book_repository.dart';
import '../db/bookmark_repository.dart';
import '../services/alignment/bookmark_position_resolver.dart';
import '../db/database.dart';
import '../db/user_repository.dart';
import '../db/virtual_copy_repository.dart';
import '../services/ai/ai_provider.dart';
import '../services/ai/ai_service.dart';
import '../services/ai/api_key_cipher.dart';
import '../services/ai/gemini_ai_provider.dart';
import '../services/ai/glossary_service.dart';
import '../services/ai/summary_service.dart';
import '../services/discovery/book_discovery_service.dart';
import '../services/trivia/trivia_service.dart';
import '../services/discovery/gutendex_service.dart';
import '../services/parsers/parsed_book_models.dart';
import '../services/parsers/virtual_book_parser.dart';
import '../services/search/idea_index_service.dart';
import '../services/search/idea_search_service.dart';
import '../services/storage/chapter_image_service.dart';
import '../services/storage/cover_cache_service.dart';

class ApiRouter {
  ApiRouter({
    required this.config,
    required this.database,
    BookDiscoveryService? discoveryService,
    CoverCacheService? coverCacheService,
    GutendexService? gutendexService,
    http.Client? downloadClient,
    Map<String, AiProvider>? aiProviders,
    Map<String, EmbeddingProvider>? embeddingProviders,
    int? summarySinglePassChars,
    int? triviaMinChars,
  }) : users = UserRepository(database),
       books = BookRepository(database),
       bookmarks = BookmarkRepository(database),
       virtualCopies = VirtualCopyRepository(database),
       annotations = AnnotationRepository(
         database,
         VirtualCopyRepository(database),
         BookRepository(database),
       ),
       storage = TenantStorage(config.storageDir),
       gutendex = gutendexService ?? GutendexService(),
       _downloadClient = downloadClient ?? http.Client(),
       discovery =
           discoveryService ??
           BookDiscoveryService(googleBooksApiKey: config.googleBooksApiKey),
       coverCache =
           coverCacheService ??
           CoverCacheService(storage: TenantStorage(config.storageDir)),
       chapterImages = ChapterImageService() {
    final providers = aiProviders ?? {'gemini': GeminiAiProvider()};
    ai = AiService(
      database: database,
      providers: providers,
      // By default the text providers that can also embed (Gemini does);
      // test fakes that can't leave idea search to keywords.
      embeddingProviders:
          embeddingProviders ??
          {
            for (final MapEntry(:key, :value) in providers.entries)
              if (value is EmbeddingProvider) key: value as EmbeddingProvider,
          },
      cipher: () => ApiKeyCipher.load(
        storageDir: config.storageDir,
        base64Secret: config.secretKey,
      ),
      serverGeminiKey: config.geminiApiKey,
    );
    ideaIndex = IdeaIndexService(database: database, ai: ai);
    ideaSearch = IdeaSearchService(
      database: database,
      ai: ai,
      index: ideaIndex,
      books: books,
    );
    summaries = SummaryService(
      database: database,
      ai: ai,
      books: books,
      bookmarks: bookmarks,
      virtualCopies: virtualCopies,
      annotations: annotations,
      maxSinglePassChars: summarySinglePassChars ?? 400000,
    );
    trivia = TriviaService(
      database: database,
      ai: ai,
      summaries: summaries,
      books: books,
      annotations: annotations,
      minChars: triviaMinChars ?? 600,
    );
    glossary = GlossaryService(
      database: database,
      ai: ai,
      books: books,
      annotations: annotations,
      summaries: summaries,
    );
  }

  final ServerConfig config;
  final AppDatabase database;
  final UserRepository users;
  final BookRepository books;
  final BookmarkRepository bookmarks;
  final VirtualCopyRepository virtualCopies;
  final AnnotationRepository annotations;
  final TenantStorage storage;
  final BookDiscoveryService discovery;
  final CoverCacheService coverCache;
  final ChapterImageService chapterImages;
  final GutendexService gutendex;
  final http.Client _downloadClient;
  late final AiService ai;
  late final SummaryService summaries;
  late final TriviaService trivia;
  late final GlossaryService glossary;
  late final IdeaIndexService ideaIndex;
  late final IdeaSearchService ideaSearch;

  static const int _maxVirtualCopyBytes = 80 * 1024 * 1024; // 80 MB

  static final RegExp _uuidPattern = RegExp(
    r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
  );

  Handler buildHandler() {
    final publicRouter = Router()..get('/health', _handleHealth);

    final authedRouter = Router()
      ..get('/api/me', _handleGetMe)
      ..get('/api/discovery/search', _handleDiscoverySearch)
      ..get('/api/discovery/isbn/<isbn>', _handleDiscoveryIsbn)
      ..get('/api/books', _handleListBooks)
      ..post('/api/books', _handleCreateBook)
      ..get('/api/books/<bookId>', _handleGetBook)
      ..patch('/api/books/<bookId>', _handleUpdateBook)
      ..delete('/api/books/<bookId>', _handleDeleteBook)
      ..get('/api/books/<bookId>/cover', _handleGetBookCover)
      ..get('/api/books/<bookId>/bookmarks', _handleListBookmarks)
      ..post('/api/books/<bookId>/bookmarks', _handleSaveBookmark)
      ..delete(
        '/api/books/<bookId>/bookmarks/<bookmarkId>',
        _handleDeleteBookmark,
      )
      ..get('/api/books/<bookId>/free-ebooks', _handleFreeEbooks)
      ..get('/api/books/<bookId>/virtual-copy', _handleGetVirtualCopy)
      ..get('/api/books/<bookId>/virtual-copy/file', _handleGetVirtualCopyFile)
      ..post('/api/books/<bookId>/virtual-copy/url', _handleLinkVirtualUrl)
      ..post(
        '/api/books/<bookId>/virtual-copy/upload',
        _handleUploadVirtualCopy,
      )
      ..delete('/api/books/<bookId>/virtual-copy', _handleDeleteVirtualCopy)
      ..post('/api/books/<bookId>/virtual-copy/calibrate', _handleCalibratePdf)
      ..post('/api/books/<bookId>/alignment/nudge', _handleNudgeAlignment)
      ..get(
        '/api/books/<bookId>/chapters/<chapterIndex>',
        _handleGetChapterSlice,
      )
      ..get(
        '/api/books/<bookId>/chapters/<chapterIndex>/images/<imageIndex>',
        _handleGetChapterImage,
      )
      ..get('/api/books/<bookId>/annotations', _handleListAnnotations)
      ..post('/api/books/<bookId>/annotations', _handleCreateAnnotation)
      ..patch(
        '/api/books/<bookId>/annotations/<annotationId>',
        _handleUpdateAnnotation,
      )
      ..delete(
        '/api/books/<bookId>/annotations/<annotationId>',
        _handleDeleteAnnotation,
      )
      ..get('/api/annotations/search', _handleSearchAnnotations)
      ..get('/api/search/ideas', _handleIdeaSearch)
      ..get('/api/search/ideas/status', _handleIdeaIndexStatus)
      ..get('/api/books/<bookId>/references', _handleListBookReferences)
      ..get('/api/books/<bookId>/backlinks', _handleBacklinks)
      ..post('/api/references', _handleCreateReference)
      ..delete('/api/references/<referenceId>', _handleDeleteReference)
      ..post('/api/references/<referenceId>/promote', _handlePromoteReference)
      ..get('/api/settings/ai', _handleGetAiSettings)
      ..put('/api/settings/ai', _handleUpdateAiSettings)
      ..post('/api/settings/ai/test', _handleTestAi)
      ..get('/api/books/<bookId>/summaries', _handleListSummaries)
      ..post('/api/books/<bookId>/summaries', _handleGenerateSummary)
      ..get('/api/books/<bookId>/glossary', _handleListGlossary)
      ..post('/api/books/<bookId>/glossary', _handleLookupGlossary)
      ..get('/api/books/<bookId>/trivia', _handleTriviaHistory)
      ..post('/api/books/<bookId>/trivia', _handleGenerateTrivia)
      ..get('/api/trivia/<sessionId>', _handleGetTrivia)
      ..post('/api/trivia/<sessionId>/answers', _handleAnswerTrivia);

    final authedPipeline = const Pipeline()
        .addMiddleware(
          createAuthMiddleware(
            allowTestTenantHeader: config.allowTestTenantHeader,
          ),
        )
        .addMiddleware(_reindexAfterChanges())
        .addHandler(authedRouter.call);

    final cascade = Cascade().add(publicRouter.call).add(authedPipeline);

    return const Pipeline()
        .addMiddleware(logRequests())
        .addMiddleware(_corsMiddleware())
        .addMiddleware(_errorHandlingMiddleware())
        .addHandler(cascade.handler);
  }

  Future<Response> _handleHealth(Request request) async {
    final health = await database.checkHealth();
    return _jsonOk({
      'status': 'ok',
      'database': health.dbOk ? 'connected' : 'unreachable',
      'pgvectorEnabled': health.pgvectorEnabled,
    });
  }

  Future<Response> _handleGetMe(Request request) async {
    final tenant = TenantContext.of(request);
    final account = await users.getCurrentUser(tenant);
    if (account == null) {
      return _jsonError(404, 'Tenant user not found');
    }
    return _jsonOk({'user': account.toJson()});
  }

  Future<Response> _handleDiscoverySearch(Request request) async {
    final query = request.url.queryParameters['q']?.trim() ?? '';
    if (query.isEmpty) {
      return _jsonOk({'results': const []});
    }
    final results = await discovery.searchBooks(query);
    return _jsonOk({'results': results.map((r) => r.toJson()).toList()});
  }

  Future<Response> _handleDiscoveryIsbn(Request request, String rawIsbn) async {
    final tenant = TenantContext.of(request);
    final clean = IsbnUtils.normalize(Uri.decodeComponent(rawIsbn));
    if (clean.isEmpty) {
      return _jsonError(400, 'ISBN is required');
    }

    final existingOnShelf = await books.findByIsbn(tenant, clean);
    final discovered = await discovery.lookupByIsbn(clean);

    return _jsonOk({
      'isbn': clean,
      'result': discovered?.toJson(),
      'existingShelfBook': existingOnShelf?.toJson(),
    });
  }

  Future<Response> _handleListBooks(Request request) async {
    final tenant = TenantContext.of(request);
    final statusParam = request.url.queryParameters['status'];
    final searchQuery = request.url.queryParameters['q'];
    final onShelfOnly = statusParam == 'on_shelf';
    final status =
        (!onShelfOnly && statusParam != null && statusParam.isNotEmpty)
        ? ReadingStatus.fromWire(statusParam)
        : null;
    final items = await books.listBooks(
      tenant,
      status: status,
      onShelfOnly: onShelfOnly,
      searchQuery: searchQuery,
    );
    return _jsonOk({'books': items.map((b) => b.toJson()).toList()});
  }

  Future<Response> _handleCreateBook(Request request) async {
    final tenant = TenantContext.of(request);
    final payload = await _readJsonBody(request);
    final title = (payload['title'] as String?)?.trim() ?? '';
    if (title.isEmpty) {
      return _jsonError(400, 'Book title is required');
    }
    final createReq = CreateBookRequest.fromJson(payload);
    var created = await books.createBook(tenant, createReq);

    if (created.coverUrl != null && created.coverUrl!.isNotEmpty) {
      final cached = await coverCache.getOrDownloadCover(tenant, created);
      if (cached != null) {
        await books.updateCachedCoverPath(tenant, created.id, cached.file.path);
        created = (await books.getBookById(tenant, created.id)) ?? created;
      }
    }

    return _jsonOk({'book': created.toJson()}, statusCode: 201);
  }

  Future<Response> _handleGetBook(Request request, String bookId) async {
    if (!_isValidUuid(bookId)) {
      return _jsonError(400, 'Invalid book ID');
    }
    final tenant = TenantContext.of(request);
    final book = await books.getBookById(tenant, bookId);
    if (book == null) {
      return _jsonError(404, 'Book not found');
    }
    return _jsonOk({'book': book.toJson()});
  }

  Future<Response> _handleUpdateBook(Request request, String bookId) async {
    if (!_isValidUuid(bookId)) {
      return _jsonError(400, 'Invalid book ID');
    }
    final tenant = TenantContext.of(request);
    final payload = await _readJsonBody(request);
    if (payload['totalPages'] != null &&
        (payload['totalPages'] is! int ||
            (payload['totalPages'] as int) <= 0)) {
      return _jsonError(400, 'totalPages must be a positive integer');
    }
    final updateReq = UpdateBookRequest.fromJson(payload);
    final updated = await books.updateBook(tenant, bookId, updateReq);
    if (updated == null) {
      return _jsonError(404, 'Book not found');
    }
    if (updateReq.totalPages != null && updated.hasVirtualCopy) {
      await virtualCopies.realignCurrentBookmarkIfPresent(tenant, bookId);
    }
    return _jsonOk({'book': updated.toJson()});
  }

  Future<Response> _handleDeleteBook(Request request, String bookId) async {
    if (!_isValidUuid(bookId)) {
      return _jsonError(400, 'Invalid book ID');
    }
    final tenant = TenantContext.of(request);
    final deleted = await books.softDeleteBook(tenant, bookId);
    if (!deleted) {
      return _jsonError(404, 'Book not found');
    }
    return _jsonOk({'deleted': true});
  }

  Future<Response> _handleGetBookCover(Request request, String bookId) async {
    if (!_isValidUuid(bookId)) {
      return _jsonError(400, 'Invalid book ID');
    }
    final tenant = TenantContext.of(request);
    final book = await books.getBookById(tenant, bookId);
    if (book == null) {
      return _jsonError(404, 'Book not found');
    }
    final cached = await coverCache.getOrDownloadCover(tenant, book);
    if (cached == null) {
      return _jsonError(404, 'No cover image available');
    }
    if (book.cachedCoverPath != cached.file.path) {
      await books.updateCachedCoverPath(tenant, book.id, cached.file.path);
    }
    return Response.ok(
      cached.file.openRead(),
      headers: {
        'content-type': cached.contentType,
        'cache-control': 'private, max-age=86400',
      },
    );
  }

  Future<Response> _handleListBookmarks(Request request, String bookId) async {
    if (!_isValidUuid(bookId)) {
      return _jsonError(400, 'Invalid book ID');
    }
    final tenant = TenantContext.of(request);
    final book = await books.getBookById(tenant, bookId);
    if (book == null) {
      return _jsonError(404, 'Book not found');
    }
    final items = await bookmarks.listBookmarks(tenant, bookId);
    return _jsonOk({'bookmarks': items.map((bm) => bm.toJson()).toList()});
  }

  Future<Response> _handleSaveBookmark(Request request, String bookId) async {
    if (!_isValidUuid(bookId)) {
      return _jsonError(400, 'Invalid book ID');
    }
    final tenant = TenantContext.of(request);
    final payload = await _readJsonBody(request);
    if (payload['pageNumber'] is! int || (payload['pageNumber'] as int) < 0) {
      return _jsonError(400, 'pageNumber must be a non-negative integer');
    }
    var createReq = CreateBookmarkRequest.fromJson(payload);
    final charOffset = createReq.charOffset;
    if (charOffset != null) {
      // Saved from a reader view: anchor on the words just before the spot,
      // so it resolves there exactly, also after later re-alignments.
      final chapters = await virtualCopies.getChaptersWithText(tenant, bookId);
      final text = chapters.map((c) => c.extractedText ?? '').join();
      if (text.isNotEmpty) {
        createReq = createReq.withAnchorSnippet(
          BookmarkPositionResolver.anchorBefore(text, charOffset) ??
              createReq.anchorSnippet,
        );
      }
    }
    final saved = await bookmarks.saveBookmark(tenant, bookId, createReq);
    if (saved == null) {
      return _jsonError(404, 'Book not found');
    }

    // Spoiler-safe alignment against a linked virtual copy (if any)
    final alignment = await virtualCopies.realignCurrentBookmarkIfPresent(
      tenant,
      bookId,
    );
    var result = saved;
    if (alignment != null) {
      final history = await bookmarks.listBookmarks(tenant, bookId);
      result = history.firstWhere((b) => b.id == saved.id, orElse: () => saved);
    }
    return _jsonOk({
      'bookmark': result.toJson(),
      'alignment': alignment?.toJson(),
    }, statusCode: 201);
  }

  Future<Response> _handleDeleteBookmark(
    Request request,
    String bookId,
    String bookmarkId,
  ) async {
    if (!_isValidUuid(bookId) || !_isValidUuid(bookmarkId)) {
      return _jsonError(400, 'Invalid ID');
    }
    final tenant = TenantContext.of(request);
    final deleted = await bookmarks.deleteBookmark(tenant, bookId, bookmarkId);
    if (!deleted) {
      return _jsonError(404, 'Bookmark not found');
    }
    return _jsonOk({'deleted': true});
  }

  // ---------------------------------------------------------------------------
  // Virtual copies (Milestone 4)
  // ---------------------------------------------------------------------------

  Future<Response> _handleFreeEbooks(Request request, String bookId) async {
    if (!_isValidUuid(bookId)) return _jsonError(400, 'Invalid book ID');
    final tenant = TenantContext.of(request);
    final book = await books.getBookById(tenant, bookId);
    if (book == null) return _jsonError(404, 'Book not found');

    final List<FreeEbookCandidate> candidates;
    try {
      candidates = await gutendex.searchFreeEbooks(
        title: book.title,
        author: book.authors.isNotEmpty ? book.authors.first : null,
      );
    } on GutendexUnavailableException catch (e) {
      return _jsonError(503, e.message);
    }
    return _jsonOk({'candidates': candidates.map((c) => c.toJson()).toList()});
  }

  Future<Response> _handleGetVirtualCopy(Request request, String bookId) async {
    if (!_isValidUuid(bookId)) return _jsonError(400, 'Invalid book ID');
    final tenant = TenantContext.of(request);
    final overview = await virtualCopies.getOverview(tenant, bookId);
    if (overview == null) return _jsonError(404, 'No virtual copy linked');
    return _jsonOk({'overview': overview.toJson()});
  }

  /// The book file itself, for reading it in its original layout.
  Future<Response> _handleGetVirtualCopyFile(
    Request request,
    String bookId,
  ) async {
    if (!_isValidUuid(bookId)) return _jsonError(400, 'Invalid book ID');
    final overview = await virtualCopies.getOverview(
      TenantContext.of(request),
      bookId,
    );
    final path = overview?.virtualCopy.storedFilePath;
    if (overview == null || path == null) {
      return _jsonError(404, 'No virtual copy linked');
    }
    final file = File(path);
    if (!await file.exists()) return _jsonError(404, 'Book file is missing');
    return Response.ok(
      file.openRead(),
      headers: {
        'content-type': switch (overview.virtualCopy.format) {
          VirtualCopyFormat.pdf => 'application/pdf',
          VirtualCopyFormat.epub => 'application/epub+zip',
          VirtualCopyFormat.html => 'text/html; charset=utf-8',
          VirtualCopyFormat.txt => 'text/plain; charset=utf-8',
        },
        'content-length': '${await file.length()}',
        'cache-control': 'private, no-cache',
      },
    );
  }

  Future<Response> _handleLinkVirtualUrl(Request request, String bookId) async {
    if (!_isValidUuid(bookId)) return _jsonError(400, 'Invalid book ID');
    final tenant = TenantContext.of(request);
    final payload = await _readJsonBody(request);
    final rawUrl = (payload['url'] as String?)?.trim() ?? '';
    final uri = Uri.tryParse(rawUrl);
    if (uri == null ||
        (uri.scheme != 'https' && uri.scheme != 'http') ||
        uri.host.isEmpty) {
      return _jsonError(400, 'A valid http(s) URL is required');
    }
    final sourceType = VirtualCopySourceType.fromWire(
      payload['sourceType'] as String? ?? 'url',
    );

    final book = await books.getBookById(tenant, bookId);
    if (book == null) return _jsonError(404, 'Book not found');

    final http.Response res;
    try {
      res = await _downloadClient
          .get(uri, headers: const {'User-Agent': 'BookBuddy/0.1'})
          .timeout(const Duration(seconds: 60));
    } catch (e) {
      return _jsonError(502, 'Could not download virtual copy: $e');
    }
    if (res.statusCode != 200) {
      return _jsonError(
        502,
        'Download failed with HTTP ${res.statusCode} for $rawUrl',
      );
    }
    if (res.bodyBytes.length > _maxVirtualCopyBytes) {
      return _jsonError(413, 'Virtual copy exceeds the 80 MB size limit');
    }

    return _ingestVirtualCopy(
      tenant: tenant,
      bookId: bookId,
      bytes: res.bodyBytes,
      fileNameOrUrl: rawUrl,
      contentType: res.headers['content-type'],
      sourceType: sourceType,
      originUri: rawUrl,
    );
  }

  /// Accepts the raw file bytes as the request body (no multipart parsing),
  /// with `?fileName=` used for format detection.
  Future<Response> _handleUploadVirtualCopy(
    Request request,
    String bookId,
  ) async {
    if (!_isValidUuid(bookId)) return _jsonError(400, 'Invalid book ID');
    final tenant = TenantContext.of(request);
    final book = await books.getBookById(tenant, bookId);
    if (book == null) return _jsonError(404, 'Book not found');

    final fileName = request.url.queryParameters['fileName'] ?? 'upload';
    final bytes = <int>[];
    await for (final chunk in request.read()) {
      bytes.addAll(chunk);
      if (bytes.length > _maxVirtualCopyBytes) {
        return _jsonError(413, 'Virtual copy exceeds the 80 MB size limit');
      }
    }
    if (bytes.isEmpty) return _jsonError(400, 'Uploaded file is empty');

    return _ingestVirtualCopy(
      tenant: tenant,
      bookId: bookId,
      bytes: bytes,
      fileNameOrUrl: fileName,
      contentType: request.headers['content-type'],
      sourceType: VirtualCopySourceType.localUpload,
      originUri: fileName,
    );
  }

  Future<Response> _ingestVirtualCopy({
    required TenantContext tenant,
    required String bookId,
    required List<int> bytes,
    required String fileNameOrUrl,
    required VirtualCopySourceType sourceType,
    String? contentType,
    String? originUri,
  }) async {
    final format = VirtualBookParser.detectFormat(
      bytes: bytes,
      fileNameOrUrl: fileNameOrUrl,
      contentType: contentType,
    );

    final ParsedVirtualBook parsed;
    try {
      parsed = await VirtualBookParser.parse(bytes: bytes, format: format);
    } on FormatException catch (e) {
      return _jsonError(422, e.message);
    } catch (e) {
      return _jsonError(
        422,
        'Could not read this ${format.wireValue.toUpperCase()} file: it may be '
        'corrupt, DRM-protected, or not a supported format.',
      );
    }

    final bookDir = storage.bookDirectory(tenant, bookId);
    await bookDir.create(recursive: true);
    final storedFile = File(
      p.join(bookDir.path, 'virtual_copy.${format.wireValue}'),
    );
    await storedFile.writeAsBytes(bytes, flush: true);

    final overview = await virtualCopies.saveParsedVirtualCopy(
      tenant,
      bookId: bookId,
      sourceType: sourceType,
      format: format,
      storedFilePath: storedFile.path,
      parsedBook: parsed,
      originUri: originUri,
    );
    if (overview == null) return _jsonError(404, 'Book not found');
    // Place highlights typed from the physical book into the new text.
    await annotations.reanchorBook(tenant, bookId);
    return _jsonOk({'overview': overview.toJson()}, statusCode: 201);
  }

  Future<Response> _handleDeleteVirtualCopy(
    Request request,
    String bookId,
  ) async {
    if (!_isValidUuid(bookId)) return _jsonError(400, 'Invalid book ID');
    final tenant = TenantContext.of(request);
    final deleted = await virtualCopies.deleteVirtualCopy(tenant, bookId);
    if (!deleted) return _jsonError(404, 'No virtual copy linked');
    await annotations.clearAnchors(tenant, bookId);
    return _jsonOk({'deleted': true});
  }

  Future<Response> _handleCalibratePdf(Request request, String bookId) async {
    if (!_isValidUuid(bookId)) return _jsonError(400, 'Invalid book ID');
    final tenant = TenantContext.of(request);
    final payload = await _readJsonBody(request);
    final offset = payload['pdfPageOffset'];
    if (offset is! int || offset < -500 || offset > 500) {
      return _jsonError(400, 'pdfPageOffset must be an integer in [-500, 500]');
    }
    final overview = await virtualCopies.calibratePdfPageOffset(
      tenant,
      bookId,
      offset,
    );
    if (overview == null) return _jsonError(404, 'No virtual copy linked');
    return _jsonOk({'overview': overview.toJson()});
  }

  Future<Response> _handleNudgeAlignment(Request request, String bookId) async {
    if (!_isValidUuid(bookId)) return _jsonError(400, 'Invalid book ID');
    final tenant = TenantContext.of(request);
    final payload = await _readJsonBody(request);
    final direction = payload['direction'];
    if (direction != -1 && direction != 1) {
      return _jsonError(400, 'direction must be -1 or 1');
    }
    final preview = await virtualCopies.nudgeCurrentBookmark(
      tenant,
      bookId,
      direction as int,
    );
    if (preview == null) {
      return _jsonError(404, 'No current bookmark or virtual copy to align');
    }
    return _jsonOk({'alignment': preview.toJson()});
  }

  Future<Response> _handleGetChapterSlice(
    Request request,
    String bookId,
    String chapterIndexRaw,
  ) async {
    if (!_isValidUuid(bookId)) return _jsonError(400, 'Invalid book ID');
    final chapterIndex = int.tryParse(chapterIndexRaw);
    if (chapterIndex == null || chapterIndex < 0) {
      return _jsonError(400, 'Invalid chapter index');
    }
    final tenant = TenantContext.of(request);
    // Spoiler-safe by default; reader must explicitly opt in to read ahead.
    final readAhead = request.url.queryParameters['readAhead'] == 'true';
    final slice = await virtualCopies.getChapterSlice(
      tenant,
      bookId,
      chapterIndex,
      spoilerSafe: !readAhead,
    );
    if (slice == null) return _jsonError(404, 'Chapter not found');
    return _jsonOk({'chapter': slice.toJson()});
  }

  Future<Response> _handleGetChapterImage(
    Request request,
    String bookId,
    String chapterIndexRaw,
    String imageIndexRaw,
  ) async {
    if (!_isValidUuid(bookId)) return _jsonError(400, 'Invalid book ID');
    final chapterIndex = int.tryParse(chapterIndexRaw);
    final imageIndex = int.tryParse(imageIndexRaw);
    if (chapterIndex == null || imageIndex == null) {
      return _jsonError(400, 'Invalid chapter or image index');
    }
    final found = await virtualCopies.getChapterImage(
      TenantContext.of(request),
      bookId,
      chapterIndex,
      imageIndex,
    );
    final bookFile = found?.storedFilePath;
    if (found == null || bookFile == null) {
      return _jsonError(404, 'Image not found');
    }
    try {
      final made = await chapterImages.imageFile(bookFile, found.image);
      if (made == null) return _jsonError(404, 'Image not found');
      return Response.ok(
        made.file.openRead(),
        headers: {
          'content-type': made.contentType,
          'cache-control': 'private, max-age=604800',
        },
      );
    } on Exception catch (e) {
      stderr.writeln('Chapter image $bookId/$chapterIndex/$imageIndex: $e');
      return _jsonError(500, 'Could not make this image');
    }
  }

  // ---------------------------------------------------------------------------
  // Annotations, references & backlinks
  // ---------------------------------------------------------------------------

  Future<Response> _handleListAnnotations(
    Request request,
    String bookId,
  ) async {
    if (!_isValidUuid(bookId)) return _jsonError(400, 'Invalid book ID');
    final params = request.url.queryParameters;
    final items = await annotations.listForBook(
      TenantContext.of(request),
      bookId,
      query: params['q'],
      tag: params['tag'],
      color: HighlightColor.fromWire(params['color']),
    );
    if (items == null) return _jsonError(404, 'Book not found');
    return _jsonOk({'annotations': items.map((a) => a.toJson()).toList()});
  }

  Future<Response> _handleCreateAnnotation(
    Request request,
    String bookId,
  ) async {
    if (!_isValidUuid(bookId)) return _jsonError(400, 'Invalid book ID');
    final payload = await _readJsonBody(request);
    final parentId = payload['parentAnnotationId'] as String?;
    if (parentId != null && !_isValidUuid(parentId)) {
      return _jsonError(400, 'Invalid parent annotation ID');
    }
    return _annotationGuard(() async {
      final created = await annotations.create(
        TenantContext.of(request),
        bookId,
        CreateAnnotationRequest.fromJson(payload),
      );
      if (created == null) return _jsonError(404, 'Book not found');
      return _jsonOk({'annotation': created.toJson()}, statusCode: 201);
    });
  }

  Future<Response> _handleUpdateAnnotation(
    Request request,
    String bookId,
    String annotationId,
  ) async {
    if (!_isValidUuid(bookId) || !_isValidUuid(annotationId)) {
      return _jsonError(400, 'Invalid ID');
    }
    final payload = await _readJsonBody(request);
    return _annotationGuard(() async {
      final updated = await annotations.update(
        TenantContext.of(request),
        bookId,
        annotationId,
        payload,
      );
      if (updated == null) return _jsonError(404, 'Annotation not found');
      return _jsonOk({'annotation': updated.toJson()});
    });
  }

  Future<Response> _handleDeleteAnnotation(
    Request request,
    String bookId,
    String annotationId,
  ) async {
    if (!_isValidUuid(bookId) || !_isValidUuid(annotationId)) {
      return _jsonError(400, 'Invalid ID');
    }
    final ok = await annotations.delete(
      TenantContext.of(request),
      bookId,
      annotationId,
    );
    if (!ok) return _jsonError(404, 'Annotation not found');
    return _jsonOk({'deleted': true});
  }

  Future<Response> _handleSearchAnnotations(Request request) async {
    final params = request.url.queryParameters;
    final q = params['q']?.trim() ?? '';
    final tag = params['tag']?.trim() ?? '';
    final color = HighlightColor.fromWire(params['color']);
    if (q.isEmpty && tag.isEmpty && color == null) {
      return _jsonOk({'results': const []});
    }
    final hits = await annotations.search(
      TenantContext.of(request),
      query: q,
      tag: tag.isEmpty ? null : tag,
      color: color,
    );
    return _jsonOk({'results': hits.map((h) => h.toJson()).toList()});
  }

  /// `GET /api/search/ideas?q=...&includeUnread=true`
  Future<Response> _handleIdeaSearch(Request request) async {
    final params = request.url.queryParameters;
    final q = params['q']?.trim() ?? '';
    if (q.isEmpty) return _jsonError(400, 'Describe the idea to look for');
    if (q.length > 500) {
      return _jsonError(400, 'Keep the idea under 500 characters');
    }
    final result = await ideaSearch.search(
      TenantContext.of(request),
      q,
      includeUnread: params['includeUnread'] == 'true',
    );
    return _jsonOk({'search': result.toJson()});
  }

  /// How far the shelf's idea index has got; starts indexing anything new
  /// for a reader who has searched by idea.
  Future<Response> _handleIdeaIndexStatus(Request request) async {
    final tenant = TenantContext.of(request);
    await ideaIndex.refresh(tenant);
    var status = await ideaIndex.status(tenant);
    if (!status.complete && !status.indexing) {
      await ideaIndex.scheduleIfOptedIn(tenant);
      status = await ideaIndex.status(tenant);
    }
    return _jsonOk({'status': status.toJson()});
  }

  /// After a successful change to books, virtual copies or notes, brings
  /// the reader's idea index up to date in the background, if they have
  /// searched by idea.
  Middleware _reindexAfterChanges() {
    return (Handler inner) {
      return (Request request) async {
        final response = await inner(request);
        if (request.method != 'GET' &&
            response.statusCode < 300 &&
            (request.url.path.startsWith('api/books') ||
                request.url.path.startsWith('api/annotations'))) {
          final tenant = TenantContext.of(request);
          unawaited(
            ideaIndex.scheduleIfOptedIn(tenant).catchError((Object e) {
              stderr.writeln('Idea index check for ${tenant.userId}: $e');
            }),
          );
        }
        return response;
      };
    };
  }

  Future<Response> _handleListBookReferences(
    Request request,
    String bookId,
  ) async {
    if (!_isValidUuid(bookId)) return _jsonError(400, 'Invalid book ID');
    final refs = await annotations.listBookReferences(
      TenantContext.of(request),
      bookId,
    );
    if (refs == null) return _jsonError(404, 'Book not found');
    return _jsonOk({'references': refs.map((r) => r.toJson()).toList()});
  }

  Future<Response> _handleBacklinks(Request request, String bookId) async {
    if (!_isValidUuid(bookId)) return _jsonError(400, 'Invalid book ID');
    final links = await annotations.backlinks(
      TenantContext.of(request),
      bookId,
    );
    if (links == null) return _jsonError(404, 'Book not found');
    return _jsonOk({'backlinks': links.map((b) => b.toJson()).toList()});
  }

  Future<Response> _handleCreateReference(Request request) async {
    final payload = await _readJsonBody(request);
    final req = CreateReferenceRequest.fromJson(payload);
    for (final id in [
      req.sourceBookId,
      ?req.sourceAnnotationId,
      ?req.targetBookId,
      ?req.targetAnnotationId,
    ]) {
      if (!_isValidUuid(id)) return _jsonError(400, 'Invalid ID: $id');
    }
    return _annotationGuard(() async {
      final link = await annotations.createReference(
        TenantContext.of(request),
        req,
      );
      return _jsonOk({'reference': link.toJson()}, statusCode: 201);
    });
  }

  Future<Response> _handleDeleteReference(
    Request request,
    String referenceId,
  ) async {
    if (!_isValidUuid(referenceId)) return _jsonError(400, 'Invalid ID');
    final ok = await annotations.deleteReference(
      TenantContext.of(request),
      referenceId,
    );
    if (!ok) return _jsonError(404, 'Reference not found');
    return _jsonOk({'deleted': true});
  }

  Future<Response> _handlePromoteReference(
    Request request,
    String referenceId,
  ) async {
    if (!_isValidUuid(referenceId)) return _jsonError(400, 'Invalid ID');
    final tenant = TenantContext.of(request);
    final ref = await annotations.getReference(tenant, referenceId);
    if (ref == null) return _jsonError(404, 'Reference not found');

    // Fill in cover/page count from the catalog when we can.
    DiscoveredBook? details;
    try {
      if (ref.externalIsbn != null) {
        details = await discovery.lookupByIsbn(ref.externalIsbn!);
      }
    } catch (_) {
      details = null; // Catalog lookup is best-effort.
    }

    return _annotationGuard(() async {
      final result = await annotations.promoteExternalBook(
        tenant,
        referenceId,
        details: details,
      );
      if (result == null) return _jsonError(404, 'Reference not found');
      var book = result.book;
      if (!result.alreadyOnShelf &&
          book.coverUrl != null &&
          book.coverUrl!.isNotEmpty) {
        final cached = await coverCache.getOrDownloadCover(tenant, book);
        if (cached != null) {
          await books.updateCachedCoverPath(tenant, book.id, cached.file.path);
          book = (await books.getBookById(tenant, book.id)) ?? book;
        }
      }
      return _jsonOk({
        'reference': result.link.toJson(),
        'book': book.toJson(),
        'alreadyOnShelf': result.alreadyOnShelf,
      });
    });
  }

  // ---------------------------------------------------------------------------
  // AI settings & summaries
  // ---------------------------------------------------------------------------

  Future<Response> _handleGetAiSettings(Request request) async {
    final settings = await ai.getSettings(TenantContext.of(request));
    return _jsonOk({'settings': settings.toJson()});
  }

  Future<Response> _handleUpdateAiSettings(Request request) async {
    final payload = await _readJsonBody(request);
    final settings = await ai.updateSettings(
      TenantContext.of(request),
      UpdateAiSettingsRequest.fromJson(payload),
    );
    return _jsonOk({'settings': settings.toJson()});
  }

  /// Always 200: the result says whether the AI answered.
  Future<Response> _handleTestAi(Request request) async {
    final tenant = TenantContext.of(request);
    final model = await ai.preferredModel(tenant);
    final watch = Stopwatch()..start();
    try {
      await ai.generate(
        tenant,
        feature: 'summary',
        systemInstruction:
            'You are a connection check. Follow instructions exactly.',
        prompt: 'Reply with the single word: ready',
      );
      return _jsonOk({
        'result': AiConnectionTestResult(
          ok: true,
          message: 'Connected to $model',
          modelId: model,
          latencyMs: watch.elapsedMilliseconds,
        ).toJson(),
      });
    } on AiProviderException catch (e) {
      return _jsonOk({
        'result': AiConnectionTestResult(
          ok: false,
          message: e.message,
          modelId: model,
        ).toJson(),
      });
    }
  }

  Future<Response> _handleListSummaries(Request request, String bookId) async {
    if (!_isValidUuid(bookId)) return _jsonError(400, 'Invalid book ID');
    final items = await summaries.latest(TenantContext.of(request), bookId);
    if (items == null) return _jsonError(404, 'Book not found');
    return _jsonOk({'summaries': items.map((x) => x.toJson()).toList()});
  }

  Future<Response> _handleGenerateSummary(
    Request request,
    String bookId,
  ) async {
    if (!_isValidUuid(bookId)) return _jsonError(400, 'Invalid book ID');
    final payload = await _readJsonBody(request);
    final scopeRaw = payload['scope'] as String?;
    if (!SummaryScope.values.any((v) => v.wireValue == scopeRaw)) {
      return _jsonError(
        400,
        'scope must be one of current_chapter, up_to_bookmark, session_delta',
      );
    }
    try {
      final summary = await summaries.generate(
        TenantContext.of(request),
        bookId,
        SummaryScope.fromWire(scopeRaw),
        refresh: payload['refresh'] == true,
      );
      return _jsonOk({
        'summary': summary.toJson(),
      }, statusCode: summary.fromCache ? 200 : 201);
    } on SummaryUnavailableException catch (e) {
      if (e.code == 'not_found') return _jsonError(404, e.message);
      return _jsonError(409, e.message, code: e.code);
    } on AiProviderException catch (e) {
      return _jsonError(e.httpStatus, e.message, code: 'ai_${e.kind.name}');
    }
  }

  Future<Response> _handleListGlossary(Request request, String bookId) async {
    if (!_isValidUuid(bookId)) return _jsonError(400, 'Invalid book ID');
    final items = await glossary.list(TenantContext.of(request), bookId);
    if (items == null) return _jsonError(404, 'Book not found');
    return _jsonOk({'entries': items.map((x) => x.toJson()).toList()});
  }

  Future<Response> _handleLookupGlossary(Request request, String bookId) async {
    if (!_isValidUuid(bookId)) return _jsonError(400, 'Invalid book ID');
    final payload = await _readJsonBody(request);
    final term = payload['term'];
    if (term is! String || term.trim().isEmpty) {
      return _jsonError(400, 'term must be a non-empty string');
    }
    try {
      final entry = await glossary.lookup(
        TenantContext.of(request),
        bookId,
        term,
        refresh: payload['refresh'] == true,
      );
      return _jsonOk({
        'entry': entry.toJson(),
      }, statusCode: entry.fromCache ? 200 : 201);
    } on SummaryUnavailableException catch (e) {
      if (e.code == 'not_found') return _jsonError(404, e.message);
      if (e.code == 'bad_term') return _jsonError(400, e.message, code: e.code);
      return _jsonError(409, e.message, code: e.code);
    } on AiProviderException catch (e) {
      return _jsonError(e.httpStatus, e.message, code: 'ai_${e.kind.name}');
    }
  }

  // ---------------------------------------------------------------------------
  // Retention trivia
  // ---------------------------------------------------------------------------

  Future<Response> _handleGenerateTrivia(Request request, String bookId) async {
    if (!_isValidUuid(bookId)) return _jsonError(400, 'Invalid book ID');
    final payload = await _readJsonBody(request);
    final modeRaw = payload['mode'] as String?;
    if (!TriviaMode.values.any((m) => m.wireValue == modeRaw)) {
      return _jsonError(400, 'mode must be pre_shelf or pre_resume');
    }
    try {
      final session = await trivia.generate(
        TenantContext.of(request),
        bookId,
        TriviaMode.fromWire(modeRaw),
      );
      return _jsonOk({'session': session.toJson()}, statusCode: 201);
    } on SummaryUnavailableException catch (e) {
      if (e.code == 'not_found') return _jsonError(404, e.message);
      return _jsonError(409, e.message, code: e.code);
    } on AiProviderException catch (e) {
      return _jsonError(e.httpStatus, e.message, code: 'ai_${e.kind.name}');
    }
  }

  Future<Response> _handleTriviaHistory(Request request, String bookId) async {
    if (!_isValidUuid(bookId)) return _jsonError(400, 'Invalid book ID');
    final sessions = await trivia.history(TenantContext.of(request), bookId);
    if (sessions == null) return _jsonError(404, 'Book not found');
    return _jsonOk({'sessions': sessions.map((s) => s.toJson()).toList()});
  }

  Future<Response> _handleGetTrivia(Request request, String sessionId) async {
    if (!_isValidUuid(sessionId)) return _jsonError(400, 'Invalid quiz ID');
    final session = await trivia.getSession(
      TenantContext.of(request),
      sessionId,
    );
    if (session == null) return _jsonError(404, 'Quiz not found');
    return _jsonOk({'session': session.toJson()});
  }

  Future<Response> _handleAnswerTrivia(
    Request request,
    String sessionId,
  ) async {
    if (!_isValidUuid(sessionId)) return _jsonError(400, 'Invalid quiz ID');
    final payload = await _readJsonBody(request);
    final questionId = payload['questionId'];
    final selected = payload['selectedOptionIndex'];
    if (questionId is! String ||
        !_isValidUuid(questionId) ||
        selected is! int) {
      return _jsonError(400, 'questionId and selectedOptionIndex are required');
    }
    final session = await trivia.answer(
      TenantContext.of(request),
      sessionId,
      questionId,
      selected,
    );
    if (session == null) return _jsonError(404, 'Question not found');
    return _jsonOk({'session': session.toJson()});
  }

  static Future<Response> _annotationGuard(
    Future<Response> Function() action,
  ) async {
    try {
      return await action();
    } on AnnotationValidationException catch (e) {
      return _jsonError(422, e.message);
    }
  }

  static bool _isValidUuid(String id) => _uuidPattern.hasMatch(id);

  static Future<Map<String, dynamic>> _readJsonBody(Request request) async {
    final raw = await request.readAsString();
    if (raw.trim().isEmpty) return const {};
    final decoded = jsonDecode(raw);
    if (decoded is Map<String, dynamic>) return decoded;
    throw const FormatException('Expected a JSON object body');
  }

  static Response _jsonOk(Map<String, dynamic> body, {int statusCode = 200}) {
    return Response(
      statusCode,
      headers: const {'content-type': 'application/json; charset=utf-8'},
      body: jsonEncode(body),
    );
  }

  static Response _jsonError(int statusCode, String message, {String? code}) {
    return Response(
      statusCode,
      headers: const {'content-type': 'application/json; charset=utf-8'},
      body: jsonEncode({'error': message, 'code': ?code}),
    );
  }

  static Middleware _corsMiddleware() {
    const corsHeaders = {
      'access-control-allow-origin': '*',
      'access-control-allow-methods': 'GET, POST, PUT, PATCH, DELETE, OPTIONS',
      'access-control-allow-headers':
          'Origin, Content-Type, Accept, Authorization, X-Test-User-Id',
    };
    return (Handler inner) {
      return (Request request) async {
        if (request.method == 'OPTIONS') {
          return Response.ok('', headers: corsHeaders);
        }
        final response = await inner(request);
        return response.change(headers: corsHeaders);
      };
    };
  }

  static Middleware _errorHandlingMiddleware() {
    return (Handler inner) {
      return (Request request) async {
        try {
          return await inner(request);
        } on FormatException catch (e) {
          return _jsonError(400, e.message);
        } catch (e, st) {
          // ignore: avoid_print
          print('Unhandled server error on ${request.requestedUri}: $e\n$st');
          return _jsonError(500, 'Internal server error');
        }
      };
    };
  }
}
