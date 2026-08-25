import '../../application/ports/runtime_ports.dart';
import '../../domain/usb_desired_state.dart';
import '../../domain/usb_session_token.dart';
import '../../domain/usb_system_state.dart';

class UvcRuntimeAdapter implements RuntimeAdapter, UvcRotationController {
  UvcRuntimeAdapter(this._driver);
  final UvcRuntimeDriver _driver;

  @override
  RuntimeKind get kind => RuntimeKind.uvc;
  @override
  Future<RuntimeStatus> probe(CoreGatewaySnapshotLike snapshot) =>
      _driver.probe(snapshot);
  @override
  Future<void> stopInvalidated({
    UsbSessionToken? oldToken,
    required DateTime deadline,
  }) => _driver.stop(deadline: deadline);

  @override
  Future<void> rotate({required int rotation, required DateTime deadline}) async {
    final controller = _driver;
    if (controller is! UvcRotationController) return;
    await (controller as UvcRotationController).rotate(
      rotation: rotation,
      deadline: deadline,
    );
  }

  @override
  Future<RuntimeStatus> startRequired({
    required UsbSessionToken token,
    required CoreEndpointSnapshot endpoints,
    required DesiredUsbState desired,
    required DateTime deadline,
  }) async {
    final config = desired.uvc;
    if (!config.enabled) return const RuntimeStatus();
    final socketPath = endpoints.uvcSocketPath;
    if (socketPath == null || socketPath.isEmpty) {
      throw StateError('uvc_runtime_missing_core_socket');
    }
    await _driver.start(
      source: config.source.name,
      fileUri: config.fileUri,
      rotation: config.rotation,
      socketPath: socketPath,
      sessionToken: '${token.coreInstanceId}:${token.generation}',
      deadline: deadline,
    );
    return RuntimeStatus(phase: RuntimePhase.ready, sessionToken: token);
  }
}
