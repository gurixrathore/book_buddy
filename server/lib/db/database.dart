import 'package:postgres/postgres.dart';

import '../auth/tenant_context.dart';
import '../config/server_config.dart';

class AppDatabase {
  AppDatabase._(this.pool);

  final Pool<void> pool;

  static AppDatabase open(ServerConfig config) {
    final endpoint = Endpoint(
      host: config.dbHost,
      port: config.dbPort,
      database: config.dbName,
      username: config.dbUser,
      password: config.dbPassword,
    );

    final pool = Pool.withEndpoints(
      [endpoint],
      settings: PoolSettings(
        maxConnectionCount: 10,
        sslMode: config.dbUseSsl ? SslMode.require : SslMode.disable,
      ),
    );
    return AppDatabase._(pool);
  }

  /// Runs [action] inside a transaction with `app.current_user_id` set locally,
  /// making every tenant write/read immediately compatible with PostgreSQL RLS.
  Future<T> withTenantTx<T>(
    TenantContext tenant,
    Future<T> Function(TxSession session) action,
  ) {
    return pool.runTx((tx) async {
      await tx.execute(
        Sql.named("SELECT set_config('app.current_user_id', @userId, true)"),
        parameters: {'userId': tenant.userId},
      );
      return action(tx);
    });
  }

  Future<({bool dbOk, bool pgvectorEnabled})> checkHealth() async {
    final result = await pool.execute(
      "SELECT EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'vector') AS has_vector",
    );
    final hasVector = result.first.first as bool? ?? false;
    return (dbOk: true, pgvectorEnabled: hasVector);
  }

  Future<void> close() => pool.close();
}
