import 'dart:io';

import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../../auth/tenant_context.dart';
import '../../auth/tenant_storage.dart';

class CoverCacheService {
  CoverCacheService({required this.storage, http.Client? httpClient})
    : _http = httpClient ?? http.Client();

  static const int _maxCoverBytes = 5 * 1024 * 1024; // 5 MB safety cap

  final TenantStorage storage;
  final http.Client _http;

  Future<({File file, String contentType})?> getOrDownloadCover(
    TenantContext tenant,
    Book book,
  ) async {
    final bookDir = storage.bookDirectory(tenant, book.id);
    final cachedFile = File(p.join(bookDir.path, 'cover.img'));
    final metaFile = File(p.join(bookDir.path, 'cover.mime'));

    if (cachedFile.existsSync() && cachedFile.lengthSync() > 0) {
      final mime = metaFile.existsSync()
          ? (await metaFile.readAsString()).trim()
          : 'image/jpeg';
      return (
        file: cachedFile,
        contentType: mime.isEmpty ? 'image/jpeg' : mime,
      );
    }

    final remoteUrl = book.coverUrl?.trim();
    if (remoteUrl == null || remoteUrl.isEmpty) return null;

    final uri = Uri.tryParse(remoteUrl);
    if (uri == null || (uri.scheme != 'https' && uri.scheme != 'http')) {
      return null;
    }

    try {
      final res = await _http.get(uri).timeout(const Duration(seconds: 8));
      if (res.statusCode != 200 ||
          res.bodyBytes.isEmpty ||
          res.bodyBytes.length > _maxCoverBytes) {
        return null;
      }

      final contentType =
          res.headers['content-type']?.split(';').first.trim() ?? 'image/jpeg';
      if (!contentType.startsWith('image/')) {
        return null;
      }

      await bookDir.create(recursive: true);
      await cachedFile.writeAsBytes(res.bodyBytes, flush: true);
      await metaFile.writeAsString(contentType, flush: true);
      return (file: cachedFile, contentType: contentType);
    } catch (_) {
      return null;
    }
  }
}
