class DiscoveredBook {
  const DiscoveredBook({
    required this.title,
    this.authors = const [],
    this.subtitle,
    this.description,
    this.googleBooksId,
    this.openLibraryKey,
    this.isbn13,
    this.isbn10,
    this.totalPages,
    this.publishedDate,
    this.coverUrl,
    this.source = 'google_books',
  });

  final String title;
  final String? subtitle;
  final List<String> authors;
  final String? description;
  final String? googleBooksId;
  final String? openLibraryKey;
  final String? isbn13;
  final String? isbn10;
  final int? totalPages;
  final String? publishedDate;
  final String? coverUrl;
  final String source;

  DiscoveredBook copyWith({
    String? title,
    String? subtitle,
    List<String>? authors,
    String? description,
    String? googleBooksId,
    String? openLibraryKey,
    String? isbn13,
    String? isbn10,
    int? totalPages,
    String? publishedDate,
    String? coverUrl,
    String? source,
  }) {
    return DiscoveredBook(
      title: title ?? this.title,
      subtitle: subtitle ?? this.subtitle,
      authors: authors ?? this.authors,
      description: description ?? this.description,
      googleBooksId: googleBooksId ?? this.googleBooksId,
      openLibraryKey: openLibraryKey ?? this.openLibraryKey,
      isbn13: isbn13 ?? this.isbn13,
      isbn10: isbn10 ?? this.isbn10,
      totalPages: totalPages ?? this.totalPages,
      publishedDate: publishedDate ?? this.publishedDate,
      coverUrl: coverUrl ?? this.coverUrl,
      source: source ?? this.source,
    );
  }

  factory DiscoveredBook.fromJson(Map<String, dynamic> json) {
    return DiscoveredBook(
      title: json['title'] as String,
      subtitle: json['subtitle'] as String?,
      authors: (json['authors'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .toList(),
      description: json['description'] as String?,
      googleBooksId: json['googleBooksId'] as String?,
      openLibraryKey: json['openLibraryKey'] as String?,
      isbn13: json['isbn13'] as String?,
      isbn10: json['isbn10'] as String?,
      totalPages: json['totalPages'] as int?,
      publishedDate: json['publishedDate'] as String?,
      coverUrl: json['coverUrl'] as String?,
      source: json['source'] as String? ?? 'google_books',
    );
  }

  Map<String, dynamic> toJson() => {
    'title': title,
    'subtitle': subtitle,
    'authors': authors,
    'description': description,
    'googleBooksId': googleBooksId,
    'openLibraryKey': openLibraryKey,
    'isbn13': isbn13,
    'isbn10': isbn10,
    'totalPages': totalPages,
    'publishedDate': publishedDate,
    'coverUrl': coverUrl,
    'source': source,
  };
}
