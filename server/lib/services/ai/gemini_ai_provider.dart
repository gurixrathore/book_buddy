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
  /// or rate-limited per minute (429; a used-up daily quota isn't retried).
  /// One retry per entry.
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
        final wait = _waitBefore(attempt, e.error);
        _log(
          'Gemini $model: HTTP ${e.status} ${e.error.kind.name}: '
          '${_describe(e.error)} (attempt ${attempt + 1} of '
          '${retryDelays.length + 1}'
          '${wait == null ? ', giving up' : ', retrying in ${wait.inSeconds}s'})',
        );
        if (wait == null) throw e.error;
        await Future<void>.delayed(wait);
      } on AiProviderException catch (e) {
        _log('Gemini $model: ${e.kind.name}: ${_describe(e)}');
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
          final wait = _waitBefore(attempt, e.error);
          _log(
            'Gemini $model embeddings: HTTP ${e.status} '
            '${e.error.kind.name}: ${_describe(e.error)} (attempt '
            '${attempt + 1} of ${retryDelays.length + 1}'
            '${wait == null ? ', giving up' : ', retrying in ${wait.inSeconds}s'})',
          );
          if (wait == null) throw e.error;
          await Future<void>.delayed(wait);
        } on AiProviderException catch (e) {
          _log('Gemini $model embeddings: ${e.kind.name}: ${_describe(e)}');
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
          (res.statusCode == 429 && !error.dailyQuota);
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
          (res.statusCode == 429 && !error.dailyQuota);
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

  /// The longest wait Gemini can ask for that is worth sitting out here,
  /// with a reader perhaps waiting; the background indexer waits longer.
  static const _longestWait = Duration(seconds: 20);

  /// How long to wait before retrying after failed attempt number [attempt]
  /// (from 0), or null to give up: never less than Gemini asked for.
  Duration? _waitBefore(int attempt, AiProviderException error) {
    if (attempt >= retryDelays.length) return null;
    final asked = error.retryAfter ?? Duration.zero;
    if (asked > _longestWait) return null;
    return asked > retryDelays[attempt] ? asked : retryDelays[attempt];
  }

  /// The wait a 429 answer's `RetryInfo` [details] ask for (`"32s"`),
  /// rounded up to a whole second.
  static Duration? _retryAfter(Object? details) {
    if (details is! List) return null;
    for (final d in details) {
      if (d is! Map || d['retryDelay'] is! String) continue;
      final text = d['retryDelay'] as String;
      final seconds = text.endsWith('s')
          ? double.tryParse(text.substring(0, text.length - 1))
          : null;
      if (seconds != null && seconds.isFinite && seconds >= 0) {
        return Duration(seconds: seconds.ceil());
      }
    }
    return null;
  }

  /// [e] for the log: its message, and what Gemini said about it.
  static String _describe(AiProviderException e) =>
      e.detail == null ? e.message : '${e.message} [${e.detail}]';

  /// The quotas a 429 answer's `QuotaFailure` [details] say were hit, such
  /// as `EmbedContentRequestsPerDay…-FreeTier (limit 1000)`.
  static List<String> _limitsHit(Object? details) => [
    if (details is List)
      for (final d in details)
        if (d is Map && d['violations'] is List)
          for (final v in d['violations'] as List)
            if (v is Map && (v['quotaId'] ?? v['quotaMetric']) != null)
              '${v['quotaId'] ?? v['quotaMetric']}'
                  '${v['quotaValue'] == null ? '' : ' (limit ${v['quotaValue']})'}',
  ];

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
      final limits = _limitsHit(error?['details']);
      final daily = limits.any((l) => l.contains('PerDay'));
      final wait = _retryAfter(error?['details']);
      return AiProviderException(
        AiErrorKind.rateLimited,
        daily
            ? 'Gemini’s daily quota is used up. It resets at midnight '
                  'Pacific time.'
            : 'Gemini quota or rate limit reached. Wait '
                  '${wait == null ? 'a minute' : '${wait.inSeconds} seconds'} '
                  'and try again.',
        dailyQuota: daily,
        retryAfter: wait,
        detail: limits.isEmpty ? message : limits.join(', '),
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
