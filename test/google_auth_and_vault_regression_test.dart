// ignore_for_file: depend_on_referenced_packages

import 'dart:convert';
import 'dart:io';

import 'package:firebase_auth_platform_interface/firebase_auth_platform_interface.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/test.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:google_sign_in_platform_interface/google_sign_in_platform_interface.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:luna_app/core/constants/phase_constants.dart';
import 'package:luna_app/core/models/period_entry.dart';
import 'package:luna_app/core/models/user_profile.dart';
import 'package:luna_app/core/services/cloud_ground_truth_service.dart';
import 'package:luna_app/core/services/google_auth_bridge.dart';
import 'package:luna_app/core/services/google_vault_service.dart';
import 'package:luna_app/core/services/storage_service.dart';
import 'package:luna_app/core/services/vault_merge_planner.dart';
import 'package:luna_app/features/settings/settings_screen.dart';
import 'package:luna_app/features/vault/vault_sheets.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _LunaFirebaseCoreMock implements TestFirebaseCoreHostApi {
  @override
  Future<CoreInitializeResponse> initializeApp(
    String appName,
    CoreFirebaseOptions initializeAppRequest,
  ) async {
    return CoreInitializeResponse(
      name: appName,
      options: CoreFirebaseOptions(
        apiKey: 'AIzaTestKey',
        projectId: 'luna-8ce40',
        appId: '1:454284238507:android:8ce9c7f7a8ffcb6503e1ee',
        messagingSenderId: '454284238507',
      ),
      pluginConstants: const {},
    );
  }

  @override
  Future<List<CoreInitializeResponse>> initializeCore() async {
    return [
      CoreInitializeResponse(
        name: defaultFirebaseAppName,
        options: CoreFirebaseOptions(
          apiKey: 'AIzaTestKey',
          projectId: 'luna-8ce40',
          appId: '1:454284238507:android:8ce9c7f7a8ffcb6503e1ee',
          messagingSenderId: '454284238507',
        ),
        pluginConstants: const {},
      ),
    ];
  }

  @override
  Future<CoreFirebaseOptions> optionsFromResource() async {
    return CoreFirebaseOptions(
      apiKey: 'AIzaTestKey',
      projectId: 'luna-8ce40',
      appId: '1:454284238507:android:8ce9c7f7a8ffcb6503e1ee',
      messagingSenderId: '454284238507',
    );
  }
}

class _FakeMultiFactorPlatform extends MultiFactorPlatform {
  _FakeMultiFactorPlatform(super.auth);
}

class _FakeUserPlatform extends UserPlatform {
  final String _token;

  _FakeUserPlatform(
    FirebaseAuthPlatform auth, {
    required String uid,
    required String email,
    required String displayName,
    required String token,
  })  : _token = token,
        super(
          auth,
          _FakeMultiFactorPlatform(auth),
          InternalUserDetails(
            userInfo: InternalUserInfo(
              uid: uid,
              email: email,
              displayName: displayName,
              isAnonymous: false,
              isEmailVerified: true,
              providerId: 'google.com',
            ),
            providerData: const [],
          ),
        );

  @override
  Future<String?> getIdToken(bool forceRefresh) async => _token;
}

class _FakeUserCredentialPlatform extends UserCredentialPlatform {
  _FakeUserCredentialPlatform({
    required super.auth,
    required super.user,
  });
}

class _FakeFirebaseAuthPlatform extends FirebaseAuthPlatform {
  _FakeFirebaseAuthPlatform();

  UserPlatform? _currentUser;
  Object? credentialSignInError;
  Object? providerSignInError;
  _FakeUserPlatform Function()? nextCredentialUserBuilder;
  _FakeUserPlatform Function()? nextProviderUserBuilder;
  int signInWithCredentialCalls = 0;
  int signInWithProviderCalls = 0;
  int signOutCalls = 0;
  AuthProvider? lastProvider;
  Map<dynamic, dynamic> lastProviderParameters = const {};

  void resetState() {
    _currentUser = null;
    credentialSignInError = null;
    providerSignInError = null;
    nextCredentialUserBuilder = null;
    nextProviderUserBuilder = null;
    signInWithCredentialCalls = 0;
    signInWithProviderCalls = 0;
    signOutCalls = 0;
    lastProvider = null;
    lastProviderParameters = const {};
  }

  @override
  FirebaseAuthPlatform delegateFor({required FirebaseApp app}) => this;

  @override
  FirebaseAuthPlatform setInitialValues({
    InternalUserDetails? currentUser,
    String? languageCode,
  }) =>
      this;

  @override
  UserPlatform? get currentUser => _currentUser;

  @override
  set currentUser(UserPlatform? userPlatform) => _currentUser = userPlatform;

  @override
  Future<UserCredentialPlatform> signInWithCredential(
    AuthCredential credential,
  ) async {
    signInWithCredentialCalls++;
    if (credentialSignInError != null) {
      throw credentialSignInError!;
    }
    final user = nextCredentialUserBuilder?.call() ??
        _FakeUserPlatform(
          this,
          uid: 'uid-cred-user',
          email: 'cred@gmail.com',
          displayName: 'CredUser',
          token: 'tok-cred-user',
        );
    _currentUser = user;
    return _FakeUserCredentialPlatform(auth: this, user: user);
  }

  @override
  Future<UserCredentialPlatform> signInWithProvider(
    AuthProvider provider,
  ) async {
    signInWithProviderCalls++;
    lastProvider = provider;
    if (provider is GoogleAuthProvider) {
      lastProviderParameters = Map<dynamic, dynamic>.from(provider.parameters);
    } else {
      lastProviderParameters = const {};
    }
    if (providerSignInError != null) {
      throw providerSignInError!;
    }
    final user = nextProviderUserBuilder?.call() ??
        _FakeUserPlatform(
          this,
          uid: 'uid-a11-provider',
          email: 'maya@gmail.com',
          displayName: 'Maya',
          token: 'tok-a11-provider',
        );
    _currentUser = user;
    return _FakeUserCredentialPlatform(auth: this, user: user);
  }

  @override
  Future<void> signOut() async {
    signOutCalls++;
    _currentUser = null;
  }
}

class _FakeGoogleSignInPlatform extends GoogleSignInPlatform {
  InitParameters? lastInitParams;
  Object? initError;
  Object? authenticateError;
  Object? signOutError;
  AuthenticationResults? authenticateResult;
  int initCalls = 0;
  int authenticateCalls = 0;
  int signOutCalls = 0;

  @override
  Future<void> init(InitParameters params) async {
    initCalls++;
    lastInitParams = params;
    if (initError != null) {
      throw initError!;
    }
  }

  @override
  Future<AuthenticationResults?>? attemptLightweightAuthentication(
    AttemptLightweightAuthenticationParameters params,
  ) =>
      null;

  @override
  bool supportsAuthenticate() => true;

  @override
  bool authorizationRequiresUserInteraction() => false;

  @override
  Future<AuthenticationResults> authenticate(
    AuthenticateParameters params,
  ) async {
    authenticateCalls++;
    if (authenticateError != null) {
      throw authenticateError!;
    }
    return authenticateResult ??
        const AuthenticationResults(
          user: GoogleSignInUserData(
            email: 'native@gmail.com',
            id: 'google-native-1',
            displayName: 'Native',
          ),
          authenticationTokens: AuthenticationTokenData(
            idToken: 'google-id-token-1',
          ),
        );
  }

  @override
  Future<ClientAuthorizationTokenData?> clientAuthorizationTokensForScopes(
    ClientAuthorizationTokensForScopesParameters params,
  ) async =>
      null;

  @override
  Future<ServerAuthorizationTokenData?> serverAuthorizationTokensForScopes(
    ServerAuthorizationTokensForScopesParameters params,
  ) async =>
      null;

  @override
  Future<void> signOut(SignOutParams params) async {
    signOutCalls++;
    if (signOutError != null) {
      throw signOutError!;
    }
  }

  @override
  Future<void> disconnect(DisconnectParams params) async {}
}

void _installOfflineFonts() {
  GoogleFonts.config.allowRuntimeFetching = false;
  const fontFiles = <String>[
    'google_fonts/CormorantGaramond-Light.ttf',
    'google_fonts/CormorantGaramond-Regular.ttf',
    'google_fonts/CormorantGaramond-Medium.ttf',
    'google_fonts/CormorantGaramond-SemiBold.ttf',
    'google_fonts/CormorantGaramond-Bold.ttf',
    'google_fonts/CormorantGaramond-ExtraBold.ttf',
    'google_fonts/CormorantGaramond-Italic.ttf',
    'google_fonts/CormorantGaramond-BoldItalic.ttf',
    'google_fonts/CormorantGaramond-SemiBoldItalic.ttf',
    'google_fonts/DMSans-Regular.ttf',
    'google_fonts/DMSans-Medium.ttf',
    'google_fonts/DMSans-SemiBold.ttf',
    'google_fonts/DMSans-Bold.ttf',
    'google_fonts/DMSans-ExtraBold.ttf',
    'google_fonts/DMSans-Italic.ttf',
    'google_fonts/DMSans-BoldItalic.ttf',
  ];
  final manifest = <Object?, Object?>{
    for (final path in fontFiles)
      path: <Map<Object?, Object?>>[
        <Object?, Object?>{'asset': path},
      ],
  };
  final encodedManifest = const StandardMessageCodec().encodeMessage(manifest)!;
  final stubFontBytes = ByteData.sublistView(Uint8List(16));

  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMessageHandler('flutter/assets', (ByteData? message) async {
    if (message == null) return null;
    final key = utf8.decode(
      message.buffer.asUint8List(message.offsetInBytes, message.lengthInBytes),
    );
    if (key == 'AssetManifest.bin') return encodedManifest;
    if (key.startsWith('google_fonts/')) return stubFontBytes;
    return null;
  });
}

Future<void> _settle(WidgetTester tester, {int steps = 16}) async {
  for (var i = 0; i < steps; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 25)),
    );
    await tester.pump(const Duration(milliseconds: 30));
  }
  await tester.pump(const Duration(milliseconds: 400));
}

Widget _wrapWithRouter(Widget child) {
  final router = GoRouter(
    initialLocation: '/target',
    routes: [
      GoRoute(path: '/target', builder: (_, __) => child),
      GoRoute(
        path: '/home',
        builder: (_, __) =>
            const Scaffold(body: Center(child: Text('HOME_ROUTE'))),
      ),
      GoRoute(
        path: '/onboarding',
        builder: (_, __) =>
            const Scaffold(body: Center(child: Text('ONBOARDING_ROUTE'))),
      ),
    ],
  );
  return ProviderScope(child: MaterialApp.router(routerConfig: router));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late _FakeFirebaseAuthPlatform fakeAuthPlatform;
  late _FakeGoogleSignInPlatform fakeGoogleSignIn;

  setUpAll(() async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    _installOfflineFonts();

    setupFirebaseCoreMocks();
    TestFirebaseCoreHostApi.setUp(_LunaFirebaseCoreMock());
    fakeAuthPlatform = _FakeFirebaseAuthPlatform();
    FirebaseAuthPlatform.instance = fakeAuthPlatform;
  });

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('luna-google-auth-');
    await databaseFactory.setDatabasesPath(tempDir.path);
    SharedPreferences.setMockInitialValues({});
    await StorageService.init();
    CloudGroundTruthService.resetQueueForTest();
    GoogleVaultService.resetForTest();
    GoogleAuthBridge.resetForTest();

    fakeAuthPlatform.resetState();
    fakeGoogleSignIn = _FakeGoogleSignInPlatform();
    GoogleSignInPlatform.instance = fakeGoogleSignIn;
  });

  tearDown(() async {
    await CloudGroundTruthService.finishPendingUploads();
    GoogleVaultService.resetForTest();
    GoogleAuthBridge.resetForTest();
    await StorageService.closeForTest();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('Issue 3: GoogleAuthBridge initialization, Android 11 fallback, & diagnostics', () {
    test(
      'ensureInitialized keeps Firebase ready if GoogleSignIn init throws, then passes explicit serverClientId for luna-8ce40',
      () async {
        fakeGoogleSignIn.initError = const GoogleSignInException(
          code: GoogleSignInExceptionCode.providerConfigurationError,
          description: 'GoogleSignIn init failed on device',
        );
        final okWithInitFail = await GoogleAuthBridge.ensureInitialized();
        expect(okWithInitFail, isTrue);
        expect(GoogleAuthBridge.isFirebaseReady, isTrue);

        // Even while GoogleSignIn.init failed, signInInteractive proceeds via Firebase provider fallback.
        final fallbackWhileUninit = await GoogleAuthBridge.signInInteractive();
        expect(fallbackWhileUninit.isSuccess, isTrue);
        expect(fallbackWhileUninit.session?.uid, 'uid-a11-provider');
        expect(fakeGoogleSignIn.authenticateCalls, 0);
        expect(fakeAuthPlatform.signInWithProviderCalls, 1);

        fakeGoogleSignIn.initError = null;
        final ok = await GoogleAuthBridge.ensureInitialized();
        expect(ok, isTrue);
        expect(GoogleAuthBridge.isFirebaseReady, isTrue);
        expect(
          fakeGoogleSignIn.lastInitParams?.serverClientId,
          '454284238507-3lfp916qiebb5abirf32atrrh616ot60.apps.googleusercontent.com',
        );
      },
    );

    test(
      'Android 11 outdated Play Services (providerConfigurationError) falls back to Firebase signInWithProvider and syncs Vault with ?auth= token',
      () async {
        fakeGoogleSignIn.authenticateError = const GoogleSignInException(
          code: GoogleSignInExceptionCode.providerConfigurationError,
          description:
              'getCredentialAsync no provider dependencies found - please ensure the desired provider dependencies are added',
        );

        final res = await GoogleAuthBridge.signInInteractive();
        expect(res.isSuccess, isTrue);
        expect(res.needsConfiguration, isFalse);
        expect(res.session?.uid, 'uid-a11-provider');
        expect(res.session?.email, 'maya@gmail.com');
        expect(await res.session?.getIdToken(), 'tok-a11-provider');
        expect(fakeAuthPlatform.signInWithProviderCalls, 1);
        expect(fakeAuthPlatform.lastProvider?.providerId, 'google.com');
        expect(fakeAuthPlatform.lastProviderParameters['prompt'], 'select_account');

        await StorageService.saveProfile(
          UserProfile(
            id: 'u-maya',
            name: 'Maya',
            averageCycleLength: 28,
            averagePeriodLength: 5,
            createdAt: DateTime(2026, 1, 1),
          ),
        );
        await StorageService.savePeriodEntry(
          PeriodEntry(id: 'p-1', startDate: DateTime(2026, 3, 1)),
          markStart: true,
        );

        String? observedAuthParam;
        await http.runWithClient(() async {
          final prep = await GoogleVaultService.connectAndPrepare(res.session!);
          expect(prep.disposition, GoogleConnectDisposition.backedUpNewVault);
          final active = await GoogleAuthBridge.sessionForActiveVaultAsync();
          expect(active?.uid, 'uid-a11-provider');
          expect(await active?.getIdToken(), 'tok-a11-provider');
        }, () => MockClient((req) async {
              observedAuthParam = req.url.queryParameters['auth'];
              if (req.method == 'GET') {
                return http.Response('null', 404, headers: {'etag': 'null_etag'});
              }
              if (req.method == 'PUT') {
                return http.Response(req.body, 200, headers: {'etag': 'etag-1'});
              }
              return http.Response('err', 400);
            }));

        expect(observedAuthParam, 'tok-a11-provider');
      },
    );

    test(
      'NoCredentialException (0 OS Google accounts) falls back to signInWithProvider cleanly',
      () async {
        fakeGoogleSignIn.authenticateError = const GoogleSignInException(
          code: GoogleSignInExceptionCode.unknownError,
          description: 'No credential available: Cannot find a matching credential.',
        );

        final res = await GoogleAuthBridge.signInInteractive();
        expect(res.isSuccess, isTrue);
        expect(fakeAuthPlatform.signInWithProviderCalls, 1);
        expect(res.session?.uid, 'uid-a11-provider');
      },
    );

    test(
      'Explicit user cancel or interrupt on native account chooser NEVER triggers browser signInWithProvider fallback',
      () async {
        fakeGoogleSignIn.authenticateError = const GoogleSignInException(
          code: GoogleSignInExceptionCode.canceled,
          description: 'User canceled the credential selector',
        );
        final cancelled = await GoogleAuthBridge.signInInteractive();
        expect(cancelled.wasCancelled, isTrue);
        expect(cancelled.isSuccess, isFalse);
        expect(fakeAuthPlatform.signInWithProviderCalls, 0);

        fakeGoogleSignIn.authenticateError = const GoogleSignInException(
          code: GoogleSignInExceptionCode.interrupted,
          description: 'Interrupted',
        );
        final interrupted = await GoogleAuthBridge.signInInteractive();
        expect(interrupted.wasCancelled, isTrue);
        expect(fakeAuthPlatform.signInWithProviderCalls, 0);
      },
    );

    test(
      'Cancelling Firebase browser OAuth fallback (web-context-canceled) returns cancelled cleanly',
      () async {
        fakeGoogleSignIn.authenticateError = const GoogleSignInException(
          code: GoogleSignInExceptionCode.providerConfigurationError,
          description: 'getCredentialAsync no provider dependencies found',
        );
        fakeAuthPlatform.providerSignInError = FirebaseAuthException(
          code: 'web-context-canceled',
          message: 'The interaction was canceled by the user.',
        );

        final res = await GoogleAuthBridge.signInInteractive();
        expect(res.wasCancelled, isTrue);
        expect(res.isSuccess, isFalse);
        expect(res.errorMessage, isNull);
      },
    );

    test(
      'Diagnoses outdated Play Services vs Firebase Console error vs clientConfigurationError accurately',
      () async {
        // Outdated GMS & fallback API unavailable -> must NOT falsely claim google-services.json incomplete
        fakeGoogleSignIn.authenticateError = const GoogleSignInException(
          code: GoogleSignInExceptionCode.providerConfigurationError,
          description:
              'getCredentialAsync no provider dependencies found - please ensure the desired provider dependencies are added',
        );
        fakeAuthPlatform.providerSignInError = FirebaseAuthException(
          code: 'api-not-available',
          message: 'The requested API is not available.',
        );

        final gmsFail = await GoogleAuthBridge.signInInteractive();
        expect(gmsFail.isSuccess, isFalse);
        expect(gmsFail.needsConfiguration, isFalse);
        expect(gmsFail.errorMessage, isNotNull);
        expect(gmsFail.errorMessage!, contains('Google Play Services'));
        expect(
          gmsFail.errorMessage!,
          isNot(contains('Google Sign-In configuration is incomplete')),
        );

        // Outdated GMS & Firebase Console lacks SHA-1 / Google provider
        fakeAuthPlatform.providerSignInError = FirebaseAuthException(
          code: 'app-not-authorized',
          message: 'App is not authorized to use Firebase Authentication.',
        );
        final firebaseConfigFail = await GoogleAuthBridge.signInInteractive();
        expect(firebaseConfigFail.isSuccess, isFalse);
        expect(firebaseConfigFail.needsConfiguration, isTrue);
        expect(firebaseConfigFail.errorMessage!, contains('app-not-authorized'));

        // Missing serverClientId -> genuine clientConfigurationError, zero fallback
        fakeAuthPlatform.resetState();
        fakeGoogleSignIn.authenticateError = const GoogleSignInException(
          code: GoogleSignInExceptionCode.clientConfigurationError,
          description: 'serverClientId must be provided on Android',
        );
        final clientConfigFail = await GoogleAuthBridge.signInInteractive();
        expect(clientConfigFail.isSuccess, isFalse);
        expect(clientConfigFail.needsConfiguration, isTrue);
        expect(clientConfigFail.errorMessage!, contains('serverClientId'));
        expect(fakeAuthPlatform.signInWithProviderCalls, 0);
      },
    );

    test(
      'signOutAuth cleans up both GoogleSignIn and FirebaseAuth even if GoogleSignIn.signOut throws',
      () async {
        fakeGoogleSignIn.authenticateError = const GoogleSignInException(
          code: GoogleSignInExceptionCode.providerConfigurationError,
          description: 'no provider dependencies found',
        );
        final signIn = await GoogleAuthBridge.signInInteractive();
        expect(signIn.isSuccess, isTrue);
        expect(GoogleAuthBridge.currentSignedInSession()?.uid, 'uid-a11-provider');

        fakeGoogleSignIn.signOutError = const GoogleSignInException(
          code: GoogleSignInExceptionCode.providerConfigurationError,
          description: 'clearCredentialStateAsync no provider dependencies found',
        );
        await GoogleAuthBridge.signOutAuth();
        expect(fakeGoogleSignIn.signOutCalls, greaterThanOrEqualTo(1));
        expect(fakeAuthPlatform.signOutCalls, 1);
        expect(GoogleAuthBridge.currentSignedInSession(), isNull);
      },
    );
  });

  group('Widget End-to-End Without signInOverride', () {
    testWidgets(
      'Settings Connect Google Account succeeds via Android 11 fallback without incomplete-config SnackBar',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(390, 844));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.runAsync(() async {
          await StorageService.setOnboardingComplete();
          await StorageService.saveProfile(
            UserProfile(
              id: 'maya-local',
              name: 'Maya',
              averageCycleLength: 28,
              averagePeriodLength: 5,
              createdAt: DateTime(2026, 1, 1),
            ),
          );
          await StorageService.savePeriodEntry(
            PeriodEntry(id: 'mp-1', startDate: DateTime(2026, 3, 1)),
            markStart: true,
          );
        });

        GoogleVaultService.registerRuntime(
          sessionProvider: GoogleAuthBridge.sessionForActiveVault,
          asyncSessionProvider: GoogleAuthBridge.sessionForActiveVaultAsync,
        );

        fakeGoogleSignIn.authenticateError = const GoogleSignInException(
          code: GoogleSignInExceptionCode.providerConfigurationError,
          description: 'getCredentialAsync no provider dependencies found',
        );

        final remoteServer = <String, dynamic>{};
        await http.runWithClient(() async {
          await tester.pumpWidget(_wrapWithRouter(const SettingsScreen()));
          await _settle(tester);

          await tester.scrollUntilVisible(
            find.text('Data & Privacy'),
            200,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.tap(find.text('Data & Privacy'));
          await _settle(tester);

          final connectBtn = find.text('Connect Google Account');
          await tester.ensureVisible(connectBtn);
          await tester.tap(connectBtn);
          await _settle(tester, steps: 24);

          expect(
            find.textContaining('Google Sign-In configuration is incomplete'),
            findsNothing,
          );
          expect(remoteServer.containsKey('uid-a11-provider'), isTrue);
          expect(StorageService.googleVaultEmail, 'maya@gmail.com');
          expect(
            GoogleVaultService.syncState.value.status,
            VaultSyncStatus.backedUp,
          );
          expect(tester.takeException(), isNull);
        }, () => MockClient((req) async {
              if (req.url.path.contains('/luna/v2/users/uid-a11-provider/vault')) {
                if (req.method == 'GET') {
                  final d = remoteServer['uid-a11-provider'];
                  return http.Response(
                    d == null ? 'null' : jsonEncode(d),
                    d == null ? 404 : 200,
                    headers: {'etag': 'etag-0'},
                  );
                }
                if (req.method == 'PUT') {
                  remoteServer['uid-a11-provider'] = jsonDecode(req.body);
                  return http.Response(req.body, 200, headers: {'etag': 'etag-1'});
                }
              }
              return http.Response('null', 404);
            }));
      },
    );

    testWidgets(
      'RestoreHistorySheet Continue with Google recovers history via real GoogleAuthBridge on Android 11 fallback',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(360, 740));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        fakeGoogleSignIn.authenticateError = const GoogleSignInException(
          code: GoogleSignInExceptionCode.providerConfigurationError,
          description: 'getCredentialAsync no provider dependencies found',
        );

        final snap = VaultSnapshotData(
          profile: UserProfile(
            id: 'kavya-1',
            name: 'Kavya',
            averageCycleLength: 29,
            averagePeriodLength: 5,
            lastPeriodStart: DateTime(2026, 2, 1),
            createdAt: DateTime(2026, 1, 1),
          ),
          periods: [PeriodEntry(id: 'kp-1', startDate: DateTime(2026, 2, 1))],
          logs: const [],
          memories: const [],
          unknownCycle: false,
          unknownPeriod: false,
          dietPreference: 'veg',
          onboardingComplete: true,
          chatSession: const [],
          syncMeta: const {},
          notifications: StorageService.getNotificationPreferencesMap(),
          refinement: StorageService.getRefinementPreferencesMap(),
        );
        final payload = snap.toVaultPayload(
          accountKey: 'uid-a11-provider',
          displayId: 'maya@gmail.com',
          timestampUtc: DateTime(2026, 2, 5),
        );

        var navigatedHome = false;
        await http.runWithClient(() async {
          await tester.pumpWidget(
            _wrapWithRouter(
              Builder(
                builder: (ctx) => Scaffold(
                  body: Center(
                    child: ElevatedButton(
                      onPressed: () {
                        showRestoreHistorySheet(
                          ctx,
                          colors: PhaseConstants.neutralColors,
                          onRestoredToHome: () => navigatedHome = true,
                        );
                      },
                      child: const Text('OPEN_RESTORE'),
                    ),
                  ),
                ),
              ),
            ),
          );
          await _settle(tester, steps: 4);

          await tester.tap(find.text('OPEN_RESTORE'));
          await _settle(tester, steps: 6);
          final continueBtn = find.text('Continue with Google');
          await tester.ensureVisible(continueBtn);
          await tester.tap(continueBtn);
          await _settle(tester, steps: 20);

          expect(find.text('Kavya'), findsOneWidget);
          expect(find.text('1 cycles'), findsOneWidget);

          final restoreBtn = find.text('Restore & Open Luna');
          await tester.ensureVisible(restoreBtn);
          await tester.tap(restoreBtn);
          await _settle(tester, steps: 16);

          expect(navigatedHome, isTrue);
          expect(StorageService.getProfile()?.name, 'Kavya');
          expect(tester.takeException(), isNull);
        }, () => MockClient((req) async {
              if (req.url.path.contains('/luna/v2/users/uid-a11-provider/vault') &&
                  req.method == 'GET') {
                return http.Response(jsonEncode(payload), 200);
              }
              return http.Response('null', 404);
            }));
      },
    );
  });

  group('Part 2 & Android Config Hardening Verification', () {
    test(
      'database.rules.json preserves Spark rules, UID isolation, DeepSeek config, and url/downloadUrl compatibility',
      () {
        final raw = File('database.rules.json').readAsStringSync();
        final decoded = jsonDecode(raw) as Map<String, dynamic>;
        final rules = decoded['rules'] as Map<String, dynamic>;
        final luna = rules['luna'] as Map<String, dynamic>;
        final versions = luna['versions'] as Map<String, dynamic>;
        final versionRule =
            (versions[r'$versionId'] as Map<String, dynamic>)['.validate']
                as String;

        expect(rules['.read'], isFalse);
        expect(rules['.write'], isFalse);
        expect(luna['.read'], isFalse);
        expect(luna['.write'], isFalse);
        expect(versionRule, contains("hasChild('version')"));
        expect(versionRule, contains("hasChild('url')"));
        expect(versionRule, contains("hasChild('downloadUrl')"));

        final v2Uid = ((luna['v2'] as Map<String, dynamic>)['users']
            as Map<String, dynamic>)[r'$uid'] as Map<String, dynamic>;
        expect(v2Uid['.read'], r'auth != null && auth.uid == $uid');
        expect(v2Uid['.write'], r'auth != null && auth.uid == $uid');

        final apiKey =
            (luna['config'] as Map<String, dynamic>)['apiKey'] as Map<String, dynamic>;
        expect(apiKey['.read'], isTrue);
        expect(apiKey['.write'], isFalse);
      },
    );

    test(
      'AndroidManifest.xml declares CustomTabsService visibility and proguard-rules.pro keeps CredentialManager, GoogleSignInPlugin, and GenericIdpActivity',
      () {
        final manifest =
            File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
        expect(
          manifest,
          contains('android.support.customtabs.action.CustomTabsService'),
        );

        final proguard = File('android/app/proguard-rules.pro').readAsStringSync();
        expect(proguard, contains('CredentialProviderPlayServicesImpl'));
        expect(proguard, contains('io.flutter.plugins.googlesignin'));
        expect(proguard, contains('GenericIdpActivity'));
      },
    );
  });
}
