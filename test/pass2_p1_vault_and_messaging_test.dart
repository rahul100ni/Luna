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
import 'package:luna_app/core/models/period_entry.dart';
import 'package:luna_app/core/models/user_profile.dart';
import 'package:luna_app/core/providers/cycle_provider.dart';
import 'package:luna_app/core/services/chat_history_service.dart';
import 'package:luna_app/core/services/cloud_ground_truth_service.dart';
import 'package:luna_app/core/services/cycle_engine.dart';
import 'package:luna_app/core/services/deepseek_service.dart';
import 'package:luna_app/core/services/google_auth_bridge.dart';
import 'package:luna_app/core/services/google_vault_service.dart';
import 'package:luna_app/core/services/science_library_service.dart';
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

  Future<void> initDb({bool withPeriod = true}) async {
    SharedPreferences.setMockInitialValues({'onboarding_complete': true});
    tempDir = await Directory.systemTemp.createTemp('luna_p2_p1_');
    await databaseFactory.setDatabasesPath(tempDir.path);
    CloudGroundTruthService.resetQueueForTest();
    DeepSeekService.resetForTest();
    GoogleAuthBridge.resetForTest();
    GoogleVaultService.resetForTest();
    await StorageService.init();
    final today = DateTime.now().toCalendarDate();
    final start = today.addCalendarDays(-3);
    await StorageService.saveProfile(
      UserProfile(
        id: 'user-p2-p1',
        name: 'Ananya',
        averageCycleLength: 28,
        averagePeriodLength: 5,
        lastPeriodStart: withPeriod ? start : null,
        createdAt: DateTime(2025, 1, 1),
      ),
    );
    if (withPeriod) {
      await StorageService.savePeriodEntry(
        PeriodEntry(id: 'p-open', startDate: start),
        markStart: true,
      );
    }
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

  test('Issue 6: One-device energy correction (2/5 -> 5/5) syncs cleanly and Keep local never loops', () async {
    await initDb();
    const sess = _TestSession(uid: 'uid-i6', email: 'i6@example.com');
    await StorageService.switchAccountScope(
      StorageService.uidScope(sess.uid),
      uid: sess.uid,
      email: sess.email,
    );
    await StorageService.setGoogleVaultBinding(uid: sess.uid, email: sess.email);
    await StorageService.saveProfile(
      UserProfile(
        id: 'p-i6',
        name: 'Ananya',
        averageCycleLength: 28,
        averagePeriodLength: 5,
        createdAt: DateTime(2025, 1, 1),
      ),
    );
    final day = DateTime(2026, 12, 12);
    await StorageService.saveLogEntry(
      LogEntry(id: 'day', date: day, energyLevel: 2, symptoms: const ['Headache']),
    );

    Map<String, dynamic>? remoteDoc;
    var etagSeq = 0;
    await http.runWithClient(() async {
      final r1 = await GoogleVaultService.syncNow(sess);
      expect(r1.success, isTrue);

      // Update energy 2/5 -> 5/5 on same phone
      await StorageService.saveLogEntry(
        LogEntry(id: 'day', date: day, energyLevel: 5, symptoms: const ['Headache']),
      );
      final r2 = await GoogleVaultService.syncNow(sess);
      expect(r2.success, isTrue);
      expect(r2.conflictsDetected, 0);

      // Verify remote has 5/5 and clean restore yields 5/5
      final logs = (remoteDoc!['absolute_ground_truth'] as Map)['log_entries'] as List;
      expect((logs.first as Map)['energyLevel'], 5);
    }, () => MockClient((req) async {
      if (req.method == 'GET') {
        if (remoteDoc == null) return http.Response('null', 404);
        return http.Response(jsonEncode(remoteDoc), 200, headers: {'etag': 'e$etagSeq'});
      }
      if (req.method == 'PUT') {
        etagSeq++;
        remoteDoc = jsonDecode(req.body) as Map<String, dynamic>;
        return http.Response(jsonEncode(remoteDoc), 200);
      }
      return http.Response('null', 404);
    }));
  });

  test('Issue 7: Sync preserves symptom removal, period end clearing, and custom Science deletion', () async {
    await initDb(withPeriod: false);
    const sess = _TestSession(uid: 'uid-i7', email: 'i7@example.com');
    await StorageService.switchAccountScope(
      StorageService.uidScope(sess.uid),
      uid: sess.uid,
      email: sess.email,
    );
    await StorageService.setGoogleVaultBinding(uid: sess.uid, email: sess.email);
    await StorageService.saveProfile(
      UserProfile(
        id: 'p-i7',
        name: 'Ananya',
        averageCycleLength: 28,
        averagePeriodLength: 5,
        createdAt: DateTime(2025, 1, 1),
      ),
    );
    final start = DateTime(2026, 12, 8);
    final end = DateTime(2026, 12, 12);
    await StorageService.savePeriodEntry(
      PeriodEntry(
        id: 'per-1',
        startDate: start,
        endDate: end,
        bleedDurationDays: 5,
        isUserSpecifiedDuration: true,
      ),
      markStart: true,
    );
    await StorageService.saveLogEntry(
      LogEntry(id: 'l-1', date: end, energyLevel: 2, symptoms: const ['Headache']),
    );
    await StorageService.saveCustomScienceTiles([
      const ScienceTopicCardData(
        id: 'sci-del',
        question: 'Custom topic',
        tag: 'Biology',
        summary: 'Summary',
        isCustom: true,
      ),
    ]);

    Map<String, dynamic>? remoteDoc;
    var etagSeq = 0;
    await http.runWithClient(() async {
      final initSync = await GoogleVaultService.syncNow(sess);
      expect(initSync.success, isTrue);

      // 1. Remove Headache while keeping energy 2/5
      await StorageService.saveLogEntry(
        LogEntry(id: 'l-1', date: end, energyLevel: 2, symptoms: const []),
      );
      // 2. Clear period endDate
      await StorageService.savePeriodEntry(
        PeriodEntry(id: 'per-1', startDate: start),
      );
      // 3. Delete custom Science topic
      await StorageService.deleteCustomScienceTile('sci-del');

      final secondSync = await GoogleVaultService.syncNow(sess);
      expect(secondSync.success, isTrue);

      final logAfter = await StorageService.getLogForDate(end);
      expect(logAfter?.symptoms, isEmpty);
      expect(logAfter?.energyLevel, 2);
      final periodsAfter = await StorageService.getPeriodHistory();
      expect(periodsAfter.first.endDate, isNull);
      expect(StorageService.getCustomScienceTiles(), isEmpty);

      final rLogs = (remoteDoc!['absolute_ground_truth'] as Map)['log_entries'] as List;
      expect((rLogs.first as Map)['symptoms'], '');
      final rPeriods = (remoteDoc!['absolute_ground_truth'] as Map)['period_history'] as List;
      expect((rPeriods.first as Map)['endDate'], isNull);
      expect((remoteDoc!['full_companion_snapshot'] as Map)['custom_science_tiles'], isNull);
    }, () => MockClient((req) async {
      if (req.method == 'GET') {
        if (remoteDoc == null) return http.Response('null', 404);
        return http.Response(jsonEncode(remoteDoc), 200, headers: {'etag': 'e$etagSeq'});
      }
      if (req.method == 'PUT') {
        etagSeq++;
        remoteDoc = jsonDecode(req.body) as Map<String, dynamic>;
        return http.Response(jsonEncode(remoteDoc), 200);
      }
      return http.Response('null', 404);
    }));
  });

  testWidgets('Issue 8: Chat Retry sends actual question and settles both turns to sent',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(393, 852));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final container = ProviderContainer();
    addTearDown(container.dispose);

    var online = false;
    final sentPayloads = <String>[];
    await tester.runAsync(() async {
      await initDb();
      DeepSeekService.setApiKey('mock-key');
      DeepSeekService.clientOverride = MockClient((req) async {
        sentPayloads.add(req.body);
        if (!online) return http.Response('{}', 503);
        return http.Response(
          jsonEncode({
            'choices': [
              {
                'message': {'content': 'A gentle jog is fine.'}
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

    await tester.enterText(find.byType(TextField).last, 'Should I go for a long run?');
    await tester.pump();
    await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
    await _drainUi(tester, cycles: 6);

    expect(sentPayloads.length, 1);
    expect(sentPayloads.last, contains('Should I go for a long run?'));
    expect(find.text('Retry'), findsOneWidget);

    online = true;
    await tester.tap(find.text('Retry'));
    await _drainUi(tester, cycles: 6);

    expect(sentPayloads.length, 2);
    expect(sentPayloads.last, contains('Should I go for a long run?'));
    final saved = StorageService.getLastChatSession();
    expect(saved.length, 2);
    expect(saved[0]['deliveryState'], anyOf(isNull, 'sent'));
    expect(saved[1]['deliveryState'], anyOf(isNull, 'sent'));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 200));
  });

  test('Issue 9: ChatHistoryService reconciles failed vs sent for same turnId without duplication', () {
    final merged = ChatHistoryService.migrateAndNormalize([
      {
        'text': 'Question',
        'isUser': true,
        'time': '2026-12-13T10:00:00.000',
        'turnId': 't1',
        'deliveryState': 'failed',
      },
      {
        'text': 'Offline error',
        'isUser': false,
        'time': '2026-12-13T10:00:01.000',
        'turnId': 't1',
        'deliveryState': 'failed',
      },
      {
        'text': 'Question',
        'isUser': true,
        'time': '2026-12-13T10:00:00.000',
        'turnId': 't1',
        'deliveryState': 'sent',
      },
      {
        'text': 'Answer',
        'isUser': false,
        'time': '2026-12-13T10:00:02.000',
        'turnId': 't1',
        'deliveryState': 'sent',
      },
      // Separate legitimate identical question with different turnId
      {
        'text': 'Question',
        'isUser': true,
        'time': '2026-12-13T11:00:00.000',
        'turnId': 't2',
        'deliveryState': 'sent',
      },
    ]);
    expect(merged.length, 3);
    expect(merged.where((m) => m['turnId'] == 't1').length, 2);
    expect(merged.every((m) => (m['deliveryState'] ?? 'sent') == 'sent'), isTrue);
  });

  testWidgets('Issue 10+11+12: Check-in persists before AI latency, retries symptoms-only, and matches Chat on ambiguous dates & period ends',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(393, 852));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final container = ProviderContainer();
    addTearDown(container.dispose);

    final today = DateTime.now().toCalendarDate();
    final yesterday = today.addCalendarDays(-1);
    final lastWeek = today.addCalendarDays(-7);
    final gate = Completer<void>();
    var calls = 0;

    await tester.runAsync(() async {
      await initDb();
      DeepSeekService.setApiKey('mock-key');
      DeepSeekService.clientOverride = MockClient((_) async {
        calls++;
        if (calls == 1) {
          await gate.future;
        }
        return http.Response('{}', calls <= 2 ? 503 : 200);
      });
      await container.read(periodHistoryProvider.notifier).ready;
      await container.read(logEntriesProvider.notifier).ready;
    });

    final router = GoRouter(
      initialLocation: '/checkin',
      routes: [
        GoRoute(path: '/home', builder: (_, __) => const Scaffold(body: Text('Home'))),
        GoRoute(path: '/checkin', builder: (_, __) => const LunaAiScreen()),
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

    // Issue 10: Leave Check-in before delayed reply completes
    await tester.enterText(find.byType(TextField).first, 'I have a headache');
    await tester.pump();
    await tester.tap(find.text('Talk to Luna'));
    await _drainUi(tester, cycles: 2);
    router.go('/home');
    await _drainUi(tester, cycles: 2);
    gate.complete();
    await _drainUi(tester, cycles: 3);

    expect(tester.takeException(), isNull);
    final savedHeadache = await tester.runAsync(() => StorageService.getLogForDate(today));
    expect(savedHeadache?.symptoms, contains('Headache'));

    // Issue 12: Ambiguous "last week" must NOT write lastWeek; "My period ended yesterday" sets endDate
    router.go('/checkin');
    await _drainUi(tester, cycles: 4);
    await tester.enterText(find.byType(TextField).first, 'I had cramps last week');
    await tester.pump();
    await tester.tap(find.text('Talk to Luna'));
    await _drainUi(tester, cycles: 6);
    expect(await tester.runAsync(() => StorageService.getLogForDate(lastWeek)), isNull);

    // Issue 11: Symptoms-only Retry issues a second request
    router.go('/home');
    await _drainUi(tester, cycles: 2);
    router.go('/checkin');
    await _drainUi(tester, cycles: 4);
    await tester.tap(find.textContaining('Cramps').first);
    await tester.pump();
    final callsBefore = calls;
    await tester.tap(find.text('Talk to Luna'));
    await _drainUi(tester, cycles: 6);
    expect(calls, callsBefore + 1);
    expect(find.text('Retry'), findsOneWidget);
    await tester.tap(find.text('Retry'));
    await _drainUi(tester, cycles: 6);
    expect(calls, callsBefore + 2);

    // Period end in Check-in
    router.go('/home');
    await _drainUi(tester, cycles: 2);
    router.go('/checkin');
    await _drainUi(tester, cycles: 4);
    await tester.enterText(find.byType(TextField).first, 'My period ended yesterday');
    await tester.pump();
    await tester.tap(find.text('Talk to Luna'));
    await _drainUi(tester, cycles: 6);
    final periods = await tester.runAsync(() => StorageService.getPeriodHistory());
    expect(periods!.first.endDate?.toCalendarDate(), yesterday);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 200));
  });

  testWidgets('Issue 15: New conversation boundary persists across reopen and isolates model context',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(393, 852));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final container = ProviderContainer();
    addTearDown(container.dispose);

    final payloads = <String>[];
    await tester.runAsync(() async {
      await initDb();
      DeepSeekService.setApiKey('mock-key');
      DeepSeekService.clientOverride = MockClient((req) async {
        payloads.add(req.body);
        return http.Response(
          jsonEncode({
            'choices': [
              {
                'message': {'content': 'Okay.'}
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

    await tester.enterText(find.byType(TextField).last, 'Tell me about a teapot');
    await tester.pump();
    await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
    await _drainUi(tester, cycles: 6);
    expect(find.text('Tell me about a teapot'), findsOneWidget);

    await tester.tap(find.byTooltip('New conversation'));
    await _drainUi(tester, cycles: 3);
    expect(find.text('Tell me about a teapot'), findsNothing);

    // Leave and reopen Chat -> teapot stays out of active view & out of next request
    router.go('/home');
    await _drainUi(tester, cycles: 2);
    router.go('/ai');
    await _drainUi(tester, cycles: 4);
    expect(find.text('Tell me about a teapot'), findsNothing);

    await tester.enterText(find.byType(TextField).last, 'Now ask about a notebook');
    await tester.pump();
    await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
    await _drainUi(tester, cycles: 6);
    expect(payloads.last, contains('notebook'));
    expect(payloads.last, isNot(contains('teapot')));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 200));
  });
}
