import 'dart:convert';

import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:postgres/postgres.dart';

import '../auth/tenant_context.dart';
import '../services/alignment/annotation_anchorer.dart';
import 'book_repository.dart';
import 'database.dart';
import 'virtual_copy_repository.dart';

/// Thrown for requests that are well-formed JSON but make no sense
/// (e.g. a highlight with no text, a link to another tenant's book).
class AnnotationValidationException implements Exception {
  const AnnotationValidationException(this.message);
  final String message;
}

class AnnotationRepository {
  AnnotationRepository(this._db, this._virtualCopies, this._books);

  final AppDatabase _db;
  final VirtualCopyRepository _virtualCopies;
  final BookRepository _books;

  static const _annotationColumns = '''
    a.id::text,
    a.user_id::text,
    a.book_id::text,
    a.parent_annotation_id::text,
    a.kind,
    a.highlighted_text,
    a.note_text,
    a.color,
    a.page_number,
    a.chapter_index,
    a.chapter_label,
    a.start_char_offset,
    a.end_char_offset,
    a.tags,
    a.created_at,
    a.updated_at
  ''';

  static const _referenceColumns = '''
    r.id::text,
    r.user_id::text,
    r.source_book_id::text,
    r.source_annotation_id::text,
    r.ref_type,
    r.relation_label,
    r.target_book_id::text,
    r.target_annotation_id::text,
    r.target_page_number,
    r.citation_locator,
    r.external_title,
    r.external_authors,
    r.external_isbn,
    r.external_google_books_id,
    r.external_url,
    r.note,
    r.created_at,
    r.updated_at,
    tb.title AS target_book_title,
    COALESCE(ta.highlighted_text, ta.note_text) AS target_annotation_preview
  ''';

  static const _referenceJoins = '''
    LEFT JOIN books tb
      ON tb.id = r.target_book_id AND tb.user_id = r.user_id AND tb.deleted_at IS NULL
    LEFT JOIN annotations ta
      ON ta.id = r.target_annotation_id AND ta.user_id = r.user_id AND ta.deleted_at IS NULL
  ''';

  // ---------------------------------------------------------------------------
  // Annotations
  // ---------------------------------------------------------------------------

  /// All annotations in a book (top-level and follow-ups), oldest thread
  /// first in reading order, each with its outgoing references.
  Future<List<Annotation>?> listForBook(
    TenantContext tenant,
    String bookId, {
    String? query,
    String? tag,
    HighlightColor? color,
  }) async {
    if (!await _bookExists(tenant, bookId)) return null;
    final rows = await _queryAnnotations(
      tenant,
      bookId: bookId,
      query: query,
      tag: tag,
      color: color,
    );
    return _withReferences(tenant, rows);
  }

  Future<List<AnnotationSearchHit>> search(
    TenantContext tenant, {
    String? query,
    String? tag,
    HighlightColor? color,
    int limit = 50,
  }) async {
    final rows = await _queryAnnotations(
      tenant,
      query: query,
      tag: tag,
      color: color,
      limit: limit,
      includeBook: true,
    );
    final annotations = await _withReferences(
      tenant,
      rows.map((r) => r.annotation).toList(),
    );
    return [
      for (var i = 0; i < rows.length; i++)
        AnnotationSearchHit(
          annotation: annotations[i],
          bookTitle: rows[i].bookTitle ?? '',
          bookAuthors: rows[i].bookAuthors,
        ),
    ];
  }

  Future<Annotation?> getById(TenantContext tenant, String annotationId) async {
    final rows = await _db.withTenantTx(tenant, (tx) async {
      return tx.execute(
        Sql.named('''
          SELECT $_annotationColumns
          FROM annotations a
          WHERE a.user_id = @userId::uuid
            AND a.id = @id::uuid
            AND a.deleted_at IS NULL
        '''),
        parameters: {'userId': tenant.userId, 'id': annotationId},
      );
    });
    if (rows.isEmpty) return null;
    return (await _withReferences(tenant, [_mapAnnotation(rows.first)])).first;
  }

  /// Returns null when the book doesn't exist for this tenant.
  Future<Annotation?> create(
    TenantContext tenant,
    String bookId,
    CreateAnnotationRequest req,
  ) async {
    if (!await _bookExists(tenant, bookId)) return null;

    final highlighted = _clean(req.highlightedText);
    final note = _clean(req.noteText);
    final hasOffsets = req.startCharOffset != null && req.endCharOffset != null;

    if (req.kind == AnnotationKind.highlight &&
        highlighted == null &&
        !hasOffsets) {
      throw const AnnotationValidationException(
        'A highlight needs the highlighted text or a selected span.',
      );
    }
    if (req.kind == AnnotationKind.note && note == null) {
      throw const AnnotationValidationException('A note needs some text.');
    }
    if (req.pageNumber != null && req.pageNumber! < 0) {
      throw const AnnotationValidationException('Page number must be positive.');
    }

    if (req.parentAnnotationId != null) {
      final parent = await getById(tenant, req.parentAnnotationId!);
      if (parent == null || parent.bookId != bookId) {
        throw const AnnotationValidationException(
          'The annotation you are replying to was not found in this book.',
        );
      }
    }

    // Place the highlight in the virtual copy, if there is one.
    var chapterIndex = req.chapterIndex;
    int? start;
    int? end;
    var text = highlighted;
    if (req.kind == AnnotationKind.highlight) {
      final anchorer = await _anchorerFor(tenant, bookId);
      if (anchorer != null) {
        final span = hasOffsets
            ? anchorer.spanFromOffsets(req.startCharOffset!, req.endCharOffset!)
            : anchorer.anchorQuote(highlighted!, pageNumber: req.pageNumber);
        if (span != null) {
          chapterIndex = span.chapterIndex;
          start = span.startCharOffset;
          end = span.endCharOffset;
          if (hasOffsets) text = anchorer.textFor(span).trim();
        }
      }
      if (text == null || text.isEmpty) {
        throw const AnnotationValidationException(
          'The selected span is outside the book text.',
        );
      }
    } else if (hasOffsets && req.parentAnnotationId == null) {
      // A note on a spot in the book (a page of an EPUB, which has no
      // printed page numbers): kept there if the spot is in the text.
      final span = (await _anchorerFor(
        tenant,
        bookId,
      ))?.spanFromOffsets(req.startCharOffset!, req.endCharOffset!);
      if (span != null) {
        chapterIndex = span.chapterIndex;
        start = span.startCharOffset;
        end = span.endCharOffset;
      }
    }

    final tags = normalizeAnnotationTags(req.tags, noteText: note);
    final id = await _db.withTenantTx(tenant, (tx) async {
      final rows = await tx.execute(
        Sql.named('''
          INSERT INTO annotations (
            user_id, book_id, parent_annotation_id, kind, highlighted_text,
            note_text, color, page_number, chapter_index, chapter_label,
            start_char_offset, end_char_offset, tags
          ) VALUES (
            @userId::uuid, @bookId::uuid, @parentId::uuid, @kind, @highlighted,
            @note, @color, @page, @chapterIndex, @chapterLabel,
            @start, @end, @tags::jsonb
          )
          RETURNING id::text
        '''),
        parameters: {
          'userId': tenant.userId,
          'bookId': bookId,
          'parentId': req.parentAnnotationId,
          'kind': req.kind.wireValue,
          'highlighted': req.kind == AnnotationKind.highlight ? text : null,
          'note': note,
          'color': req.kind == AnnotationKind.highlight
              ? (req.color ?? HighlightColor.amber).wireValue
              : req.color?.wireValue,
          'page': req.pageNumber,
          'chapterIndex': chapterIndex,
          'chapterLabel': _clean(req.chapterLabel),
          'start': start,
          'end': end,
          'tags': jsonEncode(tags),
        },
      );
      return rows.first.first as String;
    });
    return getById(tenant, id);
  }

  /// Partial update: only keys present in [patch] change. Changing the
  /// quote or page of a highlight re-anchors it.
  Future<Annotation?> update(
    TenantContext tenant,
    String bookId,
    String annotationId,
    Map<String, dynamic> patch,
  ) async {
    final existing = await getById(tenant, annotationId);
    if (existing == null || existing.bookId != bookId) return null;

    String? pick(String key, String? current) =>
        patch.containsKey(key) ? _clean(patch[key] as String?) : current;

    final highlighted = pick('highlightedText', existing.highlightedText);
    final note = pick('noteText', existing.noteText);
    final chapterLabel = pick('chapterLabel', existing.chapterLabel);
    final page = patch.containsKey('pageNumber')
        ? patch['pageNumber'] as int?
        : existing.pageNumber;
    final color = patch.containsKey('color')
        ? HighlightColor.fromWire(patch['color'] as String?)
        : existing.color;
    final tags = patch.containsKey('tags')
        ? normalizeAnnotationTags(
            (patch['tags'] as List<dynamic>).map((e) => e.toString()),
            noteText: note,
          )
        : normalizeAnnotationTags(existing.tags, noteText: note);

    if (existing.kind == AnnotationKind.highlight && highlighted == null) {
      throw const AnnotationValidationException(
        'A highlight needs the highlighted text.',
      );
    }
    if (existing.kind == AnnotationKind.note && note == null) {
      throw const AnnotationValidationException('A note needs some text.');
    }

    var chapterIndex = existing.chapterIndex;
    var start = existing.startCharOffset;
    var end = existing.endCharOffset;
    final requote =
        existing.kind == AnnotationKind.highlight &&
        (highlighted != existing.highlightedText || page != existing.pageNumber);
    if (requote) {
      final anchorer = await _anchorerFor(tenant, bookId);
      final span = anchorer?.anchorQuote(highlighted!, pageNumber: page);
      chapterIndex = span?.chapterIndex ?? existing.chapterIndex;
      start = span?.startCharOffset;
      end = span?.endCharOffset;
    }

    await _db.withTenantTx(tenant, (tx) async {
      await tx.execute(
        Sql.named('''
          UPDATE annotations
          SET highlighted_text = @highlighted,
              note_text = @note,
              color = @color,
              page_number = @page,
              chapter_index = @chapterIndex,
              chapter_label = @chapterLabel,
              start_char_offset = @start,
              end_char_offset = @end,
              tags = @tags::jsonb,
              updated_at = NOW()
          WHERE user_id = @userId::uuid AND id = @id::uuid
        '''),
        parameters: {
          'userId': tenant.userId,
          'id': annotationId,
          'highlighted': highlighted,
          'note': note,
          'color': color?.wireValue,
          'page': page,
          'chapterIndex': chapterIndex,
          'chapterLabel': chapterLabel,
          'start': start,
          'end': end,
          'tags': jsonEncode(tags),
        },
      );
    });
    return getById(tenant, annotationId);
  }

  /// Soft-deletes an annotation, its follow-ups, and links made from them.
  Future<bool> delete(
    TenantContext tenant,
    String bookId,
    String annotationId,
  ) async {
    return _db.withTenantTx(tenant, (tx) async {
      final rows = await tx.execute(
        Sql.named('''
          WITH RECURSIVE thread AS (
            SELECT id FROM annotations
            WHERE user_id = @userId::uuid
              AND book_id = @bookId::uuid
              AND id = @id::uuid
              AND deleted_at IS NULL
            UNION ALL
            SELECT a.id FROM annotations a
            JOIN thread t ON a.parent_annotation_id = t.id
            WHERE a.user_id = @userId::uuid AND a.deleted_at IS NULL
          )
          UPDATE annotations SET deleted_at = NOW(), updated_at = NOW()
          WHERE user_id = @userId::uuid AND id IN (SELECT id FROM thread)
          RETURNING id::text
        '''),
        parameters: {
          'userId': tenant.userId,
          'bookId': bookId,
          'id': annotationId,
        },
      );
      if (rows.isEmpty) return false;
      final ids = rows.map((r) => r.first as String).toList();
      await tx.execute(
        Sql.named('''
          UPDATE reference_links SET deleted_at = NOW(), updated_at = NOW()
          WHERE user_id = @userId::uuid
            AND deleted_at IS NULL
            AND source_annotation_id = ANY(@ids::uuid[])
        '''),
        parameters: {'userId': tenant.userId, 'ids': ids},
      );
      await tx.execute(
        Sql.named('''
          UPDATE reference_links SET target_annotation_id = NULL, updated_at = NOW()
          WHERE user_id = @userId::uuid
            AND target_annotation_id = ANY(@ids::uuid[])
        '''),
        parameters: {'userId': tenant.userId, 'ids': ids},
      );
      return true;
    });
  }

  /// Re-places every highlight in a book against its (new) virtual copy.
  /// Called after a virtual copy is linked or replaced. Highlights whose
  /// quote can't be found keep their page/label and lose their offsets.
  Future<({int anchored, int unanchored})> reanchorBook(
    TenantContext tenant,
    String bookId,
  ) async {
    final anchorer = await _anchorerFor(tenant, bookId);
    if (anchorer == null) return (anchored: 0, unanchored: 0);

    final highlights = await _db.withTenantTx(tenant, (tx) async {
      final rows = await tx.execute(
        Sql.named('''
          SELECT id::text, highlighted_text, page_number
          FROM annotations
          WHERE user_id = @userId::uuid
            AND book_id = @bookId::uuid
            AND kind = 'highlight'
            AND deleted_at IS NULL
            AND highlighted_text IS NOT NULL
        '''),
        parameters: {'userId': tenant.userId, 'bookId': bookId},
      );
      return rows
          .map(
            (r) => (
              id: r[0] as String,
              text: r[1] as String,
              page: r[2] as int?,
            ),
          )
          .toList();
    });

    var anchored = 0;
    final updates = <({String id, AnchoredSpan? span})>[];
    for (final h in highlights) {
      final span = anchorer.anchorQuote(h.text, pageNumber: h.page);
      if (span != null) anchored++;
      updates.add((id: h.id, span: span));
    }
    if (updates.isNotEmpty) {
      await _db.withTenantTx(tenant, (tx) async {
        for (final u in updates) {
          await tx.execute(
            Sql.named('''
              UPDATE annotations
              SET chapter_index = COALESCE(@chapterIndex, chapter_index),
                  start_char_offset = @start,
                  end_char_offset = @end,
                  updated_at = NOW()
              WHERE user_id = @userId::uuid AND id = @id::uuid
            '''),
            parameters: {
              'userId': tenant.userId,
              'id': u.id,
              'chapterIndex': u.span?.chapterIndex,
              'start': u.span?.startCharOffset,
              'end': u.span?.endCharOffset,
            },
          );
        }
      });
    }
    return (anchored: anchored, unanchored: highlights.length - anchored);
  }

  /// The virtual copy is gone: character offsets no longer mean anything.
  Future<void> clearAnchors(TenantContext tenant, String bookId) async {
    await _db.withTenantTx(tenant, (tx) async {
      await tx.execute(
        Sql.named('''
          UPDATE annotations
          SET start_char_offset = NULL, end_char_offset = NULL, updated_at = NOW()
          WHERE user_id = @userId::uuid
            AND book_id = @bookId::uuid
            AND start_char_offset IS NOT NULL
        '''),
        parameters: {'userId': tenant.userId, 'bookId': bookId},
      );
    });
  }

  // ---------------------------------------------------------------------------
  // Reference links
  // ---------------------------------------------------------------------------

  Future<ReferenceLink> createReference(
    TenantContext tenant,
    CreateReferenceRequest req,
  ) async {
    if (!await _bookExists(tenant, req.sourceBookId)) {
      throw const AnnotationValidationException('Source book not found.');
    }
    if (req.sourceAnnotationId != null) {
      final a = await getById(tenant, req.sourceAnnotationId!);
      if (a == null || a.bookId != req.sourceBookId) {
        throw const AnnotationValidationException(
          'Source annotation not found in that book.',
        );
      }
    }

    String? targetBookId;
    String? targetAnnotationId;
    switch (req.refType) {
      case ReferenceType.shelfBook:
        targetBookId = req.targetBookId;
        if (targetBookId == null || !await _bookExists(tenant, targetBookId)) {
          throw const AnnotationValidationException(
            'Pick a book from your shelf to link to.',
          );
        }
        if (req.targetAnnotationId != null) {
          final t = await getById(tenant, req.targetAnnotationId!);
          if (t == null || t.bookId != targetBookId) {
            throw const AnnotationValidationException(
              'That highlight or note is not in the linked book.',
            );
          }
          targetAnnotationId = t.id;
        }
      case ReferenceType.externalBook:
        if (_clean(req.externalTitle) == null) {
          throw const AnnotationValidationException(
            'An external book needs a title.',
          );
        }
      case ReferenceType.externalSource:
        final url = _clean(req.externalUrl);
        if (url == null && _clean(req.externalTitle) == null) {
          throw const AnnotationValidationException(
            'A source needs a link or a title.',
          );
        }
        if (url != null) {
          final uri = Uri.tryParse(url);
          if (uri == null ||
              !(uri.isScheme('http') || uri.isScheme('https')) ||
              uri.host.isEmpty) {
            throw const AnnotationValidationException(
              'Links must start with http:// or https://',
            );
          }
        }
    }

    final id = await _db.withTenantTx(tenant, (tx) async {
      final rows = await tx.execute(
        Sql.named('''
          INSERT INTO reference_links (
            user_id, source_book_id, source_annotation_id, ref_type,
            relation_label, target_book_id, target_annotation_id,
            target_page_number, citation_locator, external_title,
            external_authors, external_isbn, external_google_books_id,
            external_url, note
          ) VALUES (
            @userId::uuid, @sourceBookId::uuid, @sourceAnnotationId::uuid, @refType,
            @relation, @targetBookId::uuid, @targetAnnotationId::uuid,
            @targetPage, @locator, @title,
            @authors, @isbn, @gbId,
            @url, @note
          )
          RETURNING id::text
        '''),
        parameters: {
          'userId': tenant.userId,
          'sourceBookId': req.sourceBookId,
          'sourceAnnotationId': req.sourceAnnotationId,
          'refType': req.refType.wireValue,
          'relation': (req.relationLabel ?? ReferenceRelation.related).wireValue,
          'targetBookId': targetBookId,
          'targetAnnotationId': targetAnnotationId,
          'targetPage': req.targetPageNumber,
          'locator': _clean(req.citationLocator),
          'title': _clean(req.externalTitle),
          'authors': _clean(req.externalAuthors),
          'isbn': _clean(req.externalIsbn),
          'gbId': _clean(req.externalGoogleBooksId),
          'url': _clean(req.externalUrl),
          'note': _clean(req.note),
        },
      );
      return rows.first.first as String;
    });
    return (await getReference(tenant, id))!;
  }

  Future<ReferenceLink?> getReference(TenantContext tenant, String id) async {
    final rows = await _db.withTenantTx(tenant, (tx) async {
      return tx.execute(
        Sql.named('''
          SELECT $_referenceColumns
          FROM reference_links r
          $_referenceJoins
          WHERE r.user_id = @userId::uuid AND r.id = @id::uuid AND r.deleted_at IS NULL
        '''),
        parameters: {'userId': tenant.userId, 'id': id},
      );
    });
    return rows.isEmpty ? null : _mapReference(rows.first);
  }

  Future<bool> deleteReference(TenantContext tenant, String id) async {
    return _db.withTenantTx(tenant, (tx) async {
      final res = await tx.execute(
        Sql.named('''
          UPDATE reference_links SET deleted_at = NOW(), updated_at = NOW()
          WHERE user_id = @userId::uuid AND id = @id::uuid AND deleted_at IS NULL
        '''),
        parameters: {'userId': tenant.userId, 'id': id},
      );
      return res.affectedRows > 0;
    });
  }

  /// Book-level links made from this book (not attached to an annotation).
  Future<List<ReferenceLink>?> listBookReferences(
    TenantContext tenant,
    String bookId,
  ) async {
    if (!await _bookExists(tenant, bookId)) return null;
    final rows = await _db.withTenantTx(tenant, (tx) async {
      return tx.execute(
        Sql.named('''
          SELECT $_referenceColumns
          FROM reference_links r
          $_referenceJoins
          WHERE r.user_id = @userId::uuid
            AND r.source_book_id = @bookId::uuid
            AND r.source_annotation_id IS NULL
            AND r.deleted_at IS NULL
          ORDER BY r.created_at ASC
        '''),
        parameters: {'userId': tenant.userId, 'bookId': bookId},
      );
    });
    return rows.map(_mapReference).toList();
  }

  /// Links from other books (or this one) pointing at [bookId].
  Future<List<Backlink>?> backlinks(TenantContext tenant, String bookId) async {
    if (!await _bookExists(tenant, bookId)) return null;
    final rows = await _db.withTenantTx(tenant, (tx) async {
      return tx.execute(
        Sql.named('''
          SELECT $_referenceColumns,
                 sb.title AS source_title,
                 sb.authors AS source_authors
          FROM reference_links r
          $_referenceJoins
          JOIN books sb
            ON sb.id = r.source_book_id AND sb.user_id = r.user_id AND sb.deleted_at IS NULL
          WHERE r.user_id = @userId::uuid
            AND r.target_book_id = @bookId::uuid
            AND r.deleted_at IS NULL
          ORDER BY r.created_at DESC
        '''),
        parameters: {'userId': tenant.userId, 'bookId': bookId},
      );
    });

    final result = <Backlink>[];
    for (final row in rows) {
      final link = _mapReference(row);
      final m = row.toColumnMap();
      final source = link.sourceAnnotationId == null
          ? null
          : await getById(tenant, link.sourceAnnotationId!);
      result.add(
        Backlink(
          link: link,
          sourceBookTitle: m['source_title'] as String? ?? '',
          sourceBookAuthors: _stringList(m['source_authors']),
          sourceAnnotation: source,
        ),
      );
    }
    return result;
  }

  /// 1-tap "Add to Bookshelf" for a cited external book: adds it (or finds
  /// it already on the shelf by ISBN / Google Books id) and turns the link
  /// into a shelf cross-reference so it shows up as a backlink.
  Future<({ReferenceLink link, Book book, bool alreadyOnShelf})?>
  promoteExternalBook(
    TenantContext tenant,
    String referenceId, {
    DiscoveredBook? details,
  }) async {
    final ref = await getReference(tenant, referenceId);
    if (ref == null) return null;
    if (ref.refType != ReferenceType.externalBook) {
      throw const AnnotationValidationException(
        'Only external book citations can be added to the shelf.',
      );
    }

    Book? book;
    if (ref.externalIsbn != null) {
      book = await _books.findByIsbn(tenant, ref.externalIsbn!);
    }
    book ??= ref.externalGoogleBooksId == null
        ? null
        : await _findByGoogleBooksId(tenant, ref.externalGoogleBooksId!);
    final alreadyOnShelf = book != null;

    if (book == null) {
      final isbn = IsbnUtils.normalize(ref.externalIsbn ?? '');
      book = await _books.createBook(
        tenant,
        CreateBookRequest(
          title: details?.title ?? ref.externalTitle!,
          subtitle: details?.subtitle,
          authors: details?.authors.isNotEmpty == true
              ? details!.authors
              : splitAuthors(ref.externalAuthors),
          googleBooksId: details?.googleBooksId ?? ref.externalGoogleBooksId,
          isbn13: details?.isbn13 ?? (isbn.length == 13 ? isbn : null),
          isbn10: details?.isbn10 ?? (isbn.length == 10 ? isbn : null),
          description: details?.description,
          coverUrl: details?.coverUrl,
          totalPages: details?.totalPages,
        ),
      );
    }

    await _db.withTenantTx(tenant, (tx) async {
      await tx.execute(
        Sql.named('''
          UPDATE reference_links
          SET ref_type = 'shelf_book',
              target_book_id = @bookId::uuid,
              updated_at = NOW()
          WHERE user_id = @userId::uuid AND id = @id::uuid
        '''),
        parameters: {
          'userId': tenant.userId,
          'id': referenceId,
          'bookId': book!.id,
        },
      );
    });
    return (
      link: (await getReference(tenant, referenceId))!,
      book: book,
      alreadyOnShelf: alreadyOnShelf,
    );
  }

  // ---------------------------------------------------------------------------

  Future<List<_AnnotationRow>> _queryAnnotations(
    TenantContext tenant, {
    String? bookId,
    String? query,
    String? tag,
    HighlightColor? color,
    int? limit,
    bool includeBook = false,
  }) async {
    final q = query?.trim() ?? '';
    final cleanTag = tag == null ? null : normalizeAnnotationTags([tag]).firstOrNull;
    final where = <String>[
      'a.user_id = @userId::uuid',
      'a.deleted_at IS NULL',
      if (bookId != null) 'a.book_id = @bookId::uuid',
      if (includeBook) 'b.deleted_at IS NULL',
      if (color != null) 'a.color = @color',
      if (cleanTag != null) 'a.tags @> @tagJson::jsonb',
      if (q.isNotEmpty)
        "(a.search_tsv @@ websearch_to_tsquery('english', @q)"
            ' OR a.highlighted_text ILIKE @like'
            ' OR a.note_text ILIKE @like)',
    ];
    final order = q.isNotEmpty
        ? "ts_rank(a.search_tsv, websearch_to_tsquery('english', @q)) DESC, a.created_at DESC"
        : bookId != null
        ? 'COALESCE(a.start_char_offset, 2147483647), COALESCE(a.page_number, 2147483647), a.created_at'
        : 'a.created_at DESC';

    final rows = await _db.withTenantTx(tenant, (tx) async {
      return tx.execute(
        Sql.named('''
          SELECT $_annotationColumns
                 ${includeBook ? ', b.title AS book_title, b.authors AS book_authors' : ''}
          FROM annotations a
          ${includeBook ? 'JOIN books b ON b.id = a.book_id AND b.user_id = a.user_id' : ''}
          WHERE ${where.join(' AND ')}
          ORDER BY $order
          ${limit != null ? 'LIMIT $limit' : ''}
        '''),
        parameters: {
          'userId': tenant.userId,
          'bookId': ?bookId,
          if (color != null) 'color': color.wireValue,
          if (cleanTag != null) 'tagJson': jsonEncode([cleanTag]),
          if (q.isNotEmpty) 'q': q,
          if (q.isNotEmpty) 'like': '%${_escapeLike(q)}%',
        },
      );
    });
    return rows.map((r) {
      final m = r.toColumnMap();
      return _AnnotationRow(
        _mapAnnotation(r),
        m['book_title'] as String?,
        _stringList(m['book_authors']),
      );
    }).toList();
  }

  Future<List<Annotation>> _withReferences(
    TenantContext tenant,
    List<dynamic> rowsOrAnnotations,
  ) async {
    final annotations = [
      for (final r in rowsOrAnnotations)
        r is _AnnotationRow ? r.annotation : r as Annotation,
    ];
    if (annotations.isEmpty) return annotations;
    final rows = await _db.withTenantTx(tenant, (tx) async {
      return tx.execute(
        Sql.named('''
          SELECT $_referenceColumns
          FROM reference_links r
          $_referenceJoins
          WHERE r.user_id = @userId::uuid
            AND r.deleted_at IS NULL
            AND r.source_annotation_id = ANY(@ids::uuid[])
          ORDER BY r.created_at ASC
        '''),
        parameters: {
          'userId': tenant.userId,
          'ids': annotations.map((a) => a.id).toList(),
        },
      );
    });
    final byAnnotation = <String, List<ReferenceLink>>{};
    for (final r in rows) {
      final link = _mapReference(r);
      byAnnotation.putIfAbsent(link.sourceAnnotationId!, () => []).add(link);
    }
    return [
      for (final a in annotations)
        _copyWithReferences(a, byAnnotation[a.id] ?? const []),
    ];
  }

  Future<AnnotationAnchorer?> _anchorerFor(
    TenantContext tenant,
    String bookId,
  ) async {
    final chapters = await _virtualCopies.getChaptersWithText(tenant, bookId);
    if (chapters.isEmpty) return null;
    final meta = await _db.withTenantTx(tenant, (tx) async {
      return tx.execute(
        Sql.named('''
          SELECT vc.format, vc.pdf_page_offset, b.total_pages
          FROM virtual_copies vc
          JOIN books b ON b.id = vc.book_id
          WHERE vc.user_id = @userId::uuid AND vc.book_id = @bookId::uuid
        '''),
        parameters: {'userId': tenant.userId, 'bookId': bookId},
      );
    });
    if (meta.isEmpty) return null;
    final m = meta.first.toColumnMap();
    return AnnotationAnchorer(
      chapters: chapters,
      format: VirtualCopyFormat.fromWire(m['format'] as String?),
      pdfPageOffset: m['pdf_page_offset'] as int? ?? 0,
      totalPages: m['total_pages'] as int?,
    );
  }

  Future<bool> _bookExists(TenantContext tenant, String bookId) async {
    return (await _books.getBookById(tenant, bookId)) != null;
  }

  Future<Book?> _findByGoogleBooksId(TenantContext tenant, String gbId) async {
    final rows = await _db.withTenantTx(tenant, (tx) async {
      return tx.execute(
        Sql.named('''
          SELECT id::text FROM books
          WHERE user_id = @userId::uuid
            AND google_books_id = @gbId
            AND deleted_at IS NULL
          LIMIT 1
        '''),
        parameters: {'userId': tenant.userId, 'gbId': gbId},
      );
    });
    if (rows.isEmpty) return null;
    return _books.getBookById(tenant, rows.first.first as String);
  }

  static Annotation _mapAnnotation(ResultRow row) {
    final m = row.toColumnMap();
    return Annotation(
      id: m['id'] as String,
      userId: m['user_id'] as String,
      bookId: m['book_id'] as String,
      parentAnnotationId: m['parent_annotation_id'] as String?,
      kind: AnnotationKind.fromWire(m['kind'] as String?),
      highlightedText: m['highlighted_text'] as String?,
      noteText: m['note_text'] as String?,
      color: HighlightColor.fromWire(m['color'] as String?),
      pageNumber: m['page_number'] as int?,
      chapterIndex: m['chapter_index'] as int?,
      chapterLabel: m['chapter_label'] as String?,
      startCharOffset: m['start_char_offset'] as int?,
      endCharOffset: m['end_char_offset'] as int?,
      tags: _stringList(m['tags']),
      createdAt: m['created_at'] as DateTime,
      updatedAt: m['updated_at'] as DateTime,
    );
  }

  static ReferenceLink _mapReference(ResultRow row) {
    final m = row.toColumnMap();
    return ReferenceLink(
      id: m['id'] as String,
      userId: m['user_id'] as String,
      sourceBookId: m['source_book_id'] as String,
      sourceAnnotationId: m['source_annotation_id'] as String?,
      refType: ReferenceType.fromWire(m['ref_type'] as String?),
      relationLabel: ReferenceRelation.fromWire(m['relation_label'] as String?),
      targetBookId: m['target_book_id'] as String?,
      targetAnnotationId: m['target_annotation_id'] as String?,
      targetPageNumber: m['target_page_number'] as int?,
      citationLocator: m['citation_locator'] as String?,
      externalTitle: m['external_title'] as String?,
      externalAuthors: m['external_authors'] as String?,
      externalIsbn: m['external_isbn'] as String?,
      externalGoogleBooksId: m['external_google_books_id'] as String?,
      externalUrl: m['external_url'] as String?,
      note: m['note'] as String?,
      createdAt: m['created_at'] as DateTime,
      updatedAt: m['updated_at'] as DateTime,
      targetBookTitle: m['target_book_title'] as String?,
      targetAnnotationPreview: m['target_annotation_preview'] as String?,
    );
  }

  static Annotation _copyWithReferences(Annotation a, List<ReferenceLink> refs) =>
      Annotation(
        id: a.id,
        userId: a.userId,
        bookId: a.bookId,
        parentAnnotationId: a.parentAnnotationId,
        kind: a.kind,
        highlightedText: a.highlightedText,
        noteText: a.noteText,
        color: a.color,
        pageNumber: a.pageNumber,
        chapterIndex: a.chapterIndex,
        chapterLabel: a.chapterLabel,
        startCharOffset: a.startCharOffset,
        endCharOffset: a.endCharOffset,
        tags: a.tags,
        references: refs,
        createdAt: a.createdAt,
        updatedAt: a.updatedAt,
      );

  static List<String> _stringList(Object? value) {
    if (value == null) return const [];
    final decoded = value is String ? jsonDecode(value) : value;
    if (decoded is List) return decoded.map((e) => e.toString()).toList();
    return const [];
  }

  /// "A; B", "A & B", "A and B" split into authors. Commas only separate
  /// authors when there is no semicolon ("Tversky, Amos; Kahneman, Daniel").
  static List<String> splitAuthors(String? authors) {
    final raw = authors ?? '';
    final separator = raw.contains(';')
        ? RegExp(r'\s*(?:;|&|\band\b)\s*')
        : RegExp(r'\s*(?:,|&|\band\b)\s*');
    return raw
        .split(separator)
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
  }

  static String? _clean(String? s) {
    final t = s?.trim();
    return (t == null || t.isEmpty) ? null : t;
  }

  static String _escapeLike(String s) =>
      s.replaceAll(r'\', r'\\').replaceAll('%', r'\%').replaceAll('_', r'\_');
}

class _AnnotationRow {
  const _AnnotationRow(this.annotation, this.bookTitle, this.bookAuthors);
  final Annotation annotation;
  final String? bookTitle;
  final List<String> bookAuthors;
}
