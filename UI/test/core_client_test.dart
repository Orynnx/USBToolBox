import 'package:flutter_test/flutter_test.dart';
import 'package:hyperusb_ui/core/core_client.dart';
import 'package:hyperusb_ui/core/root_shell_service.dart';

class _OutputRootShell extends RootShellService {
  _OutputRootShell(this.output);

  final String output;

  @override
  Future<String> runRootCommand(
    String command, {
    Duration timeout = const Duration(seconds: 10),
  }) async => output;
}

class _SequenceRootShell extends RootShellService {
  _SequenceRootShell(this.outputs);

  final List<String> outputs;
  int calls = 0;

  @override
  Future<String> runRootCommand(
    String command, {
    Duration timeout = const Duration(seconds: 10),
  }) async => outputs[calls++];
}

void main() {
  test('CoreClient ignores su notices before a valid response', () async {
    final client = CoreClient(
      _OutputRootShell(
        'Magisk notice\n'
        'OK {"enabled":false}\n'
        'ERR invalid_command\n',
      ),
    );

    final status = await client.getNetworkStatus();

    expect(status.enabled, isFalse);
  });

  test('CoreClient keeps the first real response', () async {
    final client = CoreClient(_OutputRootShell('OK\nERR invalid_command\n'));

    await expectLater(client.ping(), completes);
  });

  test('setConfig retries an empty response with the same snapshot', () async {
    final root = _SequenceRootShell(['', 'OK\n']);
    final client = CoreClient(root);

    await client.setConfig('/data/adb/usb_sub/manager_config.json');

    expect(root.calls, 2);
  });
}
