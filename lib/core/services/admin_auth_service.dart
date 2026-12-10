import 'dart:convert';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:http/http.dart' as http;

class AdminServerStatus {
  final bool configured;
  final int passwordVersion;
  final bool reachable;
  final String? error;

  const AdminServerStatus({
    required this.configured,
    required this.passwordVersion,
    required this.reachable,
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
  final bool notConfigured;
  final String? error;
  final AdminSession? session;

  const AdminLoginResult({
    required this.ok,
    this.rateLimited = false,
    this.retryAfterSeconds,
    this.notConfigured = false,
    this.error,
    this.session,
  });
}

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
        passwordVersion: 0,
        reachable: false,
        error: 'Central admin service URL not configured on this build.',
      );
    }
    try {
      final res = await _send('GET', '/admin/status');
      if (res.statusCode == 200) {
        final data = jsonDecode(res.body) as Map<String, dynamic>;
        return AdminServerStatus(
          configured: data['configured'] == true,
          passwordVersion: (data['passwordVersion'] as num?)?.toInt() ?? 0,
          reachable: true,
        );
      }
      return AdminServerStatus(
        configured: false,
        passwordVersion: 0,
        reachable: false,
        error: 'Admin service returned HTTP ${res.statusCode}',
      );
    } catch (_) {
      return const AdminServerStatus(
        configured: false,
        passwordVersion: 0,
        reachable: false,
        error: 'Offline or unable to reach central admin service.',
      );
    }
  }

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
      return const AdminLoginResult(ok: false, error: 'Enter the admin password.');
    }
    try {
      final res = await _send(
        'POST',
        '/admin/login',
        jsonBody: {'password': password, 'deviceId': deviceId},
      );
      final body = res.body.isNotEmpty
          ? (jsonDecode(res.body) as Map<String, dynamic>)
          : const <String, dynamic>{};

      if (res.statusCode == 200) {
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
        return AdminLoginResult(ok: true, session: session);
      }
      if (res.statusCode == 429) {
        final retryAfter = (body['retryAfterSeconds'] as num?)?.toInt() ?? 60;
        return AdminLoginResult(
          ok: false,
          rateLimited: true,
          retryAfterSeconds: retryAfter,
          error: 'Too many attempts. Try again in ${retryAfter}s.',
        );
      }
      if (res.statusCode == 403) {
        return AdminLoginResult(
          ok: false,
          notConfigured: true,
          error: body['error']?.toString() ?? 'Owner must configure admin password first.',
        );
      }
      return AdminLoginResult(
        ok: false,
        error: body['error']?.toString() ?? 'Invalid admin password.',
      );
    } catch (_) {
      return const AdminLoginResult(
        ok: false,
        error: 'Unable to verify password while offline.',
      );
    }
  }

  /// One-time atomic shared password setup before public rollout.
  ///
  /// Requires no owner account or Google login; if two devices attempt setup
  /// simultaneously, strictly one wins (HTTP 201) and the second gets 409.
  static Future<AdminLoginResult> setupInitialPassword(String password) async {
    if (!hasConfiguredGateway) {
      return const AdminLoginResult(
        ok: false,
        error: 'Central admin service is unavailable in this build.',
      );
    }
    if (password.length < 8) {
      return const AdminLoginResult(
        ok: false,
        error: 'Admin password must be at least 8 characters.',
      );
    }
    try {
      final res = await _send(
        'POST',
        '/admin/setup',
        jsonBody: {'password': password},
      );
      final data = res.body.isNotEmpty
          ? (jsonDecode(res.body) as Map<String, dynamic>)
          : const <String, dynamic>{};
      if (res.statusCode == 200 || res.statusCode == 201) {
        final session = AdminSession(
          token: data['adminToken']?.toString() ?? '',
          expiresAt: DateTime.tryParse(data['expiresAt']?.toString() ?? '')?.toUtc() ??
              DateTime.now().toUtc().add(const Duration(minutes: 15)),
          passwordVersion: (data['passwordVersion'] as num?)?.toInt() ?? 1,
        );
        if (session.token.isEmpty) {
          return const AdminLoginResult(
            ok: false,
            error: 'Invalid server session response.',
          );
        }
        _activeSession = session;
        return AdminLoginResult(ok: true, session: session);
      }
      return AdminLoginResult(
        ok: false,
        error: data['error']?.toString() ?? 'Setup failed (${res.statusCode}).',
      );
    } catch (_) {
      return const AdminLoginResult(
        ok: false,
        error: 'Could not reach central admin service.',
      );
    }
  }

  /// Changes the shared admin password from any unlocked device.
  ///
  /// Requires both an active admin session AND verification of [currentPassword],
  /// immediately invalidating active sessions across all other devices.
  static Future<AdminLoginResult> changeSharedPassword({
    required String currentPassword,
    required String newPassword,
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
        error: 'Unlock Admin first before changing the password.',
      );
    }
    if (newPassword.length < 8) {
      return const AdminLoginResult(
        ok: false,
        error: 'New password must be at least 8 characters.',
      );
    }
    try {
      final res = await _send(
        'POST',
        '/admin/change-password',
        headers: _requireAdminHeaders(),
        jsonBody: {
          'currentPassword': currentPassword,
          'newPassword': newPassword,
        },
      );
      final data = res.body.isNotEmpty
          ? (jsonDecode(res.body) as Map<String, dynamic>)
          : const <String, dynamic>{};
      if (res.statusCode == 200 || res.statusCode == 201) {
        final session = AdminSession(
          token: data['adminToken']?.toString() ?? '',
          expiresAt: DateTime.tryParse(data['expiresAt']?.toString() ?? '')?.toUtc() ??
              DateTime.now().toUtc().add(const Duration(minutes: 15)),
          passwordVersion: (data['passwordVersion'] as num?)?.toInt() ?? 1,
        );
        _activeSession = session;
        return AdminLoginResult(ok: true, session: session);
      }
      if (res.statusCode == 403) {
        _handleAuthFailure(res.statusCode);
      }
      return AdminLoginResult(
        ok: false,
        error: data['error']?.toString() ?? 'Password update failed (${res.statusCode}).',
      );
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

  static Future<Map<String, dynamic>?> fetchTelemetryEvents() async {
    final res = await _send(
      'GET',
      '/admin/telemetry',
      headers: _requireAdminHeaders(),
    );
    _handleAuthFailure(res.statusCode);
    if (res.statusCode != 200) return null;
    final data = jsonDecode(res.body) as Map<String, dynamic>;
    return data['events'] as Map<String, dynamic>?;
  }

  static Future<({bool hasApiKey, String maskedKey})?> fetchAiConfigStatus() async {
    final res = await _send(
      'GET',
      '/admin/config/ai',
      headers: _requireAdminHeaders(),
    );
    _handleAuthFailure(res.statusCode);
    if (res.statusCode != 200) return null;
    final data = jsonDecode(res.body) as Map<String, dynamic>;
    return (
      hasApiKey: data['hasApiKey'] == true,
      maskedKey: data['maskedKey']?.toString() ?? '',
    );
  }

  static Future<bool> updateAiApiKey(String apiKey) async {
    final res = await _send(
      'PUT',
      '/admin/config/ai',
      headers: _requireAdminHeaders(),
      jsonBody: {'deepseekApiKey': apiKey},
    );
    _handleAuthFailure(res.statusCode);
    return res.statusCode == 200;
  }
}
