import 'package:flutter_test/flutter_test.dart';
import 'package:hyperusb_ui/core/usb/application/manager_runtime_coordinator.dart';
import 'package:hyperusb_ui/core/usb/application/ports/core_gateway.dart';
import 'package:hyperusb_ui/core/usb/application/usb_health_monitor.dart';
import 'package:hyperusb_ui/core/usb/domain/usb_desired_state.dart';
import 'package:hyperusb_ui/core/usb/domain/usb_session_token.dart';
import 'package:hyperusb_ui/core/usb/domain/usb_system_state.dart';

void main() {
  test(
    'health monitor coalesces reads and does not publish during mutation',
    () async {
      final core = _Core();
      var state = UsbSystemState.initial(
        DesiredUsbState.initial(managerInstanceId: 'manager-test'),
      );
      var publishes = 0;
      final monitor = UsbHealthMonitor(
        core: core,
        runtimes: const ManagerRuntimeCoordinator([]),
        read: () => state,
        publish: (_, _) => publishes++,
      );

      await Future.wait([monitor.refresh(), monitor.refresh()]);
      expect(core.calls, 1);
      expect(publishes, 1);

      state = UsbSystemState(
        desired: state.desired,
        observed: state.observed,
        runtimes: state.runtimes,
        health: state.health,
        mutationPhase: UsbMutationPhase.applyingCore,
      );
      await monitor.refresh();
      expect(core.calls, 1);
      expect(publishes, 1);
    },
  );

  test('session drift triggers reconcile once per token pair', () async {
    const staleToken = UsbSessionToken(coreInstanceId: 'core-old', generation: 4);
    final core = _Core(instanceId: 'core-new', generation: 7);
    var state = _stateWithApplied(staleToken);
    var drifts = 0;
    final monitor = UsbHealthMonitor(
      core: core,
      runtimes: const ManagerRuntimeCoordinator([]),
      read: () => state,
      publish: (_, _) {},
      onSessionDrift: () async => drifts++,
      driftRetry: const Duration(minutes: 10),
    );

    await Future.wait([monitor.refresh(), monitor.refresh()]);
    expect(drifts, 1, reason: '并发刷新必须合并为一次 drift 触发');

    // reconcile 成功后 token 对齐，不再触发。
    state = _stateWithApplied(
      const UsbSessionToken(coreInstanceId: 'core-new', generation: 7),
    );
    await monitor.refresh();
    expect(drifts, 1);
  });

  test('session drift is suppressed while a mutation is active', () async {
    const staleToken = UsbSessionToken(coreInstanceId: 'core-old', generation: 4);
    final core = _Core(instanceId: 'core-new', generation: 7);
    var state = _stateWithApplied(
      staleToken,
      mutationPhase: UsbMutationPhase.applyingCore,
    );
    var drifts = 0;
    final monitor = UsbHealthMonitor(
      core: core,
      runtimes: const ManagerRuntimeCoordinator([]),
      read: () => state,
      publish: (_, _) {},
      onSessionDrift: () async => drifts++,
    );

    await monitor.refresh();
    expect(drifts, 0);
    expect(core.calls, 0);
  });

  test('master disabled never triggers session drift reconciliation', () async {
    final core = _Core(instanceId: 'core-new', generation: 7);
    var state = _stateWithApplied(null).copyWithMasterDisabled();
    var drifts = 0;
    final monitor = UsbHealthMonitor(
      core: core,
      runtimes: const ManagerRuntimeCoordinator([]),
      read: () => state,
      publish: (_, _) {},
      onSessionDrift: () async => drifts++,
      driftRetry: Duration.zero,
    );

    await monitor.refresh();
    expect(drifts, 0);
  });
}

UsbSystemState _stateWithApplied(
  UsbSessionToken? token, {
  UsbMutationPhase mutationPhase = UsbMutationPhase.idle,
}) {
  final desired = DesiredUsbState.initial(managerInstanceId: 'manager-test');
  return UsbSystemState(
    desired: desired,
    applied: token == null
        ? null
        : AppliedUsbState(
            coreInstanceId: token.coreInstanceId,
            revision: 1,
            sessionToken: token,
            target: const CoreTargetConfig(
              keyboardEnabled: false,
              enabledDiskIds: {},
              serialEnabled: false,
              ncmEnabled: false,
              uvcEnabled: false,
            ),
            endpoints: const CoreEndpointSnapshot(),
            reenumerated: false,
          ),
    observed: ObservedUsbState.unavailable(),
    runtimes: const ManagerRuntimeState(),
    health: UsbSystemHealth.degraded,
    mutationPhase: mutationPhase,
  );
}

extension _MasterOff on UsbSystemState {
  UsbSystemState copyWithMasterDisabled() => UsbSystemState(
    desired: desired.copyWith(masterEnabled: false),
    applied: applied,
    observed: observed,
    runtimes: runtimes,
    health: health,
    mutationPhase: mutationPhase,
  );
}

class _Core implements CoreStatusGateway {
  _Core({this.instanceId, this.generation});

  final String? instanceId;
  final int? generation;
  int calls = 0;

  @override
  Future<CoreGatewaySnapshot> status() async {
    calls++;
    return CoreGatewaySnapshot(
      connected: true,
      active: true,
      keyboard: false,
      storageLuns: const [],
      serial: false,
      ncm: false,
      uvc: false,
      instanceId: instanceId,
      generation: generation,
    );
  }
}
