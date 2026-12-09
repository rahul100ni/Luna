import 'dart:io';
import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:luna_app/core/models/log_entry.dart';
import 'package:luna_app/core/models/luna_memory_entry.dart';
import 'package:luna_app/core/models/period_entry.dart';
import 'package:luna_app/core/models/user_profile.dart';
import 'package:luna_app/core/providers/cycle_provider.dart';
import 'package:luna_app/core/services/cloud_ground_truth_service.dart';
import 'package:luna_app/core/services/cycle_engine.dart';
import 'package:luna_app/core/services/cycle_refinement_service.dart';
import 'package:luna_app/core/services/luna_ai_orchestrator.dart';
import 'package:luna_app/core/services/pattern_analysis_service.dart';
import 'package:luna_app/core/services/storage_service.dart';
import 'package:path/path.dart' as path;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _FailingExecutor implements LunaActionExecutor {
  @override
  Future<void> addPeriodStart(DateTime date, {String source = 'ai'}) async =>
      throw StateError('Injected disk error on addPeriodStart');

  @override
  Future<void> clearPeriodStop(DateTime date) async =>
      throw StateError('Injected disk error on clearPeriodStop');

  @override
  Future<void> deleteMemory(String id) async =>
      throw StateError('Injected disk error on deleteMemory');

  @override
  Future<void> editPeriodEntry(String id, DateTime newDate) async =>
      throw StateError('Injected disk error on editPeriodEntry');

  @override
  CycleState? readCycleState() => null;

  @override
  CycleGapAnalysis? readGapAnalysis() => null;

  @override
  LongitudinalProfile? readPatternProfile() => null;

  @override
  void triggerCloudSync() {}

  @override
  List<LogEntry> readLogEntries() => const [];

  @override
  Future<List<LunaMemoryEntry>> readMemories({bool includeMeta = false}) async => const [];

  @override
  List<PeriodEntry> readPeriodHistory() => const [];

  @override
  UserProfile? readProfile() => UserProfile(
        id: 'u1',
        name: 'Aanya',
        averageCycleLength: 28,
        averagePeriodLength: 5,
        createdAt: DateTime(2025, 1, 1),
      );

  @override
  Future<void> recordPeriodStop(DateTime stopDate) async =>
      throw StateError('Injected disk error on recordPeriodStop');

  @override
  Future<void> removePeriodEntry(String id) async =>
      throw StateError('Injected disk error on removePeriodEntry');

  @override
  Future<void> saveLogEntry(LogEntry entry, {bool removeStart = false}) async =>
      throw StateError('Injected disk error on saveLogEntry');

  @override
  Future<String> saveMemory(LunaMemoryEntry entry) async =>
      throw StateError('Injected disk error on saveMemory');

  @override
  Future<void> updateDietPreference(String diet) async =>
      throw StateError('Injected disk error on updateDietPreference');

  @override
  Future<void> updatePeriodStart(DateTime newDate, {DateTime? oldDate}) async =>
      throw StateError('Injected disk error on updatePeriodStart');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDir;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  Future<void> resetDb({bool unknownCycle = false, bool unknownPeriod = false}) async {
    await StorageService.closeForTest();
    try {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    } catch (_) {}
    tempDir = await Directory.systemTemp.createTemp('luna-adv-');
    await databaseFactory.setDatabasesPath(tempDir.path);
    SharedPreferences.setMockInitialValues({
      'onboarding_complete': true,
      'cycle_length_unknown': unknownCycle,
      'period_length_unknown': unknownPeriod,
    });
    CloudGroundTruthService.resetQueueForTest();
    await StorageService.init();
    await StorageService.saveProfile(
      UserProfile(
        id: 'u1',
        name: 'Maya',
        averageCycleLength: 28,
        averagePeriodLength: 5,
        createdAt: DateTime(2025, 1, 1),
      ),
    );
  }

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('luna-adv-init-');
    await resetDb();
  });

  tearDown(() async {
    CloudGroundTruthService.resetQueueForTest();
    await StorageService.closeForTest();
    try {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    } catch (_) {}
  });

  group('Pass 5 Randomized State-Machine, Migration & Fault-Injection Tests', () {
    test('Seeded random period & log state machine preserves ALL invariants across 120 ops and restarts', () async {
      await http.runWithClient(() async {
        final rng = Random(20261209);
        final baseDay = DateTime(2025, 1, 1);
        final today = DateTime(2026, 6, 15);
        final totalDays = today.calendarDaysDifference(baseDay);

        var container = ProviderContainer();
        addTearDown(() => container.dispose());
        await container.read(periodHistoryProvider.notifier).ready;
        await container.read(logEntriesProvider.notifier).ready;

        Future<void> verifyGlobalInvariants() async {
          final history = container.read(periodHistoryProvider);
          final logs = container.read(logEntriesProvider);
          final profile = container.read(profileProvider);
          final cycleState = container.read(cycleStateProvider);

          // 1. Period history dates unique, descending, valid range, exact gaps
          final seenPeriodKeys = <String>{};
          for (int i = 0; i < history.length; i++) {
            final p = history[i];
            final sNorm = p.startDate.toCalendarDate();
            final key = '${sNorm.year}-${sNorm.month}-${sNorm.day}';
            expect(seenPeriodKeys.add(key), isTrue, reason: 'Duplicate start $key');
            if (p.endDate != null) {
              final eNorm = p.endDate!.toCalendarDate();
              expect(eNorm.isBefore(sNorm), isFalse, reason: 'endDate before startDate');
              expect(
                p.bleedDurationDays,
                eNorm.calendarDaysDifference(sNorm) + 1,
                reason: 'bleedDurationDays mismatch',
              );
            }
            if (i + 1 < history.length) {
              final prev = history[i + 1];
              expect(
                sNorm.isAfter(prev.startDate.toCalendarDate()),
                isTrue,
                reason: 'History not descending at $i',
              );
            }
          }

          // 2. Profile anchor tracks newest period
          if (history.isEmpty) {
            expect(profile?.lastPeriodStart, isNull);
          } else {
            expect(
              profile?.lastPeriodStart?.calendarDaysDifference(history.first.startDate),
              0,
            );
          }

          // 3. Log entries unique per calendar day & agree on periodStarted with SQLite periods
          final dbPeriods = await StorageService.getPeriodHistory();
          final dbPeriodKeys = dbPeriods
              .map((p) {
                final d = p.startDate.toCalendarDate();
                return '${d.year}-${d.month}-${d.day}';
              })
              .toSet();
          final seenLogKeys = <String>{};
          for (final l in logs) {
            final d = l.date.toCalendarDate();
            final lk = '${d.year}-${d.month}-${d.day}';
            expect(seenLogKeys.add(lk), isTrue, reason: 'Duplicate log $lk');
            expect(l.periodStarted, dbPeriodKeys.contains(lk),
                reason: 'periodStarted mismatch on $lk');
          }

          // 4. CycleState invariants
          if (history.isNotEmpty) {
            expect(cycleState?.isAnchored, isTrue);
            expect((cycleState?.dayOfCycle ?? 0) >= 1, isTrue);
          }
        }

        for (int step = 0; step < 120; step++) {
          final op = rng.nextInt(7);
          final randomDay = baseDay.addCalendarDays(rng.nextInt(totalDays));
          final pNotifier = container.read(periodHistoryProvider.notifier);
          final lNotifier = container.read(logEntriesProvider.notifier);
          final currentHistory = container.read(periodHistoryProvider);

          if (op == 0) {
            await pNotifier.addPeriodStart(randomDay, source: 'random');
          } else if (op == 1 && currentHistory.isNotEmpty) {
            final target = currentHistory[rng.nextInt(currentHistory.length)];
            final stop = target.startDate.addCalendarDays(rng.nextInt(6));
            if (!stop.isAfter(today)) {
              await pNotifier.recordPeriodStop(stop);
            }
          } else if (op == 2 && currentHistory.isNotEmpty) {
            final target = currentHistory[rng.nextInt(currentHistory.length)];
            await pNotifier.clearPeriodStop(target.startDate);
          } else if (op == 3 && currentHistory.isNotEmpty) {
            final target = currentHistory[rng.nextInt(currentHistory.length)];
            final shifted = target.startDate.addCalendarDays(rng.nextInt(5) - 2);
            if (!shifted.isAfter(today)) {
              await pNotifier.editPeriodEntry(target.id, shifted);
            }
          } else if (op == 4 && currentHistory.isNotEmpty && rng.nextBool()) {
            final target = currentHistory[rng.nextInt(currentHistory.length)];
            await pNotifier.removePeriodEntry(target.id);
          } else if (op == 5) {
            final entry = LogEntry(
              id: 'rand_${step}_${rng.nextInt(999)}',
              date: randomDay,
              mood: rng.nextBool() ? MoodLevel.values[rng.nextInt(MoodLevel.values.length)] : null,
              energyLevel: rng.nextBool() ? rng.nextInt(5) + 1 : null,
              flow: rng.nextBool() ? FlowLevel.values[rng.nextInt(FlowLevel.values.length)] : null,
              cramps: rng.nextBool() ? CrampLevel.values[rng.nextInt(CrampLevel.values.length)] : null,
              symptoms: rng.nextBool() ? const ['Headache'] : const [],
            );
            await lNotifier.addEntry(entry);
          } else if (op == 6 && step % 20 == 0) {
            // Simulate cold app restart
            container.dispose();
            await StorageService.closeForTest();
            await StorageService.init();
            container = ProviderContainer();
            await container.read(periodHistoryProvider.notifier).ready;
            await container.read(logEntriesProvider.notifier).ready;
          }

          await verifyGlobalInvariants();
        }
      }, () => MockClient((_) async => http.Response('offline', 503)));
    });

    test('Multi-month chaotic + delayed history triggers calibration, gap analysis, and non-destructive drift alert', () async {
      await resetDb(unknownCycle: true, unknownPeriod: true);
      final container = ProviderContainer();
      addTearDown(container.dispose);
      await container.read(periodHistoryProvider.notifier).ready;

      // 1. Add chaotic non-physiological 10-day gap + 3 valid ~34-day gaps
      final pNotifier = container.read(periodHistoryProvider.notifier);
      final base = DateTime(2025, 1, 1);
      await pNotifier.addPeriodStart(base, source: 'manual');
      await pNotifier.addPeriodStart(base.addCalendarDays(10), source: 'manual'); // 10-day outlier!
      await pNotifier.addPeriodStart(base.addCalendarDays(44), source: 'manual'); // 34d
      await pNotifier.addPeriodStart(base.addCalendarDays(78), source: 'manual'); // 34d
      await pNotifier.addPeriodStart(base.addCalendarDays(112), source: 'manual'); // 34d

      // Unknown baseline calibrates cleanly once 3 physiological 21-45d gaps exist
      expect(StorageService.isCycleLengthUnknown(), isFalse);
      expect(container.read(profileProvider)?.averageCycleLength, 34);

      // Simulate user later setting manual 28d in Settings, while empirical average is 34d -> Drift alert triggers without overwriting!
      await StorageService.saveProfile(
        container.read(profileProvider)!.copyWith(averageCycleLength: 28),
      );
      await StorageService.setCycleLengthCalibrated();
      container.invalidate(profileProvider);
      final refineMsg = await CycleRefinementService.checkAndRefine(
        profile: container.read(profileProvider)!,
        allEntries: container.read(logEntriesProvider),
        onUpdateCycle: (v) async => container
            .read(profileProvider.notifier)
            .updateCycleLengths(cycleLength: v, periodLength: 5),
        onUpdatePeriod: (_) async {},
      );
      expect(refineMsg, isNull);
      expect(StorageService.getProfile()?.averageCycleLength, 28); // Protected!

      final drift = container.read(cycleBaselineDriftProvider);
      expect(drift, isNotNull);
      expect(drift!.currentBaseline, 28);
      expect(drift.suggestedBaseline, 34);
    });

    test('Metamorphic serialization & UTC/local timezone boundary invariance', () async {
      final utcDateOnly = DateTime.utc(2025, 11, 5);
      final utcSubDayStart = DateTime.utc(2025, 11, 6, 12, 0);
      final pDateOnly = PeriodEntry(
        id: 'tz-date-only',
        startDate: utcDateOnly,
        endDate: DateTime.utc(2025, 11, 9),
        bleedDurationDays: 5,
        isUserSpecifiedDuration: true,
        source: 'manual',
      );
      await StorageService.savePeriodEntry(pDateOnly, markStart: true);
      final read = (await StorageService.getPeriodHistory()).single;
      expect(read.startDate.calendarDaysDifference(DateTime(2025, 11, 5)), 0);
      expect(read.endDate?.calendarDaysDifference(DateTime(2025, 11, 9)), 0);
      expect(utcSubDayStart.toCalendarDate(), utcSubDayStart.toLocal().toCalendarDate());

      // Idempotent double log save does not duplicate
      final l = LogEntry(
        id: 'log-id-1',
        date: DateTime.utc(2025, 11, 7, 23, 45),
        mood: MoodLevel.good,
        symptoms: const ['Bloating', 'Headache'],
      );
      final expectedLogDay = l.date.toCalendarDate();
      await StorageService.saveLogEntry(l);
      await StorageService.saveLogEntry(l.copyWith(id: 'log-id-2'));
      final logs = await StorageService.getLogEntries();
      expect(logs.where((e) => e.date.calendarDaysDifference(expectedLogDay) == 0).length, 1);
      final round = PeriodEntry.fromMap(read.toMap());
      expect(round.id, read.id);
      expect(round.bleedDurationDays, read.bleedDurationDays);
    });

    test('Real SQLite schema v1 -> v5 upgrade migrates legacy periodStarted and duplicate logs cleanly', () async {
      await StorageService.closeForTest();
      final dbDir = await Directory.systemTemp.createTemp('luna-v1-mig-');
      addTearDown(() async {
        try {
          if (await dbDir.exists()) await dbDir.delete(recursive: true);
        } catch (_) {}
      });
      await databaseFactory.setDatabasesPath(dbDir.path);
      final dbFile = path.join(dbDir.path, 'luna.db');
      SharedPreferences.setMockInitialValues({'onboarding_complete': true});

      // Hand-build authentic schema v1 database (no sleepQuality, no period_history, no luna_memories)
      final legacyDb = await openDatabase(
        dbFile,
        version: 1,
        onCreate: (db, _) async {
          await db.execute('''
            CREATE TABLE log_entries (
              id TEXT PRIMARY KEY,
              date TEXT NOT NULL,
              mood INTEGER,
              energyLevel INTEGER,
              flow INTEGER,
              cramps INTEGER,
              symptoms TEXT NOT NULL,
              notes TEXT,
              periodStarted INTEGER DEFAULT 0
            )
          ''');
        },
      );
      await legacyDb.insert('log_entries', {
        'id': 'leg-1',
        'date': '2025-10-08T09:15:00.000',
        'mood': 1,
        'symptoms': '["Headache"]',
        'periodStarted': 'true',
      });
      await legacyDb.insert('log_entries', {
        'id': 'leg-1b',
        'date': '2025-10-08T18:30:00.000',
        'energyLevel': 4,
        'symptoms': '["Fatigue"]',
        'periodStarted': 0,
      });
      await legacyDb.close();

      await StorageService.init();

      final periods = await StorageService.getPeriodHistory();
      expect(periods.length, 1);
      expect(periods.first.startDate.calendarDaysDifference(DateTime(2025, 10, 8)), 0);

      final oct8 = await StorageService.getLogForDate(DateTime(2025, 10, 8));
      expect(oct8, isNotNull);
      expect(oct8!.mood, MoodLevel.values[1]);
      expect(oct8.energyLevel, 4);
      expect(oct8.symptoms, containsAll(['Headache', 'Fatigue']));
      expect(oct8.periodStarted, isTrue);

      // Verify upgraded DB accepts new sleepQuality and luna_memories tables cleanly
      await StorageService.saveMemory(
        LunaMemoryEntry(
          id: 'm-leg',
          category: 'preference',
          content: 'Drinks peppermint tea',
          createdAt: DateTime(2025, 10, 8),
        ),
      );
      final mems = await StorageService.getMemories(includeMeta: false);
      expect(mems.single.content, 'Drinks peppermint tea');
    });

    test('Fault injection: failing storage executor blocks dependent actions and never crashes orchestrator', () async {
      final orch = LunaAiOrchestrator();
      final failingExec = _FailingExecutor();

      final plan = await orch.planTurn(
        userText: 'My period started November 6. It ended November 10. Today headache.',
        referenceDate: DateTime(2026, 11, 13),
        executor: failingExec,
      );
      final report = await orch.executePlan(plan: plan, executor: failingExec);

      expect(report.failedItems.length, greaterThanOrEqualTo(2));
      expect(
        report.items.any((i) =>
            i.type == AiActionType.endPeriod &&
            i.executionStatus == AiExecutionStatus.blockedByDependency),
        isTrue,
      );
      expect(report.appliedEffects, isEmpty);
    });
  });
}
