// ignore_for_file: prefer_initializing_formals

import 'dart:async';

import '../domain/usb_session_token.dart';
import '../domain/usb_system_state.dart';
import 'manager_runtime_coordinator.dart';
import 'ports/core_gateway.dart';
import 'ports/runtime_ports.dart';

/// The sole Manager poller. It coalesces slow probes and never mutates USB
/// state itself; configuration changes remain owned by UsbOrchestrator. The
/// one exception is the session-drift callback: the monitor only *detects*
/// that Observed no longer matches Applied and asks UsbOrchestrator (through
/// its mutation queue) to reconcile.
class UsbHealthMonitor {
  UsbHealthMonitor({
    required CoreStatusGateway core,
    required ManagerRuntimeCoordinator runtimes,
    required UsbSystemState Function() read,
    required void Function(CoreGatewaySnapshot, ManagerRuntimeState) publish,
    Future<void> Function()? onSessionDrift,
    this.driftRetry = const Duration(seconds: 30),
    this.interval = const Duration(seconds: 3),
  }) : _core = core,
       _runtimes = runtimes,
       _read = read,
       _publish = publish,
       _onSessionDrift = onSessionDrift;

  final CoreStatusGateway _core;
  final ManagerRuntimeCoordinator _runtimes;
  final UsbSystemState Function() _read;
  final void Function(CoreGatewaySnapshot, ManagerRuntimeState) _publish;
  final Future<void> Function()? _onSessionDrift;
  final Duration driftRetry;
  final Duration interval;
  Timer? _timer;
  Future<void>? _inFlight;
  String? _lastDriftKey;
  DateTime? _lastDriftAt;

  void start() {
    _timer ??= Timer.periodic(interval, (_) => refresh());
    unawaited(refresh());
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
  }

  Future<void> refresh() {
    final active = _inFlight;
    if (active != null) return active;
    final future = _refresh();
    _inFlight = future;
    return future.whenComplete(() => _inFlight = null);
  }

  Future<void> _refresh() async {
    final before = _read();
    if (before.mutationPhase != UsbMutationPhase.idle) return;
    try {
      final snapshot = await _core.status();
      final runtimes = await _runtimes.probeAll(
        CoreGatewaySnapshotLike(
          active: snapshot.active,
          endpoints: snapshot.endpoints,
        ),
      );
      if (_read().mutationPhase == UsbMutationPhase.idle) {
        _publish(snapshot, runtimes);
        await _reconcileSessionDrift(snapshot);
      }
    } catch (_) {
      // The next scheduled probe is the bounded recovery path. Mutations
      // retain their structured failure state instead of being overwritten.
    }
  }

  /// 契约自愈：Core 重启（instanceId 变化）或 UDC 解绑（generation 递增）后，
  /// Applied token 与 Observed 不再一致。此时不得继续展示 Ready，也不依赖
  /// 用户翻页来修复——按 key 去重并限流后触发一次 reconcile。
  Future<void> _reconcileSessionDrift(CoreGatewaySnapshot snapshot) async {
    final drift = _onSessionDrift;
    if (drift == null || !snapshot.connected) return;
    final now = _read();
    if (!now.desired.masterEnabled || now.mutationPhase != UsbMutationPhase.idle) {
      return;
    }
    final applied = now.applied?.sessionToken;
    final observed = snapshot.instanceId == null
        ? null
        : UsbSessionToken(
            coreInstanceId: snapshot.instanceId!,
            generation: snapshot.generation ?? 0,
          );
    if (applied != null && observed != null && applied == observed) {
      return;
    }
    final key = '${applied ?? 'none'}=>${observed ?? 'none'}';
    final lastAt = _lastDriftAt;
    if (_lastDriftKey == key &&
        lastAt != null &&
        DateTime.now().difference(lastAt) < driftRetry) {
      return;
    }
    _lastDriftKey = key;
    _lastDriftAt = DateTime.now();
    await drift();
  }
}
