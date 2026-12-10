import 'dart:convert';
import 'dart:math';

/// A question as checked and prepared for storage.
class ParsedTriviaQuestion {
  const ParsedTriviaQuestion({
    required this.question,
    required this.options,
    required this.correctIndex,
    required this.explanation,
    this.chapter,
  });

  final String question;
  final List<String> options;
  final int correctIndex;
  final String explanation;
  final String? chapter;
}

class TriviaFormatException implements Exception {
  const TriviaFormatException(this.message);
  final String message;
  @override
  String toString() => 'TriviaFormatException: $message';
}

/// Checks the AI's quiz JSON: drops malformed questions, de-duplicates,
/// shuffles answer options (models tend to put the right one first) and
/// keeps at most [maxQuestions].
class TriviaParser {
  const TriviaParser._();

  static const int minQuestions = 3;
  static const int maxQuestions = 5;

  /// JSON Schema sent with the request (lowercase JSON Schema dialect).
  static const Map<String, dynamic> schema = {
    'type': 'object',
    'properties': {
      'questions': {
        'type': 'array',
        'items': {
          'type': 'object',
          'properties': {
            'question': {'type': 'string'},
            'options': {
              'type': 'array',
              'items': {'type': 'string'},
            },
            'correctIndex': {
              'type': 'integer',
              'description': '0-based index of the correct option',
            },
            'explanation': {'type': 'string'},
            'chapter': {'type': 'string'},
          },
          'required': [
            'question',
            'options',
            'correctIndex',
            'explanation',
            'chapter',
          ],
        },
      },
    },
    'required': ['questions'],
  };

  static List<ParsedTriviaQuestion> parse(
    String raw, {
    Random? random,
    int limit = maxQuestions,
  }) {
    final rnd = random ?? Random();
    final decoded = _decode(raw);
    final list = decoded is Map<String, dynamic>
        ? decoded['questions']
        : decoded; // tolerate a bare array
    if (list is! List) {
      throw const TriviaFormatException('No "questions" list in the answer');
    }

    final seen = <String>{};
    final out = <ParsedTriviaQuestion>[];
    for (final item in list) {
      if (item is! Map) continue;
      final question = _str(item['question']);
      final rawOptions = item['options'];
      final correct = item['correctIndex'];
      if (question == null || rawOptions is! List || correct is! num) continue;
      final options = rawOptions.map(_str).toList();
      final correctIndex = correct.toInt();
      if (options.length < 3 ||
          options.length > 5 ||
          options.any((o) => o == null) ||
          correctIndex < 0 ||
          correctIndex >= options.length) {
        continue;
      }
      final cleaned = options.cast<String>();
      final distinct = cleaned.map((o) => o.toLowerCase()).toSet();
      if (distinct.length != cleaned.length) continue;
      if (!seen.add(question.toLowerCase())) continue;

      final correctText = cleaned[correctIndex];
      final shuffled = [...cleaned]..shuffle(rnd);
      out.add(
        ParsedTriviaQuestion(
          question: question,
          options: shuffled,
          correctIndex: shuffled.indexOf(correctText),
          explanation: _str(item['explanation']) ?? '',
          chapter: _str(item['chapter']),
        ),
      );
      if (out.length == limit) break;
    }
    if (out.length < minQuestions) {
      throw TriviaFormatException(
        'Only ${out.length} usable questions (need $minQuestions)',
      );
    }
    return out;
  }

  static Object? _decode(String raw) {
    var text = raw.trim();
    // Strip a ```json fence if the model added one.
    final fence = RegExp(r'^```[a-zA-Z]*\s*([\s\S]*?)\s*```$').firstMatch(text);
    if (fence != null) text = fence.group(1)!;
    try {
      return jsonDecode(text);
    } on FormatException {
      throw const TriviaFormatException('The answer was not valid JSON');
    }
  }

  static String? _str(Object? v) {
    if (v is! String) return null;
    final t = v.trim();
    return t.isEmpty ? null : t;
  }
}
