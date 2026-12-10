import 'bookmark.dart';

enum BookMedium {
  physical('physical'),
  ebook('ebook');

  const BookMedium(this.wireValue);
  final String wireValue;

  static BookMedium fromWire(String? value) {
    return BookMedium.values.firstWhere(
      (e) => e.wireValue == value,
      orElse: () => BookMedium.physical,
    );
  }
}

enum ReadingStatus {
  toRead('to_read'),
  reading('reading'),
  paused('paused'),
  finished('finished');

  const ReadingStatus(this.wireValue);
  final String wireValue;

  static ReadingStatus fromWire(String? value) {
    return ReadingStatus.values.firstWhere(
      (e) => e.wireValue == value,
      orElse: () => ReadingStatus.toRead,
    );
  }
}

class Book {
  const Book({
    required this.id,
    required this.userId,
    required this.title,
    required this.authors,
    required this.medium,
    required this.status,
    required this.createdAt,
    required this.updatedAt,
    this.googleBooksId,
    this.isbn13,
    this.isbn10,
    this.subtitle,
    this.description,
    this.coverUrl,
    this.cachedCoverPath,
    this.totalPages,
    this.lastReadAt,
    this.currentBookmark,
    this.hasVirtualCopy = false,
  });

  final String id;
  final String userId;
  final String? googleBooksId;
  final String? isbn13;
  final String? isbn10;
  final String title;
  final String? subtitle;
  final List<String> authors;
  final String? description;
  final String? coverUrl;
  final String? cachedCoverPath;
  final int? totalPages;
  final BookMedium medium;
  final ReadingStatus status;
  final DateTime? lastReadAt;
  final DateTime createdAt;
  final DateTime updatedAt;
  final Bookmark? currentBookmark;
  final bool hasVirtualCopy;

  double? get progressFraction {
    final bookmark = currentBookmark;
    if (bookmark == null) return status == ReadingStatus.finished ? 1.0 : null;
    if (bookmark.progressFraction != null) return bookmark.progressFraction;
    if (totalPages != null && totalPages! > 0) {
      return (bookmark.pageNumber / totalPages!).clamp(0.0, 1.0);
    }
    return null;
  }

  factory Book.fromJson(Map<String, dynamic> json) {
    return Book(
      id: json['id'] as String,
      userId: json['userId'] as String,
      googleBooksId: json['googleBooksId'] as String?,
      isbn13: json['isbn13'] as String?,
      isbn10: json['isbn10'] as String?,
      title: json['title'] as String,
      subtitle: json['subtitle'] as String?,
      authors: (json['authors'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .toList(),
      description: json['description'] as String?,
      coverUrl: json['coverUrl'] as String?,
      cachedCoverPath: json['cachedCoverPath'] as String?,
      totalPages: json['totalPages'] as int?,
      medium: BookMedium.fromWire(json['medium'] as String?),
      status: ReadingStatus.fromWire(json['status'] as String?),
      lastReadAt: json['lastReadAt'] != null
          ? DateTime.parse(json['lastReadAt'] as String)
          : null,
      createdAt: DateTime.parse(json['createdAt'] as String),
      updatedAt: DateTime.parse(json['updatedAt'] as String),
      currentBookmark: json['currentBookmark'] != null
          ? Bookmark.fromJson(json['currentBookmark'] as Map<String, dynamic>)
          : null,
      hasVirtualCopy: json['hasVirtualCopy'] as bool? ?? false,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'userId': userId,
    'googleBooksId': googleBooksId,
    'isbn13': isbn13,
    'isbn10': isbn10,
    'title': title,
    'subtitle': subtitle,
    'authors': authors,
    'description': description,
    'coverUrl': coverUrl,
    'cachedCoverPath': cachedCoverPath,
    'totalPages': totalPages,
    'medium': medium.wireValue,
    'status': status.wireValue,
    'lastReadAt': lastReadAt?.toUtc().toIso8601String(),
    'createdAt': createdAt.toUtc().toIso8601String(),
    'updatedAt': updatedAt.toUtc().toIso8601String(),
    'currentBookmark': currentBookmark?.toJson(),
    'hasVirtualCopy': hasVirtualCopy,
  };
}

class CreateBookRequest {
  const CreateBookRequest({
    required this.title,
    this.authors = const [],
    this.googleBooksId,
    this.isbn13,
    this.isbn10,
    this.subtitle,
    this.description,
    this.coverUrl,
    this.totalPages,
    this.medium = BookMedium.physical,
    this.status = ReadingStatus.toRead,
  });

  final String title;
  final List<String> authors;
  final String? googleBooksId;
  final String? isbn13;
  final String? isbn10;
  final String? subtitle;
  final String? description;
  final String? coverUrl;
  final int? totalPages;
  final BookMedium medium;
  final ReadingStatus status;

  factory CreateBookRequest.fromJson(Map<String, dynamic> json) {
    return CreateBookRequest(
      title: (json['title'] as String).trim(),
      authors: (json['authors'] as List<dynamic>? ?? const [])
          .map((e) => e.toString().trim())
          .where((e) => e.isNotEmpty)
          .toList(),
      googleBooksId: json['googleBooksId'] as String?,
      isbn13: json['isbn13'] as String?,
      isbn10: json['isbn10'] as String?,
      subtitle: json['subtitle'] as String?,
      description: json['description'] as String?,
      coverUrl: json['coverUrl'] as String?,
      totalPages: json['totalPages'] as int?,
      medium: BookMedium.fromWire(json['medium'] as String?),
      status: ReadingStatus.fromWire(json['status'] as String?),
    );
  }

  Map<String, dynamic> toJson() => {
    'title': title,
    'authors': authors,
    'googleBooksId': googleBooksId,
    'isbn13': isbn13,
    'isbn10': isbn10,
    'subtitle': subtitle,
    'description': description,
    'coverUrl': coverUrl,
    'totalPages': totalPages,
    'medium': medium.wireValue,
    'status': status.wireValue,
  };
}

class UpdateBookRequest {
  const UpdateBookRequest({
    this.title,
    this.subtitle,
    this.authors,
    this.description,
    this.coverUrl,
    this.totalPages,
    this.medium,
    this.status,
  });

  final String? title;
  final String? subtitle;
  final List<String>? authors;
  final String? description;
  final String? coverUrl;
  final int? totalPages;
  final BookMedium? medium;
  final ReadingStatus? status;

  factory UpdateBookRequest.fromJson(Map<String, dynamic> json) {
    return UpdateBookRequest(
      title: (json['title'] as String?)?.trim(),
      subtitle: json['subtitle'] as String?,
      authors: json['authors'] != null
          ? (json['authors'] as List<dynamic>)
                .map((e) => e.toString().trim())
                .where((e) => e.isNotEmpty)
                .toList()
          : null,
      description: json['description'] as String?,
      coverUrl: json['coverUrl'] as String?,
      totalPages: json['totalPages'] as int?,
      medium: json['medium'] != null
          ? BookMedium.fromWire(json['medium'] as String?)
          : null,
      status: json['status'] != null
          ? ReadingStatus.fromWire(json['status'] as String?)
          : null,
    );
  }

  Map<String, dynamic> toJson() => {
    'title': ?title,
    'subtitle': ?subtitle,
    'authors': ?authors,
    'description': ?description,
    'coverUrl': ?coverUrl,
    'totalPages': ?totalPages,
    'medium': ?medium?.wireValue,
    'status': ?status?.wireValue,
  };
}
