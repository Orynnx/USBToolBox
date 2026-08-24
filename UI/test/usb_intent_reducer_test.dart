import 'package:flutter_test/flutter_test.dart';
import 'package:hyperusb_ui/core/usb/application/usb_intent_reducer.dart';
import 'package:hyperusb_ui/core/usb/domain/usb_desired_state.dart';
import 'package:hyperusb_ui/core/usb/domain/usb_feature_config.dart';
import 'package:hyperusb_ui/core/usb/domain/usb_intent.dart';

void main() {
  const reducer = UsbIntentReducer();

  test(
    'disk and keyboard intents preserve each other from the latest state',
    () {
      final initial = DesiredUsbState.initial(
        managerInstanceId: 'manager-test',
      );
      final afterDisk = reducer.reduce(
        initial,
        const SetDiskEnabled(diskId: 'disk-a', enabled: true),
      );
      final afterKeyboard = reducer.reduce(
        afterDisk,
        const SetKeyboardEnabled(true),
      );

      expect(afterKeyboard.storage.enabledDiskIds, {'disk-a'});
      expect(afterKeyboard.keyboard.enabled, isTrue);
      expect(afterKeyboard.revision, initial.revision);
    },
  );

  test(
    'runtime-only configuration intent does not change unrelated desired state',
    () {
      final initial = DesiredUsbState.initial(
        managerInstanceId: 'manager-test',
      );
      final result = reducer.reduce(
        initial,
        const SetSerialMode(SerialMode.shell),
      );

      expect(result.serial.mode, SerialMode.shell);
      expect(result.keyboard.enabled, isFalse);
      expect(result.storage.enabledDiskIds, isEmpty);
      expect(result.ncm.enabled, isFalse);
    },
  );

  test('reconcile intent is a pure no-op', () {
    final initial = DesiredUsbState.initial(managerInstanceId: 'manager-test');
    expect(
      identical(reducer.reduce(initial, const ReconcileUsb()), initial),
      isTrue,
    );
  });

  test('clear disks removes only storage selections', () {
    final initial = DesiredUsbState.initial(managerInstanceId: 'manager-test')
        .copyWith(
          keyboard: const KeyboardDesiredConfig(enabled: true),
          storage: const StorageDesiredConfig(enabledDiskIds: {'disk-a'}),
        );

    final result = reducer.reduce(initial, const ClearEnabledDisks());

    expect(result.storage.enabledDiskIds, isEmpty);
    expect(result.keyboard.enabled, isTrue);
  });
}
