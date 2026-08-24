import 'package:flutter_test/flutter_test.dart';
import 'package:hyperusb_ui/core/usb/application/manager_runtime_coordinator.dart';
import 'package:hyperusb_ui/core/usb/application/ports/runtime_ports.dart';
import 'package:hyperusb_ui/core/usb/domain/usb_desired_state.dart';
import 'package:hyperusb_ui/core/usb/domain/usb_session_token.dart';
import 'package:hyperusb_ui/core/usb/domain/usb_system_state.dart';

void main() {
  test(
    'coordinates each adapter without giving it Desired State ownership',
    () async {
      final ncm = _Adapter(RuntimeKind.ncm);
      final serial = _Adapter(RuntimeKind.serial);
      final coordinator = ManagerRuntimeCoordinator([ncm, serial]);
      const oldToken = UsbSessionToken(coreInstanceId: 'core-1', generation: 1);
      const token = UsbSessionToken(coreInstanceId: 'core-1', generation: 2);
      final desired = DesiredUsbState.initial(managerInstanceId: 'manager-1');

      await coordinator.stopInvalidated(
        oldToken,
        deadline: DateTime.now().add(const Duration(seconds: 1)),
      );
      final runtimes = await coordinator.startRequired(
        token: token,
        endpoints: const CoreEndpointSnapshot(
          ncmIfname: 'usb0',
          serialEndpoint: '/dev/ttyGS0',
        ),
        desired: desired,
        deadline: DateTime.now().add(const Duration(seconds: 1)),
      );

      expect(ncm.stoppedToken, oldToken);
      expect(serial.stoppedToken, oldToken);
      expect(ncm.startedToken, token);
      expect(serial.startedToken, token);
      expect(runtimes.ncm.phase, RuntimePhase.ready);
      expect(runtimes.serial.phase, RuntimePhase.ready);
      expect(runtimes.uvc.phase, RuntimePhase.stopped);
    },
  );
}

class _Adapter implements RuntimeAdapter {
  _Adapter(this.kind);

  @override
  final RuntimeKind kind;
  UsbSessionToken? stoppedToken;
  UsbSessionToken? startedToken;

  @override
  Future<RuntimeStatus> probe(CoreGatewaySnapshotLike snapshot) async =>
      const RuntimeStatus();

  @override
  Future<void> stopInvalidated({
    UsbSessionToken? oldToken,
    required DateTime deadline,
  }) async {
    stoppedToken = oldToken;
  }

  @override
  Future<RuntimeStatus> startRequired({
    required UsbSessionToken token,
    required CoreEndpointSnapshot endpoints,
    required DesiredUsbState desired,
    required DateTime deadline,
  }) async {
    startedToken = token;
    return RuntimeStatus(phase: RuntimePhase.ready, sessionToken: token);
  }
}
