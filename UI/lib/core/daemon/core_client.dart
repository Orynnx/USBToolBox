import 'dart:convert';
import 'root_shell_service.dart';

enum CoreErrorCode {
  invalidCommand,
  invalidConfigPath,
  configNotFound,
  invalidConfig,
  invalidVid,
  invalidPid,
  invalidDeviceVersion,
  imageNotFound,
  imageNotFile,
  duplicateBackingFile,
  notStarted,
  bootDisabled,
  applyFailed,
  restoreFailed,
  internalError,
  unavailable,
  timeout,
  unknown,
}

class CoreException implements Exception {
  CoreException(this.code, this.message);
  final CoreErrorCode code;
  final String message;
  @override
  String toString() => '$code: $message';
}

class CoreStatus {
  CoreStatus({
    required this.active,
    required this.storageLuns,
    required this.keyboard,
    required this.serial,
    required this.uvc,
    this.instanceId,
    this.network,
  });
  final String? instanceId;
  final bool active;
  final List<String> storageLuns;
  final bool keyboard;
  final bool serial;
  final bool uvc;
  final CoreNetworkStatus? network;
  factory CoreStatus.fromJson(Map<String, dynamic> json) => CoreStatus(
    instanceId: json['instanceId'] as String?,
    active: json['state'] == 'active',
    storageLuns: ((json['storageLuns'] as List?) ?? const [])
        .map((v) {
          if (v is Map) return v['imagePath']?.toString() ?? '';
          return v?.toString() ?? '';
        })
        .where((v) => v.isNotEmpty)
        .toList(),
    keyboard: json['keyboard'] == true,
    serial: json['serial'] == true,
    uvc: json['uvc'] == true,
    network: json['network'] is Map
        ? CoreNetworkStatus.fromJson(
            Map<String, dynamic>.from(json['network'] as Map),
          )
        : null,
  );
}

class CoreImageProbe {
  const CoreImageProbe({required this.path, required this.sizeBytes});

  final String path;
  final int sizeBytes;

  factory CoreImageProbe.fromJson(Map<String, dynamic> json) => CoreImageProbe(
    path: json['path'] as String,
    sizeBytes: (json['sizeBytes'] as num).toInt(),
  );
}

class CoreNetworkStatus {
  const CoreNetworkStatus({
    required this.enabled,
    this.ifname,
    this.deviceMac,
    this.hostMac,
  });

  const CoreNetworkStatus.disabled() : this(enabled: false);

  final bool enabled;
  final String? ifname;
  final String? deviceMac;
  final String? hostMac;

  factory CoreNetworkStatus.fromJson(Map<String, dynamic> json) =>
      CoreNetworkStatus(
        enabled: json['enabled'] == true,
        ifname: json['ifname'] as String?,
        deviceMac: json['deviceMac'] as String?,
        hostMac: json['hostMac'] as String?,
      );
}

class CoreClient {
  CoreClient(this._root);
  final RootShellService _root;
  static final shared = CoreClient(RootShellService.shared);
  static const socketPath = '/data/adb/usb_sub/usb.sock';

  Future<void> ping() async => _send('PING');

  /// 一次请求多组 Boot 键。批量命令把原本每个字符一次的 Unix Socket
  /// 往返收敛为一次，同时仍由 Core 保持每组按键之间的间隔。
  Future<void> sendBootKeyBatch(
    List<String> chords, {
    required int intervalMs,
  }) async {
    if (chords.isEmpty) return;
    if (intervalMs < 0 || intervalMs > 1000) {
      throw ArgumentError.value(intervalMs, 'intervalMs', 'must be 0..1000');
    }
    if (chords.any((chord) => chord.isEmpty || chord.contains('|'))) {
      throw ArgumentError.value(chords, 'chords', 'contains an invalid chord');
    }
    await _send('BOOT_BATCH $intervalMs ${chords.join('|')}');
  }

  Future<void> setConfig(String path) async {
    try {
      await _send('SET $path');
    } on CoreException catch (error) {
      if (error.code != CoreErrorCode.unavailable) rethrow;
      // A USB role change can close the calling shell transport after Core
      // commits the snapshot but before its OK reaches the client. SET is
      // declarative and idempotent, so the same SET safely verifies the result.
      await Future<void>.delayed(const Duration(milliseconds: 250));
      await _send('SET $path');
    }
  }

  Future<CoreNetworkStatus> getNetworkStatus() async {
    final response = await _send('NET_STATUS');
    try {
      return CoreNetworkStatus.fromJson(
        jsonDecode(response) as Map<String, dynamic>,
      );
    } catch (_) {
      throw CoreException(
        CoreErrorCode.unknown,
        'Core returned an invalid NET_STATUS payload.',
      );
    }
  }

  Future<CoreImageProbe> probeImage(String path) async {
    if (!path.startsWith('/')) {
      throw ArgumentError.value(path, 'path', 'must be absolute');
    }
    final response = await _send('PROBE_IMAGE $path');
    try {
      return CoreImageProbe.fromJson(
        jsonDecode(response) as Map<String, dynamic>,
      );
    } catch (_) {
      throw CoreException(
        CoreErrorCode.unknown,
        'Core returned an invalid PROBE_IMAGE payload.',
      );
    }
  }

  Future<void> sendBootKey({
    List<String> modifiers = const [],
    String? key,
  }) async {
    final String command;
    if (key != null && key.isNotEmpty) {
      command = modifiers.isEmpty
          ? 'BOOT_KEY $key'
          : 'BOOT_KEY ${modifiers.join(' ')} $key';
    } else if (modifiers.isNotEmpty) {
      command = 'BOOT_KEY ${modifiers.join(' ')}';
    } else {
      throw ArgumentError('sendBootKey requires at least one modifier or key');
    }
    await _send(command);
  }

  Future<CoreStatus> getStatus() async {
    final response = await _send('STATUS');
    try {
      return CoreStatus.fromJson(jsonDecode(response) as Map<String, dynamic>);
    } catch (_) {
      throw CoreException(
        CoreErrorCode.unknown,
        'Core returned an invalid STATUS payload.',
      );
    }
  }

  Future<String> _send(String request) async {
    final payload = RootShellService.shellQuote('$request\n');
    final socket = RootShellService.shellQuote(socketPath);
    final responsePrefix = RootShellService.shellQuote(
      '/data/adb/usb_sub/.client-response-fifo.',
    );
    try {
      final output = await _root.runRootCommand(
        // toybox nc's -q is a hard post-EOF deadline, not a half-close. A SET
        // that rebuilds ConfigFS can legitimately take longer than one second.
        // Keep nc alive, block on a private FIFO, then terminate it as soon as
        // Core writes the first complete response. This avoids thousands of
        // 10ms file checks and sleep subprocesses during a slow SET.
        '''
response_fifo=$responsePrefix\$\$
rm -f "\$response_fifo"
toybox mkfifo "\$response_fifo" || exit 1
printf %s $payload | toybox nc -q 30 -w 10 -U $socket > "\$response_fifo" &
client_pid=\$!
response=\$(toybox timeout 22 head -n 1 "\$response_fifo" 2>/dev/null || true)
kill "\$client_pid" 2>/dev/null || true
wait "\$client_pid" 2>/dev/null || true
rm -f "\$response_fifo"
printf '%s\n' "\$response"
''',
        timeout: const Duration(seconds: 25),
      );
      // Magisk/su implementations may print a notice before the command's
      // stdout. Some toybox/netcat combinations also append ERR invalid_command
      // after the real response. Select the first line that actually belongs
      // to the Core protocol and ignore unrelated shell output.
      final line = output
          .split(RegExp(r'\r?\n'))
          .map((value) => value.trim())
          .firstWhere(
            (value) =>
                value == 'OK' ||
                value.startsWith('OK ') ||
                value.startsWith('ERR '),
            orElse: () => '',
          );
      if (line == 'OK') return '';
      if (line.startsWith('OK ')) return line.substring(3);
      if (line.startsWith('ERR ')) throw _mapError(line.substring(4).trim());
      throw CoreException(
        CoreErrorCode.unavailable,
        'No valid response from HyperUSB Core.',
      );
    } on RootShellException catch (error) {
      throw CoreException(CoreErrorCode.unavailable, error.message);
    }
  }

  CoreException _mapError(String value) {
    const map = {
      'invalid_command': CoreErrorCode.invalidCommand,
      'invalid_config_path': CoreErrorCode.invalidConfigPath,
      'config_not_found': CoreErrorCode.configNotFound,
      'invalid_config': CoreErrorCode.invalidConfig,
      'invalid_vid': CoreErrorCode.invalidVid,
      'invalid_pid': CoreErrorCode.invalidPid,
      'invalid_device_version': CoreErrorCode.invalidDeviceVersion,
      'image_not_found': CoreErrorCode.imageNotFound,
      'image_not_file': CoreErrorCode.imageNotFile,
      'duplicate_backing_file': CoreErrorCode.duplicateBackingFile,
      'not_started': CoreErrorCode.notStarted,
      'boot_disabled': CoreErrorCode.bootDisabled,
      'apply_failed': CoreErrorCode.applyFailed,
      'restore_failed': CoreErrorCode.restoreFailed,
      'internal_error': CoreErrorCode.internalError,
    };
    return CoreException(map[value] ?? CoreErrorCode.unknown, value);
  }
}
