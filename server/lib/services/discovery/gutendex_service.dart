import 'dart:async';
import 'dart:convert';

import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:http/http.dart' as http;

/// Thrown when Gutendex is unreachable, too slow, or returns an error, so
/// callers can tell "service down" apart from "no free edition exists".
class GutendexUnavailableException implements Exception {
  const GutendexUnavailableException(this.message);
  final String message;
  @override
  String toString() => 'GutendexUnavailableException: $message';
}

/// Queries the public Gutendex API (Project Gutenberg catalog) for freely
/// available public-domain EPUB, TXT, and HTML ebooks matching title & author.
class GutendexService {
  GutendexService({
    http.Client? httpClient,
    this.timeout = const Duration(seconds: 25),
  }) : _http = httpClient ?? http.Client();

  final http.Client _http;

  /// Gutendex is frequently slow (10s+), so allow a generous wait.
  final Duration timeout;

  Future<List<FreeEbookCandidate>> searchFreeEbooks({
    required String title,
    String? author,
  }) async {
    final cleanTitle = title.trim();
    if (cleanTitle.isEmpty) return const [];

    final queryParts = <String>[cleanTitle];
    final cleanAuthor = author?.trim();
    if (cleanAuthor != null && cleanAuthor.isNotEmpty) {
      // Use author surname / primary token so Gutenberg matching isn't overly strict
      final tokens = cleanAuthor.split(RegExp(r'\s+'));
      queryParts.add(tokens.last);
    }

    try {
      final uri = Uri.https('gutendex.com', '/books/', {
        'search': queryParts.join(' '),
      });
      final http.Response res;
      try {
        res = await _http.get(uri).timeout(timeout);
      } on TimeoutException {
        throw GutendexUnavailableException(
          'Project Gutenberg search timed out after ${timeout.inSeconds}s.',
        );
      } catch (e) {
        throw GutendexUnavailableException(
          'Could not reach Project Gutenberg search: $e',
        );
      }
      if (res.statusCode != 200) {
        throw GutendexUnavailableException(
          'Project Gutenberg search returned HTTP ${res.statusCode}.',
        );
      }

      final decoded = jsonDecode(res.body) as Map<String, dynamic>;
      final results = decoded['results'] as List<dynamic>? ?? const [];
      final candidates = <FreeEbookCandidate>[];

      for (final raw in results.whereType<Map<String, dynamic>>()) {
        final copyright = raw['copyright'] as bool?;
        if (copyright == true) continue; // Only public-domain / freely available

        final id = raw['id'] as int?;
        final bookTitle = (raw['title'] as String?)?.trim();
        if (id == null || bookTitle == null || bookTitle.isEmpty) continue;

        final authors = (raw['authors'] as List<dynamic>? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map((a) => (a['name'] as String?)?.trim() ?? '')
            .where((n) => n.isNotEmpty)
            .toList();

        final formats = raw['formats'] as Map<String, dynamic>? ?? const {};
        final epubUrl = _pickFormatUrl(formats, const [
          'application/epub+zip',
        ]);
        final txtUrl = _pickFormatUrl(formats, const [
          'text/plain; charset=utf-8',
          'text/plain; charset=us-ascii',
          'text/plain',
        ]);
        final htmlUrl = _pickFormatUrl(formats, const [
          'text/html; charset=utf-8',
          'text/html',
        ]);

        if (epubUrl == null && txtUrl == null && htmlUrl == null) continue;

        candidates.add(
          FreeEbookCandidate(
            gutenbergId: id,
            title: bookTitle,
            authors: authors,
            epubUrl: epubUrl,
            txtUrl: txtUrl,
            htmlUrl: htmlUrl,
            downloadCount: raw['download_count'] as int? ?? 0,
          ),
        );
      }

      return candidates.take(8).toList();
    } on GutendexUnavailableException {
      rethrow;
    } on FormatException {
      throw const GutendexUnavailableException(
        'Project Gutenberg search returned an unreadable response.',
      );
    }
  }

  static String? _pickFormatUrl(
    Map<String, dynamic> formats,
    List<String> mimePrefixes,
  ) {
    for (final prefix in mimePrefixes) {
      for (final entry in formats.entries) {
        final key = entry.key.toLowerCase();
        final url = entry.value?.toString().trim();
        if (url == null || url.isEmpty || url.endsWith('.zip')) continue;
        if (key == prefix || key.startsWith(prefix)) {
          return url;
        }
      }
    }
    return null;
  }
}
