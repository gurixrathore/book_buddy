import 'dart:convert';
import 'dart:io';

import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:postgres/postgres.dart';

import '../../db/database.dart';
import 'heading_locator.dart';
import 'image_locator.dart';
import 'page_locator.dart';
import 'parsed_book_models.dart';
import 'style_locator.dart';
import 'virtual_book_parser.dart';

/// Fills in section headings, pictures, text styling, PDF page starts and
/// EPUB source files for chapters imported before they were recorded
/// (`virtual_chapters.headings`, `.images`, `.styles` or `.pdf_page_starts`
/// is NULL, or `.source_path` for an EPUB).
///
/// Re-reads each book's stored file and finds the headings, pictures and
/// styling in
/// the text that is already stored, which is never changed: highlights,
/// bookmarks and summaries keep their offsets even if the parser has
/// changed since.
class ChapterBackfill {
  ChapterBackfill(this._db, {void Function(String)? log, this.onlyUserId})
    : _log = log ?? stdout.writeln;

  final AppDatabase _db;
  final void Function(String) _log;

  /// Limits the run to one user's books (tests).
  final String? onlyUserId;

  Future<void> run() async {
    final copies = await _db.pool.execute(
      Sql.named('''
        SELECT DISTINCT vc.id::text, vc.format, vc.stored_file_path
        FROM virtual_copies vc
        JOIN virtual_chapters ch ON ch.virtual_copy_id = vc.id
        WHERE (ch.headings IS NULL OR ch.images IS NULL OR ch.styles IS NULL
               OR ch.pdf_page_starts IS NULL
               OR (vc.format = 'epub' AND ch.source_path IS NULL))
          AND vc.parse_status = 'ready'
          AND (@userId::uuid IS NULL OR vc.user_id = @userId::uuid)
      '''),
      parameters: {'userId': onlyUserId},
    );
    for (final row in copies) {
      final copyId = row[0] as String;
      try {
        final found = await _backfillCopy(
          copyId,
          VirtualCopyFormat.fromWire(row[1] as String),
          row[2] as String?,
        );
        if (found != null) {
          _log(
            'Book file $copyId: found ${found.headings} section headings, '
            '${found.images} pictures, ${found.styles} styled passages, '
            '${found.pages} PDF page starts and ${found.sources} source files',
          );
        }
      } catch (e) {
        // Left NULL, so it's tried again on the next start.
        _log(
          'Could not read book file $copyId for headings/pictures/styles: $e',
        );
      }
    }
  }

  /// Returns how many were found, or null if the file is gone.
  Future<({int headings, int images, int styles, int pages, int sources})?>
  _backfillCopy(
    String copyId,
    VirtualCopyFormat format,
    String? storedPath,
  ) async {
    final file = storedPath == null ? null : File(storedPath);
    final parsed = file != null && await file.exists()
        ? await VirtualBookParser.parse(
            bytes: await file.readAsBytes(),
            format: format,
          )
        : null;

    final chapters = await _db.pool.execute(
      Sql.named('''
        SELECT id::text, chapter_index, title, extracted_text,
               headings IS NULL, images IS NULL, styles IS NULL,
               pdf_page_starts IS NULL,
               @epub AND source_path IS NULL
        FROM virtual_chapters
        WHERE virtual_copy_id = @copyId::uuid
          AND (headings IS NULL OR images IS NULL OR styles IS NULL
               OR pdf_page_starts IS NULL
               OR (@epub AND source_path IS NULL))
        ORDER BY chapter_index
      '''),
      parameters: {
        'copyId': copyId,
        'epub': format == VirtualCopyFormat.epub,
      },
    );
    var headingCount = 0;
    var imageCount = 0;
    var styleCount = 0;
    var pageCount = 0;
    var sourceCount = 0;
    for (final ch in chapters) {
      final match = parsed == null
          ? null
          : matchingChapter(
              parsed,
              index: ch[1] as int,
              title: ch[2] as String,
            );
      final storedText = ch[3] as String;
      // An empty list marks the chapter as done.
      if (ch[4] as bool) {
        final headings = match == null
            ? const <LocatedHeading>[]
            : locateHeadings(storedText, [
                for (final h in match.headings) HeadingHint(h.title, h.level),
              ]);
        headingCount += headings.length;
        await _update(ch[0] as String, 'headings', [
          for (final h in headings) h.toJson(),
        ]);
      }
      if (ch[5] as bool) {
        final images = match == null
            ? const <LocatedImage>[]
            : match.extractedText == storedText
            ? match.images
            : relocateImages(storedText, match.images);
        imageCount += images.length;
        await _update(ch[0] as String, 'images', [
          for (final i in images) i.toJson(),
        ]);
      }
      if (ch[6] as bool) {
        final styles = match == null
            ? const <LocatedStyle>[]
            : match.extractedText == storedText
            ? match.styles
            : relocateStyles(storedText, match.extractedText, match.styles);
        styleCount += styles.length;
        await _update(ch[0] as String, 'styles', [
          for (final r in styles) r.toJson(),
        ]);
      }
      if (ch[7] as bool) {
        final starts = match == null
            ? const <int>[]
            : match.extractedText == storedText
            ? match.pdfPageStarts
            : relocatePageStarts(
                storedText,
                match.extractedText,
                match.pdfPageStarts,
              );
        pageCount += starts.length;
        await _update(ch[0] as String, 'pdf_page_starts', starts);
      }
      if (ch[8] as bool) {
        // '' marks the chapter as done when no file matches.
        final path = match?.sourcePath ?? '';
        if (path.isNotEmpty) sourceCount++;
        await _db.pool.execute(
          Sql.named(
            'UPDATE virtual_chapters SET source_path = @path '
            'WHERE id = @id::uuid',
          ),
          parameters: {'id': ch[0] as String, 'path': path},
        );
      }
    }
    return parsed == null
        ? null
        : (
            headings: headingCount,
            images: imageCount,
            styles: styleCount,
            pages: pageCount,
            sources: sourceCount,
          );
  }

  Future<void> _update(String chapterId, String column, Object value) =>
      _db.pool.execute(
        // [column] is one of four fixed names, never user input.
        Sql.named(
          'UPDATE virtual_chapters SET $column = @value::jsonb '
          'WHERE id = @id::uuid',
        ),
        parameters: {'id': chapterId, 'value': jsonEncode(value)},
      );

  /// The freshly parsed chapter with the same index and title (or,
  /// failing that, the same title).
  static ParsedChapterRecord? matchingChapter(
    ParsedVirtualBook parsed, {
    required int index,
    required String title,
  }) {
    final sameIndex = index < parsed.chapters.length
        ? parsed.chapters[index]
        : null;
    return sameIndex != null && sameIndex.title == title
        ? sameIndex
        : parsed.chapters.where((c) => c.title == title).firstOrNull;
  }

  /// Headings for a stored chapter, found again in its stored text.
  static List<LocatedHeading> headingsForStoredChapter(
    ParsedVirtualBook parsed, {
    required int index,
    required String title,
    required String storedText,
  }) {
    final match = matchingChapter(parsed, index: index, title: title);
    if (match == null || match.headings.isEmpty) return const [];
    return locateHeadings(storedText, [
      for (final h in match.headings) HeadingHint(h.title, h.level),
    ]);
  }
}
