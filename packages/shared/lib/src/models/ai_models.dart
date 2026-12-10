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

class Summary {
  const Summary({
    required this.id,
    required this.userId,
    required this.bookId,
    required this.scope,
    required this.contentMarkdown,
    required this.createdAt,
    this.bookmarkId,
    this.maxCharOffset,
    this.modelId,
  });

  final String id;
  final String userId;
  final String bookId;
  final String? bookmarkId;
  final SummaryScope scope;
  final int? maxCharOffset;
  final String contentMarkdown;
  final String? modelId;
  final DateTime createdAt;

  factory Summary.fromJson(Map<String, dynamic> json) {
    return Summary(
      id: json['id'] as String,
      userId: json['userId'] as String,
      bookId: json['bookId'] as String,
      bookmarkId: json['bookmarkId'] as String?,
      scope: SummaryScope.fromWire(json['scope'] as String?),
      maxCharOffset: json['maxCharOffset'] as int?,
      contentMarkdown: json['contentMarkdown'] as String,
      modelId: json['modelId'] as String?,
      createdAt: DateTime.parse(json['createdAt'] as String),
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'userId': userId,
    'bookId': bookId,
    'bookmarkId': bookmarkId,
    'scope': scope.wireValue,
    'maxCharOffset': maxCharOffset,
    'contentMarkdown': contentMarkdown,
    'modelId': modelId,
    'createdAt': createdAt.toUtc().toIso8601String(),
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

class TriviaQuestion {
  const TriviaQuestion({
    required this.id,
    required this.sessionId,
    required this.questionOrder,
    required this.questionText,
    required this.options,
    required this.correctOptionIndex,
    this.selectedOptionIndex,
    this.explanation,
    this.chapterLabel,
  });

  final String id;
  final String sessionId;
  final int questionOrder;
  final String questionText;
  final List<String> options;
  final int correctOptionIndex;
  final int? selectedOptionIndex;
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
      correctOptionIndex: json['correctOptionIndex'] as int,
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
  final int totalQuestions;
  final int correctCount;
  final DateTime? completedAt;
  final DateTime createdAt;
  final List<TriviaQuestion> questions;

  factory TriviaSession.fromJson(Map<String, dynamic> json) {
    return TriviaSession(
      id: json['id'] as String,
      userId: json['userId'] as String,
      bookId: json['bookId'] as String,
      bookmarkId: json['bookmarkId'] as String?,
      mode: TriviaMode.fromWire(json['mode'] as String?),
      startCharOffset: json['startCharOffset'] as int?,
      endCharOffset: json['endCharOffset'] as int?,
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
    'totalQuestions': totalQuestions,
    'correctCount': correctCount,
    'completedAt': completedAt?.toUtc().toIso8601String(),
    'createdAt': createdAt.toUtc().toIso8601String(),
    'questions': questions.map((e) => e.toJson()).toList(),
  };
}
