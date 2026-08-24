import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';
import 'package:hyperusb_ui/core/daemon/core_client.dart';
import 'package:hyperusb_ui/core/usb/application/ports/manager_runtime_ports.dart';
import 'package:hyperusb_ui/main.dart';
import 'package:hyperusb_ui/features/home/main_screen.dart';
import 'package:hyperusb_ui/features/home/device_page.dart';
import 'package:hyperusb_ui/features/net/net_screen.dart';
import 'package:hyperusb_ui/features/net/services/ncm_service.dart';
import 'package:hyperusb_ui/features/serial/serial_screen.dart';
import 'package:hyperusb_ui/features/serial/services/serial_service.dart';

class _TestShell implements ShellPort {
  @override
  Future<String> runRootCommand(
    String command, {
    Duration timeout = const Duration(seconds: 10),
  }) async => '';

  @override
  Future<Process> startRootProcess(String command) =>
      Future.error(UnsupportedError('not used by widget fixture'));
}

class _TestCore implements CorePort {
  @override
  Future<CoreStatus> getStatusV2() async => CoreStatus(
    active: false,
    storageLuns: const [],
    keyboard: false,
    serial: false,
    uvc: false,
  );

  @override
  Future<CoreImageProbe> probeImageV2(String path) =>
      Future.error(UnsupportedError('not used by widget fixture'));

  @override
  Future<String> startHidBatchV2({
    required String coreInstanceId,
    required int generation,
    required int intervalMs,
    required List<String> strokes,
  }) => Future.error(UnsupportedError('not used by widget fixture'));

  @override
  Future<dynamic> getHidJobStatusV2(String jobId) =>
      Future.error(UnsupportedError('not used by widget fixture'));

  @override
  Future<dynamic> cancelHidJobV2(String jobId) =>
      Future.error(UnsupportedError('not used by widget fixture'));
}

class _TestDeployment implements DeploymentPort {
  @override
  Future<void> ensureReady() async {}
}

final _shell = _TestShell();
final _core = _TestCore();

void main() {
  testWidgets('USB Device Controller shows every device entry point', (
    tester,
  ) async {
    await tester.pumpWidget(const HyperUsbApp(showSplash: false));
    await tester.pumpAndSettle();
    expect(find.byType(MainScreen), findsOneWidget);
    expect(find.text('虚拟磁盘'), findsOneWidget);
    expect(find.text('虚拟 HID'), findsOneWidget);
    expect(find.text('虚拟摄像头'), findsOneWidget);
    expect(find.text('虚拟串口'), findsOneWidget);
    expect(find.text('虚拟网卡'), findsOneWidget);
  });

  testWidgets('device pages use the shared Material scaffold', (tester) async {
    await tester.pumpWidget(const HyperUsbApp(showSplash: false));
    await tester.tap(find.text('虚拟磁盘'));
    await tester.pumpAndSettle();

    expect(find.byType(DeviceScaffold), findsOneWidget);
  });

  testWidgets('serial screen exposes only the three product modes', (
    tester,
  ) async {
    await tester.pumpWidget(
      HyperUsbApp(
        home: SerialScreen(
          service: SerialService(
            shell: _shell,
            core: _core,
            deployment: _TestDeployment(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(SerialScreen), findsOneWidget);
    expect(find.text('关闭'), findsOneWidget);
    expect(find.text('用户'), findsOneWidget);
    expect(find.text('Shell'), findsOneWidget);
    expect(find.text('波特率'), findsNothing);
    expect(find.text('数据位'), findsNothing);
    expect(find.text('校验位'), findsNothing);
    expect(tester.widget<TextField>(find.byType(TextField)).enabled, isFalse);
  });

  testWidgets(
    'net screen displays real NCM controls and Clash tunnel selection',
    (tester) async {
      await tester.pumpWidget(
        HyperUsbApp(
          home: NetScreen(
            service: NcmService(shell: _shell, core: _core),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('虚拟网卡'), findsWidgets);
      expect(find.text('NCM 虚拟网卡'), findsOneWidget);
      expect(find.text('为计算机提供 DHCP 与网络共享的 USB 网络通道'), findsOneWidget);
      expect(find.text('网卡设置'), findsOneWidget);
      expect(find.text('手机端 MAC 地址'), findsOneWidget);
      expect(find.text('电脑端 MAC 地址'), findsOneWidget);
      expect(find.text('使用 Clash 隧道'), findsOneWidget);
      expect(find.text('DHCP'), findsOneWidget);
      expect(find.text('手机端 IP'), findsOneWidget);
      expect(find.text('电脑端 IP'), findsOneWidget);
      expect(find.text('流量代理'), findsNothing);

      // Click the phone-side MAC tile to open the edit dialog.
      await tester.tap(find.text('手机端 MAC 地址'));
      await tester.pumpAndSettle();
      expect(find.text('编辑 MAC 地址 (手机端 MAC 地址)'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
    },
  );

  testWidgets('cam switch selects a source before reporting enabled', (
    tester,
  ) async {
    await tester.pumpWidget(const HyperUsbApp(showSplash: false));
    final camEntry = find.text('虚拟摄像头');
    await tester.ensureVisible(camEntry);
    await tester.tap(camEntry);
    await tester.pumpAndSettle();

    expect(find.text('USB 摄像头'), findsWidgets);
    expect(find.text('选择视频源并启动 USB 摄像头'), findsOneWidget);
    expect(find.byType(Switch), findsOneWidget);
    expect(find.text('后置'), findsNothing);

    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();

    expect(find.text('选择视频源'), findsOneWidget);
    expect(find.text('后置'), findsOneWidget);
    expect(find.text('前置'), findsOneWidget);
    expect(find.text('屏幕'), findsOneWidget);
    expect(find.text('视频文件'), findsOneWidget);
    expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
    expect(find.text('启用传输'), findsNothing);
  });

  testWidgets(
    'about screen displays developer info, 5-tap easter egg, version card, and contact channels',
    (tester) async {
      await tester.pumpWidget(const HyperUsbApp(showSplash: false));
      // Navigate to Settings bottom nav tab
      final settingsNav = find.text('设置');
      await tester.tap(settingsNav);
      await tester.pumpAndSettle();

      // Tap 关于
      final aboutTile = find.text('关于');
      await tester.tap(aboutTile);
      await tester.pumpAndSettle();

      expect(find.text('Orynnx'), findsOneWidget);
      expect(find.text('凛野想要，凛野得到！'), findsOneWidget);
      expect(find.text('版本信息'), findsOneWidget);
      expect(find.text('当前版本'), findsOneWidget);
      expect(find.text('1.0.0+1'), findsOneWidget);
      expect(find.text('感谢你使用我开发的HyperUSB！'), findsOneWidget);
      expect(find.text('GitHub'), findsOneWidget);
      expect(find.text('Email'), findsOneWidget);
      expect(find.text('QQ'), findsOneWidget);

      // Tap developer card 5 times to trigger easter egg
      final devCard = find.text('Orynnx');
      for (int i = 0; i < 5; i++) {
        await tester.tap(devCard);
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.pumpAndSettle();

      expect(find.text('补药点了！！！'), findsOneWidget);
    },
  );
}
