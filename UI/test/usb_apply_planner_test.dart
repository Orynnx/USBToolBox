import 'package:flutter_test/flutter_test.dart';
import 'package:hyperusb_ui/core/usb/application/usb_apply_planner.dart';
import 'package:hyperusb_ui/core/usb/domain/usb_desired_state.dart';
import 'package:hyperusb_ui/core/usb/domain/usb_feature_config.dart';

void main() {
  const planner = UsbApplyPlanner();

  test('serial user to shell reconfigures only the runtime', () {
    final previous = DesiredUsbState.initial(
      managerInstanceId: 'manager-test',
    ).copyWith(serial: const SerialDesiredConfig(mode: SerialMode.user));
    final target = previous.copyWith(
      serial: const SerialDesiredConfig(mode: SerialMode.shell),
    );

    final plan = planner.plan(previous: previous, target: target);

    expect(plan.coreApplyRequired, isFalse);
    expect(plan.reenumerates, isFalse);
    expect(plan.serialModeChanged, isTrue);
  });

  test('NCM IP updates do not re-enumerate the USB function', () {
    final previous = DesiredUsbState.initial(
      managerInstanceId: 'manager-test',
    ).copyWith(ncm: const NcmDesiredConfig(enabled: true));
    final target = previous.copyWith(
      ncm: previous.ncm.copyWith(phoneIp: '192.168.43.129'),
    );

    final plan = planner.plan(previous: previous, target: target);

    expect(plan.coreApplyRequired, isFalse);
    expect(plan.ncmRuntimeChanged, isTrue);
  });

  test('UVC rotation-only change takes the fast path', () {
    final previous = DesiredUsbState.initial(
      managerInstanceId: 'manager-test',
    ).copyWith(uvc: const UvcDesiredConfig(enabled: true));
    final target = previous.copyWith(
      uvc: previous.uvc.copyWith(rotation: 90),
    );

    final plan = planner.plan(previous: previous, target: target);

    expect(plan.coreApplyRequired, isFalse);
    expect(plan.uvcRuntimeChanged, isFalse);
    expect(plan.uvcRotationChanged, isTrue);
  });

  test('UVC source change still restarts the runtime', () {
    final previous = DesiredUsbState.initial(
      managerInstanceId: 'manager-test',
    ).copyWith(
      uvc: const UvcDesiredConfig(enabled: true, rotation: 90),
    );
    final target = previous.copyWith(
      uvc: previous.uvc.copyWith(source: UvcSource.front),
    );

    final plan = planner.plan(previous: previous, target: target);

    expect(plan.coreApplyRequired, isFalse);
    expect(plan.uvcRuntimeChanged, isTrue);
    expect(plan.uvcRotationChanged, isFalse);
  });

  test('disk changes invalidate all endpoint lifetimes', () {
    final previous = DesiredUsbState.initial(managerInstanceId: 'manager-test');
    final target = previous.copyWith(
      storage: previous.storage.copyWith(enabledDiskIds: {'disk-a'}),
    );

    final plan = planner.plan(previous: previous, target: target);

    expect(plan.coreApplyRequired, isTrue);
    expect(plan.reenumerates, isTrue);
  });
}
