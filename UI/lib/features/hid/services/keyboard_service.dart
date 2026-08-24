import 'dart:async';
import 'package:flutter/foundation.dart';
import '../../../core/usb/application/ports/manager_runtime_ports.dart';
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
  KeyboardService(this._client);

  final CorePort _client;

  final _statusController = StreamController<KeyboardServiceStatus>.broadcast();
  KeyboardServiceStatus _status = const KeyboardServiceStatus.initial();

  bool _isCancelled = false;
  String? _coreInstanceId;
  int? _generation;
  String? _activeJobId;

  Stream<KeyboardServiceStatus> get statusStream => _statusController.stream;
  KeyboardServiceStatus get currentStatus => _status;

  void resetAfterCoreRestart() {
    _isCancelled = true;
    _coreInstanceId = null;
    _generation = null;
    _activeJobId = null;
    _updateStatus(const KeyboardServiceStatus.initial());
  }

  void synchronize({
    required String? instanceId,
    required int? generation,
    required bool active,
    required bool keyboard,
  }) {
    _coreInstanceId = instanceId;
    _generation = generation;
    final enabled = active && keyboard;
    if (_status.enabled == enabled &&
        _status.ready == enabled &&
        _status.lastError == null) {
      return;
    }
    _updateStatus(
      _status.copyWith(enabled: enabled, ready: enabled, clearError: true),
    );
  }

  /// The orchestrated UI receives a session token without depending on the
  /// legacy runtime coordinator. Data-plane jobs must use this exact token.
  void updateCoreSession({String? instanceId, int? generation}) {
    _coreInstanceId = instanceId;
    _generation = generation;
  }

  void _updateStatus(KeyboardServiceStatus newStatus) {
    _status = newStatus;
    _statusController.add(_status);
  }

  /// 刷新当前 Core 键盘状态
  Future<void> refreshStatus() async {
    try {
      final coreStatus = await _client.getStatusV2();
      synchronize(
        instanceId: coreStatus.instanceId,
        generation: coreStatus.generation,
        active: coreStatus.active,
        keyboard: coreStatus.keyboard,
      );
    } catch (_) {
      // 忽略刷新阶段的网络或未启动异常
    }
  }

  /// 发送单个按键
  Future<void> sendKey(String key, {List<String> modifiers = const []}) async {
    try {
      await _sendHidJob([
        modifiers.isEmpty ? key : '${modifiers.join(' ')} $key',
      ]);
    } catch (e) {
      _updateStatus(_status.copyWith(lastError: e.toString()));
      rethrow;
    }
  }

  /// 发送独立修饰键 (例如单独按 Shift 切换中英文)
  Future<void> sendModifiers(List<String> modifiers) async {
    try {
      await _sendHidJob([modifiers.join(' ')]);
    } catch (e) {
      _updateStatus(_status.copyWith(lastError: e.toString()));
      rethrow;
    }
  }

  /// 发送快捷组合键
  Future<void> sendShortcut(List<String> modifiers, String key) async {
    try {
      await _sendHidJob([
        modifiers.isEmpty ? key : '${modifiers.join(' ')} $key',
      ]);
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
        final instanceId = _coreInstanceId;
        final generation = _generation;
        if (instanceId == null || generation == null) {
          throw StateError('HID requires a current v2 Core session token.');
        }
        await _sendHidJob(batch, intervalMs: intervalMs);
        if (_isCancelled) break;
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
    final jobId = _activeJobId;
    if (jobId != null) {
      unawaited(_cancelHidJob(jobId));
    }
    _updateStatus(_status.copyWith(isSending: false, sendingProgress: 0.0));
  }

  Future<void> _sendHidJob(List<String> strokes, {int intervalMs = 0}) async {
    final instanceId = _coreInstanceId;
    final generation = _generation;
    if (instanceId == null || generation == null) {
      throw StateError('HID requires a current v2 Core session token.');
    }
    final jobId = await _client.startHidBatchV2(
      coreInstanceId: instanceId,
      generation: generation,
      strokes: strokes,
      intervalMs: intervalMs,
    );
    _activeJobId = jobId;
    try {
      await _waitForJob(jobId);
    } finally {
      if (_activeJobId == jobId) _activeJobId = null;
    }
  }

  Future<bool> _waitForJob(String jobId) async {
    final deadline = DateTime.now().add(const Duration(seconds: 30));
    while (!_isCancelled && DateTime.now().isBefore(deadline)) {
      final status = await _client.getHidJobStatusV2(jobId);
      final progress = status.total == 0
          ? 0.0
          : (status.completed / status.total).clamp(0.0, 1.0);
      _updateStatus(_status.copyWith(sendingProgress: progress));
      if (status.isTerminal) {
        if (status.state != 'completed') {
          throw StateError(status.error ?? 'HID job ended as ${status.state}.');
        }
        return true;
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    if (_isCancelled) return false;
    throw StateError('HID job did not finish before deadline.');
  }

  Future<void> _cancelHidJob(String jobId) async {
    try {
      await _client.cancelHidJobV2(jobId);
    } catch (_) {
      // The next Core status or session-token update will make the UI stop
      // reporting a stale sending state even if the transport has gone away.
    }
  }
}
