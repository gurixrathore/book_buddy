enum AnnotationKind {
  highlight('highlight'),
  note('note');

  const AnnotationKind(this.wireValue);
  final String wireValue;

  static AnnotationKind fromWire(String? value) {
    return AnnotationKind.values.firstWhere(
      (e) => e.wireValue == value,
      orElse: () => AnnotationKind.note,
    );
  }
}

enum HighlightColor {
  amber('amber'),
  sage('sage'),
  sky('sky'),
  rose('rose');

  const HighlightColor(this.wireValue);
  final String wireValue;

  static HighlightColor? fromWire(String? value) {
    if (value == null) return null;
    for (final c in HighlightColor.values) {
      if (c.wireValue == value) return c;
    }
    return null;
  }
}

enum ReferenceType {
  shelfBook('shelf_book'),
  externalBook('external_book'),
  externalSource('external_source');

  const ReferenceType(this.wireValue);
  final String wireValue;

  static ReferenceType fromWire(String? value) {
    return ReferenceType.values.firstWhere(
      (e) => e.wireValue == value,
      orElse: () => ReferenceType.externalSource,
    );
  }
}

enum ReferenceRelation {
  related('related'),
  cites('cites'),
  supports('supports'),
  contrasts('contrasts'),
  background('background');

  const ReferenceRelation(this.wireValue);
  final String wireValue;

  static ReferenceRelation? fromWire(String? value) {
    if (value == null) return null;
    for (final r in ReferenceRelation.values) {
      if (r.wireValue == value) return r;
    }
    return null;
  }
}

class ReferenceLink {
  const ReferenceLink({
    required this.id,
    required this.userId,
    required this.sourceBookId,
    required this.refType,
    required this.createdAt,
    required this.updatedAt,
    this.sourceAnnotationId,
    this.relationLabel,
    this.targetBookId,
    this.targetAnnotationId,
    this.targetPageNumber,
    this.citationLocator,
    this.externalTitle,
    this.externalAuthors,
    this.externalIsbn,
    this.externalGoogleBooksId,
    this.externalUrl,
    this.note,
  });

  final String id;
  final String userId;
  final String sourceBookId;
  final String? sourceAnnotationId;
  final ReferenceType refType;
  final ReferenceRelation? relationLabel;
  final String? targetBookId;
  final String? targetAnnotationId;
  final int? targetPageNumber;
  final String? citationLocator;
  final String? externalTitle;
  final String? externalAuthors;
  final String? externalIsbn;
  final String? externalGoogleBooksId;
  final String? externalUrl;
  final String? note;
  final DateTime createdAt;
  final DateTime updatedAt;

  factory ReferenceLink.fromJson(Map<String, dynamic> json) {
    return ReferenceLink(
      id: json['id'] as String,
      userId: json['userId'] as String,
      sourceBookId: json['sourceBookId'] as String,
      sourceAnnotationId: json['sourceAnnotationId'] as String?,
      refType: ReferenceType.fromWire(json['refType'] as String?),
      relationLabel: ReferenceRelation.fromWire(
        json['relationLabel'] as String?,
      ),
      targetBookId: json['targetBookId'] as String?,
      targetAnnotationId: json['targetAnnotationId'] as String?,
      targetPageNumber: json['targetPageNumber'] as int?,
      citationLocator: json['citationLocator'] as String?,
      externalTitle: json['externalTitle'] as String?,
      externalAuthors: json['externalAuthors'] as String?,
      externalIsbn: json['externalIsbn'] as String?,
      externalGoogleBooksId: json['externalGoogleBooksId'] as String?,
      externalUrl: json['externalUrl'] as String?,
      note: json['note'] as String?,
      createdAt: DateTime.parse(json['createdAt'] as String),
      updatedAt: DateTime.parse(json['updatedAt'] as String),
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'userId': userId,
    'sourceBookId': sourceBookId,
    'sourceAnnotationId': sourceAnnotationId,
    'refType': refType.wireValue,
    'relationLabel': relationLabel?.wireValue,
    'targetBookId': targetBookId,
    'targetAnnotationId': targetAnnotationId,
    'targetPageNumber': targetPageNumber,
    'citationLocator': citationLocator,
    'externalTitle': externalTitle,
    'externalAuthors': externalAuthors,
    'externalIsbn': externalIsbn,
    'externalGoogleBooksId': externalGoogleBooksId,
    'externalUrl': externalUrl,
    'note': note,
    'createdAt': createdAt.toUtc().toIso8601String(),
    'updatedAt': updatedAt.toUtc().toIso8601String(),
  };
}

class Annotation {
  const Annotation({
    required this.id,
    required this.userId,
    required this.bookId,
    required this.kind,
    required this.tags,
    required this.createdAt,
    required this.updatedAt,
    this.parentAnnotationId,
    this.highlightedText,
    this.noteText,
    this.color,
    this.pageNumber,
    this.chapterIndex,
    this.chapterLabel,
    this.startCharOffset,
    this.endCharOffset,
    this.references = const [],
  });

  final String id;
  final String userId;
  final String bookId;
  final String? parentAnnotationId;
  final AnnotationKind kind;
  final String? highlightedText;
  final String? noteText;
  final HighlightColor? color;
  final int? pageNumber;
  final int? chapterIndex;
  final String? chapterLabel;
  final int? startCharOffset;
  final int? endCharOffset;
  final List<String> tags;
  final List<ReferenceLink> references;
  final DateTime createdAt;
  final DateTime updatedAt;

  factory Annotation.fromJson(Map<String, dynamic> json) {
    return Annotation(
      id: json['id'] as String,
      userId: json['userId'] as String,
      bookId: json['bookId'] as String,
      parentAnnotationId: json['parentAnnotationId'] as String?,
      kind: AnnotationKind.fromWire(json['kind'] as String?),
      highlightedText: json['highlightedText'] as String?,
      noteText: json['noteText'] as String?,
      color: HighlightColor.fromWire(json['color'] as String?),
      pageNumber: json['pageNumber'] as int?,
      chapterIndex: json['chapterIndex'] as int?,
      chapterLabel: json['chapterLabel'] as String?,
      startCharOffset: json['startCharOffset'] as int?,
      endCharOffset: json['endCharOffset'] as int?,
      tags: (json['tags'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .toList(),
      references: (json['references'] as List<dynamic>? ?? const [])
          .map((e) => ReferenceLink.fromJson(e as Map<String, dynamic>))
          .toList(),
      createdAt: DateTime.parse(json['createdAt'] as String),
      updatedAt: DateTime.parse(json['updatedAt'] as String),
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'userId': userId,
    'bookId': bookId,
    'parentAnnotationId': parentAnnotationId,
    'kind': kind.wireValue,
    'highlightedText': highlightedText,
    'noteText': noteText,
    'color': color?.wireValue,
    'pageNumber': pageNumber,
    'chapterIndex': chapterIndex,
    'chapterLabel': chapterLabel,
    'startCharOffset': startCharOffset,
    'endCharOffset': endCharOffset,
    'tags': tags,
    'references': references.map((e) => e.toJson()).toList(),
    'createdAt': createdAt.toUtc().toIso8601String(),
    'updatedAt': updatedAt.toUtc().toIso8601String(),
  };
}
