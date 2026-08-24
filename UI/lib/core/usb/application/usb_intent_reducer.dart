import '../domain/usb_desired_state.dart';
import '../domain/usb_intent.dart';

/// Pure Desired State reducer. The orchestrator invokes it only after the
/// mutation queue has read the current persisted state.
class UsbIntentReducer {
  const UsbIntentReducer();

  DesiredUsbState reduce(DesiredUsbState current, UsbIntent intent) {
    switch (intent) {
      case SetMasterEnabled(:final enabled):
        return current.copyWith(masterEnabled: enabled);
      case SetKeyboardEnabled(:final enabled):
        return current.copyWith(
          keyboard: current.keyboard.copyWith(enabled: enabled),
        );
      case SetDiskEnabled(:final diskId, :final enabled):
        final diskIds = Set<String>.from(current.storage.enabledDiskIds);
        if (enabled) {
          diskIds.add(diskId);
        } else {
          diskIds.remove(diskId);
        }
        return current.copyWith(
          storage: current.storage.copyWith(enabledDiskIds: diskIds),
        );
      case ClearEnabledDisks():
        return current.copyWith(
          storage: current.storage.copyWith(enabledDiskIds: const {}),
        );
      case SetSerialMode(:final mode):
        return current.copyWith(serial: current.serial.copyWith(mode: mode));
      case SetNcmEnabled(:final enabled):
        return current.copyWith(ncm: current.ncm.copyWith(enabled: enabled));
      case UpdateNcmConfig(:final config):
        return current.copyWith(ncm: config);
      case SetUvcEnabled(:final enabled):
        return current.copyWith(uvc: current.uvc.copyWith(enabled: enabled));
      case SetUvcSource(:final source, :final fileUri):
        return current.copyWith(
          uvc: current.uvc.copyWith(source: source, fileUri: fileUri),
        );
      case SetUvcRotation(:final rotation):
        return current.copyWith(uvc: current.uvc.copyWith(rotation: rotation));
      case ReconcileUsb():
        return current;
    }
  }
}
