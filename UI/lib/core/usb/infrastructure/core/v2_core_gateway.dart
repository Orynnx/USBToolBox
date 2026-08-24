import 'dart:async';
import 'dart:convert';

import '../../domain/virtual_disk.dart';
import '../../../daemon/core_client.dart';
import '../../../daemon/core_deployment_service.dart';
import '../../../daemon/root_shell_service.dart';
import '../../application/ports/core_gateway.dart';
import '../../domain/usb_desired_state.dart';
import '../../domain/usb_system_state.dart';

/// Manager 对 Core v2 的唯一配置入口。
///
/// 每次操作写入专属的只读快照文件，再以相同 requestId 发送 apply；因此
/// Socket 响应丢失时可重试而不会把同一 USB 生命周期边界执行两次。
class V2CoreGateway implements CoreGateway, CoreStatusGateway {
  V2CoreGateway(this._root, this._deployment, this._client);

  final RootShellService _root;
  final CoreDeploymentService _deployment;
  final CoreClient _client;

  static const _requestsDirectory = '/data/adb/usb_sub/requests';

  @override
  Future<CoreGatewaySnapshot> status() async =>
      _fromStatus(await _client.getStatusV2());

  @override
  Future<CoreGatewaySnapshot> apply(
    DesiredUsbState desired,
    List<VirtualDisk> disks, {
    required DateTime deadline,
  }) => _applySnapshot(
    desired,
    disks,
    requestId: _requestId(desired),
    deadline: deadline,
  );

  @override
  Future<CoreGatewaySnapshot> reconcile(
    DesiredUsbState desired,
    List<VirtualDisk> disks, {
    required DateTime deadline,
  }) => _applySnapshot(
    desired,
    disks,
    requestId: 'reconcile-${_requestId(desired)}',
    deadline: deadline,
    reconcile: true,
  );

  @override
  Future<CoreGatewaySnapshot> restoreAndroidUsb(
    DesiredUsbState desired, {
    required DateTime deadline,
  }) => _applySnapshot(
    desired,
    const [],
    requestId: _requestId(desired),
    deadline: deadline,
    restoreAndroidUsb: true,
  );

  Future<CoreGatewaySnapshot> _applySnapshot(
    DesiredUsbState desired,
    List<VirtualDisk> disks, {
    required String requestId,
    required DateTime deadline,
    bool restoreAndroidUsb = false,
    bool reconcile = false,
  }) async {
    await _deployment.ensureReady().timeout(_remaining(deadline));
    final configPath = '$_requestsDirectory/$requestId.json';
    final config = restoreAndroidUsb
        ? const <String, Object?>{}
        : buildV2CoreConfig(desired, disks);
    await _writeSnapshot(
      configPath,
      jsonEncode(config),
    ).timeout(_remaining(deadline));
    final status = await _client
        .applyV2(
          managerInstanceId: desired.managerInstanceId,
          requestId: requestId,
          revision: desired.revision,
          configPath: configPath,
          reconcile: reconcile,
        )
        .timeout(_remaining(deadline));
    return _fromStatus(status);
  }

  Future<void> _writeSnapshot(String path, String contents) {
    final temporary = '$path.new';
    final quotedDirectory = RootShellService.shellQuote(_requestsDirectory);
    final quotedPath = RootShellService.shellQuote(path);
    final quotedTemporary = RootShellService.shellQuote(temporary);
    final quotedContents = RootShellService.shellQuote(contents);
    return _root.runRootCommand(
      'umask 077; mkdir -p $quotedDirectory && '
      'printf %s $quotedContents > $quotedTemporary && '
      'mv -f $quotedTemporary $quotedPath',
    );
  }

  Duration _remaining(DateTime deadline) {
    final remaining = deadline.difference(DateTime.now());
    if (remaining <= Duration.zero) {
      throw TimeoutException('usb operation deadline exceeded');
    }
    return remaining;
  }

  CoreGatewaySnapshot _fromStatus(CoreStatus status) => CoreGatewaySnapshot(
    connected: true,
    active: status.active,
    keyboard: status.keyboard,
    storageLuns: status.storageLuns,
    serial: status.serial,
    ncm: status.network?.enabled ?? false,
    uvc: status.uvc,
    instanceId: status.instanceId,
    generation: status.generation,
    endpoints: CoreEndpointSnapshot(
      hidEndpoint: status.endpoints.hidEndpoint,
      serialEndpoint: status.endpoints.serialEndpoint,
      uvcSocketPath: status.endpoints.uvcSocketPath,
      ncmIfname: status.endpoints.ncmIfname,
    ),
  );

  String _requestId(DesiredUsbState desired) {
    final manager = desired.managerInstanceId.replaceAll(
      RegExp('[^a-zA-Z0-9_-]'),
      '_',
    );
    return 'apply-$manager-r${desired.revision}';
  }
}

/// Pure conversion kept public for unit tests. Core remains responsible for
/// validating every image path and USB-level constraint after this boundary.
Map<String, Object?> buildV2CoreConfig(
  DesiredUsbState desired,
  List<VirtualDisk> disks,
) {
  final diskById = {for (final disk in disks) disk.id: disk};
  final missing = desired.storage.enabledDiskIds
      .where((id) => !diskById.containsKey(id))
      .toList(growable: false);
  if (missing.isNotEmpty) {
    throw StateError(
      'Enabled virtual disks are missing: ${missing.join(', ')}',
    );
  }
  final active = disks
      .where((disk) => desired.storage.enabledDiskIds.contains(disk.id))
      .map(
        (disk) => <String, Object?>{
          'imagePath': disk.imagePath,
          'readOnly': disk.type == VirtualDiskType.cdrom || disk.readOnly,
          'removable': disk.removable,
          'cdrom': disk.type == VirtualDiskType.cdrom,
          'noFua': !disk.enableFua,
        },
      )
      .toList(growable: false);
  final serial = desired.identity.serialNumber.isNotEmpty
      ? desired.identity.serialNumber
      : _fallbackSerial(desired.managerInstanceId);
  final ncm = <String, Object?>{'enabled': desired.ncm.enabled};
  if (desired.ncm.deviceMac?.isNotEmpty == true) {
    ncm['deviceMac'] = desired.ncm.deviceMac;
  }
  if (desired.ncm.hostMac?.isNotEmpty == true) {
    ncm['hostMac'] = desired.ncm.hostMac;
  }

  return {
    'device': {
      'manufacturer': desired.identity.manufacturer,
      'product': desired.identity.product,
      'serialNumber': serial,
    },
    'storage': {'luns': active},
    'keyboard': {'boot': desired.keyboard.enabled},
    'serial': {'enabled': desired.serial.enabled},
    'ncm': ncm,
    'uvc': _uvcConfig(desired.uvc.enabled, desired.uvc.outputProfileId),
  };
}

String _fallbackSerial(String managerInstanceId) {
  final compact = managerInstanceId.replaceAll(RegExp('[^a-zA-Z0-9]'), '');
  final suffix = compact.isEmpty
      ? 'manager'
      : compact.substring(0, compact.length.clamp(1, 24));
  return 'HU-$suffix';
}

Map<String, Object?> _uvcConfig(bool enabled, String profile) {
  if (!enabled) return const {'enabled': false};
  final match = RegExp(r'^(mjpeg|yuyv)-(\d+)x(\d+)-(\d+)$').firstMatch(profile);
  if (match == null) {
    throw ArgumentError.value(
      profile,
      'outputProfileId',
      'unsupported UVC profile',
    );
  }
  return {
    'enabled': true,
    'formats': [
      {
        'format': match.group(1),
        'frames': [
          {
            'width': int.parse(match.group(2)!),
            'height': int.parse(match.group(3)!),
            'fps': [int.parse(match.group(4)!)],
          },
        ],
      },
    ],
  };
}
