import '../domain/usb_desired_state.dart';

/// Pure diff planner. It describes ownership boundaries; the transaction
/// runner later decides when and how to execute each action.
class UsbApplyPlanner {
  const UsbApplyPlanner();

  UsbApplyPlan plan({
    required DesiredUsbState previous,
    required DesiredUsbState target,
  }) {
    final masterChanged = previous.masterEnabled != target.masterEnabled;
    final storageChanged = !_sameSet(
      previous.storage.enabledDiskIds,
      target.storage.enabledDiskIds,
    );
    final keyboardChanged =
        previous.keyboard.enabled != target.keyboard.enabled;
    final serialFunctionChanged =
        previous.serial.enabled != target.serial.enabled;
    final ncmFunctionChanged =
        previous.ncm.enabled != target.ncm.enabled ||
        previous.ncm.deviceMac != target.ncm.deviceMac ||
        previous.ncm.hostMac != target.ncm.hostMac;
    final uvcFunctionChanged =
        previous.uvc.enabled != target.uvc.enabled ||
        previous.uvc.outputProfileId != target.uvc.outputProfileId;
    final identityChanged =
        previous.identity.manufacturer != target.identity.manufacturer ||
        previous.identity.product != target.identity.product ||
        previous.identity.serialNumber != target.identity.serialNumber;
    final coreApplyRequired =
        masterChanged ||
        storageChanged ||
        keyboardChanged ||
        serialFunctionChanged ||
        ncmFunctionChanged ||
        uvcFunctionChanged ||
        identityChanged;

    return UsbApplyPlan(
      coreApplyRequired: coreApplyRequired,
      reenumerates: coreApplyRequired,
      serialModeChanged: previous.serial.mode != target.serial.mode,
      ncmRuntimeChanged:
          ncmFunctionChanged ||
          previous.ncm.phoneIp != target.ncm.phoneIp ||
          previous.ncm.computerIp != target.ncm.computerIp ||
          previous.ncm.dhcpEnabled != target.ncm.dhcpEnabled ||
          previous.ncm.egressMode != target.ncm.egressMode,
      // 旋转只改变 Producer 的像素变换；单独的旋转变化走快速路径，
      // 不得触发停止/重启生产者或任何 USB 生命周期边界。
      uvcRuntimeChanged:
          uvcFunctionChanged ||
          previous.uvc.source != target.uvc.source ||
          previous.uvc.fileUri != target.uvc.fileUri,
      uvcRotationChanged: previous.uvc.rotation != target.uvc.rotation,
    );
  }

  bool _sameSet(Set<String> left, Set<String> right) =>
      left.length == right.length && left.containsAll(right);
}

class UsbApplyPlan {
  const UsbApplyPlan({
    required this.coreApplyRequired,
    required this.reenumerates,
    required this.serialModeChanged,
    required this.ncmRuntimeChanged,
    required this.uvcRuntimeChanged,
    required this.uvcRotationChanged,
  });

  final bool coreApplyRequired;
  final bool reenumerates;
  final bool serialModeChanged;
  final bool ncmRuntimeChanged;
  final bool uvcRuntimeChanged;
  final bool uvcRotationChanged;
}
