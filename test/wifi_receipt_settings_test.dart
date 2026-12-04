import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:point_of_sales_app_v3/AlertDialogs/ConnectPrinterDialog.dart';
import 'package:point_of_sales_app_v3/Controllers/HomeController.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _TestHomeController extends HomeController {
  int saveCalls = 0;
  String? lastSavedPassword;
  bool? lastSavedShowOnReceipt;
  Object? saveError;

  @override
  Future<void> saveWifiSettings({
    required String password,
    required bool showOnReceipt,
    FirebaseFirestore? firestore,
  }) async {
    saveCalls++;
    if (saveError != null) {
      throw saveError!;
    }
    lastSavedPassword = password.trim();
    lastSavedShowOnReceipt = showOnReceipt;
    wifiPassword = password.trim();
    showWifiPasswordOnReceipt = showOnReceipt;
    notifyListeners();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    GoogleFonts.config.allowRuntimeFetching = false;
    SharedPreferences.setMockInitialValues({});
  });

  group('HomeController WiFi settings state', () {
    test('applyWifiSettingsFromMap updates state and handles missing/null data',
        () {
      final controller = HomeController();
      addTearDown(controller.dispose);

      expect(controller.wifiPassword, '');
      expect(controller.showWifiPasswordOnReceipt, isFalse);

      var notifications = 0;
      controller.addListener(() => notifications++);

      controller.applyWifiSettingsFromMap({
        'wifiPassword': '  canteen375  ',
        'showWifiPasswordOnReceipt': true,
      });
      expect(controller.wifiPassword, 'canteen375');
      expect(controller.showWifiPasswordOnReceipt, isTrue);
      expect(notifications, 1);

      // Identical payload should not trigger redundant rebuilds.
      controller.applyWifiSettingsFromMap({
        'wifiPassword': 'canteen375',
        'showWifiPasswordOnReceipt': true,
      });
      expect(notifications, 1);

      controller.applyWifiSettingsFromMap(null);
      expect(controller.wifiPassword, '');
      expect(controller.showWifiPasswordOnReceipt, isFalse);
      expect(notifications, 2);
    });
  });

  group('ConnectPrinterDialog WiFi settings UI', () {
    Future<void> openDialog(
      WidgetTester tester,
      _TestHomeController controller, {
      Size size = const Size(800, 700),
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: ElevatedButton(
                  onPressed: () {
                    showDialog(
                      context: context,
                      builder: (_) => ConnectPrinterDialog(
                        controller: controller,
                        activeOrdersStream: const Stream.empty(),
                        completedOrdersStream: const Stream.empty(),
                      ),
                    );
                  },
                  child: const Text('Buka Pengaturan'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Buka Pengaturan'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    }

    testWidgets('shows initial WiFi password and saves updated values',
        (tester) async {
      final controller = _TestHomeController()
        ..applyWifiSettingsFromMap({
          'wifiPassword': 'oldpass',
          'showWifiPasswordOnReceipt': false,
        });
      addTearDown(controller.dispose);

      await openDialog(tester, controller);

      expect(find.text('WiFi Pelanggan'), findsOneWidget);
      expect(find.text('Tampilkan di Struk'), findsOneWidget);
      expect(find.text('oldpass'), findsOneWidget);

      await tester.enterText(find.byType(TextField), '  newpass2026  ');
      await tester.tap(find.byType(Switch));
      await tester.pump();

      await tester.tap(find.text('Simpan'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(controller.saveCalls, 1);
      expect(controller.lastSavedPassword, 'newpass2026');
      expect(controller.lastSavedShowOnReceipt, isTrue);
      expect(controller.wifiPassword, 'newpass2026');
      expect(controller.showWifiPasswordOnReceipt, isTrue);
      expect(find.text('Pengaturan Printer'), findsNothing);
    });

    testWidgets(
        'validates non-empty password when Tampilkan di Struk is enabled',
        (tester) async {
      final controller = _TestHomeController();
      addTearDown(controller.dispose);

      await openDialog(tester, controller);

      await tester.tap(find.byType(Switch));
      await tester.pump();

      await tester.tap(find.text('Simpan'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(controller.saveCalls, 0);
      expect(
          find.text('Masukkan password WiFi terlebih dahulu'), findsOneWidget);
      expect(find.text('Pengaturan Printer'), findsOneWidget);
    });

    testWidgets('skips server write when WiFi settings did not change',
        (tester) async {
      final controller = _TestHomeController()
        ..applyWifiSettingsFromMap({
          'wifiPassword': 'samepass',
          'showWifiPasswordOnReceipt': true,
        });
      addTearDown(controller.dispose);

      await openDialog(tester, controller);

      await tester.tap(find.text('Simpan'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(controller.saveCalls, 0);
      expect(find.text('Pengaturan Printer'), findsNothing);
    });

    testWidgets('keeps dialog open and shows error SnackBar when save fails',
        (tester) async {
      final controller = _TestHomeController()
        ..saveError = Exception('network unavailable');
      addTearDown(controller.dispose);

      await openDialog(tester, controller);

      await tester.enterText(find.byType(TextField), 'wifi1234');
      await tester.tap(find.byType(Switch));
      await tester.pump();

      await tester.tap(find.text('Simpan'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(controller.saveCalls, 1);
      expect(find.textContaining('Gagal menyimpan WiFi:'), findsOneWidget);
      expect(find.text('Pengaturan Printer'), findsOneWidget);
    });

    testWidgets('does not overflow on tight height (soft keyboard open)',
        (tester) async {
      final controller = _TestHomeController();
      addTearDown(controller.dispose);

      await openDialog(
        tester,
        controller,
        size: const Size(800, 360),
      );

      expect(tester.takeException(), isNull);
      expect(find.text('Pengaturan Printer'), findsOneWidget);
      expect(find.text('Simpan'), findsOneWidget);
    });
  });
}
