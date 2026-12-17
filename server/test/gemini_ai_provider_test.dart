import 'dart:convert';
import 'dart:io';

import 'package:book_buddy_server/book_buddy_server.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

void main() {
  group('GeminiAiProvider', () {
    late http.Request captured;

    GeminiAiProvider providerReturning(int status, Object body) =>
        GeminiAiProvider(
          retryDelays: const [],
          httpClient: MockClient((req) async {
            captured = req;
            return http.Response(jsonEncode(body), status);
          }),
        );

    Future<AiCompletion> call(GeminiAiProvider p) => p.generate(
      apiKey: 'k-123',
      model: 'gemini-3.7-flash',
      systemInstruction: 'Be brief.',
      prompt: 'Summarize.',
    );

    test('sends a JSON schema, falling back to the older field names if '
        'the API rejects responseFormat', () async {
      final bodies = <Map<String, dynamic>>[];
      final p = GeminiAiProvider(
        retryDelays: const [],
        httpClient: MockClient((req) async {
          final body = jsonDecode(req.body) as Map<String, dynamic>;
          bodies.add(body);
          final config = body['generationConfig'] as Map<String, dynamic>;
          if (config.containsKey('responseFormat')) {
            return http.Response(
              jsonEncode({
                'error': {
                  'code': 400,
                  'message':
                      'Invalid JSON payload received. Unknown name "responseFormat"',
                  'status': 'INVALID_ARGUMENT',
                },
              }),
              400,
            );
          }
          return http.Response(
            jsonEncode({
              'candidates': [
                {
                  'content': {
                    'parts': [
                      {'text': '{"questions": []}'},
                    ],
                  },
                },
              ],
            }),
            200,
          );
        }),
      );
      const schema = {'type': 'object'};
      final result = await p.generate(
        apiKey: 'k',
        model: 'gemini-3.7-flash',
        systemInstruction: 's',
        prompt: 'p',
        jsonSchema: schema,
      );
      expect(result.text, '{"questions": []}');
      expect(bodies, hasLength(2));
      expect(bodies[0]['generationConfig']['responseFormat'], {
        'text': {'mimeType': 'APPLICATION_JSON', 'schema': schema},
      });
      expect(
        bodies[1]['generationConfig']['responseMimeType'],
        'application/json',
      );
      expect(bodies[1]['generationConfig']['responseJsonSchema'], schema);
    });

    test('sends key in a header and parses text and token usage', () async {
      final p = providerReturning(200, {
        'candidates': [
          {
            'content': {
              'parts': [
                {'text': 'internal reasoning', 'thought': true},
                {'text': '## Story so far\n'},
                {'text': 'Mara reaches the mill.'},
              ],
            },
            'finishReason': 'STOP',
          },
        ],
        'usageMetadata': {
          'promptTokenCount': 100,
          'candidatesTokenCount': 20,
          'thoughtsTokenCount': 5,
        },
        'modelVersion': 'gemini-3.7-flash',
      });
      final result = await call(p);
      expect(result.text, '## Story so far\nMara reaches the mill.');
      expect(result.promptTokens, 100);
      expect(result.completionTokens, 25);

      expect(
        captured.url.toString(),
        'https://generativelanguage.googleapis.com/v1beta/models/gemini-3.7-flash:generateContent',
      );
      expect(captured.headers['x-goog-api-key'], 'k-123');
      expect(captured.url.queryParameters, isEmpty); // key not in the URL
      final body = jsonDecode(captured.body) as Map<String, dynamic>;
      expect(body['systemInstruction']['parts'][0]['text'], 'Be brief.');
      expect(body['contents'][0]['parts'][0]['text'], 'Summarize.');
    });

    test('logs each failure without the key, and gives up after the last '
        'retry', () async {
      final logs = <String>[];
      final p = GeminiAiProvider(
        retryDelays: const [Duration.zero, Duration.zero, Duration.zero],
        log: logs.add,
        httpClient: MockClient(
          (_) async => http.Response(
            jsonEncode({
              'error': {
                'message': 'This model is currently experiencing high demand.',
                'status': 'UNAVAILABLE',
              },
            }),
            503,
          ),
        ),
      );
      await expectLater(
        call(p),
        throwsA(
          isA<AiProviderException>().having(
            (e) => e.kind,
            'kind',
            AiErrorKind.unavailable,
          ),
        ),
      );
      expect(logs, hasLength(4));
      expect(logs.first, contains('HTTP 503'));
      expect(logs.first, contains('high demand'));
      expect(logs.first, contains('attempt 1 of 4, retrying'));
      expect(logs.last, contains('attempt 4 of 4, giving up'));
      expect(logs.join(), isNot(contains('k-123')));

      final keyLogs = <String>[];
      final badKey = GeminiAiProvider(
        log: keyLogs.add,
        httpClient: MockClient(
          (_) async => http.Response(
            jsonEncode({
              'error': {
                'message': 'API key not valid.',
                'status': 'INVALID_ARGUMENT',
                'details': [
                  {'reason': 'API_KEY_INVALID'},
                ],
              },
            }),
            400,
          ),
        ),
      );
      await expectLater(call(badKey), throwsA(isA<AiProviderException>()));
      expect(keyLogs.single, contains('invalidKey'));
      expect(keyLogs.single, isNot(contains('k-123')));
    });

    test('retries when Gemini is briefly overloaded', () async {
      var calls = 0;
      final p = GeminiAiProvider(
        retryDelays: const [Duration.zero, Duration.zero],
        httpClient: MockClient((req) async {
          calls++;
          if (calls < 3) {
            return http.Response(
              jsonEncode({
                'error': {'message': 'high demand', 'status': 'UNAVAILABLE'},
              }),
              503,
            );
          }
          return http.Response(
            jsonEncode({
              'candidates': [
                {
                  'content': {
                    'parts': [
                      {'text': 'ok'},
                    ],
                  },
                },
              ],
            }),
            200,
          );
        }),
      );
      expect((await call(p)).text, 'ok');
      expect(calls, 3);

      // A rejected key is not retried.
      var keyCalls = 0;
      final bad = GeminiAiProvider(
        retryDelays: const [Duration.zero, Duration.zero],
        httpClient: MockClient((req) async {
          keyCalls++;
          return http.Response(
            jsonEncode({
              'error': {
                'message': 'API key not valid',
                'details': [
                  {'reason': 'API_KEY_INVALID'},
                ],
              },
            }),
            400,
          );
        }),
      );
      await expectLater(call(bad), throwsA(isA<AiProviderException>()));
      expect(keyCalls, 1);
    });

    test('tells a daily quota from a per-minute limit', () async {
      Map<String, dynamic> quotaError(
        String quotaId,
        String limit, {
        String? retryDelay,
      }) => {
        'error': {
          'message': 'You exceeded your current quota.',
          'status': 'RESOURCE_EXHAUSTED',
          'details': [
            {
              '@type': 'type.googleapis.com/google.rpc.QuotaFailure',
              'violations': [
                {'quotaId': quotaId, 'quotaValue': limit},
              ],
            },
            if (retryDelay != null)
              {
                '@type': 'type.googleapis.com/google.rpc.RetryInfo',
                'retryDelay': retryDelay,
              },
          ],
        },
      };
      Future<({AiProviderException error, int calls, String log})> run(
        Map<String, dynamic> body,
      ) async {
        var calls = 0;
        final log = <String>[];
        final provider = GeminiAiProvider(
          httpClient: MockClient((_) async {
            calls++;
            return http.Response(jsonEncode(body), 429);
          }),
          retryDelays: const [Duration.zero],
          log: log.add,
        );
        try {
          await provider.embed(
            apiKey: 'k',
            model: 'gemini-embedding-2',
            inputs: const [EmbeddingInput('x')],
            task: EmbeddingTask.document,
            dimensions: 768,
          );
        } on AiProviderException catch (e) {
          return (error: e, calls: calls, log: log.join('\n'));
        }
        fail('expected an error');
      }

      final daily = await run(
        quotaError('EmbedContentRequestsPerDayPerProject-FreeTier', '1000'),
      );
      expect(daily.error.kind, AiErrorKind.rateLimited);
      expect(daily.error.dailyQuota, isTrue);
      expect(daily.error.message, contains('daily quota'));
      expect(daily.calls, 1, reason: 'retrying at once cannot help');
      expect(
        daily.log,
        contains('EmbedContentRequestsPerDayPerProject-FreeTier (limit 1000)'),
      );

      final minute = await run(
        quotaError('EmbedContentRequestsPerMinutePerProject-FreeTier', '100'),
      );
      expect(minute.error.dailyQuota, isFalse);
      expect(minute.calls, 2);
      expect(minute.log, contains('PerMinute'));

      // It waits as long as Gemini asks, or leaves a long wait to the caller.
      final short = await run(
        quotaError('TokensPerMinute-FreeTier', '30000', retryDelay: '0.4s'),
      );
      expect(short.calls, 2);
      expect(short.log, contains('retrying in 1s'));
      final long = await run(
        quotaError('TokensPerMinute-FreeTier', '30000', retryDelay: '32s'),
      );
      expect(long.calls, 1);
      expect(long.error.retryAfter, const Duration(seconds: 32));
      expect(long.error.message, contains('Wait 32 seconds'));

      // Without details, the log has Gemini's own words.
      final bare = await run({
        'error': {'message': 'Resource has been exhausted'},
      });
      expect(bare.error.dailyQuota, isFalse);
      expect(bare.log, contains('Resource has been exhausted'));
    });

    test('maps API errors to reader-friendly kinds', () async {
      Future<AiErrorKind> kindFor(int status, Map<String, dynamic> body) async {
        try {
          await call(providerReturning(status, body));
          fail('expected an error');
        } on AiProviderException catch (e) {
          return e.kind;
        }
      }

      expect(
        await kindFor(400, {
          'error': {
            'message': 'API key not valid. Please pass a valid API key.',
            'details': [
              {'reason': 'API_KEY_INVALID'},
            ],
          },
        }),
        AiErrorKind.invalidKey,
      );
      expect(
        await kindFor(429, {
          'error': {'message': 'Resource has been exhausted'},
        }),
        AiErrorKind.rateLimited,
      );
      expect(
        await kindFor(404, {
          'error': {'message': 'models/x is not found'},
        }),
        AiErrorKind.unknownModel,
      );
      expect(
        await kindFor(503, {
          'error': {'message': 'overloaded'},
        }),
        AiErrorKind.unavailable,
      );
      expect(
        await kindFor(200, {
          'promptFeedback': {'blockReason': 'SAFETY'},
        }),
        AiErrorKind.blocked,
      );
    });
  });

  group('ApiKeyCipher', () {
    test(
      'round-trips, uses a fresh nonce, and fails closed on a new secret',
      () async {
        final dir = await Directory.systemTemp.createTemp('bb_cipher_');
        addTearDown(() => dir.delete(recursive: true));
        final a = await ApiKeyCipher.load(storageDir: dir.path);
        final again = await ApiKeyCipher.load(storageDir: dir.path);
        final one = await a.encrypt('AIza-secret');
        final two = await a.encrypt('AIza-secret');
        expect(one, isNot(two));
        expect(one, isNot(contains('AIza')));
        expect(await again.decrypt(one), 'AIza-secret');

        final other = ApiKeyCipher.fromBytes(List.filled(32, 7));
        expect(await other.decrypt(one), isNull);
        expect(await a.decrypt('garbage'), isNull);

        final secretFile = File('${dir.path}/.server_secret');
        expect(secretFile.existsSync(), isTrue);
        if (!Platform.isWindows) {
          final mode = secretFile.statSync().modeString();
          expect(mode, 'rw-------');
        }
      },
    );
  });
}
