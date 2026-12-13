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
import 'package:luna_app/core/services/cloud_ground_truth_service.dart';
import 'package:luna_app/core/services/cycle_engine.dart';
import 'package:luna_app/core/services/deepseek_service.dart';
import 'package:luna_app/core/services/google_auth_bridge.dart';
import 'package:luna_app/core/services/google_vault_service.dart';
import 'package:luna_app/core/services/storage_service.dart';
import 'package:luna_app/features/luna_ai/luna_ai_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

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

Future<void> _waitForUndo(WidgetTester tester) async {
  // SQLite completes on the real clock, independently of frame pumping.
  for (var attempt = 0; attempt < 30; attempt++) {
    await _drainUi(tester, cycles: 2);
    if (find.text('Undo').evaluate().isNotEmpty) return;
  }
  fail('No Undo action appeared after the Chat turn finished.');
}
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDir;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    _installOfflineGoogleFontsAssets();
  });

  Future<void> initFreshDb() async {
    SharedPreferences.setMockInitialValues({'onboarding_complete': true});
    tempDir = await Directory.systemTemp.createTemp('luna_c1_c3_');
    await databaseFactory.setDatabasesPath(tempDir.path);
    CloudGroundTruthService.resetQueueForTest();
    DeepSeekService.resetForTest();
    GoogleAuthBridge.resetForTest();
    GoogleVaultService.resetForTest();
    await StorageService.init();
    final today = DateTime.now().toCalendarDate();
    final start = today.addCalendarDays(-4);
    await StorageService.saveProfile(
      UserProfile(
        id: 'user-c',
        name: 'Ananya',
        averageCycleLength: 28,
        averagePeriodLength: 5,
        lastPeriodStart: start,
        createdAt: DateTime(2025, 1, 1),
      ),
    );
    await StorageService.savePeriodEntry(
      PeriodEntry(id: 'p-c', startDate: start),
      markStart: true,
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

  testWidgets('C1a: Undoing memory-only Chat turn never deletes pre-existing daily log',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(393, 852));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final container = ProviderContainer();
    addTearDown(container.dispose);

    final today = DateTime.now().toCalendarDate();
    await tester.runAsync(() async {
      await initFreshDb();
      await StorageService.saveLogEntry(
        LogEntry(
          id: 'log-existing',
          date: today,
          symptoms: const ['Fatigue'],
          energyLevel: 2,
          notes: 'Morning walk',
        ),
      );
      DeepSeekService.setApiKey('mock-key');
      DeepSeekService.clientOverride = MockClient((_) async => http.Response(
            jsonEncode({
              'choices': [
                {
                  'message': {'content': 'Noted! Chamomile tea is lovely.'}
                }
              ]
            }),
            200,
          ));
      await container.read(periodHistoryProvider.notifier).ready;
      await container.read(logEntriesProvider.notifier).ready;
    });

    final router = GoRouter(
      initialLocation: '/ai?mode=chat',
      routes: [
        GoRoute(path: '/ai', builder: (_, state) {
          return const LunaAiScreen(resume: 'true');
        }),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await _drainUi(tester, cycles: 5);

    await tester.enterText(find.byType(TextField).last, 'Remember I love chamomile tea.');
    await tester.pump();
    await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
    await _waitForUndo(tester);

    final undoFinder = find.text('Undo').last;
    await tester.ensureVisible(undoFinder);
    await tester.tap(undoFinder);
    await _drainUi(tester, cycles: 5);

    final logs = await tester.runAsync(() => StorageService.getLogEntries(limit: 10));
    final todayLogs = logs!.where((l) => l.date.toCalendarDate() == today).toList();
    expect(todayLogs.length, 1);
    expect(todayLogs.first.symptoms, contains('Fatigue'));
    expect(todayLogs.first.energyLevel, 2);
    expect(todayLogs.first.notes, 'Morning walk');
    final mems = await tester.runAsync(
      () => StorageService.getMemories(includeMeta: false),
    );
    expect(mems, isEmpty);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 200));
  });

  testWidgets('C1b: Undoing Chat symptom preserves later manual edits on the same day',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(393, 852));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final container = ProviderContainer();
    addTearDown(container.dispose);

    final today = DateTime.now().toCalendarDate();
    await tester.runAsync(() async {
      await initFreshDb();
      DeepSeekService.setApiKey('mock-key');
      DeepSeekService.clientOverride = MockClient((_) async => http.Response(
            jsonEncode({
              'choices': [
                {
                  'message': {'content': 'Rest and hydrate for your headache.'}
                }
              ]
            }),
            200,
          ));
      await container.read(periodHistoryProvider.notifier).ready;
      await container.read(logEntriesProvider.notifier).ready;
    });

    final router = GoRouter(
      initialLocation: '/ai?mode=chat',
      routes: [
        GoRoute(path: '/ai', builder: (_, state) {
          return const LunaAiScreen(resume: 'true');
        }),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await _drainUi(tester, cycles: 5);

    await tester.enterText(find.byType(TextField).last, 'I have a headache today');
    await tester.pump();
    await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
    await _waitForUndo(tester);

    // Manually add energy 4/5 and a note after the auto-log
    await tester.runAsync(() async {
      final current = (await StorageService.getLogEntries(limit: 10)).first;
      await container.read(logEntriesProvider.notifier).addEntry(
            current.copyWith(energyLevel: 4, notes: 'Felt better after tea'),
          );
    });
    await _drainUi(tester, cycles: 3);

    final undoFinder = find.text('Undo').last;
    await tester.ensureVisible(undoFinder);
    await tester.tap(undoFinder);
    await _drainUi(tester, cycles: 5);

    final logs = await tester.runAsync(() => StorageService.getLogEntries(limit: 10));
    final todayLogs = logs!.where((l) => l.date.toCalendarDate() == today).toList();
    expect(todayLogs.length, 1);
    expect(todayLogs.first.date.toCalendarDate(), today);
    expect(todayLogs.first.symptoms, isNot(contains('Headache')));
    expect(todayLogs.first.energyLevel, 4);
    expect(todayLogs.first.notes, 'Felt better after tea');

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 200));
  });

  testWidgets('C2: New conversation clears active view while keeping stored multi-day history',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(393, 852));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final container = ProviderContainer();
    addTearDown(container.dispose);

    final now = DateTime.now();
    final yesterday = now.subtract(const Duration(days: 1));
    await tester.runAsync(() async {
      await initFreshDb();
      await StorageService.saveLastChatSession([
        {
          'id': 'm1',
          'text': 'Yesterday question',
          'isUser': true,
          'time': yesterday.toIso8601String(),
        },
        {
          'id': 'm2',
          'text': 'Yesterday reply',
          'isUser': false,
          'time': yesterday.toIso8601String(),
        },
        {
          'id': 'm3',
          'text': 'Today question',
          'isUser': true,
          'time': now.toIso8601String(),
        },
      ]);
      await container.read(periodHistoryProvider.notifier).ready;
      await container.read(logEntriesProvider.notifier).ready;
    });

    final router = GoRouter(
      initialLocation: '/ai?mode=chat',
      routes: [
        GoRoute(path: '/ai', builder: (_, state) {
          return const LunaAiScreen(resume: 'true');
        }),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await _drainUi(tester, cycles: 5);

    expect(find.text('Today question'), findsOneWidget);
    await tester.tap(find.byTooltip('New conversation'));
    await _drainUi(tester, cycles: 3);

    expect(find.text('Today question'), findsNothing);
    expect(StorageService.getLastChatSession().length, 3);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 200));
  });

  testWidgets('C3: Leaving screen while reply is delayed still persists turn and Undo',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(393, 852));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final container = ProviderContainer();
    addTearDown(container.dispose);

    final replyGate = Completer<void>();
    await tester.runAsync(() async {
      await initFreshDb();
      DeepSeekService.setApiKey('mock-key');
      DeepSeekService.clientOverride = MockClient((_) async {
        await replyGate.future;
        return http.Response(
          jsonEncode({
            'choices': [
              {
                'message': {'content': 'Take care of your headache.'}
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
      initialLocation: '/ai?mode=chat',
      routes: [
        GoRoute(path: '/home', builder: (_, __) => const Scaffold(body: Text('Home'))),
        GoRoute(path: '/ai', builder: (_, state) {
          return const LunaAiScreen(resume: 'true');
        }),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await _drainUi(tester, cycles: 5);

    await tester.enterText(find.byType(TextField).last, 'I have a headache today');
    await tester.pump();
    await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
    await _drainUi(tester, cycles: 2);

    // User message is persisted immediately before reply arrives
    expect(StorageService.getLastChatSession().any((m) => m['text'] == 'I have a headache today'), isTrue);

    // Navigate away while reply is still pending
    router.go('/home');
    await _drainUi(tester, cycles: 3);
    replyGate.complete();
    await _drainUi(tester, cycles: 4);

    // Both user and assistant turn with Undo metadata persisted
    final saved = StorageService.getLastChatSession();
    expect(saved.length, 2);
    expect(saved.last['autoLogNote'], isNotNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 200));
  });
}
