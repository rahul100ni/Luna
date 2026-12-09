import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart' show PlatformException;
import 'package:google_sign_in/google_sign_in.dart';
import 'google_vault_service.dart';
import 'storage_service.dart';

class FirebaseVaultAuthSession implements VaultAuthSession {
  final User user;

  FirebaseVaultAuthSession(this.user);

  @override
  String get uid => user.uid;

  @override
  String? get email => user.email;

  @override
  String? get displayName => user.displayName;

  @override
  Future<String?> getIdToken({bool forceRefresh = false}) async {
    try {
      return await user.getIdToken(forceRefresh);
    } catch (_) {
      return null;
    }
  }
}

class GoogleSignInResult {
  final VaultAuthSession? session;
  final bool wasCancelled;
  final bool needsConfiguration;
  final String? errorMessage;

  const GoogleSignInResult._({
    this.session,
    this.wasCancelled = false,
    this.needsConfiguration = false,
    this.errorMessage,
  });

  bool get isSuccess => session != null;

  factory GoogleSignInResult.success(VaultAuthSession session) =>
      GoogleSignInResult._(session: session);

  factory GoogleSignInResult.cancelled() =>
      const GoogleSignInResult._(wasCancelled: true);

  factory GoogleSignInResult.unconfigured(String message) =>
      GoogleSignInResult._(needsConfiguration: true, errorMessage: message);

  factory GoogleSignInResult.failure(String message) =>
      GoogleSignInResult._(errorMessage: message);
}

/// Optional Google + Firebase Auth coordinator for Cloud Vault access.
///
/// Safe on builds without `google-services.json` and on devices without Google Play Services:
/// failures degrade gracefully without interrupting offline or guest functionality.
class GoogleAuthBridge {
  static const String _lunaProjectId = 'luna-8ce40';
  static const String _lunaWebClientId =
      '454284238507-3lfp916qiebb5abirf32atrrh616ot60.apps.googleusercontent.com';

  static bool _firebaseReady = false;
  static bool _googleSignInInitialized = false;
  static Future<bool>? _initInFlight;

  @visibleForTesting
  static Future<GoogleSignInResult> Function()? signInOverride;

  @visibleForTesting
  static VaultAuthSession? Function()? sessionOverride;

  @visibleForTesting
  static Future<void> Function()? signOutOverride;

  @visibleForTesting
  static void resetForTest() {
    signInOverride = null;
    sessionOverride = null;
    signOutOverride = null;
    _firebaseReady = false;
    _googleSignInInitialized = false;
    _initInFlight = null;
  }

  static bool get isFirebaseReady => _firebaseReady;

  static String? _resolveServerClientId() {
    try {
      final options = Firebase.app().options;
      if (options.projectId == _lunaProjectId) {
        return _lunaWebClientId;
      }
    } catch (_) {}
    return null;
  }

  /// Ensures Firebase Core is ready and initializes [GoogleSignIn] when available.
  ///
  /// Returns `true` as long as Firebase Core is ready so Firebase OAuth fallback
  /// remains available even if native Credential Manager initialization fails.
  static Future<bool> ensureInitialized() {
    if (_firebaseReady && _googleSignInInitialized) {
      return Future.value(true);
    }
    return _initInFlight ??= _initializeInternal();
  }

  static Future<bool> _initializeInternal() async {
    try {
      if (Firebase.apps.isEmpty) {
        await Firebase.initializeApp();
      }
      _firebaseReady = Firebase.apps.isNotEmpty;
      if (_firebaseReady && !_googleSignInInitialized) {
        try {
          await GoogleSignIn.instance.initialize(
            serverClientId: _resolveServerClientId(),
          );
          _googleSignInInitialized = true;
        } catch (_) {
          // Preserve _firebaseReady so signInWithProvider fallback remains usable.
          _googleSignInInitialized = false;
        }
      }
      return _firebaseReady;
    } catch (_) {
      _firebaseReady = Firebase.apps.isNotEmpty;
      return _firebaseReady;
    } finally {
      _initInFlight = null;
    }
  }

  /// Returns the signed-in session ONLY if it belongs to the currently active
  /// UID container, preventing cross-account uploads if containers were switched.
  static VaultAuthSession? sessionForActiveVault() {
    if (sessionOverride != null) {
      final mocked = sessionOverride!();
      if (mocked == null) return null;
      final expectedUid = StorageService.googleVaultUid;
      if (expectedUid != null && expectedUid != mocked.uid) return null;
      if (StorageService.activeScope != StorageService.uidScope(mocked.uid)) {
        return null;
      }
      return mocked;
    }
    if (!_firebaseReady || Firebase.apps.isEmpty) return null;
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return null;
    final expectedUid = StorageService.googleVaultUid;
    if (expectedUid != null && expectedUid != user.uid) return null;
    if (StorageService.activeScope != StorageService.uidScope(user.uid)) {
      return null;
    }
    return FirebaseVaultAuthSession(user);
  }

  /// Ensures background Firebase initialization has completed before resolving
  /// the active UID-bound Google Vault session.
  static Future<VaultAuthSession?> sessionForActiveVaultAsync() async {
    if (sessionOverride != null) return sessionForActiveVault();
    await ensureInitialized();
    return sessionForActiveVault();
  }

  static VaultAuthSession? currentSignedInSession() {
    if (sessionOverride != null) return sessionOverride!();
    if (!_firebaseReady || Firebase.apps.isEmpty) return null;
    final user = FirebaseAuth.instance.currentUser;
    return user == null ? null : FirebaseVaultAuthSession(user);
  }

  static Future<GoogleSignInResult> signInInteractive({
    bool promptAccountPicker = true,
  }) async {
    if (signInOverride != null) {
      return signInOverride!();
    }
    final ready = await ensureInitialized();
    if (!ready) {
      return GoogleSignInResult.unconfigured(
        'Google Sign-In is not configured for this build yet (Firebase initialization failed; check google-services.json and rebuild).',
      );
    }

    if (!_googleSignInInitialized) {
      return _signInWithFirebaseGoogleProvider(
        promptAccountPicker: promptAccountPicker,
      );
    }

    try {
      if (promptAccountPicker) {
        try {
          await GoogleSignIn.instance.signOut();
        } catch (_) {}
      }
      final googleUser = await GoogleSignIn.instance.authenticate();
      final idToken = googleUser.authentication.idToken;
      if (idToken == null || idToken.trim().isEmpty) {
        return GoogleSignInResult.failure(
          'Google could not issue a sign-in token. Check OAuth configuration and SHA fingerprints in Firebase Console.',
        );
      }

      final credential = GoogleAuthProvider.credential(idToken: idToken);
      final userCred =
          await FirebaseAuth.instance.signInWithCredential(credential);
      final firebaseUser = userCred.user;
      if (firebaseUser == null) {
        return GoogleSignInResult.failure('Sign-in did not complete. Please try again.');
      }
      return GoogleSignInResult.success(FirebaseVaultAuthSession(firebaseUser));
    } on GoogleSignInException catch (e) {
      if (e.code == GoogleSignInExceptionCode.canceled ||
          e.code == GoogleSignInExceptionCode.interrupted) {
        return GoogleSignInResult.cancelled();
      }
      if (e.code == GoogleSignInExceptionCode.clientConfigurationError) {
        return GoogleSignInResult.unconfigured(
          _formatClientConfigurationError(e.description),
        );
      }
      if (_shouldFallbackToWebOAuth(e)) {
        return _signInWithFirebaseGoogleProvider(
          promptAccountPicker: promptAccountPicker,
          nativeErrorDescription: e.description,
          nativeErrorCode: e.code,
        );
      }
      return GoogleSignInResult.failure(
        e.description ?? 'Could not sign in with Google right now.',
      );
    } on FirebaseAuthException catch (e) {
      return _mapFirebaseAuthError(e);
    } on PlatformException catch (e) {
      if (_isNativePlatformProviderUnavailable(e.code, e.message)) {
        return _signInWithFirebaseGoogleProvider(
          promptAccountPicker: promptAccountPicker,
          nativeErrorDescription: e.message ?? e.code,
        );
      }
      return GoogleSignInResult.failure(
        'Google Sign-In is currently unavailable on this device (${e.message ?? e.code}).',
      );
    } catch (e) {
      return GoogleSignInResult.failure(
        'Google Sign-In is currently unavailable on this device ($e).',
      );
    }
  }

  static bool _shouldFallbackToWebOAuth(GoogleSignInException e) {
    if (e.code == GoogleSignInExceptionCode.providerConfigurationError ||
        e.code == GoogleSignInExceptionCode.uiUnavailable) {
      return true;
    }
    if (e.code == GoogleSignInExceptionCode.unknownError) {
      final desc = (e.description ?? '').toLowerCase();
      // google_sign_in_android maps NoCredentialException to unknownError with
      // 'No credential available: ...' when 0 Google accounts exist on the OS.
      return desc.startsWith('no credential available') ||
          desc.contains('service_version_update_required') ||
          desc.contains('no provider dependencies') ||
          desc.contains('google play services');
    }
    return false;
  }

  static bool _isNativePlatformProviderUnavailable(
    String code,
    String? message,
  ) {
    final text = '${code.toLowerCase()} ${(message ?? '').toLowerCase()}';
    return text.contains('no provider dependencies') ||
        text.contains('service_version_update_required') ||
        text.contains('credential manager') ||
        text.contains('google play services');
  }

  static String _formatClientConfigurationError(String? description) {
    final detail = description?.trim();
    if (detail != null && detail.isNotEmpty) {
      return 'Google Sign-In client configuration error ($detail). Check google-services.json and Firebase SHA fingerprints.';
    }
    return 'Google Sign-In configuration is incomplete for this build (check Firebase SHA-1/SHA-256 and google-services.json).';
  }

  static Future<GoogleSignInResult> _signInWithFirebaseGoogleProvider({
    required bool promptAccountPicker,
    String? nativeErrorDescription,
    GoogleSignInExceptionCode? nativeErrorCode,
  }) async {
    try {
      final provider = GoogleAuthProvider();
      if (promptAccountPicker) {
        provider.setCustomParameters({'prompt': 'select_account'});
      }
      final userCred = await FirebaseAuth.instance.signInWithProvider(provider);
      final firebaseUser = userCred.user;
      if (firebaseUser == null) {
        return GoogleSignInResult.failure(
          'Sign-in did not complete. Please try again.',
        );
      }
      return GoogleSignInResult.success(FirebaseVaultAuthSession(firebaseUser));
    } on FirebaseAuthException catch (e) {
      return _mapFirebaseAuthError(
        e,
        nativeErrorDescription: nativeErrorDescription,
        nativeErrorCode: nativeErrorCode,
      );
    } catch (e) {
      final fallbackReason = e is PlatformException ? (e.message ?? e.code) : e.toString();
      return GoogleSignInResult.failure(
        _formatFallbackUnavailableMessage(
          fallbackReason: fallbackReason,
          nativeErrorDescription: nativeErrorDescription,
          nativeErrorCode: nativeErrorCode,
        ),
      );
    }
  }

  static GoogleSignInResult _mapFirebaseAuthError(
    FirebaseAuthException e, {
    String? nativeErrorDescription,
    GoogleSignInExceptionCode? nativeErrorCode,
  }) {
    final code = e.code.toLowerCase();
    if (code == 'web-context-canceled' ||
        code == 'canceled' ||
        code == 'cancelled' ||
        code == 'user-cancelled') {
      return GoogleSignInResult.cancelled();
    }
    if (code == 'operation-not-allowed' ||
        code == 'app-not-authorized' ||
        code == 'invalid-cert-hash' ||
        code == 'unauthorized-domain') {
      return GoogleSignInResult.unconfigured(
        'Google Sign-In is not enabled or authorized for this build in Firebase Console (${e.code}). Verify Google provider & SHA-1/SHA-256 fingerprints.',
      );
    }
    if (code == 'network-request-failed') {
      return GoogleSignInResult.failure(
        'Network error while connecting to Google. Check your internet connection and try again.',
      );
    }
    if (code == 'api-not-available' || code == 'unsupported-platform') {
      return GoogleSignInResult.failure(
        _formatFallbackUnavailableMessage(
          fallbackReason: e.message ?? e.code,
          nativeErrorDescription: nativeErrorDescription,
          nativeErrorCode: nativeErrorCode,
        ),
      );
    }
    return GoogleSignInResult.failure(
      e.message ?? 'Could not finish Google sign-in (${e.code}).',
    );
  }

  static String _formatFallbackUnavailableMessage({
    required String fallbackReason,
    String? nativeErrorDescription,
    GoogleSignInExceptionCode? nativeErrorCode,
  }) {
    final desc = (nativeErrorDescription ?? '').toLowerCase();
    final isCredentialProviderIssue =
        nativeErrorCode == GoogleSignInExceptionCode.providerConfigurationError ||
            desc.contains('no provider dependencies') ||
            desc.contains('credential manager') ||
            desc.contains('play services');
    if (isCredentialProviderIssue) {
      return 'Native Google Sign-In requires Google Play Services 23.08.15 or newer, and browser sign-in is unavailable ($fallbackReason). Update Google Play Services or install a browser to continue.';
    }
    return 'Google Sign-In is currently unavailable on this device ($fallbackReason). Local Luna features continue working normally.';
  }

  static Future<void> signOutAuth() async {
    if (signOutOverride != null) {
      await signOutOverride!();
      return;
    }
    try {
      if (_googleSignInInitialized) {
        await GoogleSignIn.instance.signOut();
      }
    } catch (_) {}
    try {
      if (_firebaseReady && Firebase.apps.isNotEmpty) {
        await FirebaseAuth.instance.signOut();
      }
    } catch (_) {}
  }
}
