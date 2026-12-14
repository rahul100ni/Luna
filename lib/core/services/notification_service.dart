import 'package:flutter/services.dart';
import 'dart:convert';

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
  final String payloadRoute;

  const PlannedNotification({
    required this.id,
    required this.title,
    required this.body,
    required this.scheduledDate,
    this.payloadRoute = '/home',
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

  static const Set<String> _allowedRoutes = {
    '/home',
    '/log',
    '/luna',
    '/calendar',
    '/insights',
  };

  static void Function(String route)? onNavigateToRoute;
  static String? _pendingRoute;
  static String? _lastHandledPayload;
  static DateTime? _lastHandledAt;

  static String encodePayload({
    required String route,
    required String type,
    String? accountScope,
  }) {
    return jsonEncode({
      'v': 1,
      'route': route,
      'type': type,
      if (accountScope != null) 'accountScope': accountScope,
    });
  }

  static String? parseSafeRouteFromPayload(
    String? rawPayload, {
    String? currentScope,
    bool hasProfile = true,
  }) {
    if (!hasProfile) return null;
    if (rawPayload == null || rawPayload.trim().isEmpty) return null;
    try {
      final decoded = jsonDecode(rawPayload);
      if (decoded is! Map) return null;
      final route = decoded['route']?.toString();
      if (route == null || !_allowedRoutes.contains(route)) return null;
      final payloadScope = decoded['accountScope']?.toString();
      if (payloadScope != null &&
          currentScope != null &&
          payloadScope != currentScope) {
        return null;
      }
      return route;
    } catch (_) {
      return null;
    }
  }

  static void handleNotificationPayload(String? rawPayload, {DateTime? now}) {
    if (rawPayload == null || rawPayload.trim().isEmpty) return;
    final currentTime = now ?? DateTime.now();
    // Debounce accidental double-delivery (e.g. cold-launch + callback) within 5s,
    // while allowing recurring daily reminders with the same payload on later taps/days.
    if (rawPayload == _lastHandledPayload &&
        _lastHandledAt != null &&
        currentTime.difference(_lastHandledAt!).abs() < const Duration(seconds: 5)) {
      return;
    }
    final route = parseSafeRouteFromPayload(
      rawPayload,
      currentScope: StorageService.isInitialized ? StorageService.activeScope : null,
      hasProfile: !StorageService.isInitialized || StorageService.getProfile() != null,
    );
    if (route == null) return;
    _lastHandledPayload = rawPayload;
    _lastHandledAt = currentTime;
    if (onNavigateToRoute != null &&
        StorageService.isInitialized &&
        StorageService.getProfile() != null) {
      onNavigateToRoute!(route);
    } else {
      _pendingRoute = route;
    }
  }

  static void flushPendingNavigation() {
    final route = _pendingRoute;
    if (route == null || onNavigateToRoute == null) return;
    if (!StorageService.isInitialized || StorageService.getProfile() == null) {
      return;
    }
    _pendingRoute = null;
    onNavigateToRoute!(route);
  }

  @visibleForTesting
  static void resetForTest() {
    onNavigateToRoute = null;
    _pendingRoute = null;
    _lastHandledPayload = null;
    _lastHandledAt = null;
  }

  static String dailyCheckinTitleForHour(int hour) {
    if (hour >= 5 && hour < 12) return 'Time for your morning check-in ☀️';
    if (hour >= 12 && hour < 17) return 'Time for your afternoon check-in 🌿';
    return 'Time for your daily check-in 🌙';
  }

  /// Initializes timezone data, notification channels, and Android settings.
  /// Idempotent and single-flight safe when triggered asynchronously at launch.
  static Future<void> init() {
    if (_initialized) return Future.value();
    return _initInFlight ??= _initInternal();
  }

  static Future<void> _initInternal() async {
    try {
      try {
        // Use the region's transition rules when scheduling reminders.
        tz.initializeTimeZones();
        await _configureLocalTimezone();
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
                handleNotificationPayload(details.payload);
              },
            ) ??
            false;
        if (_initialized) {
          final launchDetails = await _plugin.getNotificationAppLaunchDetails();
          if (launchDetails?.didNotificationLaunchApp == true) {
            handleNotificationPayload(launchDetails?.notificationResponse?.payload);
          }
        }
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

  static Future<void> _configureLocalTimezone() async {
    try {
      final zone = await const MethodChannel('app.vakya.luna/device')
          .invokeMethod<String>('timeZone');
      if (zone != null) tz.setLocalLocation(tz.getLocation(zone));
    } on Exception {
      // A custom GMT offset has no seasonal transition rules.
      final offset = DateTime.now().timeZoneOffset.inMilliseconds;
      tz.setLocalLocation(tz.Location(
          'GMT${offset < 0 ? '-' : '+'}${(offset.abs() ~/ 3600000).toString().padLeft(2, '0')}:${(offset.abs() ~/ 60000 % 60).toString().padLeft(2, '0')}',
          [],
          [],
          [tz.TimeZone(offset, isDst: false, abbreviation: 'GMT')]));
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
          payloadRoute: '/log',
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
          payloadRoute: '/log',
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
            payloadRoute: '/log',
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
            title: 'Peak energy check-in ✨',
            body: 'Your timing may vary. How does your energy feel today?',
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
            body:
                'You may be approaching your period. Take the evening at your pace. 🌸',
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
    await _configureLocalTimezone();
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
        payloadRoute: notif.payloadRoute,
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
      scheduled = tz.TZDateTime(
          tz.local, now.year, now.month, now.day + 1, hour, minute);
    }

    await _plugin.zonedSchedule(
      10,
      dailyCheckinTitleForHour(hour),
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
      payload: encodePayload(
        route: '/luna',
        type: 'daily_checkin',
        accountScope: StorageService.isInitialized ? StorageService.activeScope : null,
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
    String payloadRoute = '/home',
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
      payload: encodePayload(
        route: payloadRoute,
        type: 'cycle_reminder_$id',
        accountScope: StorageService.isInitialized ? StorageService.activeScope : null,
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
