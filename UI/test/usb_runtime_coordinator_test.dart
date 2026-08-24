import 'package:flutter_test/flutter_test.dart';
import 'package:hyperusb_ui/core/daemon/core_client.dart';
import 'package:hyperusb_ui/core/daemon/core_deployment_service.dart';
import 'package:hyperusb_ui/core/daemon/root_shell_service.dart';
import 'package:hyperusb_ui/core/usb/usb_runtime_coordinator.dart';
import 'package:hyperusb_ui/core/usb/usb_session_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeRoot extends RootShellService {}

class _FakeClient extends CoreClient {
  _FakeClient(super.root, this.value);

  CoreStatus value;

  @override
  Future<CoreStatus> getStatus() async => value;

  @override
  Future<CoreNetworkStatus> getNetworkStatus() async =>
      value.network ?? const CoreNetworkStatus.disabled();
}

class _FakeDeployment extends CoreDeploymentService {
  _FakeDeployment(super.root, super.client);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'instance change publishes reset before accepting new Core state',
    () async {
      SharedPreferences.setMockInitialValues({
        'hyperusb.core.instance_id': 'core-1',
      });
      final root = _FakeRoot();
      final initial = CoreStatus(
        instanceId: 'core-1',
        active: true,
        storageLuns: const ['/disk.img'],
        keyboard: true,
        serial: true,
        uvc: true,
        network: const CoreNetworkStatus(enabled: true, ifname: 'usb0'),
      );
      final client = _FakeClient(root, initial);
      final session = UsbSessionService(
        root,
        _FakeDeployment(root, client),
        client,
      );
      var cleanupCount = 0;
      final coordinator = UsbRuntimeCoordinator(
        client,
        session,
        restartCleanup: () async {
          cleanupCount++;
          return true;
        },
      );
      final snapshots = <UsbRuntimeSnapshot>[];
      final subscription = coordinator.snapshots.listen(snapshots.add);
      await coordinator.start(
        initialCore: initial,
        initialNetwork: initial.network,
      );

      client.value = CoreStatus(
        instanceId: 'core-2',
        active: false,
        storageLuns: const [],
        keyboard: false,
        serial: false,
        uvc: false,
        network: const CoreNetworkStatus.disabled(),
      );
      await coordinator.refresh();

      expect(cleanupCount, 1);
      expect(snapshots.any((snapshot) => snapshot.coreRestarted), isTrue);
      final reset = snapshots.firstWhere((snapshot) => snapshot.coreRestarted);
      expect(reset.core.active, isFalse);
      expect(reset.network.enabled, isFalse);
      expect(coordinator.current?.core.instanceId, 'core-2');
      expect(coordinator.current?.core.active, isFalse);
      expect(
        (await SharedPreferences.getInstance()).getString(
          'hyperusb.core.instance_id',
        ),
        'core-2',
      );

      coordinator.stop();
      await subscription.cancel();
    },
  );

  test('first Core adoption resets unowned persisted state', () async {
    SharedPreferences.setMockInitialValues({});
    final root = _FakeRoot();
    final initial = CoreStatus(
      instanceId: 'core-1',
      active: true,
      storageLuns: const ['/stale.img'],
      keyboard: true,
      serial: true,
      uvc: true,
      network: const CoreNetworkStatus(enabled: true, ifname: 'usb0'),
    );
    final client = _FakeClient(root, initial);
    final coordinator = UsbRuntimeCoordinator(
      client,
      UsbSessionService(root, _FakeDeployment(root, client), client),
      restartCleanup: () async {
        client.value = CoreStatus(
          instanceId: 'core-1',
          active: false,
          storageLuns: const [],
          keyboard: false,
          serial: false,
          uvc: false,
          network: const CoreNetworkStatus.disabled(),
        );
        return true;
      },
    );
    final snapshots = <UsbRuntimeSnapshot>[];
    final subscription = coordinator.snapshots.listen(snapshots.add);

    await coordinator.start(
      initialCore: initial,
      initialNetwork: initial.network,
    );

    expect(snapshots.first.coreRestarted, isTrue);
    expect(coordinator.current?.core.active, isFalse);
    expect(
      (await SharedPreferences.getInstance()).getString(
        'hyperusb.core.instance_id',
      ),
      'core-1',
    );

    coordinator.stop();
    await subscription.cancel();
  });
}
