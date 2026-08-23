import 'package:flutter/services.dart';

import '../../core/core_client.dart';
import '../../core/core_deployment_service.dart';
import '../../core/root_shell_service.dart';
import '../../storage/services/disk_storage_service.dart';
import '../../usb/usb_session_service.dart';
import '../models/uvc_configuration.dart';
import 'system_webcam_guard.dart';

/// 页面可选的真实视频来源；输出规格不再由 UI 配置。
enum UvcSource { back, front, screen, file }

class UvcStreamStatus {
  const UvcStreamStatus({
    required this.running,
    this.source,
    this.rotation = 0,
  });

  final bool running;
  final UvcSource? source;
  final int rotation;

  const UvcStreamStatus.stopped() : this(running: false);

  factory UvcStreamStatus.fromMap(Map<Object?, Object?> value) {
    final sourceName = value['source'] as String?;
    return UvcStreamStatus(
      running: value['running'] as bool? ?? false,
      source: UvcSource.values.where((it) => it.name == sourceName).firstOrNull,
      rotation: (value['rotation'] as num?)?.toInt() ?? 0,
    );
  }
}

/// 统一声明 USB 2.0 High-Speed 下保守且通用的 MJPEG 720p30 UVC 模式。
class UvcService {
  UvcService({
    RootShellService? root,
    CoreClient? client,
    CoreDeploymentService? deployment,
    UsbSessionService? session,
    DiskStorageService? disks,
  }) : _root = root ?? RootShellService(),
       _disks = disks ?? DiskStorageService() {
    _client = client ?? CoreClient(_root);
    _deployment = deployment ?? CoreDeploymentService(_root, _client);
    _session = session ?? UsbSessionService(_root, _deployment, _client);
    _systemWebcam = SystemWebcamGuard(_root);
  }

  static const _channel = MethodChannel('org.orynnx.hyperusb/uvc');
  static const _configuration = UvcConfiguration(
    format: 'mjpeg',
    width: 1280,
    height: 720,
    fps: 30,
  );

  final RootShellService _root;
  late final CoreClient _client;
  late final CoreDeploymentService _deployment;
  late final UsbSessionService _session;
  late final SystemWebcamGuard _systemWebcam;
  final DiskStorageService _disks;
  UvcStreamStatus _status = const UvcStreamStatus.stopped();
  UvcStreamStatus get status => _status;

  Future<bool> requestCameraPermission() async =>
      await _channel.invokeMethod<bool>('requestCameraPermission') ?? false;

  Future<bool> requestScreenCapture() async =>
      await _channel.invokeMethod<bool>('requestScreenCapture') ?? false;

  /// 只有用户已经实际选定来源时才创建 UVC Function 和 Producer。
  Future<UvcStreamStatus> start(UvcSource source, {String? videoUri}) async {
    if ((source == UvcSource.back || source == UvcSource.front) &&
        !await requestCameraPermission()) {
      throw StateError('camera_permission_denied');
    }
    if (source == UvcSource.screen && !await requestScreenCapture()) {
      throw StateError('screen_capture_permission_denied');
    }
    if (source == UvcSource.file && (videoUri == null || videoUri.isEmpty)) {
      throw StateError('video_file_required');
    }
    await _systemWebcam.acquire();
    try {
      await _deployment.ensureReady();
      await _session.apply(await _disks.load(), uvc: _configuration);
      final raw = await _channel.invokeMethod<Map<Object?, Object?>>('start', {
        'source': source.name,
        'videoUri': ?videoUri,
      });
      if (raw == null) throw StateError('uvc_producer_did_not_start');
      _status = UvcStreamStatus.fromMap(raw);
      return _status;
    } catch (_) {
      try {
        await _session.apply(await _disks.load(), uvcEnabled: false);
      } finally {
        await _systemWebcam.release();
      }
      rethrow;
    }
  }

  /// 总开关关闭时，无论 Producer 是否已启动都确保 Core 不再声明 UVC Function。
  Future<void> stop() async {
    Object? producerFailure;
    try {
      await _channel.invokeMethod<void>('stop');
    } catch (error) {
      producerFailure = error;
    }
    await _session.apply(await _disks.load(), uvcEnabled: false);
    await _systemWebcam.release();
    _status = const UvcStreamStatus.stopped();
    if (producerFailure != null) {
      Error.throwWithStackTrace(producerFailure, StackTrace.current);
    }
  }

  /// 旋转仅改变 Producer 的像素变换，固定的 720p UVC 描述符不会重新枚举。
  Future<UvcStreamStatus> setRotation(int rotation) async {
    final raw = await _channel.invokeMethod<Map<Object?, Object?>>(
      'setRotation',
      {'rotation': rotation},
    );
    if (raw == null) throw StateError('uvc_rotation_did_not_apply');
    _status = UvcStreamStatus.fromMap(raw);
    return _status;
  }

  Future<UvcStreamStatus> refresh() async {
    final raw = await _channel.invokeMethod<Map<Object?, Object?>>('status');
    if (raw != null) _status = UvcStreamStatus.fromMap(raw);
    return _status;
  }
}
