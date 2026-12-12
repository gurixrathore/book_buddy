import 'dart:typed_data';

import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

class ServerHealthStatus {
  const ServerHealthStatus({
    required this.isOnline,
    required this.pgvectorEnabled,
    this.errorMessage,
  });

  final bool isOnline;
  final bool pgvectorEnabled;
  final String? errorMessage;
}

class IsbnLookupResponse {
  const IsbnLookupResponse({
    required this.isbn,
    this.result,
    this.existingShelfBook,
  });

  final String isbn;
  final DiscoveredBook? result;
  final Book? existingShelfBook;
}

enum ShelfFilter {
  all(null),
  reading('reading'),
  onShelf('on_shelf'),
  finished('finished');

  const ShelfFilter(this.wireStatus);
  final String? wireStatus;
}

class BookshelfQuery {
  const BookshelfQuery({this.filter = ShelfFilter.all, this.searchQuery = ''});

  final ShelfFilter filter;
  final String searchQuery;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is BookshelfQuery &&
          other.filter == filter &&
          other.searchQuery == searchQuery);

  @override
  int get hashCode => Object.hash(filter, searchQuery);
}

abstract interface class BookBuddyApiClient {
  String get baseUrl;
  Future<ServerHealthStatus> checkHealth();
  Future<UserAccount> getMe();
  Future<List<DiscoveredBook>> searchCatalog(String query);
  Future<IsbnLookupResponse> lookupIsbn(String isbn);
  Future<List<Book>> listBooks({
    ShelfFilter filter = ShelfFilter.all,
    String? searchQuery,
  });
  Future<Book> createBook(CreateBookRequest request);
  Future<Book> getBook(String bookId);
  Future<Book> updateBook(String bookId, UpdateBookRequest request);
  Future<void> deleteBook(String bookId);
  Future<List<Bookmark>> listBookmarks(String bookId);
  Future<Bookmark> saveBookmark(String bookId, CreateBookmarkRequest request);
  Future<void> deleteBookmark(String bookId, String bookmarkId);
  String? resolveBookCoverUrl(Book book);

  /// Where picture [imageIndex] of a chapter is served.
  String chapterImageUrl(String bookId, int chapterIndex, int imageIndex);

  // Virtual copies (Milestone 4)
  Future<List<FreeEbookCandidate>> listFreeEbooks(String bookId);

  /// Returns `null` when no virtual copy is linked to [bookId].
  Future<VirtualCopyOverview?> getVirtualCopy(String bookId);
  Future<VirtualCopyOverview> linkVirtualCopyUrl(
    String bookId,
    String url, {
    VirtualCopySourceType sourceType = VirtualCopySourceType.url,
  });
  Future<VirtualCopyOverview> uploadVirtualCopy(
    String bookId, {
    required String fileName,
    required List<int> bytes,
  });
  Future<void> deleteVirtualCopy(String bookId);

  /// The book file itself (PDF, EPUB, ...), for showing its original layout.
  Future<Uint8List> downloadVirtualCopyFile(
    String bookId, {
    void Function(int received, int total)? onProgress,
  });
  Future<VirtualCopyOverview> calibratePdfOffset(String bookId, int offset);

  /// Moves the current bookmark's virtual cutoff one paragraph/sentence
  /// backward (`-1`) or forward (`1`).
  Future<BookmarkAlignmentPreview> nudgeAlignment(String bookId, int direction);
  Future<ChapterContentSlice> getChapterSlice(
    String bookId,
    int chapterIndex, {
    bool readAhead = false,
  });

  // Annotations & references (Milestone 5)
  Future<List<Annotation>> listAnnotations(String bookId);
  Future<Annotation> createAnnotation(
    String bookId,
    CreateAnnotationRequest request,
  );

  /// Partial update: only the keys in [patch] change.
  Future<Annotation> updateAnnotation(
    String bookId,
    String annotationId,
    Map<String, dynamic> patch,
  );
  Future<void> deleteAnnotation(String bookId, String annotationId);
  Future<List<AnnotationSearchHit>> searchAnnotations({
    String? query,
    String? tag,
  });
  Future<List<ReferenceLink>> listBookReferences(String bookId);
  Future<List<Backlink>> listBacklinks(String bookId);
  Future<ReferenceLink> createReference(CreateReferenceRequest request);
  Future<void> deleteReference(String referenceId);
  Future<PromotedReference> promoteReference(String referenceId);

  // AI settings & summaries (Milestone 6)
  Future<UserAiSettings> getAiSettings();
  Future<UserAiSettings> updateAiSettings(UpdateAiSettingsRequest request);
  Future<AiConnectionTestResult> testAiConnection();

  /// Latest stored summary per scope (may be stale).
  Future<List<Summary>> listSummaries(String bookId);
  Future<Summary> generateSummary(
    String bookId,
    SummaryScope scope, {
    bool refresh = false,
  });

  /// Names and ideas looked up in a book, newest first.
  Future<List<GlossaryEntry>> listGlossary(String bookId);

  /// "Who is this again?" about [term], from the text before the bookmark.
  Future<GlossaryEntry> lookupGlossary(
    String bookId,
    String term, {
    bool refresh = false,
  });

  // Retention trivia (Milestone 7)
  /// Past quizzes for a book, newest first, without questions.
  Future<List<TriviaSession>> listTrivia(String bookId);
  Future<TriviaSession> generateTrivia(String bookId, TriviaMode mode);
  Future<TriviaSession> answerTrivia(
    String sessionId,
    String questionId,
    int selectedOptionIndex,
  );

  // Search the shelf by idea
  /// Books whose text, description or the reader's notes match a described
  /// idea. Passages past the reader's bookmarks are left out (only counted)
  /// unless [includeUnread].
  Future<IdeaSearchResponse> searchIdeas(
    String query, {
    bool includeUnread = false,
  });

  /// How far the shelf's idea index has got; starts indexing anything new.
  Future<IdeaIndexStatus> getIdeaIndexStatus();
}

/// Result of "Add to Bookshelf" on a cited external book.
class PromotedReference {
  const PromotedReference({
    required this.reference,
    required this.book,
    required this.alreadyOnShelf,
  });

  final ReferenceLink reference;
  final Book book;
  final bool alreadyOnShelf;
}

/// Extracts the server's `{"error": "..."}` message from a failed request.
String describeApiError(Object error) {
  if (error is DioException) {
    final data = error.response?.data;
    if (data is Map && data['error'] is String) return data['error'] as String;
    switch (error.type) {
      case DioExceptionType.connectionError:
      case DioExceptionType.connectionTimeout:
        final base = error.requestOptions.baseUrl;
        return 'Can’t reach the Book Buddy server'
            '${base.isEmpty ? '' : ' at $base'}. Make sure it’s running and '
            'the address in Settings is right.';
      case DioExceptionType.receiveTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.transformTimeout:
        return 'The server took too long to answer. Try again.';
      case DioExceptionType.cancel:
        return 'Cancelled.';
      case DioExceptionType.badCertificate:
        return 'The server’s security certificate wasn’t accepted.';
      case DioExceptionType.badResponse:
        final status = error.response?.statusCode ?? 0;
        if (status == 404) return 'Not found. It may have been deleted.';
        if (status >= 500) {
          return 'The server ran into a problem (HTTP $status). Try again.';
        }
        return 'The request was refused (HTTP $status).';
      case DioExceptionType.unknown:
        return 'Something went wrong talking to the server. Try again.';
    }
  }
  if (error is FormatException) return error.message;
  return error.toString();
}

/// The HTTP status of a failed request, if the server answered.
int? apiErrorStatus(Object error) =>
    error is DioException ? error.response?.statusCode : null;

/// Whether [error] means the server couldn't be reached at all.
bool isConnectionError(Object error) =>
    error is DioException &&
    (error.type == DioExceptionType.connectionError ||
        error.type == DioExceptionType.connectionTimeout);

/// The server's machine-readable `code` for a failed request, if any
/// (e.g. `ai_invalidKey`, `no_virtual_copy`).
String? apiErrorCode(Object error) {
  if (error is DioException) {
    final data = error.response?.data;
    if (data is Map && data['code'] is String) return data['code'] as String;
  }
  return null;
}

String defaultServerBaseUrl() {
  const fromDefine = String.fromEnvironment('BOOK_BUDDY_API_URL');
  if (fromDefine.isNotEmpty) return fromDefine;
  // Works out of the box on macOS, iOS Simulator, and USB-connected Android
  // devices with `adb reverse tcp:18085 tcp:18085`. (Use 10.0.2.2:18085 in
  // Settings if running on an Android Emulator without adb reverse.)
  return 'http://127.0.0.1:18085';
}

const serverUrlPrefsKey = 'server_base_url';

/// Device storage, provided by `main()`. Null in tests and before startup,
/// in which case settings simply aren't remembered.
final sharedPreferencesProvider = Provider<SharedPreferences?>((ref) => null);

/// Cleans up a typed server address: adds `http://` when no scheme is
/// given and drops a trailing slash. Returns null if it isn't a usable URL.
String? normalizeServerUrl(String input) {
  var url = input.trim();
  if (url.isEmpty) return null;
  if (!url.contains('://')) url = 'http://$url';
  while (url.endsWith('/')) {
    url = url.substring(0, url.length - 1);
  }
  final uri = Uri.tryParse(url);
  if (uri == null ||
      !(uri.isScheme('http') || uri.isScheme('https')) ||
      uri.host.isEmpty) {
    return null;
  }
  return url;
}

/// The server address: the one saved in Settings, else the build default
/// (USB `adb reverse` / localhost).
final serverBaseUrlProvider = StateProvider<String>((ref) {
  final saved = ref.watch(sharedPreferencesProvider)?.getString(serverUrlPrefsKey);
  return (saved != null ? normalizeServerUrl(saved) : null) ??
      defaultServerBaseUrl();
});

/// Switches the app to [url] and remembers it across restarts.
Future<void> saveServerBaseUrl(WidgetRef ref, String url) async {
  ref.read(serverBaseUrlProvider.notifier).state = url;
  await ref.read(sharedPreferencesProvider)?.setString(serverUrlPrefsKey, url);
}

final apiClientProvider = Provider<BookBuddyApiClient>((ref) {
  final baseUrl = ref.watch(serverBaseUrlProvider);
  return DioBookBuddyApiClient(baseUrl: baseUrl);
});

final serverHealthProvider = FutureProvider<ServerHealthStatus>((ref) {
  return ref.watch(apiClientProvider).checkHealth();
});

final bookshelfListProvider =
    FutureProvider.family<List<Book>, BookshelfQuery>((ref, query) {
  return ref
      .watch(apiClientProvider)
      .listBooks(filter: query.filter, searchQuery: query.searchQuery);
});

typedef IdeaSearchKey = ({String query, bool includeUnread});

final ideaSearchProvider =
    FutureProvider.family<IdeaSearchResponse, IdeaSearchKey>((ref, key) {
      return ref
          .watch(apiClientProvider)
          .searchIdeas(key.query, includeUnread: key.includeUnread);
    });

final bookDetailProvider = FutureProvider.family<Book, String>((ref, bookId) {
  return ref.watch(apiClientProvider).getBook(bookId);
});

final virtualCopyProvider =
    FutureProvider.family<VirtualCopyOverview?, String>((ref, bookId) {
  return ref.watch(apiClientProvider).getVirtualCopy(bookId);
});

final freeEbooksProvider =
    FutureProvider.family<List<FreeEbookCandidate>, String>((ref, bookId) {
  return ref.watch(apiClientProvider).listFreeEbooks(bookId);
});

typedef ChapterSliceKey = ({String bookId, int chapterIndex, bool readAhead});

final chapterSliceProvider =
    FutureProvider.family<ChapterContentSlice, ChapterSliceKey>((ref, key) {
  return ref
      .watch(apiClientProvider)
      .getChapterSlice(key.bookId, key.chapterIndex, readAhead: key.readAhead);
});

final annotationsProvider =
    FutureProvider.family<List<Annotation>, String>((ref, bookId) {
  return ref.watch(apiClientProvider).listAnnotations(bookId);
});

final bookReferencesProvider =
    FutureProvider.family<List<ReferenceLink>, String>((ref, bookId) {
  return ref.watch(apiClientProvider).listBookReferences(bookId);
});

final backlinksProvider =
    FutureProvider.family<List<Backlink>, String>((ref, bookId) {
  return ref.watch(apiClientProvider).listBacklinks(bookId);
});

/// Refreshes everything that shows annotations or links for [bookId]
/// (and, for links, the other book's backlinks).
void invalidateNotebook(WidgetRef ref, String bookId, {String? otherBookId}) {
  ref.invalidate(annotationsProvider(bookId));
  ref.invalidate(bookReferencesProvider(bookId));
  ref.invalidate(backlinksProvider(bookId));
  if (otherBookId != null) {
    ref.invalidate(annotationsProvider(otherBookId));
    ref.invalidate(backlinksProvider(otherBookId));
  }
}

final aiSettingsProvider = FutureProvider<UserAiSettings>((ref) {
  return ref.watch(apiClientProvider).getAiSettings();
});

final summariesProvider = FutureProvider.family<List<Summary>, String>((
  ref,
  bookId,
) {
  return ref.watch(apiClientProvider).listSummaries(bookId);
});

final triviaHistoryProvider =
    FutureProvider.family<List<TriviaSession>, String>((ref, bookId) {
      return ref.watch(apiClientProvider).listTrivia(bookId);
    });

final glossaryProvider = FutureProvider.family<List<GlossaryEntry>, String>((
  ref,
  bookId,
) {
  return ref.watch(apiClientProvider).listGlossary(bookId);
});

final bookmarkHistoryProvider =
    FutureProvider.family<List<Bookmark>, String>((ref, bookId) {
  return ref.watch(apiClientProvider).listBookmarks(bookId);
});

class DioBookBuddyApiClient implements BookBuddyApiClient {
  DioBookBuddyApiClient({required this.baseUrl, Dio? dio})
    : _dio =
          dio ??
          Dio(
            BaseOptions(
              baseUrl: baseUrl,
              connectTimeout: const Duration(seconds: 6),
              receiveTimeout: const Duration(seconds: 15),
              headers: const {'Accept': 'application/json'},
            ),
          );

  @override
  final String baseUrl;
  final Dio _dio;

  @override
  Future<ServerHealthStatus> checkHealth() async {
    try {
      final res = await _dio.get<Map<String, dynamic>>('/health');
      final data = res.data ?? const {};
      return ServerHealthStatus(
        isOnline: data['status'] == 'ok',
        pgvectorEnabled: data['pgvectorEnabled'] as bool? ?? false,
      );
    } on DioException catch (e) {
      return ServerHealthStatus(
        isOnline: false,
        pgvectorEnabled: false,
        errorMessage: describeApiError(e),
      );
    }
  }

  @override
  Future<UserAccount> getMe() async {
    final res = await _dio.get<Map<String, dynamic>>('/api/me');
    final userJson = res.data!['user'] as Map<String, dynamic>;
    return UserAccount.fromJson(userJson);
  }

  @override
  Future<List<DiscoveredBook>> searchCatalog(String query) async {
    final res = await _dio.get<Map<String, dynamic>>(
      '/api/discovery/search',
      queryParameters: {'q': query},
    );
    final raw = res.data!['results'] as List<dynamic>? ?? const [];
    return raw
        .map((e) => DiscoveredBook.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  @override
  Future<IsbnLookupResponse> lookupIsbn(String isbn) async {
    final encoded = Uri.encodeComponent(isbn.trim());
    final res = await _dio.get<Map<String, dynamic>>(
      '/api/discovery/isbn/$encoded',
    );
    final data = res.data!;
    return IsbnLookupResponse(
      isbn: data['isbn'] as String? ?? isbn,
      result: data['result'] != null
          ? DiscoveredBook.fromJson(data['result'] as Map<String, dynamic>)
          : null,
      existingShelfBook: data['existingShelfBook'] != null
          ? Book.fromJson(data['existingShelfBook'] as Map<String, dynamic>)
          : null,
    );
  }

  @override
  Future<List<Book>> listBooks({
    ShelfFilter filter = ShelfFilter.all,
    String? searchQuery,
  }) async {
    final trimmedSearch = searchQuery?.trim();
    final res = await _dio.get<Map<String, dynamic>>(
      '/api/books',
      queryParameters: {
        if (filter.wireStatus != null) 'status': filter.wireStatus,
        if (trimmedSearch != null && trimmedSearch.isNotEmpty)
          'q': trimmedSearch,
      },
    );
    final rawList = res.data!['books'] as List<dynamic>? ?? const [];
    return rawList
        .map((e) => Book.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  @override
  Future<Book> createBook(CreateBookRequest request) async {
    final res = await _dio.post<Map<String, dynamic>>(
      '/api/books',
      data: request.toJson(),
    );
    return Book.fromJson(res.data!['book'] as Map<String, dynamic>);
  }

  @override
  Future<Book> getBook(String bookId) async {
    final res = await _dio.get<Map<String, dynamic>>('/api/books/$bookId');
    return Book.fromJson(res.data!['book'] as Map<String, dynamic>);
  }

  @override
  Future<Book> updateBook(String bookId, UpdateBookRequest request) async {
    final res = await _dio.patch<Map<String, dynamic>>(
      '/api/books/$bookId',
      data: request.toJson(),
    );
    return Book.fromJson(res.data!['book'] as Map<String, dynamic>);
  }

  @override
  Future<void> deleteBook(String bookId) async {
    await _dio.delete<Map<String, dynamic>>('/api/books/$bookId');
  }

  @override
  Future<List<Bookmark>> listBookmarks(String bookId) async {
    final res = await _dio.get<Map<String, dynamic>>(
      '/api/books/$bookId/bookmarks',
    );
    final raw = res.data!['bookmarks'] as List<dynamic>? ?? const [];
    return raw
        .map((e) => Bookmark.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  @override
  Future<Bookmark> saveBookmark(
    String bookId,
    CreateBookmarkRequest request,
  ) async {
    final res = await _dio.post<Map<String, dynamic>>(
      '/api/books/$bookId/bookmarks',
      data: request.toJson(),
    );
    return Bookmark.fromJson(res.data!['bookmark'] as Map<String, dynamic>);
  }

  @override
  Future<void> deleteBookmark(String bookId, String bookmarkId) async {
    await _dio.delete<Map<String, dynamic>>(
      '/api/books/$bookId/bookmarks/$bookmarkId',
    );
  }

  @override
  Future<List<FreeEbookCandidate>> listFreeEbooks(String bookId) async {
    final res = await _dio.get<Map<String, dynamic>>(
      '/api/books/$bookId/free-ebooks',
      // The server waits up to 25s on Gutendex, which is often slow.
      options: Options(receiveTimeout: const Duration(seconds: 40)),
    );
    final raw = res.data!['candidates'] as List<dynamic>? ?? const [];
    return raw
        .map((e) => FreeEbookCandidate.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  @override
  Future<VirtualCopyOverview?> getVirtualCopy(String bookId) async {
    try {
      final res = await _dio.get<Map<String, dynamic>>(
        '/api/books/$bookId/virtual-copy',
      );
      return VirtualCopyOverview.fromJson(
        res.data!['overview'] as Map<String, dynamic>,
      );
    } on DioException catch (e) {
      if (e.response?.statusCode == 404) return null;
      rethrow;
    }
  }

  // Downloading & parsing a whole ebook can take a while on the server.
  static final Options _ingestOptions = Options(
    sendTimeout: const Duration(minutes: 2),
    receiveTimeout: const Duration(minutes: 2),
  );

  @override
  Future<VirtualCopyOverview> linkVirtualCopyUrl(
    String bookId,
    String url, {
    VirtualCopySourceType sourceType = VirtualCopySourceType.url,
  }) async {
    final res = await _dio.post<Map<String, dynamic>>(
      '/api/books/$bookId/virtual-copy/url',
      data: {'url': url, 'sourceType': sourceType.wireValue},
      options: _ingestOptions,
    );
    return VirtualCopyOverview.fromJson(
      res.data!['overview'] as Map<String, dynamic>,
    );
  }

  @override
  Future<VirtualCopyOverview> uploadVirtualCopy(
    String bookId, {
    required String fileName,
    required List<int> bytes,
  }) async {
    final res = await _dio.post<Map<String, dynamic>>(
      '/api/books/$bookId/virtual-copy/upload',
      queryParameters: {'fileName': fileName},
      data: Stream.fromIterable([bytes]),
      options: _ingestOptions.copyWith(
        contentType: 'application/octet-stream',
        headers: {Headers.contentLengthHeader: bytes.length},
      ),
    );
    return VirtualCopyOverview.fromJson(
      res.data!['overview'] as Map<String, dynamic>,
    );
  }

  @override
  Future<Uint8List> downloadVirtualCopyFile(
    String bookId, {
    void Function(int received, int total)? onProgress,
  }) async {
    final res = await _dio.get<List<int>>(
      '/api/books/$bookId/virtual-copy/file',
      options: Options(
        responseType: ResponseType.bytes,
        receiveTimeout: const Duration(minutes: 5),
      ),
      onReceiveProgress: onProgress,
    );
    return Uint8List.fromList(res.data!);
  }

  @override
  Future<void> deleteVirtualCopy(String bookId) async {
    await _dio.delete<Map<String, dynamic>>('/api/books/$bookId/virtual-copy');
  }

  @override
  Future<VirtualCopyOverview> calibratePdfOffset(
    String bookId,
    int offset,
  ) async {
    final res = await _dio.post<Map<String, dynamic>>(
      '/api/books/$bookId/virtual-copy/calibrate',
      data: {'pdfPageOffset': offset},
    );
    return VirtualCopyOverview.fromJson(
      res.data!['overview'] as Map<String, dynamic>,
    );
  }

  @override
  Future<BookmarkAlignmentPreview> nudgeAlignment(
    String bookId,
    int direction,
  ) async {
    final res = await _dio.post<Map<String, dynamic>>(
      '/api/books/$bookId/alignment/nudge',
      data: {'direction': direction},
    );
    return BookmarkAlignmentPreview.fromJson(
      res.data!['alignment'] as Map<String, dynamic>,
    );
  }

  @override
  Future<ChapterContentSlice> getChapterSlice(
    String bookId,
    int chapterIndex, {
    bool readAhead = false,
  }) async {
    final res = await _dio.get<Map<String, dynamic>>(
      '/api/books/$bookId/chapters/$chapterIndex',
      queryParameters: {if (readAhead) 'readAhead': 'true'},
    );
    return ChapterContentSlice.fromJson(
      res.data!['chapter'] as Map<String, dynamic>,
    );
  }

  @override
  Future<List<Annotation>> listAnnotations(String bookId) async {
    final res = await _dio.get<Map<String, dynamic>>(
      '/api/books/$bookId/annotations',
    );
    return (res.data!['annotations'] as List<dynamic>)
        .map((e) => Annotation.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  @override
  Future<Annotation> createAnnotation(
    String bookId,
    CreateAnnotationRequest request,
  ) async {
    final res = await _dio.post<Map<String, dynamic>>(
      '/api/books/$bookId/annotations',
      data: request.toJson(),
    );
    return Annotation.fromJson(res.data!['annotation'] as Map<String, dynamic>);
  }

  @override
  Future<Annotation> updateAnnotation(
    String bookId,
    String annotationId,
    Map<String, dynamic> patch,
  ) async {
    final res = await _dio.patch<Map<String, dynamic>>(
      '/api/books/$bookId/annotations/$annotationId',
      data: patch,
    );
    return Annotation.fromJson(res.data!['annotation'] as Map<String, dynamic>);
  }

  @override
  Future<void> deleteAnnotation(String bookId, String annotationId) async {
    await _dio.delete<void>('/api/books/$bookId/annotations/$annotationId');
  }

  @override
  Future<List<AnnotationSearchHit>> searchAnnotations({
    String? query,
    String? tag,
  }) async {
    final res = await _dio.get<Map<String, dynamic>>(
      '/api/annotations/search',
      queryParameters: {
        if (query != null && query.trim().isNotEmpty) 'q': query.trim(),
        if (tag != null && tag.trim().isNotEmpty) 'tag': tag.trim(),
      },
    );
    return (res.data!['results'] as List<dynamic>)
        .map((e) => AnnotationSearchHit.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  @override
  Future<List<ReferenceLink>> listBookReferences(String bookId) async {
    final res = await _dio.get<Map<String, dynamic>>(
      '/api/books/$bookId/references',
    );
    return (res.data!['references'] as List<dynamic>)
        .map((e) => ReferenceLink.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  @override
  Future<List<Backlink>> listBacklinks(String bookId) async {
    final res = await _dio.get<Map<String, dynamic>>(
      '/api/books/$bookId/backlinks',
    );
    return (res.data!['backlinks'] as List<dynamic>)
        .map((e) => Backlink.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  @override
  Future<ReferenceLink> createReference(CreateReferenceRequest request) async {
    final res = await _dio.post<Map<String, dynamic>>(
      '/api/references',
      data: request.toJson(),
    );
    return ReferenceLink.fromJson(res.data!['reference'] as Map<String, dynamic>);
  }

  @override
  Future<void> deleteReference(String referenceId) async {
    await _dio.delete<void>('/api/references/$referenceId');
  }

  @override
  Future<PromotedReference> promoteReference(String referenceId) async {
    final res = await _dio.post<Map<String, dynamic>>(
      '/api/references/$referenceId/promote',
      options: Options(receiveTimeout: const Duration(seconds: 40)),
    );
    final data = res.data!;
    return PromotedReference(
      reference: ReferenceLink.fromJson(data['reference'] as Map<String, dynamic>),
      book: Book.fromJson(data['book'] as Map<String, dynamic>),
      alreadyOnShelf: data['alreadyOnShelf'] as bool? ?? false,
    );
  }

  @override
  Future<UserAiSettings> getAiSettings() async {
    final res = await _dio.get<Map<String, dynamic>>('/api/settings/ai');
    return UserAiSettings.fromJson(
      res.data!['settings'] as Map<String, dynamic>,
    );
  }

  @override
  Future<UserAiSettings> updateAiSettings(
    UpdateAiSettingsRequest request,
  ) async {
    final res = await _dio.put<Map<String, dynamic>>(
      '/api/settings/ai',
      data: request.toJson(),
    );
    return UserAiSettings.fromJson(
      res.data!['settings'] as Map<String, dynamic>,
    );
  }

  @override
  Future<AiConnectionTestResult> testAiConnection() async {
    final res = await _dio.post<Map<String, dynamic>>(
      '/api/settings/ai/test',
      options: Options(receiveTimeout: const Duration(seconds: 60)),
    );
    return AiConnectionTestResult.fromJson(
      res.data!['result'] as Map<String, dynamic>,
    );
  }

  @override
  Future<List<Summary>> listSummaries(String bookId) async {
    final res = await _dio.get<Map<String, dynamic>>(
      '/api/books/$bookId/summaries',
    );
    return (res.data!['summaries'] as List<dynamic>)
        .map((e) => Summary.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  @override
  Future<Summary> generateSummary(
    String bookId,
    SummaryScope scope, {
    bool refresh = false,
  }) async {
    final res = await _dio.post<Map<String, dynamic>>(
      '/api/books/$bookId/summaries',
      data: {'scope': scope.wireValue, 'refresh': refresh},
      // A first "so far" summary of a long book makes many AI calls.
      options: Options(receiveTimeout: const Duration(minutes: 6)),
    );
    return Summary.fromJson(res.data!['summary'] as Map<String, dynamic>);
  }

  @override
  Future<List<GlossaryEntry>> listGlossary(String bookId) async {
    final res = await _dio.get<Map<String, dynamic>>(
      '/api/books/$bookId/glossary',
    );
    return (res.data!['entries'] as List<dynamic>)
        .map((e) => GlossaryEntry.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  @override
  Future<GlossaryEntry> lookupGlossary(
    String bookId,
    String term, {
    bool refresh = false,
  }) async {
    final res = await _dio.post<Map<String, dynamic>>(
      '/api/books/$bookId/glossary',
      data: {'term': term, 'refresh': refresh},
      options: Options(receiveTimeout: const Duration(minutes: 2)),
    );
    return GlossaryEntry.fromJson(res.data!['entry'] as Map<String, dynamic>);
  }

  @override
  Future<List<TriviaSession>> listTrivia(String bookId) async {
    final res = await _dio.get<Map<String, dynamic>>(
      '/api/books/$bookId/trivia',
    );
    return (res.data!['sessions'] as List<dynamic>)
        .map((e) => TriviaSession.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  @override
  Future<TriviaSession> generateTrivia(String bookId, TriviaMode mode) async {
    final res = await _dio.post<Map<String, dynamic>>(
      '/api/books/$bookId/trivia',
      data: {'mode': mode.wireValue},
      options: Options(receiveTimeout: const Duration(minutes: 3)),
    );
    return TriviaSession.fromJson(res.data!['session'] as Map<String, dynamic>);
  }

  @override
  Future<IdeaSearchResponse> searchIdeas(
    String query, {
    bool includeUnread = false,
  }) async {
    final res = await _dio.get<Map<String, dynamic>>(
      '/api/search/ideas',
      queryParameters: {
        'q': query.trim(),
        if (includeUnread) 'includeUnread': 'true',
      },
    );
    return IdeaSearchResponse.fromJson(
      res.data!['search'] as Map<String, dynamic>,
    );
  }

  @override
  Future<IdeaIndexStatus> getIdeaIndexStatus() async {
    final res = await _dio.get<Map<String, dynamic>>(
      '/api/search/ideas/status',
    );
    return IdeaIndexStatus.fromJson(
      res.data!['status'] as Map<String, dynamic>,
    );
  }

  @override
  Future<TriviaSession> answerTrivia(
    String sessionId,
    String questionId,
    int selectedOptionIndex,
  ) async {
    final res = await _dio.post<Map<String, dynamic>>(
      '/api/trivia/$sessionId/answers',
      data: {
        'questionId': questionId,
        'selectedOptionIndex': selectedOptionIndex,
      },
    );
    return TriviaSession.fromJson(res.data!['session'] as Map<String, dynamic>);
  }

  @override
  String? resolveBookCoverUrl(Book book) {
    final hasCached =
        book.cachedCoverPath != null && book.cachedCoverPath!.isNotEmpty;
    final hasRemote = book.coverUrl != null && book.coverUrl!.trim().isNotEmpty;
    if (!hasCached && !hasRemote) return null;
    final cleanBase = baseUrl.endsWith('/')
        ? baseUrl.substring(0, baseUrl.length - 1)
        : baseUrl;
    return '$cleanBase/api/books/${book.id}/cover';
  }

  @override
  String chapterImageUrl(String bookId, int chapterIndex, int imageIndex) {
    final cleanBase = baseUrl.endsWith('/')
        ? baseUrl.substring(0, baseUrl.length - 1)
        : baseUrl;
    return '$cleanBase/api/books/$bookId/chapters/$chapterIndex/images/$imageIndex';
  }
}
