import '../../domain/usb_desired_state.dart';
import '../../domain/usb_session_token.dart';
import '../../domain/usb_system_state.dart';

enum RuntimeKind { uvc, ncm, serial }

/// The narrow boundary between the transaction runner and Manager-owned
/// sidecars. Implementations own only their process, endpoint, or lease; they
/// must never write Desired State or invoke UsbOrchestrator.
abstract interface class RuntimeAdapter {
  RuntimeKind get kind;

  Future<RuntimeStatus> probe(CoreGatewaySnapshotLike snapshot);

  Future<void> stopInvalidated({
    UsbSessionToken? oldToken,
    required DateTime deadline,
  });

  Future<RuntimeStatus> startRequired({
    required UsbSessionToken token,
    required CoreEndpointSnapshot endpoints,
    required DesiredUsbState desired,
    required DateTime deadline,
  });
}

/// Root/network implementation supplied by platform infrastructure. Keeping
/// this port primitive prevents application orchestration from importing NCM
/// feature models or RootShellService.
abstract interface class NcmRuntimeDriver {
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
  });

  Future<void> stop();

  Future<RuntimeStatus> probe(CoreGatewaySnapshotLike snapshot);
}

abstract interface class SerialRuntimeDriver {
  Future<void> attach({required String mode, required String endpoint});

  Future<void> stop();

  Future<RuntimeStatus> probe(CoreGatewaySnapshotLike snapshot);
}

abstract interface class UvcRuntimeDriver {
  Future<void> start({
    required String source,
    String? fileUri,
    required int rotation,
    required String socketPath,
    required String sessionToken,
  });

  Future<void> stop();

  Future<RuntimeStatus> probe(CoreGatewaySnapshotLike snapshot);
}

/// Keeps the runtime port independent of Core transport types.
class CoreGatewaySnapshotLike {
  const CoreGatewaySnapshotLike({
    required this.active,
    required this.endpoints,
  });

  final bool active;
  final CoreEndpointSnapshot endpoints;
}
