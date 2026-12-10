import 'ai_models.dart';

enum SubscriptionTier {
  owner('owner'),
  free('free'),
  pro('pro');

  const SubscriptionTier(this.wireValue);
  final String wireValue;

  static SubscriptionTier fromWire(String? value) {
    return SubscriptionTier.values.firstWhere(
      (e) => e.wireValue == value,
      orElse: () => SubscriptionTier.free,
    );
  }
}

enum SubscriptionStatus {
  active('active'),
  trialing('trialing'),
  pastDue('past_due'),
  canceled('canceled');

  const SubscriptionStatus(this.wireValue);
  final String wireValue;

  static SubscriptionStatus fromWire(String? value) {
    return SubscriptionStatus.values.firstWhere(
      (e) => e.wireValue == value,
      orElse: () => SubscriptionStatus.active,
    );
  }
}

class UserAccount {
  const UserAccount({
    required this.id,
    required this.displayName,
    required this.authProvider,
    required this.subscriptionTier,
    required this.subscriptionStatus,
    required this.createdAt,
    required this.updatedAt,
    this.email,
    this.externalAuthSub,
    this.subscriptionExpiresAt,
  });

  /// Deterministic default owner UUID seeded for v1 single-user mode.
  static const String localOwnerId = '00000000-0000-4000-8000-000000000001';

  final String id;
  final String? email;
  final String displayName;
  final String authProvider;
  final String? externalAuthSub;
  final SubscriptionTier subscriptionTier;
  final SubscriptionStatus subscriptionStatus;
  final DateTime? subscriptionExpiresAt;
  final DateTime createdAt;
  final DateTime updatedAt;

  factory UserAccount.fromJson(Map<String, dynamic> json) {
    return UserAccount(
      id: json['id'] as String,
      email: json['email'] as String?,
      displayName: json['displayName'] as String? ?? 'Reader',
      authProvider: json['authProvider'] as String? ?? 'local_owner',
      externalAuthSub: json['externalAuthSub'] as String?,
      subscriptionTier: SubscriptionTier.fromWire(
        json['subscriptionTier'] as String?,
      ),
      subscriptionStatus: SubscriptionStatus.fromWire(
        json['subscriptionStatus'] as String?,
      ),
      subscriptionExpiresAt: json['subscriptionExpiresAt'] != null
          ? DateTime.parse(json['subscriptionExpiresAt'] as String)
          : null,
      createdAt: DateTime.parse(json['createdAt'] as String),
      updatedAt: DateTime.parse(json['updatedAt'] as String),
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'email': email,
    'displayName': displayName,
    'authProvider': authProvider,
    'externalAuthSub': externalAuthSub,
    'subscriptionTier': subscriptionTier.wireValue,
    'subscriptionStatus': subscriptionStatus.wireValue,
    'subscriptionExpiresAt': subscriptionExpiresAt?.toUtc().toIso8601String(),
    'createdAt': createdAt.toUtc().toIso8601String(),
    'updatedAt': updatedAt.toUtc().toIso8601String(),
  };
}

class UserAiSettings {
  const UserAiSettings({
    required this.userId,
    required this.preferredProvider,
    required this.preferredModel,
    required this.hasByokKey,
    required this.hasServerFallbackKey,
    required this.updatedAt,
    this.byokKeyHint,
    this.availableModels = AiModels.gemini,
  });

  final String userId;
  final String preferredProvider;
  final String preferredModel;
  final bool hasByokKey;
  final bool hasServerFallbackKey;

  /// Last few characters of the saved personal key, e.g. `…x9Qa`.
  final String? byokKeyHint;
  final List<AiModelOption> availableModels;
  final DateTime updatedAt;

  bool get isConfigured => hasByokKey || hasServerFallbackKey;

  factory UserAiSettings.fromJson(Map<String, dynamic> json) {
    final models = json['availableModels'] as List<dynamic>?;
    return UserAiSettings(
      userId: json['userId'] as String,
      preferredProvider:
          json['preferredProvider'] as String? ?? AiModels.geminiProviderId,
      preferredModel:
          json['preferredModel'] as String? ?? AiModels.defaultGeminiModel,
      hasByokKey: json['hasByokKey'] as bool? ?? false,
      hasServerFallbackKey: json['hasServerFallbackKey'] as bool? ?? false,
      byokKeyHint: json['byokKeyHint'] as String?,
      availableModels: models == null
          ? AiModels.gemini
          : models
                .map((m) => AiModelOption.fromJson(m as Map<String, dynamic>))
                .toList(),
      updatedAt: DateTime.parse(json['updatedAt'] as String),
    );
  }

  Map<String, dynamic> toJson() => {
    'userId': userId,
    'preferredProvider': preferredProvider,
    'preferredModel': preferredModel,
    'hasByokKey': hasByokKey,
    'hasServerFallbackKey': hasServerFallbackKey,
    'byokKeyHint': byokKeyHint,
    'isConfigured': isConfigured,
    'availableModels': availableModels.map((m) => m.toJson()).toList(),
    'updatedAt': updatedAt.toUtc().toIso8601String(),
  };
}
