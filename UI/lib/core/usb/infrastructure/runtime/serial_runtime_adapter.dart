import '../../application/ports/runtime_ports.dart';
import '../../domain/usb_desired_state.dart';
import '../../domain/usb_feature_config.dart';
import '../../domain/usb_session_token.dart';
import '../../domain/usb_system_state.dart';

class SerialRuntimeAdapter implements RuntimeAdapter {
  SerialRuntimeAdapter(this._driver);

  final SerialRuntimeDriver _driver;

  @override
  RuntimeKind get kind => RuntimeKind.serial;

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
    final mode = desired.serial.mode;
    if (mode == SerialMode.off) {
      return const RuntimeStatus();
    }
    final endpoint = endpoints.serialEndpoint;
    if (endpoint == null) {
      throw StateError('serial_runtime_missing_core_endpoint');
    }
    await _driver.attach(mode: mode.name, endpoint: endpoint, deadline: deadline);
    return RuntimeStatus(phase: RuntimePhase.ready, sessionToken: token);
  }
}
