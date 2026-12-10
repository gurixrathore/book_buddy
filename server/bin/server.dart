import 'dart:io';

import 'package:book_buddy_server/book_buddy_server.dart';
import 'package:path/path.dart' as p;
import 'package:shelf/shelf_io.dart' as shelf_io;

Future<void> main() async {
  final config = ServerConfig.fromEnvironment();
  final database = AppDatabase.open(config);

  final migrationsDir = p.normalize(
    p.join(Directory.current.path, 'migrations'),
  );
  final runner = MigrationRunner(
    database: database,
    migrationsDir: migrationsDir,
  );

  final applied = await runner.runPendingMigrations();
  if (applied.isNotEmpty) {
    stdout.writeln('Applied database migrations: ${applied.join(', ')}');
  }

  final apiRouter = ApiRouter(config: config, database: database);
  final server = await shelf_io.serve(
    apiRouter.buildHandler(),
    InternetAddress.anyIPv6,
    config.serverPort,
  );

  stdout.writeln(
    'Book Buddy API listening on http://${server.address.host}:${server.port}',
  );

  ProcessSignal.sigint.watch().listen((_) async {
    await server.close();
    await database.close();
    exit(0);
  });
}
