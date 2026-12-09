import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:luna_app/core/models/log_entry.dart';
import 'package:luna_app/core/models/luna_memory_entry.dart';
import 'package:luna_app/core/models/period_entry.dart';
import 'package:luna_app/core/models/user_profile.dart';
import 'package:luna_app/core/services/admin_pin_service.dart';
import 'package:luna_app/core/services/cloud_ground_truth_service.dart';
import 'package:luna_app/core/services/cycle_engine.dart';
import 'package:luna_app/core/services/deepseek_service.dart';
import 'package:luna_app/core/services/google_auth_bridge.dart';
import 'package:luna_app/core/services/google_vault_service.dart';
import 'package:luna_app/core/services/portable_backup_service.dart';
import 'package:luna_app/core/services/storage_service.dart';
import 'package:luna_app/core/services/vault_merge_planner.dart';
import 'package:luna_app/features/calendar/calendar_screen.dart';
import 'package:luna_app/features/home/home_screen.dart';
import 'package:luna_app/features/insights/insights_screen.dart';
import 'package:luna_app/features/log/log_screen.dart';
import 'package:luna_app/features/luna_ai/luna_ai_screen.dart';
import 'package:luna_app/features/settings/luna_memories_screen.dart';
import 'package:luna_app/features/settings/settings_screen.dart';
import 'package:luna_app/features/splash/splash_screen.dart';
import 'package:luna_app/features/vault/vault_sheets.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _FakeAuthSession implements VaultAuthSession {
  @override
  final String uid;
  @override
  final String? email;
  @override
  final String? displayName;

  _FakeAuthSession({
    required this.uid,
    this.email,
    this.displayName,
  });

  @override
  Future<String?> getIdToken({bool forceRefresh = false}) async => 'tok-$uid';
}

class _InMemoryPinStore implements SecureKeyStore {
  final Map<String, String> _map = {};

  @override
  Future<void> delete(String key) async => _map.remove(key);

  @override
  Future<String?> read(String key) async => _map[key];

  @override
  Future<void> write(String key, String value) async => _map[key] = value;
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

Widget _wrapRouter(Widget child) {
  final router = GoRouter(
    initialLocation: '/target',
    routes: [
      GoRoute(path: '/target', builder: (_, __) => child),
      GoRoute(
        path: '/home',
        builder: (_, __) => const Scaffold(body: Center(child: Text('HOME_ROUTE'))),
      ),
      GoRoute(
        path: '/onboarding',
        builder: (_, __) => const Scaffold(body: Center(child: Text('ONBOARDING_ROUTE'))),
      ),
      GoRoute(path: '/calendar', builder: (_, __) => const CalendarScreen()),
      GoRoute(path: '/insights', builder: (_, __) => const InsightsScreen()),
      GoRoute(path: '/log', builder: (_, __) => const LogScreen()),
      GoRoute(path: '/luna', builder: (_, __) => const LunaAiScreen()),
      GoRoute(path: '/settings', builder: (_, __) => const SettingsScreen()),
      GoRoute(
        path: '/knowledge',
        builder: (_, __) => const Scaffold(body: Text('KNOWLEDGE')),
      ),
      GoRoute(
        path: '/comfort',
        builder: (_, __) => const Scaffold(body: Text('COMFORT')),
      ),
    ],
  );
  return ProviderScope(child: MaterialApp.router(routerConfig: router));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    _installOfflineFonts();
  });

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('luna-final-e2e-');
    await databaseFactory.setDatabasesPath(tempDir.path);
    SharedPreferences.setMockInitialValues({});
    await StorageService.init();
    DeepSeekService.resetForTest();
    CloudGroundTruthService.resetQueueForTest();
    GoogleVaultService.resetForTest();
    GoogleAuthBridge.resetForTest();
    VaultFileActions.resetForTest();
    VaultMergePlanner.defaultRecoveryDirOverride = tempDir;
    PortableBackupService.pbkdf2IterationsOverride = 1000;
    AdminPinService.resetForTest(_InMemoryPinStore());
    AdminPinService.iterationsOverride = 1000;
  });

  tearDown(() async {
    await CloudGroundTruthService.finishPendingUploads();
    DeepSeekService.resetForTest();
    GoogleVaultService.resetForTest();
    GoogleAuthBridge.resetForTest();
    VaultFileActions.resetForTest();
    VaultMergePlanner.defaultRecoveryDirOverride = null;
    AdminPinService.resetForTest();
    await StorageService.closeForTest();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  testWidgets(
    'Phone A -> Phone B Google Vault backup & restore persists across restart and reflects in Home, Calendar, Insights, Log, Memories & AI',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(360, 740));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final today = DateTime.now().toCalendarDate();
      final prevStart = today.addCalendarDays(-40);
      final prevEnd = today.addCalendarDays(-36);
      final currentStart = today.addCalendarDays(-10);
      final loggedDate = today.addCalendarDays(-1);

      const uid = 'uid-e2e-phone-ab';
      final remoteDb = <String, Map<String, dynamic>>{};
      var remoteEtag = 0;

      MockClient createRuleEnforcingClient({bool offline = false}) {
        return MockClient((req) async {
          if (offline) {
            throw const SocketException('Simulated offline');
          }
          final segs = req.url.pathSegments;
          if (segs.length == 5 &&
              segs[0] == 'luna' &&
              segs[1] == 'v2' &&
              segs[2] == 'users' &&
              segs[4] == 'vault.json') {
            final reqUid = segs[3];
            final authToken = req.url.queryParameters['auth'];
            if (authToken != 'tok-$reqUid') {
              return http.Response('Permission denied', 401);
            }
            if (req.method == 'GET') {
              final data = remoteDb[reqUid];
              if (data == null) {
                return http.Response('null', 404, headers: {'etag': 'null_etag'});
              }
              return http.Response(
                jsonEncode(data),
                200,
                headers: {'etag': 'etag-$remoteEtag'},
              );
            }
            if (req.method == 'PUT') {
              final ifMatch = req.headers['If-Match'];
              final expectedEtag =
                  remoteDb[reqUid] == null ? null : 'etag-$remoteEtag';
              if (ifMatch != null &&
                  expectedEtag != null &&
                  ifMatch != expectedEtag) {
                return http.Response('Precondition failed', 412);
              }
              final body =
                  Map<String, dynamic>.from(jsonDecode(req.body) as Map);
              // Validate deployed rule invariants
              expect(body.containsKey('schema_version'), isTrue);
              expect(body.containsKey('absolute_ground_truth'), isTrue);
              expect(body.containsKey('full_companion_snapshot'), isTrue);
              if (body.containsKey('owner_uid')) {
                expect(body['owner_uid'], reqUid);
              }
              remoteDb[reqUid] = body;
              remoteEtag++;
              return http.Response(
                jsonEncode(body),
                200,
                headers: {'etag': 'etag-$remoteEtag'},
              );
            }
          }
          return http.Response('null', 404);
        });
      }

      // ── Phone A: populate every supported data category and back up ─────────
      await tester.runAsync(() async {
        await StorageService.setOnboardingComplete();
        await StorageService.saveProfile(
          UserProfile(
            id: 'phone-a-user',
            name: 'Ananya',
            averageCycleLength: 30,
            averagePeriodLength: 5,
            lastPeriodStart: currentStart,
            createdAt: today.addCalendarDays(-90),
          ),
        );
        await StorageService.setCycleLengthCalibrated();
        await StorageService.setPeriodLengthCalibrated();
        await StorageService.setDietPreference('non_veg');
        await StorageService.setNotificationBool('notif_daily_checkin', false);
        await StorageService.setNotificationInt('notif_daily_hour', 9);
        final prefs = await SharedPreferences.getInstance();
        await prefs.setInt('cycle_refinement_count', 2);

        await StorageService.savePeriodEntry(
          PeriodEntry(
            id: 'per-1',
            startDate: prevStart,
            endDate: prevEnd,
            bleedDurationDays: 5,
            isUserSpecifiedDuration: true,
            source: 'user',
          ),
          markStart: true,
        );
        await StorageService.savePeriodEntry(
          PeriodEntry(
            id: 'per-2',
            startDate: currentStart,
            source: 'user',
          ),
          markStart: true,
        );

        await StorageService.saveLogEntry(
          LogEntry(
            id: 'log-1',
            date: currentStart,
            mood: MoodLevel.low,
            energyLevel: 2,
            flow: FlowLevel.medium,
            cramps: CrampLevel.mild,
            sleepQuality: SleepQuality.poor,
            symptoms: const ['Cramps', 'Fatigue'],
            notes: 'Day 1 cramps',
            periodStarted: true,
          ),
        );
        await StorageService.saveLogEntry(
          LogEntry(
            id: 'log-2',
            date: loggedDate,
            mood: MoodLevel.thriving,
            energyLevel: 4,
            sleepQuality: SleepQuality.good,
            symptoms: const ['Bloating', 'Headache'],
            notes: 'Morning tea helped',
          ),
        );

        await StorageService.saveMemory(
          LunaMemoryEntry(
            id: 'mem-1',
            category: 'preference',
            content: 'Chamomile tea eases lower-back cramps',
            createdAt: today.addCalendarDays(-2),
          ),
        );

        await StorageService.saveLastChatSession([
          {
            'text': 'How are my cramps today?',
            'isUser': true,
            'time': today.toIso8601String(),
          },
          {
            'text': 'Gentle warmth and chamomile tea may help ease tension.',
            'isUser': false,
            'time': today.toIso8601String(),
          },
        ]);
      });

      final sessionA = _FakeAuthSession(
        uid: uid,
        email: 'ananya@gmail.com',
        displayName: 'Ananya',
      );
      GoogleAuthBridge.signInOverride =
          () async => GoogleSignInResult.success(sessionA);

      await http.runWithClient(() async {
        await tester.runAsync(() async {
          final prep = await GoogleVaultService.connectAndPrepare(sessionA);
          expect(prep.disposition, GoogleConnectDisposition.backedUpNewVault);
          expect(
            GoogleVaultService.syncState.value.status,
            VaultSyncStatus.backedUp,
          );
        });
      }, () => createRuleEnforcingClient());

      expect(remoteDb.containsKey(uid), isTrue);
      final remotePayload = remoteDb[uid]!;
      expect(
        ((remotePayload['absolute_ground_truth'] as Map)['period_history'] as List).length,
        2,
      );
      expect(
        ((remotePayload['absolute_ground_truth'] as Map)['log_entries'] as List).length,
        3,
      );
      expect(
        ((remotePayload['full_companion_snapshot'] as Map)['memories'] as List).length,
        1,
      );
      expect(
        ((remotePayload['full_companion_snapshot'] as Map)['chat_session'] as List).length,
        2,
      );

      // ── Phone B: clean install -> Splash restore -> Verify all screens ───────
      late Directory phoneBDir;
      addTearDown(() async {
        await StorageService.closeForTest();
        if (await phoneBDir.exists()) await phoneBDir.delete(recursive: true);
      });
      await tester.runAsync(() async {
        phoneBDir = await Directory.systemTemp.createTemp('luna-phone-b-');
        await StorageService.closeForTest();
        GoogleVaultService.resetForTest();
        CloudGroundTruthService.resetQueueForTest();
        await databaseFactory.setDatabasesPath(phoneBDir.path);
        SharedPreferences.setMockInitialValues({});
        await StorageService.init();
      });

      expect(StorageService.onboardingComplete, isFalse);
      expect(StorageService.getProfile(), isNull);

      await http.runWithClient(() async {
        await tester.pumpWidget(_wrapRouter(const SplashScreen()));
        await tester.pump(const Duration(milliseconds: 1200));

        await tester.tap(find.text('Already using Luna? Restore your history'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pump(const Duration(milliseconds: 400));
        final continueBtn = find.text('Continue with Google');
        await tester.ensureVisible(continueBtn);
        await tester.tap(continueBtn);
        await _settle(tester);

        expect(find.text('Ananya'), findsOneWidget);
        expect(find.text('2 cycles'), findsOneWidget);
        expect(find.text('3 daily logs'), findsOneWidget);

        final restoreBtn = find.text('Restore & Open Luna');
        await tester.ensureVisible(restoreBtn);
        await tester.tap(restoreBtn);
        await _settle(tester);
        expect(find.text('HOME_ROUTE'), findsOneWidget);
      }, () => createRuleEnforcingClient());

      // Dispose splash tree before simulating process restart
      await tester.pumpWidget(const SizedBox.shrink());
      await _settle(tester, steps: 4);

      // ── App Restart on Phone B (preserve SharedPreferences & SQLite files) ──
      await tester.runAsync(() async {
        await StorageService.closeForTest();
        GoogleVaultService.resetForTest();
        await StorageService.init();
        expect(StorageService.onboardingComplete, isTrue);
        expect(StorageService.getProfile()?.name, 'Ananya');
        expect(StorageService.getProfile()?.averageCycleLength, 30);
        expect(StorageService.isCycleLengthUnknown(), isFalse);
        expect(StorageService.isPeriodLengthUnknown(), isFalse);
        expect(StorageService.dietPreference, 'non_veg');
        expect(
          await StorageService.getNotificationBool('notif_daily_checkin'),
          isFalse,
        );
        expect(
          await StorageService.getNotificationInt('notif_daily_hour', defaultValue: 20),
          9,
        );
        expect((await StorageService.getPeriodHistory()).length, 2);
        expect((await StorageService.getLogEntries()).length, 3);
        expect((await StorageService.getMemories(limit: 50)).length, 1);
        expect(StorageService.getLastChatSession().length, 2);
      });

      // Verify restored state inside Home, Calendar, Insights, Log, Memories & AI
      await http.runWithClient(() async {
        await tester.pumpWidget(_wrapRouter(const HomeScreen()));
        await _settle(tester);
        expect(find.textContaining('Ananya'), findsWidgets);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(_wrapRouter(const CalendarScreen()));
        await _settle(tester);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(_wrapRouter(const InsightsScreen()));
        await _settle(tester);
        expect(find.textContaining('30'), findsWidgets);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(_wrapRouter(LogScreen(initialDate: loggedDate)));
        await _settle(tester);
        expect(find.textContaining('Bloating'), findsOneWidget);
        expect(find.textContaining('Headache'), findsOneWidget);
        final detailsToggle = find.text('Good');
        await tester.scrollUntilVisible(
          detailsToggle,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(detailsToggle);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await _settle(tester, steps: 6);
        expect(find.textContaining('Morning tea helped'), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(_wrapRouter(const LunaMemoriesScreen()));
        await _settle(tester);
        expect(
          find.textContaining('Chamomile tea eases lower-back cramps'),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(_wrapRouter(const LunaAiScreen(resume: 'true')));
        await _settle(tester);
        expect(find.textContaining('How are my cramps today?'), findsOneWidget);
        expect(tester.takeException(), isNull);
      }, () => createRuleEnforcingClient());

      // ── Offline mutations followed by reconnect sync ─────────────────────────
      await tester.runAsync(() async {
        await StorageService.saveLogEntry(
          LogEntry(
            id: 'log-offline',
            date: today,
            mood: MoodLevel.good,
            energyLevel: 4,
            symptoms: const ['Focused'],
            notes: 'Logged while offline',
          ),
        );
        await StorageService.saveMemory(
          LunaMemoryEntry(
            id: 'mem-offline',
            category: 'life_context',
            content: 'Started evening journaling offline',
            createdAt: today,
          ),
        );
      });

      await http.runWithClient(() async {
        await tester.runAsync(() async {
          final failRes = await GoogleVaultService.syncNow(sessionA);
          expect(failRes.success, isFalse);
          expect(
            GoogleVaultService.syncState.value.status,
            VaultSyncStatus.waitingToSync,
          );
          expect((await StorageService.getLogEntries()).length, 4);
        });
      }, () => createRuleEnforcingClient(offline: true));

      await http.runWithClient(() async {
        await tester.runAsync(() async {
          final okRes = await GoogleVaultService.syncNow(sessionA);
          expect(okRes.success, isTrue);
          expect(
            GoogleVaultService.syncState.value.status,
            VaultSyncStatus.backedUp,
          );
        });
      }, () => createRuleEnforcingClient(offline: false));

      expect(
        ((remoteDb[uid]!['absolute_ground_truth'] as Map)['log_entries'] as List).length,
        4,
      );
      expect(
        ((remoteDb[uid]!['full_companion_snapshot'] as Map)['memories'] as List).length,
        2,
      );

      // ── Sign-out / Disconnect keeps all phone data and cloud backup intact ──
      await tester.runAsync(() async {
        await GoogleVaultService.disconnectKeepLocal();
        await GoogleAuthBridge.signOutAuth();
        expect(StorageService.isGoogleVaultEnabled, isFalse);
        expect(
          GoogleVaultService.syncState.value.status,
          VaultSyncStatus.savedLocally,
        );
        expect(StorageService.getProfile()?.name, 'Ananya');
        expect((await StorageService.getPeriodHistory()).length, 2);
        expect((await StorageService.getLogEntries()).length, 4);
        expect((await StorageService.getMemories(limit: 50)).length, 2);
        expect(remoteDb.containsKey(uid), isTrue);
      });

      var postDisconnectCalls = 0;
      await http.runWithClient(() async {
        await tester.runAsync(() async {
          final res = await CloudGroundTruthService.syncIfConnected();
          expect(res, isNull);
          expect(postDisconnectCalls, 0);
        });
      }, () => MockClient((req) async {
            postDisconnectCalls++;
            return http.Response('unexpected', 500);
          }));

      await tester.pumpWidget(const SizedBox.shrink());
      await _settle(tester, steps: 2);
    },
  );

  test('Existing-user v5 upgrade preserves data without Google Sign-In or unconsented v2 transfer', () async {
    await StorageService.closeForTest();
    final legacyDir = await Directory.systemTemp.createTemp('luna-legacy-v5-');
    addTearDown(() async {
      await StorageService.closeForTest();
      if (await legacyDir.exists()) await legacyDir.delete(recursive: true);
    });
    await databaseFactory.setDatabasesPath(legacyDir.path);
    final dbFile = p.join(legacyDir.path, 'luna.db');

    final today = DateTime.now().toCalendarDate();
    final periodStart = today.addCalendarDays(-7);

    SharedPreferences.setMockInitialValues({
      'onboarding_complete': true,
      'diet_preference': 'veg',
      'cloud_sync_id': 'luna_legacy_123',
      'cycle_length_unknown': false,
      'period_length_unknown': false,
      'user_profile': jsonEncode(
        UserProfile(
          id: 'meera-v5',
          name: 'Meera',
          averageCycleLength: 28,
          averagePeriodLength: 5,
          lastPeriodStart: periodStart,
          createdAt: today.addCalendarDays(-60),
        ).toMap(),
      ),
    });

    final legacyDb = await openDatabase(
      dbFile,
      version: 5,
      onCreate: (db, _) async {
        await db.execute('''
          CREATE TABLE log_entries (
            id TEXT PRIMARY KEY,
            date TEXT NOT NULL,
            mood INTEGER,
            energyLevel INTEGER,
            flow INTEGER,
            cramps INTEGER,
            sleepQuality INTEGER,
            symptoms TEXT,
            notes TEXT,
            periodStarted INTEGER DEFAULT 0
          )
        ''');
        await db.execute('''
          CREATE TABLE period_history (
            id TEXT PRIMARY KEY,
            start_date TEXT NOT NULL,
            source TEXT NOT NULL DEFAULT 'logged',
            end_date TEXT,
            bleed_duration_days INTEGER,
            is_user_specified_duration INTEGER DEFAULT 0,
            actual_cycle_length INTEGER
          )
        ''');
        await db.execute('''
          CREATE TABLE luna_memories (
            id TEXT PRIMARY KEY,
            category TEXT NOT NULL,
            content TEXT NOT NULL,
            created_at TEXT NOT NULL,
            last_surfaced TEXT
          )
        ''');
        await db.insert('period_history', {
          'id': 'legacy-per-1',
          'start_date': periodStart.toIso8601String(),
          'source': 'user',
        });
        await db.insert('log_entries', {
          'id': 'legacy-log-1',
          'date': today.addCalendarDays(-1).toIso8601String(),
          'mood': MoodLevel.good.index,
          'energyLevel': 4,
          'symptoms': jsonEncode(['Focused']),
          'notes': 'Existing pre-vault note',
          'periodStarted': 0,
        });
        await db.insert('luna_memories', {
          'id': 'legacy-mem-1',
          'category': 'preference',
          'content': 'Prefers warm water in mornings',
          'created_at': today.addCalendarDays(-5).toIso8601String(),
        });
      },
    );
    await legacyDb.close();

    var v2Calls = 0;
    var legacyCalls = 0;
    final legacyRemote = <String, dynamic>{};

    await http.runWithClient(() async {
      await StorageService.init();

      expect(StorageService.onboardingComplete, isTrue);
      expect(StorageService.activeScope, StorageService.guestScope);
      expect(StorageService.googleVaultUid, isNull);
      expect(StorageService.getProfile()?.name, 'Meera');
      expect((await StorageService.getPeriodHistory()).length, 1);
      expect(
        (await StorageService.getLogEntries()).first.notes,
        'Existing pre-vault note',
      );
      expect((await StorageService.getMemories(limit: 10)).length, 1);
      expect(StorageService.getCloudSyncId(), 'luna_legacy_123');
      expect(v2Calls, 0);

      // Legacy manual Cloud Vault sync remains functional without Google Sign-In
      final uploadRes = await CloudGroundTruthService.syncAll();
      expect(uploadRes.success, isTrue);
      expect(legacyCalls, greaterThan(0));
      expect(legacyRemote.containsKey('luna_legacy_123'), isTrue);
      expect(v2Calls, 0);
    }, () => MockClient((req) async {
          if (req.url.path.contains('/luna/v2/')) {
            v2Calls++;
            return http.Response('forbidden', 403);
          }
          if (req.url.path.contains('/luna/users/luna_legacy_123')) {
            legacyCalls++;
            if (req.method == 'GET') {
              return http.Response('null', 404, headers: {'etag': 'null_etag'});
            }
            if (req.method == 'PUT') {
              legacyRemote['luna_legacy_123'] = jsonDecode(req.body);
              return http.Response(
                req.body,
                200,
                headers: {'etag': 'leg-1'},
              );
            }
          }
          return http.Response('null', 404);
        }));
  });

  test('Non-blocking startup race guard: async session resolver awaits late auth init without needsAttention false positive', () async {
    const uid = 'uid-async-init';
    final session = _FakeAuthSession(uid: uid, email: 'late@gmail.com', displayName: 'Naina');
    final today = DateTime.now().toCalendarDate();

    await StorageService.setOnboardingComplete();
    await StorageService.switchAccountScope(
      StorageService.uidScope(uid),
      uid: uid,
      email: session.email,
      displayName: session.displayName,
    );
    await StorageService.setGoogleVaultBinding(
      uid: uid,
      email: session.email,
      displayName: session.displayName,
    );
    await StorageService.saveProfile(
      UserProfile(
        id: 'naina-1',
        name: 'Naina',
        averageCycleLength: 28,
        averagePeriodLength: 5,
        lastPeriodStart: today.addCalendarDays(-4),
        createdAt: today.addCalendarDays(-20),
      ),
    );
    await StorageService.savePeriodEntry(
      PeriodEntry(id: 'n-p1', startDate: today.addCalendarDays(-4)),
      markStart: true,
    );

    var asyncResolved = false;
    var putCount = 0;

    GoogleVaultService.registerRuntime(
      // Simulates pre-init frame 1 where synchronous currentUser is not ready yet.
      sessionProvider: () => asyncResolved ? session : null,
      asyncSessionProvider: () async {
        await Future<void>.delayed(const Duration(milliseconds: 35));
        asyncResolved = true;
        return session;
      },
    );

    await http.runWithClient(() async {
      final res = await CloudGroundTruthService.syncIfConnected();
      expect(res, isNotNull);
      expect(res!.success, isTrue);
      expect(asyncResolved, isTrue);
      expect(putCount, 1);
      expect(GoogleVaultService.syncState.value.status, VaultSyncStatus.backedUp);
    }, () => MockClient((req) async {
          if (req.url.path.contains('/luna/v2/users/$uid/vault')) {
            if (req.method == 'GET') {
              return http.Response('null', 404);
            }
            if (req.method == 'PUT') {
              putCount++;
              return http.Response(req.body, 200, headers: {'etag': 'etag-async'});
            }
          }
          return http.Response('null', 404);
        }));
  });

  testWidgets('Data & Privacy live card reflects syncing spinner and transitions to Backed up cleanly', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 740));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    const uid = 'uid-live-ui';
    final session = _FakeAuthSession(uid: uid, email: 'tara@gmail.com', displayName: 'Tara');
    final today = DateTime.now().toCalendarDate();

    await tester.runAsync(() async {
      await StorageService.setOnboardingComplete();
      await StorageService.switchAccountScope(
        StorageService.uidScope(uid),
        uid: uid,
        email: session.email,
        displayName: session.displayName,
      );
      await StorageService.setGoogleVaultBinding(
        uid: uid,
        email: session.email,
        displayName: session.displayName,
      );
      await StorageService.saveProfile(
        UserProfile(
          id: 'tara-1',
          name: 'Tara',
          averageCycleLength: 28,
          averagePeriodLength: 5,
          lastPeriodStart: today.addCalendarDays(-3),
          createdAt: today.addCalendarDays(-15),
        ),
      );
    });

    GoogleAuthBridge.sessionOverride = () => session;
    GoogleVaultService.registerRuntime(
      sessionProvider: GoogleAuthBridge.sessionForActiveVault,
      asyncSessionProvider: GoogleAuthBridge.sessionForActiveVaultAsync,
    );

    await tester.pumpWidget(_wrapRouter(const SettingsScreen()));
    await _settle(tester);

    await tester.scrollUntilVisible(
      find.text('Data & Privacy'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('Data & Privacy'));
    await _settle(tester, steps: 6);

    GoogleVaultService.syncState.value = VaultSyncUiState(
      status: VaultSyncStatus.syncing,
      email: session.email,
    );
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('Backing up...'), findsOneWidget);
    expect(tester.takeException(), isNull);

    GoogleVaultService.syncState.value = VaultSyncUiState(
      status: VaultSyncStatus.backedUp,
      email: session.email,
      lastVerifiedAt: DateTime.now().toUtc(),
    );
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('Backed up'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await _settle(tester, steps: 2);
  });
}
