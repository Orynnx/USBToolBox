import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../../../core/usb/application/ports/runtime_ports.dart';
import '../../../core/usb/application/ports/manager_runtime_ports.dart';
import '../../../core/usb/domain/usb_system_state.dart';
import '../models/serial_message.dart';
import '../models/serial_mode.dart';
import 'serial_endpoint_service.dart';

class SerialServiceStatus {
  const SerialServiceStatus({
    required this.mode,
    required this.ready,
    this.endpoint,
    this.lastError,
  });
  final SerialMode mode;
  final bool ready;
  final String? endpoint, lastError;
  const SerialServiceStatus.off()
    : mode = SerialMode.off,
      ready = false,
      endpoint = null,
      lastError = null;
}

/// Routes the one endpoint in Dart. Core only creates the CDC ACM Function.
class SerialService implements SerialRuntimeDriver {
  SerialService({
    required ShellPort shell,
    required CorePort core,
    required this._deployment,
  }) : _root = shell,
       _client = core,
       _endpoint = SerialEndpointService(shell) {
    _endpoint.received.listen(_onHostData);
  }
  final ShellPort _root;
  final CorePort _client;
  final DeploymentPort _deployment;
  final SerialEndpointService _endpoint;
  final _statusChanges = StreamController<SerialServiceStatus>.broadcast();
  final _messageChanges = StreamController<List<SerialMessage>>.broadcast();
  final List<SerialMessage> _messages = [];
  SerialServiceStatus _status = const SerialServiceStatus.off();
  Process? _shell;
  static const _maxMessages = 3000;
  Stream<SerialServiceStatus> get status => _statusChanges.stream;
  Stream<List<SerialMessage>> get messages => _messageChanges.stream;
  SerialServiceStatus get currentStatus => _status;
  List<SerialMessage> get currentMessages => UnmodifiableListView(_messages);

  /// Restores an already-active CDC function without reapplying USB state. Route
  /// is Manager-local, so an externally active serial function resumes as User.
  Future<void> initialize() async {
    await _deployment.ensureReady();
    final core = await _client.getStatusV2();
    if (!core.active || !core.serial) {
      await resetAfterCoreRestart();
      return;
    }
    if (_status.mode != SerialMode.off && _endpoint.isOpen) return;
    await _endpoint.open(resolvedEndpoint: core.endpoints.serialEndpoint);
    _setStatus(
      SerialServiceStatus(
        mode: SerialMode.user,
        ready: _endpoint.isOpen,
        endpoint: _endpoint.endpoint,
      ),
    );
  }

  Future<void> resetAfterCoreRestart() async {
    await _stopShell();
    await _endpoint.close();
    _setStatus(const SerialServiceStatus.off());
  }

  /// Attaches Manager's data-plane worker to the endpoint reported by Core.
  /// Configuration mutation is intentionally absent: callers must have
  /// completed an UsbOrchestrator transaction before reaching this method.
  /// [deadline] 来自事务，约束端点打开与 PTY worker 的启动时长。
  Future<void> attachCoreEndpoint({
    required SerialMode mode,
    required String? endpoint,
    required DateTime deadline,
  }) async {
    if (mode == SerialMode.off || endpoint == null) {
      await resetAfterCoreRestart().timeout(
        boundedTimeout(const Duration(seconds: 15), deadline),
      );
      return;
    }
    if (_endpoint.isOpen && _endpoint.endpoint != endpoint) {
      await _stopShell().timeout(
        boundedTimeout(const Duration(seconds: 10), deadline),
      );
      await _endpoint
          .close()
          .timeout(boundedTimeout(const Duration(seconds: 10), deadline));
    }
    await _endpoint
        .open(resolvedEndpoint: endpoint)
        .timeout(boundedTimeout(const Duration(seconds: 20), deadline));
    if (mode == SerialMode.shell) {
      await _startShell(deadline);
    } else {
      await _stopShell().timeout(
        boundedTimeout(const Duration(seconds: 10), deadline),
      );
    }
    _setStatus(
      SerialServiceStatus(
        mode: mode,
        ready: _endpoint.isOpen,
        endpoint: _endpoint.endpoint,
      ),
    );
  }

  @override
  Future<void> attach({
    required String mode,
    required String endpoint,
    required DateTime deadline,
  }) => attachCoreEndpoint(
    mode: SerialMode.values.byName(mode),
    endpoint: endpoint,
    deadline: deadline,
  );

  @override
  Future<void> stop({required DateTime deadline}) =>
      resetAfterCoreRestart().timeout(
        boundedTimeout(const Duration(seconds: 15), deadline),
      );

  @override
  Future<RuntimeStatus> probe(CoreGatewaySnapshotLike snapshot) async {
    final status = currentStatus;
    return RuntimeStatus(
      phase: status.ready ? RuntimePhase.ready : RuntimePhase.stopped,
      lastError: status.lastError,
    );
  }

  void markCoreUnavailable() {
    if (_status.mode != SerialMode.off || _status.ready) {
      _setStatus(const SerialServiceStatus.off());
    }
  }

  Future<void> send(String text) async {
    if (!_status.ready || text.isEmpty) {
      throw StateError('serial endpoint is not ready');
    }
    final content = _status.mode == SerialMode.shell && !text.endsWith('\n')
        ? '$text\n'
        : text;
    final bytes = Uint8List.fromList(utf8.encode(content));
    if (_status.mode == SerialMode.shell) {
      final shell = _shell;
      if (shell == null) throw StateError('shell is unavailable');
      shell.stdin.add(bytes);
      await shell.stdin.flush();
    } else {
      await _endpoint.write(bytes);
      _add(SerialDirection.tx, utf8.decode(bytes, allowMalformed: true));
    }
  }

  Future<void> _startShell(DateTime deadline) async {
    if (_shell != null) return;
    // `sh -i` connected to Process pipes has no controlling terminal, which
    // breaks job control. KernelSU's BusyBox `script` allocates a PTY and
    // forwards its input/output through this process instead.
    final busybox = await _root
        .runRootCommand(
          'command -v busybox || true',
          timeout: boundedTimeout(const Duration(seconds: 10), deadline),
        )
        .timeout(boundedTimeout(const Duration(seconds: 12), deadline));
    final resolved = busybox.trim();
    if (resolved.isEmpty) {
      throw StateError('A BusyBox script PTY helper is unavailable');
    }
    final shell = await _root
        .startRootProcess(
          'exec ${shellQuote(resolved)} script -q -c ${shellQuote('exec /system/bin/sh -i')} /dev/null',
        )
        .timeout(boundedTimeout(const Duration(seconds: 10), deadline));
    _shell = shell;
    shell.stdout.listen((bytes) async {
      try {
        await _endpoint.write(bytes);
        _add(SerialDirection.tx, utf8.decode(bytes, allowMalformed: true));
      } catch (_) {}
    });
    shell.stderr.drain();
    shell.exitCode.then((_) {
      if (identical(_shell, shell)) {
        _shell = null;
        _setStatus(
          SerialServiceStatus(
            mode: SerialMode.shell,
            ready: _endpoint.isOpen,
            endpoint: _endpoint.endpoint,
            lastError: 'shell exited',
          ),
        );
      }
    });
  }

  Future<void> _stopShell() async {
    final shell = _shell;
    _shell = null;
    if (shell != null) {
      await shell.stdin.close();
      shell.kill();
    }
  }

  void _onHostData(Uint8List bytes) {
    final text = utf8.decode(bytes, allowMalformed: true);
    _add(SerialDirection.rx, text);
    if (_status.mode == SerialMode.shell) {
      final shell = _shell;
      if (shell != null) {
        shell.stdin.add(bytes);
        shell.stdin.flush();
      }
    }
  }

  void _add(SerialDirection direction, String message) {
    _messages.add(
      SerialMessage(
        timestamp: DateTime.now(),
        direction: direction,
        message: message,
      ),
    );
    if (_messages.length > _maxMessages) {
      _messages.removeRange(0, _messages.length - _maxMessages);
    }
    // 只发布只读视图，不再为每段串口数据复制最多 3000 条历史记录。
    _messageChanges.add(UnmodifiableListView(_messages));
  }

  void _setStatus(SerialServiceStatus value) {
    _status = value;
    _statusChanges.add(value);
  }
}
