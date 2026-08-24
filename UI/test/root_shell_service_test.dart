import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hyperusb_ui/core/daemon/root_shell_service.dart';

void main() {
  test(
    'root command marker remains a separate line after printf output',
    () async {
      const marker = '__HYPERUSB_TEST_CODE:';
      final result = await Process.run(_shellExecutable(), [
        '-c',
        RootShellService.frameCommand('printf %s usb0', marker),
      ]);

      expect(result.exitCode, 0);
      expect(
        (result.stdout as String).split('\n'),
        containsAllInOrder(['usb0', '${marker}0']),
      );
    },
  );

  test('root command marker preserves the wrapped command exit code', () async {
    const marker = '__HYPERUSB_TEST_CODE:';
    final result = await Process.run(_shellExecutable(), [
      '-c',
      RootShellService.frameCommand('printf %s failure; exit 7', marker),
    ]);

    expect(result.exitCode, 0);
    expect(
      (result.stdout as String).split('\n'),
      containsAllInOrder(['failure', '${marker}7']),
    );
  });
}

String _shellExecutable() {
  if (!Platform.isWindows) return 'sh';
  const candidates = [
    r'C:\Program Files\Git\bin\sh.exe',
    r'C:\Program Files\Git\usr\bin\sh.exe',
    r'C:\Program Files (x86)\Git\bin\sh.exe',
  ];
  return candidates.firstWhere((path) => File(path).existsSync());
}
