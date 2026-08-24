import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hyperusb_ui/core/daemon/core_client.dart';
import 'package:hyperusb_ui/core/daemon/bootstrap_service.dart';
import 'package:hyperusb_ui/features/home/main_screen.dart';
import 'package:hyperusb_ui/l10n/app_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('MainScreen reflects real active Core status on all indicators', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('zh'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: MainScreen(
          initialBootstrap: BootstrapResult(
            rootGranted: true,
            coreReady: true,
            coreStatus: CoreStatus(
              active: true,
              storageLuns: const ['/data/test.img'],
              keyboard: true,
              serial: true,
              uvc: true,
            ),
          ),
        ),
      ),
    );

    await tester.pumpAndSettle();

    // Controller running state
    expect(
      find.text('运行中'),
      findsNWidgets(2),
    ); // Card status + environment info
    expect(find.text('HyperUSB 正在控制此 USB 设备'), findsOneWidget);
    expect(find.text('已连接'), findsOneWidget); // Core integration connected
    expect(find.text('已启用'), findsNWidgets(4)); // disk, hid, uvc, serial
  });

  testWidgets('MainScreen reflects stopped Core status when inactive', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('zh'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: MainScreen(
          initialBootstrap: BootstrapResult(
            rootGranted: true,
            coreReady: true,
            coreStatus: CoreStatus(
              active: false,
              storageLuns: const [],
              keyboard: false,
              serial: false,
              uvc: false,
            ),
          ),
        ),
      ),
    );

    await tester.pumpAndSettle();

    // Controller stopped state
    expect(find.text('已停止'), findsNWidgets(2));
    expect(find.text('USB 由 Android 系统管理'), findsOneWidget);
    expect(find.text('已连接'), findsOneWidget);
    expect(find.text('已禁用'), findsNWidgets(5));
  });
}
