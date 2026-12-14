import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'vault_merge_planner.dart';

class PortableBackupException implements Exception {
  final String message;
  const PortableBackupException(this.message);
  @override
  String toString() => message;
}

class PortableBackupPreview {
  final VaultSnapshotData snapshot;
  final DateTime exportedAt;
  final String appId;

  const PortableBackupPreview({
    required this.snapshot,
    required this.exportedAt,
    required this.appId,
  });

  int get periodCount => snapshot.periods.length;
  int get logCount => snapshot.logs.length;
  int get memoryCount => snapshot.memories.length;
  String get profileName => snapshot.profile.name;
}

/// Password-encrypted, authenticated portable backup format (`luna_backup_v1`).
///
/// Uses PBKDF2-HMAC-SHA256 + AES-256-GCM AEAD. Never exports provider API keys,
/// OAuth/Firebase tokens, admin PINs, or device-only caches.
class PortableBackupService {
  static const String formatVersion = 'luna_backup_v1';
  static const int _defaultIterations = 210000;
  static const int _saltBytes = 16;
  static const int _nonceBytes = 12;

  @visibleForTesting
  static int pbkdf2IterationsOverride = _defaultIterations;

  static final AesGcm _aesGcm = AesGcm.with256bits();

  static List<int> _randomBytes(int length) {
    final rng = Random.secure();
    return List<int>.generate(length, (_) => rng.nextInt(256));
  }

  static Future<SecretKey> _deriveKey(
    String password,
    List<int> salt,
    int iterations,
  ) async {
    final pbkdf2 = Pbkdf2(
      macAlgorithm: Hmac.sha256(),
      iterations: iterations,
      bits: 256,
    );
    return pbkdf2.deriveKey(
      secretKey: SecretKey(utf8.encode(password)),
      nonce: salt,
    );
  }

  static Future<String> exportEncryptedJson({
    required String password,
    DateTime? nowOverride,
  }) async {
    if (password.length < 4) {
      throw const PortableBackupException(
        'Please choose a backup password of at least 4 characters.',
      );
    }
    final local = await VaultSnapshotData.captureLocal();
    if (local == null) {
      throw const PortableBackupException(
        'Complete initial setup before exporting a backup.',
      );
    }

    final exportedAt = (nowOverride ?? DateTime.now()).toUtc();
    final innerPayload = local.toVaultPayload(
      accountKey: 'portable_export',
      displayId: local.profile.name,
      timestampUtc: exportedAt,
    );
    // Strip any accidental non-portable keys just in case.
    innerPayload['portable_meta'] = {
      'exported_at': exportedAt.toIso8601String(),
      'app_id': 'app.vakya.luna',
    };

    final iterations = pbkdf2IterationsOverride;
    final salt = _randomBytes(_saltBytes);
    final nonce = _randomBytes(_nonceBytes);
    final key = await _deriveKey(password, salt, iterations);

    final header = <String, dynamic>{
      'format': formatVersion,
      'app_id': 'app.vakya.luna',
      'exported_at': exportedAt.toIso8601String(),
      'kdf': 'pbkdf2-hmac-sha256',
      'iterations': iterations,
      'cipher': 'aes-256-gcm',
      'salt': base64Encode(salt),
      'nonce': base64Encode(nonce),
    };
    final aad = utf8.encode(jsonEncode(header));
    final secretBox = await _aesGcm.encrypt(
      utf8.encode(jsonEncode(innerPayload)),
      secretKey: key,
      nonce: nonce,
      aad: aad,
    );

    return jsonEncode({
      ...header,
      'ciphertext': base64Encode(secretBox.cipherText),
      'mac': base64Encode(secretBox.mac.bytes),
    });
  }

  static Future<PortableBackupPreview> inspectEncryptedJson({
    required String rawJson,
    required String password,
  }) async {
    if (password.isEmpty) {
      throw const PortableBackupException('Enter your backup password.');
    }
    Map<String, dynamic> envelope;
    try {
      final decoded = jsonDecode(rawJson);
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('Not a JSON object');
      }
      envelope = decoded;
    } catch (_) {
      throw const PortableBackupException(
        'This file does not appear to be a valid Luna backup.',
      );
    }

    if (envelope['format'] != formatVersion ||
        envelope['cipher'] != 'aes-256-gcm' ||
        envelope['kdf'] != 'pbkdf2-hmac-sha256') {
      throw const PortableBackupException(
        'Unsupported or unrecognized Luna backup format.',
      );
    }

    try {
      final iterations = (envelope['iterations'] as num).toInt();
      if (iterations < 1000 || iterations > 2000000) {
        throw const PortableBackupException('Invalid key derivation parameters.');
      }
      final salt = base64Decode(envelope['salt'] as String);
      final nonce = base64Decode(envelope['nonce'] as String);
      final cipherText = base64Decode(envelope['ciphertext'] as String);
      final macBytes = base64Decode(envelope['mac'] as String);

      final header = <String, dynamic>{
        'format': envelope['format'],
        'app_id': envelope['app_id'],
        'exported_at': envelope['exported_at'],
        'kdf': envelope['kdf'],
        'iterations': iterations,
        'cipher': envelope['cipher'],
        'salt': envelope['salt'],
        'nonce': envelope['nonce'],
      };
      final aad = utf8.encode(jsonEncode(header));
      final key = await _deriveKey(password, salt, iterations);

      final clearBytes = await _aesGcm.decrypt(
        SecretBox(cipherText, nonce: nonce, mac: Mac(macBytes)),
        secretKey: key,
        aad: aad,
      );

      final inner = jsonDecode(utf8.decode(clearBytes)) as Map<String, dynamic>;
      final snapshot = VaultSnapshotData.parseVaultPayload(inner);
      final exportedAt = DateTime.tryParse(
            envelope['exported_at']?.toString() ?? '',
          )?.toUtc() ??
          (snapshot.updatedAt ?? DateTime.now().toUtc());

      return PortableBackupPreview(
        snapshot: snapshot,
        exportedAt: exportedAt,
        appId: envelope['app_id']?.toString() ?? 'app.vakya.luna',
      );
    } on SecretBoxAuthenticationError {
      throw const PortableBackupException(
        'Incorrect password or the backup file was modified.',
      );
    } on PortableBackupException {
      rethrow;
    } catch (_) {
      throw const PortableBackupException(
        'Could not unlock backup file. Check your password and file integrity.',
      );
    }
  }

  static Future<VaultMergePlan?> planImport(
      PortableBackupPreview preview) async {
    final local = await VaultSnapshotData.captureLocal();
    if (local == null) return null;
    return VaultMergePlanner.plan(local: local, incoming: preview.snapshot);
  }

  static Future<void> applyImportReplace(
    PortableBackupPreview preview, {
    Directory? recoveryDirOverride,
  }) async {
    await VaultMergePlanner.commitSnapshotToActiveContainer(
      preview.snapshot,
      markDirty: true,
      recoveryDirOverride: recoveryDirOverride,
    );
  }

  static Future<void> applyImportMerge({
    required VaultMergePlan plan,
    Map<String, VaultConflictChoice> choices = const {},
    bool requireExplicitResolution = false,
    Directory? recoveryDirOverride,
  }) async {
    final current = await plan.revalidated();
    final resolved = current.buildResolvedSnapshot(
      choices,
      requireExplicitResolution: requireExplicitResolution,
    );
    await VaultMergePlanner.commitSnapshotToActiveContainer(
      resolved,
      expectedGeneration: current.generation,
      expectedRevision: current.local.revision,
      requireCheckpoint: recoveryDirOverride != null || Platform.isAndroid,
      markDirty: true,
      recoveryDirOverride: recoveryDirOverride,
    );
  }
}
