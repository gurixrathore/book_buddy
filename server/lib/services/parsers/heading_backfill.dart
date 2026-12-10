import 'dart:convert';
import 'dart:io';

import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:postgres/postgres.dart';

import '../../db/database.dart';
import 'heading_locator.dart';
import 'parsed_book_models.dart';
import 'virtual_book_parser.dart';

/// Fills in section headings for chapters imported before headings were
/// recorded (`virtual_chapters.headings IS NULL`).
///
/// Re-reads each book's stored file and finds its headings in the text
/// that is already stored, which is never changed: highlights, bookmarks
/// and summaries keep their offsets even if the parser has changed since.
class HeadingBackfill {
  HeadingBackfill(this._db, {void Function(String)? log, this.onlyUserId})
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
        WHERE ch.headings IS NULL AND vc.parse_status = 'ready'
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
          _log('Section headings: found $found in book file $copyId');
        }
      } catch (e) {
        // Left NULL, so it's tried again on the next start.
        _log('Section headings: could not read book file $copyId: $e');
      }
    }
  }

  /// Returns the number of headings found, or null if the file is gone.
  Future<int?> _backfillCopy(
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
        SELECT id::text, chapter_index, title, extracted_text
        FROM virtual_chapters
        WHERE virtual_copy_id = @copyId::uuid AND headings IS NULL
        ORDER BY chapter_index
      '''),
      parameters: {'copyId': copyId},
    );
    var found = 0;
    for (final ch in chapters) {
      final headings = parsed == null
          ? const <LocatedHeading>[]
          : headingsForStoredChapter(
              parsed,
              index: ch[1] as int,
              title: ch[2] as String,
              storedText: ch[3] as String,
            );
      found += headings.length;
      // An empty list marks the chapter as done.
      await _db.pool.execute(
        Sql.named(
          'UPDATE virtual_chapters SET headings = @headings::jsonb '
          'WHERE id = @id::uuid',
        ),
        parameters: {
          'id': ch[0] as String,
          'headings': jsonEncode([for (final h in headings) h.toJson()]),
        },
      );
    }
    return parsed == null ? null : found;
  }

  /// Headings for a stored chapter, using the freshly parsed chapter with
  /// the same index and title (or, failing that, the same title).
  static List<LocatedHeading> headingsForStoredChapter(
    ParsedVirtualBook parsed, {
    required int index,
    required String title,
    required String storedText,
  }) {
    final sameIndex = index < parsed.chapters.length
        ? parsed.chapters[index]
        : null;
    final match = sameIndex != null && sameIndex.title == title
        ? sameIndex
        : parsed.chapters.where((c) => c.title == title).firstOrNull;
    if (match == null || match.headings.isEmpty) return const [];
    return locateHeadings(storedText, [
      for (final h in match.headings) HeadingHint(h.title, h.level),
    ]);
  }
}
