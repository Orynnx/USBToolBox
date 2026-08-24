import 'dart:async';
import 'dart:convert';
import 'dart:io';
import '../usb/application/ports/manager_runtime_ports.dart';

enum RootState {
  unknown,
  unavailable,
  awaitingAuthorization,
  available,
  denied,
  failed,
}

class RootShellException implements Exception {
  RootShellException(this.code, this.message);
  final String code;
  final String message;
  @override
  String toString() => '$code: $message';
}

class _QueuedCommand {
  _QueuedCommand({
    required this.command,
    required this.completer,
    required this.timeout,
  });

  final String command;
  final Completer<String> completer;
  final Duration timeout;
}

/// 全局 Root Shell 调度服务
///
/// 采用常驻持久化 `su` 会话（Long-lived Root Shell）设计：
/// 仅在首次启动或会话断开时拉起 `su` 进程，后续命令通过标准 I/O 管道异步调度，
/// 消除每次执行命令反复 fork 进程和重复鉴权的性能开销。
class RootShellService implements ShellPort {
  /// 默认的应用级 Root 会话。所有未显式注入依赖的功能共用这一条
  /// 常驻 `su` 进程，避免页面之间重复鉴权、重复创建命令队列。
  static final shared = RootShellService();

  RootState state = RootState.unknown;

  static String shellQuote(String value) =>
      "'${value.replaceAll("'", "'\"'\"'")}'";

  /// Frames a command so the completion marker always starts on a new line.
  /// A root command is allowed to end with `printf %s`, so relying on its
  /// output to contain a trailing newline would merge the marker into data and
  /// make the queue wait until timeout.
  static String frameCommand(String command, String marker) =>
      '(\n$command\n) 2>&1\n'
      'hyperusb_exit_code=\$?\n'
      "printf '\\n%s%s\\n' ${shellQuote(marker)} \"\$hyperusb_exit_code\"";

  Process? _persistentShell;
  StreamSubscription<String>? _stdoutSub;
  final List<_QueuedCommand> _commandQueue = [];
  bool _isProcessingQueue = false;
  int _tokenCounter = 0;

  /// 当前正在执行命令的缓冲区与标记
  StringBuffer? _currentOutput;
  String? _currentMarker;
  String? _currentCommand;
  Completer<String>? _currentCompleter;
  Timer? _currentTimer;

  /// Read-only diagnostic for an attached debugger. It is never used to make
  /// lifecycle decisions or persisted outside the process.
  String? get debugCurrentCommand => _currentCommand;

  /// 检查 Root 可用性（若已建立健康会话且未指定 force，则直接复用缓存状态）
  Future<bool> probeRoot({
    Duration timeout = const Duration(seconds: 12),
    bool force = false,
  }) async {
    if (!Platform.isAndroid) {
      state = RootState.unavailable;
      return false;
    }
    if (!force && state == RootState.available && _persistentShell != null) {
      return true;
    }

    state = RootState.awaitingAuthorization;
    try {
      final shell = await _ensureShell(timeout: timeout);
      if (shell != null) {
        state = RootState.available;
        return true;
      }
      state = RootState.denied;
      return false;
    } on ProcessException {
      state = RootState.unavailable;
      return false;
    } on TimeoutException {
      state = RootState.denied;
      return false;
    } catch (_) {
      state = RootState.failed;
      return false;
    }
  }

  /// 确保获取可用的持久化 su 进程实例
  Future<Process?> _ensureShell({
    Duration timeout = const Duration(seconds: 12),
  }) async {
    if (_persistentShell != null) {
      return _persistentShell;
    }

    Process? process;
    try {
      final started = await Process.start('su', []).timeout(timeout);
      process = started;
      _persistentShell = started;

      // 监听标准输出并按行切分
      _stdoutSub = started.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(
            (line) => _onStdoutLine(started, line),
            onError: (Object error) {
              _handleShellError(
                started,
                RootShellException('shell_stream_error', '$error'),
              );
            },
            onDone: () => _onShellDone(started),
          );

      // 监听异常退出
      started.exitCode.then((_) => _onShellDone(started));

      // 发送一次 handshake 验证提权 uid
      final token = 'handshake_${_tokenCounter++}';
      final marker = '__HYPERUSB_EOF_${token}_CODE:';
      final completer = Completer<String>();

      _currentCompleter = completer;
      _currentMarker = marker;
      _currentCommand = '<root-handshake>';
      _currentOutput = StringBuffer();
      _currentTimer = Timer(timeout, () {
        if (!completer.isCompleted) {
          completer.completeError(
            RootShellException('root_timeout', 'Root authorization timed out.'),
          );
          _cleanupShell(expected: started);
        }
      });

      started.stdin.writeln(frameCommand('id', marker));
      await started.stdin.flush();

      final result = await completer.future;
      if (result.contains('uid=0')) {
        state = RootState.available;
        return started;
      } else {
        _cleanupShell(expected: started);
        return null;
      }
    } catch (_) {
      if (process != null) _cleanupShell(expected: process);
      rethrow;
    }
  }

  void _onStdoutLine(Process process, String line) {
    // stdout/exit callbacks can arrive after a replacement shell has already
    // been installed. Never let an old process complete the new process's
    // command or clear its protocol marker.
    if (!identical(_persistentShell, process)) return;
    if (_currentMarker != null && line.startsWith(_currentMarker!)) {
      final exitCodeStr = line.substring(_currentMarker!.length).trim();
      final exitCode = int.tryParse(exitCodeStr) ?? -1;
      final output = _currentOutput?.toString() ?? '';

      _currentTimer?.cancel();
      _currentTimer = null;
      final comp = _currentCompleter;
      _currentCompleter = null;
      _currentMarker = null;
      _currentCommand = null;
      _currentOutput = null;

      if (comp != null && !comp.isCompleted) {
        if (exitCode == 0) {
          comp.complete(output);
        } else {
          comp.completeError(
            RootShellException(
              'root_command_failed',
              output.trim().isEmpty ? 'exit code $exitCode' : output.trim(),
            ),
          );
        }
      }
      return;
    }

    if (_currentOutput != null) {
      if (_currentOutput!.isNotEmpty) {
        _currentOutput!.writeln();
      }
      _currentOutput!.write(line);
    }
  }

  void _onShellDone(Process process) {
    if (!identical(_persistentShell, process)) return;
    final completer = _currentCompleter;
    _clearCurrentCommand();
    _cleanupShell(expected: process);
    if (completer != null && !completer.isCompleted) {
      completer.completeError(
        RootShellException('shell_exited', 'The root shell exited.'),
      );
    }
    if (state == RootState.available) {
      state = RootState.unknown;
    }
  }

  void _handleShellError(Process process, RootShellException error) {
    if (!identical(_persistentShell, process)) return;
    final comp = _currentCompleter;
    _clearCurrentCommand();
    _cleanupShell(expected: process);
    if (comp != null && !comp.isCompleted) {
      comp.completeError(error);
    }
  }

  void _clearCurrentCommand() {
    _currentTimer?.cancel();
    _currentTimer = null;
    _currentCompleter = null;
    _currentMarker = null;
    _currentCommand = null;
    _currentOutput = null;
  }

  void _cleanupShell({Process? expected}) {
    final shell = _persistentShell;
    if (expected != null && !identical(shell, expected)) return;
    _clearCurrentCommand();
    _stdoutSub?.cancel();
    _stdoutSub = null;
    try {
      shell?.stdin.close();
      shell?.kill();
    } catch (_) {}
    _persistentShell = null;
  }

  /// 执行单条 Root 命令（通过持久会话队列异步执行）
  @override
  Future<String> runRootCommand(
    String command, {
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final completer = Completer<String>();
    _commandQueue.add(
      _QueuedCommand(command: command, completer: completer, timeout: timeout),
    );
    _processQueue();
    return completer.future;
  }

  Future<void> _processQueue() async {
    if (_isProcessingQueue || _commandQueue.isEmpty) return;
    _isProcessingQueue = true;

    while (_commandQueue.isNotEmpty) {
      final item = _commandQueue.removeAt(0);
      try {
        final shell = await _ensureShell(timeout: item.timeout);
        if (shell == null) {
          item.completer.completeError(
            RootShellException(
              'root_unavailable',
              'Root authorization was not granted.',
            ),
          );
          continue;
        }

        final token = 'cmd_${_tokenCounter++}';
        final marker = '__HYPERUSB_EOF_${token}_CODE:';

        _currentCompleter = item.completer;
        _currentMarker = marker;
        _currentCommand = item.command;
        _currentOutput = StringBuffer();
        _currentTimer = Timer(item.timeout, () {
          if (!item.completer.isCompleted) {
            item.completer.completeError(
              RootShellException('root_timeout', 'Root command timed out.'),
            );
            _cleanupShell(expected: shell);
          }
        });

        shell.stdin.writeln(frameCommand(item.command, marker));
        await shell.stdin.flush();

        await item.completer.future;
      } catch (error) {
        if (!item.completer.isCompleted) {
          item.completer.completeError(
            error is RootShellException
                ? error
                : RootShellException('root_command_failed', '$error'),
          );
        }
      }
    }

    _isProcessingQueue = false;
  }

  /// 启动独立的长生命周期子进程
  @override
  Future<Process> startRootProcess(String command) async {
    if (!await probeRoot()) {
      throw RootShellException(
        'root_unavailable',
        'Root authorization was not granted.',
      );
    }
    try {
      return await Process.start('su', ['-c', command]);
    } on ProcessException catch (error) {
      throw RootShellException('root_process_failed', error.message);
    }
  }

  /// 释放并清理所有持久化资源
  void dispose() {
    _cleanupShell();
    _commandQueue.clear();
  }
}
