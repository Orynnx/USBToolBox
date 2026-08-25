import 'dart:async';

import '../../domain/usb_desired_state.dart';
import '../../domain/usb_session_token.dart';
import '../../domain/usb_system_state.dart';

enum RuntimeKind { uvc, ncm, serial }

/// 契约工具：把首选超时截断到事务剩余时间；期限已过立即失败。
/// 驱动层发出的每个 root/平台调用都必须经过这里，防止事务在 Manager
/// 判定超时回滚之后仍在设备上继续产生副作用。
Duration boundedTimeout(Duration preferred, DateTime? deadline) {
  if (deadline == null) return preferred;
  final remaining = deadline.difference(DateTime.now());
  if (remaining <= Duration.zero) {
    throw TimeoutException('usb runtime deadline exceeded');
  }
  return remaining < preferred ? remaining : preferred;
}

/// 在多步等待循环的每轮迭代前检查期限。
void ensureDeadline(DateTime? deadline) {
  if (deadline != null && DateTime.now().isAfter(deadline)) {
    throw TimeoutException('usb runtime deadline exceeded');
  }
}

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
    required DateTime deadline,
  });

  Future<void> stop({required DateTime deadline});

  Future<RuntimeStatus> probe(CoreGatewaySnapshotLike snapshot);
}

abstract interface class SerialRuntimeDriver {
  Future<void> attach({
    required String mode,
    required String endpoint,
    required DateTime deadline,
  });

  Future<void> stop({required DateTime deadline});

  Future<RuntimeStatus> probe(CoreGatewaySnapshotLike snapshot);
}

abstract interface class UvcRuntimeDriver {
  Future<void> start({
    required String source,
    String? fileUri,
    required int rotation,
    required String socketPath,
    required String sessionToken,
    required DateTime deadline,
  });

  Future<void> stop({required DateTime deadline});

  Future<RuntimeStatus> probe(CoreGatewaySnapshotLike snapshot);
}

/// 旋转快速路径契约：只调整 Producer 像素变换，禁止触碰 USB 生命周期。
/// 只有支持原地旋转的 Adapter 才实现此接口。
abstract interface class UvcRotationController {
  Future<void> rotate({required int rotation, required DateTime deadline});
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
