import 'package:flutter_test/flutter_test.dart';
import 'package:hyperusb_ui/core/usb/domain/usb_desired_state.dart';
import 'package:hyperusb_ui/core/usb/domain/usb_feature_config.dart';
import 'package:hyperusb_ui/core/usb/domain/usb_failure.dart';
import 'package:hyperusb_ui/core/usb/domain/usb_session_token.dart';
import 'package:hyperusb_ui/core/usb/domain/usb_system_state.dart';

void main() {
  const appliedToken = UsbSessionToken(coreInstanceId: 'core-1', generation: 5);
  final desired = DesiredUsbState.initial(
    managerInstanceId: 'manager-test',
  ).copyWith(
    ncm: const NcmDesiredConfig(enabled: true),
    storage: const StorageDesiredConfig(enabledDiskIds: {'disk-a'}),
  );

  UsbSystemHealth derive({
    bool coreActive = true,
    UsbSessionToken? observedCoreToken = appliedToken,
    ManagerRuntimeState runtimes = const ManagerRuntimeState(),
    List<String> storageLuns = const ['/disk.img'],
    UsbFailure? lastFailure,
  }) => deriveUsbSystemHealth(
    desired: desired,
    coreActive: coreActive,
    appliedToken: appliedToken,
    observedCoreToken: observedCoreToken,
    runtimes: runtimes,
    storageLuns: storageLuns,
    lastFailure: lastFailure,
  );

  test('tokenless probes stay ready while the Core session matches', () {
    // probe 结果不携带 token（驱动无法感知 token），此时只按 phase 判定。
    expect(
      derive(runtimes: const ManagerRuntimeState(ncm: RuntimeStatus(phase: RuntimePhase.ready))),
      UsbSystemHealth.ready,
    );
  });

  test('Core session mismatch forces degraded even with green probes', () {
    expect(
      derive(
        observedCoreToken: const UsbSessionToken(
          coreInstanceId: 'core-other',
          generation: 9,
        ),
        runtimes: const ManagerRuntimeState(ncm: RuntimeStatus(phase: RuntimePhase.ready)),
      ),
      UsbSystemHealth.degraded,
    );
  });

  test('desired-enabled sidecar that is not ready degrades health', () {
    expect(derive(), UsbSystemHealth.degraded, reason: 'NCM 已启用但 runtime 未就绪');
  });

  test('missing observed LUNs degrade an enabled-storage system', () {
    expect(
      derive(
        runtimes: const ManagerRuntimeState(),
        storageLuns: const [],
      ),
      UsbSystemHealth.degraded,
    );
  });

  test('lastFailure keeps health degraded until a success clears it', () {
    expect(
      derive(
        runtimes: const ManagerRuntimeState(ncm: RuntimeStatus(phase: RuntimePhase.ready)),
        lastFailure: const UsbFailure(code: 'apply_failed', stage: 'applyingCore', message: 'x'),
      ),
      UsbSystemHealth.degraded,
    );
  });

  test('inactive core or master-off short-circuits to degraded/suspended', () {
    expect(derive(coreActive: false), UsbSystemHealth.degraded);
    expect(
      deriveUsbSystemHealth(
        desired: desired.copyWith(masterEnabled: false),
        coreActive: true,
        appliedToken: null,
        observedCoreToken: null,
        runtimes: const ManagerRuntimeState(),
        storageLuns: const [],
      ),
      UsbSystemHealth.suspended,
    );
  });
}
