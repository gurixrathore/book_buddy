/// Pluggable text-generation backend (Gemini today; others later).
abstract class AiProvider {
  /// Stable id stored in `user_settings.preferred_ai_provider`.
  String get id;

  /// Generates text for [prompt] following [systemInstruction].
  ///
  /// With [jsonSchema] (a JSON Schema object) the answer is JSON matching
  /// it; callers must still validate the values.
  ///
  /// Throws [AiProviderException] for key, quota, safety or network problems.
  Future<AiCompletion> generate({
    required String apiKey,
    required String model,
    required String systemInstruction,
    required String prompt,
    int? maxOutputTokens,
    double? temperature,
    Map<String, dynamic>? jsonSchema,
  });
}

class AiCompletion {
  const AiCompletion({
    required this.text,
    required this.modelId,
    this.promptTokens,
    this.completionTokens,
  });

  final String text;
  final String modelId;
  final int? promptTokens;
  final int? completionTokens;
}

enum AiErrorKind {
  /// No key configured, or the provider rejected it.
  invalidKey,

  /// Quota or rate limit hit.
  rateLimited,

  /// The model id isn't available to this key.
  unknownModel,

  /// The provider refused the content (safety filters).
  blocked,

  /// Network failure, timeout or provider-side error.
  unavailable,
}

class AiProviderException implements Exception {
  const AiProviderException(this.kind, this.message);

  final AiErrorKind kind;
  final String message;

  /// HTTP status the API should answer with.
  int get httpStatus => switch (kind) {
    AiErrorKind.invalidKey => 412,
    AiErrorKind.rateLimited => 429,
    AiErrorKind.unknownModel => 422,
    AiErrorKind.blocked => 422,
    AiErrorKind.unavailable => 502,
  };

  @override
  String toString() => 'AiProviderException(${kind.name}): $message';
}
