import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:postgres/postgres.dart';

import '../auth/tenant_context.dart';
import 'database.dart';

class UserRepository {
  const UserRepository(this._db);

  final AppDatabase _db;

  Future<UserAccount?> getCurrentUser(TenantContext tenant) async {
    return _db.withTenantTx(tenant, (tx) async {
      final rows = await tx.execute(
        Sql.named('''
          SELECT
            id::text,
            email,
            display_name,
            auth_provider,
            external_auth_sub,
            subscription_tier,
            subscription_status,
            subscription_expires_at,
            created_at,
            updated_at
          FROM users
          WHERE id = @userId::uuid
        '''),
        parameters: {'userId': tenant.userId},
      );
      if (rows.isEmpty) return null;
      return _mapUserRow(rows.first);
    });
  }

  /// Creates or updates a tenant user row (used for future OIDC/Firebase signup
  /// and multi-tenant isolation integration tests).
  Future<UserAccount> upsertUser({
    required String id,
    required String displayName,
    String? email,
    String authProvider = 'local_owner',
    SubscriptionTier tier = SubscriptionTier.free,
  }) async {
    final rows = await _db.pool.execute(
      Sql.named('''
        INSERT INTO users (
          id,
          email,
          display_name,
          auth_provider,
          subscription_tier,
          subscription_status
        ) VALUES (
          @id::uuid,
          @email,
          @displayName,
          @authProvider,
          @tier,
          'active'
        )
        ON CONFLICT (id) DO UPDATE
          SET display_name = EXCLUDED.display_name,
              email = COALESCE(EXCLUDED.email, users.email),
              updated_at = NOW()
        RETURNING
          id::text,
          email,
          display_name,
          auth_provider,
          external_auth_sub,
          subscription_tier,
          subscription_status,
          subscription_expires_at,
          created_at,
          updated_at
      '''),
      parameters: {
        'id': id,
        'email': email,
        'displayName': displayName,
        'authProvider': authProvider,
        'tier': tier.wireValue,
      },
    );

    await _db.pool.execute(
      Sql.named('''
        INSERT INTO user_settings (user_id)
        VALUES (@id::uuid)
        ON CONFLICT (user_id) DO NOTHING
      '''),
      parameters: {'id': id},
    );

    return _mapUserRow(rows.first);
  }

  static UserAccount _mapUserRow(ResultRow row) {
    final map = row.toColumnMap();
    return UserAccount(
      id: map['id'] as String,
      email: map['email'] as String?,
      displayName: map['display_name'] as String,
      authProvider: map['auth_provider'] as String,
      externalAuthSub: map['external_auth_sub'] as String?,
      subscriptionTier: SubscriptionTier.fromWire(
        map['subscription_tier'] as String?,
      ),
      subscriptionStatus: SubscriptionStatus.fromWire(
        map['subscription_status'] as String?,
      ),
      subscriptionExpiresAt:
          (map['subscription_expires_at'] as DateTime?)?.toUtc(),
      createdAt: (map['created_at'] as DateTime).toUtc(),
      updatedAt: (map['updated_at'] as DateTime).toUtc(),
    );
  }
}
