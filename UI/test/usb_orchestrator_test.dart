import 'package:flutter_test/flutter_test.dart';
import 'package:hyperusb_ui/core/usb/application/ports/core_gateway.dart';
import 'package:hyperusb_ui/core/usb/application/ports/desired_state_repository.dart';
import 'package:hyperusb_ui/core/usb/application/usb_apply_planner.dart';
import 'package:hyperusb_ui/core/usb/application/usb_intent_reducer.dart';
import 'package:hyperusb_ui/core/usb/application/usb_orchestrator.dart';
import 'package:hyperusb_ui/core/usb/domain/usb_desired_state.dart';
import 'package:hyperusb_ui/core/usb/domain/usb_feature_config.dart';
import 'package:hyperusb_ui/core/usb/domain/usb_intent.dart';
import 'package:hyperusb_ui/core/usb/domain/usb_system_state.dart';
import 'package:hyperusb_ui/core/usb/domain/virtual_disk.dart';

void main() {
  test(
    'queued intents reduce from the latest persisted Desired State',
    () async {
      final repository = _Repository(
        DesiredUsbState.initial(managerInstanceId: 'manager-test'),
      );
      final core = _Core();
      final orchestrator = UsbOrchestrator(
        repository: repository,
        loadDisks: () async => const [],
        coreGateway: core,
      );
      await orchestrator.initialize();

      await Future.wait([
        orchestrator.dispatch(
          const SetDiskEnabled(diskId: 'disk-a', enabled: true),
        ),
        orchestrator.dispatch(const SetKeyboardEnabled(true)),
      ]);

      expect(orchestrator.current.desired.storage.enabledDiskIds, {'disk-a'});
      expect(orchestrator.current.desired.keyboard.enabled, isTrue);
      expect(orchestrator.current.desired.revision, 2);
    },
  );

  test(
    'master off preserves feature Desired State and restores Android USB',
    () async {
      final desired = DesiredUsbState.initial(managerInstanceId: 'manager-test')
          .copyWith(
            revision: 1,
            keyboard: const KeyboardDesiredConfig(enabled: true),
            storage: const StorageDesiredConfig(enabledDiskIds: {'disk-a'}),
          );
      final repository = _Repository(desired);
      final core = _Core();
      final orchestrator = UsbOrchestrator(
        repository: repository,
        loadDisks: () async => const [],
        coreGateway: core,
      );
      await orchestrator.initialize();

      final state = await orchestrator.dispatch(const SetMasterEnabled(false));

      expect(core.restoreCalls, 1);
      expect(state.health, UsbSystemHealth.suspended);
      expect(state.desired.keyboard.enabled, isTrue);
      expect(state.desired.storage.enabledDiskIds, {'disk-a'});
    },
  );

  test(
    'apply failure retains Desired State and reports degraded after rollback',
    () async {
      final repository = _Repository(
        DesiredUsbState.initial(managerInstanceId: 'manager-test'),
      );
      final core = _Core(failFirstApply: true);
      final orchestrator = UsbOrchestrator(
        repository: repository,
        loadDisks: () async => const [],
        coreGateway: core,
      );
      await orchestrator.initialize();

      final state = await orchestrator.dispatch(const SetKeyboardEnabled(true));

      expect(state.desired.keyboard.enabled, isTrue);
      expect((await repository.load()).keyboard.enabled, isTrue);
      expect(state.health, UsbSystemHealth.degraded);
      expect(
        core.applyCalls,
        2,
        reason: 'the second call restores the previous target',
      );
    },
  );

  test(
    'reconcile preserves revision and uses the Core reconcile path',
    () async {
      final repository = _Repository(
        DesiredUsbState.initial(
          managerInstanceId: 'manager-test',
        ).copyWith(revision: 7),
      );
      final core = _Core();
      final orchestrator = UsbOrchestrator(
        repository: repository,
        loadDisks: () async => const [],
        coreGateway: core,
      );
      await orchestrator.initialize();

      final state = await orchestrator.dispatch(const ReconcileUsb());

      expect(core.reconcileCalls, 1);
      expect(core.applyCalls, 0);
      expect(state.desired.revision, 7);
    },
  );

  test(
    'NCM runtime configuration does not apply Core or re-enumerate',
    () async {
      final repository = _Repository(
        DesiredUsbState.initial(managerInstanceId: 'manager-test'),
      );
      final core = _Core();
      final orchestrator = UsbOrchestrator(
        repository: repository,
        loadDisks: () async => const [],
        coreGateway: core,
      );
      await orchestrator.initialize();

      await orchestrator.dispatch(const SetNcmEnabled(true));
      final before = orchestrator.current.desired;
      final target = const UsbIntentReducer().reduce(
        before,
        const UpdateNcmConfig(
          NcmDesiredConfig(enabled: true, phoneIp: '192.168.42.130'),
        ),
      );
      expect(
        const UsbApplyPlanner()
            .plan(previous: before, target: target)
            .coreApplyRequired,
        isFalse,
      );
      final state = await orchestrator.dispatch(
        const UpdateNcmConfig(
          NcmDesiredConfig(enabled: true, phoneIp: '192.168.42.130'),
        ),
      );

      expect(state.health, UsbSystemHealth.ready);
      expect(core.applyCalls, 1);
      expect(state.applied?.reenumerated, isFalse);
      expect(state.desired.ncm.phoneIp, '192.168.42.130');
    },
  );
}

class _Repository implements DesiredStateRepository {
  _Repository(this._state);
  DesiredUsbState _state;

  @override
  Future<DesiredUsbState> load() async => _state;

  @override
  Future<void> save(DesiredUsbState state) async {
    _state = state;
  }
}

class _Core implements CoreGateway {
  _Core({this.failFirstApply = false});
  final bool failFirstApply;
  int applyCalls = 0;
  int reconcileCalls = 0;
  int restoreCalls = 0;

  @override
  Future<CoreGatewaySnapshot> apply(
    DesiredUsbState desired,
    List<VirtualDisk> disks, {
    required DateTime deadline,
  }) async {
    applyCalls++;
    if (failFirstApply && applyCalls == 1) throw StateError('apply failed');
    return CoreGatewaySnapshot(
      connected: true,
      active: true,
      keyboard: desired.keyboard.enabled,
      storageLuns: const [],
      serial: desired.serial.enabled,
      ncm: desired.ncm.enabled,
      uvc: desired.uvc.enabled,
      instanceId: 'core-test',
    );
  }

  @override
  Future<CoreGatewaySnapshot> restoreAndroidUsb(
    DesiredUsbState desired, {
    required DateTime deadline,
  }) async {
    restoreCalls++;
    return const CoreGatewaySnapshot(
      connected: true,
      active: false,
      keyboard: false,
      storageLuns: [],
      serial: false,
      ncm: false,
      uvc: false,
      instanceId: 'core-test',
    );
  }

  @override
  Future<CoreGatewaySnapshot> reconcile(
    DesiredUsbState desired,
    List<VirtualDisk> disks, {
    required DateTime deadline,
  }) async {
    reconcileCalls++;
    return CoreGatewaySnapshot(
      connected: true,
      active: true,
      keyboard: desired.keyboard.enabled,
      storageLuns: const [],
      serial: desired.serial.enabled,
      ncm: desired.ncm.enabled,
      uvc: desired.uvc.enabled,
      instanceId: 'core-test',
    );
  }
}
