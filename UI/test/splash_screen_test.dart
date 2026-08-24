import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hyperusb_ui/core/daemon/bootstrap_service.dart';
import 'package:hyperusb_ui/core/daemon/core_client.dart';
import 'package:hyperusb_ui/core/daemon/core_deployment_service.dart';
import 'package:hyperusb_ui/core/daemon/root_shell_service.dart';
import 'package:hyperusb_ui/features/disk/services/disk_storage_service.dart';
import 'package:hyperusb_ui/features/home/main_screen.dart';
import 'package:hyperusb_ui/features/home/splash_screen.dart';
import 'package:hyperusb_ui/l10n/app_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MockRootShell extends RootShellService {
  _MockRootShell({this.hasRoot = true});
  final bool hasRoot;

  @override
  Future<bool> probeRoot({
    Duration timeout = const Duration(seconds: 12),
    bool force = false,
  }) async {
    state = hasRoot ? RootState.available : RootState.denied;
    return hasRoot;
  }

  @override
  Future<String> runRootCommand(
    String command, {
    Duration timeout = const Duration(seconds: 15),
  }) async {
    if (!hasRoot) {
      throw RootShellException('root_unavailable', 'denied');
    }
    if (command.contains('ro.product.cpu.abi')) {
      return 'arm64-v8a';
    }
    return '';
  }
}

class _MockDeploymentService extends CoreDeploymentService {
  _MockDeploymentService(super.root, super.client);

  @override
  Future<void> ensureReady() async {}
}

class _MockCoreClient extends CoreClient {
  _MockCoreClient(super.root);

  @override
  Future<CoreStatus> getStatus() async => CoreStatus(
    active: true,
    storageLuns: ['/test.img'],
    keyboard: true,
    serial: false,
    uvc: false,
  );

  @override
  Future<CoreNetworkStatus> getNetworkStatus() async =>
      const CoreNetworkStatus(enabled: true, ifname: 'rndis0');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('BootstrapService & SplashScreen tests', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    test(
      'BootstrapService successfully initializes with root and core',
      () async {
        final root = _MockRootShell(hasRoot: true);
        final client = _MockCoreClient(root);
        final deployment = _MockDeploymentService(root, client);
        final disks = DiskStorageService();

        final bootstrap = BootstrapService(
          root: root,
          client: client,
          deployment: deployment,
          disks: disks,
        );

        final result = await bootstrap.bootstrap();
        expect(result.rootGranted, isTrue);
        expect(result.coreReady, isTrue);
        expect(result.coreStatus?.active, isTrue);
        expect(result.networkStatus?.enabled, isTrue);
      },
    );

    test('BootstrapService returns failure when root is denied', () async {
      final root = _MockRootShell(hasRoot: false);
      final client = _MockCoreClient(root);
      final deployment = _MockDeploymentService(root, client);
      final disks = DiskStorageService();

      final bootstrap = BootstrapService(
        root: root,
        client: client,
        deployment: deployment,
        disks: disks,
      );

      final result = await bootstrap.bootstrap();
      expect(result.rootGranted, isFalse);
      expect(result.coreReady, isFalse);
      expect(result.errorMessage, equals('root_permission_required'));
    });

    testWidgets('SplashScreen displays brand and transitions on success', (
      tester,
    ) async {
      final root = _MockRootShell(hasRoot: true);
      final client = _MockCoreClient(root);
      final deployment = _MockDeploymentService(root, client);
      final disks = DiskStorageService();

      final bootstrap = BootstrapService(
        root: root,
        client: client,
        deployment: deployment,
        disks: disks,
      );

      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('zh'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: SplashScreen(bootstrapService: bootstrap),
        ),
      );

      expect(find.text('HyperUSB'), findsOneWidget);
      expect(find.text('USB Device Emulation Suite'), findsOneWidget);

      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 500));

      expect(find.byType(MainScreen), findsOneWidget);
    });

    testWidgets('SplashScreen displays retry buttons when root fails', (
      tester,
    ) async {
      final root = _MockRootShell(hasRoot: false);
      final client = _MockCoreClient(root);
      final deployment = _MockDeploymentService(root, client);
      final disks = DiskStorageService();

      final bootstrap = BootstrapService(
        root: root,
        client: client,
        deployment: deployment,
        disks: disks,
      );

      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('zh'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: SplashScreen(bootstrapService: bootstrap),
        ),
      );

      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('环境初始化未就绪'), findsOneWidget);
      expect(find.text('重新初始化'), findsOneWidget);
      expect(find.text('跳过并进入'), findsOneWidget);
    });
  });
}
