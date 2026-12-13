import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:luna_app/core/models/log_entry.dart';
import 'package:luna_app/core/models/period_entry.dart';
import 'package:luna_app/core/models/user_profile.dart';
import 'package:luna_app/core/services/cloud_ground_truth_service.dart';
import 'package:luna_app/core/services/notification_service.dart';
import 'package:luna_app/core/services/pattern_analysis_service.dart';
import 'package:luna_app/core/services/storage_service.dart';
import 'package:luna_app/features/calendar/calendar_screen.dart';
import 'package:luna_app/features/log/log_screen.dart';

void _installOfflineGoogleFontsAssets() {
  GoogleFonts.config.allowRuntimeFetching = false;
  const fontFiles = <String>[
    'google_fonts/CormorantGaramond-Light.ttf',
    'google_fonts/CormorantGaramond-Regular.ttf',
    'google_fonts/CormorantGaramond-Medium.ttf',
    'google_fonts/CormorantGaramond-SemiBold.ttf',
    'google_fonts/CormorantGaramond-Bold.ttf',
    'google_fonts/CormorantGaramond-Italic.ttf',
    'google_fonts/DMSans-Regular.ttf',
    'google_fonts/DMSans-Italic.ttf',
    'google_fonts/DMSans-Medium.ttf',
    'google_fonts/DMSans-SemiBold.ttf',
    'google_fonts/DMSans-Bold.ttf',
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

Future<void> _drain(WidgetTester tester, {int cycles = 6}) async {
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

  setUp(() async {
    SharedPreferences.setMockInitialValues({'onboarding_complete': true});
    tempDir = await Directory.systemTemp.createTemp('luna_p2_p2_');
    await databaseFactory.setDatabasesPath(tempDir.path);
    CloudGroundTruthService.resetQueueForTest();
    NotificationService.resetForTest();
    await StorageService.init();
  });

  tearDown(() async {
    await StorageService.closeForTest();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  testWidgets(
      'Issue 13: Calendar Still bleeding reopens prematurely ended period and preserves spotting without inventing medium flow',
      (tester) async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final start = today.subtract(const Duration(days: 3));
    final prematureEnd = today.subtract(const Duration(days: 2));

    await tester.runAsync(() async {
      await StorageService.saveProfile(
        UserProfile(
          id: 'p1',
          name: 'Test',
          lastPeriodStart: start,
          averageCycleLength: 28,
          averagePeriodLength: 5,
          createdAt: start,
        ),
      );
      await StorageService.savePeriodEntry(
        PeriodEntry(
          id: 'per-1',
          startDate: start,
          endDate: prematureEnd,
          bleedDurationDays: 2,
          isUserSpecifiedDuration: true,
        ),
      );
      await StorageService.saveLogEntry(
        LogEntry(
          id: 'log_${today.year}_${today.month}_${today.day}',
          date: today,
          flow: FlowLevel.spotting,
          symptoms: const [],
        ),
      );
    });

    final container = ProviderContainer();
    addTearDown(container.dispose);

    final router = GoRouter(
      initialLocation: '/calendar',
      routes: [
        GoRoute(
          path: '/calendar',
          builder: (_, __) => const CalendarScreen(),
        ),
        GoRoute(
          path: '/log',
          builder: (_, __) => const SizedBox.shrink(),
        ),
      ],
    );
    addTearDown(router.dispose);

    await tester.binding.setSurfaceSize(const Size(393, 852));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await _drain(tester, cycles: 8);

    final stillBleedingFinder = find.text('Still bleeding');
    final scrollables = find.byType(Scrollable);
    for (int i = 0; i < 8 && stillBleedingFinder.evaluate().isEmpty; i++) {
      if (scrollables.evaluate().isNotEmpty) {
        await tester.drag(scrollables.first, const Offset(0, -250));
      }
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(stillBleedingFinder, findsOneWidget);
    await tester.ensureVisible(stillBleedingFinder);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(stillBleedingFinder);
    await _drain(tester, cycles: 6);

    final periods = await tester.runAsync(StorageService.getPeriodHistory) ?? [];
    expect(periods.length, 1);
    expect(periods.first.endDate, isNull);
    expect(periods.first.isUserSpecifiedDuration, isFalse);

    final logs = await tester.runAsync(StorageService.getLogEntries) ?? [];
    final todayLog = logs.firstWhere(
      (l) =>
          l.date.year == today.year &&
          l.date.month == today.month &&
          l.date.day == today.day,
    );
    expect(todayLog.flow, FlowLevel.spotting);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 200));
  });

  test(
      'Issue 14: PatternAnalysisService rejects inverted luteal drop and never marks single-cycle pattern Confirmed',
      () {
    final anchor = DateTime(2026, 3, 1);
    final priorAnchor = DateTime(2026, 2, 1);
    final profile = UserProfile(
      id: 'p14',
      name: 'Pattern Test',
      lastPeriodStart: anchor,
      averageCycleLength: 28,
      averagePeriodLength: 5,
      createdAt: priorAnchor,
    );
    final periods = [
      PeriodEntry(id: 'c1', startDate: priorAnchor, bleedDurationDays: 5),
      PeriodEntry(id: 'c2', startDate: anchor, bleedDurationDays: 5),
    ];

    final invertedLogs = <LogEntry>[
      for (final d in [6, 7, 8])
        LogEntry(
          id: 'f_$d',
          date: anchor.add(Duration(days: d)),
          energyLevel: 1,
          symptoms: const [],
        ),
      for (final d in [23, 24, 25, 26])
        LogEntry(
          id: 'l_$d',
          date: anchor.add(Duration(days: d)),
          energyLevel: 2,
          symptoms: const [],
        ),
    ];
    final invertedResult = PatternAnalysisService.analyze(
      logs: invertedLogs,
      profile: profile,
      periodHistory: periods,
      asOf: anchor.add(const Duration(days: 27)),
    );
    expect(
      invertedResult.patterns.where((p) => p.id == 'luteal_energy_trough'),
      isEmpty,
    );

    final singleCycleDropLogs = <LogEntry>[
      for (final d in [6, 7, 8])
        LogEntry(
          id: 'sf_$d',
          date: anchor.add(Duration(days: d)),
          energyLevel: 5,
          symptoms: const [],
        ),
      for (final d in [23, 24, 25, 26])
        LogEntry(
          id: 'sl_$d',
          date: anchor.add(Duration(days: d)),
          energyLevel: 1,
          symptoms: const [],
        ),
    ];
    final singleCycleResult = PatternAnalysisService.analyze(
      logs: singleCycleDropLogs,
      profile: profile,
      periodHistory: periods,
      asOf: anchor.add(const Duration(days: 27)),
    );
    final trough = singleCycleResult.patterns
        .firstWhere((p) => p.id == 'luteal_energy_trough');
    expect(trough.confidence, 'Emerging');

    final multiCycleLogs = <LogEntry>[
      ...singleCycleDropLogs,
      LogEntry(
        id: 'c1_l1',
        date: priorAnchor.add(const Duration(days: 24)),
        energyLevel: 1,
        symptoms: const [],
      ),
    ];
    final multiCycleResult = PatternAnalysisService.analyze(
      logs: multiCycleLogs,
      profile: profile,
      periodHistory: periods,
      asOf: anchor.add(const Duration(days: 27)),
    );
    final confirmedTrough = multiCycleResult.patterns
        .firstWhere((p) => p.id == 'luteal_energy_trough');
    expect(confirmedTrough.confidence, 'Confirmed');
  });

  test(
      'Issue 16: NotificationService deduplicates rapid duplicate taps but allows next-day recurring payload',
      () async {
    await StorageService.saveProfile(
      UserProfile(
        id: 'p16',
        name: 'Notif Test',
        lastPeriodStart: DateTime(2026, 3, 1),
        averageCycleLength: 28,
        averagePeriodLength: 5,
        createdAt: DateTime(2026, 3, 1),
      ),
    );
    final navigated = <String>[];
    NotificationService.onNavigateToRoute = navigated.add;

    final payload = NotificationService.encodePayload(
      route: '/luna',
      type: 'daily_checkin',
      accountScope: StorageService.activeScope,
    );
    final day1 = DateTime(2026, 3, 10, 20, 0);

    NotificationService.handleNotificationPayload(payload, now: day1);
    expect(navigated, ['/luna']);

    NotificationService.handleNotificationPayload(
      payload,
      now: day1.add(const Duration(seconds: 1)),
    );
    expect(navigated, ['/luna']);

    NotificationService.handleNotificationPayload(
      payload,
      now: day1.add(const Duration(days: 1)),
    );
    expect(navigated, ['/luna', '/luna']);
  });

  testWidgets(
      'Issue 17: LogScreen renders symptom chips without RenderFlex overflow at 320x640 @ 200% and 360x740 @ 150%',
      (tester) async {
    await tester.runAsync(() async {
      await StorageService.saveProfile(
        UserProfile(
          id: 'p17',
          name: 'A11y Test',
          lastPeriodStart: DateTime.now().subtract(const Duration(days: 5)),
          averageCycleLength: 28,
          averagePeriodLength: 5,
          createdAt: DateTime.now().subtract(const Duration(days: 5)),
        ),
      );
    });

    final errors = <FlutterErrorDetails>[];
    final prevOnError = FlutterError.onError;
    FlutterError.onError = (details) {
      errors.add(details);
    };

    try {
      for (final spec in [
        (size: const Size(320, 640), scale: 2.0),
        (size: const Size(360, 740), scale: 1.5),
      ]) {
        errors.clear();
        final container = ProviderContainer();
        await tester.binding.setSurfaceSize(spec.size);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  textScaler: TextScaler.linear(spec.scale),
                ),
                child: child!,
              ),
              home: const LogScreen(),
            ),
          ),
        );
        await _drain(tester, cycles: 8);

        final scrollable = find.byType(Scrollable).first;
        for (int i = 0; i < 6; i++) {
          await tester.drag(scrollable, const Offset(0, -300));
          await tester.pump(const Duration(milliseconds: 50));
        }

        final overflowErrors = errors
            .where((e) => e.exceptionAsString().contains('RenderFlex overflowed'))
            .toList();
        expect(
          overflowErrors,
          isEmpty,
          reason:
              'Unexpected RenderFlex overflow at ${spec.size} @ ${spec.scale}x: $overflowErrors',
        );

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 100));
        container.dispose();
      }
    } finally {
      FlutterError.onError = prevOnError;
      await tester.binding.setSurfaceSize(null);
    }
  });
}
