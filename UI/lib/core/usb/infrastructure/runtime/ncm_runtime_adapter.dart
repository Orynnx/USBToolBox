import '../../application/ports/runtime_ports.dart';
import '../../domain/usb_desired_state.dart';
import '../../domain/usb_session_token.dart';
import '../../domain/usb_system_state.dart';

/// Transaction-facing owner for NCM IP/DHCP/NAT sidecar lifecycle.
class NcmRuntimeAdapter implements RuntimeAdapter {
  NcmRuntimeAdapter(this._driver);

  final NcmRuntimeDriver _driver;

  @override
  RuntimeKind get kind => RuntimeKind.ncm;

  @override
  Future<RuntimeStatus> probe(CoreGatewaySnapshotLike snapshot) =>
      _driver.probe(snapshot);

  @override
  Future<void> stopInvalidated({
    UsbSessionToken? oldToken,
    required DateTime deadline,
  }) => _driver.stop(deadline: deadline);

  @override
  Future<RuntimeStatus> startRequired({
    required UsbSessionToken token,
    required CoreEndpointSnapshot endpoints,
    required DesiredUsbState desired,
    required DateTime deadline,
  }) async {
    final config = desired.ncm;
    if (!config.enabled) return const RuntimeStatus();
    final ifname = endpoints.ncmIfname;
    final deviceMac = config.deviceMac;
    final hostMac = config.hostMac;
    if (ifname == null || deviceMac == null || hostMac == null) {
      throw StateError('ncm_runtime_missing_core_endpoint_or_mac');
    }
    await _driver.start(
      ifname: ifname,
      deviceMac: deviceMac,
      hostMac: hostMac,
      phoneIp: config.phoneIp,
      computerIp: config.computerIp,
      dhcpEnabled: config.dhcpEnabled,
      useClash: config.egressMode.name == 'clash',
      owner: desired.managerInstanceId,
      sessionToken: '${token.coreInstanceId}:${token.generation}',
      deadline: deadline,
    );
    return RuntimeStatus(phase: RuntimePhase.ready, sessionToken: token);
  }
}
