import 'package:flutter_test/flutter_test.dart';
import 'package:hyperusb_ui/core/usb/domain/usb_desired_state.dart';
import 'package:hyperusb_ui/core/usb/domain/usb_feature_config.dart';
import 'package:hyperusb_ui/core/usb/infrastructure/core/v2_core_gateway.dart';
import 'package:hyperusb_ui/core/usb/domain/virtual_disk.dart';

void main() {
  test('v2 snapshot is derived only from Desired State and disk catalog', () {
    final desired = DesiredUsbState.initial(managerInstanceId: 'manager-123')
        .copyWith(
          keyboard: const KeyboardDesiredConfig(enabled: true),
          storage: const StorageDesiredConfig(enabledDiskIds: {'disk-a'}),
          ncm: const NcmDesiredConfig(enabled: true),
        );
    final config = buildV2CoreConfig(desired, [_disk('disk-a')]);

    expect((config['keyboard'] as Map)['boot'], isTrue);
    expect((config['device'] as Map)['serialNumber'], 'HU-manager123');
    expect((config['storage'] as Map)['luns'], hasLength(1));
    expect((config['ncm'] as Map)['enabled'], isTrue);
  });

  test('v2 snapshot rejects a Desired disk not present in catalog', () {
    final desired = DesiredUsbState.initial(managerInstanceId: 'manager-123')
        .copyWith(
          storage: const StorageDesiredConfig(enabledDiskIds: {'missing'}),
        );

    expect(() => buildV2CoreConfig(desired, const []), throwsStateError);
  });
}

VirtualDisk _disk(String id) => VirtualDisk(
  id: id,
  name: id,
  imagePath: '/data/local/tmp/$id.img',
  type: VirtualDiskType.disk,
  readOnly: false,
  removable: true,
  enableFua: false,
  ownership: DiskBackingOwnership.linked,
  sizeBytes: 1024,
);
