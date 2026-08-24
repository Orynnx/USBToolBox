import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import '../../../core/usb/application/ports/manager_runtime_ports.dart';

/// The sole Manager-side owner of the Core-observed CDC endpoint. It keeps one long-lived
/// root reader and writer; individual terminal sends never reopen the endpoint.
class SerialEndpointService {
  static const _readerPid = '/data/local/tmp/hyperusb-serial-reader.pid';
  static const _writerPid = '/data/local/tmp/hyperusb-serial-writer.pid';
  SerialEndpointService(this._root);
  final ShellPort _root;
  final _received = StreamController<Uint8List>.broadcast();
  Process? _reader;
  Process? _writer;
  String? endpoint;
  Stream<Uint8List> get received => _received.stream;
  bool get isOpen => _reader != null && _writer != null;

  /// Opens the endpoint observed by Core for the current USB session.
  Future<void> open({required String? resolvedEndpoint}) async {
    if (isOpen) return;
    await _stopRemoteWorker(_readerPid, role: 'reader');
    await _stopRemoteWorker(_writerPid, role: 'writer');
    endpoint = resolvedEndpoint;
    if (endpoint == null || endpoint!.isEmpty) {
      throw StateError('Core did not report a CDC ACM endpoint');
    }
    await _verifyEndpoint(endpoint!);
    // The endpoint is derived only from a digits-only ConfigFS port number,
    // never from user input; nesting another shell quote here would turn its
    // quote characters into part of the filename in the worker shell.
    final path = endpoint!;
    // ttyGS is a terminal device, not a line-oriented file. Raw mode is
    // required for immediate byte delivery from the host (including data
    // that does not end in a newline) and prevents the device side from
    // echoing or transforming it.
    await _root.runRootCommand('stty -F ${shellQuote(path)} raw -echo -opost');
    // ttyGS can return EIO before the Windows COM handle is opened. Keep the
    // same root process and retry the endpoint instead of reporting it closed.
    final reader = await _startWorker(
      _readerPid,
      'while :; do cat $path 2>/dev/null; sleep 0.2; done',
      role: 'reader',
    );
    final writer = await _startWorker(
      _writerPid,
      'while :; do cat > $path 2>/dev/null; sleep 0.2; done',
      role: 'writer',
    );
    _reader = reader;
    _writer = writer;
    reader.stdout.listen(
      (bytes) => _received.add(Uint8List.fromList(bytes)),
      onDone: _clearReader,
    );
    reader.stderr.drain();
    writer.stderr.drain();
    reader.exitCode.then((_) => _clearReader());
    writer.exitCode.then((_) => _clearWriter());
  }

  Future<void> write(List<int> bytes) async {
    final writer = _writer;
    if (writer == null) throw StateError('serial endpoint is not open');
    writer.stdin.add(bytes);
    await writer.stdin.flush();
  }

  Future<void> close() async {
    final reader = _reader;
    final writer = _writer;
    _reader = null;
    _writer = null;
    endpoint = null;
    await _stopRemoteWorker(_readerPid, role: 'reader');
    await _stopRemoteWorker(_writerPid, role: 'writer');
    if (reader != null) {
      await reader.stdin.close();
      reader.kill();
    }
    if (writer != null) {
      await writer.stdin.close();
      writer.kill();
    }
  }

  Future<Process> _startWorker(
    String pidFile,
    String loop, {
    required String role,
  }) => _root.startRootProcess(
    // A dedicated session makes the worker PID a process-group leader, so a
    // close can terminate its currently-blocked `cat` child as well.
    'exec setsid env HYPERUSB_SERIAL_WORKER=${shellQuote(role)} '
    'sh -c ${shellQuote('echo \$\$ > $pidFile; exec sh -c ${shellQuote(loop)}')}',
  );

  Future<void> _stopRemoteWorker(String pidFile, {required String role}) async {
    final quoted = shellQuote(pidFile);
    final marker = shellQuote('HYPERUSB_SERIAL_WORKER=$role');
    await _root.runRootCommand(
      'if [ -r $quoted ]; then '
      'p=\$(cat $quoted); '
      'case \$p in *[!0-9]*|\'\') ;; *) '
      'if [ -r /proc/\$p/environ ] && '
      "tr '\\000' '\\n' < /proc/\$p/environ | grep -Fqx $marker; then "
      'kill -TERM -- -\$p 2>/dev/null || kill -TERM \$p 2>/dev/null || true; '
      'fi ;; esac; fi; rm -f $quoted',
    );
  }

  Future<void> _verifyEndpoint(String path) async {
    if (!RegExp(r'^/dev/ttyGS\d+$').hasMatch(path)) {
      throw ArgumentError.value(path, 'endpoint', 'must be a ttyGS endpoint');
    }
    final exists = (await _root.runRootCommand(
      'test -c ${shellQuote(path)} && echo ok || true',
    )).trim();
    if (exists != 'ok') {
      throw StateError('CDC ACM endpoint is unavailable: $path');
    }
  }

  void _clearReader() => _reader = null;
  void _clearWriter() => _writer = null;
}
