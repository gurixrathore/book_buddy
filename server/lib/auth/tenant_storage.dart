import 'dart:io';

import 'package:path/path.dart' as p;

import 'tenant_context.dart';

/// Resolves strictly tenant-namespaced storage directories:
/// `<storageRoot>/users/<userId>/books/<bookId>/...`
class TenantStorage {
  const TenantStorage(this.storageRoot);

  final String storageRoot;

  static final RegExp _safeSegment = RegExp(r'^[a-zA-Z0-9_\-\.]+$');

  Directory bookDirectory(TenantContext tenant, String bookId) {
    _assertSafeSegment(tenant.userId, 'userId');
    _assertSafeSegment(bookId, 'bookId');
    final dirPath = p.normalize(
      p.join(storageRoot, 'users', tenant.userId, 'books', bookId),
    );
    return Directory(dirPath);
  }

  static void _assertSafeSegment(String value, String label) {
    if (!_safeSegment.hasMatch(value) || value.contains('..')) {
      throw ArgumentError.value(value, label, 'Unsafe path segment');
    }
  }
}
