import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'bundled NCM runtime script uses LF and passes POSIX shell syntax',
    () async {
      final script = _findScript();
      final bytes = await script.readAsBytes();

      expect(bytes, isNotEmpty);
      expect(
        bytes,
        isNot(contains(0x0d)),
        reason: 'Android shell assets must use LF',
      );

      final shell = await _findPosixShell();
      final result = await Process.run(shell, ['-n', script.path]);
      expect(
        result.exitCode,
        0,
        reason: 'sh -n failed:\n${result.stdout}\n${result.stderr}',
      );
    },
  );

  test(
    'NCM runtime records and removes only its allocated route resources',
    () async {
      final contents = await _findScript().readAsString();

      expect(contents, contains('choose_route_table()'));
      expect(contents, contains('choose_rule_priority()'));
      expect(contents, contains('route_table=%s'));
      expect(contents, contains('return_rule_priority=%s'));
      expect(contents, isNot(contains('ip route flush table')));
    },
  );
}

File _findScript() {
  for (final path in [
    'assets/ncm/ncm_runtime.sh',
    'UI/assets/ncm/ncm_runtime.sh',
  ]) {
    final candidate = File(path);
    if (candidate.existsSync()) return candidate;
  }
  throw StateError(
    'Unable to locate assets/ncm/ncm_runtime.sh from ${Directory.current.path}',
  );
}

Future<String> _findPosixShell() async {
  if (!Platform.isWindows) return 'sh';

  final candidates = <String>[
    r'C:\Program Files\Git\usr\bin\sh.exe',
    r'C:\Program Files\Git\bin\bash.exe',
    r'C:\Program Files (x86)\Git\usr\bin\sh.exe',
    r'C:\Program Files (x86)\Git\bin\bash.exe',
  ];
  for (final candidate in candidates) {
    if (File(candidate).existsSync()) return candidate;
  }

  for (final command in ['sh', 'bash']) {
    try {
      final result = await Process.run(command, ['--version']);
      if (result.exitCode == 0) return command;
    } on ProcessException {
      // Try the next candidate. Windows does not normally put Git's shell on PATH.
    }
  }
  throw StateError(
    'A POSIX shell is required to validate ncm_runtime.sh syntax.',
  );
}
