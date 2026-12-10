import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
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
import 'package:luna_app/core/services/telemetry_service.dart';
import 'package:luna_app/features/luna_ai/luna_ai_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const bool _runLiveDeepSeek = bool.fromEnvironment('RUN_LIVE_DEEPSEEK');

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

String _fullMonthName(int month) {
  const names = [
    'January',
    'February',
    'March',
    'April',
    'May',
    'June',
    'July',
    'August',
    'September',
    'October',
    'November',
    'December',
  ];
  return names[month - 1];
}

http.Client _createRealIoClient() {
  final saved = HttpOverrides.current;
  HttpOverrides.global = null;
  try {
    return IOClient(
      HttpClient()
        ..idleTimeout = Duration.zero
        ..connectionTimeout = const Duration(seconds: 20),
    );
  } finally {
    HttpOverrides.global = saved;
  }
}

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() condition, {
  int maxSteps = 120,
}) async {
  for (int i = 0; i < maxSteps; i++) {
    await tester.pump(const Duration(milliseconds: 50));
    if (condition()) return;
    await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 200)));
    await tester.pump();
    if (condition()) return;
  }
}

Future<void> _drainShort(WidgetTester tester, {int cycles = 8}) async {
  for (int i = 0; i < cycles; i++) {
    await tester.pump(const Duration(milliseconds: 50));
    await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 60)));
  }
  await tester.pump(const Duration(milliseconds: 120));
}

Future<void> _disposeTree(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 600));
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 16));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Offline gate guard ensures RUN_LIVE_DEEPSEEK defaults to false', () {
    if (!_runLiveDeepSeek) {
      expect(_runLiveDeepSeek, isFalse);
      expect(DeepSeekService.hasApiKey, isFalse);
    } else {
      expect(_runLiveDeepSeek, isTrue);
    }
  });

  if (_runLiveDeepSeek) {
    late Directory tempDir;
    late String dbPath;
    String? liveApiKey;
    http.Client? activeLiveClient;

    setUpAll(() async {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      _installOfflineGoogleFontsAssets();
      liveApiKey = await http.runWithClient(
        TelemetryService.fetchRemoteApiKey,
        _createRealIoClient,
      );
      expect(liveApiKey, isNotNull);
      expect(liveApiKey!.trim().length, greaterThan(10));
    });

    Future<void> initSyntheticMultiMonthDb({
      required DateTime newestStart,
      DateTime? newestEnd,
      bool cycleUnknown = false,
      String source = 'calendar',
    }) async {
      SharedPreferences.setMockInitialValues({
        'onboarding_complete': true,
        'cycle_length_unknown': cycleUnknown,
      });
      tempDir = await Directory.systemTemp.createTemp('luna_live_deepseek_');
      dbPath = tempDir.path;
      await databaseFactory.setDatabasesPath(dbPath);
      CloudGroundTruthService.resetQueueForTest();
      DeepSeekService.resetForTest();
      activeLiveClient?.close();
      activeLiveClient = _createRealIoClient();
      DeepSeekService.setApiKey(liveApiKey!);
      DeepSeekService.clientOverride = activeLiveClient;

      await StorageService.init();
      await StorageService.saveProfile(
        UserProfile(
          id: 'live-accept-user',
          name: 'Kavya',
          averageCycleLength: 28,
          averagePeriodLength: 5,
          lastPeriodStart: newestStart,
          createdAt: newestStart.addCalendarDays(-90),
        ),
      );

      // Seed 3-month synthetic history so pattern & cycle context are realistic
      final m3 = newestStart.addCalendarDays(-56);
      final m2 = newestStart.addCalendarDays(-28);
      await StorageService.savePeriodEntry(
        PeriodEntry(
          id: 'cycle-m3',
          startDate: m3,
          endDate: m3.addCalendarDays(4),
          bleedDurationDays: 5,
          isUserSpecifiedDuration: true,
          source: 'calendar',
        ),
      );
      await StorageService.savePeriodEntry(
        PeriodEntry(
          id: 'cycle-m2',
          startDate: m2,
          endDate: m2.addCalendarDays(4),
          bleedDurationDays: 5,
          isUserSpecifiedDuration: true,
          source: 'calendar',
        ),
      );
      await StorageService.savePeriodEntry(
        PeriodEntry(
          id: 'cycle-current',
          startDate: newestStart,
          endDate: newestEnd,
          bleedDurationDays: newestEnd != null
              ? newestEnd.calendarDaysDifference(newestStart) + 1
              : null,
          isUserSpecifiedDuration: newestEnd != null,
          source: source,
        ),
      );
      await StorageService.saveLogEntry(
        LogEntry(
          id: 'log-newest-anchor',
          date: newestStart,
          flow: FlowLevel.medium,
          periodStarted: true,
          symptoms: const [],
        ),
      );
      await StorageService.saveLogEntry(
        LogEntry(
          id: 'log-m2-d1',
          date: m2,
          cramps: CrampLevel.mild,
          symptoms: const ['Fatigue'],
          periodStarted: true,
        ),
      );
    }

    tearDown(() async {
      activeLiveClient?.close();
      activeLiveClient = null;
      DeepSeekService.resetForTest();
      CloudGroundTruthService.resetQueueForTest();
      await StorageService.closeForTest();
      try {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      } catch (_) {}
    });

    group('Live DeepSeek Acceptance Gate', () {
      testWidgets(
        'Multi-intent multi-date logging + memory extraction persist cleanly to SQLite',
        (tester) async {
          await tester.binding.setSurfaceSize(const Size(412, 915));
          addTearDown(() => tester.binding.setSurfaceSize(null));

          final today = DateTime.now().toCalendarDate();
          final yesterday = today.addCalendarDays(-1);
          final fourDaysAgo = today.addCalendarDays(-4);

          await tester.runAsync(
            () => initSyntheticMultiMonthDb(
              newestStart: fourDaysAgo,
              newestEnd: yesterday,
            ),
          );

          final container = ProviderContainer();
          addTearDown(container.dispose);
          await tester.runAsync(() async {
            await container.read(periodHistoryProvider.notifier).ready;
            await container.read(logEntriesProvider.notifier).ready;
          });

          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: const MaterialApp(home: LunaAiScreen(resume: 'true')),
            ),
          );
          await tester.pump(const Duration(milliseconds: 250));

          const msg =
              'Yesterday I had a terrible headache and slept poorly. '
              'Today I feel bloated with mild cramps and energy 2 out of 5. '
              'Also remember I prefer chamomile tea.';
          await tester.enterText(find.byType(TextField), msg);
          await tester.pump();
          await tester.tap(find.byIcon(Icons.arrow_upward_rounded));

          await _pumpUntil(
            tester,
            () =>
                StorageService.getLastChatSession()
                    .where((m) => m['isUser'] == false)
                    .isNotEmpty,
          );
          await _drainShort(tester);

          final session = StorageService.getLastChatSession();
          final aiText =
              session.lastWhere((m) => m['isUser'] == false)['text'] as String;
          expect(aiText.trim(), isNotEmpty);
          expect(aiText, isNot(contains('[ACTIONS:')));
          expect(aiText, isNot(contains('[LOG:')));
          expect(
            aiText,
            isNot(startsWith("I'm right here with you, always. Even while my cloud")),
          );
          expect(
            aiText,
            isNot(startsWith('I hear you, and your body is giving you clear signals right now. I\'m listening')),
          );

          // Reopen SQLite from disk to verify real persistent storage mutations
          await tester.runAsync(() async {
            await StorageService.closeForTest();
            await StorageService.init();

            final yLog = await StorageService.getLogForDate(yesterday);
            expect(yLog, isNotNull);
            expect(yLog!.symptoms, contains('Headache'));
            expect(yLog.sleepQuality, SleepQuality.poor);

            final tLog = await StorageService.getLogForDate(today);
            expect(tLog, isNotNull);
            expect(tLog!.symptoms, contains('Bloating'));
            expect(tLog.cramps, CrampLevel.mild);
            expect(tLog.energyLevel, 2);

            final mems = await StorageService.getMemories(includeMeta: false);
            expect(
              mems.any((m) => m.content.toLowerCase().contains('chamomile tea')),
              isTrue,
            );
          });

          await _disposeTree(tester);
        },
      );

      testWidgets(
        'Live DeepSeek contradiction prompts Keep vs Apply and Undo reverts persistent SQLite period_history + logs + profile',
        (tester) async {
          await tester.binding.setSurfaceSize(const Size(412, 915));
          addTearDown(() => tester.binding.setSurfaceSize(null));

          final today = DateTime.now().toCalendarDate();
          final fourDaysAgo = today.addCalendarDays(-4);
          final sixDaysAgo = today.addCalendarDays(-6);
          final yesterday = today.addCalendarDays(-1);

          await tester.runAsync(
            () => initSyntheticMultiMonthDb(
              newestStart: fourDaysAgo,
              newestEnd: yesterday,
              cycleUnknown: true,
            ),
          );

          final container = ProviderContainer();
          addTearDown(container.dispose);
          await tester.runAsync(() async {
            await container.read(periodHistoryProvider.notifier).ready;
            await container.read(logEntriesProvider.notifier).ready;
          });

          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: const MaterialApp(home: LunaAiScreen(resume: 'true')),
            ),
          );
          await tester.pump(const Duration(milliseconds: 250));

          final shiftText =
              'Actually my period started on ${_fullMonthName(sixDaysAgo.month)} ${sixDaysAgo.day}';
          await tester.enterText(find.byType(TextField), shiftText);
          await tester.pump();
          await tester.tap(find.byIcon(Icons.arrow_upward_rounded));

          await _pumpUntil(
            tester,
            () => find.text('Apply updates').evaluate().isNotEmpty,
          );
          await _drainShort(tester);

          // Anti-deflection & anti-silent-overwrite check
          final session = StorageService.getLastChatSession();
          final aiReply =
              (session.lastWhere((m) => m['isUser'] == false)['text'] as String)
                  .toLowerCase();
          expect(aiReply, isNot(contains('cannot edit your cycle')));
          expect(aiReply, isNot(contains('cycle settings')));

          var dbHistory = await tester.runAsync(StorageService.getPeriodHistory);
          expect(dbHistory!.length, 3);
          expect(dbHistory.first.startDate.calendarDaysDifference(fourDaysAgo), 0);
          expect(dbHistory.first.bleedDurationDays, 4);

          // Test Keep existing preserves SQLite state
          await tester.ensureVisible(find.text('Keep existing'));
          await tester.tap(find.text('Keep existing'));
          await _pumpUntil(
            tester,
            () => find.text('Kept existing records').evaluate().isNotEmpty,
          );
          await _drainShort(tester);
          dbHistory = await tester.runAsync(StorageService.getPeriodHistory);
          expect(dbHistory!.first.startDate.calendarDaysDifference(fourDaysAgo), 0);
          expect(dbHistory.first.bleedDurationDays, 4);

          // Re-send and test Apply updates -> persistent SQLite shift
          await tester.enterText(find.byType(TextField), shiftText);
          await tester.pump();
          await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
          await _pumpUntil(
            tester,
            () => find.text('Apply updates').evaluate().isNotEmpty,
          );
          await tester.pump(const Duration(milliseconds: 350));
          await _drainShort(tester);

          await tester.ensureVisible(find.text('Apply updates'));
          await tester.pump(const Duration(milliseconds: 120));
          await tester.tap(find.text('Apply updates'));
          await _pumpUntil(
            tester,
            () => find.text('Undo').evaluate().isNotEmpty,
          );
          await _drainShort(tester);

          dbHistory = await tester.runAsync(StorageService.getPeriodHistory);
          expect(dbHistory!.first.startDate.calendarDaysDifference(sixDaysAgo), 0);
          expect(dbHistory.first.bleedDurationDays, 6);
          expect(
            StorageService.getProfile()
                ?.lastPeriodStart
                ?.calendarDaysDifference(sixDaysAgo),
            0,
          );

          // Undo must revert SQLite period_history, bleedDurationDays, profile & orphan log
          await tester.ensureVisible(find.text('Undo').last);
          await tester.tap(find.text('Undo').last);
          await _pumpUntil(
            tester,
            () => find.text('Log entry reverted ↺').evaluate().isNotEmpty,
          );
          await _drainShort(tester);

          await tester.runAsync(() async {
            await StorageService.closeForTest();
            await StorageService.init();

            final reopened = await StorageService.getPeriodHistory();
            expect(reopened.length, 3);
            expect(reopened.first.id, 'cycle-current');
            expect(reopened.first.startDate.calendarDaysDifference(fourDaysAgo), 0);
            expect(reopened.first.endDate?.calendarDaysDifference(yesterday), 0);
            expect(reopened.first.bleedDurationDays, 4);
            expect(
              StorageService.getProfile()
                  ?.lastPeriodStart
                  ?.calendarDaysDifference(fourDaysAgo),
              0,
            );
            expect(await StorageService.getLogForDate(sixDaysAgo), isNull);
            final anchorLog = await StorageService.getLogForDate(fourDaysAgo);
            expect(anchorLog?.periodStarted, isTrue);
            expect(anchorLog?.flow, FlowLevel.medium);
          });

          await _disposeTree(tester);
        },
      );

      testWidgets(
        'Live DeepSeek period end, spotting isolation, and memory recall verify SQLite integrity',
        (tester) async {
          await tester.binding.setSurfaceSize(const Size(412, 915));
          addTearDown(() => tester.binding.setSurfaceSize(null));

          final today = DateTime.now().toCalendarDate();
          final fiveDaysAgo = today.addCalendarDays(-5);
          final twoDaysAgo = today.addCalendarDays(-2);

          await tester.runAsync(() async {
            await initSyntheticMultiMonthDb(
              newestStart: fiveDaysAgo,
              newestEnd: null,
            );
            await StorageService.saveMemory(
              LunaMemoryEntry(
                id: 'mem-mag',
                category: 'preference',
                content: 'Loves warm magnesium baths before sleep',
                createdAt: twoDaysAgo,
              ),
            );
          });

          final container = ProviderContainer();
          addTearDown(container.dispose);
          await tester.runAsync(() async {
            await container.read(periodHistoryProvider.notifier).ready;
            await container.read(logEntriesProvider.notifier).ready;
          });

          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: const MaterialApp(home: LunaAiScreen(resume: 'true')),
            ),
          );
          await tester.pump(const Duration(milliseconds: 250));

          // Turn 1: Period end
          await tester.enterText(
            find.byType(TextField),
            'My bleeding ended ${twoDaysAgo.day} ${_fullMonthName(twoDaysAgo.month)}.',
          );
          await tester.pump();
          await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
          await _pumpUntil(
            tester,
            () => StorageService.getLastChatSession()
                .where((m) => m['isUser'] == false)
                .isNotEmpty,
          );
          await _drainShort(tester);

          var history = await tester.runAsync(StorageService.getPeriodHistory);
          expect(history!.first.endDate?.calendarDaysDifference(twoDaysAgo), 0);
          expect(history.first.bleedDurationDays, 4);

          // Turn 2: Spotting must log FlowLevel.spotting without reopening closed bleed
          await tester.enterText(
            find.byType(TextField),
            'Today I noticed light spotting.',
          );
          await tester.pump();
          await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
          await _pumpUntil(
            tester,
            () =>
                StorageService.getLastChatSession()
                    .where((m) => m['isUser'] == false)
                    .length >=
                2,
          );
          await _drainShort(tester);

          final todayLog = await tester.runAsync(
            () => StorageService.getLogForDate(today),
          );
          expect(todayLog?.flow, FlowLevel.spotting);
          history = await tester.runAsync(StorageService.getPeriodHistory);
          expect(history!.first.endDate?.calendarDaysDifference(twoDaysAgo), 0);

          // Turn 3: Memory recall (read-only query, zero unintended mutations)
          await tester.enterText(
            find.byType(TextField),
            'What relaxation tip do you remember about me?',
          );
          await tester.pump();
          await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
          await _pumpUntil(
            tester,
            () =>
                StorageService.getLastChatSession()
                    .where((m) => m['isUser'] == false)
                    .length >=
                3,
          );
          await _drainShort(tester);

          final recallReply = (StorageService.getLastChatSession()
                  .lastWhere((m) => m['isUser'] == false)['text'] as String)
              .toLowerCase();
          expect(
            recallReply.contains('magnesium') || recallReply.contains('bath'),
            isTrue,
          );

          await _disposeTree(tester);
        },
      );

      testWidgets(
        'Live DeepSeek check-in JSON mode persists biomarkers to SQLite and Keep talking seeds once',
        (tester) async {
          await tester.binding.setSurfaceSize(const Size(412, 915));
          addTearDown(() => tester.binding.setSurfaceSize(null));

          final today = DateTime.now().toCalendarDate();
          final fourDaysAgo = today.addCalendarDays(-4);

          await tester.runAsync(
            () => initSyntheticMultiMonthDb(
              newestStart: fourDaysAgo,
              newestEnd: null,
            ),
          );

          final container = ProviderContainer();
          addTearDown(container.dispose);
          await tester.runAsync(() async {
            await container.read(periodHistoryProvider.notifier).ready;
            await container.read(logEntriesProvider.notifier).ready;
          });

          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: const MaterialApp(home: LunaAiScreen()),
            ),
          );
          await tester.pump(const Duration(milliseconds: 250));

          await tester.enterText(
            find.byType(TextField),
            'Feeling anxious with lower backache today, energy 3/5.',
          );
          await tester.pump();
          await tester.ensureVisible(find.text('Talk to Luna'));
          await tester.tap(find.text('Talk to Luna'));

          await _pumpUntil(
            tester,
            () => find.text('Keep talking').evaluate().isNotEmpty,
          );
          await _drainShort(tester);

          final logged = await tester.runAsync(
            () => StorageService.getLogForDate(today),
          );
          expect(logged, isNotNull);
          expect(logged!.symptoms, contains('Anxious'));
          expect(logged.symptoms, contains('Backache'));
          expect(logged.energyLevel, 3);

          // Double enter Chat Mode must seed the check-in turn once
          await tester.ensureVisible(find.text('Keep talking'));
          await tester.tap(find.text('Keep talking'));
          await _drainShort(tester);
          await tester.tap(find.byIcon(Icons.arrow_back_ios_rounded));
          await _drainShort(tester);
          await tester.ensureVisible(find.text('Keep talking'));
          await tester.tap(find.text('Keep talking'));
          await _drainShort(tester);

          final chatSession = StorageService.getLastChatSession();
          expect(chatSession.where((m) => m['isUser'] == true).length, 1);

          await _disposeTree(tester);
        },
      );

      test(
        'Live DeepSeek Nutrition (vegan/warm_soupy) & Science Q&A classification respect diet & privacy rules',
        () async {
          final today = DateTime.now().toCalendarDate();
          await initSyntheticMultiMonthDb(
            newestStart: today.addCalendarDays(-2),
            newestEnd: null,
          );

          final rx = await DeepSeekService.getCycleNutritionAdvice(
            userName: 'Kavya',
            hasCycleAnchor: true,
            phase: CyclePhase.menstrual,
            dayOfCycle: 3,
            cycleLength: 28,
            dietType: 'vegan',
            cravingVibe: 'warm_soupy',
          );
          expect(rx.isFallback, isFalse);
          expect(rx.meals.length, greaterThanOrEqualTo(2));
          expect(rx.mustAvoid, isEmpty);
          final lowerMeals = rx.meals
              .map((m) => '${m.name} ${m.ingredients.join(" ")}')
              .join(' ')
              .toLowerCase();
          expect(lowerMeals.contains('bone broth'), isFalse);
          expect(lowerMeals.contains('chicken'), isFalse);
          expect(lowerMeals.contains('salmon'), isFalse);
          expect(lowerMeals.contains('paneer'), isFalse);
          expect(lowerMeals.contains('egg'), isFalse);

          final general = await DeepSeekService.answerScienceQuestion(
            'What causes period cramps?',
          );
          expect(general.answer.trim(), isNotEmpty);
          expect(general.eligibleTile, isNotNull);

          final personal = await DeepSeekService.answerScienceQuestion(
            'Why were my cramps worse last night?',
          );
          expect(personal.answer.trim(), isNotEmpty);
          expect(personal.eligibleTile, isNull);
        },
      );
    });
  }
}
