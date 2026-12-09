import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest.dart' as tz;
import 'package:timezone/timezone.dart' as tz;
import '../services/cycle_engine.dart';
import '../services/storage_service.dart';
import '../constants/phase_constants.dart';

class PlannedNotification {
  final int id;
  final String title;
  final String body;
  final DateTime scheduledDate;

  const PlannedNotification({
    required this.id,
    required this.title,
    required this.body,
    required this.scheduledDate,
  });
}

// ── Notification preference keys: single source of truth ─────────────────────
// These are public so settings_screen.dart reads/writes the exact same keys.
const kNotifDailyCheckin = 'notif_daily_checkin';
const kNotifPeriodSoon = 'notif_period_soon';
const kNotifPhaseChange = 'notif_phase_change';
const kNotifPms = 'notif_pms';
const kNotifDailyHour = 'notif_daily_hour';
const kNotifDailyMinute = 'notif_daily_minute';

class NotificationService {
  static bool _initialized = false;
  static Future<void>? _initInFlight;
  static final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();

  static const String channelId = 'luna_channel';
  static const String channelName = 'Luna Notifications';
  static const String channelDescription =
      'Daily cycle intelligence, period reminders, and comfort updates';

  static const Color brandColor = Color(0xFFD94F6E);

  /// Initializes timezone data, notification channels, and Android settings.
  /// Idempotent and single-flight safe when triggered asynchronously at launch.
  static Future<void> init() {
    if (_initialized) return Future.value();
    return _initInFlight ??= _initInternal();
  }

  static Future<void> _initInternal() async {
    try {
      try {
        // 1. Initialize Timezone database and align with local device offset
        tz.initializeTimeZones();
        _configureLocalTimezone();
      } catch (e) {
        debugPrint('NotificationService timezone init error: $e');
      }

      try {
        // 2. Android Initialization Settings with universal app launcher icon
        const androidInit = AndroidInitializationSettings('@mipmap/ic_launcher');
        const initSettings = InitializationSettings(android: androidInit);

        _initialized = await _plugin.initialize(
              initSettings,
              onDidReceiveNotificationResponse: (details) {
                // App opened from notification: can deeplink here in future
              },
            ) ??
            false;
      } catch (e) {
        debugPrint('NotificationService init error: $e');
      }

      try {
        // 3. Create high-importance notification channel for Android 8.0+ (API 26+)
        final androidPlugin = _plugin.resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>();

        if (androidPlugin != null) {
          const channel = AndroidNotificationChannel(
            channelId,
            channelName,
            description: channelDescription,
            importance: Importance.high,
            enableVibration: true,
            playSound: true,
          );
          await androidPlugin.createNotificationChannel(channel);
        }
      } catch (e) {
        debugPrint('NotificationChannel creation error: $e');
      }
    } finally {
      _initInFlight = null;
    }
  }

  /// Sets the timezone location matching the device's current UTC offset
  static void _configureLocalTimezone() {
    try {
      final now = DateTime.now();
      final offsetMs = now.timeZoneOffset.inMilliseconds;
      for (final loc in tz.timeZoneDatabase.locations.values) {
        if (loc.currentTimeZone.offset == offsetMs) {
          tz.setLocalLocation(loc);
          return;
        }
      }
    } catch (_) {
      // Graceful fallback to UTC if offset matching fails
    }
  }

  /// Explicitly requests notification permission on Android 13+ (API 33+).
  /// Returns true if permission was granted.
  static Future<bool> requestPermission() async {
    final androidPlugin = _plugin.resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin>();
    if (androidPlugin == null) return false;

    final granted = await androidPlugin.requestNotificationsPermission();
    return granted ?? false;
  }

  /// Determines the safest schedule mode supported by the device
  static Future<AndroidScheduleMode> _getSafeScheduleMode() async {
    try {
      final androidPlugin = _plugin.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();
      final canExact =
          await androidPlugin?.canScheduleExactNotifications() ?? false;
      if (canExact) {
        return AndroidScheduleMode.exactAllowWhileIdle;
      }
    } catch (_) {
      // In case of unsupported API
    }
    return AndroidScheduleMode.inexactAllowWhileIdle;
  }

  /// Computes upcoming cycle notifications deterministically from cycle reality.
  /// Never shifts past same-day times to tomorrow with stale copy.
  static List<PlannedNotification> planCycleNotifications(
    CycleState state, {
    required DateTime now,
    required bool isCycleLengthUnknown,
    required bool periodSoonEnabled,
    required bool phaseChangeEnabled,
    required bool pmsEnabled,
    int periodLength = 5,
  }) {
    if (!state.isAnchored || isCycleLengthUnknown || state.nextPeriodDate == null) {
      return const [];
    }

    final planned = <PlannedNotification>[];
    final today = DateTime(now.year, now.month, now.day);
    final nextPeriod = DateTime(
      state.nextPeriodDate!.year,
      state.nextPeriodDate!.month,
      state.nextPeriodDate!.day,
    );
    final cycleAnchor = today.addCalendarDays(-(state.dayOfCycle - 1));
    final cycleLen = nextPeriod.calendarDaysDifference(cycleAnchor).clamp(14, 60);
    final ranges = PhaseConstants.phaseRanges(cycleLen, periodLength: periodLength);

    if (periodSoonEnabled) {
      final soonDay = nextPeriod.addCalendarDays(-3);
      final soonTrigger = DateTime(soonDay.year, soonDay.month, soonDay.day, 10, 0);
      if (soonTrigger.isAfter(now)) {
        planned.add(PlannedNotification(
          id: 20,
          title: 'Hey gentle check-in 🩸',
          body: 'Your cycle reset is expected in ~3 days. Stock up on warm comforts, magnesium, and hydration. 🍫🛁',
          scheduledDate: soonTrigger,
        ));
      }

      final expectedTrigger = DateTime(nextPeriod.year, nextPeriod.month, nextPeriod.day, 11, 0);
      if (expectedTrigger.isAfter(now)) {
        planned.add(PlannedNotification(
          id: 21,
          title: 'Checking in on you 🌙',
          body: 'Is today Day 1? Tap to log your bleed and align your daily guidance. 💕',
          scheduledDate: expectedTrigger,
        ));
      }

      if (state.isPeriodOverdue) {
        final todayNoon = DateTime(today.year, today.month, today.day, 12, 0);
        final tomorrow = today.addCalendarDays(1);
        final overdueTrigger = todayNoon.isAfter(now)
            ? todayNoon
            : DateTime(tomorrow.year, tomorrow.month, tomorrow.day, 12, 0);
        planned.add(PlannedNotification(
          id: 22,
          title: 'Thinking of you 🫂',
          body: 'Cycle variation is completely normal. Tap to update your rhythm or check in today.',
          scheduledDate: overdueTrigger,
        ));
      } else {
        final overdueDay = nextPeriod.addCalendarDays(2);
        final overdueTrigger = DateTime(overdueDay.year, overdueDay.month, overdueDay.day, 12, 0);
        if (overdueTrigger.isAfter(now)) {
          planned.add(PlannedNotification(
            id: 22,
            title: 'Thinking of you 🫂',
            body: 'Cycle variation is completely normal. Tap to update your rhythm or check in today.',
            scheduledDate: overdueTrigger,
          ));
        }
      }
    }

    if (phaseChangeEnabled) {
      final ovuRange = ranges[CyclePhase.ovulatory];
      if (ovuRange != null) {
        final ovuDay = cycleAnchor.addCalendarDays(ovuRange.$1 - 1);
        final ovuTrigger = state.phase == CyclePhase.ovulatory
            ? DateTime(today.year, today.month, today.day, 9, 30)
            : DateTime(ovuDay.year, ovuDay.month, ovuDay.day, 9, 30);
        if (ovuTrigger.isAfter(now)) {
          planned.add(PlannedNotification(
            id: 40,
            title: 'Peak energy window ✨',
            body: 'Estrogen and LH are surging. Your verbal clarity and stamina are at their peak today! 💅',
            scheduledDate: ovuTrigger,
          ));
        }
      }
    }

    if (pmsEnabled) {
      final pmsRange = ranges[CyclePhase.lateLuteal];
      if (pmsRange != null) {
        final pmsDay = cycleAnchor.addCalendarDays(pmsRange.$1 - 1);
        final pmsTrigger = state.phase == CyclePhase.lateLuteal
            ? DateTime(today.year, today.month, today.day, 19, 30)
            : DateTime(pmsDay.year, pmsDay.month, pmsDay.day, 19, 30);
        if (pmsTrigger.isAfter(now)) {
          planned.add(PlannedNotification(
            id: 30,
            title: 'Sensitive week reminder 💜',
            body: 'Hormonal reset is in motion. Be radically gentle with your energy tonight. 🌸',
            scheduledDate: pmsTrigger,
          ));
        }
      }
    }

    return planned;
  }

  /// Schedules all phase-aware and daily reminder notifications respecting user preferences
  static Future<void> schedulePhaseNotifications(CycleState state) async {
    if (_initInFlight != null) {
      await _initInFlight;
    }
    if (!_initialized) return;
    await _plugin.cancelAll();

    final prefs = StorageService.isInitialized ? null : await SharedPreferences.getInstance();
    final dailyCheckinEnabled = StorageService.isInitialized
        ? await StorageService.getNotificationBool(kNotifDailyCheckin)
        : (prefs!.getBool(kNotifDailyCheckin) ?? true);
    final periodSoonEnabled = StorageService.isInitialized
        ? await StorageService.getNotificationBool(kNotifPeriodSoon)
        : (prefs!.getBool(kNotifPeriodSoon) ?? true);
    final phaseChangeEnabled = StorageService.isInitialized
        ? await StorageService.getNotificationBool(kNotifPhaseChange)
        : (prefs!.getBool(kNotifPhaseChange) ?? true);
    final pmsEnabled = StorageService.isInitialized
        ? await StorageService.getNotificationBool(kNotifPms)
        : (prefs!.getBool(kNotifPms) ?? true);
    final dailyHour = StorageService.isInitialized
        ? await StorageService.getNotificationInt(kNotifDailyHour, defaultValue: 20)
        : (prefs!.getInt(kNotifDailyHour) ?? 20);
    final dailyMinute = StorageService.isInitialized
        ? await StorageService.getNotificationInt(kNotifDailyMinute, defaultValue: 0)
        : (prefs!.getInt(kNotifDailyMinute) ?? 0);

    final safeScheduleMode = await _getSafeScheduleMode();

    // ── 1. Daily Check-in Reminder (Recurring daily at configured time) ─────────
    if (dailyCheckinEnabled) {
      await _scheduleDailyCheckin(
        hour: dailyHour,
        minute: dailyMinute,
        scheduleMode: safeScheduleMode,
      );
    }

    final isUnknown = StorageService.isInitialized
        ? StorageService.isCycleLengthUnknown()
        : (prefs?.getBool('cycle_length_unknown') ?? false);
    final profile = StorageService.getProfile();
    final history = await StorageService.getPeriodHistory();
    final activeCtx = profile != null
        ? CycleEngine.findCycleContext(DateTime.now(), profile, history)
        : null;
    final periodLen = activeCtx?.periodLength ?? profile?.averagePeriodLength ?? 5;
    final upcoming = planCycleNotifications(
      state,
      now: DateTime.now(),
      isCycleLengthUnknown: isUnknown,
      periodSoonEnabled: periodSoonEnabled,
      phaseChangeEnabled: phaseChangeEnabled,
      pmsEnabled: pmsEnabled,
      periodLength: periodLen,
    );

    for (final notif in upcoming) {
      await _scheduleZoned(
        id: notif.id,
        title: notif.title,
        body: notif.body,
        scheduledDate: notif.scheduledDate,
        scheduleMode: safeScheduleMode,
      );
    }
  }

  /// Schedules a daily repeating check-in notification
  static Future<void> _scheduleDailyCheckin({
    required int hour,
    required int minute,
    required AndroidScheduleMode scheduleMode,
  }) async {
    final now = tz.TZDateTime.now(tz.local);
    var scheduled = tz.TZDateTime(
      tz.local,
      now.year,
      now.month,
      now.day,
      hour,
      minute,
    );

    if (scheduled.isBefore(now)) {
      scheduled = scheduled.add(const Duration(days: 1));
    }

    await _plugin.zonedSchedule(
      10,
      'Time for your evening check-in 🌙',
      'Take 30 seconds to log your mood, energy, and physical state today.',
      scheduled,
      const NotificationDetails(
        android: AndroidNotificationDetails(
          channelId,
          channelName,
          channelDescription: channelDescription,
          importance: Importance.high,
          priority: Priority.high,
          icon: '@mipmap/ic_launcher',
          color: brandColor,
          styleInformation: BigTextStyleInformation(''),
        ),
      ),
      androidScheduleMode: scheduleMode,
      uiLocalNotificationDateInterpretation:
          UILocalNotificationDateInterpretation.absoluteTime,
      matchDateTimeComponents: DateTimeComponents.time,
    );
  }

  /// Schedules a specific one-off zoned notification
  static Future<void> _scheduleZoned({
    required int id,
    required String title,
    required String body,
    required DateTime scheduledDate,
    required AndroidScheduleMode scheduleMode,
  }) async {
    final now = DateTime.now();
    if (!scheduledDate.isAfter(now)) return;

    final tzTarget = tz.TZDateTime.from(scheduledDate, tz.local);

    await _plugin.zonedSchedule(
      id,
      title,
      body,
      tzTarget,
      const NotificationDetails(
        android: AndroidNotificationDetails(
          channelId,
          channelName,
          channelDescription: channelDescription,
          importance: Importance.high,
          priority: Priority.high,
          icon: '@mipmap/ic_launcher',
          color: brandColor,
          styleInformation: BigTextStyleInformation(''),
        ),
      ),
      androidScheduleMode: scheduleMode,
      uiLocalNotificationDateInterpretation:
          UILocalNotificationDateInterpretation.absoluteTime,
    );
  }

  /// Cancels all scheduled notifications (called on data reset)
  static Future<void> cancelAll() async {
    if (_initInFlight != null) {
      await _initInFlight;
    }
    await _plugin.cancelAll();
  }

  /// Displays an immediate test notification to verify icons, sound, and channel on device

  static Future<void> showImmediateNotification({
    required String title,
    required String body,
  }) async {
    await _plugin.show(
      99,
      title,
      body,
      const NotificationDetails(
        android: AndroidNotificationDetails(
          channelId,
          channelName,
          channelDescription: channelDescription,
          importance: Importance.high,
          priority: Priority.high,
          icon: '@mipmap/ic_launcher',
          color: brandColor,
          styleInformation: BigTextStyleInformation(''),
        ),
      ),
    );
  }
}
