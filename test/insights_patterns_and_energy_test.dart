import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:luna_app/core/models/log_entry.dart';
import 'package:luna_app/core/models/user_profile.dart';
import 'package:luna_app/core/providers/cycle_provider.dart';
import 'package:luna_app/core/services/cycle_engine.dart';
import 'package:luna_app/core/services/pattern_analysis_service.dart';
import 'package:luna_app/core/services/storage_service.dart';
import 'package:luna_app/features/insights/insights_screen.dart';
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

Future<void> _settle(WidgetTester tester, {int steps = 8}) async {
  for (var i = 0; i < steps; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  late Directory dbDir;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    GoogleFonts.config.allowRuntimeFetching = false;
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    _installStubFonts();
    dbDir = await Directory.systemTemp.createTemp('luna-insights-db-');
    databaseFactory.setDatabasesPath(dbDir.path);
  });

  tearDownAll(() async {
    CycleEngine.clockOverride = null;
    try {
      await dbDir.delete(recursive: true);
    } catch (_) {}
  });

  tearDown(() async {
    CycleEngine.clockOverride = null;
    await StorageService.closeForTest();
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    CycleEngine.clockOverride = () => DateTime(2026, 12, 10, 10, 0); // Thu Dec 10 (Day 3 of Dec 8)
    await StorageService.init();
    await StorageService.saveProfile(
      UserProfile(
        id: 'insights-user',
        name: 'Asha',
        averageCycleLength: 28,
        averagePeriodLength: 5,
        lastPeriodStart: DateTime(2026, 12, 8),
        createdAt: DateTime(2026, 10, 1),
      ),
    );
    await StorageService.setOnboardingComplete();
  });

  test('PatternAnalysisService distinguishes 1-phase incomplete calibration vs analyzedNoPattern vs patternFound', () {
    final anchor = DateTime(2026, 11, 10);
    final profile = UserProfile(
      id: 'p1',
      name: 'Asha',
      averageCycleLength: 28,
      averagePeriodLength: 5,
      lastPeriodStart: anchor,
      createdAt: DateTime(2026, 9, 1),
    );

    // 1. Empty
    final empty = PatternAnalysisService.analyze(logs: const [], profile: profile);
    expect(empty.status, PatternEvaluationStatus.insufficientData);
    expect(empty.hasSufficientData, isFalse);

    // 2. Single day
    final oneDay = PatternAnalysisService.analyze(
      logs: [
        LogEntry(
          id: 'o1',
          date: anchor.add(const Duration(days: 6)),
          mood: MoodLevel.good,
          energyLevel: 4,
          symptoms: const [],
        ),
      ],
      profile: profile,
    );
    expect(oneDay.status, PatternEvaluationStatus.insufficientData);
    expect(oneDay.totalLogsAnalyzed, 1);

    // 3. 10 logs all within Follicular phase (days 6..10 across cycles) -> 1 phase ONLY!
    final singlePhaseLogs = List.generate(10, (i) {
      final cycleOffset = i < 5 ? 0 : -28;
      return LogEntry(
        id: 'sp_$i',
        date: anchor.add(Duration(days: cycleOffset + 6 + (i % 5))),
        mood: MoodLevel.meh,
        energyLevel: 3,
        symptoms: const [],
      );
    });
    final singlePhase = PatternAnalysisService.analyze(logs: singlePhaseLogs, profile: profile);
    expect(singlePhase.totalLogsAnalyzed, 10);
    expect(singlePhase.distinctPhasesWithData, 1);
    expect(singlePhase.hasSufficientData, isFalse);
    expect(singlePhase.status, PatternEvaluationStatus.insufficientData);

    // 4. 10 logs across 2 phases with steady level-3 energy & mood -> analyzedNoPattern!
    final steadyMultiPhase = [
      ...List.generate(
        5,
        (i) => LogEntry(
          id: 'mf_$i',
          date: anchor.add(Duration(days: i)), // Menstrual days 1..5
          mood: MoodLevel.meh,
          energyLevel: 3,
          symptoms: const [],
        ),
      ),
      ...List.generate(
        5,
        (i) => LogEntry(
          id: 'ff_$i',
          date: anchor.add(Duration(days: 6 + i)), // Follicular
          mood: MoodLevel.meh,
          energyLevel: 3,
          symptoms: const [],
        ),
      ),
    ];
    final steady = PatternAnalysisService.analyze(logs: steadyMultiPhase, profile: profile);
    expect(steady.totalLogsAnalyzed, 10);
    expect(steady.distinctPhasesWithData, 2);
    expect(steady.hasSufficientData, isTrue);
    expect(steady.patterns, isEmpty);
    expect(steady.status, PatternEvaluationStatus.analyzedNoPattern);
    expect(steady.aiContextDigest, contains('Evaluated 10 check-ins'));
  });

  testWidgets('Insights hides 10-of-7 contradiction for 1-phase & steady multi-phase and keeps missing energy uninferred', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final errors = <String>[];
    final origOnError = FlutterError.onError;
    FlutterError.onError = (details) {
      errors.add('${details.exceptionAsString()} :: ${details.context?.toDescription() ?? ""}');
    };

    try {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      await tester.runAsync(() => container.read(periodHistoryProvider.notifier).addPeriodStart(DateTime(2026, 12, 8)));

      // First scenario: 10 logs all within Follicular phase across Oct & Nov cycles
      await tester.runAsync(() async {
        await container.read(periodHistoryProvider.notifier).addPeriodStart(DateTime(2026, 11, 10));
        await container.read(periodHistoryProvider.notifier).addPeriodStart(DateTime(2026, 10, 12));
        for (var i = 0; i < 6; i++) {
          await container.read(logEntriesProvider.notifier).addEntry(
                LogEntry(
                  id: 'fol_nov_$i',
                  date: DateTime(2026, 11, 15 + i), // Follicular days 6..11
                  mood: MoodLevel.meh,
                  symptoms: const [],
                ),
              );
        }
        for (var i = 0; i < 4; i++) {
          await container.read(logEntriesProvider.notifier).addEntry(
                LogEntry(
                  id: 'fol_oct_$i',
                  date: DateTime(2026, 10, 17 + i), // Follicular days 6..9
                  mood: MoodLevel.good,
                  symptoms: const [],
                ),
              );
        }
      });

      final router = GoRouter(
        initialLocation: '/insights',
        routes: [
          GoRoute(
            path: '/insights',
            builder: (context, state) => const MediaQuery(
              data: MediaQueryData(
                size: Size(320, 640),
                textScaler: TextScaler.linear(1.5),
              ),
              child: InsightsScreen(),
            ),
          ),
        ],
      );

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(routerConfig: router),
        ),
      );
      await _settle(tester, steps: 12);
      if (errors.isNotEmpty) {
        fail('Initial build errors: ${errors.join("\n---\n")}');
      }

      // Scroll down to Pattern Intelligence
      final scrollFinder = find.byType(Scrollable).first;
      await tester.scrollUntilVisible(
        find.text('Pattern Intelligence'),
        350,
        scrollable: scrollFinder,
      );
      await _settle(tester, steps: 6);

      // Single phase with 10 logs MUST NEVER show "10/7", "10 of 7", or "Analyzing trends"
      expect(find.text('10/7 Check-ins'), findsNothing);
      expect(find.textContaining('10 of 7'), findsNothing);
      expect(find.text('Analyzing trends'), findsNothing);
      expect(find.text('1/2 Phases'), findsOneWidget);

      // Now log entries in Menstrual phase (Dec 8 Tue energy=1, Dec 9 Wed mood=thriving/null energy, Dec 10 Thu energy=4)
      await tester.runAsync(() async {
        await container.read(logEntriesProvider.notifier).addEntry(
              LogEntry(
                id: 'w_tue',
                date: DateTime(2026, 12, 8),
                mood: MoodLevel.meh,
                energyLevel: 1,
                symptoms: const [],
              ),
            );
        await container.read(logEntriesProvider.notifier).addEntry(
              LogEntry(
                id: 'w_wed',
                date: DateTime(2026, 12, 9),
                mood: MoodLevel.thriving, // NO energy!
                symptoms: const [],
              ),
            );
        await container.read(logEntriesProvider.notifier).addEntry(
              LogEntry(
                id: 'w_thu',
                date: DateTime(2026, 12, 10),
                mood: MoodLevel.good,
                energyLevel: 4,
                symptoms: const [],
              ),
            );
      });
      await _settle(tester, steps: 8);

      // Now >= 7 logs across 2 phases (Menstrual + Follicular) with no discovered pattern -> analyzedNoPattern
      expect(find.text('Steady baseline'), findsOneWidget);
      expect(find.text('No strong shift yet'), findsOneWidget);
      expect(find.text('Upcoming discoveries'), findsNothing);
      expect(find.text('Analyzing trends'), findsNothing);
      expect(find.textContaining('of 7'), findsNothing);

      // Scroll back up to Weekly Energy chart
      await tester.scrollUntilVisible(
        find.text('Energy This Week'),
        -350,
        scrollable: scrollFinder,
      );
      await _settle(tester, steps: 6);
      expect(find.text('Energy This Week'), findsOneWidget);
      expect(find.text('1–5 scale · 2/7 days'), findsOneWidget);
      expect(find.textContaining('1 Low · 3 Steady · 5 Peak'), findsOneWidget);
      // Missing days (5 of them: Mon, Wed mood-only, Fri, Sat, Sun) show '--', NOT '0' or inferred mood score
      expect(find.text('--'), findsNWidgets(5));
      expect(find.text('1'), findsOneWidget);
      expect(find.text('4'), findsOneWidget);

      expect(errors, isEmpty);
    } finally {
      FlutterError.onError = origOnError;
    }
  }, timeout: const Timeout(Duration(seconds: 25)));
}
