import 'dart:developer' as developer;

import 'ports/runtime_ports.dart';
import '../domain/usb_desired_state.dart';
import '../domain/usb_session_token.dart';
import '../domain/usb_system_state.dart';

/// Coordinates sidecars around a Core transaction. It is intentionally
/// stateless: Desired State remains owned by UsbOrchestrator and each adapter
/// remains the sole owner of its own process/lease.
class ManagerRuntimeCoordinator {
  const ManagerRuntimeCoordinator(this._adapters);

  final List<RuntimeAdapter> _adapters;

  Future<void> stopInvalidated(
    UsbSessionToken? oldToken, {
    required DateTime deadline,
  }) async {
    await stopKinds(RuntimeKind.values.toSet(), oldToken, deadline: deadline);
  }

  Future<void> stopKinds(
    Set<RuntimeKind> kinds,
    UsbSessionToken? oldToken, {
    required DateTime deadline,
  }) async {
    for (final adapter in _adapters.where(
      (adapter) => kinds.contains(adapter.kind),
    )) {
      developer.log(
        'stopping ${adapter.kind.name} oldToken=$oldToken',
        name: 'HyperUSB.Runtime',
      );
      await adapter.stopInvalidated(oldToken: oldToken, deadline: deadline);
    }
  }

  Future<ManagerRuntimeState> startRequired({
    required UsbSessionToken token,
    required CoreEndpointSnapshot endpoints,
    required DesiredUsbState desired,
    required DateTime deadline,
  }) async {
    return startKinds(
      RuntimeKind.values.toSet(),
      token: token,
      endpoints: endpoints,
      desired: desired,
      deadline: deadline,
    );
  }

  Future<ManagerRuntimeState> startKinds(
    Set<RuntimeKind> kinds, {
    required UsbSessionToken token,
    required CoreEndpointSnapshot endpoints,
    required DesiredUsbState desired,
    required DateTime deadline,
    ManagerRuntimeState previous = const ManagerRuntimeState(),
  }) async {
    var uvc = previous.uvc;
    var ncm = previous.ncm;
    var serial = previous.serial;
    for (final adapter in _adapters.where(
      (adapter) => kinds.contains(adapter.kind),
    )) {
      developer.log(
        'starting ${adapter.kind.name} token=$token',
        name: 'HyperUSB.Runtime',
      );
      final status = await adapter.startRequired(
        token: token,
        endpoints: endpoints,
        desired: desired,
        deadline: deadline,
      );
      developer.log(
        'started ${adapter.kind.name} phase=${status.phase.name} '
        'error=${status.lastError ?? '-'}',
        name: 'HyperUSB.Runtime',
      );
      switch (adapter.kind) {
        case RuntimeKind.uvc:
          uvc = status;
        case RuntimeKind.ncm:
          ncm = status;
        case RuntimeKind.serial:
          serial = status;
      }
    }
    return ManagerRuntimeState(uvc: uvc, ncm: ncm, serial: serial);
  }

  Future<ManagerRuntimeState> probeAll(CoreGatewaySnapshotLike snapshot) async {
    var uvc = const RuntimeStatus();
    var ncm = const RuntimeStatus();
    var serial = const RuntimeStatus();
    for (final adapter in _adapters) {
      final status = await adapter.probe(snapshot);
      switch (adapter.kind) {
        case RuntimeKind.uvc:
          uvc = status;
        case RuntimeKind.ncm:
          ncm = status;
        case RuntimeKind.serial:
          serial = status;
      }
    }
    return ManagerRuntimeState(uvc: uvc, ncm: ncm, serial: serial);
  }

  Future<void> rollback({
    required UsbSessionToken? rollbackToken,
    required DateTime deadline,
  }) => stopInvalidated(rollbackToken, deadline: deadline);
}
