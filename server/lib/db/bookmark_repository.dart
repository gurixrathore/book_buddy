import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:postgres/postgres.dart';

import '../auth/tenant_context.dart';
import 'database.dart';

class BookmarkRepository {
  const BookmarkRepository(this._db);

  final AppDatabase _db;

  Future<List<Bookmark>> listBookmarks(
    TenantContext tenant,
    String bookId,
  ) async {
    return _db.withTenantTx(tenant, (tx) async {
      final rows = await tx.execute(
        Sql.named('''
          SELECT
            id::text,
            user_id::text,
            book_id::text,
            page_number,
            progress_fraction,
            chapter_index,
            anchor_snippet,
            resolved_char_offset,
            resolution_method,
            note,
            is_current,
            created_at,
            updated_at
          FROM bookmarks
          WHERE user_id = @userId::uuid
            AND book_id = @bookId::uuid
            AND deleted_at IS NULL
          ORDER BY created_at DESC
        '''),
        parameters: {'userId': tenant.userId, 'bookId': bookId},
      );
      return rows.map(_mapRow).toList();
    });
  }

  /// Atomically demotes any existing current bookmark for `(user_id, book_id)`,
  /// inserts the new active bookmark, and updates the book's reading status and
  /// `last_read_at`. Throws [StateError] if the book does not belong to [tenant].
  Future<Bookmark?> saveBookmark(
    TenantContext tenant,
    String bookId,
    CreateBookmarkRequest request,
  ) async {
    return _db.withTenantTx(tenant, (tx) async {
      final bookRows = await tx.execute(
        Sql.named('''
          SELECT total_pages, status
          FROM books
          WHERE user_id = @userId::uuid
            AND id = @bookId::uuid
            AND deleted_at IS NULL
          FOR UPDATE
        '''),
        parameters: {'userId': tenant.userId, 'bookId': bookId},
      );
      if (bookRows.isEmpty) return null;

      final totalPages = bookRows.first[0] as int?;
      final computedFraction = request.progressFraction ??
          ((totalPages != null && totalPages > 0)
              ? (request.pageNumber / totalPages).clamp(0.0, 1.0)
              : null);

      await tx.execute(
        Sql.named('''
          UPDATE bookmarks
          SET is_current = FALSE, updated_at = NOW()
          WHERE user_id = @userId::uuid
            AND book_id = @bookId::uuid
            AND is_current = TRUE
            AND deleted_at IS NULL
        '''),
        parameters: {'userId': tenant.userId, 'bookId': bookId},
      );

      final inserted = await tx.execute(
        Sql.named('''
          INSERT INTO bookmarks (
            user_id,
            book_id,
            page_number,
            progress_fraction,
            chapter_index,
            anchor_snippet,
            note,
            is_current
          ) VALUES (
            @userId::uuid,
            @bookId::uuid,
            @pageNumber,
            @progressFraction,
            @chapterIndex,
            @anchorSnippet,
            @note,
            TRUE
          )
          RETURNING
            id::text,
            user_id::text,
            book_id::text,
            page_number,
            progress_fraction,
            chapter_index,
            anchor_snippet,
            resolved_char_offset,
            resolution_method,
            note,
            is_current,
            created_at,
            updated_at
        '''),
        parameters: {
          'userId': tenant.userId,
          'bookId': bookId,
          'pageNumber': request.pageNumber,
          'progressFraction': computedFraction,
          'chapterIndex': request.chapterIndex,
          'anchorSnippet': request.anchorSnippet,
          'note': request.note,
        },
      );

      final isAtEnd =
          request.markFinished ||
          (totalPages != null && request.pageNumber >= totalPages);
      final nextStatus = isAtEnd
          ? ReadingStatus.finished.wireValue
          : request.shelve
          ? ReadingStatus.paused.wireValue
          : ReadingStatus.reading.wireValue;

      await tx.execute(
        Sql.named('''
          UPDATE books
          SET status = @status,
              last_read_at = NOW(),
              updated_at = NOW()
          WHERE user_id = @userId::uuid
            AND id = @bookId::uuid
        '''),
        parameters: {
          'userId': tenant.userId,
          'bookId': bookId,
          'status': nextStatus,
        },
      );

      return _mapRow(inserted.first);
    });
  }

  /// Soft-deletes a bookmark. If it was the current bookmark, promotes the
  /// newest remaining bookmark in history back to `is_current = TRUE`.
  Future<bool> deleteBookmark(
    TenantContext tenant,
    String bookId,
    String bookmarkId,
  ) async {
    return _db.withTenantTx(tenant, (tx) async {
      final rows = await tx.execute(
        Sql.named('''
          UPDATE bookmarks
          SET deleted_at = NOW(),
              is_current = FALSE,
              updated_at = NOW()
          WHERE user_id = @userId::uuid
            AND book_id = @bookId::uuid
            AND id = @bookmarkId::uuid
            AND deleted_at IS NULL
          RETURNING is_current
        '''),
        parameters: {
          'userId': tenant.userId,
          'bookId': bookId,
          'bookmarkId': bookmarkId,
        },
      );
      if (rows.isEmpty) return false;

      // Ensure the latest remaining non-deleted bookmark is marked current
      await tx.execute(
        Sql.named('''
          WITH latest AS (
            SELECT id
            FROM bookmarks
            WHERE user_id = @userId::uuid
              AND book_id = @bookId::uuid
              AND deleted_at IS NULL
            ORDER BY created_at DESC
            LIMIT 1
          )
          UPDATE bookmarks bm
          SET is_current = TRUE,
              updated_at = NOW()
          FROM latest
          WHERE bm.id = latest.id
            AND NOT EXISTS (
              SELECT 1 FROM bookmarks cur
              WHERE cur.user_id = @userId::uuid
                AND cur.book_id = @bookId::uuid
                AND cur.is_current = TRUE
                AND cur.deleted_at IS NULL
            )
        '''),
        parameters: {'userId': tenant.userId, 'bookId': bookId},
      );
      return true;
    });
  }

  static Bookmark _mapRow(ResultRow row) {
    final map = row.toColumnMap();
    return Bookmark(
      id: map['id'] as String,
      userId: map['user_id'] as String,
      bookId: map['book_id'] as String,
      pageNumber: map['page_number'] as int,
      progressFraction: (map['progress_fraction'] as num?)?.toDouble(),
      chapterIndex: map['chapter_index'] as int?,
      anchorSnippet: map['anchor_snippet'] as String?,
      resolvedCharOffset: map['resolved_char_offset'] as int?,
      resolutionMethod: BookmarkResolutionMethod.fromWire(
        map['resolution_method'] as String?,
      ),
      note: map['note'] as String?,
      isCurrent: map['is_current'] as bool? ?? false,
      createdAt: (map['created_at'] as DateTime).toUtc(),
      updatedAt: (map['updated_at'] as DateTime).toUtc(),
    );
  }
}
