import 'package:flutter_test/flutter_test.dart';
import 'package:hyperusb_ui/core/usb/application/ports/runtime_ports.dart';
import 'package:hyperusb_ui/core/usb/domain/usb_desired_state.dart';
import 'package:hyperusb_ui/core/usb/domain/usb_feature_config.dart';
import 'package:hyperusb_ui/core/usb/domain/usb_session_token.dart';
import 'package:hyperusb_ui/core/usb/domain/usb_system_state.dart';
import 'package:hyperusb_ui/core/usb/infrastructure/runtime/serial_runtime_adapter.dart';

void main() {
  test(
    'Serial adapter binds the Core endpoint to the current session token',
    () async {
      final driver = _Driver();
      final adapter = SerialRuntimeAdapter(driver);
      const token = UsbSessionToken(coreInstanceId: 'core-1', generation: 4);
      final desired = DesiredUsbState.initial(
        managerInstanceId: 'manager-1',
      ).copyWith(serial: const SerialDesiredConfig(mode: SerialMode.shell));

      final status = await adapter.startRequired(
        token: token,
        endpoints: const CoreEndpointSnapshot(serialEndpoint: '/dev/ttyGS3'),
        desired: desired,
        deadline: DateTime.now().add(const Duration(seconds: 1)),
      );

      expect(driver.mode, 'shell');
      expect(driver.endpoint, '/dev/ttyGS3');
      expect(status.sessionToken, token);
    },
  );
}

class _Driver implements SerialRuntimeDriver {
  String? mode;
  String? endpoint;

  @override
  Future<void> attach({
    required String mode,
    required String endpoint,
    required DateTime deadline,
  }) async {
    this.mode = mode;
    this.endpoint = endpoint;
  }

  @override
  Future<RuntimeStatus> probe(CoreGatewaySnapshotLike snapshot) async =>
      const RuntimeStatus();

  @override
  Future<void> stop({required DateTime deadline}) async {}
}
