import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:luna_app/core/providers/cycle_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:luna_app/core/models/log_entry.dart';
import 'package:luna_app/core/models/period_entry.dart';
import 'package:luna_app/core/models/user_profile.dart';
import 'package:luna_app/core/services/cycle_engine.dart';
import 'package:luna_app/core/services/cloud_ground_truth_service.dart';
import 'package:luna_app/core/services/storage_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late Database db;
  final first = DateTime(2024, 2, 29);
  final next = DateTime(2024, 3, 3);
  final later = DateTime(2024, 4, 1);

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('luna-stability-');
    await databaseFactory.setDatabasesPath(directory.path);
    SharedPreferences.setMockInitialValues({});
    await StorageService.init();
    db = await databaseFactory.openDatabase('${directory.path}/luna.db');
  });
  tearDown(() async {
    await db.close();
    await directory.delete(recursive: true);
  });

  test('close starts survive reverse insertion and reopening', () async {
    await StorageService.savePeriodEntry(PeriodEntry(id: 'b', startDate: next));
    await StorageService.savePeriodEntry(PeriodEntry(id: 'a', startDate: first));
    await db.close();
    await StorageService.init();
    db = await databaseFactory.openDatabase('${directory.path}/luna.db');
    expect((await StorageService.getPeriodHistory()).map((p) => p.id), ['b', 'a']);
  });

  test('opening with a later cycle preserves a note-free historical symptom', () async {
    await StorageService.savePeriodEntry(PeriodEntry(id: 'a', startDate: first));
    await StorageService.savePeriodEntry(PeriodEntry(id: 'c', startDate: later));
    await StorageService.saveLogEntry(LogEntry(id: 'log', date: first,
        symptoms: ['Headache'], cramps: CrampLevel.severe));
    await StorageService.init();
    final log = await StorageService.getLogForDate(first);
    expect(log!.symptoms, ['Headache']);
    expect(log.cramps, CrampLevel.severe);
  });

  test('sparse flow does not invent an end date on a later cycle', () async {
    for (final date in [first, later]) {
      await StorageService.savePeriodEntry(PeriodEntry(id: date.toString(), startDate: date));
      await StorageService.saveLogEntry(LogEntry(id: date.toString(), date: date,
          flow: FlowLevel.light, symptoms: []));
    }
    await StorageService.init();
    expect((await StorageService.getPeriodHistory()).last.endDate, isNull);
  });

  test('short closed cycles can be opened on every day', () {
    final profile = UserProfile(id: 'id', name: 'Test', averageCycleLength: 28,
        averagePeriodLength: 1, lastPeriodStart: next, createdAt: first);
    final history = [PeriodEntry(id: 'a', startDate: first),
      PeriodEntry(id: 'b', startDate: next)];
    for (var day = 1; day <= 3; day++) {
      final date = DateTime(2024, 2, 28 + day);
      final state = CycleEngine.calculateForDate(profile, date, periodHistory: history);
      expect(state?.dayOfCycle, day);
      expect(state?.nextPeriodDate, next);
    }
  });
  test('period corrections move only the marker, preserve observations and recompute gaps', () async {
    final log = LogEntry(id: 'feb', date: first, symptoms: ['Headache'], flow: FlowLevel.heavy);
    await StorageService.saveLogEntry(log);
    final start = PeriodEntry(id: 'p', startDate: first, endDate: next, bleedDurationDays: 4,
        isUserSpecifiedDuration: true);
    await StorageService.savePeriodEntry(start, markStart: true);
    await StorageService.savePeriodEntry(PeriodEntry(id: 'q', startDate: later), markStart: true);
    final corrected = first.addCalendarDays(-1);
    await StorageService.savePeriodEntry(start.copyWith(startDate: corrected, bleedDurationDays: 5),
        markStart: true, previousStart: first);
    expect((await StorageService.getLogForDate(first))!.toMap(), log.toMap());
    expect((await StorageService.getLogForDate(corrected))!.periodStarted, true);
    final revised = (await StorageService.getPeriodHistory()).last;
    expect(revised.endDate, next);
    expect(revised.actualCycleLength, later.calendarDaysDifference(corrected));
    await expectLater(StorageService.savePeriodEntry(revised.copyWith(startDate: later),
        markStart: true, previousStart: corrected), throwsStateError);
    expect((await StorageService.getPeriodHistory()).length, 2);
    await StorageService.deletePeriodEntry('q');
    expect((await StorageService.getPeriodHistory()).single.actualCycleLength, isNull);
  });

  test('rapid starts and daily edits are idempotent and flow alone keeps day one', () async {
    await Future.wait([for (final id in ['one', 'two'])
      StorageService.savePeriodEntry(PeriodEntry(id: id, startDate: first), markStart: true, addOnly: true)]);
    final dayOne = (await StorageService.getLogForDate(first))!;
    await StorageService.saveLogEntry(dayOne.copyWith(mood: MoodLevel.good), reconcileStart: true);
    final dayTwo = LogEntry(id: 'flow', date: first.addCalendarDays(1),
        symptoms: ['Headache'], flow: FlowLevel.medium);
    await StorageService.saveLogEntry(dayTwo, reconcileStart: true);
    expect((await StorageService.getPeriodHistory()).single.startDate, first);
    await StorageService.saveLogEntry(dayTwo.copyWith(clearFlow: true, symptoms: []), reconcileStart: true);
    expect((await StorageService.getLogForDate(dayTwo.date))!.hasBiomarkerData, false);
    expect((await StorageService.getLogForDate(first))!.mood, MoodLevel.good);
    expect((await StorageService.getLogEntries()).length, 2);
  });

  Map<String, dynamic> backup({List<Map<String, dynamic>> logs = const []}) => {
    'schema_version': 5, 'account_key': 'fixture',
    'absolute_ground_truth': {
      'audit_trail': [{'periods_count': 1, 'logs_count': logs.length, 'memories_count': 0, 'chat_count': 0}],
      'baseline': {'is_cycle_length_unknown': true, 'is_period_length_unknown': true},
      'period_history': [PeriodEntry(id: 'restored', startDate: first).toMap()],
      'log_entries': logs,
    },
    'full_companion_snapshot': {
      'profile': UserProfile(id: 'fixture', name: 'Fixture', averageCycleLength: 28,
          averagePeriodLength: 5, lastPeriodStart: first, createdAt: first).toMap(),
      'settings': {'onboarding_complete': true, 'diet_preference': 'veg'},
    },
  };

  test('malformed, incomplete and interrupted restores preserve existing local records', () async {
    await StorageService.savePeriodEntry(PeriodEntry(id: 'original', startDate: later));
    final incomplete = backup();
    (incomplete['absolute_ground_truth'] as Map).remove('period_history');
    for (final snapshot in [<String, dynamic>{}, incomplete,
      backup(logs: [{'id': 'bad', 'date': 'invalid'}])]) {
      expect((await CloudGroundTruthService.restoreSnapshot(snapshot, 'fixture')).success, false);
      expect((await StorageService.getPeriodHistory()).single.id, 'original');
    }
    await db.execute("CREATE TRIGGER fail_restore BEFORE INSERT ON log_entries BEGIN SELECT RAISE(ABORT, 'interrupted'); END");
    final log = LogEntry(id: 'log', date: first, symptoms: ['Nausea'], energyLevel: 4);
    expect((await CloudGroundTruthService.restoreSnapshot(backup(logs: [log.toMap()]), 'fixture')).success, false);
    expect((await StorageService.getPeriodHistory()).single.id, 'original');
    expect(StorageService.getProfile(), isNull);
    await db.execute('DROP TRIGGER fail_restore');
    final restored = await CloudGroundTruthService.restoreSnapshot(backup(logs: [log.toMap()]), 'fixture');
    expect(restored.success, true, reason: restored.message);
    await StorageService.init();
    expect((await StorageService.getPeriodHistory()).single.id, 'restored');
    expect((await StorageService.getLogForDate(first))!.energyLevel, 4);
    expect(StorageService.isCycleLengthUnknown(), true);
  });

  test('schema v1 upgrade keeps the date, symptoms and legacy start', () async {
    await db.close();
    final dbPath = '${directory.path}/luna.db';
    await databaseFactory.deleteDatabase(dbPath);
    final old = await databaseFactory.openDatabase(dbPath, options: OpenDatabaseOptions(version: 1,
        onCreate: (db, _) async => db.execute('CREATE TABLE log_entries (id TEXT PRIMARY KEY, date TEXT, mood INTEGER, energyLevel INTEGER, flow INTEGER, cramps INTEGER, symptoms TEXT, notes TEXT, periodStarted INTEGER)')));
    await old.insert('log_entries', {'id': 'old', 'date': first.toIso8601String(), 'symptoms': 'Nausea', 'periodStarted': 1});
    await old.close();
    SharedPreferences.setMockInitialValues({});
    await StorageService.init();
    db = await databaseFactory.openDatabase(dbPath);
    expect((await StorageService.getPeriodHistory()).single.startDate, first);
    expect((await StorageService.getLogForDate(first))!.symptoms, ['Nausea']);
    expect(await db.getVersion(), 5);
  });
  test('period and log providers agree after correction, stop, removal and restart', () async {
    await http.runWithClient(() async {
      await StorageService.saveProfile(UserProfile(id: 'fixture', name: 'Fixture',
          averageCycleLength: 28, averagePeriodLength: 5, createdAt: first));
      final container = ProviderContainer();
      final periods = container.read(periodHistoryProvider.notifier);
      final logs = container.read(logEntriesProvider.notifier);
      await periods.ready;
      await periods.addPeriodStart(first);
      await logs.addEntry(LogEntry(id: 'observed', date: next, flow: FlowLevel.heavy,
          symptoms: ['Headache'], notes: 'fixture'));
      await periods.recordPeriodStop(next);
      expect(container.read(periodHistoryProvider).single.endDate, next);
      await periods.clearPeriodStop(next);
      expect(container.read(periodHistoryProvider).single.endDate, isNull);
      await periods.addPeriodStart(later);
      final oldest = container.read(periodHistoryProvider).last;
      await periods.editPeriodEntry(oldest.id, first.addCalendarDays(-1));
      expect(container.read(profileProvider)?.lastPeriodStart, later);
      expect(container.read(logEntriesProvider).where((e) => e.id == 'observed').single.notes, 'fixture');
      await periods.removePeriodEntry(container.read(periodHistoryProvider).first.id);
      await CloudGroundTruthService.finishPendingUploads();
      container.dispose();
      final restarted = ProviderContainer();
      await restarted.read(periodHistoryProvider.notifier).ready;
      expect(restarted.read(profileProvider)?.lastPeriodStart, first.addCalendarDays(-1));
      expect(restarted.read(periodHistoryProvider).single.actualCycleLength, isNull);
      expect((await StorageService.getLogForDate(next))!.flow, FlowLevel.heavy);
      restarted.dispose();
    }, () => MockClient((_) async => http.Response('offline', 503)));
  });

  test('recorded historical symptoms from old chips remain editable', () {
    final log = LogEntry.fromMap({'id': 'legacy', 'date': first.toIso8601String(),
        'symptoms': '🧠 Brain Fog,😴 Tired,Headache,🤕 Headache'});
    expect(log.symptoms, ['Brain Fog', 'Fatigue', 'Headache'].map(LogEntry.canonicalizeSymptom).toList());
    expect(LogEntry.fromMap(log.copyWith(symptoms: ['Headache']).toMap()).symptoms, ['Headache']);
  });
}
