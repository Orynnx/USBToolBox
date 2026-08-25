import 'dart:async';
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

  /// 契约：事务共享一个从入队开始计算的 deadline。Coordinator 是 Runtime
  /// 侧的唯一执行点，因此在这里统一强制剩余时间，防止单个旁路脚本把整个
  /// 事务拖过期限后仍在后台改动系统。
  Duration _remaining(DateTime deadline) {
    final remaining = deadline.difference(DateTime.now());
    if (remaining <= Duration.zero) {
      throw TimeoutException('usb runtime deadline exceeded');
    }
    return remaining;
  }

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
      await adapter
          .stopInvalidated(oldToken: oldToken, deadline: deadline)
          .timeout(_remaining(deadline));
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
      final status = await adapter
          .startRequired(
            token: token,
            endpoints: endpoints,
            desired: desired,
            deadline: deadline,
          )
          .timeout(_remaining(deadline));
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

  /// 旋转快速路径：仅在目标 UVC Adapter 支持原地旋转时生效；不支持时静默
  /// 跳过（旋转值会在下一次 Runtime 重启时随 start 参数生效）。
  Future<void> rotateUvc(int rotation, {required DateTime deadline}) async {
    for (final adapter in _adapters) {
      if (adapter.kind != RuntimeKind.uvc) continue;
      if (adapter is! UvcRotationController) return;
      final controller = adapter as UvcRotationController;
      await controller
          .rotate(rotation: rotation, deadline: deadline)
          .timeout(_remaining(deadline));
      return;
    }
  }

  Future<void> rollback({
    required UsbSessionToken? rollbackToken,
    required DateTime deadline,
  }) => stopInvalidated(rollbackToken, deadline: deadline);
}
