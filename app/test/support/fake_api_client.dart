import 'dart:typed_data';

import 'package:book_buddy_app/core/api_client.dart';
import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:dio/dio.dart';

/// In-memory stand-in for the Book Buddy server used by widget tests.
class FakeBookBuddyApiClient implements BookBuddyApiClient {
  FakeBookBuddyApiClient(this._books, {this.catalogResults = const []});

  final List<Book> _books;
  final List<DiscoveredBook> catalogResults;
  final Map<String, List<Bookmark>> bookmarksByBook = {};

  @override
  String get baseUrl => 'http://127.0.0.1:18085';

  /// Set to simulate the server being unreachable.
  bool offline = false;

  DioException _unreachable(String path) {
    final options = RequestOptions(
      path: path,
      baseUrl: 'http://192.168.4.53:18085',
    );
    return DioException(
      requestOptions: options,
      type: DioExceptionType.connectionError,
    );
  }

  @override
  Future<ServerHealthStatus> checkHealth() async {
    if (offline) {
      return ServerHealthStatus(
        isOnline: false,
        pgvectorEnabled: false,
        errorMessage: describeApiError(_unreachable('/health')),
      );
    }
    return const ServerHealthStatus(isOnline: true, pgvectorEnabled: true);
  }

  @override
  Future<UserAccount> getMe() async {
    final now = DateTime.utc(2026, 12, 9);
    return UserAccount(
      id: UserAccount.localOwnerId,
      displayName: 'Personal Reader',
      authProvider: 'local_owner',
      subscriptionTier: SubscriptionTier.owner,
      subscriptionStatus: SubscriptionStatus.active,
      createdAt: now,
      updatedAt: now,
    );
  }

  /// Per-query artificial latency, to reproduce out-of-order replies.
  final Map<String, Duration> searchDelays = {};

  @override
  Future<List<DiscoveredBook>> searchCatalog(String query) async {
    final delay = searchDelays[query];
    if (delay != null) await Future<void>.delayed(delay);
    final q = query.toLowerCase();
    return catalogResults
        .where((b) => b.title.toLowerCase().contains(q))
        .toList();
  }

  @override
  Future<IsbnLookupResponse> lookupIsbn(String isbn) async {
    final clean = IsbnUtils.normalize(isbn);
    final match = catalogResults
        .where((b) => b.isbn13 == clean || b.isbn10 == clean)
        .firstOrNull;
    final existing = _books
        .where((b) => b.isbn13 == clean || b.isbn10 == clean)
        .firstOrNull;
    return IsbnLookupResponse(
      isbn: clean,
      result: match,
      existingShelfBook: existing,
    );
  }

  @override
  Future<List<Book>> listBooks({
    ShelfFilter filter = ShelfFilter.all,
    String? searchQuery,
  }) async {
    if (offline) throw _unreachable('/api/books');
    var result = _books.toList();
    switch (filter) {
      case ShelfFilter.all:
        break;
      case ShelfFilter.reading:
        result = result
            .where((b) => b.status == ReadingStatus.reading)
            .toList();
      case ShelfFilter.onShelf:
        result = result
            .where(
              (b) =>
                  b.status == ReadingStatus.toRead ||
                  b.status == ReadingStatus.paused,
            )
            .toList();
      case ShelfFilter.finished:
        result = result
            .where((b) => b.status == ReadingStatus.finished)
            .toList();
    }
    final q = searchQuery?.trim().toLowerCase() ?? '';
    if (q.isNotEmpty) {
      result = result
          .where(
            (b) =>
                b.title.toLowerCase().contains(q) ||
                b.authors.any((a) => a.toLowerCase().contains(q)),
          )
          .toList();
    }
    return result;
  }

  @override
  Future<Book> createBook(CreateBookRequest request) async {
    final now = DateTime.utc(2026, 12, 9, 17);
    final created = Book(
      id: '22222222-2222-4222-8222-222222222222',
      userId: UserAccount.localOwnerId,
      title: request.title,
      subtitle: request.subtitle,
      authors: request.authors,
      description: request.description,
      googleBooksId: request.googleBooksId,
      isbn13: request.isbn13,
      isbn10: request.isbn10,
      coverUrl: request.coverUrl,
      totalPages: request.totalPages,
      medium: request.medium,
      status: request.status,
      createdAt: now,
      updatedAt: now,
    );
    _books.add(created);
    return created;
  }

  @override
  Future<Book> getBook(String bookId) async {
    if (offline) throw _unreachable('/api/books/$bookId');
    final book = _books.where((b) => b.id == bookId).firstOrNull;
    if (book == null) {
      final options = RequestOptions(path: '/api/books/$bookId');
      throw DioException(
        requestOptions: options,
        type: DioExceptionType.badResponse,
        response: Response(
          requestOptions: options,
          statusCode: 404,
          data: {'error': 'Book not found'},
        ),
      );
    }
    return book;
  }

  @override
  Future<Book> updateBook(String bookId, UpdateBookRequest request) async {
    final idx = _books.indexWhere((b) => b.id == bookId);
    final existing = _books[idx];
    final updated = Book(
      id: existing.id,
      userId: existing.userId,
      title: request.title ?? existing.title,
      authors: request.authors ?? existing.authors,
      totalPages: request.totalPages ?? existing.totalPages,
      medium: request.medium ?? existing.medium,
      status: request.status ?? existing.status,
      createdAt: existing.createdAt,
      updatedAt: DateTime.utc(2026, 12, 9, 18),
      currentBookmark: existing.currentBookmark,
    );
    _books[idx] = updated;
    return updated;
  }

  @override
  Future<void> deleteBook(String bookId) async {
    _books.removeWhere((b) => b.id == bookId);
  }

  @override
  Future<List<Bookmark>> listBookmarks(String bookId) async {
    return bookmarksByBook[bookId] ?? const [];
  }

  @override
  Future<Bookmark> saveBookmark(
    String bookId,
    CreateBookmarkRequest request,
  ) async {
    final idx = _books.indexWhere((b) => b.id == bookId);
    final book = _books[idx];
    final now = DateTime.now().toUtc();
    final history = (bookmarksByBook[bookId] ?? const [])
        .map(
          (bm) => Bookmark(
            id: bm.id,
            userId: bm.userId,
            bookId: bm.bookId,
            pageNumber: bm.pageNumber,
            progressFraction: bm.progressFraction,
            note: bm.note,
            anchorSnippet: bm.anchorSnippet,
            isCurrent: false,
            createdAt: bm.createdAt,
            updatedAt: now,
          ),
        )
        .toList();

    final created = Bookmark(
      id: 'bm-${history.length + 1}',
      userId: UserAccount.localOwnerId,
      bookId: bookId,
      pageNumber: request.pageNumber,
      progressFraction: book.totalPages != null && book.totalPages! > 0
          ? (request.pageNumber / book.totalPages!).clamp(0.0, 1.0)
          : null,
      note: request.note,
      anchorSnippet: request.anchorSnippet,
      isCurrent: true,
      createdAt: now,
      updatedAt: now,
    );
    bookmarksByBook[bookId] = [created, ...history];

    final nextStatus = request.markFinished
        ? ReadingStatus.finished
        : request.shelve
        ? ReadingStatus.paused
        : ReadingStatus.reading;

    _books[idx] = Book(
      id: book.id,
      userId: book.userId,
      title: book.title,
      authors: book.authors,
      totalPages: book.totalPages,
      medium: book.medium,
      status: nextStatus,
      lastReadAt: now,
      createdAt: book.createdAt,
      updatedAt: now,
      currentBookmark: created,
    );
    return created;
  }

  @override
  Future<void> deleteBookmark(String bookId, String bookmarkId) async {
    final list = [...?bookmarksByBook[bookId]]
      ..removeWhere((b) => b.id == bookmarkId);
    bookmarksByBook[bookId] = list;
  }

  @override
  String? resolveBookCoverUrl(Book book) => null;

  @override
  String chapterImageUrl(String bookId, int chapterIndex, int imageIndex) =>
      'http://fake.test/api/books/$bookId/chapters/$chapterIndex/images/$imageIndex';

  // --- Virtual copies (in-memory) ---
  static const chapterTexts = [
    'Mara walked down to the old mill carrying a lantern.',
    'She found a ledger filled with names she recognised.',
    'The miller was her long-lost father all along.',
  ];
  final Map<String, VirtualCopyOverview> copies = {};

  /// Chapters served exactly as given (e.g. long text with headings).
  final Map<int, ChapterContentSlice> sliceOverrides = {};
  int _cutoff = 0;

  List<FreeEbookCandidate> freeEbooks = const [
    FreeEbookCandidate(
      gutenbergId: 4242,
      title: 'The Valley Mill',
      authors: ['Hart, Mara'],
      txtUrl: 'https://www.gutenberg.org/ebooks/4242.txt.utf-8',
      downloadCount: 1200,
    ),
  ];
  String? lastLinkedUrl;

  VirtualCopyOverview buildOverviewFor(String bookId) => _buildOverview(bookId);

  VirtualCopyOverview _buildOverview(String bookId) {
    final now = DateTime.utc(2026, 12, 9);
    var start = 0;
    final chapters = <VirtualChapter>[];
    for (var i = 0; i < chapterTexts.length; i++) {
      final end = start + chapterTexts[i].length;
      chapters.add(
        VirtualChapter(
          id: 'ch$i',
          userId: UserAccount.localOwnerId,
          virtualCopyId: 'vc-$bookId',
          chapterIndex: i,
          title: 'Chapter ${i + 1}',
          startCharOffset: start,
          endCharOffset: end,
          wordCount: chapterTexts[i].split(' ').length,
        ),
      );
      start = end;
    }
    final hasBookmark = (bookmarksByBook[bookId] ?? const []).isNotEmpty;
    final ch = chapters.lastWhere(
      (c) => c.startCharOffset < _cutoff,
      orElse: () => chapters.first,
    );
    return VirtualCopyOverview(
      virtualCopy: VirtualCopy(
        id: 'vc-$bookId',
        userId: UserAccount.localOwnerId,
        bookId: bookId,
        sourceType: VirtualCopySourceType.gutenberg,
        format: VirtualCopyFormat.txt,
        parseStatus: 'ready',
        totalCharLength: start,
        totalWords: 27,
        createdAt: now,
        updatedAt: now,
      ),
      chapters: chapters,
      currentAlignment: hasBookmark
          ? BookmarkAlignmentPreview(
              resolvedCharOffset: _cutoff,
              totalCharLength: start,
              resolutionMethod: 'snippet',
              chapterIndex: ch.chapterIndex,
              chapterTitle: ch.title,
              endingPreviewSnippet: chapterTexts
                  .join()
                  .substring(0, _cutoff)
                  .split(' ')
                  .reversed
                  .take(4)
                  .toList()
                  .reversed
                  .join(' '),
            )
          : null,
    );
  }

  void _markLinked(String bookId) {
    final idx = _books.indexWhere((b) => b.id == bookId);
    final b = _books[idx];
    _books[idx] = Book(
      id: b.id,
      userId: b.userId,
      title: b.title,
      authors: b.authors,
      totalPages: b.totalPages,
      medium: b.medium,
      status: b.status,
      createdAt: b.createdAt,
      updatedAt: b.updatedAt,
      currentBookmark: b.currentBookmark,
      hasVirtualCopy: true,
    );
    // Snippet-style alignment: end of "ledger filled with names"
    final full = chapterTexts.join();
    final anchor = 'ledger filled with names';
    _cutoff = full.indexOf(anchor) + anchor.length;
    copies[bookId] = _buildOverview(bookId);
  }

  int freeEbookFailuresRemaining = 0;

  @override
  Future<List<FreeEbookCandidate>> listFreeEbooks(String bookId) async {
    if (freeEbookFailuresRemaining > 0) {
      freeEbookFailuresRemaining--;
      throw Exception('Project Gutenberg search timed out after 25s.');
    }
    return freeEbooks;
  }

  @override
  Future<VirtualCopyOverview?> getVirtualCopy(String bookId) async =>
      copies.containsKey(bookId)
      ? overviewOverrides[bookId] ?? _buildOverview(bookId)
      : null;

  /// Overviews returned as they are, instead of built from the bookmarks.
  final overviewOverrides = <String, VirtualCopyOverview>{};

  @override
  Future<VirtualCopyOverview> linkVirtualCopyUrl(
    String bookId,
    String url, {
    VirtualCopySourceType sourceType = VirtualCopySourceType.url,
  }) async {
    lastLinkedUrl = url;
    _markLinked(bookId);
    return _buildOverview(bookId);
  }

  @override
  Future<VirtualCopyOverview> uploadVirtualCopy(
    String bookId, {
    required String fileName,
    required List<int> bytes,
  }) async {
    _markLinked(bookId);
    return _buildOverview(bookId);
  }

  @override
  Future<void> deleteVirtualCopy(String bookId) async {
    copies.remove(bookId);
  }

  /// Book files by book id, for the original-layout view.
  final files = <String, Uint8List>{};

  @override
  Future<Uint8List> downloadVirtualCopyFile(
    String bookId, {
    void Function(int received, int total)? onProgress,
  }) async {
    final file = files[bookId];
    if (file == null) throw StateError('No file for $bookId');
    onProgress?.call(file.length, file.length);
    return file;
  }

  @override
  Future<VirtualCopyOverview> calibratePdfOffset(
    String bookId,
    int offset,
  ) async => _buildOverview(bookId);

  @override
  Future<BookmarkAlignmentPreview> nudgeAlignment(
    String bookId,
    int direction,
  ) async {
    _cutoff = (direction > 0)
        ? chapterTexts[0].length + chapterTexts[1].length
        : chapterTexts[0].length;
    return _buildOverview(bookId).currentAlignment!;
  }

  @override
  Future<ChapterContentSlice> getChapterSlice(
    String bookId,
    int chapterIndex, {
    bool readAhead = false,
  }) async {
    final override = sliceOverrides[chapterIndex];
    if (override != null) return override;
    final ch = _buildOverview(bookId).chapters[chapterIndex];
    final text = chapterTexts[chapterIndex];
    final locked = !readAhead && _cutoff <= ch.startCharOffset;
    final truncated = !readAhead && !locked && _cutoff < ch.endCharOffset;
    final visible = locked
        ? ''
        : truncated
        ? text.substring(0, _cutoff - ch.startCharOffset)
        : text;
    return ChapterContentSlice(
      chapterIndex: chapterIndex,
      title: ch.title,
      visibleText: visible,
      isTruncatedAtBookmark: locked || truncated,
      isLockedBeyondBookmark: locked,
      startCharOffset: ch.startCharOffset,
      visibleEndCharOffset: ch.startCharOffset + visible.length,
      fullEndCharOffset: ch.endCharOffset,
    );
  }

  // --- Annotations & references (in-memory, Milestone 5) ---
  final List<Annotation> annotations = [];
  final List<ReferenceLink> references = [];
  int _seq = 0;
  String _id(String prefix) =>
      '$prefix-0000-4000-8000-${(++_seq).toString().padLeft(12, '0')}';

  List<Annotation> _withRefs(Iterable<Annotation> items) => [
    for (final a in items)
      Annotation(
        id: a.id,
        userId: a.userId,
        bookId: a.bookId,
        parentAnnotationId: a.parentAnnotationId,
        kind: a.kind,
        highlightedText: a.highlightedText,
        noteText: a.noteText,
        color: a.color,
        pageNumber: a.pageNumber,
        chapterIndex: a.chapterIndex,
        chapterLabel: a.chapterLabel,
        startCharOffset: a.startCharOffset,
        endCharOffset: a.endCharOffset,
        tags: a.tags,
        references: references
            .where((r) => r.sourceAnnotationId == a.id)
            .toList(),
        createdAt: a.createdAt,
        updatedAt: a.updatedAt,
      ),
  ];

  @override
  Future<List<Annotation>> listAnnotations(String bookId) async =>
      _withRefs(annotations.where((a) => a.bookId == bookId));

  CreateAnnotationRequest? lastCreateAnnotation;

  @override
  Future<Annotation> createAnnotation(
    String bookId,
    CreateAnnotationRequest request,
  ) async {
    lastCreateAnnotation = request;
    final now = DateTime.utc(2026, 12, 9, 12, _seq);
    var start = request.startCharOffset;
    var end = request.endCharOffset;
    var chapterIndex = request.chapterIndex;
    // Mimic server auto-anchoring of typed quotes.
    if (start == null &&
        request.highlightedText != null &&
        copies.containsKey(bookId)) {
      final full = chapterTexts.join();
      final idx = full.indexOf(request.highlightedText!.trim());
      if (idx >= 0) {
        start = idx;
        end = idx + request.highlightedText!.trim().length;
        var offset = 0;
        for (var i = 0; i < chapterTexts.length; i++) {
          if (idx >= offset) chapterIndex = i;
          offset += chapterTexts[i].length;
        }
      }
    }
    final a = Annotation(
      id: _id('aaaaaaaa'),
      userId: UserAccount.localOwnerId,
      bookId: bookId,
      parentAnnotationId: request.parentAnnotationId,
      kind: request.kind,
      highlightedText: request.highlightedText,
      noteText: request.noteText,
      color: request.kind == AnnotationKind.highlight
          ? (request.color ?? HighlightColor.amber)
          : request.color,
      pageNumber: request.pageNumber,
      chapterIndex: chapterIndex,
      chapterLabel: request.chapterLabel,
      startCharOffset: start,
      endCharOffset: end,
      tags: normalizeAnnotationTags(request.tags, noteText: request.noteText),
      createdAt: now,
      updatedAt: now,
    );
    annotations.add(a);
    return _withRefs([a]).single;
  }

  @override
  Future<Annotation> updateAnnotation(
    String bookId,
    String annotationId,
    Map<String, dynamic> patch,
  ) async {
    final i = annotations.indexWhere((a) => a.id == annotationId);
    final a = annotations[i];
    final note = patch.containsKey('noteText')
        ? patch['noteText'] as String?
        : a.noteText;
    annotations[i] = Annotation(
      id: a.id,
      userId: a.userId,
      bookId: a.bookId,
      parentAnnotationId: a.parentAnnotationId,
      kind: a.kind,
      highlightedText: patch['highlightedText'] as String? ?? a.highlightedText,
      noteText: note,
      color: HighlightColor.fromWire(patch['color'] as String?) ?? a.color,
      pageNumber: patch.containsKey('pageNumber')
          ? patch['pageNumber'] as int?
          : a.pageNumber,
      chapterIndex: a.chapterIndex,
      chapterLabel: a.chapterLabel,
      startCharOffset: a.startCharOffset,
      endCharOffset: a.endCharOffset,
      tags: normalizeAnnotationTags(
        (patch['tags'] as List<dynamic>? ?? a.tags).map((e) => '$e'),
        noteText: note,
      ),
      createdAt: a.createdAt,
      updatedAt: a.updatedAt,
    );
    return _withRefs([annotations[i]]).single;
  }

  @override
  Future<void> deleteAnnotation(String bookId, String annotationId) async {
    final doomed = <String>{annotationId};
    var grew = true;
    while (grew) {
      final before = doomed.length;
      doomed.addAll(
        annotations
            .where((a) => doomed.contains(a.parentAnnotationId))
            .map((a) => a.id),
      );
      grew = doomed.length != before;
    }
    annotations.removeWhere((a) => doomed.contains(a.id));
    references.removeWhere((r) => doomed.contains(r.sourceAnnotationId));
  }

  @override
  Future<List<AnnotationSearchHit>> searchAnnotations({
    String? query,
    String? tag,
  }) async {
    final q = query?.toLowerCase();
    return [
      for (final a in _withRefs(annotations))
        if ((q != null &&
                ('${a.highlightedText} ${a.noteText}').toLowerCase().contains(
                  q,
                )) ||
            (tag != null && a.tags.contains(tag)))
          AnnotationSearchHit(
            annotation: a,
            bookTitle: _books.firstWhere((b) => b.id == a.bookId).title,
          ),
    ];
  }

  ReferenceLink _decorate(ReferenceLink r) {
    final target = _books.where((b) => b.id == r.targetBookId).firstOrNull;
    return ReferenceLink(
      id: r.id,
      userId: r.userId,
      sourceBookId: r.sourceBookId,
      sourceAnnotationId: r.sourceAnnotationId,
      refType: r.refType,
      relationLabel: r.relationLabel,
      targetBookId: r.targetBookId,
      targetAnnotationId: r.targetAnnotationId,
      targetPageNumber: r.targetPageNumber,
      citationLocator: r.citationLocator,
      externalTitle: r.externalTitle,
      externalAuthors: r.externalAuthors,
      externalIsbn: r.externalIsbn,
      externalGoogleBooksId: r.externalGoogleBooksId,
      externalUrl: r.externalUrl,
      note: r.note,
      createdAt: r.createdAt,
      updatedAt: r.updatedAt,
      targetBookTitle: target?.title,
    );
  }

  @override
  Future<List<ReferenceLink>> listBookReferences(String bookId) async => [
    for (final r in references)
      if (r.sourceBookId == bookId && r.sourceAnnotationId == null) r,
  ];

  @override
  Future<List<Backlink>> listBacklinks(String bookId) async => [
    for (final r in references)
      if (r.targetBookId == bookId)
        Backlink(
          link: r,
          sourceBookTitle: _books
              .firstWhere((b) => b.id == r.sourceBookId)
              .title,
          sourceAnnotation: _withRefs(
            annotations.where((a) => a.id == r.sourceAnnotationId),
          ).firstOrNull,
        ),
  ];

  @override
  Future<ReferenceLink> createReference(CreateReferenceRequest request) async {
    final now = DateTime.utc(2026, 12, 9);
    final link = _decorate(
      ReferenceLink(
        id: _id('bbbbbbbb'),
        userId: UserAccount.localOwnerId,
        sourceBookId: request.sourceBookId,
        sourceAnnotationId: request.sourceAnnotationId,
        refType: request.refType,
        relationLabel: request.relationLabel,
        targetBookId: request.targetBookId,
        targetAnnotationId: request.targetAnnotationId,
        targetPageNumber: request.targetPageNumber,
        citationLocator: request.citationLocator,
        externalTitle: request.externalTitle,
        externalAuthors: request.externalAuthors,
        externalIsbn: request.externalIsbn,
        externalGoogleBooksId: request.externalGoogleBooksId,
        externalUrl: request.externalUrl,
        note: request.note,
        createdAt: now,
        updatedAt: now,
      ),
    );
    references.add(link);
    return link;
  }

  @override
  Future<void> deleteReference(String referenceId) async {
    references.removeWhere((r) => r.id == referenceId);
  }

  @override
  Future<PromotedReference> promoteReference(String referenceId) async {
    final i = references.indexWhere((r) => r.id == referenceId);
    final r = references[i];
    final book = await createBook(
      CreateBookRequest(title: r.externalTitle!, authors: [?r.externalAuthors]),
    );
    references[i] = _decorate(
      ReferenceLink(
        id: r.id,
        userId: r.userId,
        sourceBookId: r.sourceBookId,
        sourceAnnotationId: r.sourceAnnotationId,
        refType: ReferenceType.shelfBook,
        relationLabel: r.relationLabel,
        targetBookId: book.id,
        externalTitle: r.externalTitle,
        externalAuthors: r.externalAuthors,
        note: r.note,
        createdAt: r.createdAt,
        updatedAt: r.updatedAt,
      ),
    );
    return PromotedReference(
      reference: references[i],
      book: book,
      alreadyOnShelf: false,
    );
  }

  // --- AI settings & summaries (Milestone 6) ---------------------------------

  UserAiSettings aiSettings = UserAiSettings(
    userId: UserAccount.localOwnerId,
    preferredProvider: 'gemini',
    preferredModel: AiModels.defaultGeminiModel,
    hasByokKey: false,
    hasServerFallbackKey: false,
    updatedAt: DateTime.utc(2026, 12, 10),
  );
  final List<UpdateAiSettingsRequest> aiSettingsUpdates = [];
  AiConnectionTestResult aiTestResult = const AiConnectionTestResult(
    ok: true,
    message: 'Connected to gemini-3.7-flash',
    modelId: 'gemini-3.7-flash',
    latencyMs: 420,
  );

  final Map<String, List<Summary>> summariesByBook = {};
  final List<({String bookId, SummaryScope scope, bool refresh})>
  summaryRequests = [];

  /// Server errors to answer with, per scope: `(status, code, message)`.
  final Map<SummaryScope, (int, String, String)> summaryErrors = {};

  @override
  Future<UserAiSettings> getAiSettings() async => aiSettings;

  @override
  Future<UserAiSettings> updateAiSettings(UpdateAiSettingsRequest r) async {
    aiSettingsUpdates.add(r);
    final key = r.apiKey;
    final hasKey = r.clearApiKey
        ? false
        : (key != null || aiSettings.hasByokKey);
    aiSettings = UserAiSettings(
      userId: aiSettings.userId,
      preferredProvider: r.preferredProvider ?? aiSettings.preferredProvider,
      preferredModel: r.preferredModel ?? aiSettings.preferredModel,
      hasByokKey: hasKey,
      hasServerFallbackKey: aiSettings.hasServerFallbackKey,
      byokKeyHint: !hasKey
          ? null
          : key != null
          ? '…${key.substring(key.length - 4)}'
          : aiSettings.byokKeyHint,
      updatedAt: DateTime.utc(2026, 12, 10, 1),
    );
    return aiSettings;
  }

  @override
  Future<AiConnectionTestResult> testAiConnection() async => aiTestResult;

  @override
  Future<List<Summary>> listSummaries(String bookId) async =>
      List.of(summariesByBook[bookId] ?? const []);

  final glossaryByBook = <String, List<GlossaryEntry>>{};
  final glossaryRequests = <({String bookId, String term})>[];

  /// Error to answer lookups with: (status, code, message).
  (int, String, String)? glossaryError;

  @override
  Future<List<GlossaryEntry>> listGlossary(String bookId) async =>
      List.of(glossaryByBook[bookId] ?? const []);

  @override
  Future<GlossaryEntry> lookupGlossary(
    String bookId,
    String term, {
    bool refresh = false,
  }) async {
    glossaryRequests.add((bookId: bookId, term: term));
    final error = glossaryError;
    if (error != null) {
      final options = RequestOptions(path: '/api/books/$bookId/glossary');
      throw DioException(
        requestOptions: options,
        type: DioExceptionType.badResponse,
        response: Response(
          requestOptions: options,
          statusCode: error.$1,
          data: {'error': error.$3, 'code': error.$2},
        ),
      );
    }
    final entry = GlossaryEntry(
      id: 'gl-${glossaryRequests.length}',
      bookId: bookId,
      term: term,
      contentMarkdown: '**$term** is someone you met in chapter 1.',
      maxCharOffset: 500,
      mentionCount: 3,
      firstChapterIndex: 0,
      firstChapterTitle: 'Chapter 1. The Letter',
      createdAt: DateTime.utc(2026, 12, 11),
    );
    glossaryByBook[bookId] = [
      entry,
      ...?glossaryByBook[bookId]?.where((e) => e.term != term),
    ];
    return entry;
  }

  @override
  Future<Summary> generateSummary(
    String bookId,
    SummaryScope scope, {
    bool refresh = false,
  }) async {
    summaryRequests.add((bookId: bookId, scope: scope, refresh: refresh));
    final error = summaryErrors[scope];
    if (error != null) {
      final options = RequestOptions(path: '/api/books/$bookId/summaries');
      throw DioException(
        requestOptions: options,
        type: DioExceptionType.badResponse,
        response: Response(
          requestOptions: options,
          statusCode: error.$1,
          data: {'error': error.$3, 'code': error.$2},
        ),
      );
    }
    final n = summaryRequests.length;
    final summary = Summary(
      id: 'sum-$n',
      userId: UserAccount.localOwnerId,
      bookId: bookId,
      scope: scope,
      chapterIndex: 1,
      chapterTitle: 'Chapter 2. The Ledger',
      coveredChapterCount: scope == SummaryScope.upToBookmark ? 2 : 1,
      maxCharOffset: 500,
      contentMarkdown: switch (scope) {
        SummaryScope.currentChapter =>
          'Mara finds the **lantern** still burning.\n\n- The miller is gone\n- The cellar door is open',
        SummaryScope.upToBookmark =>
          '## Story so far\nMara delivers a letter (version $n).\n\n## Where you left off\nIn the cellar.',
        SummaryScope.sessionDelta =>
          '## Last session\n- Mara returns to the mill\n\n## Where you left off\nThe ledger.',
      },
      modelId: aiSettings.preferredModel,
      createdAt: DateTime.utc(2026, 12, 10, 2),
    );
    final list = summariesByBook.putIfAbsent(bookId, () => [])
      ..removeWhere((s) => s.scope == scope)
      ..add(summary);
    assert(list.isNotEmpty);
    return summary;
  }

  // --- Retention trivia (Milestone 7) ----------------------------------------

  final Map<String, List<TriviaSession>> triviaByBook = {};
  final List<({String bookId, TriviaMode mode})> triviaRequests = [];

  /// (status, code, message) to fail quiz generation with.
  (int, String, String)? triviaError;

  /// Correct option per question order; defaults to 1.
  List<int> triviaAnswers = const [1, 2, 0];

  final Map<String, TriviaSession> _triviaFull = {};

  @override
  Future<List<TriviaSession>> listTrivia(String bookId) async =>
      List.of(triviaByBook[bookId] ?? const []);

  @override
  Future<TriviaSession> generateTrivia(String bookId, TriviaMode mode) async {
    triviaRequests.add((bookId: bookId, mode: mode));
    final error = triviaError;
    if (error != null) {
      final options = RequestOptions(path: '/api/books/$bookId/trivia');
      throw DioException(
        requestOptions: options,
        type: DioExceptionType.badResponse,
        response: Response(
          requestOptions: options,
          statusCode: error.$1,
          data: {'error': error.$3, 'code': error.$2},
        ),
      );
    }
    final id = 'quiz-${triviaRequests.length}';
    final full = TriviaSession(
      id: id,
      userId: UserAccount.localOwnerId,
      bookId: bookId,
      mode: mode,
      fromPage: mode == TriviaMode.preShelf ? 30 : 1,
      toPage: 70,
      totalQuestions: triviaAnswers.length,
      correctCount: 0,
      createdAt: DateTime.utc(2026, 12, 10, 3),
      questions: [
        for (var i = 0; i < triviaAnswers.length; i++)
          TriviaQuestion(
            id: '$id-q$i',
            sessionId: id,
            questionOrder: i,
            questionText: 'Question ${i + 1}: what did Mara find?',
            options: ['Option A$i', 'Option B$i', 'Option C$i', 'Option D$i'],
            correctOptionIndex: triviaAnswers[i],
            explanation: 'Because the text says so ($i).',
            chapterLabel: 'Chapter 2. The Ledger',
          ),
      ],
    );
    _triviaFull[id] = full;
    triviaByBook.putIfAbsent(bookId, () => []).insert(0, _hidden(full));
    return _hidden(full);
  }

  @override
  Future<TriviaSession> answerTrivia(
    String sessionId,
    String questionId,
    int selectedOptionIndex,
  ) async {
    final full = _triviaFull[sessionId]!;
    final questions = [
      for (final q in full.questions)
        q.id == questionId && q.selectedOptionIndex == null
            ? TriviaQuestion(
                id: q.id,
                sessionId: q.sessionId,
                questionOrder: q.questionOrder,
                questionText: q.questionText,
                options: q.options,
                correctOptionIndex: q.correctOptionIndex,
                selectedOptionIndex: selectedOptionIndex,
                explanation: q.explanation,
                chapterLabel: q.chapterLabel,
              )
            : q,
    ];
    final answered = questions.where((q) => q.isAnswered).length;
    final updated = TriviaSession(
      id: full.id,
      userId: full.userId,
      bookId: full.bookId,
      mode: full.mode,
      fromPage: full.fromPage,
      toPage: full.toPage,
      totalQuestions: full.totalQuestions,
      correctCount: questions.where((q) => q.isCorrect).length,
      completedAt: answered == questions.length
          ? DateTime.utc(2026, 12, 10, 4)
          : null,
      createdAt: full.createdAt,
      questions: questions,
    );
    _triviaFull[sessionId] = updated;
    final list = triviaByBook[full.bookId]!;
    list[list.indexWhere((s) => s.id == sessionId)] = _hidden(updated);
    return _hidden(updated);
  }

  /// What the server returns: answers hidden until answered.
  TriviaSession _hidden(TriviaSession s) => TriviaSession(
    id: s.id,
    userId: s.userId,
    bookId: s.bookId,
    mode: s.mode,
    fromPage: s.fromPage,
    toPage: s.toPage,
    totalQuestions: s.totalQuestions,
    correctCount: s.correctCount,
    completedAt: s.completedAt,
    createdAt: s.createdAt,
    questions: [
      for (final q in s.questions)
        TriviaQuestion(
          id: q.id,
          sessionId: q.sessionId,
          questionOrder: q.questionOrder,
          questionText: q.questionText,
          options: q.options,
          correctOptionIndex: q.isAnswered ? q.correctOptionIndex : null,
          selectedOptionIndex: q.selectedOptionIndex,
          explanation: q.isAnswered ? q.explanation : null,
          chapterLabel: q.chapterLabel,
        ),
    ],
  );

  // Search the shelf by idea
  /// The next answers to [searchIdeas]; by default each search finds the
  /// books whose title or description shares a word with the idea.
  IdeaSearchResponse Function(String query, bool includeUnread)? ideaSearch;
  final List<({String query, bool includeUnread})> ideaSearches = [];
  IdeaIndexStatus ideaIndexStatus = const IdeaIndexStatus(
    totalPieces: 0,
    embeddedPieces: 0,
  );

  @override
  Future<IdeaSearchResponse> searchIdeas(
    String query, {
    bool includeUnread = false,
  }) async {
    ideaSearches.add((query: query, includeUnread: includeUnread));
    final custom = ideaSearch;
    if (custom != null) return custom(query, includeUnread);
    final words = query.toLowerCase().split(RegExp(r'\s+'));
    return IdeaSearchResponse(
      query: query,
      semantic: true,
      includeUnread: includeUnread,
      indexStatus: ideaIndexStatus,
      results: [
        for (final b in _books)
          if (words.any(
            (w) =>
                w.length > 2 &&
                '${b.title} ${b.description}'.toLowerCase().contains(w),
          ))
            IdeaBookResult(
              book: b,
              relevance: 1,
              matches: [
                IdeaMatch(
                  sourceType: IdeaSourceType.bookSynopsis,
                  snippet: b.description ?? b.title,
                  relevance: 1,
                  matchedBy: IdeaMatchKind.meaning,
                ),
              ],
            ),
      ],
    );
  }

  @override
  Future<IdeaIndexStatus> getIdeaIndexStatus() async => ideaIndexStatus;
}
