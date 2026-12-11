import 'dart:convert';
import 'dart:io';

import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:postgres/postgres.dart';

import '../auth/tenant_context.dart';
import '../services/alignment/bookmark_position_resolver.dart';
import '../services/parsers/image_locator.dart';
import '../services/parsers/parsed_book_models.dart';
import '../services/parsers/style_locator.dart';
import 'database.dart';

class VirtualCopyRepository {
  const VirtualCopyRepository(this._db);

  final AppDatabase _db;

  Future<VirtualCopyOverview?> saveParsedVirtualCopy(
    TenantContext tenant, {
    required String bookId,
    required VirtualCopySourceType sourceType,
    required VirtualCopyFormat format,
    required String storedFilePath,
    required ParsedVirtualBook parsedBook,
    String? originUri,
  }) async {
    final exists = await _db.withTenantTx(tenant, (tx) async {
      final bookRows = await tx.execute(
        Sql.named('''
          SELECT id FROM books
          WHERE user_id = @userId::uuid
            AND id = @bookId::uuid
            AND deleted_at IS NULL
        '''),
        parameters: {'userId': tenant.userId, 'bookId': bookId},
      );
      if (bookRows.isEmpty) return false;

      // Replace any previous virtual copy for this book
      await tx.execute(
        Sql.named('''
          DELETE FROM virtual_copies
          WHERE user_id = @userId::uuid AND book_id = @bookId::uuid
        '''),
        parameters: {'userId': tenant.userId, 'bookId': bookId},
      );

      final copyRows = await tx.execute(
        Sql.named('''
          INSERT INTO virtual_copies (
            user_id,
            book_id,
            source_type,
            format,
            origin_uri,
            stored_file_path,
            total_char_length,
            total_words,
            pdf_page_offset,
            parse_status
          ) VALUES (
            @userId::uuid,
            @bookId::uuid,
            @sourceType,
            @format,
            @originUri,
            @storedFilePath,
            @totalCharLength,
            @totalWords,
            0,
            'ready'
          )
          RETURNING id::text
        '''),
        parameters: {
          'userId': tenant.userId,
          'bookId': bookId,
          'sourceType': sourceType.wireValue,
          'format': format.wireValue,
          'originUri': originUri,
          'storedFilePath': storedFilePath,
          'totalCharLength': parsedBook.totalCharLength,
          'totalWords': parsedBook.totalWords,
        },
      );
      final copyId = copyRows.first.first as String;

      for (final ch in parsedBook.chapters) {
        await tx.execute(
          Sql.named('''
            INSERT INTO virtual_chapters (
              user_id,
              virtual_copy_id,
              chapter_index,
              title,
              start_char_offset,
              end_char_offset,
              word_count,
              start_pdf_page,
              end_pdf_page,
              extracted_text,
              headings,
              images,
              styles,
              pdf_page_starts,
              source_path
            ) VALUES (
              @userId::uuid,
              @copyId::uuid,
              @chapterIndex,
              @title,
              @startCharOffset,
              @endCharOffset,
              @wordCount,
              @startPdfPage,
              @endPdfPage,
              @extractedText,
              @headings::jsonb,
              @images::jsonb,
              @styles::jsonb,
              @pdfPageStarts::jsonb,
              @sourcePath
            )
          '''),
          parameters: {
            'userId': tenant.userId,
            'copyId': copyId,
            'chapterIndex': ch.chapterIndex,
            'title': ch.title,
            'startCharOffset': ch.startCharOffset,
            'endCharOffset': ch.endCharOffset,
            'wordCount': ch.wordCount,
            'startPdfPage': ch.startPdfPage,
            'endPdfPage': ch.endPdfPage,
            'extractedText': ch.extractedText,
            'headings': jsonEncode([for (final h in ch.headings) h.toJson()]),
            'images': jsonEncode([for (final i in ch.images) i.toJson()]),
            'styles': jsonEncode([for (final r in ch.styles) r.toJson()]),
            'pdfPageStarts': jsonEncode(ch.pdfPageStarts),
            'sourcePath': ch.sourcePath,
          },
        );
      }

      return true;
    });

    if (!exists) return null;

    await realignCurrentBookmarkIfPresent(tenant, bookId);
    return getOverview(tenant, bookId);
  }

  Future<VirtualCopyOverview?> getOverview(
    TenantContext tenant,
    String bookId,
  ) async {
    return _db.withTenantTx(tenant, (tx) async {
      final copyRows = await tx.execute(
        Sql.named('''
          SELECT
            id::text,
            user_id::text,
            book_id::text,
            source_type,
            format,
            origin_uri,
            stored_file_path,
            total_char_length,
            total_words,
            pdf_page_offset,
            parse_status,
            created_at,
            updated_at
          FROM virtual_copies
          WHERE user_id = @userId::uuid AND book_id = @bookId::uuid
        '''),
        parameters: {'userId': tenant.userId, 'bookId': bookId},
      );
      if (copyRows.isEmpty) return null;
      final copy = _mapCopyRow(copyRows.first);

      final chapterRows = await tx.execute(
        Sql.named('''
          SELECT
            id::text,
            user_id::text,
            virtual_copy_id::text,
            chapter_index,
            title,
            start_char_offset,
            end_char_offset,
            word_count,
            start_pdf_page,
            end_pdf_page,
            pdf_page_starts,
            source_path
            -- cached_full_summary deliberately omitted: it may describe a
            -- chapter past the bookmark (if the bookmark moved back).
          FROM virtual_chapters
          WHERE user_id = @userId::uuid AND virtual_copy_id = @copyId::uuid
          ORDER BY chapter_index ASC
        '''),
        parameters: {'userId': tenant.userId, 'copyId': copy.id},
      );
      final chaptersMeta = chapterRows
          .map((r) => _mapChapterRow(r, includeText: false))
          .toList();

      BookmarkAlignmentPreview? alignment;
      final bmRows = await tx.execute(
        Sql.named('''
          SELECT
            bm.id::text,
            bm.page_number,
            bm.chapter_index,
            bm.anchor_snippet,
            bm.resolved_char_offset,
            bm.resolution_method,
            b.total_pages
          FROM bookmarks bm
          JOIN books b ON b.id = bm.book_id
          WHERE bm.user_id = @userId::uuid
            AND bm.book_id = @bookId::uuid
            AND bm.is_current = TRUE
            AND bm.deleted_at IS NULL
        '''),
        parameters: {'userId': tenant.userId, 'bookId': bookId},
      );

      if (bmRows.isNotEmpty && chaptersMeta.isNotEmpty) {
        final bmMap = bmRows.first.toColumnMap();
        final resolvedOffset = bmMap['resolved_char_offset'] as int?;
        final totalChars = copy.totalCharLength ?? chaptersMeta.last.endCharOffset;

        if (resolvedOffset != null) {
          VirtualChapter matchedChapter = chaptersMeta.first;
          for (final ch in chaptersMeta) {
            if (resolvedOffset >= ch.startCharOffset &&
                resolvedOffset <= ch.endCharOffset) {
              matchedChapter = ch;
              break;
            }
            if (ch.startCharOffset <= resolvedOffset) {
              matchedChapter = ch;
            }
          }

          final textRows = await tx.execute(
            Sql.named('''
              SELECT extracted_text
              FROM virtual_chapters
              WHERE id = @chapterId::uuid AND user_id = @userId::uuid
            '''),
            parameters: {
              'chapterId': matchedChapter.id,
              'userId': tenant.userId,
            },
          );
          final chapterText = textRows.isNotEmpty
              ? (textRows.first.first as String? ?? '')
              : '';
          final localCutoff = (resolvedOffset - matchedChapter.startCharOffset)
              .clamp(0, chapterText.length);

          alignment = BookmarkAlignmentPreview(
            resolvedCharOffset: resolvedOffset,
            totalCharLength: totalChars,
            resolutionMethod:
                bmMap['resolution_method'] as String? ?? 'proportional',
            chapterIndex: matchedChapter.chapterIndex,
            chapterTitle: matchedChapter.title,
            endingPreviewSnippet: BookmarkPositionResolver.extractTrailingPreview(
              chapterText,
              localCutoff,
            ),
          );
        }
      }

      return VirtualCopyOverview(
        virtualCopy: copy,
        chapters: chaptersMeta,
        currentAlignment: alignment,
      );
    });
  }

  Future<List<VirtualChapter>> getChaptersWithText(
    TenantContext tenant,
    String bookId,
  ) async {
    return _db.withTenantTx(tenant, (tx) async {
      final rows = await tx.execute(
        Sql.named('''
          SELECT
            vc_ch.id::text,
            vc_ch.user_id::text,
            vc_ch.virtual_copy_id::text,
            vc_ch.chapter_index,
            vc_ch.title,
            vc_ch.start_char_offset,
            vc_ch.end_char_offset,
            vc_ch.word_count,
            vc_ch.start_pdf_page,
            vc_ch.end_pdf_page,
            vc_ch.extracted_text,
            vc_ch.cached_full_summary,
            vc_ch.headings,
            vc_ch.images,
            vc_ch.styles
          FROM virtual_chapters vc_ch
          JOIN virtual_copies vc ON vc.id = vc_ch.virtual_copy_id
          WHERE vc.user_id = @userId::uuid
            AND vc.book_id = @bookId::uuid
          ORDER BY vc_ch.chapter_index ASC
        '''),
        parameters: {'userId': tenant.userId, 'bookId': bookId},
      );
      return rows.map((r) => _mapChapterRow(r, includeText: true)).toList();
    });
  }

  Future<ChapterContentSlice?> getChapterSlice(
    TenantContext tenant,
    String bookId,
    int chapterIndex, {
    required bool spoilerSafe,
  }) async {
    return _db.withTenantTx(tenant, (tx) async {
      final chRows = await tx.execute(
        Sql.named('''
          SELECT
            vc_ch.id::text,
            vc_ch.user_id::text,
            vc_ch.virtual_copy_id::text,
            vc_ch.chapter_index,
            vc_ch.title,
            vc_ch.start_char_offset,
            vc_ch.end_char_offset,
            vc_ch.word_count,
            vc_ch.start_pdf_page,
            vc_ch.end_pdf_page,
            vc_ch.extracted_text,
            vc_ch.cached_full_summary,
            vc_ch.headings,
            vc_ch.images,
            vc_ch.styles
          FROM virtual_chapters vc_ch
          JOIN virtual_copies vc ON vc.id = vc_ch.virtual_copy_id
          WHERE vc.user_id = @userId::uuid
            AND vc.book_id = @bookId::uuid
            AND vc_ch.chapter_index = @chapterIndex
        '''),
        parameters: {
          'userId': tenant.userId,
          'bookId': bookId,
          'chapterIndex': chapterIndex,
        },
      );
      if (chRows.isEmpty) return null;
      final chapter = _mapChapterRow(chRows.first, includeText: true);

      int? cutoff;
      if (spoilerSafe) {
        final bmRows = await tx.execute(
          Sql.named('''
            SELECT resolved_char_offset
            FROM bookmarks
            WHERE user_id = @userId::uuid
              AND book_id = @bookId::uuid
              AND is_current = TRUE
              AND deleted_at IS NULL
          '''),
          parameters: {'userId': tenant.userId, 'bookId': bookId},
        );
        cutoff = bmRows.isNotEmpty ? (bmRows.first.first as int?) : 0;
        cutoff ??= 0;
      }

      return BookmarkPositionResolver.sliceChapter(
        chapter,
        spoilerSafe: spoilerSafe,
        maxCharOffset: cutoff,
      );
    });
  }

  /// Resolves and persists `resolved_char_offset`, `chapter_index`, and
  /// `resolution_method` on the book's current bookmark if a virtual copy exists.
  Future<BookmarkAlignmentPreview?> realignCurrentBookmarkIfPresent(
    TenantContext tenant,
    String bookId, {
    int? overrideCharOffset,
  }) async {
    final chapters = await getChaptersWithText(tenant, bookId);
    if (chapters.isEmpty) return null;

    return _db.withTenantTx(tenant, (tx) async {
      final metaRows = await tx.execute(
        Sql.named('''
          SELECT
            vc.format,
            vc.pdf_page_offset,
            b.total_pages,
            bm.id::text AS bm_id,
            bm.page_number,
            bm.chapter_index,
            bm.anchor_snippet
          FROM virtual_copies vc
          JOIN books b ON b.id = vc.book_id
          JOIN bookmarks bm
            ON bm.book_id = b.id
           AND bm.user_id = b.user_id
           AND bm.is_current = TRUE
           AND bm.deleted_at IS NULL
          WHERE vc.user_id = @userId::uuid
            AND vc.book_id = @bookId::uuid
        '''),
        parameters: {'userId': tenant.userId, 'bookId': bookId},
      );
      if (metaRows.isEmpty) return null;

      final m = metaRows.first.toColumnMap();
      final resolved = BookmarkPositionResolver.resolve(
        format: VirtualCopyFormat.fromWire(m['format'] as String?),
        chaptersWithText: chapters,
        pageNumber: m['page_number'] as int,
        totalPages: m['total_pages'] as int?,
        pdfPageOffset: m['pdf_page_offset'] as int? ?? 0,
        chapterIndex: m['chapter_index'] as int?,
        anchorSnippet: m['anchor_snippet'] as String?,
        overrideCharOffset: overrideCharOffset,
      );

      await tx.execute(
        Sql.named('''
          UPDATE bookmarks
          SET resolved_char_offset = @offset,
              chapter_index = @chapterIndex,
              resolution_method = @method,
              updated_at = NOW()
          WHERE user_id = @userId::uuid
            AND id = @bmId::uuid
        '''),
        parameters: {
          'userId': tenant.userId,
          'bmId': m['bm_id'] as String,
          'offset': resolved.resolvedCharOffset,
          'chapterIndex': resolved.chapterIndex,
          'method': resolved.method.wireValue,
        },
      );

      return resolved.toPreview();
    });
  }

  Future<VirtualCopyOverview?> calibratePdfPageOffset(
    TenantContext tenant,
    String bookId,
    int pdfPageOffset,
  ) async {
    final updated = await _db.withTenantTx(tenant, (tx) async {
      final res = await tx.execute(
        Sql.named('''
          UPDATE virtual_copies
          SET pdf_page_offset = @offset,
              updated_at = NOW()
          WHERE user_id = @userId::uuid
            AND book_id = @bookId::uuid
        '''),
        parameters: {
          'userId': tenant.userId,
          'bookId': bookId,
          'offset': pdfPageOffset,
        },
      );
      return res.affectedRows > 0;
    });
    if (!updated) return null;

    await realignCurrentBookmarkIfPresent(tenant, bookId);
    return getOverview(tenant, bookId);
  }

  Future<BookmarkAlignmentPreview?> nudgeCurrentBookmark(
    TenantContext tenant,
    String bookId,
    int direction,
  ) async {
    final chapters = await getChaptersWithText(tenant, bookId);
    if (chapters.isEmpty) return null;
    final fullText = chapters.map((c) => c.extractedText ?? '').join();

    final meta = await _db.withTenantTx(tenant, (tx) async {
      final rows = await tx.execute(
        Sql.named('''
          SELECT
            vc.format,
            vc.pdf_page_offset,
            b.total_pages,
            bm.page_number,
            bm.chapter_index,
            bm.anchor_snippet,
            bm.resolved_char_offset
          FROM virtual_copies vc
          JOIN books b ON b.id = vc.book_id
          JOIN bookmarks bm
            ON bm.book_id = b.id
           AND bm.user_id = b.user_id
           AND bm.is_current = TRUE
           AND bm.deleted_at IS NULL
          WHERE vc.user_id = @userId::uuid
            AND vc.book_id = @bookId::uuid
        '''),
        parameters: {'userId': tenant.userId, 'bookId': bookId},
      );
      return rows.isEmpty ? null : rows.first.toColumnMap();
    });
    if (meta == null) return null;

    // The position the bookmark itself resolves to (anchor phrase, PDF page,
    // chapter or page ratio) is always a stop, so the reader can step back
    // onto it exactly after nudging away.
    final natural = BookmarkPositionResolver.resolve(
      format: VirtualCopyFormat.fromWire(meta['format'] as String?),
      chaptersWithText: chapters,
      pageNumber: meta['page_number'] as int,
      totalPages: meta['total_pages'] as int?,
      pdfPageOffset: meta['pdf_page_offset'] as int? ?? 0,
      // bookmarks.chapter_index is overwritten with the *resolved* chapter on
      // every alignment (including nudges), so it is not a trustworthy input
      // here: using it would make the anchor drift after crossing chapters.
      anchorSnippet: meta['anchor_snippet'] as String?,
    ).resolvedCharOffset;

    final current = meta['resolved_char_offset'] as int? ?? natural;
    final nudged = BookmarkPositionResolver.nudgeToBoundary(
      fullText,
      current,
      direction,
      anchorOffset: natural,
      chapterBoundaries: chapters.map((c) => c.startCharOffset),
    );
    return realignCurrentBookmarkIfPresent(
      tenant,
      bookId,
      overrideCharOffset: nudged,
    );
  }

  Future<bool> deleteVirtualCopy(
    TenantContext tenant,
    String bookId,
  ) async {
    String? storedPath;
    final deleted = await _db.withTenantTx(tenant, (tx) async {
      final rows = await tx.execute(
        Sql.named('''
          DELETE FROM virtual_copies
          WHERE user_id = @userId::uuid AND book_id = @bookId::uuid
          RETURNING stored_file_path
        '''),
        parameters: {'userId': tenant.userId, 'bookId': bookId},
      );
      if (rows.isEmpty) return false;
      storedPath = rows.first.first as String?;

      await tx.execute(
        Sql.named('''
          UPDATE bookmarks
          SET resolved_char_offset = NULL,
              resolution_method = NULL,
              updated_at = NOW()
          WHERE user_id = @userId::uuid
            AND book_id = @bookId::uuid
        '''),
        parameters: {'userId': tenant.userId, 'bookId': bookId},
      );
      return true;
    });

    if (storedPath != null && storedPath!.isNotEmpty) {
      final file = File(storedPath!);
      if (file.existsSync()) {
        try {
          await file.delete();
        } catch (_) {}
      }
    }
    return deleted;
  }

  static VirtualCopy _mapCopyRow(ResultRow row) {
    final m = row.toColumnMap();
    return VirtualCopy(
      id: m['id'] as String,
      userId: m['user_id'] as String,
      bookId: m['book_id'] as String,
      sourceType: VirtualCopySourceType.fromWire(m['source_type'] as String?),
      format: VirtualCopyFormat.fromWire(m['format'] as String?),
      originUri: m['origin_uri'] as String?,
      storedFilePath: m['stored_file_path'] as String?,
      totalCharLength: m['total_char_length'] as int?,
      totalWords: m['total_words'] as int?,
      pdfPageOffset: m['pdf_page_offset'] as int? ?? 0,
      parseStatus: m['parse_status'] as String? ?? 'ready',
      createdAt: (m['created_at'] as DateTime).toUtc(),
      updatedAt: (m['updated_at'] as DateTime).toUtc(),
    );
  }

  static VirtualChapter _mapChapterRow(
    ResultRow row, {
    required bool includeText,
  }) {
    final m = row.toColumnMap();
    return VirtualChapter(
      id: m['id'] as String,
      userId: m['user_id'] as String,
      virtualCopyId: m['virtual_copy_id'] as String,
      chapterIndex: m['chapter_index'] as int,
      title: m['title'] as String,
      startCharOffset: m['start_char_offset'] as int,
      endCharOffset: m['end_char_offset'] as int,
      wordCount: m['word_count'] as int,
      startPdfPage: m['start_pdf_page'] as int?,
      endPdfPage: m['end_pdf_page'] as int?,
      extractedText: includeText ? m['extracted_text'] as String? : null,
      cachedFullSummary: m['cached_full_summary'] as String?,
      headings: _headingsFrom(m['headings'], m['start_char_offset'] as int),
      images: m.containsKey('images')
          ? _imagesFrom(m['images'], m['start_char_offset'] as int)
          : const [],
      styles: m.containsKey('styles')
          ? _stylesFrom(m['styles'], m['start_char_offset'] as int)
          : const [],
      pdfPageStarts: _pageStartsFrom(
        m['pdf_page_starts'],
        m['start_char_offset'] as int,
      ),
      sourcePath: switch (m['source_path']) {
        final String path when path.isNotEmpty => path,
        _ => null,
      },
    );
  }

  /// Stored chapter-relative page starts → book-wide offsets.
  static List<int> _pageStartsFrom(Object? raw, int chapterStart) {
    final list = raw is String ? jsonDecode(raw) : raw;
    if (list is! List) return const [];
    return [for (final o in list) chapterStart + (o as int)];
  }

  /// Stored chapter-relative styling → book-wide [TextStyleRun]s.
  static List<TextStyleRun> _stylesFrom(Object? raw, int chapterStart) {
    final list = raw is String ? jsonDecode(raw) : raw;
    if (list is! List) return const [];
    return [
      for (final r in list)
        if (LocatedStyle.fromJson((r as Map).cast<String, dynamic>())
            case final s?)
          TextStyleRun(
            kind: s.kind,
            startCharOffset: chapterStart + s.start,
            endCharOffset: chapterStart + s.end,
          ),
    ];
  }

  /// Stored chapter-relative images → book-wide [ChapterImage]s.
  static List<ChapterImage> _imagesFrom(Object? raw, int chapterStart) {
    final list = raw is String ? jsonDecode(raw) : raw;
    if (list is! List) return const [];
    final images = <ChapterImage>[];
    for (var i = 0; i < list.length; i++) {
      final image = LocatedImage.fromJson(
        (list[i] as Map).cast<String, dynamic>(),
      );
      images.add(
        ChapterImage(
          index: i,
          startCharOffset: chapterStart + image.offset,
          width: image.width,
          height: image.height,
          alt: image.alt,
        ),
      );
    }
    return images;
  }

  /// Where picture [imageIndex] of a chapter comes from, with the book
  /// file it's taken from; null if there's no such picture.
  Future<({LocatedImage image, String? storedFilePath})?> getChapterImage(
    TenantContext tenant,
    String bookId,
    int chapterIndex,
    int imageIndex,
  ) {
    return _db.withTenantTx(tenant, (tx) async {
      final rows = await tx.execute(
        Sql.named('''
          SELECT vc_ch.images, vc.stored_file_path
          FROM virtual_chapters vc_ch
          JOIN virtual_copies vc ON vc.id = vc_ch.virtual_copy_id
          WHERE vc.user_id = @userId::uuid
            AND vc.book_id = @bookId::uuid
            AND vc_ch.chapter_index = @chapterIndex
        '''),
        parameters: {
          'userId': tenant.userId,
          'bookId': bookId,
          'chapterIndex': chapterIndex,
        },
      );
      if (rows.isEmpty) return null;
      final raw = rows.first[0];
      final list = raw is String ? jsonDecode(raw) : raw;
      if (list is! List || imageIndex < 0 || imageIndex >= list.length) {
        return null;
      }
      return (
        image: LocatedImage.fromJson(
          (list[imageIndex] as Map).cast<String, dynamic>(),
        ),
        storedFilePath: rows.first[1] as String?,
      );
    });
  }

  /// Stored chapter-relative headings → book-wide [ChapterHeading]s.
  static List<ChapterHeading> _headingsFrom(Object? raw, int chapterStart) {
    final list = raw is String ? jsonDecode(raw) : raw;
    if (list is! List) return const [];
    return [
      for (final h in list.cast<Map<String, dynamic>>())
        ChapterHeading(
          title: h['title'] as String,
          level: h['level'] as int,
          startCharOffset: chapterStart + (h['start'] as int),
          endCharOffset: chapterStart + (h['end'] as int),
        ),
    ];
  }
}
