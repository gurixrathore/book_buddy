import 'dart:convert';

import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:postgres/postgres.dart';

import '../auth/tenant_context.dart';
import 'database.dart';

class BookRepository {
  const BookRepository(this._db);

  final AppDatabase _db;

  static const String _selectBookWithCurrentBookmarkSql = '''
    SELECT
      b.id::text,
      b.user_id::text,
      b.google_books_id,
      b.isbn_13,
      b.isbn_10,
      b.title,
      b.subtitle,
      b.authors,
      b.description,
      b.cover_url,
      b.cached_cover_path,
      b.total_pages,
      b.medium,
      b.status,
      b.last_read_at,
      b.created_at,
      b.updated_at,
      EXISTS (
        SELECT 1 FROM virtual_copies vc
        WHERE vc.book_id = b.id AND vc.user_id = b.user_id
      ) AS has_virtual_copy,
      bm.id::text AS bm_id,
      bm.page_number AS bm_page_number,
      bm.progress_fraction AS bm_progress_fraction,
      bm.chapter_index AS bm_chapter_index,
      bm.anchor_snippet AS bm_anchor_snippet,
      bm.resolved_char_offset AS bm_resolved_char_offset,
      bm.resolution_method AS bm_resolution_method,
      bm.note AS bm_note,
      bm.is_current AS bm_is_current,
      bm.created_at AS bm_created_at,
      bm.updated_at AS bm_updated_at
    FROM books b
    LEFT JOIN bookmarks bm
      ON bm.book_id = b.id
     AND bm.user_id = b.user_id
     AND bm.is_current = TRUE
     AND bm.deleted_at IS NULL
  ''';

  Future<List<Book>> listBooks(
    TenantContext tenant, {
    ReadingStatus? status,
    bool onShelfOnly = false,
    String? searchQuery,
  }) async {
    return _db.withTenantTx(tenant, (tx) async {
      final buffer = StringBuffer(_selectBookWithCurrentBookmarkSql)
        ..writeln('WHERE b.user_id = @userId::uuid AND b.deleted_at IS NULL');
      final params = <String, Object?>{'userId': tenant.userId};

      if (onShelfOnly) {
        buffer.writeln("AND b.status IN ('to_read', 'paused')");
      } else if (status != null) {
        buffer.writeln('AND b.status = @status');
        params['status'] = status.wireValue;
      }

      final trimmedQuery = searchQuery?.trim();
      if (trimmedQuery != null && trimmedQuery.isNotEmpty) {
        buffer.writeln('''
          AND (
            b.title ILIKE @likeQuery
            OR COALESCE(b.subtitle, '') ILIKE @likeQuery
            OR b.authors::text ILIKE @likeQuery
            OR COALESCE(b.isbn_13, '') ILIKE @likeQuery
            OR COALESCE(b.isbn_10, '') ILIKE @likeQuery
          )
        ''');
        params['likeQuery'] = '%$trimmedQuery%';
      }

      buffer.writeln(
        'ORDER BY b.last_read_at DESC NULLS LAST, b.updated_at DESC',
      );

      final rows = await tx.execute(
        Sql.named(buffer.toString()),
        parameters: params,
      );
      return rows.map(_mapBookRow).toList();
    });
  }

  Future<Book?> findByIsbn(TenantContext tenant, String rawIsbn) async {
    final clean = IsbnUtils.normalize(rawIsbn);
    if (clean.isEmpty) return null;
    final isbn13 = IsbnUtils.toIsbn13(clean) ?? clean;

    return _db.withTenantTx(tenant, (tx) async {
      final rows = await tx.execute(
        Sql.named('''
          $_selectBookWithCurrentBookmarkSql
          WHERE b.user_id = @userId::uuid
            AND b.deleted_at IS NULL
            AND (b.isbn_13 = @isbn13 OR b.isbn_10 = @clean)
          ORDER BY b.updated_at DESC
          LIMIT 1
        '''),
        parameters: {
          'userId': tenant.userId,
          'isbn13': isbn13,
          'clean': clean,
        },
      );
      if (rows.isEmpty) return null;
      return _mapBookRow(rows.first);
    });
  }

  Future<Book?> getBookById(TenantContext tenant, String bookId) async {
    return _db.withTenantTx(tenant, (tx) async {
      final rows = await tx.execute(
        Sql.named('''
          $_selectBookWithCurrentBookmarkSql
          WHERE b.user_id = @userId::uuid
            AND b.id = @bookId::uuid
            AND b.deleted_at IS NULL
        '''),
        parameters: {'userId': tenant.userId, 'bookId': bookId},
      );
      if (rows.isEmpty) return null;
      return _mapBookRow(rows.first);
    });
  }

  Future<Book> createBook(
    TenantContext tenant,
    CreateBookRequest request,
  ) async {
    final cleanIsbn10 = request.isbn10 != null && request.isbn10!.trim().isNotEmpty
        ? IsbnUtils.normalize(request.isbn10!)
        : null;
    final cleanIsbn13 = request.isbn13 != null && request.isbn13!.trim().isNotEmpty
        ? IsbnUtils.normalize(request.isbn13!)
        : (cleanIsbn10 != null ? IsbnUtils.toIsbn13(cleanIsbn10) : null);

    final insertedId = await _db.withTenantTx(tenant, (tx) async {
      final rows = await tx.execute(
        Sql.named('''
          INSERT INTO books (
            user_id,
            google_books_id,
            isbn_13,
            isbn_10,
            title,
            subtitle,
            authors,
            description,
            cover_url,
            total_pages,
            medium,
            status
          ) VALUES (
            @userId::uuid,
            @googleBooksId,
            @isbn13,
            @isbn10,
            @title,
            @subtitle,
            @authorsJson::jsonb,
            @description,
            @coverUrl,
            @totalPages,
            @medium,
            @status
          )
          RETURNING id::text
        '''),
        parameters: {
          'userId': tenant.userId,
          'googleBooksId': request.googleBooksId,
          'isbn13': cleanIsbn13,
          'isbn10': cleanIsbn10,
          'title': request.title,
          'subtitle': request.subtitle,
          'authorsJson': jsonEncode(request.authors),
          'description': request.description,
          'coverUrl': request.coverUrl,
          'totalPages': request.totalPages,
          'medium': request.medium.wireValue,
          'status': request.status.wireValue,
        },
      );
      return rows.first.first as String;
    });

    final created = await getBookById(tenant, insertedId);
    return created!;
  }

  Future<Book?> updateBook(
    TenantContext tenant,
    String bookId,
    UpdateBookRequest request,
  ) async {
    final existing = await getBookById(tenant, bookId);
    if (existing == null) return null;

    final nextCoverUrl = request.coverUrl ?? existing.coverUrl;
    final resetCachedCover =
        request.coverUrl != null && request.coverUrl != existing.coverUrl;

    await _db.withTenantTx(tenant, (tx) async {
      await tx.execute(
        Sql.named('''
          UPDATE books
          SET title = @title,
              subtitle = @subtitle,
              authors = @authorsJson::jsonb,
              description = @description,
              cover_url = @coverUrl,
              cached_cover_path = CASE
                WHEN @resetCachedCover THEN NULL
                ELSE cached_cover_path
              END,
              total_pages = @totalPages,
              medium = @medium,
              status = @status,
              updated_at = NOW()
          WHERE user_id = @userId::uuid
            AND id = @bookId::uuid
            AND deleted_at IS NULL
        '''),
        parameters: {
          'userId': tenant.userId,
          'bookId': bookId,
          'title': (request.title != null && request.title!.isNotEmpty)
              ? request.title!
              : existing.title,
          'subtitle': request.subtitle ?? existing.subtitle,
          'authorsJson': jsonEncode(request.authors ?? existing.authors),
          'description': request.description ?? existing.description,
          'coverUrl': nextCoverUrl,
          'resetCachedCover': resetCachedCover,
          'totalPages': request.totalPages ?? existing.totalPages,
          'medium': (request.medium ?? existing.medium).wireValue,
          'status': (request.status ?? existing.status).wireValue,
        },
      );

      if (request.totalPages != null && request.totalPages! > 0) {
        await tx.execute(
          Sql.named('''
            UPDATE bookmarks
            SET progress_fraction = LEAST(1.0, GREATEST(0.0, page_number::double precision / @totalPages)),
                updated_at = NOW()
            WHERE user_id = @userId::uuid
              AND book_id = @bookId::uuid
              AND deleted_at IS NULL
          '''),
          parameters: {
            'userId': tenant.userId,
            'bookId': bookId,
            'totalPages': request.totalPages,
          },
        );
      }
    });

    return getBookById(tenant, bookId);
  }

  Future<void> updateCachedCoverPath(
    TenantContext tenant,
    String bookId,
    String cachedPath,
  ) async {
    await _db.withTenantTx(tenant, (tx) async {
      await tx.execute(
        Sql.named('''
          UPDATE books
          SET cached_cover_path = @cachedPath,
              updated_at = NOW()
          WHERE user_id = @userId::uuid
            AND id = @bookId::uuid
            AND deleted_at IS NULL
        '''),
        parameters: {
          'userId': tenant.userId,
          'bookId': bookId,
          'cachedPath': cachedPath,
        },
      );
    });
  }

  Future<bool> softDeleteBook(TenantContext tenant, String bookId) async {
    return _db.withTenantTx(tenant, (tx) async {
      final result = await tx.execute(
        Sql.named('''
          UPDATE books
          SET deleted_at = NOW(), updated_at = NOW()
          WHERE user_id = @userId::uuid
            AND id = @bookId::uuid
            AND deleted_at IS NULL
        '''),
        parameters: {'userId': tenant.userId, 'bookId': bookId},
      );
      return result.affectedRows > 0;
    });
  }

  static Book _mapBookRow(ResultRow row) {
    final map = row.toColumnMap();
    final rawAuthors = map['authors'];
    final List<String> authors;
    if (rawAuthors is List) {
      authors = rawAuthors.map((e) => e.toString()).toList();
    } else if (rawAuthors is String) {
      authors = (jsonDecode(rawAuthors) as List<dynamic>)
          .map((e) => e.toString())
          .toList();
    } else {
      authors = const [];
    }

    Bookmark? currentBookmark;
    final bmId = map['bm_id'] as String?;
    if (bmId != null) {
      currentBookmark = Bookmark(
        id: bmId,
        userId: map['user_id'] as String,
        bookId: map['id'] as String,
        pageNumber: map['bm_page_number'] as int,
        progressFraction: (map['bm_progress_fraction'] as num?)?.toDouble(),
        chapterIndex: map['bm_chapter_index'] as int?,
        anchorSnippet: map['bm_anchor_snippet'] as String?,
        resolvedCharOffset: map['bm_resolved_char_offset'] as int?,
        resolutionMethod: BookmarkResolutionMethod.fromWire(
          map['bm_resolution_method'] as String?,
        ),
        note: map['bm_note'] as String?,
        isCurrent: map['bm_is_current'] as bool? ?? true,
        createdAt: (map['bm_created_at'] as DateTime).toUtc(),
        updatedAt: (map['bm_updated_at'] as DateTime).toUtc(),
      );
    }

    return Book(
      id: map['id'] as String,
      userId: map['user_id'] as String,
      googleBooksId: map['google_books_id'] as String?,
      isbn13: map['isbn_13'] as String?,
      isbn10: map['isbn_10'] as String?,
      title: map['title'] as String,
      subtitle: map['subtitle'] as String?,
      authors: authors,
      description: map['description'] as String?,
      coverUrl: map['cover_url'] as String?,
      cachedCoverPath: map['cached_cover_path'] as String?,
      totalPages: map['total_pages'] as int?,
      medium: BookMedium.fromWire(map['medium'] as String?),
      status: ReadingStatus.fromWire(map['status'] as String?),
      lastReadAt: (map['last_read_at'] as DateTime?)?.toUtc(),
      createdAt: (map['created_at'] as DateTime).toUtc(),
      updatedAt: (map['updated_at'] as DateTime).toUtc(),
      hasVirtualCopy: map['has_virtual_copy'] as bool? ?? false,
      currentBookmark: currentBookmark,
    );
  }
}
