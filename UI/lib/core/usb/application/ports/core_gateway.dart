import '../../domain/virtual_disk.dart';
import '../../domain/usb_desired_state.dart';
import '../../domain/usb_system_state.dart';

abstract interface class CoreGateway {
  Future<CoreGatewaySnapshot> apply(
    DesiredUsbState desired,
    List<VirtualDisk> disks, {
    required DateTime deadline,
  });

  /// Revalidates the declared target against Core's observed state. It is
  /// intentionally distinct from Apply so an unchanged Desired State can
  /// repair damaged endpoints instead of being treated as a no-op locally.
  Future<CoreGatewaySnapshot> reconcile(
    DesiredUsbState desired,
    List<VirtualDisk> disks, {
    required DateTime deadline,
  });

  Future<CoreGatewaySnapshot> restoreAndroidUsb(
    DesiredUsbState desired, {
    required DateTime deadline,
  });
}

/// Read-only fast status boundary. It is deliberately separate from
/// [CoreGateway] so tests and compatibility gateways do not accidentally turn
/// a status request into a configuration mutation.
abstract interface class CoreStatusGateway {
  Future<CoreGatewaySnapshot> status();
}

class CoreGatewaySnapshot {
  const CoreGatewaySnapshot({
    required this.connected,
    required this.active,
    required this.keyboard,
    required this.storageLuns,
    required this.serial,
    required this.ncm,
    required this.uvc,
    this.instanceId,
    this.generation,
    this.endpoints = const CoreEndpointSnapshot(),
  });

  final bool connected;
  final bool active;
  final bool keyboard;
  final List<String> storageLuns;
  final bool serial;
  final bool ncm;
  final bool uvc;
  final String? instanceId;
  final int? generation;
  final CoreEndpointSnapshot endpoints;

  ObservedUsbState toObserved() => ObservedUsbState(
    coreConnected: connected,
    corePhase: active ? 'active' : 'android',
    coreInstanceId: instanceId,
    generation: generation,
    androidUsbRestored: !active,
    gadgetPresent: active,
    udcBound: active,
    expectedFunctionsPresent: active,
    lastObservedAt: DateTime.now(),
    endpoints: endpoints,
  );
}
