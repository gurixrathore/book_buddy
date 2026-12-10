import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:path/path.dart' as p;

/// Encrypts personal AI API keys at rest (AES-256-GCM).
///
/// The 32-byte server secret comes from `BOOK_BUDDY_SECRET_KEY` (base64) or,
/// when unset, from `<storageDir>/.server_secret`, created on first use with
/// owner-only permissions. Losing that secret means saved keys must be
/// re-entered.
class ApiKeyCipher {
  ApiKeyCipher._(this._key);

  final SecretKey _key;
  static final AesGcm _algorithm = AesGcm.with256bits();

  factory ApiKeyCipher.fromBytes(List<int> keyBytes) {
    if (keyBytes.length != 32) {
      throw ArgumentError('Server secret must be 32 bytes');
    }
    return ApiKeyCipher._(SecretKey(keyBytes));
  }

  static Future<ApiKeyCipher> load({
    required String storageDir,
    String? base64Secret,
  }) async {
    if (base64Secret != null && base64Secret.isNotEmpty) {
      return ApiKeyCipher.fromBytes(base64Decode(base64Secret));
    }
    final file = File(p.join(storageDir, '.server_secret'));
    if (await file.exists()) {
      return ApiKeyCipher.fromBytes(
        base64Decode((await file.readAsString()).trim()),
      );
    }
    final rnd = Random.secure();
    final bytes = List<int>.generate(32, (_) => rnd.nextInt(256));
    await file.parent.create(recursive: true);
    await file.writeAsString(base64Encode(bytes));
    if (!Platform.isWindows) {
      await Process.run('chmod', ['600', file.path]);
    }
    return ApiKeyCipher.fromBytes(bytes);
  }

  /// Returns `v1:<base64 nonce|ciphertext|mac>`.
  Future<String> encrypt(String plaintext) async {
    final box = await _algorithm.encrypt(
      utf8.encode(plaintext),
      secretKey: _key,
    );
    return 'v1:${base64Encode(box.concatenation())}';
  }

  /// Returns null when [stored] can't be decrypted (e.g. the secret changed).
  Future<String?> decrypt(String stored) async {
    if (!stored.startsWith('v1:')) return null;
    try {
      final box = SecretBox.fromConcatenation(
        base64Decode(stored.substring(3)),
        nonceLength: _algorithm.nonceLength,
        macLength: _algorithm.macAlgorithm.macLength,
      );
      return utf8.decode(await _algorithm.decrypt(box, secretKey: _key));
    } catch (_) {
      return null;
    }
  }
}
