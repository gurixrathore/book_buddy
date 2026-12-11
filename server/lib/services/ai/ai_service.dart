import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:postgres/postgres.dart';

import '../../auth/tenant_context.dart';
import '../../db/database.dart';
import 'ai_provider.dart';
import 'api_key_cipher.dart';

/// Per-user AI settings, key resolution and usage metering.
///
/// A user's own (BYOK) key wins; otherwise the server's `GEMINI_API_KEY`
/// is used if configured.
class AiService {
  AiService({
    required AppDatabase database,
    required Map<String, AiProvider> providers,
    required Future<ApiKeyCipher> Function() cipher,
    this.serverGeminiKey,
    Map<String, EmbeddingProvider> embeddingProviders = const {},
    this.embeddingModel = defaultEmbeddingModel,
  }) : _db = database,
       _providers = providers,
       _embedders = embeddingProviders,
       _cipherLoader = cipher;

  /// Model that embeds the shelf for searching by idea.
  static const defaultEmbeddingModel = 'gemini-embedding-2';

  /// Size of stored vectors (`knowledge_embeddings.embedding`).
  static const embeddingDimensions = 768;

  final AppDatabase _db;
  final Map<String, AiProvider> _providers;
  final Map<String, EmbeddingProvider> _embedders;
  final String embeddingModel;
  final Future<ApiKeyCipher> Function() _cipherLoader;
  final String? serverGeminiKey;
  ApiKeyCipher? _cipher;

  Future<ApiKeyCipher> _getCipher() async => _cipher ??= await _cipherLoader();

  static const _ensureRow = '''
    INSERT INTO user_settings (user_id) VALUES (@userId::uuid)
    ON CONFLICT (user_id) DO NOTHING
  ''';

  Future<UserAiSettings> getSettings(TenantContext tenant) async {
    final row = await _readRow(tenant);
    final key = row.encryptedKey == null
        ? null
        : await (await _getCipher()).decrypt(row.encryptedKey!);
    return UserAiSettings(
      userId: tenant.userId,
      preferredProvider: row.provider,
      preferredModel: row.model,
      hasByokKey: key != null,
      hasServerFallbackKey: serverGeminiKey != null,
      byokKeyHint: key == null ? null : _hint(key),
      updatedAt: row.updatedAt,
    );
  }

  /// Throws [FormatException] for an unknown provider/model or a blank key.
  Future<UserAiSettings> updateSettings(
    TenantContext tenant,
    UpdateAiSettingsRequest request,
  ) async {
    final provider = request.preferredProvider;
    if (provider != null && !_providers.containsKey(provider)) {
      throw FormatException('Unknown AI provider "$provider"');
    }
    final model = request.preferredModel;
    if (model != null && !AiModels.isKnownGeminiModel(model)) {
      throw FormatException('Unknown model "$model"');
    }
    String? encrypted;
    final rawKey = request.apiKey?.trim();
    if (rawKey != null) {
      if (rawKey.isEmpty || rawKey.contains(RegExp(r'\s'))) {
        throw const FormatException('API key looks empty or malformed');
      }
      encrypted = await (await _getCipher()).encrypt(rawKey);
    }

    await _db.withTenantTx(tenant, (tx) async {
      await tx.execute(
        Sql.named(_ensureRow),
        parameters: {'userId': tenant.userId},
      );
      await tx.execute(
        Sql.named('''
          UPDATE user_settings SET
            preferred_ai_provider = COALESCE(@provider, preferred_ai_provider),
            preferred_ai_model = COALESCE(@model, preferred_ai_model),
            encrypted_byok_api_key = CASE
              WHEN @newKey::text IS NOT NULL THEN @newKey::text
              WHEN @clear THEN NULL
              ELSE encrypted_byok_api_key
            END,
            updated_at = NOW()
          WHERE user_id = @userId::uuid
        '''),
        parameters: {
          'userId': tenant.userId,
          'provider': provider,
          'model': model,
          'newKey': encrypted,
          'clear': request.clearApiKey,
        },
      );
    });
    return getSettings(tenant);
  }

  /// Runs one generation with the user's provider, model and key, and
  /// records token usage. Throws [AiProviderException].
  Future<AiCompletion> generate(
    TenantContext tenant, {
    required String feature,
    required String systemInstruction,
    required String prompt,
    int? maxOutputTokens,
    double? temperature,
    String? modelOverride,
    Map<String, dynamic>? jsonSchema,
  }) async {
    final row = await _readRow(tenant);
    final provider = _providers[row.provider];
    if (provider == null) {
      throw AiProviderException(
        AiErrorKind.invalidKey,
        'AI provider "${row.provider}" is not available on this server.',
      );
    }
    final personalKey = row.encryptedKey == null
        ? null
        : await (await _getCipher()).decrypt(row.encryptedKey!);
    final apiKey = personalKey ?? serverGeminiKey;
    if (apiKey == null) {
      throw const AiProviderException(
        AiErrorKind.invalidKey,
        'No Gemini API key yet. Add one in Settings → AI.',
      );
    }
    final model = modelOverride ?? row.model;
    final completion = await provider.generate(
      apiKey: apiKey,
      model: model,
      systemInstruction: systemInstruction,
      prompt: prompt,
      maxOutputTokens: maxOutputTokens,
      temperature: temperature,
      jsonSchema: jsonSchema,
    );
    await _db.withTenantTx(tenant, (tx) async {
      await tx.execute(
        Sql.named('''
          INSERT INTO ai_usage_events (
            user_id, feature, provider_id, model_id,
            prompt_tokens, completion_tokens, used_byok
          ) VALUES (
            @userId::uuid, @feature, @provider, @model,
            @promptTokens, @completionTokens, @byok
          )
        '''),
        parameters: {
          'userId': tenant.userId,
          'feature': feature,
          'provider': provider.id,
          'model': model,
          'promptTokens': completion.promptTokens,
          'completionTokens': completion.completionTokens,
          'byok': personalKey != null,
        },
      );
    });
    return completion;
  }

  /// Whether this server can embed text at all (an embedding provider is
  /// installed); a key may still be missing.
  bool get canEmbed => _embedders.isNotEmpty;

  /// Embeds [inputs] with the user's provider and key, and records token
  /// usage. Throws [AiProviderException].
  Future<EmbeddingResult> embed(
    TenantContext tenant,
    List<EmbeddingInput> inputs,
    EmbeddingTask task,
  ) async {
    final row = await _readRow(tenant);
    final embedder = _embedders[row.provider];
    if (embedder == null) {
      throw AiProviderException(
        AiErrorKind.invalidKey,
        'AI provider "${row.provider}" cannot search by idea on this server.',
      );
    }
    final personalKey = row.encryptedKey == null
        ? null
        : await (await _getCipher()).decrypt(row.encryptedKey!);
    final apiKey = personalKey ?? serverGeminiKey;
    if (apiKey == null) {
      throw const AiProviderException(
        AiErrorKind.invalidKey,
        'No Gemini API key yet. Add one in Settings → AI.',
      );
    }
    final result = await embedder.embed(
      apiKey: apiKey,
      model: embeddingModel,
      inputs: inputs,
      task: task,
      dimensions: embeddingDimensions,
    );
    await _db.withTenantTx(tenant, (tx) async {
      await tx.execute(
        Sql.named('''
          INSERT INTO ai_usage_events (
            user_id, feature, provider_id, model_id,
            prompt_tokens, completion_tokens, used_byok
          ) VALUES (
            @userId::uuid, 'embedding', @provider, @model,
            @promptTokens, 0, @byok
          )
        '''),
        parameters: {
          'userId': tenant.userId,
          'provider': embedder.id,
          'model': embeddingModel,
          'promptTokens': result.promptTokens,
          'byok': personalKey != null,
        },
      );
    });
    return result;
  }

  Future<String> preferredModel(TenantContext tenant) async =>
      (await _readRow(tenant)).model;

  Future<
    ({String provider, String model, String? encryptedKey, DateTime updatedAt})
  >
  _readRow(TenantContext tenant) {
    return _db.withTenantTx(tenant, (tx) async {
      await tx.execute(
        Sql.named(_ensureRow),
        parameters: {'userId': tenant.userId},
      );
      final rows = await tx.execute(
        Sql.named('''
          SELECT preferred_ai_provider, preferred_ai_model,
                 encrypted_byok_api_key, updated_at
          FROM user_settings WHERE user_id = @userId::uuid
        '''),
        parameters: {'userId': tenant.userId},
      );
      final m = rows.first.toColumnMap();
      return (
        provider: m['preferred_ai_provider'] as String,
        model: m['preferred_ai_model'] as String,
        encryptedKey: m['encrypted_byok_api_key'] as String?,
        updatedAt: m['updated_at'] as DateTime,
      );
    });
  }

  static String _hint(String key) =>
      key.length <= 4 ? '…' : '…${key.substring(key.length - 4)}';
}
