import 'dart:convert';
import 'dart:math';
import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart' show MissingPluginException;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

abstract interface class SecureKeyStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

class _FlutterSecureKeyStore implements SecureKeyStore {
  static const _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(),
  );
  static final Map<String, String> _memoryFallback = {};

  @override
  Future<String?> read(String key) async {
    try {
      return await _storage.read(key: key);
    } on MissingPluginException {
      return _memoryFallback[key];
    }
  }

  @override
  Future<void> write(String key, String value) async {
    try {
      await _storage.write(key: key, value: value);
    } on MissingPluginException {
      _memoryFallback[key] = value;
    }
  }

  @override
  Future<void> delete(String key) async {
    try {
      await _storage.delete(key: key);
    } on MissingPluginException {
      _memoryFallback.remove(key);
    }
  }
}

enum PinVerifyOutcome {
  verified,
  wrongPin,
  lockedOut,
  notConfigured,
}

class PinVerifyResult {
  final PinVerifyOutcome outcome;
  final Duration? remainingLockout;
  final int remainingAttempts;

  const PinVerifyResult({
    required this.outcome,
    this.remainingLockout,
    this.remainingAttempts = 5,
  });
}

/// Optional local numeric PIN convenience gate for Version Manager's 5-tap admin access.
///
/// Backed by Android Keystore encrypted storage (`flutter_secure_storage`) and salted
/// PBKDF2-HMAC-SHA256. A local PIN does NOT provide server-side admin authorization;
/// it prevents casual local access on unlocked devices and can be changed or disabled anytime.
class AdminPinService {
  static const String _enabledKey = 'luna_admin_pin_enabled';
  static const String _hashKey = 'luna_admin_pin_hash';
  static const String _saltKey = 'luna_admin_pin_salt';
  static const String _lengthKey = 'luna_admin_pin_length';
  static const String _failCountKey = 'luna_admin_pin_fail_count';
  static const String _lockUntilKey = 'luna_admin_pin_lock_until';
  static const int maxAttemptsBeforeCooldown = 5;
  static const Duration cooldownDuration = Duration(seconds: 30);

  @visibleForTesting
  static int iterationsOverride = 100000;

  @visibleForTesting
  static SecureKeyStore? keyStoreOverride;

  static SecureKeyStore get _store =>
      keyStoreOverride ?? _FlutterSecureKeyStore();

  static void resetForTest([SecureKeyStore? customStore]) {
    keyStoreOverride = customStore;
    iterationsOverride = 100000;
    _FlutterSecureKeyStore._memoryFallback.clear();
  }

  static bool isValidPinFormat(String pin) =>
      RegExp(r'^(\d{4}|\d{6})$').hasMatch(pin);

  static Future<bool> isEnabled() async {
    final raw = await _store.read(_enabledKey);
    if (raw != 'true') return false;
    final hash = await _store.read(_hashKey);
    final salt = await _store.read(_saltKey);
    return hash != null && hash.isNotEmpty && salt != null && salt.isNotEmpty;
  }

  static Future<int> getConfiguredPinLength() async {
    final raw = await _store.read(_lengthKey);
    final parsed = int.tryParse(raw ?? '');
    return (parsed == 4 || parsed == 6) ? parsed! : 6;
  }

  static Future<void> setPin(String pin) async {
    if (!isValidPinFormat(pin)) {
      throw ArgumentError('PIN must be 4 or 6 numeric digits.');
    }
    final rng = Random.secure();
    final salt = List<int>.generate(16, (_) => rng.nextInt(256));
    final hash = await _derivePinDigest(pin, salt);
    await _store.write(_saltKey, base64Encode(salt));
    await _store.write(_hashKey, base64Encode(hash));
    await _store.write(_lengthKey, pin.length.toString());
    await _store.write(_enabledKey, 'true');
    await _store.delete(_failCountKey);
    await _store.delete(_lockUntilKey);
  }

  static Future<PinVerifyResult> verifyPin(
    String pin, {
    DateTime? nowOverride,
  }) async {
    final enabled = await isEnabled();
    if (!enabled) {
      return const PinVerifyResult(outcome: PinVerifyOutcome.notConfigured);
    }

    final now = (nowOverride ?? DateTime.now()).toUtc();
    final lockRaw = await _store.read(_lockUntilKey);
    if (lockRaw != null && lockRaw.isNotEmpty) {
      final lockUntil = DateTime.tryParse(lockRaw)?.toUtc();
      if (lockUntil != null && lockUntil.isAfter(now)) {
        return PinVerifyResult(
          outcome: PinVerifyOutcome.lockedOut,
          remainingLockout: lockUntil.difference(now),
          remainingAttempts: 0,
        );
      }
    }

    final saltB64 = await _store.read(_saltKey);
    final expectedB64 = await _store.read(_hashKey);
    if (saltB64 == null || expectedB64 == null) {
      return const PinVerifyResult(outcome: PinVerifyOutcome.notConfigured);
    }

    final salt = base64Decode(saltB64);
    final expected = base64Decode(expectedB64);
    final actual = await _derivePinDigest(pin, salt);

    if (_constantTimeEquals(actual, expected)) {
      await _store.delete(_failCountKey);
      await _store.delete(_lockUntilKey);
      return const PinVerifyResult(outcome: PinVerifyOutcome.verified);
    }

    final fails = (int.tryParse((await _store.read(_failCountKey)) ?? '') ?? 0) + 1;
    if (fails >= maxAttemptsBeforeCooldown) {
      final until = now.add(cooldownDuration);
      await _store.write(_failCountKey, '0');
      await _store.write(_lockUntilKey, until.toIso8601String());
      return const PinVerifyResult(
        outcome: PinVerifyOutcome.lockedOut,
        remainingLockout: cooldownDuration,
        remainingAttempts: 0,
      );
    }
    await _store.write(_failCountKey, fails.toString());
    return PinVerifyResult(
      outcome: PinVerifyOutcome.wrongPin,
      remainingAttempts: maxAttemptsBeforeCooldown - fails,
    );
  }

  static Future<bool> changePin({
    required String currentPin,
    required String nextPin,
    DateTime? nowOverride,
  }) async {
    if (!isValidPinFormat(nextPin)) {
      throw ArgumentError('New PIN must be 4 or 6 numeric digits.');
    }
    final check = await verifyPin(currentPin, nowOverride: nowOverride);
    if (check.outcome != PinVerifyOutcome.verified &&
        check.outcome != PinVerifyOutcome.notConfigured) {
      return false;
    }
    await setPin(nextPin);
    return true;
  }

  static Future<bool> disablePin({
    String? currentPin,
    bool requireCurrentPin = true,
    DateTime? nowOverride,
  }) async {
    if (requireCurrentPin && await isEnabled()) {
      if (currentPin == null) return false;
      final check = await verifyPin(currentPin, nowOverride: nowOverride);
      if (check.outcome != PinVerifyOutcome.verified) {
        return false;
      }
    }
    await _store.write(_enabledKey, 'false');
    await _store.delete(_hashKey);
    await _store.delete(_saltKey);
    await _store.delete(_lengthKey);
    await _store.delete(_failCountKey);
    await _store.delete(_lockUntilKey);
    return true;
  }

  static Future<List<int>> _derivePinDigest(String pin, List<int> salt) async {
    final pbkdf2 = Pbkdf2(
      macAlgorithm: Hmac.sha256(),
      iterations: iterationsOverride,
      bits: 256,
    );
    final key = await pbkdf2.deriveKey(
      secretKey: SecretKey(utf8.encode(pin)),
      nonce: salt,
    );
    return key.extractBytes();
  }

  static bool _constantTimeEquals(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }
}
