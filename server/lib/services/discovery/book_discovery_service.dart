import 'dart:convert';

import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:http/http.dart' as http;

class BookDiscoveryService {
  BookDiscoveryService({
    http.Client? httpClient,
    this.googleBooksApiKey,
  }) : _http = httpClient ?? http.Client();

  final http.Client _http;
  final String? googleBooksApiKey;

  Future<List<DiscoveredBook>> searchBooks(String rawQuery) async {
    final query = rawQuery.trim();
    if (query.isEmpty) return const [];

    if (IsbnUtils.isValidIsbn(query)) {
      final exact = await lookupByIsbn(query);
      if (exact != null) return [exact];
    }

    final googleResults = await _searchGoogleBooks(query);
    if (googleResults.isNotEmpty) {
      return googleResults;
    }

    return _searchOpenLibrary(query);
  }

  Future<DiscoveredBook?> lookupByIsbn(String rawIsbn) async {
    final normalized = IsbnUtils.normalize(rawIsbn);
    if (normalized.isEmpty) return null;

    final isbn13 = IsbnUtils.toIsbn13(normalized);
    final lookupCode = isbn13 ?? normalized;

    final futures = await Future.wait<DiscoveredBook?>([
      _lookupGoogleIsbn(lookupCode),
      _lookupOpenLibraryIsbn(lookupCode),
    ]);

    final googleBook = futures[0];
    final openLibBook = futures[1];

    if (googleBook != null && openLibBook != null) {
      return _mergeDiscovery(googleBook, openLibBook);
    }
    return googleBook ?? openLibBook;
  }

  Future<List<DiscoveredBook>> _searchGoogleBooks(String query) async {
    try {
      final params = <String, String>{
        'q': query,
        'maxResults': '15',
        'printType': 'books',
        'key': ?googleBooksApiKey,
      };
      final uri = Uri.https('www.googleapis.com', '/books/v1/volumes', params);
      final res = await _http.get(uri).timeout(const Duration(seconds: 8));
      if (res.statusCode != 200) return const [];

      final decoded = jsonDecode(res.body) as Map<String, dynamic>;
      final items = decoded['items'] as List<dynamic>? ?? const [];
      return items
          .whereType<Map<String, dynamic>>()
          .map(_parseGoogleVolume)
          .whereType<DiscoveredBook>()
          .toList();
    } catch (_) {
      return const [];
    }
  }

  Future<DiscoveredBook?> _lookupGoogleIsbn(String isbn) async {
    final results = await _searchGoogleBooks('isbn:$isbn');
    if (results.isEmpty) return null;
    return results.first;
  }

  Future<List<DiscoveredBook>> _searchOpenLibrary(String query) async {
    try {
      final uri = Uri.https('openlibrary.org', '/search.json', {
        'q': query,
        'limit': '12',
        'fields':
            'key,title,subtitle,author_name,isbn,number_of_pages_median,first_publish_year,cover_i',
      });
      final res = await _http.get(uri).timeout(const Duration(seconds: 8));
      if (res.statusCode != 200) return const [];

      final decoded = jsonDecode(res.body) as Map<String, dynamic>;
      final docs = decoded['docs'] as List<dynamic>? ?? const [];
      final books = <DiscoveredBook>[];

      for (final rawDoc in docs.whereType<Map<String, dynamic>>()) {
        final title = (rawDoc['title'] as String?)?.trim();
        if (title == null || title.isEmpty) continue;

        final isbns = (rawDoc['isbn'] as List<dynamic>? ?? const [])
            .map((e) => IsbnUtils.normalize(e.toString()))
            .toList();
        String? isbn13;
        String? isbn10;
        for (final code in isbns) {
          if (isbn13 == null && IsbnUtils.isValidIsbn13(code)) isbn13 = code;
          if (isbn10 == null && IsbnUtils.isValidIsbn10(code)) isbn10 = code;
        }
        isbn13 ??= isbn10 != null ? IsbnUtils.toIsbn13(isbn10) : null;

        final coverId = rawDoc['cover_i'];
        String? coverUrl;
        if (coverId != null) {
          coverUrl = 'https://covers.openlibrary.org/b/id/$coverId-L.jpg';
        } else if (isbn13 != null) {
          coverUrl =
              'https://covers.openlibrary.org/b/isbn/$isbn13-L.jpg?default=false';
        }

        books.add(
          DiscoveredBook(
            title: title,
            subtitle: (rawDoc['subtitle'] as String?)?.trim(),
            authors: (rawDoc['author_name'] as List<dynamic>? ?? const [])
                .map((e) => e.toString())
                .toList(),
            openLibraryKey: rawDoc['key'] as String?,
            isbn13: isbn13,
            isbn10: isbn10,
            totalPages: _positiveInt(rawDoc['number_of_pages_median']),
            publishedDate: rawDoc['first_publish_year']?.toString(),
            coverUrl: coverUrl,
            source: 'open_library',
          ),
        );
      }

      return books;
    } catch (_) {
      return const [];
    }
  }

  Future<DiscoveredBook?> _lookupOpenLibraryIsbn(String isbn) async {
    try {
      final bibKey = 'ISBN:$isbn';
      final uri = Uri.https('openlibrary.org', '/api/books', {
        'bibkeys': bibKey,
        'format': 'json',
        'jscmd': 'data',
      });
      final res = await _http.get(uri).timeout(const Duration(seconds: 8));
      if (res.statusCode != 200) return null;

      final decoded = jsonDecode(res.body) as Map<String, dynamic>;
      final entry = decoded[bibKey] as Map<String, dynamic>?;
      if (entry == null) return null;

      final title = (entry['title'] as String?)?.trim();
      if (title == null || title.isEmpty) return null;

      final authors = (entry['authors'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map((a) => (a['name'] as String?)?.trim() ?? '')
          .where((n) => n.isNotEmpty)
          .toList();

      final identifiers =
          entry['identifiers'] as Map<String, dynamic>? ?? const {};
      final isbn13List = (identifiers['isbn_13'] as List<dynamic>? ?? const [])
          .map((e) => IsbnUtils.normalize(e.toString()))
          .toList();
      final isbn10List = (identifiers['isbn_10'] as List<dynamic>? ?? const [])
          .map((e) => IsbnUtils.normalize(e.toString()))
          .toList();

      final isbn10 = isbn10List.isNotEmpty
          ? isbn10List.first
          : (IsbnUtils.isValidIsbn10(isbn) ? isbn : null);
      final isbn13 = isbn13List.isNotEmpty
          ? isbn13List.first
          : IsbnUtils.toIsbn13(isbn);

      final coverMap = entry['cover'] as Map<String, dynamic>? ?? const {};
      final coverUrl =
          (coverMap['large'] as String?) ??
          (coverMap['medium'] as String?) ??
          (coverMap['small'] as String?);

      return DiscoveredBook(
        title: title,
        subtitle: (entry['subtitle'] as String?)?.trim(),
        authors: authors,
        openLibraryKey: entry['key'] as String?,
        isbn13: isbn13,
        isbn10: isbn10,
        totalPages: _positiveInt(entry['number_of_pages']),
        publishedDate: entry['publish_date'] as String?,
        coverUrl: coverUrl != null ? _normalizeCoverUrl(coverUrl) : null,
        source: 'open_library',
      );
    } catch (_) {
      return null;
    }
  }

  static DiscoveredBook? _parseGoogleVolume(Map<String, dynamic> item) {
    final info = item['volumeInfo'] as Map<String, dynamic>?;
    if (info == null) return null;

    final title = (info['title'] as String?)?.trim();
    if (title == null || title.isEmpty) return null;

    String? isbn13;
    String? isbn10;
    final identifiers =
        info['industryIdentifiers'] as List<dynamic>? ?? const [];
    for (final rawId in identifiers.whereType<Map<String, dynamic>>()) {
      final type = rawId['type'] as String?;
      final identifier = (rawId['identifier'] as String?)?.trim();
      if (identifier == null || identifier.isEmpty) continue;
      final clean = IsbnUtils.normalize(identifier);
      if (type == 'ISBN_13' && IsbnUtils.isValidIsbn13(clean)) {
        isbn13 = clean;
      } else if (type == 'ISBN_10' && IsbnUtils.isValidIsbn10(clean)) {
        isbn10 = clean;
      }
    }
    isbn13 ??= isbn10 != null ? IsbnUtils.toIsbn13(isbn10) : null;

    final imageLinks = info['imageLinks'] as Map<String, dynamic>? ?? const {};
    final rawCover =
        (imageLinks['medium'] as String?) ??
        (imageLinks['thumbnail'] as String?) ??
        (imageLinks['smallThumbnail'] as String?);

    String? coverUrl;
    if (rawCover != null && rawCover.trim().isNotEmpty) {
      coverUrl = _normalizeCoverUrl(rawCover);
    } else if (isbn13 != null) {
      coverUrl =
          'https://covers.openlibrary.org/b/isbn/$isbn13-L.jpg?default=false';
    }

    return DiscoveredBook(
      googleBooksId: item['id'] as String?,
      title: title,
      subtitle: (info['subtitle'] as String?)?.trim(),
      authors: (info['authors'] as List<dynamic>? ?? const [])
          .map((e) => e.toString().trim())
          .where((e) => e.isNotEmpty)
          .toList(),
      description: (info['description'] as String?)?.trim(),
      isbn13: isbn13,
      isbn10: isbn10,
      totalPages: _positiveInt(info['pageCount']),
      publishedDate: (info['publishedDate'] as String?)?.trim(),
      coverUrl: coverUrl,
      source: 'google_books',
    );
  }

  static DiscoveredBook _mergeDiscovery(
    DiscoveredBook primary,
    DiscoveredBook fallback,
  ) {
    final enriched =
        (primary.totalPages == null && fallback.totalPages != null) ||
        (primary.coverUrl == null && fallback.coverUrl != null) ||
        (primary.authors.isEmpty && fallback.authors.isNotEmpty);

    return primary.copyWith(
      subtitle: primary.subtitle ?? fallback.subtitle,
      authors: primary.authors.isNotEmpty ? primary.authors : fallback.authors,
      description: primary.description ?? fallback.description,
      openLibraryKey: primary.openLibraryKey ?? fallback.openLibraryKey,
      isbn13: primary.isbn13 ?? fallback.isbn13,
      isbn10: primary.isbn10 ?? fallback.isbn10,
      totalPages: primary.totalPages ?? fallback.totalPages,
      publishedDate: primary.publishedDate ?? fallback.publishedDate,
      coverUrl: primary.coverUrl ?? fallback.coverUrl,
      source: enriched ? 'google_books+open_library' : primary.source,
    );
  }

  static String _normalizeCoverUrl(String url) {
    var normalized = url.trim();
    if (normalized.startsWith('http://')) {
      normalized = 'https://${normalized.substring('http://'.length)}';
    }
    normalized = normalized.replaceAll('&edge=curl', '');
    return normalized;
  }

  static int? _positiveInt(Object? raw) {
    if (raw is int && raw > 0) return raw;
    if (raw is num && raw.toInt() > 0) return raw.toInt();
    return null;
  }
}
