enum BookmarkResolutionMethod {
  snippet('snippet'),
  pdfPage('pdf_page'),
  chapter('chapter'),
  proportional('proportional'),

  /// Position adjusted by hand with Earlier/Later nudges.
  manual('manual');

  const BookmarkResolutionMethod(this.wireValue);
  final String wireValue;

  static BookmarkResolutionMethod? fromWire(String? value) {
    if (value == null) return null;
    for (final method in BookmarkResolutionMethod.values) {
      if (method.wireValue == value) return method;
    }
    return null;
  }
}

class Bookmark {
  const Bookmark({
    required this.id,
    required this.userId,
    required this.bookId,
    required this.pageNumber,
    required this.isCurrent,
    required this.createdAt,
    required this.updatedAt,
    this.progressFraction,
    this.chapterIndex,
    this.anchorSnippet,
    this.resolvedCharOffset,
    this.resolutionMethod,
    this.note,
  });

  final String id;
  final String userId;
  final String bookId;
  final int pageNumber;
  final double? progressFraction;
  final int? chapterIndex;
  final String? anchorSnippet;
  final int? resolvedCharOffset;
  final BookmarkResolutionMethod? resolutionMethod;
  final String? note;
  final bool isCurrent;
  final DateTime createdAt;
  final DateTime updatedAt;

  factory Bookmark.fromJson(Map<String, dynamic> json) {
    return Bookmark(
      id: json['id'] as String,
      userId: json['userId'] as String,
      bookId: json['bookId'] as String,
      pageNumber: json['pageNumber'] as int,
      progressFraction: (json['progressFraction'] as num?)?.toDouble(),
      chapterIndex: json['chapterIndex'] as int?,
      anchorSnippet: json['anchorSnippet'] as String?,
      resolvedCharOffset: json['resolvedCharOffset'] as int?,
      resolutionMethod: BookmarkResolutionMethod.fromWire(
        json['resolutionMethod'] as String?,
      ),
      note: json['note'] as String?,
      isCurrent: json['isCurrent'] as bool? ?? false,
      createdAt: DateTime.parse(json['createdAt'] as String),
      updatedAt: DateTime.parse(json['updatedAt'] as String),
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'userId': userId,
    'bookId': bookId,
    'pageNumber': pageNumber,
    'progressFraction': progressFraction,
    'chapterIndex': chapterIndex,
    'anchorSnippet': anchorSnippet,
    'resolvedCharOffset': resolvedCharOffset,
    'resolutionMethod': resolutionMethod?.wireValue,
    'note': note,
    'isCurrent': isCurrent,
    'createdAt': createdAt.toUtc().toIso8601String(),
    'updatedAt': updatedAt.toUtc().toIso8601String(),
  };
}

class CreateBookmarkRequest {
  const CreateBookmarkRequest({
    required this.pageNumber,
    this.progressFraction,
    this.chapterIndex,
    this.anchorSnippet,
    this.note,
    this.markFinished = false,
    this.shelve = true,
    this.charOffset,
  });

  final int pageNumber;
  final double? progressFraction;
  final int? chapterIndex;
  final String? anchorSnippet;
  final String? note;
  final bool markFinished;

  /// When true (default for "Bookmark and Shelve"), places the book back on
  /// the shelf (`paused`) unless [markFinished] is true. When false, keeps the
  /// book in active `reading` status.
  final bool shelve;

  /// Where the reader stopped in the virtual copy's text, when saved from
  /// a reader view. The server keeps the words just before it as the
  /// anchor phrase, so the bookmark lands there exactly.
  final int? charOffset;

  factory CreateBookmarkRequest.fromJson(Map<String, dynamic> json) {
    return CreateBookmarkRequest(
      pageNumber: json['pageNumber'] as int,
      progressFraction: (json['progressFraction'] as num?)?.toDouble(),
      chapterIndex: json['chapterIndex'] as int?,
      anchorSnippet: json['anchorSnippet'] as String?,
      note: json['note'] as String?,
      markFinished: json['markFinished'] as bool? ?? false,
      shelve: json['shelve'] as bool? ?? true,
      charOffset: json['charOffset'] as int?,
    );
  }

  Map<String, dynamic> toJson() => {
    'pageNumber': pageNumber,
    'progressFraction': progressFraction,
    'chapterIndex': chapterIndex,
    'anchorSnippet': anchorSnippet,
    'note': note,
    'markFinished': markFinished,
    'shelve': shelve,
    if (charOffset != null) 'charOffset': charOffset,
  };

  CreateBookmarkRequest withAnchorSnippet(String? snippet) =>
      CreateBookmarkRequest(
        pageNumber: pageNumber,
        progressFraction: progressFraction,
        chapterIndex: chapterIndex,
        anchorSnippet: snippet,
        note: note,
        markFinished: markFinished,
        shelve: shelve,
        charOffset: charOffset,
      );
}
