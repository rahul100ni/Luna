import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:luna_app/core/constants/phase_constants.dart';
import 'package:luna_app/core/models/luna_memory_entry.dart';
import 'package:luna_app/core/models/period_entry.dart';
import 'package:luna_app/core/models/user_profile.dart';
import 'package:luna_app/core/providers/cycle_provider.dart';
import 'package:luna_app/core/services/admin_auth_service.dart';
import 'package:luna_app/core/services/cloud_ground_truth_service.dart';
import 'package:luna_app/core/services/cycle_engine.dart';
import 'package:luna_app/core/services/deepseek_service.dart';
import 'package:luna_app/core/services/google_auth_bridge.dart';
import 'package:luna_app/core/services/storage_service.dart';
import 'package:luna_app/core/services/telemetry_service.dart';
import 'package:luna_app/core/theme/luna_tokens.dart';
import 'package:luna_app/features/luna_ai/luna_ai_screen.dart';
import 'package:luna_app/features/settings/version_manager_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void _installStubFonts() {
  const fonts = [
    'google_fonts/DMSans-Light.ttf',
    'google_fonts/DMSans-Regular.ttf',
    'google_fonts/DMSans-Italic.ttf',
    'google_fonts/DMSans-Medium.ttf',
    'google_fonts/DMSans-SemiBold.ttf',
    'google_fonts/DMSans-Bold.ttf',
    'google_fonts/DMSans-ExtraBold.ttf',
    'google_fonts/CormorantGaramond-Light.ttf',
    'google_fonts/CormorantGaramond-Regular.ttf',
    'google_fonts/CormorantGaramond-Medium.ttf',
    'google_fonts/CormorantGaramond-SemiBold.ttf',
    'google_fonts/CormorantGaramond-Bold.ttf',
    'google_fonts/CormorantGaramond-Italic.ttf',
  ];
  final manifest = <Object?, Object?>{
    for (final p in fonts)
      p: <Map<Object?, Object?>>[
        <Object?, Object?>{'asset': p},
      ],
  };
  final encodedManifest = const StandardMessageCodec().encodeMessage(manifest)!;
  final stub = ByteData.sublistView(Uint8List(16));
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMessageHandler('flutter/assets', (ByteData? message) async {
    if (message == null) return null;
    final key = utf8.decode(
      message.buffer.asUint8List(message.offsetInBytes, message.lengthInBytes),
    );
    if (key == 'AssetManifest.bin') return encodedManifest;
    if (key.startsWith('google_fonts/')) return stub;
    return null;
  });
}

void main() {
  test('Version Manager preserves the installed split on both release links', () {
    const base = 'https://github.com/rahul100ni/Luna/releases/download/';
    for (final tag in ['stable-1.2.24', 'v1.2.24.1', 'v1.2.24.2', 'v1.2.25']) {
      final dir = '$base$tag/';
      final version = tag.replaceFirst('stable-', 'v');
      for (final asset in ['Luna-$version.apk', 'Luna-arm64-v8a.apk']) {
        final url = '$dir$asset';
        expect(VersionManagerScreen.apkUrlForAbi(url, Abi.androidArm64), url);
        expect(VersionManagerScreen.apkUrlForAbi(url, Abi.androidArm),
            '${dir}Luna-armeabi-v7a.apk');
        expect(VersionManagerScreen.apkUrlForAbi(url, Abi.androidX64),
            '${dir}Luna-x86_64.apk');
      }
    }
    for (final url in [
      '${base}v1.2.24.1/Luna-universal.apk',
      '${base}v1.1.24/Luna-v1.1.24.apk',
      'https://example.com/Luna-v1.2.24.apk',
    ]) {
      expect(VersionManagerScreen.apkUrlForAbi(url, Abi.androidX64), url);
    }
  });

  late Directory dbDir;

  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    GoogleFonts.config.allowRuntimeFetching = false;
    _installStubFonts();
  });

  setUp(() async {
    LunaMotion.resetForTest();
    AdminAuthService.resetForTest();
    DeepSeekService.resetForTest();
    CloudGroundTruthService.resetQueueForTest();
    GoogleAuthBridge.resetForTest();
    dbDir = await Directory.systemTemp.createTemp('luna-v1224-upgrade-');
    await databaseFactory.setDatabasesPath(dbDir.path);
  });

  tearDown(() async {
    LunaMotion.resetForTest();
    AdminAuthService.resetForTest();
    DeepSeekService.resetForTest();
    CloudGroundTruthService.resetQueueForTest();
    GoogleAuthBridge.resetForTest();
    await StorageService.closeForTest();
    if (dbDir.existsSync()) dbDir.deleteSync(recursive: true);
  });

  test('Direct DeepSeek path stays intact even when central admin gateway is configured', () async {
    SharedPreferences.setMockInitialValues({'onboarding_complete': true});
    await StorageService.init();

    AdminAuthService.gatewayBaseUrlOverride = 'https://admin.example.test';
    final requests = <Uri>[];
    final mockClient = MockClient((req) async {
      requests.add(req.url);
      if (req.url.toString().endsWith('/luna/config/apiKey.json')) {
        return http.Response(jsonEncode('sk-direct-firebase-deepseek-key'), 200);
      }
      if (req.url.toString() == 'https://api.deepseek.com/chat/completions') {
        expect(req.headers['Authorization'], 'Bearer sk-direct-firebase-deepseek-key');
        return http.Response(
          jsonEncode({
            'choices': [
              {
                'message': {'content': 'Warm reply from direct DeepSeek.'},
              }
            ],
            'usage': {'total_tokens': 42},
          }),
          200,
        );
      }
      return http.Response('unexpected ${req.url}', 404);
    });

    DeepSeekService.clientOverride = mockClient;
    await http.runWithClient(() async {
      final key = await TelemetryService.fetchRemoteApiKey();
      expect(key, 'sk-direct-firebase-deepseek-key');
      await DeepSeekService.syncApiKeyFromRemote();
      expect(DeepSeekService.apiKey, 'sk-direct-firebase-deepseek-key');

      final reply = await DeepSeekService.getChatMessage(
        userName: 'Priya',
        hasCycleAnchor: true,
        phase: CyclePhase.follicular,
        dayOfCycle: 8,
        cycleLength: 28,
        messages: const [
          {'role': 'user', 'content': 'How am I doing?'},
        ],
      );
      expect(reply, contains('Warm reply'));
    }, () => mockClient);

    expect(requests.any((u) => u.path == '/ai/chat'), isFalse);
    expect(requests.any((u) => u.host == 'api.deepseek.com'), isTrue);
  });

  testWidgets('Updater offers v1.2.24.1 over stable v1.2.24 and recognizes the installed update', (tester) async {
    SharedPreferences.setMockInitialValues({'onboarding_complete': true});
    await tester.runAsync(() => StorageService.init());

    final client = MockClient((req) async {
      if (req.url.path.endsWith('/versions')) {
        return http.Response(
          jsonEncode({
            'versions': [
              {
                'id': 'rel_12241',
                'version': 'v1.2.24.1',
                'notes': 'Shared admin auth + lossless upgrade',
                'url': 'https://github.com/rahul100ni/Luna/releases/download/v1.2.24.1/Luna-arm64-v8a.apk',
                'date': '2026-12-10T08:00:00Z',
              },
              {
                'id': 'rel_1224',
                'version': 'v1.2.24',
                'notes': 'Previous release',
                'url': 'https://github.com/rahul100ni/Luna/releases/download/stable-1.2.24/Luna-arm64-v8a.apk',
                'date': '2026-10-01T08:00:00Z',
              },
            ],
          }),
          200,
        );
      }
      return http.Response('not found', 404);
    });

    AdminAuthService.gatewayBaseUrlOverride = 'https://admin.example.test';
    AdminAuthService.clientOverride = client;

    await http.runWithClient(() async {
      // 1. Older distributed build (v1.2.24) sees v1.2.24.1 offered
      await tester.pumpWidget(
        MaterialApp(
          home: VersionManagerScreen(
            colors: PhaseConstants.neutralColors,
            onClose: () {},
            installedVersionOverride: 'v1.2.24',
          ),
        ),
      );
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.text('v1.2.24.1'), findsOneWidget);
      expect(find.text('UPDATE AVAILABLE'), findsOneWidget);
      expect(find.text('Install APK'), findsWidgets);

      // 2. Installed v1.2.24.1 stops offering itself
      await tester.pumpWidget(
        MaterialApp(
          home: VersionManagerScreen(
            key: const ValueKey('vm-installed'),
            installedVersionOverride: 'v1.2.24.1',
            colors: PhaseConstants.neutralColors,
            onClose: () {},
          ),
        ),
      );
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.text('Installed v1.2.24.1 · Select a release'), findsOneWidget);
      expect(find.text('INSTALLED'), findsOneWidget);
      expect(find.text('UPDATE AVAILABLE'), findsNothing);
      expect(find.text('Installed'), findsOneWidget);
    }, () => client);
  });

  test('Lossless upgrade from legacy v1 SQLite preserves IDs/dates/unknown vs recorded, prefs, memories, and prediction separation across restart', () async {
    final dbFile = '${dbDir.path}${Platform.pathSeparator}luna.db';
    final legacyDb = await openDatabase(
      dbFile,
      version: 1,
      onCreate: (db, _) async {
        await db.execute('''
          CREATE TABLE log_entries (
            id TEXT PRIMARY KEY,
            date TEXT NOT NULL,
            mood INTEGER,
            energyLevel INTEGER,
            flow INTEGER,
            cramps INTEGER,
            symptoms TEXT,
            notes TEXT,
            periodStarted INTEGER DEFAULT 0
          )
        ''');
        await db.insert('log_entries', {
          'id': 'leg_p1',
          'date': '2026-09-01T00:00:00.000',
          'mood': 2,
          'energyLevel': null,
          'flow': 2,
          'cramps': 1,
          'symptoms': jsonEncode(['Cramps', 'Fatigue']),
          'notes': 'Legacy day 1',
          'periodStarted': 1,
        });
        await db.insert('log_entries', {
          'id': 'leg_p2',
          'date': '2026-09-30T00:00:00.000',
          'mood': 4,
          'energyLevel': 0,
          'flow': null,
          'cramps': 0,
          'symptoms': jsonEncode([]),
          'notes': null,
          'periodStarted': 1,
        });
        await db.insert('log_entries', {
          'id': 'leg_s1',
          'date': '2026-10-05T00:00:00.000',
          'mood': null,
          'energyLevel': 3,
          'flow': null,
          'cramps': null,
          'symptoms': jsonEncode(['Headache']),
          'notes': 'Sequence check',
          'periodStarted': 0,
        });
      },
    );
    await legacyDb.close();

    SharedPreferences.setMockInitialValues({
      'onboarding_complete': true,
      'user_profile': jsonEncode({
        'id': 'u_legacy',
        'name': 'Priya',
        'averageCycleLength': 28,
        'averagePeriodLength': 5,
        'lastPeriodStart': '2026-09-30T00:00:00.000',
        'createdAt': '2026-08-01T00:00:00.000',
      }),
      'diet_preference': 'vegan',
      'cloud_sync_key': 'legacy-priya-sync-key',
      'notif_daily_checkin': true,
      'notif_period_soon': true,
      'last_chat_session': jsonEncode([
        {'text': 'My headaches come before my period', 'isUser': true, 'timestamp': '2026-10-05T10:00:00Z'},
        {'text': 'I hear you, Priya.', 'isUser': false, 'timestamp': '2026-10-05T10:00:05Z'},
      ]),
    });

    await StorageService.init();

    await StorageService.saveMemory(
      LunaMemoryEntry(
        id: 'mem_visible',
        category: LunaMemoryEntry.categoryPreference,
        content: 'Prefers ginger tea during cramps',
        createdAt: DateTime(2026, 9, 5),
      ),
    );
    await StorageService.saveMemory(
      LunaMemoryEntry(
        id: 'mem_internal',
        category: LunaMemoryEntry.categoryCommunicationMeta,
        content: 'Internal tone summary',
        createdAt: DateTime(2026, 9, 6),
      ),
    );

    // Cold restart #2
    await StorageService.closeForTest();
    await StorageService.init();

    expect(StorageService.onboardingComplete, isTrue);
    expect(StorageService.getProfile()?.name, 'Priya');
    expect(StorageService.dietPreference, 'vegan');
    expect(StorageService.getLastChatSession().length, 2);

    final periods = await StorageService.getPeriodHistory();
    expect(periods.map((e) => e.startDate).toList(), [DateTime(2026, 9, 30), DateTime(2026, 9, 1)]);

    final log1 = await StorageService.getLogForDate(DateTime(2026, 9, 1));
    final log2 = await StorageService.getLogForDate(DateTime(2026, 9, 30));
    final log3 = await StorageService.getLogForDate(DateTime(2026, 10, 5));
    expect(log1?.id, 'leg_p1');
    expect(log1?.energyLevel, isNull); // Unknown preserved as null!
    expect(log1?.symptoms, ['Cramps', 'Fatigue']);
    expect(log2?.id, 'leg_p2');
    expect(log2?.energyLevel, 0); // Recorded 0 distinct from null!
    expect(log3?.symptoms, ['Headache']);

    // Memory reconciliation: DB has 2 rows; visible memories exclude communication_meta (1 visible)
    final allDbMem = await StorageService.getMemories(limit: 200, includeMeta: true);
    final visibleMem = await StorageService.getMemories(limit: 200, includeMeta: false);
    expect(allDbMem.length, 2);
    expect(visibleMem.length, 1);
    expect(visibleMem.single.id, 'mem_visible');

    // Prediction vs recorded fact: overdue unlogged Sep 30 at Nov 5 stays overdue (nextPeriodDate null) without rewriting Sep 30,
    // while future dates remain marked as estimates
    final overdueState = CycleEngine.calculate(
      StorageService.getProfile()!,
      periodHistory: periods,
      asOf: DateTime(2026, 11, 5),
    );
    expect(overdueState.nextPeriodDate, DateTime(2026, 10, 28));
    expect(overdueState.daysUntilNextPeriod, lessThan(0));
    expect(overdueState.isPeriodOverdue, isTrue);
    expect(overdueState.phase, CyclePhase.lateLuteal);

    final futureEstimate = CycleEngine.calculateForDate(
      StorageService.getProfile()!,
      DateTime(2026, 11, 10),
      asOf: DateTime(2026, 10, 5),
      periodHistory: periods,
    );
    expect(futureEstimate?.isEstimate, isTrue);
    expect((await StorageService.getPeriodHistory()).length, 2);
  });

  testWidgets('Talk to Luna check-in default view renders comfortably above the fold without overflow across viewports', (tester) async {
    SharedPreferences.setMockInitialValues({'onboarding_complete': true});
    await tester.runAsync(() async {
      await StorageService.init();
      await StorageService.saveProfile(
        UserProfile(
          id: 'u_ui',
          name: 'Maya',
          averageCycleLength: 28,
          averagePeriodLength: 5,
          lastPeriodStart: DateTime.now().subtract(const Duration(days: 14)),
          createdAt: DateTime(2026, 1, 1),
        ),
      );
      await StorageService.savePeriodEntry(
        PeriodEntry(
          id: 'p_ui',
          startDate: DateTime.now().subtract(const Duration(days: 14)),
        ),
        markStart: true,
      );
    });

    for (final spec in <(Size, double)>[
      (const Size(393, 852), 1.0),
      (const Size(360, 740), 1.0),
      (const Size(320, 568), 1.0),
      (const Size(360, 640), 1.35),
    ]) {
      await tester.binding.setSurfaceSize(spec.$1);
      final container = ProviderContainer();
      await tester.runAsync(() async {
        container.read(profileProvider);
        await container.read(periodHistoryProvider.notifier).ready;
        await container.read(logEntriesProvider.notifier).ready;
      });
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MediaQuery(
            data: MediaQueryData(size: spec.$1, textScaler: TextScaler.linear(spec.$2)),
            child: const MaterialApp(home: LunaAiScreen()),
          ),
        ),
      );
      for (int i = 0; i < 6; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(tester.takeException(), isNull);
      expect(find.text('How are you feeling right now?'), findsOneWidget);
      expect(find.text('Talk to Luna'), findsOneWidget);
      if (spec.$1.width >= 360 && spec.$2 == 1.0) {
        final ctaBottom = tester.getBottomRight(find.text('Talk to Luna')).dy;
        expect(ctaBottom, lessThan(spec.$1.height));
      }
      container.dispose();
    }
    await tester.binding.setSurfaceSize(null);
  });
}
