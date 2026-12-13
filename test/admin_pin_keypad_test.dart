import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:luna_app/core/constants/phase_constants.dart';
import 'package:luna_app/core/services/admin_auth_service.dart';
import 'package:luna_app/core/services/cloud_ground_truth_service.dart';
import 'package:luna_app/core/services/deepseek_service.dart';
import 'package:luna_app/core/services/storage_service.dart';
import 'package:luna_app/core/theme/luna_tokens.dart';
import 'package:luna_app/features/settings/admin_pin_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void _installStubFonts() {
  GoogleFonts.config.allowRuntimeFetching = false;
  const fonts = <String>[
    'google_fonts/CormorantGaramond-Light.ttf',
    'google_fonts/CormorantGaramond-Regular.ttf',
    'google_fonts/CormorantGaramond-Medium.ttf',
    'google_fonts/CormorantGaramond-SemiBold.ttf',
    'google_fonts/CormorantGaramond-Bold.ttf',
    'google_fonts/CormorantGaramond-ExtraBold.ttf',
    'google_fonts/CormorantGaramond-Italic.ttf',
    'google_fonts/CormorantGaramond-BoldItalic.ttf',
    'google_fonts/CormorantGaramond-SemiBoldItalic.ttf',
    'google_fonts/DMSans-Regular.ttf',
    'google_fonts/DMSans-Medium.ttf',
    'google_fonts/DMSans-SemiBold.ttf',
    'google_fonts/DMSans-Bold.ttf',
    'google_fonts/DMSans-ExtraBold.ttf',
    'google_fonts/DMSans-Italic.ttf',
    'google_fonts/DMSans-BoldItalic.ttf',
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

Future<void> _settle(WidgetTester tester, {int steps = 8}) async {
  for (var i = 0; i < steps; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 30));
  }
  await tester.pump(const Duration(milliseconds: 220));
}

void main() {
  late Directory dbDir;

  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    _installStubFonts();
  });

  setUp(() async {
    LunaMotion.resetForTest();
    AdminAuthService.resetForTest();
    DeepSeekService.resetForTest();
    CloudGroundTruthService.resetQueueForTest();
    SharedPreferences.setMockInitialValues({});
    dbDir = await Directory.systemTemp.createTemp('luna-pin-keypad-');
    await databaseFactory.setDatabasesPath(dbDir.path);
    await StorageService.init();
  });

  tearDown(() async {
    AdminAuthService.resetForTest();
    DeepSeekService.resetForTest();
    await StorageService.closeForTest();
    if (dbDir.existsSync()) dbDir.deleteSync(recursive: true);
  });

  group('Shared 6-Digit PIN Keypad UX & Accessibility', () {
    testWidgets(
      'Keypad supports leading zeroes, backspace, semantics, reduced motion, 1.5x text scale, offline retry, and Change PIN rotation',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(320, 568));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        bool online = false;
        String activePin = '004819';
        int pwdVer = 1;

        AdminAuthService.gatewayBaseUrlOverride = 'https://admin.example.test';
        AdminAuthService.clientOverride = MockClient((req) async {
          if (!online) {
            throw const SocketException('Offline');
          }
          if (req.url.path.endsWith('/admin/status')) {
            return http.Response(
              jsonEncode({
                'configured': true,
                'authMode': 'pin',
                'requiresPinMigration': false,
                'passwordVersion': pwdVer,
              }),
              200,
            );
          }
          if (req.url.path.endsWith('/admin/login')) {
            final body = jsonDecode(req.body) as Map<String, dynamic>;
            if (body['pin'] == activePin) {
              return http.Response(
                jsonEncode({
                  'adminToken': 'tok_v$pwdVer',
                  'expiresAt': DateTime.now()
                      .toUtc()
                      .add(const Duration(hours: 1))
                      .toIso8601String(),
                  'passwordVersion': pwdVer,
                  'authMode': 'pin',
                }),
                200,
              );
            }
            return http.Response(
              jsonEncode({'error': 'Incorrect PIN.', 'remainingAttempts': 4}),
              401,
            );
          }
          if (req.url.path.endsWith('/admin/change-pin')) {
            final body = jsonDecode(req.body) as Map<String, dynamic>;
            if (body['currentPin'] == activePin) {
              activePin = body['newPin'].toString();
              pwdVer++;
              return http.Response(
                jsonEncode({
                  'adminToken': 'tok_v$pwdVer',
                  'expiresAt': DateTime.now()
                      .toUtc()
                      .add(const Duration(hours: 1))
                      .toIso8601String(),
                  'passwordVersion': pwdVer,
                  'authMode': 'pin',
                }),
                200,
              );
            }
            return http.Response(
              jsonEncode({'error': 'Current admin PIN is incorrect.'}),
              401,
            );
          }
          return http.Response('null', 404);
        });

        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(
              size: Size(320, 568),
              textScaler: TextScaler.linear(1.5),
              disableAnimations: true,
            ),
            child: MaterialApp(
              home: Builder(
                builder: (ctx) => Scaffold(
                  body: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      ElevatedButton(
                        onPressed: () => showCentralAdminAuthDialog(
                          ctx,
                          colors: PhaseConstants.neutralColors,
                        ),
                        child: const Text('Open PIN'),
                      ),
                      AdminAuthManagementCard(
                        colors: PhaseConstants.neutralColors,
                        onFeedback: (_) {},
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        await _settle(tester, steps: 4);

        await tester.tap(find.text('Open PIN'));
        await _settle(tester, steps: 6);
        expect(find.textContaining('Offline'), findsOneWidget);
        expect(find.text('Retry check'), findsOneWidget);
        expect(tester.takeException(), isNull);

        online = true;
        await tester.ensureVisible(find.text('Retry check'));
        await tester.tap(find.text('Retry check'));
        await _settle(tester, steps: 6);
        expect(find.text('Central Admin Access'), findsOneWidget);

        expect(find.bySemanticsLabel('Digit 0'), findsOneWidget);
        expect(find.bySemanticsLabel('Backspace'), findsOneWidget);

        await tester.ensureVisible(find.byKey(const ValueKey('admin-pin-key-0')));
        await tester.tap(find.byKey(const ValueKey('admin-pin-key-0')));
        await tester.tap(find.byKey(const ValueKey('admin-pin-key-0')));
        await tester.tap(find.byKey(const ValueKey('admin-pin-key-9')));
        await tester.pump();
        expect(
          find.bySemanticsLabel('PIN entry, 3 of 6 digits entered'),
          findsOneWidget,
        );
        await tester.ensureVisible(find.byKey(const ValueKey('admin-pin-backspace')));
        await tester.tap(find.byKey(const ValueKey('admin-pin-backspace')));
        await tester.pump();
        expect(
          find.bySemanticsLabel('PIN entry, 2 of 6 digits entered'),
          findsOneWidget,
        );
        for (final ch in '4819'.split('')) {
          final k = find.byKey(ValueKey('admin-pin-key-$ch'));
          await tester.ensureVisible(k);
          await tester.tap(k);
          await tester.pump(const Duration(milliseconds: 20));
        }
        await _settle(tester, steps: 8);
        expect(AdminAuthService.isUnlocked, isTrue);

        await tester.tap(find.byKey(const ValueKey('admin-change-pin-btn')));
        await _settle(tester, steps: 4);
        expect(find.text('Current Admin PIN'), findsOneWidget);
        for (final ch in '004819'.split('')) {
          final k = find.byKey(ValueKey('admin-pin-key-$ch'));
          await tester.ensureVisible(k);
          await tester.tap(k);
          await tester.pump(const Duration(milliseconds: 15));
        }
        await _settle(tester, steps: 2);
        expect(find.text('New 6-Digit PIN'), findsOneWidget);
        for (final ch in '072531'.split('')) {
          final k = find.byKey(ValueKey('admin-pin-key-$ch'));
          await tester.ensureVisible(k);
          await tester.tap(k);
          await tester.pump(const Duration(milliseconds: 15));
        }
        await _settle(tester, steps: 2);
        expect(find.text('Confirm New PIN'), findsOneWidget);
        for (final ch in '072531'.split('')) {
          final k = find.byKey(ValueKey('admin-pin-key-$ch'));
          await tester.ensureVisible(k);
          await tester.tap(k);
          await tester.pump(const Duration(milliseconds: 15));
        }
        await _settle(tester, steps: 8);
        expect(activePin, '072531');
        expect(AdminAuthService.activePasswordVersion, 2);
        expect(tester.takeException(), isNull);
      },
    );
  });
}
