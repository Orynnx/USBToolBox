import 'package:flutter_test/flutter_test.dart';
import 'package:hyperusb_ui/core/usb/application/ports/runtime_ports.dart';
import 'package:hyperusb_ui/core/usb/domain/usb_desired_state.dart';
import 'package:hyperusb_ui/core/usb/domain/usb_feature_config.dart';
import 'package:hyperusb_ui/core/usb/domain/usb_session_token.dart';
import 'package:hyperusb_ui/core/usb/domain/usb_system_state.dart';
import 'package:hyperusb_ui/core/usb/infrastructure/runtime/ncm_runtime_adapter.dart';

void main() {
  test(
    'NCM adapter starts only from Core endpoint and Desired configuration',
    () async {
      final driver = _Driver();
      final adapter = NcmRuntimeAdapter(driver);
      const token = UsbSessionToken(coreInstanceId: 'core-1', generation: 3);
      final desired = DesiredUsbState.initial(managerInstanceId: 'manager-1')
          .copyWith(
            ncm: const NcmDesiredConfig(
              enabled: true,
              deviceMac: '02:11:22:33:44:55',
              hostMac: '02:11:22:33:44:66',
              phoneIp: '192.168.42.129',
              computerIp: '192.168.42.2',
            ),
          );

      final status = await adapter.startRequired(
        token: token,
        endpoints: const CoreEndpointSnapshot(ncmIfname: 'rndis7'),
        desired: desired,
        deadline: DateTime.now().add(const Duration(seconds: 1)),
      );

      expect(driver.ifname, 'rndis7');
      expect(driver.sessionToken, 'core-1:3');
      expect(status.sessionToken, token);
      expect(status.phase, RuntimePhase.ready);
    },
  );
}

class _Driver implements NcmRuntimeDriver {
  String? ifname;
  String? sessionToken;

  @override
  Future<RuntimeStatus> probe(CoreGatewaySnapshotLike snapshot) async =>
      const RuntimeStatus();

  @override
  Future<void> start({
    required String ifname,
    required String deviceMac,
    required String hostMac,
    required String phoneIp,
    required String computerIp,
    required bool dhcpEnabled,
    required bool useClash,
    required String owner,
    required String sessionToken,
    required DateTime deadline,
  }) async {
    this.ifname = ifname;
    this.sessionToken = sessionToken;
  }

  @override
  Future<void> stop({required DateTime deadline}) async {}
}
