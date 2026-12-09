import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:luna_app/core/constants/phase_constants.dart';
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
import 'package:luna_app/features/vault/vault_sheets.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _FakeVaultSession implements VaultAuthSession {
  @override
  final String uid;
  @override
  final String? email;
  @override
  final String? displayName;

  const _FakeVaultSession({
    required this.uid,
    this.email,
    this.displayName,
  });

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

Future<void> _drainUi(WidgetTester tester, {int cycles = 12}) async {
  for (int i = 0; i < cycles; i++) {
    await tester.pump(const Duration(milliseconds: 60));
    await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 60)));
  }
  await tester.pump(const Duration(milliseconds: 120));
}

Future<void> _pumpUntilFound(
  WidgetTester tester,
  Finder finder, {
  int maxAttempts = 25,
}) async {
  for (int i = 0; i < maxAttempts; i++) {
    await tester.pump(const Duration(milliseconds: 50));
    await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 60)));
    await tester.pump();
    if (finder.evaluate().isNotEmpty) return;
  }
}

Future<void> _disposeTree(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 600));
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(milliseconds: 600));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDir;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    _installOfflineGoogleFontsAssets();
  });

  Future<void> initFreshDb({
    DateTime? anchor,
    int avgCycleLength = 28,
    int avgPeriodLength = 5,
    bool cycleUnknown = false,
  }) async {
    SharedPreferences.setMockInitialValues({
      'onboarding_complete': true,
      'cycle_length_unknown': cycleUnknown,
    });
    tempDir = await Directory.systemTemp.createTemp('luna_ai_undo_');
    await databaseFactory.setDatabasesPath(tempDir.path);
    CloudGroundTruthService.resetQueueForTest();
    DeepSeekService.resetForTest();
    GoogleAuthBridge.resetForTest();
    GoogleVaultService.resetForTest();
    await StorageService.init();
    await StorageService.saveProfile(
      UserProfile(
        id: 'user-undo',
        name: 'Ananya',
        averageCycleLength: avgCycleLength,
        averagePeriodLength: avgPeriodLength,
        lastPeriodStart: anchor,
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

  group('Wave 2 Luna AI Bug 1 & Vault Transfer Regression Suite', () {
    testWidgets(
      'Chat Mode prompts confirmation before overwriting confirmed period_history start via "Actually ..." and respects Keep existing',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(412, 915));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final today = DateTime.now().toCalendarDate();
        final fourDaysAgo = today.addCalendarDays(-4);
        final sixDaysAgo = today.addCalendarDays(-6);
        final yesterday = today.addCalendarDays(-1);

        await tester.runAsync(() async {
          await initFreshDb(anchor: fourDaysAgo, cycleUnknown: true);
          await StorageService.savePeriodEntry(
            PeriodEntry(
              id: 'cal-anchor',
              startDate: fourDaysAgo,
              endDate: yesterday,
              bleedDurationDays: 4,
              isUserSpecifiedDuration: true,
              source: 'calendar',
            ),
          );
          await StorageService.saveLogEntry(
            LogEntry(
              id: 'log-anchor',
              date: fourDaysAgo,
              flow: FlowLevel.medium,
              periodStarted: true,
              symptoms: const [],
            ),
          );
          DeepSeekService.setApiKey('mock-key');
          DeepSeekService.clientOverride = MockClient((_) async {
            return http.Response(
              jsonEncode({
                'choices': [
                  {
                    'message': {
                      'content':
                          'Just checking — should I move your logged period start date?',
                    }
                  }
                ]
              }),
              200,
            );
          });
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

        await tester.enterText(
          find.byType(TextField),
          'Actually my period started on ${_fullMonthName(sixDaysAgo.month)} ${sixDaysAgo.day}',
        );
        await tester.pump();
        await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
        await _drainUi(tester);

        // Must NOT silently overwrite confirmed calendar start!
        expect(find.text('Apply updates'), findsWidgets);
        expect(find.text('Keep existing'), findsWidgets);
        final historyPending = await tester.runAsync(
          StorageService.getPeriodHistory,
        );
        expect(historyPending!.single.startDate.calendarDaysDifference(fourDaysAgo), 0);
        expect(historyPending.single.bleedDurationDays, 4);

        // Choosing Keep existing must leave calendar entry untouched
        await tester.ensureVisible(find.text('Keep existing'));
        await tester.tap(find.text('Keep existing'));
        await _drainUi(tester);

        expect(find.text('Kept existing records'), findsWidgets);
        final historyKept = await tester.runAsync(
          StorageService.getPeriodHistory,
        );
        expect(historyKept!.single.startDate.calendarDaysDifference(fourDaysAgo), 0);
        expect(historyKept.single.bleedDurationDays, 4);

        await _disposeTree(tester);
      },
    );

    testWidgets(
      'Confirming period shift then tapping Undo reverts period_history, bleedDurationDays, log_entries, and profile anchor',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(412, 915));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final today = DateTime.now().toCalendarDate();
        final fourDaysAgo = today.addCalendarDays(-4);
        final sixDaysAgo = today.addCalendarDays(-6);
        final yesterday = today.addCalendarDays(-1);

        await tester.runAsync(() async {
          await initFreshDb(anchor: fourDaysAgo, cycleUnknown: true);
          await StorageService.savePeriodEntry(
            PeriodEntry(
              id: 'cal-anchor',
              startDate: fourDaysAgo,
              endDate: yesterday,
              bleedDurationDays: 4,
              isUserSpecifiedDuration: true,
              source: 'calendar',
            ),
          );
          await StorageService.saveLogEntry(
            LogEntry(
              id: 'log-anchor',
              date: fourDaysAgo,
              flow: FlowLevel.medium,
              periodStarted: true,
              symptoms: const [],
            ),
          );
          DeepSeekService.setApiKey('mock-key');
          DeepSeekService.clientOverride = MockClient((_) async {
            return http.Response(
              jsonEncode({
                'choices': [
                  {
                    'message': {
                      'content':
                          'Just checking — want me to update your period start date?',
                    }
                  }
                ]
              }),
              200,
            );
          });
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

        await tester.enterText(
          find.byType(TextField),
          'Actually my period started on ${_fullMonthName(sixDaysAgo.month)} ${sixDaysAgo.day}',
        );
        await tester.pump();
        await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
        await _drainUi(tester);

        await tester.ensureVisible(find.text('Apply updates'));
        await tester.tap(find.text('Apply updates'));
        await _drainUi(tester);

        // Verified shifted state before Undo
        final shiftedHistory = await tester.runAsync(
          StorageService.getPeriodHistory,
        );
        expect(shiftedHistory!.single.startDate.calendarDaysDifference(sixDaysAgo), 0);
        expect(shiftedHistory.single.bleedDurationDays, 6);
        expect(
          container.read(profileProvider)?.lastPeriodStart?.calendarDaysDifference(sixDaysAgo),
          0,
        );
        expect(find.text('Undo'), findsWidgets);

        // Tap Undo on "Noted in log (1) · Undo"
        await tester.ensureVisible(find.text('Undo').last);
        await tester.tap(find.text('Undo').last);
        await _pumpUntilFound(tester, find.text('Log entry reverted ↺'));
        await _drainUi(tester, cycles: 4);

        expect(find.text('Log entry reverted ↺'), findsOneWidget);

        // period_history, bleedDurationDays, endDate, profile anchor, and log_entries MUST revert completely
        final revertedHistory = await tester.runAsync(
          StorageService.getPeriodHistory,
        );
        expect(revertedHistory!.length, 1);
        expect(revertedHistory.single.id, 'cal-anchor');
        expect(revertedHistory.single.startDate.calendarDaysDifference(fourDaysAgo), 0);
        expect(revertedHistory.single.endDate?.calendarDaysDifference(yesterday), 0);
        expect(revertedHistory.single.bleedDurationDays, 4);
        expect(revertedHistory.single.isUserSpecifiedDuration, isTrue);

        expect(
          container.read(periodHistoryProvider).single.startDate.calendarDaysDifference(fourDaysAgo),
          0,
        );
        expect(
          container.read(profileProvider)?.lastPeriodStart?.calendarDaysDifference(fourDaysAgo),
          0,
        );

        final orphanSixDaysAgoLog = await tester.runAsync(
          () => StorageService.getLogForDate(sixDaysAgo),
        );
        expect(orphanSixDaysAgoLog, isNull);

        final restoredAnchorLog = await tester.runAsync(
          () => StorageService.getLogForDate(fourDaysAgo),
        );
        expect(restoredAnchorLog, isNotNull);
        expect(restoredAnchorLog!.periodStarted, isTrue);
        expect(restoredAnchorLog.flow, FlowLevel.medium);

        await _disposeTree(tester);
      },
    );

    testWidgets(
      'Undo also cleanly deletes brand-new period start and clears newly recorded period stop in chat mode',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(412, 915));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final today = DateTime.now().toCalendarDate();
        final thirtyFiveDaysAgo = today.addCalendarDays(-35);
        final threeDaysAgo = today.addCalendarDays(-3);
        final yesterday = today.addCalendarDays(-1);

        await tester.runAsync(() async {
          await initFreshDb(anchor: thirtyFiveDaysAgo);
          await StorageService.savePeriodEntry(
            PeriodEntry(
              id: 'old-cycle',
              startDate: thirtyFiveDaysAgo,
              endDate: thirtyFiveDaysAgo.addCalendarDays(4),
              bleedDurationDays: 5,
              isUserSpecifiedDuration: true,
              source: 'calendar',
            ),
          );
          DeepSeekService.setApiKey('mock-key');
          DeepSeekService.clientOverride = MockClient((_) async {
            return http.Response(
              jsonEncode({
                'choices': [
                  {
                    'message': {'content': 'Noted cleanly for you!'}
                  }
                ]
              }),
              200,
            );
          });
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

        // 1. Add a brand-new cycle start far from old-cycle -> Undo must DELETE it
        await tester.enterText(
          find.byType(TextField),
          'My period started ${threeDaysAgo.day} ${_fullMonthName(threeDaysAgo.month)}.',
        );
        await tester.pump();
        await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
        await _drainUi(tester);

        var history = await tester.runAsync(StorageService.getPeriodHistory);
        expect(history!.length, 2);

        await tester.ensureVisible(find.text('Undo').last);
        await tester.tap(find.text('Undo').last);
        await _pumpUntilFound(tester, find.text('Log entry reverted ↺'));
        await _drainUi(tester, cycles: 4);

        history = await tester.runAsync(StorageService.getPeriodHistory);
        expect(history!.length, 1);
        expect(history.single.id, 'old-cycle');
        expect(
          container.read(profileProvider)?.lastPeriodStart?.calendarDaysDifference(thirtyFiveDaysAgo),
          0,
        );

        // 2. Start again without undo, then record a stop date and Undo ONLY the stop date
        await tester.enterText(
          find.byType(TextField),
          'My period started ${threeDaysAgo.day} ${_fullMonthName(threeDaysAgo.month)}.',
        );
        await tester.pump();
        await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
        await _drainUi(tester);

        await tester.enterText(
          find.byType(TextField),
          'My period ended ${yesterday.day} ${_fullMonthName(yesterday.month)}.',
        );
        await tester.pump();
        await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
        await _drainUi(tester);

        history = await tester.runAsync(StorageService.getPeriodHistory);
        final newest = history!.first;
        expect(newest.startDate.calendarDaysDifference(threeDaysAgo), 0);
        expect(newest.endDate?.calendarDaysDifference(yesterday), 0);

        await tester.ensureVisible(find.text('Undo').last);
        await tester.tap(find.text('Undo').last);
        await _pumpUntilFound(tester, find.text('Log entry reverted ↺'));
        await _drainUi(tester, cycles: 4);

        history = await tester.runAsync(StorageService.getPeriodHistory);
        expect(history!.length, 2);
        expect(history.first.startDate.calendarDaysDifference(threeDaysAgo), 0);
        expect(history.first.endDate, isNull);
        expect(history.first.isUserSpecifiedDuration, isFalse);

        await _disposeTree(tester);
      },
    );

    testWidgets(
      'Check-in "Keep talking" never duplicates "😐 Meh, okay" in last_chat_session on back/re-enter or double tap',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(412, 915));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final today = DateTime.now().toCalendarDate();
        await tester.runAsync(() async {
          await initFreshDb(anchor: today.addCalendarDays(-4));
          DeepSeekService.setApiKey('mock-key');
          DeepSeekService.clientOverride = MockClient((_) async {
            return http.Response(
              jsonEncode({
                'choices': [
                  {
                    'message': {
                      'content': jsonEncode({
                        'validation': 'Steady middle ground today.',
                        'science': 'Hormones are shifting gradually.',
                        'actions': ['Drink water', 'Stretch gently', 'Breathe slow'],
                        'closing': 'I am right here.',
                        'log': {'mood': 'meh'},
                      }),
                    }
                  }
                ]
              }),
              200,
            );
          });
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
            child: const MaterialApp(home: LunaAiScreen()),
          ),
        );
        await tester.pump(const Duration(milliseconds: 250));

        await tester.ensureVisible(find.text('Meh, okay'));
        await tester.tap(find.text('Meh, okay'));
        await tester.pump();
        await tester.ensureVisible(find.text('Talk to Luna'));
        await tester.tap(find.text('Talk to Luna'));
        await _drainUi(tester);

        expect(find.text('Keep talking'), findsOneWidget);

        // Rapid double-tap on Keep talking during AnimatedSwitcher crossfade
        await tester.ensureVisible(find.text('Keep talking'));
        await tester.tap(find.text('Keep talking'));
        await tester.pump(const Duration(milliseconds: 20));
        await tester.tap(find.text('Keep talking'), warnIfMissed: false);
        await _drainUi(tester);

        // Navigate back out of chat mode to the check-in card and tap Keep talking again
        await tester.tap(find.byIcon(Icons.arrow_back_ios_rounded));
        await _drainUi(tester);
        expect(find.text('Keep talking'), findsOneWidget);
        await tester.ensureVisible(find.text('Keep talking'));
        await tester.tap(find.text('Keep talking'));
        await _drainUi(tester);

        final savedSession = StorageService.getLastChatSession();
        final userMehCount = savedSession
            .where((m) => m['isUser'] == true && (m['text'] as String).contains('Meh, okay'))
            .length;
        final assistantSeedCount = savedSession
            .where((m) =>
                m['isUser'] == false &&
                m['text'] == 'Steady middle ground today.')
            .length;
        expect(userMehCount, 1);
        expect(assistantSeedCount, 1);
        expect(savedSession.length, 2);

        await _disposeTree(tester);
      },
    );

    testWidgets(
      'Account & Portability sheet _transferOrMerge resets _busy in finally when signInInteractive throws',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(412, 915));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        const primarySession = _FakeVaultSession(
          uid: 'uid-primary',
          email: 'primary@example.com',
          displayName: 'Primary',
        );
        int pickerCalls = 0;

        await tester.runAsync(() async {
          await initFreshDb(anchor: DateTime(2026, 12, 5));
          await http.runWithClient(
            () => GoogleVaultService.connectAndPrepare(primarySession),
            () => MockClient((req) async {
              if (req.method == 'GET') {
                return http.Response('null', 200);
              }
              return http.Response(
                '{"ok":true}',
                200,
                headers: const {'etag': 'v1'},
              );
            }),
          );
          GoogleAuthBridge.sessionOverride = () => primarySession;
          GoogleAuthBridge.signInOverride = () async {
            pickerCalls++;
            throw StateError('Simulated Google sign-in failure');
          };
        });

        final container = ProviderContainer();
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              home: Scaffold(
                body: Builder(
                  builder: (context) => ElevatedButton(
                    onPressed: () => showAccountPortabilitySheet(
                      context,
                      colors: PhaseConstants.neutralColors,
                      onResetToOnboarding: () {},
                      onStateChanged: () {},
                    ),
                    child: const Text('Open Account Sheet'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Open Account Sheet'));
        await tester.pumpAndSettle();

        expect(find.text('Move history to another Google account'), findsOneWidget);
        await tester.ensureVisible(find.text('Move history to another Google account'));
        await tester.tap(find.text('Move history to another Google account'));
        await tester.pumpAndSettle();

        expect(pickerCalls, 1);
        // LinearProgressIndicator (_busy indicator) must NOT remain stuck visible
        expect(find.byType(LinearProgressIndicator), findsNothing);
        expect(find.textContaining('Could not update account right now'), findsOneWidget);

        // Sheet remains interactive after failure (_busy reset cleanly)
        await tester.ensureVisible(find.text('Move history to another Google account'));
        await tester.tap(find.text('Move history to another Google account'));
        await tester.pumpAndSettle();
        expect(pickerCalls, 2);
        expect(find.byType(LinearProgressIndicator), findsNothing);

        await _disposeTree(tester);
      },
    );
  });
}
