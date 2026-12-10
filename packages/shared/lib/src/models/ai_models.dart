enum SummaryScope {
  currentChapter('current_chapter'),
  upToBookmark('up_to_bookmark'),
  sessionDelta('session_delta');

  const SummaryScope(this.wireValue);
  final String wireValue;

  static SummaryScope fromWire(String? value) {
    return SummaryScope.values.firstWhere(
      (e) => e.wireValue == value,
      orElse: () => SummaryScope.currentChapter,
    );
  }
}

/// A generated, spoiler-safe summary. Everything it was built from lies at
/// or before [maxCharOffset] in the book's virtual copy (and, for
/// [SummaryScope.sessionDelta], at or after [minCharOffset]).
class Summary {
  const Summary({
    required this.id,
    required this.userId,
    required this.bookId,
    required this.scope,
    required this.contentMarkdown,
    required this.createdAt,
    this.bookmarkId,
    this.minCharOffset,
    this.maxCharOffset,
    this.chapterIndex,
    this.chapterTitle,
    this.coveredChapterCount,
    this.modelId,
    this.isStale = false,
    this.fromCache = false,
  });

  final String id;
  final String userId;
  final String bookId;
  final String? bookmarkId;
  final SummaryScope scope;
  final int? minCharOffset;
  final int? maxCharOffset;

  /// Chapter the summary is about (current chapter scope) or ends in.
  final int? chapterIndex;
  final String? chapterTitle;

  /// Chapters (whole or partial) that fed the summary.
  final int? coveredChapterCount;
  final String contentMarkdown;
  final String? modelId;
  final DateTime createdAt;

  /// True when the reader's bookmark has moved since this was generated.
  final bool isStale;

  /// True when the server returned a stored summary instead of calling the AI.
  final bool fromCache;

  factory Summary.fromJson(Map<String, dynamic> json) {
    return Summary(
      id: json['id'] as String,
      userId: json['userId'] as String,
      bookId: json['bookId'] as String,
      bookmarkId: json['bookmarkId'] as String?,
      scope: SummaryScope.fromWire(json['scope'] as String?),
      minCharOffset: json['minCharOffset'] as int?,
      maxCharOffset: json['maxCharOffset'] as int?,
      chapterIndex: json['chapterIndex'] as int?,
      chapterTitle: json['chapterTitle'] as String?,
      coveredChapterCount: json['coveredChapterCount'] as int?,
      contentMarkdown: json['contentMarkdown'] as String,
      modelId: json['modelId'] as String?,
      createdAt: DateTime.parse(json['createdAt'] as String),
      isStale: json['isStale'] as bool? ?? false,
      fromCache: json['fromCache'] as bool? ?? false,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'userId': userId,
    'bookId': bookId,
    'bookmarkId': bookmarkId,
    'scope': scope.wireValue,
    'minCharOffset': minCharOffset,
    'maxCharOffset': maxCharOffset,
    'chapterIndex': chapterIndex,
    'chapterTitle': chapterTitle,
    'coveredChapterCount': coveredChapterCount,
    'contentMarkdown': contentMarkdown,
    'modelId': modelId,
    'createdAt': createdAt.toUtc().toIso8601String(),
    'isStale': isStale,
    'fromCache': fromCache,
  };

  Summary copyWith({bool? isStale, bool? fromCache}) => Summary(
    id: id,
    userId: userId,
    bookId: bookId,
    bookmarkId: bookmarkId,
    scope: scope,
    minCharOffset: minCharOffset,
    maxCharOffset: maxCharOffset,
    chapterIndex: chapterIndex,
    chapterTitle: chapterTitle,
    coveredChapterCount: coveredChapterCount,
    contentMarkdown: contentMarkdown,
    modelId: modelId,
    createdAt: createdAt,
    isStale: isStale ?? this.isStale,
    fromCache: fromCache ?? this.fromCache,
  );
}

/// An AI model the reader can pick in Settings.
class AiModelOption {
  const AiModelOption({
    required this.id,
    required this.label,
    required this.description,
  });

  final String id;
  final String label;
  final String description;

  factory AiModelOption.fromJson(Map<String, dynamic> json) => AiModelOption(
    id: json['id'] as String,
    label: json['label'] as String? ?? json['id'] as String,
    description: json['description'] as String? ?? '',
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'label': label,
    'description': description,
  };
}

class AiModels {
  const AiModels._();

  static const String geminiProviderId = 'gemini';
  static const String defaultGeminiModel = 'gemini-3.7-flash';

  static const List<AiModelOption> gemini = [
    AiModelOption(
      id: 'gemini-3.7-flash',
      label: 'Gemini 3.7 Flash',
      description: 'Fast and balanced. Recommended.',
    ),
    AiModelOption(
      id: 'gemini-3.5-flash-lite',
      label: 'Gemini 3.5 Flash-Lite',
      description: 'Fastest and cheapest; shorter, simpler summaries.',
    ),
    AiModelOption(
      id: 'gemini-3.1-pro-preview',
      label: 'Gemini 3.1 Pro (preview)',
      description: 'Most thorough; slower and costs more.',
    ),
  ];

  static bool isKnownGeminiModel(String id) => gemini.any((m) => m.id == id);
}

/// Body of `PUT /api/settings/ai`. Omitted fields are left unchanged.
class UpdateAiSettingsRequest {
  const UpdateAiSettingsRequest({
    this.preferredProvider,
    this.preferredModel,
    this.apiKey,
    this.clearApiKey = false,
  });

  final String? preferredProvider;
  final String? preferredModel;

  /// A new personal API key. Never sent back by the server.
  final String? apiKey;
  final bool clearApiKey;

  factory UpdateAiSettingsRequest.fromJson(Map<String, dynamic> json) =>
      UpdateAiSettingsRequest(
        preferredProvider: json['preferredProvider'] as String?,
        preferredModel: json['preferredModel'] as String?,
        apiKey: json['apiKey'] as String?,
        clearApiKey: json['clearApiKey'] as bool? ?? false,
      );

  Map<String, dynamic> toJson() => {
    'preferredProvider': ?preferredProvider,
    'preferredModel': ?preferredModel,
    'apiKey': ?apiKey,
    if (clearApiKey) 'clearApiKey': true,
  };
}

/// Result of `POST /api/settings/ai/test`.
class AiConnectionTestResult {
  const AiConnectionTestResult({
    required this.ok,
    required this.message,
    this.modelId,
    this.latencyMs,
  });

  final bool ok;
  final String message;
  final String? modelId;
  final int? latencyMs;

  factory AiConnectionTestResult.fromJson(Map<String, dynamic> json) =>
      AiConnectionTestResult(
        ok: json['ok'] as bool? ?? false,
        message: json['message'] as String? ?? '',
        modelId: json['modelId'] as String?,
        latencyMs: json['latencyMs'] as int?,
      );

  Map<String, dynamic> toJson() => {
    'ok': ok,
    'message': message,
    'modelId': modelId,
    'latencyMs': latencyMs,
  };
}

enum TriviaMode {
  preShelf('pre_shelf'),
  preResume('pre_resume');

  const TriviaMode(this.wireValue);
  final String wireValue;

  static TriviaMode fromWire(String? value) {
    return TriviaMode.values.firstWhere(
      (e) => e.wireValue == value,
      orElse: () => TriviaMode.preShelf,
    );
  }
}

/// A multiple-choice retention question. [correctOptionIndex] and
/// [explanation] are withheld (null) until the reader has answered.
class TriviaQuestion {
  const TriviaQuestion({
    required this.id,
    required this.sessionId,
    required this.questionOrder,
    required this.questionText,
    required this.options,
    this.correctOptionIndex,
    this.selectedOptionIndex,
    this.explanation,
    this.chapterLabel,
  });

  final String id;
  final String sessionId;
  final int questionOrder;
  final String questionText;
  final List<String> options;
  final int? correctOptionIndex;
  final int? selectedOptionIndex;

  bool get isAnswered => selectedOptionIndex != null;
  bool get isCorrect => isAnswered && selectedOptionIndex == correctOptionIndex;
  final String? explanation;
  final String? chapterLabel;

  factory TriviaQuestion.fromJson(Map<String, dynamic> json) {
    return TriviaQuestion(
      id: json['id'] as String,
      sessionId: json['sessionId'] as String,
      questionOrder: json['questionOrder'] as int,
      questionText: json['questionText'] as String,
      options: (json['options'] as List<dynamic>)
          .map((e) => e.toString())
          .toList(),
      correctOptionIndex: json['correctOptionIndex'] as int?,
      selectedOptionIndex: json['selectedOptionIndex'] as int?,
      explanation: json['explanation'] as String?,
      chapterLabel: json['chapterLabel'] as String?,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'sessionId': sessionId,
    'questionOrder': questionOrder,
    'questionText': questionText,
    'options': options,
    'correctOptionIndex': correctOptionIndex,
    'selectedOptionIndex': selectedOptionIndex,
    'explanation': explanation,
    'chapterLabel': chapterLabel,
  };
}

class TriviaSession {
  const TriviaSession({
    required this.id,
    required this.userId,
    required this.bookId,
    required this.mode,
    required this.totalQuestions,
    required this.correctCount,
    required this.createdAt,
    this.bookmarkId,
    this.startCharOffset,
    this.endCharOffset,
    this.fromPage,
    this.toPage,
    this.modelId,
    this.completedAt,
    this.questions = const [],
  });

  final String id;
  final String userId;
  final String bookId;
  final String? bookmarkId;
  final TriviaMode mode;
  final int? startCharOffset;
  final int? endCharOffset;

  /// Pages the quiz covers (cool-down: previous → new bookmark; warm-up:
  /// start → bookmark).
  final int? fromPage;
  final int? toPage;
  final String? modelId;
  final int totalQuestions;
  final int correctCount;
  final DateTime? completedAt;
  final DateTime createdAt;
  final List<TriviaQuestion> questions;

  bool get isCompleted => completedAt != null;
  int get answeredCount => questions.where((q) => q.isAnswered).length;

  factory TriviaSession.fromJson(Map<String, dynamic> json) {
    return TriviaSession(
      id: json['id'] as String,
      userId: json['userId'] as String,
      bookId: json['bookId'] as String,
      bookmarkId: json['bookmarkId'] as String?,
      mode: TriviaMode.fromWire(json['mode'] as String?),
      startCharOffset: json['startCharOffset'] as int?,
      endCharOffset: json['endCharOffset'] as int?,
      fromPage: json['fromPage'] as int?,
      toPage: json['toPage'] as int?,
      modelId: json['modelId'] as String?,
      totalQuestions: json['totalQuestions'] as int,
      correctCount: json['correctCount'] as int? ?? 0,
      completedAt: json['completedAt'] != null
          ? DateTime.parse(json['completedAt'] as String)
          : null,
      createdAt: DateTime.parse(json['createdAt'] as String),
      questions: (json['questions'] as List<dynamic>? ?? const [])
          .map((e) => TriviaQuestion.fromJson(e as Map<String, dynamic>))
          .toList(),
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'userId': userId,
    'bookId': bookId,
    'bookmarkId': bookmarkId,
    'mode': mode.wireValue,
    'startCharOffset': startCharOffset,
    'endCharOffset': endCharOffset,
    'fromPage': fromPage,
    'toPage': toPage,
    'modelId': modelId,
    'totalQuestions': totalQuestions,
    'correctCount': correctCount,
    'completedAt': completedAt?.toUtc().toIso8601String(),
    'createdAt': createdAt.toUtc().toIso8601String(),
    'questions': questions.map((e) => e.toJson()).toList(),
  };
}
