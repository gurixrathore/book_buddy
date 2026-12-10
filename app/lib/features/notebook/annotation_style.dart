import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:flutter/material.dart';

/// Swatch colors for highlights. Kept soft so text on top stays readable
/// in both light and dark themes.
Color highlightSwatch(HighlightColor color, {required bool dark}) {
  return switch (color) {
    HighlightColor.amber => dark ? const Color(0xFF8A6A12) : const Color(0xFFFFE08A),
    HighlightColor.sage => dark ? const Color(0xFF41633F) : const Color(0xFFCFE8C4),
    HighlightColor.sky => dark ? const Color(0xFF2D5878) : const Color(0xFFC6E2F7),
    HighlightColor.rose => dark ? const Color(0xFF7A3A4A) : const Color(0xFFF7CAD5),
  };
}

String highlightColorLabel(HighlightColor color) => switch (color) {
  HighlightColor.amber => 'Amber',
  HighlightColor.sage => 'Sage',
  HighlightColor.sky => 'Sky',
  HighlightColor.rose => 'Rose',
};

String relationLabel(ReferenceRelation relation) => switch (relation) {
  ReferenceRelation.related => 'Related',
  ReferenceRelation.cites => 'Cites',
  ReferenceRelation.supports => 'Supports',
  ReferenceRelation.contrasts => 'Contrasts',
  ReferenceRelation.background => 'Background',
};

IconData referenceIcon(ReferenceType type) => switch (type) {
  ReferenceType.shelfBook => Icons.menu_book_rounded,
  ReferenceType.externalBook => Icons.library_add_outlined,
  ReferenceType.externalSource => Icons.link_rounded,
};

/// "p. 142 · Ch. 3" style location line for an annotation.
String annotationLocation(Annotation a, {String? chapterTitle}) {
  final parts = <String>[
    if (a.pageNumber != null) 'p. ${a.pageNumber}',
    if (chapterTitle != null)
      chapterTitle
    else if (a.chapterLabel != null)
      a.chapterLabel!,
  ];
  return parts.join(' · ');
}

/// The main title line for a reference link.
String referenceTitle(ReferenceLink link) {
  switch (link.refType) {
    case ReferenceType.shelfBook:
      final title = link.targetBookTitle ?? link.externalTitle ?? 'A book on your shelf';
      return link.targetPageNumber != null ? '$title, p. ${link.targetPageNumber}' : title;
    case ReferenceType.externalBook:
      final by = link.externalAuthors == null ? '' : ' — ${link.externalAuthors}';
      return '${link.externalTitle ?? 'Book'}$by';
    case ReferenceType.externalSource:
      return link.externalTitle ?? link.externalUrl ?? 'Link';
  }
}
