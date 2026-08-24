import '../../domain/usb_desired_state.dart';

abstract interface class DesiredStateRepository {
  Future<DesiredUsbState> load();

  Future<void> save(DesiredUsbState state);
}
