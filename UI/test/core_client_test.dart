import 'package:flutter_test/flutter_test.dart';
import 'package:hyperusb_ui/core/daemon/core_client.dart';
import 'package:hyperusb_ui/core/daemon/root_shell_service.dart';

class _OutputRootShell extends RootShellService {
  _OutputRootShell(this.output);

  final String output;
  String? command;
  Duration? timeout;

  @override
  Future<String> runRootCommand(
    String command, {
    Duration timeout = const Duration(seconds: 10),
  }) async {
    this.command = command;
    this.timeout = timeout;
    return output;
  }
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
        '{"v":2,"id":"status","ok":true,"result":'
        '{"instanceId":"core-1","generation":1,"state":"active",'
        '"storageLuns":[],"keyboard":false,"serial":false,"uvc":false}}\n',
      ),
    );

    final status =
        (await client.getStatusV2()).network ??
        const CoreNetworkStatus.disabled();

    expect(status.enabled, isFalse);
  });

  test('CoreClient keeps the first real response', () async {
    final client = CoreClient(
      _OutputRootShell(
        '{"v":2,"id":"hello","ok":true,"result":{}}\n'
        'ERR invalid_command\n',
      ),
    );

    await expectLater(client.ping(), completes);
  });

  test('CoreClient waits for one response without attempt polling', () async {
    final root = _OutputRootShell(
      '{"v":2,"id":"hello","ok":true,"result":{}}\n',
    );
    final client = CoreClient(root);

    await client.ping();

    expect(root.command, contains('toybox mkfifo'));
    expect(root.command, contains('toybox timeout 2 head -n 1'));
    expect(root.command, contains('toybox nc -q 30 -w 2'));
    expect(root.timeout, const Duration(seconds: 5));
    expect(root.command, isNot(contains('attempt=')));
    expect(root.command, isNot(contains('sleep 0.01')));
  });

  test('applyV2 parses a structured Core snapshot', () async {
    final client = CoreClient(
      _OutputRootShell(
        'notice\n'
        '{"v":2,"id":"op-1","ok":true,"result":'
        '{"instanceId":"core-1","generation":7,"state":"active",'
        '"storageLuns":[],"keyboard":true,"serial":false,"uvc":false}}\n',
      ),
    );

    final status = await client.applyV2(
      managerInstanceId: 'manager-1',
      requestId: 'op-1',
      revision: 1,
      configPath: '/data/adb/usb_sub/requests/op-1.json',
    );

    expect(status.instanceId, 'core-1');
    expect(status.generation, 7);
    expect(status.active, isTrue);
  });

  test('applyV2 maps Core structured errors', () async {
    final client = CoreClient(
      _OutputRootShell(
        '{"v":2,"id":"op-1","ok":false,"error":'
        '{"code":"stale_revision","message":"too old"}}\n',
      ),
    );

    await expectLater(
      client.applyV2(
        managerInstanceId: 'manager-1',
        requestId: 'op-1',
        revision: 1,
        configPath: '/data/adb/usb_sub/requests/op-1.json',
      ),
      throwsA(
        isA<CoreException>()
            .having((error) => error.code, 'code', CoreErrorCode.staleRevision)
            .having((error) => error.message, 'message', 'too old'),
      ),
    );
  });

  test(
    'applyV2 uses reconcile without changing the desired revision',
    () async {
      final root = _OutputRootShell(
        '{"v":2,"id":"reconcile-1","ok":true,"result":'
        '{"state":"active","storageLuns":[],"keyboard":false,'
        '"serial":false,"uvc":false}}\n',
      );
      final client = CoreClient(root);

      await client.applyV2(
        managerInstanceId: 'manager-1',
        requestId: 'reconcile-1',
        revision: 9,
        configPath: '/data/adb/usb_sub/requests/reconcile-1.json',
        reconcile: true,
      );

      expect(root.command, contains('"method":"reconcile"'));
      expect(root.command, contains('"revision":9'));
    },
  );

  test('probeImageV2 parses structured image metadata', () async {
    final root = _OutputRootShell(
      '{"v":2,"id":"probe-1","ok":true,"result":'
      '{"path":"/data/local/tmp/disk.img","sizeBytes":4096}}\n',
    );
    final client = CoreClient(root);

    final image = await client.probeImageV2('/data/local/tmp/disk.img');

    expect(image.path, '/data/local/tmp/disk.img');
    expect(image.sizeBytes, 4096);
    expect(root.command, contains('"method":"probe_image"'));
  });

  test('HID v2 job start and status use structured JSON responses', () async {
    final client = CoreClient(
      _SequenceRootShell([
        '{"v":2,"id":"hid-1","ok":true,"result":{"jobId":"hid-7"}}\n',
        '{"v":2,"id":"hid-status-1","ok":true,"result":'
            '{"jobId":"hid-7","state":"completed","completed":3,"total":3}}\n',
      ]),
    );

    final jobId = await client.startHidBatchV2(
      coreInstanceId: 'core-1',
      generation: 4,
      strokes: const ['A', 'B', 'C'],
      intervalMs: 10,
    );
    final status = await client.getHidJobStatusV2(jobId);

    expect(jobId, 'hid-7');
    expect(status.isTerminal, isTrue);
    expect(status.completed, 3);
  });
}
