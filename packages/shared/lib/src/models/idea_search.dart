import 'book.dart';

/// Where a match for an idea search comes from.
enum IdeaSourceType {
  /// The book's title, authors and description.
  bookSynopsis('book_synopsis'),

  /// A ~400-word passage of the book's virtual copy.
  passage('virtual_chunk'),

  /// One of the reader's highlights or notes.
  annotation('annotation');

  const IdeaSourceType(this.wireValue);
  final String wireValue;

  static IdeaSourceType fromWire(String? value) => IdeaSourceType.values
      .firstWhere((t) => t.wireValue == value, orElse: () => passage);
}

/// How a piece matched: by meaning (embeddings), by its words (keyword
/// search), or both.
enum IdeaMatchKind {
  meaning('meaning'),
  words('words'),
  both('both');

  const IdeaMatchKind(this.wireValue);
  final String wireValue;

  static IdeaMatchKind fromWire(String? value) => IdeaMatchKind.values
      .firstWhere((k) => k.wireValue == value, orElse: () => meaning);
}

/// One passage, note or synopsis that matched the described idea.
class IdeaMatch {
  const IdeaMatch({
    required this.sourceType,
    required this.snippet,
    required this.relevance,
    required this.matchedBy,
    this.chapterIndex,
    this.chapterTitle,
    this.pageNumber,
    this.annotationId,
    this.startCharOffset,
    this.endCharOffset,
  });

  final IdeaSourceType sourceType;

  /// A short piece of the matching text, around the best-matching part.
  final String snippet;

  /// 0–1, relative to the best match of the whole search.
  final double relevance;
  final IdeaMatchKind matchedBy;
  final int? chapterIndex;
  final String? chapterTitle;
  final int? pageNumber;
  final String? annotationId;

  /// Book-wide offsets into the virtual copy text, for passages and
  /// anchored highlights.
  final int? startCharOffset;
  final int? endCharOffset;

  factory IdeaMatch.fromJson(Map<String, dynamic> json) => IdeaMatch(
    sourceType: IdeaSourceType.fromWire(json['sourceType'] as String?),
    snippet: json['snippet'] as String? ?? '',
    relevance: (json['relevance'] as num?)?.toDouble() ?? 0,
    matchedBy: IdeaMatchKind.fromWire(json['matchedBy'] as String?),
    chapterIndex: json['chapterIndex'] as int?,
    chapterTitle: json['chapterTitle'] as String?,
    pageNumber: json['pageNumber'] as int?,
    annotationId: json['annotationId'] as String?,
    startCharOffset: json['startCharOffset'] as int?,
    endCharOffset: json['endCharOffset'] as int?,
  );

  Map<String, dynamic> toJson() => {
    'sourceType': sourceType.wireValue,
    'snippet': snippet,
    'relevance': relevance,
    'matchedBy': matchedBy.wireValue,
    'chapterIndex': chapterIndex,
    'chapterTitle': chapterTitle,
    'pageNumber': pageNumber,
    'annotationId': annotationId,
    'startCharOffset': startCharOffset,
    'endCharOffset': endCharOffset,
  };
}

/// A book on the shelf that matches the described idea, with its best
/// matching passages and notes.
class IdeaBookResult {
  const IdeaBookResult({
    required this.book,
    required this.relevance,
    this.matches = const [],
    this.hiddenUnreadCount = 0,
  });

  final Book book;

  /// 0–1, relative to the best book of the search.
  final double relevance;
  final List<IdeaMatch> matches;

  /// Strong matches in this book past the reader's bookmark, left out
  /// because unread passages are hidden.
  final int hiddenUnreadCount;

  factory IdeaBookResult.fromJson(Map<String, dynamic> json) => IdeaBookResult(
    book: Book.fromJson(json['book'] as Map<String, dynamic>),
    relevance: (json['relevance'] as num?)?.toDouble() ?? 0,
    matches: (json['matches'] as List<dynamic>? ?? const [])
        .map((m) => IdeaMatch.fromJson(m as Map<String, dynamic>))
        .toList(),
    hiddenUnreadCount: json['hiddenUnreadCount'] as int? ?? 0,
  );

  Map<String, dynamic> toJson() => {
    'book': book.toJson(),
    'relevance': relevance,
    'matches': matches.map((m) => m.toJson()).toList(),
    'hiddenUnreadCount': hiddenUnreadCount,
  };
}

/// How far the shelf's idea index has got.
class IdeaIndexStatus {
  const IdeaIndexStatus({
    required this.totalPieces,
    required this.embeddedPieces,
    this.indexing = false,
    this.lastError,
  });

  /// Searchable pieces (synopses, passages, notes) on the shelf.
  final int totalPieces;

  /// Pieces the embedding model has read, so they match by meaning.
  final int embeddedPieces;

  /// The server is embedding pieces right now.
  final bool indexing;

  /// Why embedding last stopped, e.g. no API key or a rate limit.
  final String? lastError;

  bool get complete => embeddedPieces >= totalPieces;

  /// 0–1.
  double get progress =>
      totalPieces == 0 ? 1 : (embeddedPieces / totalPieces).clamp(0.0, 1.0);

  factory IdeaIndexStatus.fromJson(Map<String, dynamic> json) =>
      IdeaIndexStatus(
        totalPieces: json['totalPieces'] as int? ?? 0,
        embeddedPieces: json['embeddedPieces'] as int? ?? 0,
        indexing: json['indexing'] as bool? ?? false,
        lastError: json['lastError'] as String?,
      );

  Map<String, dynamic> toJson() => {
    'totalPieces': totalPieces,
    'embeddedPieces': embeddedPieces,
    'indexing': indexing,
    'lastError': lastError,
  };
}

/// The answer to `GET /api/search/ideas`.
class IdeaSearchResponse {
  const IdeaSearchResponse({
    required this.query,
    required this.results,
    required this.semantic,
    required this.includeUnread,
    required this.indexStatus,
    this.hiddenUnreadCount = 0,
    this.notice,
  });

  final String query;

  /// Best book first.
  final List<IdeaBookResult> results;

  /// True when matching by meaning ran; false when only words were matched
  /// (no API key, the model failed, or nothing is embedded yet).
  final bool semantic;

  /// Whether passages past the reader's bookmarks were searched.
  final bool includeUnread;

  /// Strong matches across the shelf left out because they are past the
  /// reader's bookmark.
  final int hiddenUnreadCount;
  final IdeaIndexStatus indexStatus;

  /// Why results may be incomplete, for showing to the reader.
  final String? notice;

  factory IdeaSearchResponse.fromJson(Map<String, dynamic> json) =>
      IdeaSearchResponse(
        query: json['query'] as String? ?? '',
        results: (json['results'] as List<dynamic>? ?? const [])
            .map((r) => IdeaBookResult.fromJson(r as Map<String, dynamic>))
            .toList(),
        semantic: json['semantic'] as bool? ?? false,
        includeUnread: json['includeUnread'] as bool? ?? false,
        hiddenUnreadCount: json['hiddenUnreadCount'] as int? ?? 0,
        indexStatus: IdeaIndexStatus.fromJson(
          json['indexStatus'] as Map<String, dynamic>? ?? const {},
        ),
        notice: json['notice'] as String?,
      );

  Map<String, dynamic> toJson() => {
    'query': query,
    'results': results.map((r) => r.toJson()).toList(),
    'semantic': semantic,
    'includeUnread': includeUnread,
    'hiddenUnreadCount': hiddenUnreadCount,
    'indexStatus': indexStatus.toJson(),
    'notice': notice,
  };
}
