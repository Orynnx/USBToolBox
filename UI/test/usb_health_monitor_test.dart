import 'package:flutter_test/flutter_test.dart';
import 'package:hyperusb_ui/core/usb/application/manager_runtime_coordinator.dart';
import 'package:hyperusb_ui/core/usb/application/ports/core_gateway.dart';
import 'package:hyperusb_ui/core/usb/application/usb_health_monitor.dart';
import 'package:hyperusb_ui/core/usb/domain/usb_desired_state.dart';
import 'package:hyperusb_ui/core/usb/domain/usb_system_state.dart';

void main() {
  test(
    'health monitor coalesces reads and does not publish during mutation',
    () async {
      final core = _Core();
      var state = UsbSystemState.initial(
        DesiredUsbState.initial(managerInstanceId: 'manager-test'),
      );
      var publishes = 0;
      final monitor = UsbHealthMonitor(
        core: core,
        runtimes: const ManagerRuntimeCoordinator([]),
        read: () => state,
        publish: (_, _) => publishes++,
      );

      await Future.wait([monitor.refresh(), monitor.refresh()]);
      expect(core.calls, 1);
      expect(publishes, 1);

      state = UsbSystemState(
        desired: state.desired,
        observed: state.observed,
        runtimes: state.runtimes,
        health: state.health,
        mutationPhase: UsbMutationPhase.applyingCore,
      );
      await monitor.refresh();
      expect(core.calls, 1);
      expect(publishes, 1);
    },
  );
}

class _Core implements CoreStatusGateway {
  int calls = 0;

  @override
  Future<CoreGatewaySnapshot> status() async {
    calls++;
    return const CoreGatewaySnapshot(
      connected: true,
      active: true,
      keyboard: false,
      storageLuns: [],
      serial: false,
      ncm: false,
      uvc: false,
    );
  }
}
