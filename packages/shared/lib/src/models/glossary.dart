/// A spoiler-free "Who is this again?" answer about a name or idea in a
/// book, built only from the text before the reader's bookmark.
class GlossaryEntry {
  const GlossaryEntry({
    required this.id,
    required this.bookId,
    required this.term,
    required this.contentMarkdown,
    required this.maxCharOffset,
    required this.mentionCount,
    required this.createdAt,
    this.firstCharOffset,
    this.firstChapterIndex,
    this.firstChapterTitle,
    this.modelId,
    this.isStale = false,
    this.fromCache = false,
  });

  final String id;
  final String bookId;

  /// The name or idea as the reader asked about it.
  final String term;
  final String contentMarkdown;

  /// Built from the text before this book-wide offset (the bookmark).
  final int maxCharOffset;

  /// How often the term comes up before the bookmark.
  final int mentionCount;

  /// Where the term first comes up.
  final int? firstCharOffset;
  final int? firstChapterIndex;
  final String? firstChapterTitle;

  final String? modelId;
  final DateTime createdAt;

  /// The bookmark has moved on since this was built.
  final bool isStale;

  /// Returned from storage instead of asking the model again.
  final bool fromCache;

  factory GlossaryEntry.fromJson(Map<String, dynamic> json) => GlossaryEntry(
    id: json['id'] as String,
    bookId: json['bookId'] as String,
    term: json['term'] as String,
    contentMarkdown: json['contentMarkdown'] as String,
    maxCharOffset: json['maxCharOffset'] as int,
    mentionCount: json['mentionCount'] as int,
    firstCharOffset: json['firstCharOffset'] as int?,
    firstChapterIndex: json['firstChapterIndex'] as int?,
    firstChapterTitle: json['firstChapterTitle'] as String?,
    modelId: json['modelId'] as String?,
    createdAt: DateTime.parse(json['createdAt'] as String),
    isStale: json['isStale'] as bool? ?? false,
    fromCache: json['fromCache'] as bool? ?? false,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'bookId': bookId,
    'term': term,
    'contentMarkdown': contentMarkdown,
    'maxCharOffset': maxCharOffset,
    'mentionCount': mentionCount,
    'firstCharOffset': firstCharOffset,
    'firstChapterIndex': firstChapterIndex,
    'firstChapterTitle': firstChapterTitle,
    'modelId': modelId,
    'createdAt': createdAt.toUtc().toIso8601String(),
    'isStale': isStale,
    'fromCache': fromCache,
  };

  GlossaryEntry copyWith({bool? isStale, bool? fromCache}) => GlossaryEntry(
    id: id,
    bookId: bookId,
    term: term,
    contentMarkdown: contentMarkdown,
    maxCharOffset: maxCharOffset,
    mentionCount: mentionCount,
    firstCharOffset: firstCharOffset,
    firstChapterIndex: firstChapterIndex,
    firstChapterTitle: firstChapterTitle,
    modelId: modelId,
    createdAt: createdAt,
    isStale: isStale ?? this.isStale,
    fromCache: fromCache ?? this.fromCache,
  );
}
