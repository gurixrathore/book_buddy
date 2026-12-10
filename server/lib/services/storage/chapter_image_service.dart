import 'dart:io';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;

import '../parsers/image_locator.dart';
import '../parsers/poppler_pdf_extractor.dart';

/// Turns a chapter picture's source into an image file: renders a PDF
/// figure's region of its page, or reads an image out of the EPUB. The
/// result is kept in an `images` folder next to the book file, so each
/// picture is only made once.
class ChapterImageService {
  ChapterImageService({PopplerPdfExtractor? poppler})
    : _poppler = poppler ?? PopplerPdfExtractor();

  final PopplerPdfExtractor _poppler;

  static const _contentTypes = {
    '.png': 'image/png',
    '.jpg': 'image/jpeg',
    '.jpeg': 'image/jpeg',
    '.gif': 'image/gif',
  };

  /// The picture's file and content type, or null if [bookFilePath] is
  /// gone or the source isn't one this service knows.
  Future<({File file, String contentType})?> imageFile(
    String bookFilePath,
    LocatedImage image,
  ) async {
    final book = File(bookFilePath);
    if (!await book.exists()) return null;
    final name = cacheName(image.source);
    if (name == null) return null;
    final contentType =
        _contentTypes[p.extension(name).toLowerCase()] ??
        'application/octet-stream';
    final file = File(p.join(p.dirname(bookFilePath), 'images', name));
    if (await file.exists()) return (file: file, contentType: contentType);

    await file.parent.create(recursive: true);
    // Write next to the final name, then move, so a half-made file is
    // never served.
    final partial = File(
      p.join(
        file.parent.path,
        'partial_${DateTime.now().microsecondsSinceEpoch}_$name',
      ),
    );
    try {
      final source = image.source;
      switch (source['kind']) {
        case 'pdf':
          await _poppler.renderRegion(
            bookFilePath,
            page: source['page'] as int,
            x: (source['x'] as num).toDouble(),
            y: (source['y'] as num).toDouble(),
            width: (source['w'] as num).toDouble(),
            height: (source['h'] as num).toDouble(),
            outPath: partial.path,
          );
        case 'epub':
          final archive = ZipDecoder().decodeBytes(await book.readAsBytes());
          final wanted = source['path'] as String;
          final entry = archive.files
              .where((f) => f.isFile && _normalize(f.name) == wanted)
              .firstOrNull;
          if (entry == null) return null;
          await partial.writeAsBytes(entry.content, flush: true);
        default:
          return null;
      }
      await partial.rename(file.path);
    } finally {
      if (await partial.exists()) await partial.delete();
    }
    return (file: file, contentType: contentType);
  }

  /// A file name that's the same for the same source, or null for an
  /// unknown kind.
  static String? cacheName(Map<String, dynamic> source) {
    switch (source['kind']) {
      case 'pdf':
        String n(String key) => (source[key] as num).round().toString();
        return 'pdf_p${source['page']}_${n('x')}_${n('y')}_${n('w')}_${n('h')}.png';
      case 'epub':
        final path = source['path'] as String;
        final ext = p.extension(path).toLowerCase();
        if (!_contentTypes.containsKey(ext)) return null;
        final stem = path
            .substring(0, path.length - ext.length)
            .replaceAll(RegExp(r'[^A-Za-z0-9_-]+'), '_');
        return 'epub_$stem$ext';
      default:
        return null;
    }
  }

  static String _normalize(String raw) {
    final normalized = p.posix.normalize(raw.replaceAll('\\', '/'));
    return normalized.startsWith('/') ? normalized.substring(1) : normalized;
  }
}
