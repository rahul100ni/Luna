import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:luna_app/core/constants/phase_constants.dart';
import 'package:luna_app/core/models/user_profile.dart';
import 'package:luna_app/core/services/cycle_engine.dart';
import 'package:luna_app/core/services/notification_service.dart';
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
    tempDir = await Directory.systemTemp.createTemp('luna_notif_g_');
    await databaseFactory.setDatabasesPath(tempDir.path);
    NotificationService.resetForTest();
    await StorageService.init();
  });

  tearDown(() async {
    NotificationService.resetForTest();
    await StorageService.closeForTest();
    try {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    } catch (_) {}
  });

  test('G1: Notification payloads route Tap to log -> /log and daily check-in -> /luna with scope & duplicate guards', () async {
    await StorageService.saveProfile(
      UserProfile(
        id: 'u-g1',
        name: 'Meera',
        averageCycleLength: 28,
        averagePeriodLength: 5,
        createdAt: DateTime(2025, 1, 1),
      ),
    );

    final navigated = <String>[];
    NotificationService.onNavigateToRoute = navigated.add;

    final logPayload = NotificationService.encodePayload(
      route: '/log',
      type: 'cycle_reminder_21',
      accountScope: StorageService.activeScope,
    );
    final checkinPayload = NotificationService.encodePayload(
      route: '/luna',
      type: 'daily_checkin',
      accountScope: StorageService.activeScope,
    );
    final otherAccountPayload = NotificationService.encodePayload(
      route: '/log',
      type: 'cycle_reminder_21',
      accountScope: 'uid:someone-else',
    );
    final invalidRoutePayload = NotificationService.encodePayload(
      route: '/evil',
      type: 'bad',
      accountScope: StorageService.activeScope,
    );

    // Tap to log routes to /log and duplicate tap is ignored
    NotificationService.handleNotificationPayload(logPayload);
    NotificationService.handleNotificationPayload(logPayload);
    expect(navigated, ['/log']);

    // Daily check-in routes to /luna
    NotificationService.handleNotificationPayload(checkinPayload);
    expect(navigated, ['/log', '/luna']);

    // Stale account payload and unknown route are ignored
    NotificationService.handleNotificationPayload(otherAccountPayload);
    NotificationService.handleNotificationPayload(invalidRoutePayload);
    expect(navigated, ['/log', '/luna']);

    // Cold launch pending navigation flushes once router attaches
    NotificationService.resetForTest();
    NotificationService.handleNotificationPayload(logPayload);
    NotificationService.onNavigateToRoute = navigated.add;
    NotificationService.flushPendingNavigation();
    expect(navigated, ['/log', '/luna', '/log']);

    // Opening notification never logs a period
    expect(await StorageService.getPeriodHistory(), isEmpty);
  });

  test('G2: Daily reminder wording adapts to morning/afternoon/evening and Tap to log plans /log route', () {
    expect(
      NotificationService.dailyCheckinTitleForHour(8),
      isNot(contains('evening')),
    );
    expect(
      NotificationService.dailyCheckinTitleForHour(8),
      contains('morning'),
    );
    expect(
      NotificationService.dailyCheckinTitleForHour(14),
      contains('afternoon'),
    );
    expect(
      NotificationService.dailyCheckinTitleForHour(20),
      contains('daily'),
    );

    final now = DateTime(2026, 12, 10, 9, 0);
    final nextPeriod = DateTime(2026, 12, 14);
    final state = CycleState(
      dayOfCycle: 25,
      phase: CyclePhase.lateLuteal,
      phaseInfo: PhaseConstants.getPhaseInfo(CyclePhase.lateLuteal),
      nextPeriodDate: nextPeriod,
      daysUntilNextPeriod: 4,
      daysUntilPhaseChange: 4,
      isPeriodOverdue: false,
      isPeriodSoon: false,
      isAnchored: true,
    );
    final planned = NotificationService.planCycleNotifications(
      state,
      now: now,
      isCycleLengthUnknown: false,
      periodSoonEnabled: true,
      phaseChangeEnabled: true,
      pmsEnabled: true,
    );
    final tapToLog = planned.where((n) => n.id == 21).firstOrNull;
    expect(tapToLog, isNotNull);
    expect(tapToLog!.payloadRoute, '/log');
  });
}
