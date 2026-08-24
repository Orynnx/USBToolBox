import 'dart:io';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'core_client.dart';
import 'root_shell_service.dart';
import '../usb/application/ports/manager_runtime_ports.dart';

class CoreInstallationStatus {
  const CoreInstallationStatus({
    required this.installed,
    required this.running,
    this.version,
  });
  final bool installed, running;
  final String? version;
}

/// Installs only the APK-bundled, current-source ARM64 Core. Replacement is
/// atomic and the old daemon is stopped with SIGTERM after PID verification.
class CoreDeploymentService implements DeploymentPort {
  CoreDeploymentService(this._root, this._client);
  final RootShellService _root;
  final CoreClient _client;
  static final shared = CoreDeploymentService(
    RootShellService.shared,
    CoreClient.shared,
  );
  static const directory = '/data/adb/usb_sub';
  static const binary = '$directory/hyperusbd';
  static const pidFile = '$directory/hyperusbd.pid';
  bool _verifiedInThisProcess = false;
  bool _startedDaemon = false;

  /// True only when the latest ensureReady call replaced or launched a Core
  /// process. Bootstrap forwards this explicit boundary even on first upgrade,
  /// before an instance id has ever been persisted by Manager.
  bool coreInstanceChangedDuringLastEnsure = false;

  Future<CoreInstallationStatus> getInstallationStatus() async {
    final installed =
        (await _root.runRootCommand(
          '[ -x ${RootShellService.shellQuote(binary)} ] && echo yes || true',
        )).trim() ==
        'yes';
    var running = false;
    try {
      await _client.ping();
      running = true;
    } catch (_) {}
    return CoreInstallationStatus(
      installed: installed,
      running: running,
      version: installed ? await getInstalledVersion() : null,
    );
  }

  Future<String?> getInstalledVersion() async {
    final result = await _root.runRootCommand(
      '${RootShellService.shellQuote(binary)} --version 2>/dev/null || true',
    );
    final version = result.trim();
    return version.isEmpty ? null : version;
  }

  /// Atomically replaces the daemon only when the APK-bundled binary differs.
  /// This prevents a stale installed Core from silently lacking newer protocol
  /// capabilities while avoiding an unnecessary daemon restart on every apply.
  Future<bool> deploy() async {
    final bytes = (await rootBundle.load(
      'assets/core/arm64-v8a/hyperusbd',
    )).buffer.asUint8List();
    if (bytes.isEmpty) {
      throw RootShellException(
        'core_asset_missing',
        'The ARM64 Core asset is empty.',
      );
    }
    final support = await getApplicationSupportDirectory();
    final staged = File('${support.path}/hyperusbd-stage');
    await staged.writeAsBytes(bytes, flush: true);
    final qDir = RootShellService.shellQuote(directory);
    final qBin = RootShellService.shellQuote(binary);
    final qStage = RootShellService.shellQuote(staged.path);
    final changed = await _root.runRootCommand(
      'mkdir -p $qDir && chmod 700 $qDir; if [ -x $qBin ] && cmp -s $qStage $qBin; then echo unchanged; else cp $qStage $qBin.new && chown 0:0 $qBin.new && chmod 755 $qBin.new && mv -f $qBin.new $qBin && echo changed; fi',
    );
    return changed.trim() == 'changed';
  }

  Future<void> start({bool probeExisting = true}) async {
    _startedDaemon = false;
    if (probeExisting) {
      try {
        await _client.ping(timeout: const Duration(seconds: 1));
        return;
      } catch (_) {}
    }
    final deadline = DateTime.now().add(const Duration(seconds: 6));
    for (var i = 0; DateTime.now().isBefore(deadline); i++) {
      // A just-terminated daemon can briefly retain the singleton flock while
      // its cleanup threads finish. If a launch exits during that window,
      // retry the launch itself; polling only the readiness handshake would never recover.
      _startedDaemon = await _launchDaemonIfAbsent() || _startedDaemon;
      // 首次探测不再无条件等待 250ms；之后逐步退避，仍保留原先约五秒的
      // 启动上限，兼容较慢的 root/文件系统环境。
      final delay = switch (i) {
        0 => const Duration(milliseconds: 40),
        1 => const Duration(milliseconds: 80),
        2 => const Duration(milliseconds: 160),
        _ => const Duration(milliseconds: 250),
      };
      final remainingBeforeDelay = deadline.difference(DateTime.now());
      if (remainingBeforeDelay <= Duration.zero) break;
      await Future<void>.delayed(
        delay < remainingBeforeDelay ? delay : remainingBeforeDelay,
      );
      try {
        final remaining = deadline.difference(DateTime.now());
        if (remaining <= Duration.zero) break;
        final probeTimeout = remaining < const Duration(seconds: 1)
            ? remaining
            : const Duration(seconds: 1);
        await _client.ping(timeout: probeTimeout).timeout(remaining);
        _startedDaemon = true;
        return;
      } catch (_) {}
    }
    throw RootShellException('core_start_failed', 'Core did not become ready.');
  }

  Future<bool> _launchDaemonIfAbsent() async {
    final qBin = RootShellService.shellQuote(binary);
    final qDeletedBin = RootShellService.shellQuote('$binary (deleted)');
    final qPid = RootShellService.shellQuote(pidFile);
    final output = await _root.runRootCommand(
      'running=; for proc_path in /proc/[0-9]*; do '
      'target=\$(readlink "\$proc_path/exe" 2>/dev/null || true); '
      'if [ "\$target" = $qBin ] || [ "\$target" = $qDeletedBin ]; then '
      'running=yes; break; fi; done; '
      'if [ -z "\$running" ]; then '
      'mkdir -p ${RootShellService.shellQuote(directory)}; '
      '(umask 077; setsid $qBin </dev/null >> ${RootShellService.shellQuote('$directory/hyperusbd.log')} 2>&1 & echo \$! > $qPid); '
      'echo started; fi',
    );
    return output.split(RegExp(r'\s+')).contains('started');
  }

  Future<void> stop() async {
    final qBin = RootShellService.shellQuote(binary);
    final qDeletedBin = RootShellService.shellQuote('$binary (deleted)');
    await _root.runRootCommand(
      // The PID file is advisory only. A daemon started by an older build or a
      // boot service may own the Unix socket without that file. Match the
      // resolved executable exactly so recovery cannot terminate an unrelated
      // process which merely contains "hyperusbd" in argv.
      'for proc_path in /proc/[0-9]*; do p=\${proc_path#/proc/}; target=\$(readlink "\$proc_path/exe" 2>/dev/null || true); if [ "\$target" = $qBin ] || [ "\$target" = $qDeletedBin ]; then kill -TERM "\$p" 2>/dev/null || true; for i in \$(seq 1 20); do [ -e "\$proc_path" ] || break; sleep 0.1; done; fi; done; rm -f ${RootShellService.shellQuote(pidFile)}',
    );
  }

  Future<bool> _hasReplacedDaemon() async {
    final qDeletedBin = RootShellService.shellQuote('$binary (deleted)');
    final result = await _root.runRootCommand(
      'for proc_path in /proc/[0-9]*; do target=\$(readlink "\$proc_path/exe" 2>/dev/null || true); if [ "\$target" = $qDeletedBin ]; then echo yes; break; fi; done',
    );
    return result.trim() == 'yes';
  }

  @override
  Future<void> ensureReady() async {
    coreInstanceChangedDuringLastEnsure = false;
    if (_verifiedInThisProcess) {
      try {
        await _client.ping();
        return;
      } catch (_) {
        _verifiedInThisProcess = false;
      }
    }
    final abi = (await _root.runRootCommand(
      'getprop ro.product.cpu.abi',
    )).trim();
    if (abi != 'arm64-v8a') {
      throw RootShellException(
        'unsupported_abi',
        'This APK currently bundles only arm64-v8a Core.',
      );
    }
    final changed = await deploy();
    // An earlier daemon can survive an atomic binary replacement when its PID
    // file is missing. A readiness handshake alone cannot prove that the
    // currently installed Core is executing.
    final replaced = changed || await _hasReplacedDaemon();
    if (replaced) await stop();
    // A known replacement has just stopped the old process. Probing its stale
    // socket would consume the readiness timeout before the first launch.
    await start(probeExisting: !replaced);
    coreInstanceChangedDuringLastEnsure = replaced || _startedDaemon;
    _verifiedInThisProcess = true;
  }

  Future<void> remove() async {
    await stop();
    await _root.runRootCommand(
      'rm -f ${RootShellService.shellQuote(binary)} ${RootShellService.shellQuote(pidFile)}',
    );
    _verifiedInThisProcess = false;
  }
}
