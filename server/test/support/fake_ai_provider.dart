import 'package:book_buddy_server/book_buddy_server.dart';

/// Records every prompt and answers with a short canned summary.
class FakeAiProvider implements AiProvider {
  FakeAiProvider({this.failWith});

  /// Answer for requests with a JSON schema (quizzes).
  String Function(String prompt)? jsonAnswer;

  final List<({String model, String system, String prompt, String apiKey})>
  calls = [];
  AiProviderException? failWith;

  @override
  String get id => 'gemini';

  @override
  Future<AiCompletion> generate({
    required String apiKey,
    required String model,
    required String systemInstruction,
    required String prompt,
    int? maxOutputTokens,
    double? temperature,
    Map<String, dynamic>? jsonSchema,
  }) async {
    calls.add((
      model: model,
      system: systemInstruction,
      prompt: prompt,
      apiKey: apiKey,
    ));
    final error = failWith;
    if (error != null) throw error;
    final json = jsonSchema != null ? jsonAnswer?.call(prompt) : null;
    return AiCompletion(
      text: json ?? 'Summary #${calls.length}',
      modelId: model,
      promptTokens: prompt.length ~/ 4,
      completionTokens: 12,
    );
  }

  /// Every prompt sent so far, joined.
  String get allPrompts => calls.map((c) => c.prompt).join('\n-----\n');
}
