import 'dart:async';
import 'package:flutter/foundation.dart';
import '../../../core/daemon/core_client.dart';
import '../../../core/daemon/core_deployment_service.dart';
import '../../../core/daemon/root_shell_service.dart';
import '../../../core/usb/usb_session_service.dart';
import '../../disk/services/disk_storage_service.dart';
import 'keyboard_text_encoder.dart';

class KeyboardServiceStatus {
  const KeyboardServiceStatus({
    required this.enabled,
    required this.ready,
    this.isSending = false,
    this.sendingProgress = 0.0,
    this.lastError,
  });

  final bool enabled;
  final bool ready;
  final bool isSending;
  final double sendingProgress;
  final String? lastError;

  const KeyboardServiceStatus.initial()
    : enabled = false,
      ready = false,
      isSending = false,
      sendingProgress = 0.0,
      lastError = null;

  KeyboardServiceStatus copyWith({
    bool? enabled,
    bool? ready,
    bool? isSending,
    double? sendingProgress,
    String? lastError,
    bool clearError = false,
  }) => KeyboardServiceStatus(
    enabled: enabled ?? this.enabled,
    ready: ready ?? this.ready,
    isSending: isSending ?? this.isSending,
    sendingProgress: sendingProgress ?? this.sendingProgress,
    lastError: clearError ? null : (lastError ?? this.lastError),
  );
}

class KeyboardService {
  KeyboardService({
    RootShellService? root,
    CoreClient? client,
    CoreDeploymentService? deployment,
    UsbSessionService? session,
    DiskStorageService? disks,
  }) : _root = root ?? RootShellService.shared,
       _disks = disks ?? DiskStorageService() {
    _client =
        client ??
        (identical(_root, RootShellService.shared)
            ? CoreClient.shared
            : CoreClient(_root));
    _deployment =
        deployment ??
        (identical(_root, RootShellService.shared) &&
                identical(_client, CoreClient.shared)
            ? CoreDeploymentService.shared
            : CoreDeploymentService(_root, _client));
    _session =
        session ??
        (identical(_root, RootShellService.shared) &&
                identical(_deployment, CoreDeploymentService.shared) &&
                identical(_client, CoreClient.shared)
            ? UsbSessionService.instance
            : UsbSessionService(_root, _deployment, _client));
  }

  static final instance = KeyboardService();

  final RootShellService _root;
  late final CoreClient _client;
  late final CoreDeploymentService _deployment;
  late final UsbSessionService _session;
  final DiskStorageService _disks;

  final _statusController = StreamController<KeyboardServiceStatus>.broadcast();
  KeyboardServiceStatus _status = const KeyboardServiceStatus.initial();

  bool _isCancelled = false;

  Stream<KeyboardServiceStatus> get statusStream => _statusController.stream;
  KeyboardServiceStatus get currentStatus => _status;

  void resetAfterCoreRestart() {
    _isCancelled = true;
    _updateStatus(const KeyboardServiceStatus.initial());
  }

  void synchronize(CoreStatus coreStatus) {
    final enabled = coreStatus.active && coreStatus.keyboard;
    if (_status.enabled == enabled &&
        _status.ready == enabled &&
        _status.lastError == null) {
      return;
    }
    _updateStatus(
      _status.copyWith(enabled: enabled, ready: enabled, clearError: true),
    );
  }

  void _updateStatus(KeyboardServiceStatus newStatus) {
    _status = newStatus;
    _statusController.add(_status);
  }

  /// 开启 USB Boot Keyboard 功能
  Future<void> enable() async {
    try {
      _updateStatus(_status.copyWith(clearError: true));
      final disks = await _disks.load();
      final coreStatus = await _session.apply(disks, keyboardEnabled: true);
      _updateStatus(
        _status.copyWith(
          enabled: coreStatus.keyboard,
          ready: coreStatus.active && coreStatus.keyboard,
          clearError: true,
        ),
      );
    } catch (e) {
      _updateStatus(
        _status.copyWith(enabled: false, ready: false, lastError: e.toString()),
      );
      rethrow;
    }
  }

  /// 关闭 USB Boot Keyboard 功能
  Future<void> disable() async {
    try {
      _updateStatus(_status.copyWith(clearError: true));
      final disks = await _disks.load();
      final coreStatus = await _session.apply(disks, keyboardEnabled: false);
      _updateStatus(
        _status.copyWith(
          enabled: coreStatus.keyboard,
          ready: coreStatus.active && coreStatus.keyboard,
          clearError: true,
        ),
      );
    } catch (e) {
      _updateStatus(_status.copyWith(lastError: e.toString()));
      rethrow;
    }
  }

  /// 刷新当前 Core 键盘状态
  Future<void> refreshStatus() async {
    try {
      final coreStatus = await _client.getStatus();
      _updateStatus(
        _status.copyWith(
          enabled: coreStatus.keyboard,
          ready: coreStatus.active && coreStatus.keyboard,
          clearError: true,
        ),
      );
    } catch (_) {
      // 忽略刷新阶段的网络或未启动异常
    }
  }

  /// 发送单个按键
  Future<void> sendKey(String key, {List<String> modifiers = const []}) async {
    try {
      await _client.sendBootKey(modifiers: modifiers, key: key);
    } catch (e) {
      _updateStatus(_status.copyWith(lastError: e.toString()));
      rethrow;
    }
  }

  /// 发送独立修饰键 (例如单独按 Shift 切换中英文)
  Future<void> sendModifiers(List<String> modifiers) async {
    try {
      await _client.sendBootKey(modifiers: modifiers);
    } catch (e) {
      _updateStatus(_status.copyWith(lastError: e.toString()));
      rethrow;
    }
  }

  /// 发送快捷组合键
  Future<void> sendShortcut(List<String> modifiers, String key) async {
    try {
      await _client.sendBootKey(modifiers: modifiers, key: key);
    } catch (e) {
      _updateStatus(_status.copyWith(lastError: e.toString()));
      rethrow;
    }
  }

  /// 逐字发送文本
  Future<void> typeText(
    String text, {
    int intervalMs = 20,
    ValueChanged<double>? onProgress,
  }) async {
    if (text.isEmpty || _status.isSending) return;

    _isCancelled = false;
    final strokes = KeyboardTextEncoder.encodeText(text);
    if (strokes.isEmpty) return;

    _updateStatus(
      _status.copyWith(isSending: true, sendingProgress: 0.0, clearError: true),
    );

    final total = strokes.length;
    try {
      const batchSize = 48;
      for (int start = 0; start < total; start += batchSize) {
        if (_isCancelled) break;
        final end = (start + batchSize).clamp(0, total).toInt();
        final batch = strokes
            .sublist(start, end)
            .map(
              (stroke) => stroke.modifiers.isEmpty
                  ? stroke.key
                  : '${stroke.modifiers.join(' ')} ${stroke.key}',
            )
            .toList(growable: false);
        await _client.sendBootKeyBatch(batch, intervalMs: intervalMs);
        final progress = end / total;
        onProgress?.call(progress);
        _updateStatus(_status.copyWith(sendingProgress: progress));
      }
    } catch (e) {
      _updateStatus(
        _status.copyWith(
          isSending: false,
          sendingProgress: 0.0,
          lastError: e.toString(),
        ),
      );
      rethrow;
    } finally {
      _updateStatus(_status.copyWith(isSending: false, sendingProgress: 0.0));
    }
  }

  /// 取消当前正在发送的文本序列
  void cancelTyping() {
    _isCancelled = true;
    _updateStatus(_status.copyWith(isSending: false, sendingProgress: 0.0));
  }
}
