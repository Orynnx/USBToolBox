import '../../domain/virtual_disk.dart';

abstract interface class DiskRegistry {
  Future<List<VirtualDisk>> load();
  Future<void> save(List<VirtualDisk> disks);
}
