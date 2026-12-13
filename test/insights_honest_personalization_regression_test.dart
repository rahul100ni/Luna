import 'package:flutter_test/flutter_test.dart';
import 'package:luna_app/core/constants/phase_constants.dart';
import 'package:luna_app/core/models/log_entry.dart';
import 'package:luna_app/core/models/period_entry.dart';
import 'package:luna_app/core/models/user_profile.dart';
import 'package:luna_app/core/services/cycle_engine.dart';
import 'package:luna_app/core/services/pattern_analysis_service.dart';

void main() {
  List<LogEntry> buildF1Logs(DateTime start) {
    final logs = <LogEntry>[];
    for (int day = 1; day <= 24; day++) {
      if ((day >= 1 && day <= 8) ||
          (day >= 14 && day <= 16) ||
          (day >= 22 && day <= 24)) {
        int? energy;
        if (day >= 6 && day <= 8) energy = 5;
        if ((day >= 14 && day <= 16) || (day >= 22 && day <= 24)) energy = 1;
        final cramps = (day == 4 || day == 5) ? CrampLevel.severe : null;
        logs.add(
          LogEntry(
            id: 'l-$day',
            date: start.addCalendarDays(day - 1),
            energyLevel: energy,
            cramps: cramps,
            symptoms: const ['Fatigue'],
          ),
        );
      }
    }
    return logs;
  }

  test('F1: Unknown cycle length with 1 anchored cycle withholds phase-based patterns', () {
    final start = DateTime(2026, 11, 17);
    final asOf = start.addCalendarDays(26); // Day 27
    final profile = UserProfile(
      id: 'u-f1',
      name: 'Meera',
      averageCycleLength: 28,
      averagePeriodLength: 5,
      lastPeriodStart: start,
      createdAt: DateTime(2025, 1, 1),
    );
    final history = [PeriodEntry(id: 'p-f1', startDate: start)];
    final result = PatternAnalysisService.analyze(
      logs: buildF1Logs(start),
      profile: profile,
      periodHistory: history,
      asOf: asOf,
      isCycleLengthUnknown: true,
    );
    expect(result.hasSufficientData, isFalse);
    expect(result.patterns, isEmpty);
    expect(result.aiContextDigest, contains('Calibration in progress'));
  });

  test('F2+F4: Known baseline reports accurate days, direction, Emerging confidence, and clean UTF-8 icons', () {
    final start = DateTime(2026, 11, 17);
    final asOf = start.addCalendarDays(26); // Day 27
    final profile = UserProfile(
      id: 'u-f2',
      name: 'Meera',
      averageCycleLength: 28,
      averagePeriodLength: 5,
      lastPeriodStart: start,
      createdAt: DateTime(2025, 1, 1),
    );
    final history = [PeriodEntry(id: 'p-f2', startDate: start)];
    final result = PatternAnalysisService.analyze(
      logs: buildF1Logs(start),
      profile: profile,
      periodHistory: history,
      asOf: asOf,
      isCycleLengthUnknown: false,
    );

    expect(result.patterns, isNotEmpty);
    for (final p in result.patterns) {
      expect(p.confidence, 'Emerging');
      expect(p.emoji.contains('ð'), isFalse);
      expect(p.emoji.contains('â'), isFalse);
      expect(p.description.contains('Days 10-14'), isFalse);
    }
    final crampPattern =
        result.patterns.where((p) => p.id == 'cramp_velocity').firstOrNull;
    expect(crampPattern, isNotNull);
    expect(crampPattern!.description, contains('Days 4-5'));
    expect(crampPattern.description, isNot(contains('Days 1-2')));
  });

  test('F3: Symptom-only check-ins with zero energy entries never invent 3.0/5', () {
    final start = DateTime(2026, 11, 1);
    final profile = UserProfile(
      id: 'u-f3',
      name: 'Meera',
      averageCycleLength: 28,
      averagePeriodLength: 5,
      lastPeriodStart: start,
      createdAt: DateTime(2025, 1, 1),
    );
    final history = [PeriodEntry(id: 'p-f3', startDate: start)];
    final logs = [
      for (final day in [1, 2, 3, 7, 8, 9, 10])
        LogEntry(
          id: 'sym-$day',
          date: start.addCalendarDays(day - 1),
          symptoms: const ['Headache'],
        ),
    ];

    final result = PatternAnalysisService.analyze(
      logs: logs,
      profile: profile,
      periodHistory: history,
      asOf: start.addCalendarDays(12),
    );
    expect(result.energyLogsAnalyzed, 0);
    expect(result.phaseEnergyAverages, isEmpty);
    expect(result.phaseEnergyAverages.containsKey(CyclePhase.menstrual), isFalse);
    expect(result.phaseEnergyAverages.containsKey(CyclePhase.follicular), isFalse);
    expect(result.aiContextDigest, contains('Not yet logged'));
    expect(result.aiContextDigest, isNot(contains('3.0/5')));
  });
}
