import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:luna_app/core/constants/phase_constants.dart';
import 'package:luna_app/core/models/log_entry.dart';
import 'package:luna_app/core/models/period_entry.dart';
import 'package:luna_app/core/models/user_profile.dart';
import 'package:luna_app/core/services/cycle_daily_intelligence.dart';
import 'package:luna_app/core/services/cycle_engine.dart';
import 'package:luna_app/core/services/storage_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDir;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({'onboarding_complete': true});
    tempDir = await Directory.systemTemp.createTemp('luna_e1_e4_');
    await databaseFactory.setDatabasesPath(tempDir.path);
    await StorageService.init();
  });

  tearDown(() async {
    await StorageService.closeForTest();
    try {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    } catch (_) {}
  });

  test('E1: CycleDailyIntelligence respects actual phase, 35-day baseline, and 1-day period', () {
    // 35-day baseline, 1-day period:
    // Day 2 is Follicular -> must NOT say Peak Flow
    final d2 = CycleDailyIntelligence.getGuidance(
      2,
      CyclePhase.follicular,
      cycleLength: 35,
      periodLength: 1,
    );
    expect(d2.dayHighlight, isNot(contains('Peak Flow')));
    expect(d2.dayHighlight, contains('Follicular'));

    // Day 14 in 35-day cycle is Follicular -> must NOT say Ovulation Peak
    final d14 = CycleDailyIntelligence.getGuidance(
      14,
      CyclePhase.follicular,
      cycleLength: 35,
      periodLength: 1,
    );
    expect(d14.dayHighlight, isNot(contains('Ovulation Peak')));
    expect(d14.dayHighlight, contains('Follicular'));

    // Day 29 in 35-day cycle is NOT extended/overdue
    final d29 = CycleDailyIntelligence.getGuidance(
      29,
      CyclePhase.earlyLuteal,
      cycleLength: 35,
      periodLength: 1,
    );
    expect(d29.dayHighlight, isNot(contains('Extended Cycle')));

    // Day 36 in 35-day cycle IS extended
    final d36 = CycleDailyIntelligence.getGuidance(
      36,
      CyclePhase.lateLuteal,
      cycleLength: 35,
      periodLength: 1,
    );
    expect(d36.dayHighlight, contains('Extended Cycle'));
  });

  test('E2: A 1-day period does not make the next projected cycle Day 2 follicular', () {
    final start = DateTime(2026, 12, 1);
    final profile = UserProfile(
      id: 'u-e2',
      name: 'Meera',
      averageCycleLength: 28,
      averagePeriodLength: 5,
      lastPeriodStart: start,
      createdAt: DateTime(2025, 1, 1),
    );
    final history = [
      PeriodEntry(
        id: 'p-1d',
        startDate: start,
        endDate: start,
        bleedDurationDays: 1,
        isUserSpecifiedDuration: true,
      ),
    ];

    // Current cycle Day 2 (Dec 2) is follicular because this period was 1 day
    final currentDay2 = CycleEngine.phaseForDate(
      DateTime(2026, 12, 2),
      profile,
      asOf: DateTime(2026, 12, 10),
      periodHistory: history,
    );
    expect(currentDay2, CyclePhase.follicular);

    // Next projected cycle Day 2 (Dec 30 = start + 29d) must use 5-day baseline -> menstrual
    final nextCycleDay2 = CycleEngine.phaseForDate(
      DateTime(2026, 12, 30),
      profile,
      asOf: DateTime(2026, 12, 10),
      periodHistory: history,
    );
    expect(nextCycleDay2, CyclePhase.menstrual);
  });

  test('E3: Extending a period preserves existing spotting flow without inventing medium', () async {
    final start = DateTime(2026, 12, 1);
    await StorageService.saveProfile(
      UserProfile(
        id: 'u-e3',
        name: 'Meera',
        averageCycleLength: 28,
        averagePeriodLength: 5,
        lastPeriodStart: start,
        createdAt: DateTime(2025, 1, 1),
      ),
    );
    await StorageService.savePeriodEntry(
      PeriodEntry(id: 'p-e3', startDate: start),
      markStart: true,
    );
    final day3 = DateTime(2026, 12, 3);
    await StorageService.saveLogEntry(
      LogEntry(
        id: 'log-d3',
        date: day3,
        flow: FlowLevel.spotting,
        symptoms: const [],
      ),
    );
    // Extending period to day3 keeps spotting intact
    await StorageService.savePeriodEntry(
      PeriodEntry(
        id: 'p-e3',
        startDate: start,
        endDate: day3,
        bleedDurationDays: 3,
        isUserSpecifiedDuration: true,
      ),
    );
    final savedLog = await StorageService.getLogForDate(day3);
    expect(savedLog?.flow, FlowLevel.spotting);
  });
}
