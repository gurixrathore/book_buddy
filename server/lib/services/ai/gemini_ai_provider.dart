import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:http/http.dart' as http;

import 'ai_provider.dart';

/// Gemini via the REST `generateContent` and `batchEmbedContents`
/// endpoints (there is no official Dart SDK).
class GeminiAiProvider implements AiProvider, EmbeddingProvider {
  GeminiAiProvider({
    http.Client? httpClient,
    Uri? baseUri,
    this.timeout = const Duration(minutes: 3),
    this.retryDelays = const [
      Duration(seconds: 2),
      Duration(seconds: 5),
      Duration(seconds: 12),
    ],
    void Function(String message)? log,
  }) : _log = log ?? stderr.writeln,
       _http = httpClient ?? http.Client(),
       _base =
           baseUri ??
           Uri.parse('https://generativelanguage.googleapis.com/v1beta/');

  final http.Client _http;
  final Uri _base;
  final Duration timeout;

  /// Waits before retrying when Gemini is briefly overloaded (HTTP 503/500)
  /// or rate-limited per minute (429). One retry per entry.
  /// Waits between attempts when Gemini is overloaded or rate-limiting.
  final List<Duration> retryDelays;

  /// Where failed calls are reported (the server's console by default).
  /// Never given the API key.
  final void Function(String message) _log;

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
    var schemaStyle = _SchemaStyle.responseFormat;
    for (var attempt = 0; ; attempt++) {
      try {
        return await _generateOnce(
          apiKey: apiKey,
          model: model,
          systemInstruction: systemInstruction,
          prompt: prompt,
          maxOutputTokens: maxOutputTokens,
          temperature: temperature,
          jsonSchema: jsonSchema,
          schemaStyle: schemaStyle,
        );
      } on _UnsupportedSchemaField {
        // Older API revisions only know responseMimeType/responseJsonSchema.
        if (schemaStyle == _SchemaStyle.legacy) rethrow;
        schemaStyle = _SchemaStyle.legacy;
        attempt--;
      } on _RetryableError catch (e) {
        final last = attempt >= retryDelays.length;
        _log(
          'Gemini $model: HTTP ${e.status} ${e.error.kind.name}: '
          '${e.error.message} (attempt ${attempt + 1} of '
          '${retryDelays.length + 1}'
          '${last ? ', giving up' : ', retrying in ${retryDelays[attempt].inSeconds}s'})',
        );
        if (last) throw e.error;
        await Future<void>.delayed(retryDelays[attempt]);
      } on AiProviderException catch (e) {
        _log('Gemini $model: ${e.kind.name}: ${e.message}');
        rethrow;
      }
    }
  }

  /// Most texts Gemini embeds in one `batchEmbedContents` call.
  static const maxEmbedBatch = 100;

  @override
  Future<EmbeddingResult> embed({
    required String apiKey,
    required String model,
    required List<EmbeddingInput> inputs,
    required EmbeddingTask task,
    required int dimensions,
  }) async {
    final vectors = <List<double>>[];
    for (var i = 0; i < inputs.length; i += maxEmbedBatch) {
      final batch = inputs.sublist(
        i,
        math.min(i + maxEmbedBatch, inputs.length),
      );
      for (var attempt = 0; ; attempt++) {
        try {
          vectors.addAll(
            await _embedOnce(apiKey, model, batch, task, dimensions),
          );
          break;
        } on _RetryableError catch (e) {
          final last = attempt >= retryDelays.length;
          _log(
            'Gemini $model embeddings: HTTP ${e.status} '
            '${e.error.kind.name}: ${e.error.message} (attempt '
            '${attempt + 1} of ${retryDelays.length + 1}'
            '${last ? ', giving up' : ', retrying in ${retryDelays[attempt].inSeconds}s'})',
          );
          if (last) throw e.error;
          await Future<void>.delayed(retryDelays[attempt]);
        } on AiProviderException catch (e) {
          _log('Gemini $model embeddings: ${e.kind.name}: ${e.message}');
          rethrow;
        }
      }
    }
    return EmbeddingResult(vectors: vectors, modelId: model);
  }

  /// `gemini-embedding-001` takes the task as `taskType` (and a document
  /// title); `gemini-embedding-2` and later take it written into the text.
  static bool _usesTaskType(String model) =>
      model.startsWith('gemini-embedding-001') ||
      model.startsWith('text-embedding');

  /// The text sent for [input], with the task written in for models that
  /// expect it there.
  static String embeddingText(
    String model,
    EmbeddingInput input,
    EmbeddingTask task,
  ) {
    if (_usesTaskType(model)) return input.text;
    return switch (task) {
      EmbeddingTask.query => 'task: search result | query: ${input.text}',
      EmbeddingTask.document =>
        'title: ${_oneLine(input.title) ?? 'none'} | text: ${input.text}',
    };
  }

  static String? _oneLine(String? s) {
    final t = s?.replaceAll(RegExp(r'\s+'), ' ').trim();
    return (t == null || t.isEmpty) ? null : t;
  }

  Future<List<List<double>>> _embedOnce(
    String apiKey,
    String model,
    List<EmbeddingInput> batch,
    EmbeddingTask task,
    int dimensions,
  ) async {
    final uri = _base.resolve('models/$model:batchEmbedContents');
    final taskType = _usesTaskType(model);
    final body = {
      'requests': [
        for (final input in batch)
          {
            'model': 'models/$model',
            'content': {
              'parts': [
                {'text': embeddingText(model, input, task)},
              ],
            },
            'outputDimensionality': dimensions,
            if (taskType)
              'taskType': task == EmbeddingTask.query
                  ? 'RETRIEVAL_QUERY'
                  : 'RETRIEVAL_DOCUMENT',
            if (taskType &&
                task == EmbeddingTask.document &&
                _oneLine(input.title) != null)
              'title': _oneLine(input.title),
          },
      ],
    };

    final http.Response res;
    try {
      res = await _http
          .post(
            uri,
            headers: {
              'content-type': 'application/json',
              'x-goog-api-key': apiKey,
            },
            body: jsonEncode(body),
          )
          .timeout(timeout);
    } on TimeoutException {
      throw const AiProviderException(
        AiErrorKind.unavailable,
        'Gemini took too long to answer. Try again.',
      );
    } catch (e) {
      throw AiProviderException(
        AiErrorKind.unavailable,
        'Could not reach Gemini: $e',
      );
    }

    final decoded = _tryDecode(res.body);
    if (res.statusCode != 200) {
      final error = _errorFor(res.statusCode, decoded, model);
      final transient =
          res.statusCode == 503 ||
          res.statusCode == 500 ||
          res.statusCode == 429;
      throw transient ? _RetryableError(error, res.statusCode) : error;
    }
    final embeddings = decoded?['embeddings'] as List<dynamic>? ?? const [];
    if (embeddings.length != batch.length) {
      throw AiProviderException(
        AiErrorKind.unavailable,
        'Gemini returned ${embeddings.length} embeddings for '
        '${batch.length} texts.',
      );
    }
    return [
      for (final e in embeddings)
        _normalized(
          ((e as Map<String, dynamic>)['values'] as List<dynamic>)
              .map((v) => (v as num).toDouble())
              .toList(),
        ),
    ];
  }

  /// Scales [v] to unit length (Gemini only does so at full size).
  static List<double> _normalized(List<double> v) {
    var sum = 0.0;
    for (final x in v) {
      sum += x * x;
    }
    if (sum == 0) return v;
    final norm = math.sqrt(sum);
    return [for (final x in v) x / norm];
  }

  Future<AiCompletion> _generateOnce({
    required String apiKey,
    required String model,
    required String systemInstruction,
    required String prompt,
    int? maxOutputTokens,
    double? temperature,
    Map<String, dynamic>? jsonSchema,
    _SchemaStyle schemaStyle = _SchemaStyle.responseFormat,
  }) async {
    final uri = _base.resolve('models/$model:generateContent');
    final body = {
      'systemInstruction': {
        'parts': [
          {'text': systemInstruction},
        ],
      },
      'contents': [
        {
          'role': 'user',
          'parts': [
            {'text': prompt},
          ],
        },
      ],
      'generationConfig': {
        'maxOutputTokens': ?maxOutputTokens,
        'temperature': ?temperature,
        if (jsonSchema != null && schemaStyle == _SchemaStyle.responseFormat)
          'responseFormat': {
            'text': {'mimeType': 'APPLICATION_JSON', 'schema': jsonSchema},
          },
        if (jsonSchema != null && schemaStyle == _SchemaStyle.legacy) ...{
          'responseMimeType': 'application/json',
          'responseJsonSchema': jsonSchema,
        },
      },
    };

    final http.Response res;
    try {
      res = await _http
          .post(
            uri,
            headers: {
              'content-type': 'application/json',
              'x-goog-api-key': apiKey,
            },
            body: jsonEncode(body),
          )
          .timeout(timeout);
    } on TimeoutException {
      throw const AiProviderException(
        AiErrorKind.unavailable,
        'Gemini took too long to answer. Try again.',
      );
    } catch (e) {
      throw AiProviderException(
        AiErrorKind.unavailable,
        'Could not reach Gemini: $e',
      );
    }

    final decoded = _tryDecode(res.body);
    if (res.statusCode == 400 &&
        jsonSchema != null &&
        schemaStyle == _SchemaStyle.responseFormat &&
        RegExp(r'responseFormat|Unknown name').hasMatch(res.body)) {
      throw const _UnsupportedSchemaField();
    }
    if (res.statusCode != 200) {
      final error = _errorFor(res.statusCode, decoded, model);
      final transient =
          res.statusCode == 503 ||
          res.statusCode == 500 ||
          res.statusCode == 429;
      throw transient ? _RetryableError(error, res.statusCode) : error;
    }

    final blockReason =
        (decoded?['promptFeedback'] as Map<String, dynamic>?)?['blockReason'];
    final candidates = decoded?['candidates'] as List<dynamic>? ?? const [];
    if (blockReason != null || candidates.isEmpty) {
      throw AiProviderException(
        AiErrorKind.blocked,
        'Gemini declined to answer${blockReason != null ? ' ($blockReason)' : ''}.',
      );
    }

    final first = candidates.first as Map<String, dynamic>;
    final parts =
        (first['content'] as Map<String, dynamic>?)?['parts']
            as List<dynamic>? ??
        const [];
    final text = parts
        .whereType<Map<String, dynamic>>()
        .where((p) => p['thought'] != true)
        .map((p) => p['text'])
        .whereType<String>()
        .join()
        .trim();
    if (text.isEmpty) {
      final reason = first['finishReason'] as String?;
      throw AiProviderException(
        reason == 'SAFETY' || reason == 'PROHIBITED_CONTENT'
            ? AiErrorKind.blocked
            : AiErrorKind.unavailable,
        'Gemini returned an empty answer${reason != null ? ' ($reason)' : ''}.',
      );
    }

    final usage = decoded?['usageMetadata'] as Map<String, dynamic>?;
    final candidatesTokens = usage?['candidatesTokenCount'] as int?;
    final thoughtTokens = usage?['thoughtsTokenCount'] as int?;
    return AiCompletion(
      text: text,
      modelId: decoded?['modelVersion'] as String? ?? model,
      promptTokens: usage?['promptTokenCount'] as int?,
      completionTokens: candidatesTokens == null && thoughtTokens == null
          ? null
          : (candidatesTokens ?? 0) + (thoughtTokens ?? 0),
    );
  }

  static Map<String, dynamic>? _tryDecode(String body) {
    try {
      final v = jsonDecode(body);
      return v is Map<String, dynamic> ? v : null;
    } catch (_) {
      return null;
    }
  }

  static AiProviderException _errorFor(
    int status,
    Map<String, dynamic>? decoded,
    String model,
  ) {
    final error = decoded?['error'] as Map<String, dynamic>?;
    final message = error?['message'] as String? ?? 'HTTP $status';
    final details = jsonEncode(error?['details'] ?? const []);
    if (details.contains('API_KEY_INVALID') ||
        status == 401 ||
        (status == 403 && message.toLowerCase().contains('key'))) {
      return const AiProviderException(
        AiErrorKind.invalidKey,
        'Gemini rejected the API key. Check it in Settings.',
      );
    }
    if (status == 429) {
      return const AiProviderException(
        AiErrorKind.rateLimited,
        'Gemini quota or rate limit reached. Wait a minute and try again.',
      );
    }
    if (status == 404) {
      return AiProviderException(
        AiErrorKind.unknownModel,
        'Model "$model" is not available for this key.',
      );
    }
    if (status == 403) {
      return AiProviderException(AiErrorKind.invalidKey, message);
    }
    return AiProviderException(
      status >= 500 ? AiErrorKind.unavailable : AiErrorKind.blocked,
      'Gemini error: $message',
    );
  }
}

enum _SchemaStyle { responseFormat, legacy }

class _UnsupportedSchemaField implements Exception {
  const _UnsupportedSchemaField();
}

class _RetryableError implements Exception {
  const _RetryableError(this.error, this.status);
  final AiProviderException error;
  final int status;
}
