import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:postgres/postgres.dart';

import 'database.dart';

class MigrationRunner {
  const MigrationRunner({required this.database, required this.migrationsDir});

  final AppDatabase database;
  final String migrationsDir;

  /// Arbitrary constant identifying Book Buddy's migration lock.
  static const int _advisoryLockKey = 7240318845;

  Future<List<String>> runPendingMigrations() async {
    await database.pool.runTx((tx) async {
      await tx.execute('SELECT pg_advisory_xact_lock($_advisoryLockKey)');
      await tx.execute('''
      CREATE TABLE IF NOT EXISTS schema_migrations (
        version TEXT PRIMARY KEY,
        applied_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
      )
    ''');
    });

    final appliedRows = await database.pool.execute(
      'SELECT version FROM schema_migrations ORDER BY version ASC',
    );
    final applied = {for (final row in appliedRows) row.first as String};

    final dir = Directory(migrationsDir);
    if (!dir.existsSync()) {
      throw StateError('Migrations directory does not exist: $migrationsDir');
    }

    final files =
        dir
            .listSync()
            .whereType<File>()
            .where((f) => f.path.endsWith('.sql'))
            .toList()
          ..sort((a, b) => p.basename(a.path).compareTo(p.basename(b.path)));

    final newlyApplied = <String>[];

    for (final file in files) {
      final version = p.basename(file.path);
      if (applied.contains(version)) continue;

      final sqlContent = await file.readAsString();
      final statements = _splitSqlStatements(sqlContent);

      final didApply = await database.pool.runTx((tx) async {
        // Serialize concurrent runners (e.g. parallel test files or two
        // server instances starting together), then re-check inside the lock.
        await tx.execute('SELECT pg_advisory_xact_lock($_advisoryLockKey)');
        final already = await tx.execute(
          Sql.named('SELECT 1 FROM schema_migrations WHERE version = @version'),
          parameters: {'version': version},
        );
        if (already.isNotEmpty) return false;

        for (final stmt in statements) {
          await tx.execute(stmt, queryMode: QueryMode.simple);
        }
        await tx.execute(
          Sql.named(
            'INSERT INTO schema_migrations (version) VALUES (@version)',
          ),
          parameters: {'version': version},
        );
        return true;
      });

      if (didApply) newlyApplied.add(version);
    }

    return newlyApplied;
  }

  static List<String> _splitSqlStatements(String rawSql) {
    final cleanedLines = rawSql
        .split('\n')
        .where((line) => !line.trimLeft().startsWith('--'))
        .join('\n');

    return cleanedLines
        .split(';')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
  }
}
