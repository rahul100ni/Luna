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
import 'package:luna_app/core/models/log_entry.dart';
import 'package:luna_app/core/models/user_profile.dart';
import 'package:luna_app/core/providers/cycle_provider.dart';
import 'package:luna_app/core/services/cloud_ground_truth_service.dart';
import 'package:luna_app/core/services/cycle_engine.dart';
import 'package:luna_app/core/services/deepseek_service.dart';
import 'package:luna_app/core/services/google_auth_bridge.dart';
import 'package:luna_app/core/services/google_vault_service.dart';
import 'package:luna_app/core/services/luna_ai_orchestrator.dart';
import 'package:luna_app/core/services/storage_service.dart';
import 'package:luna_app/features/luna_ai/luna_ai_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _TestSession implements VaultAuthSession {
  @override
  final String uid;
  @override
  final String? email;
  @override
  final String? displayName = null;
  const _TestSession({required this.uid, this.email});
  @override
  Future<String?> getIdToken({bool forceRefresh = false}) async => 'tok-$uid';
}

void _installOfflineGoogleFontsAssets() {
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

Future<void> _drainUi(WidgetTester tester, {int cycles = 6}) async {
  for (int i = 0; i < cycles; i++) {
    await tester.pump(const Duration(milliseconds: 60));
    await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 40)));
  }
  await tester.pump(const Duration(milliseconds: 100));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDir;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    _installOfflineGoogleFontsAssets();
  });

  Future<void> initDb() async {
    SharedPreferences.setMockInitialValues({'onboarding_complete': true});
    tempDir = await Directory.systemTemp.createTemp('luna_p2_p0_');
    await databaseFactory.setDatabasesPath(tempDir.path);
    CloudGroundTruthService.resetQueueForTest();
    DeepSeekService.resetForTest();
    GoogleAuthBridge.resetForTest();
    GoogleVaultService.resetForTest();
    await StorageService.init();
    await StorageService.saveProfile(
      UserProfile(
        id: 'user-p2-p0',
        name: 'Ananya',
        averageCycleLength: 28,
        averagePeriodLength: 5,
        createdAt: DateTime(2025, 1, 1),
      ),
    );
  }

  tearDown(() async {
    DeepSeekService.resetForTest();
    GoogleAuthBridge.resetForTest();
    GoogleVaultService.resetForTest();
    await StorageService.closeForTest();
    try {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    } catch (_) {}
  });

  testWidgets('Issue 1: Late Chat reply cannot resurrect messages after Wipe Device Only',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(393, 852));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final container = ProviderContainer();
    addTearDown(container.dispose);

    final replyGate = Completer<void>();
    await tester.runAsync(() async {
      await initDb();
      DeepSeekService.setApiKey('mock-key');
      DeepSeekService.clientOverride = MockClient((_) async {
        await replyGate.future;
        return http.Response(
          jsonEncode({
            'choices': [
              {
                'message': {'content': 'Rest well.'}
              }
            ]
          }),
          200,
        );
      });
      await container.read(periodHistoryProvider.notifier).ready;
      await container.read(logEntriesProvider.notifier).ready;
    });

    final router = GoRouter(
      initialLocation: '/ai',
      routes: [
        GoRoute(path: '/home', builder: (_, __) => const Scaffold(body: Text('Home'))),
        GoRoute(path: '/ai', builder: (_, __) => const LunaAiScreen(resume: 'true')),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await _drainUi(tester, cycles: 4);

    await tester.enterText(find.byType(TextField).last, 'I have a headache today');
    await tester.pump();
    await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
    await _drainUi(tester, cycles: 2);

    // Leave Chat and run Wipe Device Only before reply arrives
    router.go('/home');
    await _drainUi(tester, cycles: 2);
    await tester.runAsync(() => StorageService.clearAllDeviceData(recoveryDirOverride: tempDir));
    expect(StorageService.getLastChatSession(), isEmpty);

    // Complete delayed reply -> must NOT write back to wiped guest scope
    replyGate.complete();
    await _drainUi(tester, cycles: 4);
    expect(StorageService.getProfile(), isNull);
    expect(StorageService.getLastChatSession(), isEmpty);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 200));
  });

  test('Issue 2: Disconnect A then connect unseen B isolates B without copying A history', () async {
    await initDb();
    const sessA = _TestSession(uid: 'uid-a-disc', email: 'a@example.com');
    const sessB = _TestSession(uid: 'uid-b-new', email: 'b@example.com');

    await StorageService.saveLogEntry(
      LogEntry(
        id: 'log-a-priv',
        date: DateTime(2026, 12, 10),
        symptoms: const ['Headache'],
      ),
    );

    final putBodies = <String, Map<String, dynamic>>{};
    await http.runWithClient(() async {
      await GoogleVaultService.connectAndPrepare(sessA);
      await GoogleVaultService.disconnectKeepLocal();
      expect(StorageService.googleVaultUid, isNull);
      expect(StorageService.googleVaultEmail, isNull);

      final prepB = await GoogleVaultService.connectAndPrepare(sessB);
      expect(prepB.disposition, GoogleConnectDisposition.needsSetup);
      expect(StorageService.activeScope, StorageService.uidScope(sessB.uid));
      expect(StorageService.getProfile(), isNull);
      expect(putBodies.containsKey(sessB.uid), isFalse);
    }, () => MockClient((req) async {
      if (req.method == 'GET') return http.Response('null', 404);
      if (req.method == 'PUT') {
        final body = jsonDecode(req.body) as Map<String, dynamic>;
        putBodies[body['owner_uid']?.toString() ?? ''] = body;
        return http.Response(jsonEncode(body), 200);
      }
      return http.Response('null', 404);
    }));
  });

  testWidgets('Issue 3: Delayed Chat reply preserves newer Science-to-Chat messages (3 -> 4)',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(393, 852));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final container = ProviderContainer();
    addTearDown(container.dispose);

    final replyGate = Completer<void>();
    await tester.runAsync(() async {
      await initDb();
      DeepSeekService.setApiKey('mock-key');
      DeepSeekService.clientOverride = MockClient((_) async {
        await replyGate.future;
        return http.Response(
          jsonEncode({
            'choices': [
              {
                'message': {'content': 'Chat answer.'}
              }
            ]
          }),
          200,
        );
      });
      await container.read(periodHistoryProvider.notifier).ready;
      await container.read(logEntriesProvider.notifier).ready;
    });

    final router = GoRouter(
      initialLocation: '/ai',
      routes: [
        GoRoute(path: '/home', builder: (_, __) => const Scaffold(body: Text('Home'))),
        GoRoute(path: '/ai', builder: (_, __) => const LunaAiScreen(resume: 'true')),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await _drainUi(tester, cycles: 4);

    await tester.enterText(find.byType(TextField).last, 'First question');
    await tester.pump();
    await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
    await _drainUi(tester, cycles: 2);

    router.go('/home');
    await _drainUi(tester, cycles: 2);

    // Seed Science-to-Chat while first Chat reply is still in flight -> 3 messages
    await tester.runAsync(() => StorageService.seedScienceExchangeInChat(
          turnId: 'sci-1',
          question: 'Science Q',
          answer: 'Science A',
        ));
    expect(StorageService.getLastChatSession().length, 3);

    replyGate.complete();
    await _drainUi(tester, cycles: 4);

    final finalChat = StorageService.getLastChatSession();
    expect(finalChat.length, 4);
    expect(finalChat.any((m) => m['text'] == 'Science Q'), isTrue);
    expect(finalChat.any((m) => m['text'] == 'Science A'), isTrue);
    expect(finalChat.any((m) => m['text'] == 'Chat answer.'), isTrue);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 200));
  });

  testWidgets('Issue 4: Undo ignores concurrent unrelated writes and preserves later period edits',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(393, 852));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final container = ProviderContainer();
    addTearDown(container.dispose);

    final replyGate = Completer<void>();
    final today = DateTime.now().toCalendarDate();
    final twoDaysAgo = today.addCalendarDays(-2);
    await tester.runAsync(() async {
      await initDb();
      DeepSeekService.setApiKey('mock-key');
      DeepSeekService.clientOverride = MockClient((_) async {
        await replyGate.future;
        return http.Response(
          jsonEncode({
            'choices': [
              {
                'message': {'content': 'Noted.'}
              }
            ]
          }),
          200,
        );
      });
      await container.read(periodHistoryProvider.notifier).ready;
      await container.read(logEntriesProvider.notifier).ready;
    });

    final router = GoRouter(
      initialLocation: '/ai',
      routes: [GoRoute(path: '/ai', builder: (_, __) => const LunaAiScreen(resume: 'true'))],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await _drainUi(tester, cycles: 4);

    await tester.enterText(find.byType(TextField).last, 'I have a headache today');
    await tester.pump();
    await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
    await _drainUi(tester, cycles: 2);

    // Concurrent write to 2 days earlier while reply is in flight
    await tester.runAsync(() async {
      await container.read(logEntriesProvider.notifier).addEntry(
            LogEntry(
              id: 'concurrent-2d',
              date: twoDaysAgo,
              symptoms: const ['Fatigue'],
              energyLevel: 3,
            ),
          );
    });
    replyGate.complete();
    await _drainUi(tester, cycles: 6);

    final undoFinder = find.text('Undo').last;
    await tester.ensureVisible(undoFinder);
    await tester.tap(undoFinder);
    await _drainUi(tester, cycles: 5);

    final concurrentLog = await tester.runAsync(() => StorageService.getLogForDate(twoDaysAgo));
    expect(concurrentLog, isNotNull);
    expect(concurrentLog!.symptoms, contains('Fatigue'));
    expect(concurrentLog.energyLevel, 3);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 200));
  });

  test('Issue 5: Chat opt-outs, retracted spotting, resolved symptoms, and work-mood produce zero unwanted records',
      () async {
    await initDb();
    final container = ProviderContainer();
    addTearDown(container.dispose);
    await container.read(periodHistoryProvider.notifier).ready;
    await container.read(logEntriesProvider.notifier).ready;

    final orch = LunaAiOrchestrator();
    final exec = ProviderContainerLunaActionExecutor(container);
    final refDate = DateTime(2026, 12, 13);

    Future<void> run(String text) async {
      final plan = await orch.planTurn(
        userText: text,
        referenceDate: refDate,
        executor: exec,
      );
      await orch.executePlan(plan: plan, executor: exec);
    }

    await run('Please do not log this, I have cramps');
    await run('Don’t save anything. I have a headache today');
    await run('My cramps are gone');
    await run('I no longer have a headache');
    await run('I feel good about work');

    expect(await StorageService.getLogEntries(limit: 50), isEmpty);
    expect(await StorageService.getPeriodHistory(), isEmpty);

    await run('I thought my period started yesterday but it was only spotting');
    expect(await StorageService.getPeriodHistory(), isEmpty);
    final yLog = await StorageService.getLogForDate(refDate.addCalendarDays(-1));
    expect(yLog?.flow, FlowLevel.spotting);
  });
}
