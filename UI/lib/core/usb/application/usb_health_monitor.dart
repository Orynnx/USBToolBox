// ignore_for_file: prefer_initializing_formals

import 'dart:async';

import '../domain/usb_system_state.dart';
import 'manager_runtime_coordinator.dart';
import 'ports/core_gateway.dart';
import 'ports/runtime_ports.dart';

/// The sole Manager poller. It coalesces slow probes and never queues or runs
/// a Core mutation; configuration changes remain owned by UsbOrchestrator.
class UsbHealthMonitor {
  UsbHealthMonitor({
    required CoreStatusGateway core,
    required ManagerRuntimeCoordinator runtimes,
    required UsbSystemState Function() read,
    required void Function(CoreGatewaySnapshot, ManagerRuntimeState) publish,
    this.interval = const Duration(seconds: 3),
  }) : _core = core,
       _runtimes = runtimes,
       _read = read,
       _publish = publish;

  final CoreStatusGateway _core;
  final ManagerRuntimeCoordinator _runtimes;
  final UsbSystemState Function() _read;
  final void Function(CoreGatewaySnapshot, ManagerRuntimeState) _publish;
  final Duration interval;
  Timer? _timer;
  Future<void>? _inFlight;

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
      }
    } catch (_) {
      // The next scheduled probe is the bounded recovery path. Mutations
      // retain their structured failure state instead of being overwritten.
    }
  }
}
