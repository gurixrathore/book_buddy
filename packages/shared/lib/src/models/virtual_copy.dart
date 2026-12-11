enum VirtualCopySourceType {
  localUpload('local_upload'),
  url('url'),
  gutenberg('gutenberg');

  const VirtualCopySourceType(this.wireValue);
  final String wireValue;

  static VirtualCopySourceType fromWire(String? value) {
    return VirtualCopySourceType.values.firstWhere(
      (e) => e.wireValue == value,
      orElse: () => VirtualCopySourceType.url,
    );
  }
}

enum VirtualCopyFormat {
  epub('epub'),
  pdf('pdf'),
  txt('txt'),
  html('html');

  const VirtualCopyFormat(this.wireValue);
  final String wireValue;

  static VirtualCopyFormat fromWire(String? value) {
    return VirtualCopyFormat.values.firstWhere(
      (e) => e.wireValue == value,
      orElse: () => VirtualCopyFormat.txt,
    );
  }
}

class VirtualCopy {
  const VirtualCopy({
    required this.id,
    required this.userId,
    required this.bookId,
    required this.sourceType,
    required this.format,
    required this.parseStatus,
    required this.createdAt,
    required this.updatedAt,
    this.originUri,
    this.storedFilePath,
    this.totalCharLength,
    this.totalWords,
    this.pdfPageOffset = 0,
  });

  final String id;
  final String userId;
  final String bookId;
  final VirtualCopySourceType sourceType;
  final VirtualCopyFormat format;
  final String? originUri;
  final String? storedFilePath;
  final int? totalCharLength;
  final int? totalWords;
  final int pdfPageOffset;
  final String parseStatus;
  final DateTime createdAt;
  final DateTime updatedAt;

  factory VirtualCopy.fromJson(Map<String, dynamic> json) {
    return VirtualCopy(
      id: json['id'] as String,
      userId: json['userId'] as String,
      bookId: json['bookId'] as String,
      sourceType: VirtualCopySourceType.fromWire(
        json['sourceType'] as String?,
      ),
      format: VirtualCopyFormat.fromWire(json['format'] as String?),
      originUri: json['originUri'] as String?,
      storedFilePath: json['storedFilePath'] as String?,
      totalCharLength: json['totalCharLength'] as int?,
      totalWords: json['totalWords'] as int?,
      pdfPageOffset: json['pdfPageOffset'] as int? ?? 0,
      parseStatus: json['parseStatus'] as String? ?? 'pending',
      createdAt: DateTime.parse(json['createdAt'] as String),
      updatedAt: DateTime.parse(json['updatedAt'] as String),
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'userId': userId,
    'bookId': bookId,
    'sourceType': sourceType.wireValue,
    'format': format.wireValue,
    'originUri': originUri,
    'storedFilePath': storedFilePath,
    'totalCharLength': totalCharLength,
    'totalWords': totalWords,
    'pdfPageOffset': pdfPageOffset,
    'parseStatus': parseStatus,
    'createdAt': createdAt.toUtc().toIso8601String(),
    'updatedAt': updatedAt.toUtc().toIso8601String(),
  };
}

/// A section heading inside a chapter, e.g. "Who Should Read this Book?".
/// Offsets are book-wide character offsets, like the chapter's own.
class ChapterHeading {
  const ChapterHeading({
    required this.title,
    required this.level,
    required this.startCharOffset,
    required this.endCharOffset,
  });

  final String title;

  /// 1 for a section, 2 for a sub-section, 3 below that.
  final int level;
  final int startCharOffset;
  final int endCharOffset;

  factory ChapterHeading.fromJson(Map<String, dynamic> json) {
    return ChapterHeading(
      title: json['title'] as String,
      level: json['level'] as int,
      startCharOffset: json['startCharOffset'] as int,
      endCharOffset: json['endCharOffset'] as int,
    );
  }

  Map<String, dynamic> toJson() => {
    'title': title,
    'level': level,
    'startCharOffset': startCharOffset,
    'endCharOffset': endCharOffset,
  };

  static List<ChapterHeading> listFromJson(Object? json) => [
    for (final h in (json as List<dynamic>? ?? const []))
      ChapterHeading.fromJson(h as Map<String, dynamic>),
  ];
}

/// How a stretch of text is set in the book.
enum TextStyleKind {
  bold('b'),
  italic('i'),
  underline('u'),

  /// A monospaced (code) font.
  code('c');

  const TextStyleKind(this.wireValue);
  final String wireValue;

  static TextStyleKind? fromWire(String? value) {
    for (final k in values) {
      if (k.wireValue == value) return k;
    }
    return null;
  }
}

/// A stretch of chapter text set in [kind] (book-wide offsets). Runs of
/// different kinds may overlap: bold italic is a bold run and an italic
/// run over the same text.
class TextStyleRun {
  const TextStyleRun({
    required this.kind,
    required this.startCharOffset,
    required this.endCharOffset,
  });

  final TextStyleKind kind;
  final int startCharOffset;
  final int endCharOffset;

  /// Compact, as chapters can have hundreds of runs.
  Map<String, dynamic> toJson() => {
    'k': kind.wireValue,
    's': startCharOffset,
    'e': endCharOffset,
  };

  static List<TextStyleRun> listFromJson(Object? json) => [
    for (final r in (json as List<dynamic>? ?? const []))
      if (TextStyleKind.fromWire((r as Map<String, dynamic>)['k'] as String?)
          case final kind?)
        TextStyleRun(
          kind: kind,
          startCharOffset: r['s'] as int,
          endCharOffset: r['e'] as int,
        ),
  ];
}

/// A picture inside a chapter: a PDF figure or an EPUB image. It sits
/// just before the paragraph starting at [startCharOffset] (book-wide), or
/// at the end of the chapter when that is the chapter's end.
class ChapterImage {
  const ChapterImage({
    required this.index,
    required this.startCharOffset,
    this.width,
    this.height,
    this.alt,
  });

  /// Position in the chapter's list of images; the picture is served at
  /// `/api/books/<bookId>/chapters/<chapterIndex>/images/<index>`.
  final int index;
  final int startCharOffset;

  /// Natural size (any unit), when known: the reader keeps the shape.
  final double? width;
  final double? height;
  final String? alt;

  double? get aspectRatio =>
      width != null && height != null && width! > 0 && height! > 0
      ? width! / height!
      : null;

  factory ChapterImage.fromJson(Map<String, dynamic> json) => ChapterImage(
    index: json['index'] as int,
    startCharOffset: json['startCharOffset'] as int,
    width: (json['width'] as num?)?.toDouble(),
    height: (json['height'] as num?)?.toDouble(),
    alt: json['alt'] as String?,
  );

  Map<String, dynamic> toJson() => {
    'index': index,
    'startCharOffset': startCharOffset,
    if (width != null) 'width': width,
    if (height != null) 'height': height,
    if (alt != null) 'alt': alt,
  };

  static List<ChapterImage> listFromJson(Object? json) => [
    for (final i in (json as List<dynamic>? ?? const []))
      ChapterImage.fromJson(i as Map<String, dynamic>),
  ];
}

class VirtualChapter {
  const VirtualChapter({
    required this.id,
    required this.userId,
    required this.virtualCopyId,
    required this.chapterIndex,
    required this.title,
    required this.startCharOffset,
    required this.endCharOffset,
    required this.wordCount,
    this.startPdfPage,
    this.endPdfPage,
    this.extractedText,
    this.cachedFullSummary,
    this.headings = const [],
    this.images = const [],
    this.styles = const [],
    this.pdfPageStarts = const [],
    this.sourcePath,
  });

  final String id;
  final String userId;
  final String virtualCopyId;
  final int chapterIndex;
  final String title;
  final int startCharOffset;
  final int endCharOffset;
  final int wordCount;
  final int? startPdfPage;
  final int? endPdfPage;
  final String? extractedText;
  final String? cachedFullSummary;

  /// Section headings inside the chapter, in reading order.
  final List<ChapterHeading> headings;

  /// Pictures inside the chapter, in reading order.
  final List<ChapterImage> images;

  /// Bold, italic, underlined and code text, in reading order.
  final List<TextStyleRun> styles;

  /// Book-wide offset where each PDF page starts: entry i is page
  /// [startPdfPage] + i. Empty when unknown.
  final List<int> pdfPageStarts;

  /// The file inside an EPUB that the chapter comes from (its path in the
  /// archive); null when unknown or not an EPUB.
  final String? sourcePath;

  factory VirtualChapter.fromJson(Map<String, dynamic> json) {
    return VirtualChapter(
      id: json['id'] as String,
      userId: json['userId'] as String,
      virtualCopyId: json['virtualCopyId'] as String,
      chapterIndex: json['chapterIndex'] as int,
      title: json['title'] as String,
      startCharOffset: json['startCharOffset'] as int,
      endCharOffset: json['endCharOffset'] as int,
      wordCount: json['wordCount'] as int,
      startPdfPage: json['startPdfPage'] as int?,
      endPdfPage: json['endPdfPage'] as int?,
      extractedText: json['extractedText'] as String?,
      cachedFullSummary: json['cachedFullSummary'] as String?,
      headings: ChapterHeading.listFromJson(json['headings']),
      images: ChapterImage.listFromJson(json['images']),
      styles: TextStyleRun.listFromJson(json['styles']),
      pdfPageStarts: [
        for (final o in json['pdfPageStarts'] as List? ?? const []) o as int,
      ],
      sourcePath: json['sourcePath'] as String?,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'userId': userId,
    'virtualCopyId': virtualCopyId,
    'chapterIndex': chapterIndex,
    'title': title,
    'startCharOffset': startCharOffset,
    'endCharOffset': endCharOffset,
    'wordCount': wordCount,
    'startPdfPage': startPdfPage,
    'endPdfPage': endPdfPage,
    'extractedText': extractedText,
    'cachedFullSummary': cachedFullSummary,
    'headings': [for (final h in headings) h.toJson()],
    'images': [for (final i in images) i.toJson()],
    'styles': [for (final r in styles) r.toJson()],
    'pdfPageStarts': pdfPageStarts,
    'sourcePath': sourcePath,
  };
}

class FreeEbookCandidate {
  const FreeEbookCandidate({
    required this.gutenbergId,
    required this.title,
    this.authors = const [],
    this.epubUrl,
    this.txtUrl,
    this.htmlUrl,
    this.downloadCount = 0,
  });

  final int gutenbergId;
  final String title;
  final List<String> authors;
  final String? epubUrl;
  final String? txtUrl;
  final String? htmlUrl;
  final int downloadCount;

  String? get preferredDownloadUrl => epubUrl ?? txtUrl ?? htmlUrl;
  VirtualCopyFormat get preferredFormat {
    if (epubUrl != null) return VirtualCopyFormat.epub;
    if (txtUrl != null) return VirtualCopyFormat.txt;
    return VirtualCopyFormat.html;
  }

  factory FreeEbookCandidate.fromJson(Map<String, dynamic> json) {
    return FreeEbookCandidate(
      gutenbergId: json['gutenbergId'] as int,
      title: json['title'] as String,
      authors: (json['authors'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .toList(),
      epubUrl: json['epubUrl'] as String?,
      txtUrl: json['txtUrl'] as String?,
      htmlUrl: json['htmlUrl'] as String?,
      downloadCount: json['downloadCount'] as int? ?? 0,
    );
  }

  Map<String, dynamic> toJson() => {
    'gutenbergId': gutenbergId,
    'title': title,
    'authors': authors,
    'epubUrl': epubUrl,
    'txtUrl': txtUrl,
    'htmlUrl': htmlUrl,
    'downloadCount': downloadCount,
  };
}

class BookmarkAlignmentPreview {
  const BookmarkAlignmentPreview({
    required this.resolvedCharOffset,
    required this.totalCharLength,
    required this.resolutionMethod,
    this.chapterIndex,
    this.chapterTitle,
    this.endingPreviewSnippet,
  });

  final int resolvedCharOffset;
  final int totalCharLength;
  final String resolutionMethod;
  final int? chapterIndex;
  final String? chapterTitle;

  /// Spoiler-safe trailing ~15 words immediately preceding [resolvedCharOffset].
  final String? endingPreviewSnippet;

  double get virtualProgressFraction => totalCharLength > 0
      ? (resolvedCharOffset / totalCharLength).clamp(0.0, 1.0)
      : 0.0;

  factory BookmarkAlignmentPreview.fromJson(Map<String, dynamic> json) {
    return BookmarkAlignmentPreview(
      resolvedCharOffset: json['resolvedCharOffset'] as int,
      totalCharLength: json['totalCharLength'] as int,
      resolutionMethod: json['resolutionMethod'] as String? ?? 'proportional',
      chapterIndex: json['chapterIndex'] as int?,
      chapterTitle: json['chapterTitle'] as String?,
      endingPreviewSnippet: json['endingPreviewSnippet'] as String?,
    );
  }

  Map<String, dynamic> toJson() => {
    'resolvedCharOffset': resolvedCharOffset,
    'totalCharLength': totalCharLength,
    'resolutionMethod': resolutionMethod,
    'chapterIndex': chapterIndex,
    'chapterTitle': chapterTitle,
    'endingPreviewSnippet': endingPreviewSnippet,
  };
}

class VirtualCopyOverview {
  const VirtualCopyOverview({
    required this.virtualCopy,
    required this.chapters,
    this.currentAlignment,
  });

  final VirtualCopy virtualCopy;
  final List<VirtualChapter> chapters;
  final BookmarkAlignmentPreview? currentAlignment;

  factory VirtualCopyOverview.fromJson(Map<String, dynamic> json) {
    return VirtualCopyOverview(
      virtualCopy: VirtualCopy.fromJson(
        json['virtualCopy'] as Map<String, dynamic>,
      ),
      chapters: (json['chapters'] as List<dynamic>? ?? const [])
          .map((e) => VirtualChapter.fromJson(e as Map<String, dynamic>))
          .toList(),
      currentAlignment: json['currentAlignment'] != null
          ? BookmarkAlignmentPreview.fromJson(
              json['currentAlignment'] as Map<String, dynamic>,
            )
          : null,
    );
  }

  Map<String, dynamic> toJson() => {
    'virtualCopy': virtualCopy.toJson(),
    'chapters': chapters.map((c) => c.toJson()).toList(),
    'currentAlignment': currentAlignment?.toJson(),
  };
}

class ChapterContentSlice {
  const ChapterContentSlice({
    required this.chapterIndex,
    required this.title,
    required this.visibleText,
    required this.isTruncatedAtBookmark,
    required this.isLockedBeyondBookmark,
    required this.startCharOffset,
    required this.visibleEndCharOffset,
    required this.fullEndCharOffset,
    this.headings = const [],
    this.images = const [],
    this.styles = const [],
  });

  final int chapterIndex;
  final String title;
  final String visibleText;
  final bool isTruncatedAtBookmark;
  final bool isLockedBeyondBookmark;
  final int startCharOffset;
  final int visibleEndCharOffset;
  final int fullEndCharOffset;

  /// Section headings within the visible text only (none past the
  /// bookmark when spoiler-safe).
  final List<ChapterHeading> headings;

  /// Pictures within the visible text only, in reading order.
  final List<ChapterImage> images;

  /// Text styling within the visible text only, in reading order.
  final List<TextStyleRun> styles;

  factory ChapterContentSlice.fromJson(Map<String, dynamic> json) {
    return ChapterContentSlice(
      chapterIndex: json['chapterIndex'] as int,
      title: json['title'] as String,
      visibleText: json['visibleText'] as String? ?? '',
      isTruncatedAtBookmark: json['isTruncatedAtBookmark'] as bool? ?? false,
      isLockedBeyondBookmark: json['isLockedBeyondBookmark'] as bool? ?? false,
      startCharOffset: json['startCharOffset'] as int,
      visibleEndCharOffset: json['visibleEndCharOffset'] as int,
      fullEndCharOffset: json['fullEndCharOffset'] as int,
      headings: ChapterHeading.listFromJson(json['headings']),
      images: ChapterImage.listFromJson(json['images']),
      styles: TextStyleRun.listFromJson(json['styles']),
    );
  }

  Map<String, dynamic> toJson() => {
    'chapterIndex': chapterIndex,
    'title': title,
    'visibleText': visibleText,
    'isTruncatedAtBookmark': isTruncatedAtBookmark,
    'isLockedBeyondBookmark': isLockedBeyondBookmark,
    'startCharOffset': startCharOffset,
    'visibleEndCharOffset': visibleEndCharOffset,
    'fullEndCharOffset': fullEndCharOffset,
    'headings': [for (final h in headings) h.toJson()],
    'images': [for (final i in images) i.toJson()],
    'styles': [for (final r in styles) r.toJson()],
  };
}
