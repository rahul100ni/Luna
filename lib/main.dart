import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'core/services/cloud_ground_truth_service.dart';
import 'core/services/google_auth_bridge.dart';
import 'core/services/google_vault_service.dart';
import 'core/services/storage_service.dart';
import 'core/services/notification_service.dart';
import 'core/services/cycle_engine.dart';
import 'core/services/deepseek_service.dart';
import 'core/providers/cycle_provider.dart';
import 'core/providers/theme_provider.dart';
import 'features/splash/splash_screen.dart';
import 'features/onboarding/onboarding_screen.dart';
import 'features/home/home_screen.dart';
import 'features/log/log_screen.dart';
import 'features/luna_ai/luna_ai_screen.dart';
import 'features/comfort/comfort_screen.dart';
import 'features/calendar/calendar_screen.dart';
import 'features/knowledge/knowledge_screen.dart';
import 'features/insights/insights_screen.dart';
import 'features/settings/settings_screen.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Lock to portrait
  try {
    await SystemChrome.setPreferredOrientations([
      DeviceOrientation.portraitUp,
      DeviceOrientation.portraitDown,
    ]);
  } catch (e) {
    debugPrint('Orientation configuration error: $e');
  }

  // Init local storage synchronously so frame 1 knows onboarding, profile & theme
  try {
    await StorageService.init();
    GoogleVaultService.registerRuntime(
      sessionProvider: GoogleAuthBridge.sessionForActiveVault,
      asyncSessionProvider: GoogleAuthBridge.sessionForActiveVaultAsync,
    );
  } catch (e) {
    debugPrint('StorageService init error: $e');
    runApp(const MaterialApp(home: Scaffold(body: Center(child: TextButton(
      onPressed: main,
      child: Text('Could not open your local data. Tap to retry.'),
    )))));
    return;
  }

  // Transparent status bar
  try {
    SystemChrome.setSystemUIOverlayStyle(
      const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.light,
      ),
    );
  } catch (e) {
    debugPrint('System UI overlay style error: $e');
  }

  runApp(const ProviderScope(child: LunaApp()));
  unawaited(warmUpBackgroundServices());
}

/// Completes non-essential startup work after [runApp] renders frame 1 so cold
/// launches never stall waiting on Play Services, timezone parsing, or alarms.
Future<void> warmUpBackgroundServices() async {
  await Future<void>.delayed(Duration.zero);
  unawaited(DeepSeekService.syncApiKeyFromRemote());

  try {
    final ready = await GoogleAuthBridge.ensureInitialized();
    if (ready && StorageService.isGoogleVaultEnabled) {
      GoogleVaultService.refreshSyncStatusNotifier();
      if (StorageService.hasPendingCloudSync()) {
        unawaited(CloudGroundTruthService.syncIfPending());
      }
    }
  } catch (e) {
    debugPrint('GoogleAuthBridge init error: $e');
  }

  try {
    await NotificationService.init();
    final profile = StorageService.getProfile();
    if (profile != null) {
      final history = await StorageService.getPeriodHistory();
      final state = CycleEngine.calculate(
        profile,
        periodHistory: history,
        isCycleLengthUnknown: StorageService.isCycleLengthUnknown(),
      );
      await NotificationService.schedulePhaseNotifications(state);
    }
  } catch (e) {
    debugPrint('Notification startup error: $e');
  }
}

final _router = GoRouter(
  initialLocation: '/splash',
  routes: [
    GoRoute(
      path: '/splash',
      pageBuilder: (_, __) => const NoTransitionPage(child: SplashScreen()),
    ),
    GoRoute(
      path: '/onboarding',
      pageBuilder: (_, __) => const NoTransitionPage(child: OnboardingScreen()),
    ),
    // Top-level tab destinations
    GoRoute(
      path: '/home',
      pageBuilder: (_, __) => const NoTransitionPage(child: HomeScreen()),
    ),
    GoRoute(
      path: '/calendar',
      pageBuilder: (_, __) => const NoTransitionPage(child: CalendarScreen()),
    ),
    GoRoute(
      path: '/luna',
      pageBuilder: (_, state) => NoTransitionPage(
        child: LunaAiScreen(resume: state.uri.queryParameters['resume']),
      ),
    ),
    GoRoute(
      path: '/knowledge',
      pageBuilder: (_, __) => const NoTransitionPage(child: KnowledgeScreen()),
    ),
    GoRoute(
      path: '/insights',
      pageBuilder: (_, __) => const NoTransitionPage(child: InsightsScreen()),
    ),

    // Pushable modal / utility screens
    GoRoute(
      path: '/log',
      pageBuilder: (_, state) {
        final date = state.extra as DateTime?;
        return NoTransitionPage(child: LogScreen(key: ValueKey(date), initialDate: date));
      },
    ),
    GoRoute(
      path: '/comfort',
      pageBuilder: (_, __) => const MaterialPage(child: ComfortScreen()),
    ),
    GoRoute(
      path: '/settings',
      pageBuilder: (_, __) => const MaterialPage(child: SettingsScreen()),
    ),
  ],
);

class LunaApp extends ConsumerStatefulWidget {
  const LunaApp({super.key});

  @visibleForTesting
  static DateTime Function()? nowOverride;

  @override
  ConsumerState<LunaApp> createState() => _LunaAppState();
}

class _LunaAppState extends ConsumerState<LunaApp> with WidgetsBindingObserver {
  late DateTime _lastActiveDate;

  DateTime _currentCalendarDate() =>
      (LunaApp.nowOverride?.call() ?? DateTime.now()).toCalendarDate();

  @override
  void initState() {
    super.initState();
    _lastActiveDate = _currentCalendarDate();
    WidgetsBinding.instance.addObserver(this);
    CloudGroundTruthService.onLocalDataMerged = _handleRemoteMerge;
    GoogleVaultService.onVaultDataChanged = _handleRemoteMerge;
  }

  @override
  void dispose() {
    if (CloudGroundTruthService.onLocalDataMerged == _handleRemoteMerge) {
      CloudGroundTruthService.onLocalDataMerged = null;
    }
    if (GoogleVaultService.onVaultDataChanged == _handleRemoteMerge) {
      GoogleVaultService.onVaultDataChanged = null;
    }
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _handleRemoteMerge() {
    if (!mounted) return;
    ref.invalidate(profileProvider);
    unawaited(_refreshAfterRemoteMerge());
  }

  Future<void> _refreshAfterRemoteMerge() async {
    await ref.read(periodHistoryProvider.notifier).refresh();
    if (!mounted) return;
    await ref.read(logEntriesProvider.notifier).refresh();
    if (!mounted) return;
    final cycleState = ref.read(cycleStateProvider);
    try {
      if (cycleState != null && cycleState.isAnchored) {
        await NotificationService.schedulePhaseNotifications(cycleState);
      } else {
        await NotificationService.cancelAll();
      }
    } catch (_) {}
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      final today = _currentCalendarDate();
      if (today.calendarDaysDifference(_lastActiveDate) != 0) {
        _lastActiveDate = today;
        ref.invalidate(cycleStateProvider);
        ref.invalidate(todayLogProvider);
        ref.invalidate(cycleGapAnalysisProvider);
        final cycleState = ref.read(cycleStateProvider);
        if (cycleState != null) {
          unawaited(NotificationService.schedulePhaseNotifications(cycleState));
        }
      }
      if (StorageService.onboardingComplete) {
        unawaited(CloudGroundTruthService.syncIfPending());
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = ref.watch(themeProvider);

    return MaterialApp.router(
      title: 'Luna',
      theme: theme,
      darkTheme: theme,
      themeMode: ThemeMode.dark,
      routerConfig: _router,
      debugShowCheckedModeBanner: false,
    );
  }
}
