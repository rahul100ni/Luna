import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:luna_app/core/constants/phase_constants.dart';
import 'package:luna_app/core/models/log_entry.dart';
import 'package:luna_app/core/models/user_profile.dart';
import 'package:luna_app/core/services/admin_auth_service.dart';
import 'package:luna_app/core/services/deepseek_service.dart';
import 'package:luna_app/core/services/storage_service.dart';
import 'package:luna_app/core/services/telemetry_service.dart';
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

Future<void> _settle(WidgetTester tester, {int steps = 14}) async {
  for (var i = 0; i < steps; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
    await tester.pump(const Duration(milliseconds: 40));
  }
  await tester.pump(const Duration(milliseconds: 120));
}

Future<void> _tapPinDigits(WidgetTester tester, String pin) async {
  for (final ch in pin.split('')) {
    final keyFinder = find.byKey(ValueKey('admin-pin-key-$ch'));
    await tester.ensureVisible(keyFinder);
    await tester.tap(keyFinder);
    await tester.pump(const Duration(milliseconds: 20));
  }
}

Future<({Process process, int port, Directory dir})> _startGatewayWithState(
  Map<String, dynamic> initialState,
) async {
  final dir = await Directory.systemTemp.createTemp('luna-ai-tel-test-');
  final stateFile = '${dir.path}${Platform.pathSeparator}state.json';
  await File(stateFile).writeAsString(jsonEncode(initialState));
  final runnerScript = '${dir.path}${Platform.pathSeparator}runner.js';
  final gatewayModule = File('backend/admin_gateway/src/gateway.js')
      .absolute
      .path
      .replaceAll(r'\', r'\\');
  final serverModule = File('backend/admin_gateway/src/server.js')
      .absolute
      .path
      .replaceAll(r'\', r'\\');
  final stateEscaped = stateFile.replaceAll(r'\', r'\\');

  await File(runnerScript).writeAsString('''
const { AdminGateway, FileStateStore } = require('$gatewayModule');
const { createNodeHttpServer } = require('$serverModule');
const store = new FileStateStore('$stateEscaped');
const gw = new AdminGateway({
  store,
  hmacSecret: 'test-ai-telemetry-hmac-secret-123456',
});
const server = createNodeHttpServer(gw);
server.listen(0, '127.0.0.1', () => {
  const addr = server.address();
  console.log('PORT:' + addr.port);
});
''');

  final proc = await Process.start('node', [runnerScript]);
  var port = 0;
  await for (final line in proc.stdout.transform(utf8.decoder).transform(const LineSplitter())) {
    if (line.startsWith('PORT:')) {
      port = int.parse(line.substring(5).trim());
      break;
    }
  }
  return (process: proc, port: port, dir: dir);
}

void main() {
  late Directory dbDir;
  HttpOverrides? savedHttpOverrides;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    GoogleFonts.config.allowRuntimeFetching = false;
    savedHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    _installStubFonts();
    dbDir = await Directory.systemTemp.createTemp('luna-ai-tel-db-');
    databaseFactory.setDatabasesPath(dbDir.path);
  });

  tearDownAll(() async {
    HttpOverrides.global = savedHttpOverrides;
    try {
      await dbDir.delete(recursive: true);
    } catch (_) {}
  });

  tearDown(() async {
    await StorageService.closeForTest();
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await StorageService.init();
    DeepSeekService.resetForTest();
    AdminAuthService.resetForTest();
    TelemetryService.clientOverride = MockClient((_) async => http.Response('{}', 200));
    VersionManagerScreen.rtdbClientOverride = MockClient((_) async => http.Response('{}', 200));
    await StorageService.saveProfile(
      UserProfile(
        id: 'test-user-1',
        name: 'Lea',
        averageCycleLength: 28,
        averagePeriodLength: 5,
        lastPeriodStart: DateTime(2026, 12, 8),
        createdAt: DateTime(2026, 1, 1),
      ),
    );
    await StorageService.setOnboardingComplete();
  });

  test('Cold-start empty cache syncs remote key and 401 refreshes key once automatically', () async {
    int fetchCount = 0;
    DeepSeekService.remoteKeyFetchOverride = () async {
      fetchCount++;
      return fetchCount == 1
          ? 'sk-initial-key-1111111111111111'
          : 'sk-rotated-key-2222222222222222';
    };

    final seenAuths = <String>[];
    DeepSeekService.clientOverride = MockClient((req) async {
      final auth = req.headers['Authorization'] ?? '';
      seenAuths.add(auth);
      if (auth == 'Bearer sk-initial-key-1111111111111111') {
        // First request fails with 401 on subsequent stale-key test; succeed on cold start!
        if (seenAuths.length == 1) {
          return http.Response(
            jsonEncode({
              'choices': [
                {'message': {'content': 'Warm check-in reply on cold start.'}},
              ],
              'usage': {'total_tokens': 120, 'prompt_tokens': 80, 'completion_tokens': 40},
            }),
            200,
          );
        }
        return http.Response('{"error":{"message":"invalid key"}}', 401);
      }
      if (auth == 'Bearer sk-rotated-key-2222222222222222') {
        return http.Response(
          jsonEncode({
            'choices': [
              {'message': {'content': 'Recovered seamlessly with fresh key.'}},
            ],
            'usage': {'total_tokens': 95, 'prompt_tokens': 65, 'completion_tokens': 30},
          }),
          200,
        );
      }
      return http.Response('Unauthorized', 401);
    });

    // 1. Empty cache -> fetches remote key before posting
    expect(DeepSeekService.hasApiKey, isFalse);
    final res1 = await DeepSeekService.getChatMessageWithStatus(
      userName: 'Lea',
      hasCycleAnchor: true,
      phase: CyclePhase.menstrual,
      dayOfCycle: 3,
      cycleLength: 28,
      messages: const [
        {'role': 'user', 'content': 'Feeling tired today'},
      ],
    );
    expect(res1.ok, isTrue);
    expect(res1.text, 'Warm check-in reply on cold start.');
    expect(fetchCount, 1);
    expect(DeepSeekService.apiKey, 'sk-initial-key-1111111111111111');

    // 2. Stale key gets 401 -> forces refresh -> retries once with rotated key -> succeeds!
    final res2 = await DeepSeekService.getChatMessageWithStatus(
      userName: 'Lea',
      hasCycleAnchor: true,
      phase: CyclePhase.menstrual,
      dayOfCycle: 3,
      cycleLength: 28,
      messages: const [
        {'role': 'user', 'content': 'Still feeling low'},
      ],
    );
    expect(res2.ok, isTrue);
    expect(res2.text, 'Recovered seamlessly with fresh key.');
    expect(fetchCount, 2);
    expect(DeepSeekService.lastDiagnostics.refreshedKey, isTrue);
    expect(DeepSeekService.apiKey, 'sk-rotated-key-2222222222222222');

    // 3. Deliberate outage (402 billing) surfaces explicit failure without leaking API key
    DeepSeekService.clientOverride = MockClient((_) async => http.Response('{"error":"quota"}', 402));
    final failChat = await DeepSeekService.getChatMessageWithStatus(
      userName: 'Lea',
      hasCycleAnchor: true,
      phase: CyclePhase.menstrual,
      dayOfCycle: 3,
      cycleLength: 28,
      messages: const [
        {'role': 'user', 'content': 'How am I doing?'},
      ],
    );
    expect(failChat.ok, isFalse);
    expect(failChat.statusCode, 402);
    expect(failChat.errorReason, isNotNull);
    expect(failChat.errorReason!.contains('sk-'), isFalse);

    final failMood = await DeepSeekService.getMoodResponse(
      userName: 'Lea',
      hasCycleAnchor: true,
      phase: CyclePhase.menstrual,
      dayOfCycle: 3,
      cycleLength: 28,
      mood: MoodLevel.low,
    );
    expect(failMood.isFallback, isTrue);
    expect(failMood.errorReason, isNotNull);
  });

  test('TelemetryService.aggregateEvents separates Today, Trailing 7 Days, All-Time, and rejects bad rows', () {
    final nowLocal = DateTime(2026, 12, 11, 14, 0);
    final todayEarly = DateTime(2026, 12, 11, 0, 5);
    final threeDaysAgo = DateTime(2026, 12, 8, 12, 0);
    final sixDaysAgo = DateTime(2026, 12, 5, 9, 0);
    final tenDaysAgo = DateTime(2026, 12, 1, 12, 0);
    final twoMonthsAgo = DateTime(2026, 10, 5, 12, 0);

    final metrics = TelemetryService.aggregateEvents(
      {
        'ev_today_1': {
          'timestamp': todayEarly.toUtc().millisecondsSinceEpoch,
          'date': '2026-12-11',
          'tokens': 500,
          'promptTokens': 300,
          'completionTokens': 200,
        },
        'ev_today_legacy_no_ts': {
          'date': '2026-12-11',
          'tokens': 250,
        },
        'ev_week_1': {
          'timestamp': threeDaysAgo.toUtc().millisecondsSinceEpoch,
          'tokens': 1000,
        },
        'ev_week_edge': {
          'timestamp': sixDaysAgo.toUtc().millisecondsSinceEpoch,
          'tokens': 400,
        },
        'ev_old_10d': {
          'timestamp': tenDaysAgo.toUtc().millisecondsSinceEpoch,
          'tokens': 50000,
        },
        'ev_old_2m': {
          'timestamp': twoMonthsAgo.toUtc().millisecondsSinceEpoch,
          'tokens': 2150000,
        },
        'ev_bad_zero': {'tokens': 0, 'date': '2026-12-11'},
        'ev_bad_type': 'corrupt_string',
      },
      nowOverride: nowLocal,
    );

    expect(metrics.isAvailable, isTrue);
    expect(metrics.todayTokens, 750);
    expect(metrics.todayRequests, 2);
    expect(metrics.weekTokens, 2150);
    expect(metrics.weekRequests, 4);
    expect(metrics.totalTokens, 2202150);
    expect(metrics.totalRequests, 6);
    expect(metrics.weekTokens, isNot(metrics.totalTokens));
  });

  testWidgets('VersionManager Admin shows Configured/maskedKey, Not configured, Unable to check & accurate metrics', (tester) async {
    final nowUtc = DateTime.now().toUtc();
    final twoWeeksAgo = nowUtc.subtract(const Duration(days: 14));
    late ({Process process, int port, Directory dir}) gw;
    await tester.runAsync(() async {
      gw = await _startGatewayWithState({
        'versions': {
          'v_1': {
            'version': 'v1.2.24',
            'notes': 'Beta',
            'url': 'https://example.com/luna.apk',
            'date': nowUtc.toIso8601String(),
          },
        },
        'apiKey': 'sk-configured-key-9876543210wxyz',
        'telemetryEvents': {
          'e1': {
            'timestamp': nowUtc.millisecondsSinceEpoch,
            'tokens': 1200,
          },
          'e2': {
            'timestamp': twoWeeksAgo.millisecondsSinceEpoch,
            'tokens': 500000,
          },
        },
        'rateLimits': {},
      });
    });

    VersionManagerScreen.rtdbClientOverride = MockClient((_) async => http.Response(
          jsonEncode({
            'rtdb_v1': {
              'version': 'v1.2.24-rtdb-fallback',
              'description': 'Direct RTDB fallback',
              'url': 'https://example.com/fallback.apk',
              'date': nowUtc.toIso8601String(),
            },
          }),
          200,
        ));

    try {
      AdminAuthService.gatewayBaseUrlOverride = 'http://127.0.0.1:${gw.port}';
      await tester.binding.setSurfaceSize(const Size(393, 851));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        MaterialApp(
          home: VersionManagerScreen(
            colors: PhaseConstants.getPhaseInfo(CyclePhase.menstrual).colors,
            onClose: () {},
          ),
        ),
      );
      await _settle(tester);

      // 5 taps to open Setup PIN, create 042190 -> verify Admin Console
      final titleFinder = find.text('Luna Updates');
      for (var i = 0; i < 5; i++) {
        await tester.tap(titleFinder);
        await tester.pump(const Duration(milliseconds: 25));
      }
      await _settle(tester);

      await _tapPinDigits(tester, '042190');
      await _settle(tester);
      await _tapPinDigits(tester, '042190');
      await _settle(tester);

      // Verify Admin AI Key card shows Configured + masked suffix (NEVER plaintext) and accurate Today != Week != All-Time
      await _settle(tester, steps: 10);
      expect(find.text('Configured', skipOffstage: false), findsOneWidget);
      expect(find.textContaining('sk-••••wxyz', skipOffstage: false), findsOneWidget);
      expect(find.textContaining('9876543210', skipOffstage: false), findsNothing);
      expect(find.text('1.2K'), findsAtLeastNWidgets(2)); // Today & Week == 1.2K
      expect(find.text('501.2K'), findsOneWidget); // All-time == 501.2K

      // Tapping Save without typing a replacement key leaves server key intact
      ScaffoldMessenger.of(tester.element(find.text('Luna Updates'))).clearSnackBars();
      await tester.pump();
      await tester.ensureVisible(find.text('Replace Server Key'));
      await tester.tap(find.text('Replace Server Key'));
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('Configured'), findsOneWidget);
      expect(find.textContaining('kept unchanged'), findsOneWidget);
      late AiConfigStatusResult recheck;
      await tester.runAsync(() async {
        recheck = await AdminAuthService.fetchAiConfigStatusResult();
      });
      expect(recheck.hasApiKey, isTrue);
      expect(recheck.maskedKey, 'sk-••••wxyz');

      // Gateway outage (502 / connection failure) produces Unable to check + Retry, Usage unavailable, AND public version fallback via RTDB!
      AdminAuthService.clientOverride = MockClient(
        (_) async => http.Response('{"error":"gateway unavailable"}', 502),
      );
      await tester.tap(find.byTooltip('Refresh releases'));
      await _settle(tester);
      await tester.drag(find.byType(ListView), const Offset(0, 600));
      await tester.pump();
      expect(find.text('Unable to check', skipOffstage: false), findsOneWidget);
      expect(find.textContaining('Unable to load usage metrics', skipOffstage: false), findsOneWidget);
      await tester.drag(find.byType(ListView), const Offset(0, -600));
      await tester.pump();
      expect(find.textContaining('v1.2.24-rtdb-fallback', skipOffstage: false), findsOneWidget);
    } finally {
      await tester.runAsync(() async {
        gw.process.kill(ProcessSignal.sigkill);
        try {
          await gw.dir.delete(recursive: true);
        } catch (_) {}
      });
      VersionManagerScreen.rtdbClientOverride = null;
      TelemetryService.clientOverride = null;
    }
  });

  testWidgets('VersionManager Admin shows Not configured when empty and saves new key locally + remotely', (tester) async {
    late ({Process process, int port, Directory dir}) gw;
    await tester.runAsync(() async {
      gw = await _startGatewayWithState({
        'versions': {},
        'apiKey': '',
        'telemetryEvents': {},
        'rateLimits': {},
      });
    });

    try {
      AdminAuthService.gatewayBaseUrlOverride = 'http://127.0.0.1:${gw.port}';
      await tester.binding.setSurfaceSize(const Size(393, 851));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        MaterialApp(
          home: VersionManagerScreen(
            colors: PhaseConstants.getPhaseInfo(CyclePhase.menstrual).colors,
            onClose: () {},
          ),
        ),
      );
      await _settle(tester);

      final titleFinder = find.text('Luna Updates');
      for (var i = 0; i < 5; i++) {
        await tester.tap(titleFinder);
        await tester.pump(const Duration(milliseconds: 25));
      }
      await _settle(tester);

      await _tapPinDigits(tester, '042190');
      await _settle(tester);
      await _tapPinDigits(tester, '042190');
      await _settle(tester);

      expect(find.text('Not configured', skipOffstage: false), findsOneWidget);
      expect(DeepSeekService.hasApiKey, isFalse);

      await tester.enterText(find.byType(TextField).first, 'sk-brand-new-secret-key-5555abcd');
      await tester.ensureVisible(find.text('Save Key to Server'));
      await tester.tap(find.text('Save Key to Server'));
      await _settle(tester);

      expect(find.text('Configured'), findsOneWidget);
      expect(find.textContaining('sk-••••abcd'), findsOneWidget);
      expect(DeepSeekService.apiKey, 'sk-brand-new-secret-key-5555abcd');
    } finally {
      await tester.runAsync(() async {
        gw.process.kill(ProcessSignal.sigkill);
        try {
          await gw.dir.delete(recursive: true);
        } catch (_) {}
      });
      VersionManagerScreen.rtdbClientOverride = null;
      TelemetryService.clientOverride = null;
    }
  });
}
