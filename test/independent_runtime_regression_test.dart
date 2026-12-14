import 'dart:async';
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
import 'package:luna_app/core/constants/phase_constants.dart';
import 'package:luna_app/core/models/log_entry.dart';
import 'package:luna_app/core/models/luna_memory_entry.dart';
import 'package:luna_app/core/models/period_entry.dart';
import 'package:luna_app/core/models/user_profile.dart';
import 'package:luna_app/core/providers/cycle_provider.dart';
import 'package:luna_app/core/services/cloud_ground_truth_service.dart';
import 'package:luna_app/core/services/cycle_engine.dart';
import 'package:luna_app/core/services/deepseek_service.dart';
import 'package:luna_app/core/services/storage_service.dart';
import 'package:luna_app/features/home/home_screen.dart';
import 'package:luna_app/features/home/widgets/daily_prescription_card.dart';
import 'package:luna_app/features/nutrition/cycle_nutrition_sheet.dart';
import 'package:luna_app/features/settings/settings_screen.dart';
import 'package:luna_app/main.dart';
import 'package:path/path.dart' as path;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void _installOfflineGoogleFontsAssets() {
  const fontFiles = <String>[
    'google_fonts/CormorantGaramond-Light.ttf',
    'google_fonts/CormorantGaramond-Regular.ttf',
    'google_fonts/CormorantGaramond-Medium.ttf',
    'google_fonts/CormorantGaramond-SemiBold.ttf',
    'google_fonts/CormorantGaramond-Bold.ttf',
    'google_fonts/CormorantGaramond-Italic.ttf',
    'google_fonts/CormorantGaramond-BoldItalic.ttf',
    'google_fonts/CormorantGaramond-SemiBoldItalic.ttf',
    'google_fonts/DMSans-Regular.ttf',
    'google_fonts/DMSans-Medium.ttf',
    'google_fonts/DMSans-SemiBold.ttf',
    'google_fonts/DMSans-Bold.ttf',
    'google_fonts/DMSans-Italic.ttf',
    'google_fonts/DMSans-BoldItalic.ttf',
  ];
  final manifest = <Object?, Object?>{
    for (final p in fontFiles)
      p: <Map<Object?, Object?>>[
        <Object?, Object?>{'asset': p},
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

class _NoSyncProfileNotifier extends ProfileNotifier {
  _NoSyncProfileNotifier(super.ref);

  @override
  Future<void> syncLastPeriod(DateTime? date) async {}
}

Widget _wrapWithTestRouter(Widget home) {
  final router = GoRouter(
    initialLocation: '/target',
    routes: [
      GoRoute(path: '/home', builder: (_, __) => const Scaffold(body: Text('HomeStub'))),
      GoRoute(path: '/onboarding', builder: (_, __) => const Scaffold(body: Text('OnboardingStub'))),
      GoRoute(path: '/log', builder: (_, __) => const Scaffold(body: Text('LogStub'))),
      GoRoute(path: '/luna', builder: (_, __) => const Scaffold(body: Text('LunaStub'))),
      GoRoute(path: '/knowledge', builder: (_, __) => const Scaffold(body: Text('KnowledgeStub'))),
      GoRoute(path: '/calendar', builder: (_, __) => const Scaffold(body: Text('CalendarStub'))),
      GoRoute(path: '/insights', builder: (_, __) => const Scaffold(body: Text('InsightsStub'))),
      GoRoute(path: '/comfort', builder: (_, __) => const Scaffold(body: Text('ComfortStub'))),
      GoRoute(path: '/settings', builder: (_, __) => const SettingsScreen()),
      GoRoute(path: '/target', builder: (_, __) => home),
    ],
  );
  return ProviderScope(
    child: MaterialApp.router(routerConfig: router),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDir;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    GoogleFonts.config.allowRuntimeFetching = false;
    _installOfflineGoogleFontsAssets();
  });

  setUp(() async {
    DeepSeekService.resetForTest();
    CloudGroundTruthService.resetQueueForTest();
    tempDir = await Directory.systemTemp.createTemp('luna-runtime-qa-');
    await databaseFactory.setDatabasesPath(tempDir.path);
    SharedPreferences.setMockInitialValues({'onboarding_complete': true});
    await StorageService.init();
  });

  tearDown(() async {
    LunaApp.nowOverride = null;
    DeepSeekService.resetForTest();
    CloudGroundTruthService.resetQueueForTest();
    await StorageService.closeForTest();
    try {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    } catch (_) {}
  });

  group('Priority 4/5: Legacy v1-v4 DB Migration & Data Integrity', () {
    test('Authentic schema v1 (mood/energyLevel NOT NULL) upgrades losslessly and accepts nullable rows', () async {
      await StorageService.closeForTest();
      final dbDir = await Directory.systemTemp.createTemp('luna-real-v1-');
      addTearDown(() async {
        try {
          if (await dbDir.exists()) await dbDir.delete(recursive: true);
        } catch (_) {}
      });
      await databaseFactory.setDatabasesPath(dbDir.path);
      final dbFile = path.join(dbDir.path, 'luna.db');

      final aug1 = DateTime(2025, 8, 1);
      final sep1 = DateTime(2025, 9, 1);
      SharedPreferences.setMockInitialValues({
        'onboarding_complete': true,
        // Authentic v1 profile: Onboarding/Settings saved lastPeriodStart only in prefs
        'user_profile': jsonEncode(
          UserProfile(
            id: 'v1-user',
            name: 'Ananya',
            averageCycleLength: 31,
            averagePeriodLength: 5,
            lastPeriodStart: sep1,
            createdAt: aug1,
          ).toMap(),
        ),
      });

      // Exact v1 DDL from commit 5feae11 (mood NOT NULL, energyLevel NOT NULL, no sleepQuality/period_history/memories)
      final v1Db = await openDatabase(
        dbFile,
        version: 1,
        onCreate: (db, _) async {
          await db.execute('''
            CREATE TABLE log_entries (
              id TEXT PRIMARY KEY,
              date TEXT NOT NULL,
              mood INTEGER NOT NULL,
              energyLevel INTEGER NOT NULL,
              flow INTEGER,
              cramps INTEGER,
              symptoms TEXT,
              notes TEXT,
              periodStarted INTEGER DEFAULT 0
            )
          ''');
        },
      );
      await v1Db.insert('log_entries', {
        'id': 'v1-aug1-a',
        'date': DateTime(2025, 8, 1, 9, 0).toIso8601String(),
        'mood': 2,
        'energyLevel': 3,
        'symptoms': 'Headache',
        'notes': 'Morning',
        'periodStarted': 1,
      });
      await v1Db.insert('log_entries', {
        'id': 'v1-aug1-b',
        'date': DateTime(2025, 8, 1, 20, 0).toIso8601String(),
        'mood': 4,
        'energyLevel': 4,
        'symptoms': 'Bloating',
        'notes': 'Evening',
        'periodStarted': 0,
      });
      await v1Db.close();

      await StorageService.init();

      // Both Aug 1 (from log_entries) AND Sep 1 (from v1 profile.lastPeriodStart) must survive!
      final periods = await StorageService.getPeriodHistory();
      expect(periods.length, 2);
      expect(periods.first.startDate.calendarDaysDifference(sep1), 0);
      expect(periods.last.startDate.calendarDaysDifference(aug1), 0);
      expect(periods.last.actualCycleLength, 31);

      // Consolidated Aug 1 daily log retains both notes and symptoms plus start flag
      final augLog = await StorageService.getLogForDate(aug1);
      expect(augLog, isNotNull);
      expect(augLog!.periodStarted, isTrue);
      expect(augLog.symptoms, containsAll(['Headache', 'Bloating']));
      expect(augLog.notes, 'Morning · Evening');

      // Nullable mood & energyLevel must now work (e.g. bare anchor and symptom-only log)
      final oct2 = DateTime(2025, 10, 2);
      await StorageService.savePeriodEntry(
        PeriodEntry(id: 'p-oct', startDate: oct2),
        markStart: true,
      );
      await StorageService.saveLogEntry(
        LogEntry(
          id: 'symptom-only',
          date: DateTime(2025, 10, 5),
          mood: null,
          energyLevel: null,
          sleepQuality: SleepQuality.good,
          symptoms: const ['Nausea'],
        ),
        reconcileStart: true,
      );
      final octLog = await StorageService.getLogForDate(DateTime(2025, 10, 5));
      expect(octLog?.mood, isNull);
      expect(octLog?.energyLevel, isNull);
      expect(octLog?.sleepQuality, SleepQuality.good);
    });

    test('Authentic schema v2 (mood NOT NULL) & v3/v4 duplicate same-day period_history upgrade cleanly', () async {
      await StorageService.closeForTest();
      final dbDir = await Directory.systemTemp.createTemp('luna-real-v3-');
      addTearDown(() async {
        try {
          if (await dbDir.exists()) await dbDir.delete(recursive: true);
        } catch (_) {}
      });
      await databaseFactory.setDatabasesPath(dbDir.path);
      final dbFile = path.join(dbDir.path, 'luna.db');
      SharedPreferences.setMockInitialValues({'onboarding_complete': true});

      final mar1 = DateTime(2025, 3, 1);
      final v3Db = await openDatabase(
        dbFile,
        version: 3,
        onCreate: (db, _) async {
          await db.execute('''
            CREATE TABLE log_entries (
              id TEXT PRIMARY KEY,
              date TEXT NOT NULL,
              mood INTEGER NOT NULL,
              energyLevel INTEGER,
              sleepQuality INTEGER,
              flow INTEGER,
              cramps INTEGER,
              symptoms TEXT,
              notes TEXT,
              periodStarted INTEGER DEFAULT 0
            )
          ''');
          await db.execute('''
            CREATE TABLE period_history (
              id TEXT PRIMARY KEY,
              start_date TEXT NOT NULL,
              source TEXT NOT NULL DEFAULT 'logged'
            )
          ''');
        },
      );
      // Duplicate same-calendar-day rows from pre-dedup v3
      await v3Db.insert('period_history', {
        'id': 'dup-1',
        'start_date': DateTime(2025, 3, 1, 8, 0).toIso8601String(),
        'source': 'logged',
      });
      await v3Db.insert('period_history', {
        'id': 'dup-2',
        'start_date': DateTime(2025, 3, 1, 21, 0).toIso8601String(),
        'source': 'ai',
      });
      await v3Db.close();

      await StorageService.init();
      final openedDb = await databaseFactory.openDatabase(dbFile);
      addTearDown(() => openedDb.close());

      // DB version stays 5 for Pillar Six downgrade safety
      expect(await openedDb.getVersion(), 5);
      // Duplicate same-day rows in SQLite must be physically consolidated to 1 row
      final rawPeriods = await openedDb.query('period_history');
      expect(rawPeriods.length, 1);

      // Nullable mood insert succeeds after v2/v3 upgrade
      await StorageService.savePeriodEntry(
        PeriodEntry(id: 'p-apr', startDate: DateTime(2025, 4, 1), endDate: DateTime(2025, 4, 4)),
        markStart: true,
      );
      // Unchecking periodStarted on Mar 1 must succeed without 'Multiple periods share this date'
      await StorageService.saveLogEntry(
        LogEntry(
          id: 'mar1-log',
          date: mar1,
          mood: MoodLevel.decent,
          symptoms: const [],
          periodStarted: false,
        ),
        reconcileStart: true,
        removeStart: true,
      );
      final remaining = await StorageService.getPeriodHistory();
      expect(remaining.length, 1);
      expect(remaining.single.id, 'p-apr');
    });

    test('savePeriodEntry(addOnly: true) on duplicate day does not pollute sync_meta or dirty flag', () async {
      final d = DateTime(2026, 2, 10);
      await StorageService.savePeriodEntry(
        PeriodEntry(id: 'orig-p', startDate: d),
        markStart: true,
      );
      await StorageService.clearCloudSyncDirty();
      final metaBefore = StorageService.getSyncMeta();

      await StorageService.savePeriodEntry(
        PeriodEntry(id: 'phantom-dup-id', startDate: d),
        markStart: true,
        addOnly: true,
      );

      expect(StorageService.hasPendingCloudSync(), isFalse);
      final metaAfter = StorageService.getSyncMeta();
      expect((metaAfter['period_revs'] as Map).containsKey('phantom-dup-id'), isFalse);
      expect(metaAfter['period_revs'], equals(metaBefore['period_revs']));
    });

    test('Corrupt single row in SQLite never wipes healthy history in getters', () async {
      final db = await databaseFactory.openDatabase(path.join(tempDir.path, 'luna.db'));
      addTearDown(() => db.close());

      await StorageService.saveLogEntry(
        LogEntry(id: 'good-log', date: DateTime(2026, 5, 1), mood: MoodLevel.good, symptoms: const []),
      );
      await db.insert('log_entries', {
        'id': 'corrupt-log',
        'date': 'not-an-iso-date',
        'mood': 999,
        'symptoms': '',
      });
      await StorageService.savePeriodEntry(
        PeriodEntry(id: 'good-period', startDate: DateTime(2026, 5, 1)),
      );
      await db.insert('period_history', {
        'id': 'corrupt-period',
        'start_date': 'invalid-date',
        'source': 'legacy',
      });
      await StorageService.saveMemory(
        LunaMemoryEntry(
          id: 'good-mem',
          category: 'preference',
          content: 'Prefers heating pad',
          createdAt: DateTime(2026, 5, 1),
        ),
      );
      await db.insert('luna_memories', {
        'id': 'corrupt-mem',
        'category': 'preference',
        'content': 'Bad date',
        'created_at': 'bad-date',
      });

      final logs = await StorageService.getLogEntries();
      final periods = await StorageService.getPeriodHistory();
      final mems = await StorageService.getMemories();
      expect(logs.map((e) => e.id), ['good-log']);
      expect(periods.map((e) => e.id), ['good-period']);
      expect(mems.map((e) => e.id), ['good-mem']);
    });

    test('Interrupted restore + null profile.lastPeriodStart aligns profile anchor on recovery', () async {
      final db = await databaseFactory.openDatabase(path.join(tempDir.path, 'luna.db'));
      var dbClosed = false;
      addTearDown(() async {
        if (!dbClosed) await db.close();
      });

      final start = DateTime(2026, 4, 10);
      final staleProfile = UserProfile(
        id: 'u1',
        name: 'Maya',
        averageCycleLength: 28,
        averagePeriodLength: 5,
        lastPeriodStart: null,
        createdAt: start,
      );
      await db.insert('period_history', PeriodEntry(id: 'p1', startDate: start).toMap());
      await db.execute(
        'CREATE TABLE IF NOT EXISTS pending_restore (id INTEGER PRIMARY KEY, metadata TEXT NOT NULL)',
      );
      await db.insert('pending_restore', {
        'id': 1,
        'metadata': jsonEncode({
          'user_profile': jsonEncode(staleProfile.toMap()),
          'onboarding_complete': true,
        }),
      });
      await db.close();
      dbClosed = true;
      await StorageService.closeForTest();
      await StorageService.init();

      final restoredProfile = StorageService.getProfile();
      expect(restoredProfile, isNotNull);
      expect(restoredProfile!.lastPeriodStart?.calendarDaysDifference(start), 0);
    });
  });

  group('Priority 4/5: Cross-Screen Consistency, Background Resume & Async Races', () {
    testWidgets('HomeScreen agrees with hasCycleAnchorProvider even if profile.lastPeriodStart is null', (tester) async {
      final today = DateTime.now().toCalendarDate();
      final start = today.addCalendarDays(-2);
      await tester.runAsync(() async {
        await StorageService.saveProfile(
          UserProfile(
            id: 'u1',
            name: 'Maya',
            averageCycleLength: 28,
            averagePeriodLength: 5,
            lastPeriodStart: null,
            createdAt: start,
          ),
        );
        await StorageService.savePeriodEntry(PeriodEntry(id: 'p1', startDate: start));
        for (int i = 0; i < StorageService.maxDailyAiRequests; i++) {
          await StorageService.incrementAiRequestCount();
        }
      });

      await http.runWithClient(() async {
        await tester.binding.setSurfaceSize(const Size(360, 740));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              profileProvider.overrideWith((ref) => _NoSyncProfileNotifier(ref)),
            ],
            child: const MaterialApp(home: HomeScreen()),
          ),
        );
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 120)));
        await tester.pump();
        await tester.pump(const Duration(seconds: 2));

        expect(find.text('No cycle logged yet'), findsNothing);
        expect(find.text('Day 3'), findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 1));
      }, () => MockClient((_) async => http.Response('null', 404)));
    });

    testWidgets('HomeScreen suppresses next-period countdown when cycle_length_unknown is true', (tester) async {
      final today = DateTime.now().toCalendarDate();
      final start = today.addCalendarDays(-2);
      await tester.runAsync(() async {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool('cycle_length_unknown', true);
        await StorageService.saveProfile(
          UserProfile(
            id: 'u1',
            name: 'Maya',
            averageCycleLength: 28,
            averagePeriodLength: 5,
            lastPeriodStart: start,
            createdAt: start,
          ),
        );
        await StorageService.savePeriodEntry(PeriodEntry(id: 'p1', startDate: start), markStart: true);
        for (int i = 0; i < StorageService.maxDailyAiRequests; i++) {
          await StorageService.incrementAiRequestCount();
        }
      });

      await http.runWithClient(() async {
        await tester.binding.setSurfaceSize(const Size(360, 740));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(const ProviderScope(child: MaterialApp(home: HomeScreen())));
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 120)));
        await tester.pump();
        await tester.pump(const Duration(seconds: 2));

        expect(find.text('Day 3'), findsOneWidget);
        expect(find.textContaining('until next period'), findsNothing);
        expect(find.text('Period expected today'), findsNothing);
        expect(find.textContaining('Baseline calibrating'), findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 1));
      }, () => MockClient((_) async => http.Response('null', 404)));
    });

    testWidgets('HomeScreen renders zero overflow on 320x568 with 1.35x text scaling and cleans chat tags', (tester) async {
      final errors = <FlutterErrorDetails>[];
      final oldOnError = FlutterError.onError;
      FlutterError.onError = (details) {
        errors.add(details);
        oldOnError?.call(details);
      };
      addTearDown(() => FlutterError.onError = oldOnError);

      final today = DateTime.now().toCalendarDate();
      await tester.runAsync(() async {
        await StorageService.saveProfile(
          UserProfile(
            id: 'u1',
            name: '🌙Maya',
            averageCycleLength: 28,
            averagePeriodLength: 5,
            lastPeriodStart: today.addCalendarDays(-24),
            createdAt: today.addCalendarDays(-60),
          ),
        );
        await StorageService.savePeriodEntry(
          PeriodEntry(id: 'p1', startDate: today.addCalendarDays(-24)),
          markStart: true,
        );
        await StorageService.saveLastChatSession([
          {
            'text': 'Feeling much calmer today [ACTIONS:[{"mood":"good"}]]',
            'isUser': true,
            'time': DateTime.now().add(const Duration(seconds: -30)).toIso8601String(),
          },
          {
            'text': 'Feeling better today 💜🌸✨ ' * 4 + '[ACTIONS:[{"mood":"good"}]]',
            'isUser': false,
            'time': DateTime.now().toIso8601String(),
          },
          {
            'text': '[LOG:{"mood":"good"}]',
            'isUser': false,
            'time': DateTime.now().add(const Duration(seconds: 5)).toIso8601String(),
          },
        ]);
        for (int i = 0; i < StorageService.maxDailyAiRequests; i++) {
          await StorageService.incrementAiRequestCount();
        }
      });

      await http.runWithClient(() async {
        await tester.binding.setSurfaceSize(const Size(320, 568));
        tester.binding.platformDispatcher.textScaleFactorTestValue = 1.35;
        addTearDown(() {
          tester.binding.platformDispatcher.clearTextScaleFactorTestValue();
          return tester.binding.setSurfaceSize(null);
        });

        await tester.pumpWidget(
          const ProviderScope(
            child: MaterialApp(
              home: HomeScreen(),
            ),
          ),
        );
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 120)));
        await tester.pump();
        await tester.pump(const Duration(seconds: 2));

        final resumeFinder = find.textContaining('Continue conversation');
        await tester.scrollUntilVisible(
          resumeFinder,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.ensureVisible(resumeFinder);
        await tester.pump();

        expect(errors, isEmpty, reason: 'Unexpected layout overflow or widget errors: $errors');
        expect(find.textContaining('[ACTIONS:'), findsNothing);
        expect(find.textContaining('[LOG:'), findsNothing);
        expect(find.text('""'), findsNothing);
        expect(resumeFinder, findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 1));
      }, () => MockClient((_) async => http.Response('null', 404)));
    });

    testWidgets('SettingsScreen Cloud Vault / Restore dialogs handle small screen + keyboard without overflow', (tester) async {
      final errors = <FlutterErrorDetails>[];
      final oldOnError = FlutterError.onError;
      FlutterError.onError = (details) {
        errors.add(details);
        oldOnError?.call(details);
      };
      addTearDown(() => FlutterError.onError = oldOnError);

      await tester.runAsync(() async {
        await StorageService.saveProfile(
          UserProfile(
            id: 'u1',
            name: '🌙Aria',
            averageCycleLength: 28,
            averagePeriodLength: 5,
            createdAt: DateTime(2026, 1, 1),
          ),
        );
      });

      await http.runWithClient(() async {
        await tester.binding.setSurfaceSize(const Size(320, 568));
        addTearDown(() {
          tester.view.resetViewInsets();
          return tester.binding.setSurfaceSize(null);
        });

        await tester.pumpWidget(
          _wrapWithTestRouter(const SettingsScreen()),
        );
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 120)));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));

        // Emoji avatar initial must not produce unpaired surrogate (\uFFFD)
        expect(find.text('\uFFFD'), findsNothing);

        final dataTile = find.text('Local storage, backup, and reset options');
        await tester.scrollUntilVisible(
          dataTile,
          150,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.ensureVisible(dataTile);
        await tester.pump();
        await tester.tap(dataTile);
        await tester.pumpAndSettle();

        final syncIdTile = find.text('Cloud Vault Sync ID');
        await tester.ensureVisible(syncIdTile);
        await tester.pump();
        await tester.tap(syncIdTile);
        await tester.pumpAndSettle();

        tester.view.viewInsets = FakeViewPadding(bottom: 260 * tester.view.devicePixelRatio);
        await tester.pump();

        await tester.tap(find.text('Save & Backup'));
        await tester.pump();
        expect(find.text('Please enter your email or Sync ID'), findsOneWidget);
        expect(errors, isEmpty, reason: 'Dialog overflow with keyboard insets: $errors');
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 1));
      }, () => MockClient((_) async => http.Response('null', 404)));
    });

    testWidgets('SettingsScreen wipe & notification sheet survive disposal before async completion', (tester) async {
      final errors = <FlutterErrorDetails>[];
      final oldOnError = FlutterError.onError;
      FlutterError.onError = (details) {
        errors.add(details);
        oldOnError?.call(details);
      };
      addTearDown(() => FlutterError.onError = oldOnError);

      final pendingUpload = Completer<http.Response>();
      await tester.runAsync(() async {
        await StorageService.saveProfile(
          UserProfile(
            id: 'u1',
            name: 'Maya',
            averageCycleLength: 28,
            averagePeriodLength: 5,
            createdAt: DateTime(2026, 1, 1),
          ),
        );
        await StorageService.setCloudSyncId('race@luna.app');
      });

      await http.runWithClient(() async {
        await tester.binding.setSurfaceSize(const Size(412, 915));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        // Start a slow background upload via CloudGroundTruthService so _performDeviceWipe awaits finishPendingUploads
        unawaited(CloudGroundTruthService.syncAll());

        final router = GoRouter(
          initialLocation: '/home',
          routes: [
            GoRoute(
              path: '/home',
              builder: (ctx, __) => Scaffold(
                body: Center(
                  child: TextButton(
                    onPressed: () => ctx.push('/settings'),
                    child: const Text('GoSettings'),
                  ),
                ),
              ),
            ),
            GoRoute(path: '/settings', builder: (_, __) => const SettingsScreen()),
            GoRoute(path: '/onboarding', builder: (_, __) => const Scaffold(body: Text('Onboarding'))),
          ],
        );
        await tester.pumpWidget(ProviderScope(child: MaterialApp.router(routerConfig: router)));
        await tester.pumpAndSettle();

        await tester.tap(find.text('GoSettings'));
        await tester.pump();
        await tester.pumpAndSettle();

        // 1. Open Notification sheet, flip switch, and immediately dismiss before async prefs/permission completes
        final notifTile = find.text('Notification preferences');
        await tester.scrollUntilVisible(
          notifTile,
          150,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.ensureVisible(notifTile);
        await tester.pump();
        await tester.tap(notifTile);
        await tester.pumpAndSettle();
        await tester.tap(find.byType(Switch).first);
        await tester.pump();
        // Tap top barrier to dismiss sheet immediately
        await tester.tapAt(const Offset(20, 20));
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));
        await tester.pumpAndSettle();

        // 2. Trigger Wipe Device Only, then navigate back BEFORE pendingUpload completes
        final dataTile = find.text('Local storage, backup, and reset options');
        await tester.scrollUntilVisible(
          dataTile,
          150,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.ensureVisible(dataTile);
        await tester.pump();
        await tester.tap(dataTile);
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('Reset all data'));
        await tester.pump();
        await tester.tap(find.text('Reset all data'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Wipe Device Only'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(find.text('Erase this device?'), findsOneWidget);
        await tester.tap(find.text('Erase device'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pump();

        // Pop SettingsScreen while _performDeviceWipe is awaiting finishPendingUploads()
        await tester.tap(find.byIcon(Icons.arrow_back_ios_new_rounded));
        await tester.pump(const Duration(milliseconds: 300));

        // Complete the network call AFTER SettingsScreen was disposed, then interleave runAsync + pump
        // so FakeAsync continuations inside StorageService.clearAllData()'s SQLite transaction complete before tearDown.
        pendingUpload.complete(http.Response('offline', 503));
        for (var i = 0; i < 25; i++) {
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
          await tester.pump();
        }
        await tester.pump(const Duration(milliseconds: 300));

        expect(errors, isEmpty, reason: 'Async post-dispose crash detected: $errors');
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 1));
      }, () => MockClient((_) => pendingUpload.future));
    });

    testWidgets('LunaApp lifecycle resume flushes pending sync & invalidates providers on day rollover', (tester) async {
      final serverStore = <String, dynamic>{};
      var putCount = 0;

      final today = DateTime.now().toCalendarDate();
      LunaApp.nowOverride = () => today;
      await tester.runAsync(() async {
        await StorageService.saveProfile(
          UserProfile(
            id: 'u1',
            name: 'Maya',
            averageCycleLength: 28,
            averagePeriodLength: 5,
            lastPeriodStart: today,
            createdAt: DateTime(2026, 1, 1),
          ),
        );
        await StorageService.setOnboardingComplete();
        await StorageService.setCloudSyncId('resume@luna.app');
        await StorageService.savePeriodEntry(
          PeriodEntry(id: 'offline-p1', startDate: today),
          markStart: true,
        );
        for (int i = 0; i < StorageService.maxDailyAiRequests; i++) {
          await StorageService.incrementAiRequestCount();
        }
      });
      expect(StorageService.hasPendingCloudSync(), isTrue);

      await http.runWithClient(() async {
        await tester.binding.setSurfaceSize(const Size(412, 915));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        var cycleInvalidations = 0;
        final container = ProviderContainer();
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const LunaApp(),
          ),
        );
        // Advance past SplashScreen's 2800ms timer & HomeScreen entrance animations
        await tester.pump(const Duration(milliseconds: 2900));
        await tester.pump();
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 120)));
        await tester.pump();
        await tester.pump(const Duration(seconds: 2));

        container.listen(cycleStateProvider, (_, __) => cycleInvalidations++);

        // Simulate OS pausing overnight and resuming next day
        LunaApp.nowOverride = () => today.addCalendarDays(1);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump();
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        for (var i = 0; i < 40 && StorageService.hasPendingCloudSync(); i++) {
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
          await tester.pump();
        }
        await tester.pump(const Duration(seconds: 2));

        expect(putCount, 1);
        expect(StorageService.hasPendingCloudSync(), isFalse);
        expect(serverStore['resume_at_luna_app'], isNotNull);
        expect(cycleInvalidations, greaterThanOrEqualTo(1));
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 1));
      }, () => MockClient((req) async {
            final key = req.url.pathSegments.last.replaceAll('.json', '');
            if (req.method == 'GET') {
              final v = serverStore[key];
              return http.Response(v == null ? 'null' : jsonEncode(v), 200);
            }
            if (req.method == 'PUT') {
              putCount++;
              serverStore[key] = jsonDecode(req.body);
              return http.Response(req.body, 200);
            }
            return http.Response('null', 404);
          }));
    });

    test('saveLastChatSession and clearLastChatSession respect dirty flag semantics', () async {
      await StorageService.clearCloudSyncDirty();
      expect(StorageService.hasPendingCloudSync(), isFalse);

      // Empty saves and non-dirty seed saves never mark dirty
      await StorageService.saveLastChatSession([]);
      expect(StorageService.hasPendingCloudSync(), isFalse);

      await StorageService.saveLastChatSession([
        {'text': 'Welcome!', 'isUser': false, 'time': DateTime(2026, 4, 1).toIso8601String()},
      ], markDirty: false);
      expect(StorageService.hasPendingCloudSync(), isFalse);

      // Clearing after non-dirty seed still represents an explicit chat reset mutation
      await StorageService.saveLastChatSession([
        {'text': 'My cramps feel worse', 'isUser': true, 'time': DateTime(2026, 4, 1).toIso8601String()},
      ]);
      expect(StorageService.hasPendingCloudSync(), isTrue);

      await StorageService.clearCloudSyncDirty();
      await StorageService.clearLastChatSession();
      expect(StorageService.hasPendingCloudSync(), isTrue);

      // Clearing when already empty does not re-dirty sync
      await StorageService.clearCloudSyncDirty();
      await StorageService.clearLastChatSession();
      expect(StorageService.hasPendingCloudSync(), isFalse);
    });

    testWidgets('SettingsScreen About Luna copy does not claim client-side encryption', (tester) async {
      await tester.runAsync(() async {
        await StorageService.saveProfile(
          UserProfile(
            id: 'u1',
            name: 'Maya',
            averageCycleLength: 28,
            averagePeriodLength: 5,
            createdAt: DateTime(2026, 1, 1),
          ),
        );
      });

      await http.runWithClient(() async {
        await tester.binding.setSurfaceSize(const Size(412, 915));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(_wrapWithTestRouter(const SettingsScreen()));
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));

        final aboutTile = find.text('About Luna');
        await tester.scrollUntilVisible(
          aboutTile,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.ensureVisible(aboutTile);
        await tester.pump();
        await tester.tap(aboutTile);
        await tester.pumpAndSettle();

        expect(find.textContaining('encrypted'), findsNothing);
        expect(find.textContaining('HTTPS'), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 1));
      }, () => MockClient((_) async => http.Response('null', 404)));
    });

    testWidgets('HomeScreen Day 15 unknown baseline renders calibrating state with zero Ovulation claims', (tester) async {
      final today = DateTime.now().toCalendarDate();
      final start = today.addCalendarDays(-14); // Day 15 (post-bleed)
      await tester.runAsync(() async {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool('cycle_length_unknown', true);
        await StorageService.saveProfile(
          UserProfile(
            id: 'u1',
            name: 'Maya',
            averageCycleLength: 28,
            averagePeriodLength: 5,
            lastPeriodStart: null,
            createdAt: start,
          ),
        );
        await StorageService.savePeriodEntry(PeriodEntry(id: 'p1', startDate: start));
        for (int i = 0; i < StorageService.maxDailyAiRequests; i++) {
          await StorageService.incrementAiRequestCount();
        }
      });

      await http.runWithClient(() async {
        await tester.binding.setSurfaceSize(const Size(390, 844));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              profileProvider.overrideWith((ref) => _NoSyncProfileNotifier(ref)),
            ],
            child: const MaterialApp(home: HomeScreen()),
          ),
        );
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 120)));
        await tester.pump();
        await tester.pump(const Duration(seconds: 2));

        expect(find.text('Day 15'), findsOneWidget);
        expect(find.text('CALIBRATING RHYTHM'), findsOneWidget);
        expect(find.text('Learning your unique rhythm'), findsOneWidget);
        expect(find.text('OVULATORY'), findsNothing);
        expect(find.textContaining('Ovulation'), findsNothing);
        expect(find.textContaining('Luteal'), findsNothing);
        expect(find.textContaining('LH surges'), findsNothing);

        final calibratingCardFinder = find.text('Why Luna waits before calling later phases');
        await tester.scrollUntilVisible(
          calibratingCardFinder,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        expect(find.text('Baseline calibrating · learning your rhythm'), findsOneWidget);
        expect(calibratingCardFinder, findsOneWidget);
        expect(find.textContaining('Ovulation'), findsNothing);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 1));
      }, () => MockClient((_) async => http.Response('null', 404)));
    });

    testWidgets('DailyPrescriptionCard & CycleNutritionSheet honor hasCycleAnchorProvider, calibrating state & _isFetching guard', (tester) async {
      final today = DateTime.now().toCalendarDate();
      final start = today.addCalendarDays(-14); // Day 15
      var aiCalls = 0;
      Completer<http.Response>? pendingAi;

      await tester.runAsync(() async {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool('cycle_length_unknown', true);
        await StorageService.saveProfile(
          UserProfile(
            id: 'u1',
            name: 'Maya',
            averageCycleLength: 28,
            averagePeriodLength: 5,
            lastPeriodStart: null,
            createdAt: start,
          ),
        );
        await StorageService.savePeriodEntry(PeriodEntry(id: 'p1', startDate: start));
        DeepSeekService.setApiKey('test-key-qa');
      });

      DeepSeekService.clientOverride = MockClient((req) {
        aiCalls++;
        return (pendingAi ??= Completer<http.Response>()).future;
      });

      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            profileProvider.overrideWith((ref) => _NoSyncProfileNotifier(ref)),
          ],
          child: const MaterialApp(
            home: Scaffold(
              body: Column(
                children: [
                  SizedBox(
                    height: 340,
                    child: SingleChildScrollView(
                      child: DailyPrescriptionCard(colors: PhaseConstants.neutralColors),
                    ),
                  ),
                  Expanded(child: CycleNutritionSheet()),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 120)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      // Header on CycleNutritionSheet uses periodHistory anchor even when profile.lastPeriodStart is null,
      // and surfaces Day 15 Baseline Calibrating rather than Cycle Blueprint or Ovulation.
      expect(find.text('Day 15 · Baseline Calibrating'), findsOneWidget);
      expect(find.text('Updating...'), findsOneWidget);
      expect(aiCalls, 1);

      // Tapping Refresh while background fetch is active MUST NOT fire a second overlapping DeepSeek call.
      await tester.tap(find.text('Updating...'));
      await tester.pump();
      expect(aiCalls, 1);

      // Fail in-flight request; finally block must reset _isFetching so a subsequent Refresh works.
      pendingAi!.complete(http.Response('unavailable', 503));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));
      await tester.pump();
      expect(find.text('Refresh'), findsOneWidget);

      pendingAi = Completer<http.Response>();
      await tester.tap(find.text('Refresh'));
      await tester.pump();
      expect(aiCalls, 2);

      pendingAi!.complete(http.Response('unavailable', 503));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  });
}
