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
  const AiProviderException(
    this.kind,
    this.message, {
    this.dailyQuota = false,
    this.retryAfter,
    this.detail,
  });

  final AiErrorKind kind;
  final String message;

  /// Whether a [AiErrorKind.rateLimited] error is a limit per day, which
  /// waiting a minute won't clear.
  final bool dailyQuota;

  /// How long the provider said to wait before trying again, if it did.
  final Duration? retryAfter;

  /// What the provider said about it, for the server's log only (such as
  /// which limit was hit).
  final String? detail;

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

/// What a text is embedded for: a stored passage, or a search query.
enum EmbeddingTask { document, query }

/// One text to embed. [title] (a book and chapter name) helps the model
/// place a document passage; queries have none.
class EmbeddingInput {
  const EmbeddingInput(this.text, {this.title});

  final String text;
  final String? title;
}

class EmbeddingResult {
  const EmbeddingResult({
    required this.vectors,
    required this.modelId,
    this.promptTokens,
  });

  /// One unit-length vector per input, in input order.
  final List<List<double>> vectors;
  final String modelId;
  final int? promptTokens;
}

/// Pluggable text-embedding backend for searching the shelf by idea.
abstract class EmbeddingProvider {
  /// Same id as the matching [AiProvider] (`gemini`).
  String get id;

  /// Embeds [inputs] into vectors of [dimensions] numbers.
  ///
  /// Throws [AiProviderException] for key, quota or network problems.
  Future<EmbeddingResult> embed({
    required String apiKey,
    required String model,
    required List<EmbeddingInput> inputs,
    required EmbeddingTask task,
    required int dimensions,
  });
}
