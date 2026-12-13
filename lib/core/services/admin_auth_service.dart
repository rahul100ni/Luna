import 'dart:convert';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:http/http.dart' as http;

class AdminServerStatus {
  final bool configured;
  final String authMode; // 'unconfigured' | 'password' | 'pin'
  final int passwordVersion;
  final bool reachable;
  final String? error;

  const AdminServerStatus({
    required this.configured,
    this.authMode = 'unconfigured',
    required this.passwordVersion,
    required this.reachable,
    this.error,
  });

  bool get requiresPinMigration => configured && authMode == 'password';
}

class TelemetryFetchResult {
  final bool reachable;
  final bool authExpired;
  final Map<String, dynamic>? events;
  final String? error;

  const TelemetryFetchResult({
    required this.reachable,
    this.authExpired = false,
    this.events,
    this.error,
  });
}

class AiConfigStatusResult {
  final bool reachable;
  final bool authExpired;
  final bool hasApiKey;
  final String maskedKey;
  final String? error;

  const AiConfigStatusResult({
    required this.reachable,
    this.authExpired = false,
    this.hasApiKey = false,
    this.maskedKey = '',
    this.error,
  });
}

class AiKeySaveResult {
  final bool ok;
  final bool authExpired;
  final String maskedKey;
  final String? error;

  const AiKeySaveResult({
    required this.ok,
    this.authExpired = false,
    this.maskedKey = '',
    this.error,
  });
}

class AdminSession {
  final String token;
  final DateTime expiresAt;
  final int passwordVersion;

  const AdminSession({
    required this.token,
    required this.expiresAt,
    required this.passwordVersion,
  });

  bool get isValid => expiresAt.isAfter(DateTime.now().toUtc());
}

class AdminLoginResult {
  final bool ok;
  final bool rateLimited;
  final int? retryAfterSeconds;
  final int? remainingAttempts;
  final bool notConfigured;
  final bool requiresPinMigration;
  final String? error;
  final AdminSession? session;

  const AdminLoginResult({
    required this.ok,
    this.rateLimited = false,
    this.retryAfterSeconds,
    this.remainingAttempts,
    this.notConfigured = false,
    this.requiresPinMigration = false,
    this.error,
    this.session,
  });
}

bool isValidSixDigitAdminPin(String pin) => RegExp(r'^\d{6}$').hasMatch(pin);

/// Centrally enforced, cross-device Admin authorization client.
///
/// Never caches passwords, hashes, owner credentials, or session tokens in
/// local persistence, SharedPreferences, SQLite, logs, or cloud backups.
class AdminAuthService {
  static const String _envGatewayUrl = String.fromEnvironment(
    'LUNA_ADMIN_GATEWAY_URL',
    defaultValue: '',
  );

  @visibleForTesting
  static String? gatewayBaseUrlOverride;

  @visibleForTesting
  static http.Client? clientOverride;

  /// Purely volatile in-memory session; cleared on lock/restart/rotation.
  static AdminSession? _activeSession;

  static String get gatewayBaseUrl {
    final override = gatewayBaseUrlOverride?.trim();
    if (override != null && override.isNotEmpty) {
      return override.replaceFirst(RegExp(r'/+$'), '');
    }
    return _envGatewayUrl.trim().replaceFirst(RegExp(r'/+$'), '');
  }

  static bool get hasConfiguredGateway => gatewayBaseUrl.isNotEmpty;

  static bool get isUnlocked => _activeSession != null && _activeSession!.isValid;

  static String? get activeToken => isUnlocked ? _activeSession!.token : null;

  static int? get activePasswordVersion =>
      isUnlocked ? _activeSession!.passwordVersion : null;

  static void lock() {
    _activeSession = null;
  }

  @visibleForTesting
  static void resetForTest() {
    _activeSession = null;
    gatewayBaseUrlOverride = null;
    clientOverride = null;
  }

  static Future<http.Response> _send(
    String method,
    String path, {
    Map<String, String>? headers,
    Object? jsonBody,
  }) async {
    final base = gatewayBaseUrl;
    if (base.isEmpty) {
      throw StateError('Admin gateway URL is not configured on this build');
    }
    final client = clientOverride ?? http.Client();
    final ownsClient = clientOverride == null;
    try {
      final uri = Uri.parse('$base$path');
      final hdrs = <String, String>{
        if (jsonBody != null) 'Content-Type': 'application/json',
        ...?headers,
      };
      final bodyStr = jsonBody != null ? jsonEncode(jsonBody) : null;
      switch (method.toUpperCase()) {
        case 'GET':
          return await client.get(uri, headers: hdrs).timeout(const Duration(seconds: 10));
        case 'POST':
          return await client
              .post(uri, headers: hdrs, body: bodyStr)
              .timeout(const Duration(seconds: 10));
        case 'PUT':
          return await client
              .put(uri, headers: hdrs, body: bodyStr)
              .timeout(const Duration(seconds: 10));
        case 'DELETE':
          return await client
              .delete(uri, headers: hdrs, body: bodyStr)
              .timeout(const Duration(seconds: 10));
        default:
          throw UnsupportedError('Unsupported method $method');
      }
    } finally {
      if (ownsClient) client.close();
    }
  }

  static Future<AdminServerStatus> fetchStatus() async {
    if (!hasConfiguredGateway) {
      return const AdminServerStatus(
        configured: false,
        authMode: 'unconfigured',
        passwordVersion: 0,
        reachable: false,
        error: 'Central admin service URL not configured on this build.',
      );
    }
    try {
      final res = await _send('GET', '/admin/status');
      if (res.statusCode == 200) {
        final data = jsonDecode(res.body) as Map<String, dynamic>;
        final configured = data['configured'] == true;
        final rawMode = data['authMode']?.toString();
        final authMode = rawMode != null && rawMode.isNotEmpty
            ? rawMode
            : (configured ? 'pin' : 'unconfigured');
        return AdminServerStatus(
          configured: configured,
          authMode: authMode,
          passwordVersion: (data['passwordVersion'] as num?)?.toInt() ?? 0,
          reachable: true,
        );
      }
      return AdminServerStatus(
        configured: false,
        authMode: 'unconfigured',
        passwordVersion: 0,
        reachable: false,
        error: 'Admin service returned HTTP ${res.statusCode}',
      );
    } catch (_) {
      return const AdminServerStatus(
        configured: false,
        authMode: 'unconfigured',
        passwordVersion: 0,
        reachable: false,
        error: 'Offline or unable to reach central admin service.',
      );
    }
  }

  static AdminLoginResult _parseAuthResponse(
    http.Response res, {
    required String fallbackError,
  }) {
    final body = res.body.isNotEmpty
        ? (jsonDecode(res.body) as Map<String, dynamic>)
        : const <String, dynamic>{};

    if (res.statusCode == 200 || res.statusCode == 201) {
      final session = AdminSession(
        token: body['adminToken']?.toString() ?? '',
        expiresAt: DateTime.tryParse(body['expiresAt']?.toString() ?? '')?.toUtc() ??
            DateTime.now().toUtc().add(const Duration(minutes: 15)),
        passwordVersion: (body['passwordVersion'] as num?)?.toInt() ?? 1,
      );
      if (session.token.isEmpty) {
        return const AdminLoginResult(ok: false, error: 'Invalid server session response.');
      }
      _activeSession = session;
      return AdminLoginResult(
        ok: true,
        requiresPinMigration: body['requiresPinMigration'] == true,
        session: session,
      );
    }
    if (res.statusCode == 429) {
      final retryAfter = (body['retryAfterSeconds'] as num?)?.toInt() ?? 60;
      return AdminLoginResult(
        ok: false,
        rateLimited: true,
        retryAfterSeconds: retryAfter,
        error: body['error']?.toString() ?? 'Too many attempts. Wait ${retryAfter}s.',
      );
    }
    if (res.statusCode == 403) {
      _handleAuthFailure(res.statusCode);
      return AdminLoginResult(
        ok: false,
        notConfigured: true,
        error: body['error']?.toString() ?? 'Shared admin PIN has not been set up yet.',
      );
    }
    return AdminLoginResult(
      ok: false,
      remainingAttempts: (body['remainingAttempts'] as num?)?.toInt(),
      requiresPinMigration: body['requiresPinMigration'] == true,
      error: body['error']?.toString() ?? fallbackError,
    );
  }

  static Future<AdminLoginResult> loginWithPin(
    String pin, {
    String deviceId = 'luna-client',
  }) async {
    if (!hasConfiguredGateway) {
      return const AdminLoginResult(
        ok: false,
        error: 'Central admin service is unavailable in this build.',
      );
    }
    if (!isValidSixDigitAdminPin(pin)) {
      return const AdminLoginResult(ok: false, error: 'Enter the 6-digit admin PIN.');
    }
    try {
      final res = await _send(
        'POST',
        '/admin/login',
        jsonBody: {'pin': pin, 'deviceId': deviceId},
      );
      return _parseAuthResponse(res, fallbackError: 'Incorrect PIN.');
    } catch (_) {
      return const AdminLoginResult(
        ok: false,
        error: 'Unable to verify PIN while offline.',
      );
    }
  }

  /// Verifies the legacy v1.2.24 beta password once before setting the new 6-digit PIN.
  static Future<AdminLoginResult> loginWithPassword(
    String password, {
    String deviceId = 'luna-client',
  }) async {
    if (!hasConfiguredGateway) {
      return const AdminLoginResult(
        ok: false,
        error: 'Central admin service is unavailable in this build.',
      );
    }
    if (password.isEmpty) {
      return const AdminLoginResult(ok: false, error: 'Enter your current shared password.');
    }
    try {
      final res = await _send(
        'POST',
        '/admin/login',
        jsonBody: {'password': password, 'deviceId': deviceId},
      );
      return _parseAuthResponse(res, fallbackError: 'Incorrect shared password.');
    } catch (_) {
      return const AdminLoginResult(
        ok: false,
        error: 'Unable to verify password while offline.',
      );
    }
  }

  /// One-time atomic shared 6-digit PIN setup before public rollout.
  static Future<AdminLoginResult> setupInitialPin(String pin) async {
    if (!hasConfiguredGateway) {
      return const AdminLoginResult(
        ok: false,
        error: 'Central admin service is unavailable in this build.',
      );
    }
    if (!isValidSixDigitAdminPin(pin)) {
      return const AdminLoginResult(
        ok: false,
        error: 'Shared admin PIN must be 6 digits.',
      );
    }
    try {
      final res = await _send(
        'POST',
        '/admin/setup-pin',
        jsonBody: {'pin': pin},
      );
      return _parseAuthResponse(res, fallbackError: 'Setup failed (${res.statusCode}).');
    } catch (_) {
      return const AdminLoginResult(
        ok: false,
        error: 'Could not reach central admin service.',
      );
    }
  }

  /// Atomically migrates an existing v1.2.24 beta password to the shared 6-digit PIN.
  static Future<AdminLoginResult> migratePasswordToPin({
    required String currentPassword,
    required String newPin,
    String deviceId = 'luna-client',
  }) async {
    if (!hasConfiguredGateway) {
      return const AdminLoginResult(
        ok: false,
        error: 'Central admin service is unavailable in this build.',
      );
    }
    if (currentPassword.isEmpty) {
      return const AdminLoginResult(
        ok: false,
        error: 'Enter your current shared password first.',
      );
    }
    if (!isValidSixDigitAdminPin(newPin)) {
      return const AdminLoginResult(
        ok: false,
        error: 'New admin PIN must be exactly 6 digits.',
      );
    }
    try {
      final res = await _send(
        'POST',
        '/admin/migrate-to-pin',
        jsonBody: {
          'currentPassword': currentPassword,
          'newPin': newPin,
          'deviceId': deviceId,
        },
      );
      return _parseAuthResponse(
        res,
        fallbackError: 'PIN migration failed (${res.statusCode}).',
      );
    } catch (_) {
      return const AdminLoginResult(
        ok: false,
        error: 'Unable to migrate to PIN while offline.',
      );
    }
  }

  /// Rotates the shared 6-digit PIN from any unlocked device, revoking all other sessions.
  static Future<AdminLoginResult> changeSharedPin({
    required String currentPin,
    required String newPin,
  }) async {
    if (!hasConfiguredGateway) {
      return const AdminLoginResult(
        ok: false,
        error: 'Central admin service is not configured on this build.',
      );
    }
    if (!isUnlocked) {
      return const AdminLoginResult(
        ok: false,
        error: 'Unlock Admin first before changing the PIN.',
      );
    }
    if (!isValidSixDigitAdminPin(currentPin) || !isValidSixDigitAdminPin(newPin)) {
      return const AdminLoginResult(
        ok: false,
        error: 'Both current and new PINs must be 6 digits.',
      );
    }
    if (currentPin == newPin) {
      return const AdminLoginResult(
        ok: false,
        error: 'New PIN must differ from current PIN.',
      );
    }
    try {
      final res = await _send(
        'POST',
        '/admin/change-pin',
        headers: _requireAdminHeaders(),
        jsonBody: {
          'currentPin': currentPin,
          'newPin': newPin,
        },
      );
      final parsed = _parseAuthResponse(
        res,
        fallbackError: 'PIN update failed (${res.statusCode}).',
      );
      if (res.statusCode == 401 && _activeSession != null && !parsed.ok) {
        // Keep session only if merely currentPin failed; gateway returns 401 only when session rejected OR currentPin wrong.
        // Leave caller unlocked unless token rejected cleanly in message.
      }
      return parsed;
    } catch (_) {
      return const AdminLoginResult(
        ok: false,
        error: 'Could not reach central admin service.',
      );
    }
  }

  static Future<List<Map<String, dynamic>>?> fetchPublicVersions() async {
    if (!hasConfiguredGateway) return null;
    final res = await _send('GET', '/versions');
    if (res.statusCode != 200) {
      throw StateError('Failed to fetch versions: HTTP ${res.statusCode}');
    }
    final data = jsonDecode(res.body) as Map<String, dynamic>;
    final rawList = (data['versions'] as List? ?? const []);
    return rawList.cast<Map<String, dynamic>>();
  }

  static Map<String, String> _requireAdminHeaders() {
    final tok = activeToken;
    if (tok == null) {
      throw StateError('Admin session is locked or expired');
    }
    return {'X-Luna-Admin-Token': tok};
  }

  static void _handleAuthFailure(int statusCode) {
    if (statusCode == 401 || statusCode == 403) {
      _activeSession = null;
    }
  }

  static Future<http.Response> publishVersion({
    required String version,
    required String notes,
    required String url,
    String? id,
  }) async {
    final res = await _send(
      'POST',
      '/admin/versions',
      headers: _requireAdminHeaders(),
      jsonBody: {
        if (id != null && id.isNotEmpty) 'id': id,
        'version': version,
        'notes': notes,
        'url': url,
      },
    );
    _handleAuthFailure(res.statusCode);
    return res;
  }

  static Future<http.Response> editVersion({
    required String id,
    required String version,
    required String notes,
    required String url,
  }) async {
    final res = await _send(
      'PUT',
      '/admin/versions/$id',
      headers: _requireAdminHeaders(),
      jsonBody: {
        'version': version,
        'notes': notes,
        'url': url,
      },
    );
    _handleAuthFailure(res.statusCode);
    return res;
  }

  static Future<http.Response> deleteVersion(String id) async {
    final res = await _send(
      'DELETE',
      '/admin/versions/$id',
      headers: _requireAdminHeaders(),
    );
    _handleAuthFailure(res.statusCode);
    return res;
  }

  static Future<TelemetryFetchResult> fetchTelemetryResult() async {
    if (!hasConfiguredGateway) {
      return const TelemetryFetchResult(
        reachable: false,
        error: 'Central admin service is not configured on this build.',
      );
    }
    try {
      final res = await _send(
        'GET',
        '/admin/telemetry',
        headers: _requireAdminHeaders(),
      );
      _handleAuthFailure(res.statusCode);
      if (res.statusCode == 401 || res.statusCode == 403) {
        return const TelemetryFetchResult(
          reachable: false,
          authExpired: true,
          error: 'Admin session expired. Unlock again to view usage.',
        );
      }
      if (res.statusCode != 200) {
        return TelemetryFetchResult(
          reachable: false,
          error: 'Unable to load usage metrics (HTTP ${res.statusCode}).',
        );
      }
      final data = jsonDecode(res.body) as Map<String, dynamic>;
      final rawEvents = data['events'];
      return TelemetryFetchResult(
        reachable: true,
        events: rawEvents is Map ? Map<String, dynamic>.from(rawEvents) : const {},
      );
    } catch (_) {
      return const TelemetryFetchResult(
        reachable: false,
        error: 'Unable to load usage metrics right now.',
      );
    }
  }

  static Future<Map<String, dynamic>?> fetchTelemetryEvents() async {
    final result = await fetchTelemetryResult();
    return result.reachable ? result.events : null;
  }

  static Future<AiConfigStatusResult> fetchAiConfigStatusResult() async {
    if (!hasConfiguredGateway) {
      return const AiConfigStatusResult(
        reachable: false,
        error: 'Central admin service is not configured.',
      );
    }
    try {
      final res = await _send(
        'GET',
        '/admin/config/ai',
        headers: _requireAdminHeaders(),
      );
      _handleAuthFailure(res.statusCode);
      if (res.statusCode == 401 || res.statusCode == 403) {
        return const AiConfigStatusResult(
          reachable: false,
          authExpired: true,
          error: 'Admin session expired.',
        );
      }
      if (res.statusCode != 200) {
        return AiConfigStatusResult(
          reachable: false,
          error: 'Unable to check server key (HTTP ${res.statusCode}).',
        );
      }
      final data = jsonDecode(res.body) as Map<String, dynamic>;
      return AiConfigStatusResult(
        reachable: true,
        hasApiKey: data['hasApiKey'] == true,
        maskedKey: data['maskedKey']?.toString() ?? '',
      );
    } catch (_) {
      return const AiConfigStatusResult(
        reachable: false,
        error: 'Unable to check server key while offline.',
      );
    }
  }

  static Future<({bool hasApiKey, String maskedKey})?> fetchAiConfigStatus() async {
    final result = await fetchAiConfigStatusResult();
    if (!result.reachable) return null;
    return (
      hasApiKey: result.hasApiKey,
      maskedKey: result.maskedKey,
    );
  }

  static Future<AiKeySaveResult> updateAiApiKeyDetailed(String apiKey) async {
    final clean = apiKey.trim();
    if (clean.length < 10 || RegExp(r'\s').hasMatch(clean)) {
      return const AiKeySaveResult(
        ok: false,
        error: 'Enter a valid API key without spaces or line breaks.',
      );
    }
    try {
      final res = await _send(
        'PUT',
        '/admin/config/ai',
        headers: _requireAdminHeaders(),
        jsonBody: {'deepseekApiKey': clean},
      );
      _handleAuthFailure(res.statusCode);
      if (res.statusCode == 401 || res.statusCode == 403) {
        return const AiKeySaveResult(
          ok: false,
          authExpired: true,
          error: 'Admin session expired. Unlock again to save key.',
        );
      }
      if (res.statusCode == 200) {
        String masked = '';
        try {
          final parsed = jsonDecode(res.body);
          if (parsed is Map) masked = parsed['maskedKey']?.toString() ?? '';
        } catch (_) {}
        return AiKeySaveResult(ok: true, maskedKey: masked);
      }
      return AiKeySaveResult(
        ok: false,
        error: 'Failed to update server AI key (HTTP ${res.statusCode}).',
      );
    } catch (_) {
      return const AiKeySaveResult(
        ok: false,
        error: 'Could not reach server to update AI key.',
      );
    }
  }

  static Future<bool> updateAiApiKey(String apiKey) async {
    final res = await updateAiApiKeyDetailed(apiKey);
    return res.ok;
  }
}
