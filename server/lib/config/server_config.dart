import 'dart:io';

class ServerConfig {
  const ServerConfig({
    required this.dbHost,
    required this.dbPort,
    required this.dbName,
    required this.dbUser,
    required this.dbPassword,
    required this.dbUseSsl,
    required this.serverPort,
    required this.storageDir,
    this.geminiApiKey,
    this.googleBooksApiKey,
    this.secretKey,
    this.allowTestTenantHeader = false,
  });

  final String dbHost;
  final int dbPort;
  final String dbName;
  final String dbUser;
  final String dbPassword;
  final bool dbUseSsl;
  final int serverPort;
  final String storageDir;
  final String? geminiApiKey;
  final String? googleBooksApiKey;

  /// Base64 32-byte secret for encrypting saved API keys
  /// (`BOOK_BUDDY_SECRET_KEY`). When unset one is generated in [storageDir].
  final String? secretKey;

  /// Only enabled in automated multi-tenant isolation tests.
  final bool allowTestTenantHeader;

  factory ServerConfig.fromEnvironment({
    Map<String, String>? overrides,
    bool allowTestTenantHeader = false,
  }) {
    final env = {...Platform.environment, ...?overrides};
    return ServerConfig(
      dbHost: env['BOOK_BUDDY_DB_HOST'] ?? '127.0.0.1',
      dbPort: int.tryParse(env['BOOK_BUDDY_DB_PORT'] ?? '') ?? 5435,
      dbName: env['BOOK_BUDDY_DB_NAME'] ?? 'book_buddy',
      dbUser: env['BOOK_BUDDY_DB_USER'] ?? 'book_buddy',
      dbPassword: env['BOOK_BUDDY_DB_PASSWORD'] ?? 'book_buddy_dev',
      dbUseSsl: (env['BOOK_BUDDY_DB_SSL'] ?? 'false').toLowerCase() == 'true',
      serverPort: int.tryParse(env['BOOK_BUDDY_SERVER_PORT'] ?? '') ?? 18085,
      storageDir: env['BOOK_BUDDY_STORAGE_DIR'] ?? './storage',
      geminiApiKey: _nonEmpty(env['GEMINI_API_KEY']),
      googleBooksApiKey: _nonEmpty(env['GOOGLE_BOOKS_API_KEY']),
      secretKey: _nonEmpty(env['BOOK_BUDDY_SECRET_KEY']),
      allowTestTenantHeader: allowTestTenantHeader,
    );
  }

  static String? _nonEmpty(String? value) {
    final trimmed = value?.trim();
    return (trimmed == null || trimmed.isEmpty) ? null : trimmed;
  }
}
