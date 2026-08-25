import 'dart:async';

import 'package:flutter/services.dart';

import '../../../core/usb/application/ports/manager_runtime_ports.dart';
import '../../../core/usb/application/ports/runtime_ports.dart';
import '../../../core/usb/domain/usb_system_state.dart';
import 'system_webcam_guard.dart';

/// 页面可选的真实视频来源；输出规格不再由 UI 配置。
enum UvcSource { back, front, screen, file }

class UvcStreamStatus {
  const UvcStreamStatus({
    required this.running,
    this.source,
    this.rotation = 0,
    this.phase = 'stopped',
  });

  final bool running;
  final UvcSource? source;
  final int rotation;
  final String phase;

  const UvcStreamStatus.stopped() : this(running: false);

  factory UvcStreamStatus.fromMap(Map<Object?, Object?> value) {
    final sourceName = value['source'] as String?;
    return UvcStreamStatus(
      running: value['running'] as bool? ?? false,
      source: UvcSource.values.where((it) => it.name == sourceName).firstOrNull,
      rotation: (value['rotation'] as num?)?.toInt() ?? 0,
      phase: value['state'] as String? ?? 'unknown',
    );
  }
}

/// 统一声明 USB 2.0 High-Speed 下保守且通用的 MJPEG 720p30 UVC 模式。
class UvcService implements UvcRuntimeDriver, UvcRotationController {
  UvcService(ShellPort shell) : _systemWebcam = SystemWebcamGuard(shell);

  static const _channel = MethodChannel('org.orynnx.hyperusb/uvc');
  static const _events = EventChannel('org.orynnx.hyperusb/uvc_events');
  final SystemWebcamGuard _systemWebcam;
  UvcStreamStatus _status = const UvcStreamStatus.stopped();
  final _statusEvents = StreamController<UvcStreamStatus>.broadcast();
  StreamSubscription<dynamic>? _nativeStateSubscription;
  UvcStreamStatus get status => _status;
  Stream<UvcStreamStatus> get statusEvents => _statusEvents.stream;

  Future<void> resetAfterCoreRestart() async {
    // The native producer is Manager-owned, so stopping Core alone does not
    // necessarily stop camera/screen capture or release the system webcam.
    try {
      await _channel.invokeMethod<void>('stop');
    } finally {
      await _systemWebcam.release();
      _publish(const UvcStreamStatus.stopped());
    }
  }

  Future<bool> requestCameraPermission() async =>
      await _channel.invokeMethod<bool>('requestCameraPermission') ?? false;

  Future<bool> requestScreenCapture() async =>
      await _channel.invokeMethod<bool>('requestScreenCapture') ?? false;

  /// 旋转仅改变 Producer 的像素变换，固定的 720p UVC 描述符不会重新枚举。
  Future<UvcStreamStatus> setRotation(int rotation) async {
    final raw = await _channel.invokeMethod<Map<Object?, Object?>>(
      'setRotation',
      {'rotation': rotation},
    );
    if (raw == null) throw StateError('uvc_rotation_did_not_apply');
    _publish(UvcStreamStatus.fromMap(raw));
    return _status;
  }

  /// 事务快速路径入口：生产者未运行时静默跳过，旋转值会随下次 start 生效。
  @override
  Future<void> rotate({required int rotation, required DateTime deadline}) async {
    if (!_status.running) return;
    await setRotation(
      rotation,
    ).timeout(boundedTimeout(const Duration(seconds: 10), deadline));
  }

  @override
  Future<void> start({
    required String source,
    String? fileUri,
    required int rotation,
    required String socketPath,
    required String sessionToken,
    required DateTime deadline,
  }) async {
    final selected = UvcSource.values.byName(source);
    if ((selected == UvcSource.back || selected == UvcSource.front) &&
        !await requestCameraPermission().timeout(
          boundedTimeout(const Duration(seconds: 30), deadline),
        )) {
      throw StateError('camera_permission_denied');
    }
    if (selected == UvcSource.screen &&
        !await requestScreenCapture().timeout(
          boundedTimeout(const Duration(seconds: 30), deadline),
        )) {
      throw StateError('screen_capture_permission_denied');
    }
    if (selected == UvcSource.file && (fileUri == null || fileUri.isEmpty)) {
      throw StateError('video_file_required');
    }
    _listenNativeState();
    try {
      await _systemWebcam.acquire().timeout(
        boundedTimeout(const Duration(seconds: 10), deadline),
      );
      final raw = await _channel
          .invokeMethod<Map<Object?, Object?>>('start', {
            'source': selected.name,
            'videoUri': ?fileUri,
            'socketPath': socketPath,
            'sessionToken': sessionToken,
          })
          .timeout(boundedTimeout(const Duration(seconds: 20), deadline));
      if (raw == null) throw StateError('uvc_producer_did_not_start');
      _publish(UvcStreamStatus.fromMap(raw));
      if (rotation != 0) {
        await setRotation(rotation).timeout(
          boundedTimeout(const Duration(seconds: 10), deadline),
        );
      }
    } catch (_) {
      await _systemWebcam.release();
      rethrow;
    }
  }

  @override
  Future<void> stop({required DateTime deadline}) async {
    try {
      await _channel
          .invokeMethod<void>('stop')
          .timeout(boundedTimeout(const Duration(seconds: 10), deadline));
    } finally {
      await _systemWebcam.release();
      _publish(const UvcStreamStatus.stopped());
    }
  }

  @override
  Future<RuntimeStatus> probe(CoreGatewaySnapshotLike snapshot) async {
    final producer = await _channel.invokeMethod<Map<Object?, Object?>>(
      'status',
    );
    final status = producer == null
        ? const UvcStreamStatus.stopped()
        : UvcStreamStatus.fromMap(producer);
    return RuntimeStatus(
      phase: status.running ? RuntimePhase.ready : RuntimePhase.stopped,
    );
  }

  void _listenNativeState() {
    if (_nativeStateSubscription != null) return;
    _nativeStateSubscription = _events.receiveBroadcastStream().listen((
      dynamic value,
    ) {
      if (value is! Map) return;
      final native = UvcStreamStatus.fromMap(Map<Object?, Object?>.from(value));
      _publish(
        native.phase == 'failed' || native.phase == 'stopped'
            ? const UvcStreamStatus.stopped()
            : native,
      );
    }, onError: (_) => _publish(const UvcStreamStatus.stopped()));
  }

  void _publish(UvcStreamStatus value) {
    _status = value;
    _statusEvents.add(value);
  }
}
