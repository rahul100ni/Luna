import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:luna_app/core/constants/phase_constants.dart';
import 'package:luna_app/core/models/luna_memory_entry.dart';
import 'package:luna_app/core/models/period_entry.dart';
import 'package:luna_app/core/models/user_profile.dart';
import 'package:luna_app/core/services/cloud_ground_truth_service.dart';
import 'package:luna_app/core/services/deepseek_service.dart';
import 'package:luna_app/core/services/storage_service.dart';
import 'package:luna_app/features/comfort/comfort_screen.dart';
import 'package:luna_app/features/nutrition/cycle_nutrition_sheet.dart';
import 'package:luna_app/features/settings/luna_memories_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'hardening_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDir;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    GoogleFonts.config.allowRuntimeFetching = false;
    installOfflineGoogleFontsAssets();
  });

  setUp(() async {
    CloudGroundTruthService.resetQueueForTest();
    tempDir = await Directory.systemTemp.createTemp('luna-wave3-');
    await databaseFactory.setDatabasesPath(tempDir.path);
    SharedPreferences.setMockInitialValues({
      'onboarding_complete': true,
      'ai_cache_entries': '{}',
    });
    await StorageService.init();
    DeepSeekService.clientOverride = null;
  });

  tearDown(() async {
    DeepSeekService.clientOverride = null;
    CloudGroundTruthService.resetQueueForTest();
    await StorageService.closeForTest();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  Future<void> seedAnchoredUser() async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final start = today.subtract(const Duration(days: 4)); // Day 5
    await StorageService.saveProfile(UserProfile(
      id: 'u1',
      name: 'Lea',
      averageCycleLength: 28,
      averagePeriodLength: 5,
      lastPeriodStart: start,
      createdAt: start.subtract(const Duration(days: 60)),
    ));
    await StorageService.savePeriodEntry(
      PeriodEntry(id: 'p1', startDate: start),
      markStart: true,
    );
    await StorageService.setCycleLengthCalibrated();
  }

  group('Wave 3 UI & domain regression tests', () {
    testWidgets(
      'ComfortScreen removes casino copy, avoids overflow on 320x568 and 360x640 @ 1.5x, and draws ritual cleanly',
      (tester) async {
        await runIgnoringMissingFontErrors(() async {
          await tester.runAsync(seedAnchoredUser);

          for (final spec in [
            (const Size(320, 568), 1.0),
            (const Size(360, 640), 1.5),
          ]) {
            await tester.binding.setSurfaceSize(spec.$1);
            await tester.pumpWidget(
              ProviderScope(
                child: MediaQuery(
                  data: MediaQueryData(
                    size: spec.$1,
                    textScaler: TextScaler.linear(spec.$2),
                  ),
                  child: const MaterialApp(home: ComfortScreen()),
                ),
              ),
            );
            await tester.pump(const Duration(milliseconds: 250));
            expect(tester.takeException(), isNull);
            expect(find.text('Comfort Mode'), findsOneWidget);
            expect(find.textContaining('🎰'), findsNothing);
            expect(find.text('Draw a comfort ritual'), findsOneWidget);
          }

          final drawBtn = find.text('Draw a comfort ritual');
          await tester.ensureVisible(drawBtn);
          await tester.pump();
          await tester.tap(drawBtn);
          await tester.pump();
          for (int i = 0; i < 30 && find.text('Draw another ritual').evaluate().isEmpty; i++) {
            await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
            await tester.pump(const Duration(milliseconds: 120));
          }
          expect(tester.takeException(), isNull);
          expect(find.text('Draw another ritual'), findsOneWidget);

          await tester.binding.setSurfaceSize(null);
        });
      },
    );

    testWidgets(
      'CycleNutritionSheet shows Vegan option, handles 320x568 and 360x640 @ 1.5x without clipping, and enforces vegan fallback',
      (tester) async {
        await runIgnoringMissingFontErrors(() async {
          await tester.runAsync(seedAnchoredUser);
          DeepSeekService.setApiKey('test-key-w3');
          DeepSeekService.clientOverride =
              MockClient((_) async => http.Response('offline', 503));

          await http.runWithClient(() async {
            for (final spec in [
              (const Size(320, 568), 1.0),
              (const Size(360, 640), 1.5),
            ]) {
              await tester.binding.setSurfaceSize(spec.$1);
              await tester.pumpWidget(
                ProviderScope(
                  child: MediaQuery(
                    data: MediaQueryData(
                      size: spec.$1,
                      textScaler: TextScaler.linear(spec.$2),
                    ),
                    child: const MaterialApp(
                      home: Scaffold(body: CycleNutritionSheet()),
                    ),
                  ),
                ),
              );
              await tester.pump(const Duration(milliseconds: 250));
              expect(tester.takeException(), isNull);
              for (final dietLabel in ['Pure Veg', 'Vegan', 'Eggetarian', 'Non-Veg']) {
                final finder = find.text(dietLabel);
                await tester.scrollUntilVisible(
                  finder,
                  120,
                  scrollable: find
                      .descendant(
                        of: find.byType(ListView),
                        matching: find.byType(Scrollable),
                      )
                      .first,
                );
                expect(finder, findsOneWidget);
              }
            }

            // Select Vegan & request Fast Food advice on compact 320x568
            await tester.binding.setSurfaceSize(const Size(320, 568));
            await tester.pumpWidget(
              const ProviderScope(
                child: MaterialApp(
                  home: Scaffold(body: CycleNutritionSheet()),
                ),
              ),
            );
            await tester.pump(const Duration(milliseconds: 200));

            await tester.tap(find.text('Vegan'));
            await tester.pump(const Duration(milliseconds: 100));
            expect(StorageService.dietPreference, 'vegan');

            final askBtn = find.text('Ask Luna What To Eat ✨');
            final outerScrollable = find
                .descendant(
                  of: find.byType(ListView),
                  matching: find.byType(Scrollable),
                )
                .first;
            await tester.scrollUntilVisible(
              askBtn,
              180,
              scrollable: outerScrollable,
            );
            await tester.tap(askBtn);
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 120)),
            );
            await tester.pump(const Duration(milliseconds: 400));
            expect(tester.takeException(), isNull);
            expect(find.text('VEGAN'), findsOneWidget);
            expect(find.textContaining('Paneer'), findsNothing);
            final exploreAnother = find.text('Explore Another Craving');
            await tester.scrollUntilVisible(
              exploreAnother,
              180,
              scrollable: find
                  .descendant(
                    of: find.byType(ListView),
                    matching: find.byType(Scrollable),
                  )
                  .first,
            );
            expect(exploreAnother, findsOneWidget);
          }, () => MockClient((_) async => http.Response('offline', 503)));

          await tester.binding.setSurfaceSize(null);
        });
      },
    );

    testWidgets(
      'LunaMemoriesScreen renders cached memories immediately, scales at 360x640 @ 1.5x & 320x568, and opens actions cleanly',
      (tester) async {
        await runIgnoringMissingFontErrors(() async {
          await tester.runAsync(() async {
            await seedAnchoredUser();
            final now = DateTime.now();
            await StorageService.saveMemory(LunaMemoryEntry(
              id: 'm1',
              category: 'preference',
              content: 'Loves ginger chamomile tea during late luteal evenings.',
              createdAt: now.subtract(const Duration(hours: 3)),
            ));
            await StorageService.saveMemory(LunaMemoryEntry(
              id: 'm2',
              category: 'body_pattern',
              content: 'Neck tension rises two days before bleeding begins.',
              createdAt: now.subtract(const Duration(days: 2)),
            ));
            await StorageService.saveMemory(LunaMemoryEntry(
              id: 'm3',
              category: 'life_context',
              content: 'Started morning strength sessions on Tuesdays.',
              createdAt: now.subtract(const Duration(days: 4)),
            ));
            await StorageService.saveMemory(LunaMemoryEntry(
              id: 'm4',
              category: 'communication_meta',
              content: 'internal-only metadata',
              createdAt: now,
            ));
          });

          for (final spec in [
            (const Size(320, 568), 1.0),
            (const Size(360, 640), 1.5),
          ]) {
            await tester.binding.setSurfaceSize(spec.$1);
            await tester.pumpWidget(
              ProviderScope(
                child: MediaQuery(
                  data: MediaQueryData(
                    size: spec.$1,
                    textScaler: TextScaler.linear(spec.$2),
                  ),
                  child: const MaterialApp(home: LunaMemoriesScreen()),
                ),
              ),
            );
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 80)),
            );
            await tester.pump(const Duration(milliseconds: 200));
            expect(tester.takeException(), isNull);
            expect(find.text('What Luna Knows'), findsOneWidget);
            expect(find.textContaining('internal-only metadata'), findsNothing);
            expect(find.text('Preferences (1)'), findsOneWidget);
            expect(find.text('Body Patterns (1)'), findsOneWidget);
            final mainScrollable = find
                .descendant(
                  of: find.byType(CustomScrollView),
                  matching: find.byType(Scrollable),
                )
                .first;
            final firstMem = find.text(
              'Loves ginger chamomile tea during late luteal evenings.',
            );
            await tester.scrollUntilVisible(
              firstMem,
              120,
              scrollable: mainScrollable,
            );
            expect(firstMem, findsOneWidget);
          }

          // Scroll back up to filter chip, filter by Preferences, then tap card -> action sheet
          final prefChip = find.text('Preferences (1)');
          await tester.scrollUntilVisible(
            prefChip,
            -120,
            scrollable: find
                .descendant(
                  of: find.byType(CustomScrollView),
                  matching: find.byType(Scrollable),
                )
                .first,
          );
          await tester.ensureVisible(prefChip);
          await tester.pump();
          await tester.tap(prefChip);
          await tester.pump(const Duration(milliseconds: 250));
          expect(
            find.text('Started morning strength sessions on Tuesdays.'),
            findsNothing,
          );
          final memTarget = find.text(
            'Loves ginger chamomile tea during late luteal evenings.',
          );
          await tester.scrollUntilVisible(
            memTarget,
            120,
            scrollable: find
                .descendant(
                  of: find.byType(CustomScrollView),
                  matching: find.byType(Scrollable),
                )
                .first,
          );
          await tester.ensureVisible(memTarget);
          await tester.pump();
          await tester.tap(memTarget);
          await tester.pump(const Duration(milliseconds: 350));
          expect(tester.takeException(), isNull);
          expect(find.text('Edit memory'), findsOneWidget);
          expect(find.text('Remove from memory'), findsOneWidget);

          await tester.binding.setSurfaceSize(null);
        });
      },
    );

    test(
      'DeepSeekService.getCycleNutritionAdvice enforces plant-based fallback when dietType is vegan',
      () async {
        DeepSeekService.setApiKey('test-key-vegan');
        DeepSeekService.clientOverride =
            MockClient((_) async => http.Response('offline', 503));

        final advice = await DeepSeekService.getCycleNutritionAdvice(
          userName: 'Lea',
          phase: CyclePhase.menstrual,
          dayOfCycle: 2,
          cycleLength: 28,
          hasCycleAnchor: true,
          dietType: 'vegan',
          cravingVibe: 'fast_food',
        );

        final combined = advice.beneficial.map((e) => e.name).join(' | ');
        expect(advice.isFallback, isTrue);
        expect(combined, isNot(contains('Paneer')));
        expect(combined, isNot(contains('Chicken')));
        expect(combined, isNot(contains('Egg')));
      },
    );
  });
}
