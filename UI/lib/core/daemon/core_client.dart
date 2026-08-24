import 'dart:convert';
import 'root_shell_service.dart';
import '../usb/application/ports/manager_runtime_ports.dart';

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
  requestConflict,
  staleRevision,
  unsupportedMethod,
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
    this.generation,
    this.endpoints = const CoreEndpointStatus(),
    this.network,
  });
  final String? instanceId;
  final int? generation;
  final CoreEndpointStatus endpoints;
  final bool active;
  final List<String> storageLuns;
  final bool keyboard;
  final bool serial;
  final bool uvc;
  final CoreNetworkStatus? network;
  factory CoreStatus.fromJson(Map<String, dynamic> json) => CoreStatus(
    instanceId: json['instanceId'] as String?,
    generation: (json['generation'] as num?)?.toInt(),
    endpoints: json['endpoints'] is Map
        ? CoreEndpointStatus.fromJson(
            Map<String, dynamic>.from(json['endpoints'] as Map),
          )
        : const CoreEndpointStatus(),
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

class CoreEndpointStatus {
  const CoreEndpointStatus({
    this.hidEndpoint,
    this.serialEndpoint,
    this.uvcSocketPath,
    this.ncmIfname,
  });

  final String? hidEndpoint;
  final String? serialEndpoint;
  final String? uvcSocketPath;
  final String? ncmIfname;

  factory CoreEndpointStatus.fromJson(Map<String, dynamic> json) =>
      CoreEndpointStatus(
        hidEndpoint: json['hidEndpoint'] as String?,
        serialEndpoint: json['serialEndpoint'] as String?,
        uvcSocketPath: json['uvcSocketPath'] as String?,
        ncmIfname: json['ncmIfname'] as String?,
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

class CoreHidJobStatus {
  const CoreHidJobStatus({
    required this.jobId,
    required this.state,
    required this.completed,
    required this.total,
    this.error,
  });

  final String jobId;
  final String state;
  final int completed;
  final int total;
  final String? error;

  bool get isTerminal => const {
    'completed',
    'cancelled',
    'failed',
    'session_invalidated',
  }.contains(state);

  factory CoreHidJobStatus.fromJson(Map<String, dynamic> json) =>
      CoreHidJobStatus(
        jobId: json['jobId'] as String? ?? '',
        state: json['state'] as String? ?? 'unknown',
        completed: (json['completed'] as num?)?.toInt() ?? 0,
        total: (json['total'] as num?)?.toInt() ?? 0,
        error: json['error'] as String?,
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

class CoreClient implements CorePort {
  CoreClient(this._root);
  final RootShellService _root;
  static final shared = CoreClient(RootShellService.shared);
  static const socketPath = '/data/adb/usb_sub/usb.sock';

  Future<void> ping({Duration timeout = const Duration(seconds: 2)}) async {
    await _sendV2({
      'v': 2,
      'id': 'hello-${DateTime.now().microsecondsSinceEpoch}',
      'method': 'hello',
      'params': const <String, Object?>{},
    }, timeout: timeout);
  }

  /// Applies one Manager-owned immutable configuration snapshot through the
  /// v2 protocol. A retry must retain the exact requestId so Core can return
  /// its cached result rather than repeat a USB lifecycle transition.
  Future<CoreStatus> applyV2({
    required String managerInstanceId,
    required String requestId,
    required int revision,
    required String configPath,
    bool reconcile = false,
  }) async {
    final response = await _sendV2({
      'v': 2,
      'id': requestId,
      'method': reconcile ? 'reconcile' : 'apply',
      'params': {
        'managerInstanceId': managerInstanceId,
        'requestId': requestId,
        'revision': revision,
        'configPath': configPath,
      },
    });
    final result = response['result'];
    if (result is! Map) {
      throw CoreException(
        CoreErrorCode.unknown,
        'Core v2 apply response does not contain a status snapshot.',
      );
    }
    return CoreStatus.fromJson(Map<String, dynamic>.from(result));
  }

  @override
  Future<CoreStatus> getStatusV2({
    Duration timeout = const Duration(seconds: 2),
  }) async {
    final response = await _sendV2({
      'v': 2,
      'id': 'status-${DateTime.now().microsecondsSinceEpoch}',
      'method': 'status',
      'params': const <String, Object?>{},
    }, timeout: timeout);
    final result = response['result'];
    if (result is! Map) {
      throw CoreException(
        CoreErrorCode.unknown,
        'Core v2 status response does not contain a snapshot.',
      );
    }
    return CoreStatus.fromJson(Map<String, dynamic>.from(result));
  }

  @override
  Future<String> startHidBatchV2({
    required String coreInstanceId,
    required int generation,
    required List<String> strokes,
    required int intervalMs,
  }) async {
    if (coreInstanceId.isEmpty || generation < 0) {
      throw ArgumentError('A current Core session token is required.');
    }
    if (strokes.isEmpty ||
        strokes.length > 128 ||
        intervalMs < 0 ||
        intervalMs > 1000) {
      throw ArgumentError('Invalid HID job parameters.');
    }
    final id = 'hid-${DateTime.now().microsecondsSinceEpoch}';
    final response = await _sendV2({
      'v': 2,
      'id': id,
      'method': 'job.start',
      'params': {
        'type': 'hid_batch',
        'sessionToken': {
          'coreInstanceId': coreInstanceId,
          'generation': generation,
        },
        'strokes': strokes,
        'intervalMs': intervalMs,
      },
    });
    final result = response['result'];
    final jobId = result is Map ? result['jobId'] as String? : null;
    if (jobId == null || jobId.isEmpty) {
      throw CoreException(
        CoreErrorCode.unknown,
        'Core did not return a HID job id.',
      );
    }
    return jobId;
  }

  @override
  Future<CoreHidJobStatus> getHidJobStatusV2(String jobId) async {
    final response = await _sendV2({
      'v': 2,
      'id': 'hid-status-${DateTime.now().microsecondsSinceEpoch}',
      'method': 'job.status',
      'params': {'jobId': jobId},
    });
    return _hidJobResult(response);
  }

  @override
  Future<CoreHidJobStatus> cancelHidJobV2(String jobId) async {
    final response = await _sendV2({
      'v': 2,
      'id': 'hid-cancel-${DateTime.now().microsecondsSinceEpoch}',
      'method': 'job.cancel',
      'params': {'jobId': jobId},
    });
    return _hidJobResult(response);
  }

  CoreHidJobStatus _hidJobResult(Map<String, dynamic> response) {
    final result = response['result'];
    if (result is! Map) {
      throw CoreException(
        CoreErrorCode.unknown,
        'Core returned an invalid HID job result.',
      );
    }
    return CoreHidJobStatus.fromJson(Map<String, dynamic>.from(result));
  }

  @override
  Future<CoreImageProbe> probeImageV2(String path) async {
    if (!path.startsWith('/')) {
      throw ArgumentError.value(path, 'path', 'must be absolute');
    }
    final response = await _sendV2({
      'v': 2,
      'id': 'probe-${DateTime.now().microsecondsSinceEpoch}',
      'method': 'probe_image',
      'params': {'path': path},
    });
    final result = response['result'];
    if (result is! Map) {
      throw CoreException(
        CoreErrorCode.unknown,
        'Core v2 probe_image response does not contain image metadata.',
      );
    }
    return CoreImageProbe.fromJson(Map<String, dynamic>.from(result));
  }

  Future<Map<String, dynamic>> _sendV2(
    Map<String, Object?> request, {
    Duration timeout = const Duration(seconds: 22),
  }) async {
    final raw = await _sendRaw(jsonEncode(request), timeout: timeout);
    final line = raw
        .split(RegExp(r'\r?\n'))
        .map((value) => value.trim())
        .firstWhere(
          (value) => value.startsWith('{') && value.endsWith('}'),
          orElse: () => '',
        );
    if (line.isEmpty) {
      throw CoreException(
        CoreErrorCode.unavailable,
        'No valid v2 response from HyperUSB Core.',
      );
    }
    try {
      final decoded = jsonDecode(line);
      if (decoded is! Map) throw const FormatException('not an object');
      final response = Map<String, dynamic>.from(decoded);
      if (response['v'] != 2) throw const FormatException('unexpected version');
      if (response['ok'] != true) {
        final error = response['error'];
        if (error is Map) {
          final code = error['code']?.toString() ?? 'unknown';
          throw _mapError(code, error['message']?.toString());
        }
        throw CoreException(
          CoreErrorCode.unknown,
          'Core v2 returned an error.',
        );
      }
      return response;
    } on CoreException {
      rethrow;
    } catch (_) {
      throw CoreException(
        CoreErrorCode.unknown,
        'Core returned an invalid v2 JSON payload.',
      );
    }
  }

  Future<String> _sendRaw(String request, {required Duration timeout}) async {
    if (timeout <= Duration.zero) {
      throw CoreException(CoreErrorCode.timeout, 'Core request timed out.');
    }
    final responseTimeoutSeconds = (timeout.inMilliseconds / 1000).ceil().clamp(
      1,
      22,
    );
    final connectTimeoutSeconds = responseTimeoutSeconds.clamp(1, 10);
    final payload = RootShellService.shellQuote('$request\n');
    final socket = RootShellService.shellQuote(socketPath);
    final responsePrefix = RootShellService.shellQuote(
      '/data/adb/usb_sub/.client-response-fifo.',
    );
    try {
      final output = await _root.runRootCommand(
        // toybox nc's -q is a hard post-EOF deadline, not a half-close. An
        // Apply that rebuilds ConfigFS can legitimately take longer than one second.
        // Keep nc alive, block on a private FIFO, then terminate it as soon as
        // Core writes the first complete response. This avoids thousands of
        // 10ms file checks and sleep subprocesses during a slow Apply.
        '''
response_fifo=$responsePrefix\$\$
rm -f "\$response_fifo"
toybox mkfifo "\$response_fifo" || exit 1
printf %s $payload | toybox nc -q 30 -w $connectTimeoutSeconds -U $socket > "\$response_fifo" &
client_pid=\$!
response=\$(toybox timeout $responseTimeoutSeconds head -n 1 "\$response_fifo" 2>/dev/null || true)
kill "\$client_pid" 2>/dev/null || true
wait "\$client_pid" 2>/dev/null || true
rm -f "\$response_fifo"
printf '%s\n' "\$response"
''',
        timeout: timeout + const Duration(seconds: 3),
      );
      return output;
    } on RootShellException catch (error) {
      throw CoreException(CoreErrorCode.unavailable, error.message);
    }
  }

  CoreException _mapError(String value, [String? message]) {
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
      'request_conflict': CoreErrorCode.requestConflict,
      'stale_revision': CoreErrorCode.staleRevision,
      'unsupported_method': CoreErrorCode.unsupportedMethod,
      'internal_error': CoreErrorCode.internalError,
    };
    return CoreException(map[value] ?? CoreErrorCode.unknown, message ?? value);
  }
}
