import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../../application/ports/manager_runtime_ports.dart';
import '../../../daemon/root_shell_service.dart';

/// Deploys the immutable NCM root script atomically. Runtime configuration is
/// deliberately not part of this class, so installation can be verified and
/// reused without touching a live interface, route, or dnsmasq process.
class NcmScriptInstaller {
  NcmScriptInstaller(this._root);

  static const runtimeDirectory = '/data/adb/usb_sub/ncm';
  static const runtimeScript = '$runtimeDirectory/ncm_runtime.sh';

  final ShellPort _root;
  bool _verified = false;

  Future<void> ensureInstalled() async {
    if (_verified) return;
    final bytes = (await rootBundle.load(
      'assets/ncm/ncm_runtime.sh',
    )).buffer.asUint8List();
    validateAsset(bytes);
    final support = await getApplicationSupportDirectory();
    final staged = File('${support.path}/ncm-runtime-stage.sh');
    await staged.writeAsBytes(bytes, flush: true);
    final qRuntime = shellQuote(runtimeDirectory);
    final qScript = shellQuote(runtimeScript);
    final qStage = shellQuote(staged.path);
    await _root.runRootCommand(
      'mkdir -p $qRuntime && chmod 700 $qRuntime && '
      'if [ -f $qScript ] && cmp -s $qStage $qScript; then '
      'chmod 700 $qScript; else cp $qStage $qScript.new && '
      'chown 0:0 $qScript.new && chmod 700 $qScript.new && '
      'mv -f $qScript.new $qScript; fi',
    );
    _verified = true;
  }

  void invalidate() => _verified = false;

  static void validateAsset(Uint8List bytes) {
    if (bytes.isEmpty) {
      throw RootShellException(
        'ncm_runtime_asset_missing',
        'The bundled NCM runtime script is empty.',
      );
    }
    if (bytes.contains(0x0d)) {
      throw RootShellException(
        'ncm_runtime_asset_crlf',
        'The bundled NCM runtime script must use LF line endings.',
      );
    }
  }
}
