import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:luna_app/core/constants/phase_constants.dart';
import 'package:luna_app/core/models/log_entry.dart';
import 'package:luna_app/core/models/user_profile.dart';
import 'package:luna_app/core/providers/cycle_provider.dart';
import 'package:luna_app/core/services/cycle_engine.dart';
import 'package:luna_app/core/services/deepseek_service.dart';
import 'package:luna_app/core/services/storage_service.dart';
import 'package:luna_app/core/services/telemetry_service.dart';
import 'package:luna_app/features/calendar/calendar_screen.dart';
import 'package:luna_app/features/home/home_screen.dart';
import 'package:luna_app/features/luna_ai/luna_ai_screen.dart';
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

Future<void> _settle(WidgetTester tester, {int steps = 6}) async {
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
    dbDir = await Directory.systemTemp.createTemp('luna-cycle-sync-db-');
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
    DeepSeekService.resetForTest();
    TelemetryService.clientOverride = null;
    await StorageService.closeForTest();
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    CycleEngine.clockOverride = () => DateTime(2026, 12, 10, 10, 0); // Day 3 of Dec 8 start
    await StorageService.init();
    DeepSeekService.resetForTest();
    DeepSeekService.setApiKey('sk-test-cycle-sync-000011112222');
    TelemetryService.clientOverride = MockClient((_) async => http.Response('{}', 200));

    await StorageService.saveProfile(
      UserProfile(
        id: 'sync-user',
        name: 'Lea',
        averageCycleLength: 28,
        averagePeriodLength: 5,
        lastPeriodStart: DateTime(2026, 12, 8),
        createdAt: DateTime(2026, 1, 1),
      ),
    );
    await StorageService.setOnboardingComplete();
  });

  test('alignResponseCycleReferences fixes off-by-one present day without corrupting history or ranges', () {
    final fixedGreeting = DeepSeekService.alignResponseCycleReferences(
      'Good morning Lea. Day 3 of your cycle brings gentle renewal.',
      hasCycleAnchor: true,
      dayOfCycle: 4,
      phase: CyclePhase.menstrual,
      isCalibrating: false,
    );
    expect(fixedGreeting, contains('Day 4 of your cycle'));
    expect(fixedGreeting, isNot(contains('Day 3')));

    const historicalPreserved =
        'Yesterday on Day 3 you mentioned cramps, and today on Day 4 energy is steadier.';
    expect(
      DeepSeekService.alignResponseCycleReferences(
        historicalPreserved,
        hasCycleAnchor: true,
        dayOfCycle: 4,
        phase: CyclePhase.menstrual,
        isCalibrating: false,
      ),
      historicalPreserved,
    );

    const rangePreserved =
        'During Days 1-5 progesterone stays low, and around Day 14 ovulation occurs.';
    expect(
      DeepSeekService.alignResponseCycleReferences(
        rangePreserved,
        hasCycleAnchor: true,
        dayOfCycle: 4,
        phase: CyclePhase.menstrual,
        isCalibrating: false,
      ),
      rangePreserved,
    );

    final calCleaned = DeepSeekService.alignResponseCycleReferences(
      'On Day 15 in your ovulatory phase your mood may shift.',
      hasCycleAnchor: true,
      dayOfCycle: 16,
      phase: CyclePhase.follicular,
      isCalibrating: true,
    );
    expect(calCleaned, contains('Day 16'));
    expect(calCleaned, isNot(contains('ovulatory phase')));
  });

  testWidgets('Midnight rollover and period correction sync Home, Calendar & Luna AI without Day 4/Day 3 mismatch', (tester) async {
    await tester.binding.setSurfaceSize(const Size(393, 851));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    // AI intentionally echoes wrong "Day 3" inside JSON -> validator must align to Day 4!
    DeepSeekService.clientOverride = MockClient((req) async {
      final body = jsonDecode(req.body) as Map<String, dynamic>;
      final isJson = body['response_format'] != null;
      return http.Response(
        jsonEncode({
          'choices': [
            {
              'message': {
                'content': isJson
                    ? jsonEncode({
                        'validation': 'Hey Lea. Day 3 of your cycle is here with steady warmth.',
                        'science': 'Prostaglandins ease gradually as flow tapers.',
                        'actions': ['Drink warm herbal tea.'],
                        'closing': 'Be gentle today.',
                      })
                    : 'Hey Lea. Day 3 is a fine time to rest.',
              },
            },
          ],
          'usage': {'total_tokens': 110},
        }),
        200,
      );
    });

    final container = ProviderContainer();
    addTearDown(container.dispose);
    await tester.runAsync(() => container.read(periodHistoryProvider.notifier).addPeriodStart(DateTime(2026, 12, 8)));

    // Day 3 check-in on Dec 10 -> midnight rollover to Dec 11 (Day 4)
    CycleEngine.clockOverride = () => DateTime(2026, 12, 11, 8, 30);
    container.read(currentCalendarDateProvider.notifier).state = DateTime(2026, 12, 11);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          home: Scaffold(
            body: DefaultTabController(
              length: 3,
              child: TabBarView(
                children: [
                  HomeScreen(),
                  CalendarScreen(),
                  LunaAiScreen(),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await _settle(tester);

    // Home hero shows Day 4
    expect(find.text('Day 4'), findsOneWidget);

    // Navigate directly to Luna AI tab via TabController
    final tabCtrl = DefaultTabController.of(tester.element(find.byType(HomeScreen)));
    tabCtrl.animateTo(2);
    await _settle(tester, steps: 20);

    expect(find.textContaining('Day 4 · Menstrual'), findsOneWidget);

    // Submit check-in: even though mocked LLM says "Day 3", Luna displays aligned "Day 4"
    await tester.ensureVisible(find.text('Meh, okay'));
    await tester.tap(find.text('Meh, okay'));
    await tester.pump();
    await tester.ensureVisible(find.text('Talk to Luna'));
    await tester.tap(find.text('Talk to Luna'));
    await _settle(tester, steps: 12);

    expect(find.textContaining('Day 4 of your cycle'), findsOneWidget);
    expect(find.textContaining('Day 3 of your cycle'), findsNothing);

    // Period start correction from Dec 8 -> Dec 7 turns Dec 11 into Day 5 and clears stale Day 4 reply!
    await tester.runAsync(
      () => container.read(periodHistoryProvider.notifier).updatePeriodStart(
            DateTime(2026, 12, 7),
            oldDate: DateTime(2026, 12, 8),
          ),
    );
    await _settle(tester);
    expect(find.textContaining('Day 5 · Menstrual'), findsOneWidget);
    expect(find.textContaining('Day 4 of your cycle'), findsNothing);
  }, timeout: const Timeout(Duration(seconds: 25)));

  testWidgets('Offline Check-in & Chat preserve local logs cleanly and Retry succeeds idempotently', (tester) async {
    await tester.binding.setSurfaceSize(const Size(393, 851));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final container = ProviderContainer();
    addTearDown(container.dispose);
    await tester.runAsync(() => container.read(periodHistoryProvider.notifier).addPeriodStart(DateTime(2026, 12, 8)));

    // Offline client throws SocketException
    var online = false;
    DeepSeekService.clientOverride = MockClient((req) async {
      if (!online) {
        throw const SocketException('No internet');
      }
      final body = jsonDecode(req.body) as Map<String, dynamic>;
      final isJson = body['response_format'] != null;
      return http.Response(
        jsonEncode({
          'choices': [
            {
              'message': {
                'content': isJson
                    ? jsonEncode({
                        'validation': 'Now connected! Day 3 warmth is right here for you.',
                        'science': 'Rest supports steady cortisol balance.',
                        'actions': ['Drink warm water.'],
                        'closing': 'Breathe easy.',
                      })
                    : 'Online reply: take a calm walk if you feel up to it.',
              },
            },
          ],
          'usage': {'total_tokens': 90},
        }),
        200,
      );
    });

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          home: LunaAiScreen(),
        ),
      ),
    );
    await _settle(tester, steps: 20);

    // 1. Offline Check-in: logs mood+symptom locally, surfaces Retry, NO duplicate on Retry!
    await tester.ensureVisible(find.text('A bit low'));
    await tester.tap(find.text('A bit low'));
    await tester.pump();
    await tester.ensureVisible(find.text('Cramps'));
    await tester.tap(find.text('Cramps'));
    await tester.pump();
    await tester.ensureVisible(find.text('Talk to Luna'));
    await tester.tap(find.text('Talk to Luna'));
    await _settle(tester, steps: 12);

    expect(find.textContaining('Saved offline'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
    final logsOffline = (await tester.runAsync(() => StorageService.getLogEntries()))!;
    final dec10LogsOffline = logsOffline
        .where((e) => e.date.year == 2026 && e.date.month == 12 && e.date.day == 10)
        .toList();
    expect(dec10LogsOffline.length, 1);
    expect(dec10LogsOffline.single.mood, MoodLevel.low);
    expect(dec10LogsOffline.single.symptoms, contains('Cramps'));

    // Come back online and tap Check-in Retry -> gets live response without duplicating logs
    online = true;
    await tester.ensureVisible(find.text('Retry'));
    await tester.tap(find.text('Retry'));
    await _settle(tester, steps: 12);

    expect(find.textContaining('Now connected! Day 3 warmth'), findsOneWidget);
    expect(find.textContaining('Saved offline'), findsNothing);
    final logsAfterRetry = (await tester.runAsync(() => StorageService.getLogEntries()))!;
    expect(logsAfterRetry.length, logsOffline.length);

    // 2. Enter Chat Mode and send a question while offline -> Retry updates failed bubble in place!
    await tester.ensureVisible(find.text('Keep talking'));
    await tester.tap(find.text('Keep talking'));
    await _settle(tester, steps: 12);

    online = false;
    final chatField = find.byWidgetPredicate(
      (w) => w is TextField && (w.decoration?.hintText?.startsWith('Say anything') ?? false),
    );
    expect(chatField, findsOneWidget);
    await tester.enterText(chatField, 'Should I go for a long run?');
    await tester.pump(const Duration(milliseconds: 50));
    await tester.ensureVisible(find.byIcon(Icons.arrow_upward_rounded));
    await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
    await _settle(tester, steps: 20);

    expect(find.text('Should I go for a long run?'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);

    online = true;
    await tester.tap(find.text('Retry'));
    await _settle(tester, steps: 12);

    expect(find.text('Online reply: take a calm walk if you feel up to it.'), findsOneWidget);
    expect(find.text('Should I go for a long run?'), findsOneWidget);
  }, timeout: const Timeout(Duration(seconds: 30)));
}
