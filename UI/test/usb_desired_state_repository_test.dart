import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hyperusb_ui/core/usb/domain/usb_desired_state.dart';
import 'package:hyperusb_ui/core/usb/infrastructure/persistence/json_desired_state_repository.dart';

void main() {
  test(
    'repository creates stable Manager metadata and atomically replaces desired state',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'hyperusb-desired-state-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final repository = JsonDesiredStateRepository(
        directory,
        newInstanceId: () => 'manager-test',
      );

      final initial = await repository.load();
      final next = initial.copyWith(revision: 1, masterEnabled: false);
      await repository.save(next);

      final reloaded = await repository.load();
      expect(reloaded.managerInstanceId, 'manager-test');
      expect(reloaded.revision, 1);
      expect(reloaded.masterEnabled, isFalse);
      expect(
        File(
          '${directory.path}${Platform.pathSeparator}desired_usb_state.json.new',
        ).existsSync(),
        isFalse,
      );
    },
  );

  test('repository rejects an unsupported state schema', () async {
    final directory = await Directory.systemTemp.createTemp(
      'hyperusb-desired-state-',
    );
    addTearDown(() => directory.delete(recursive: true));
    final repository = JsonDesiredStateRepository(
      directory,
      newInstanceId: () => 'manager-test',
    );
    final initial = await repository.load();
    final invalid = DesiredUsbState(
      schemaVersion: 99,
      managerInstanceId: initial.managerInstanceId,
      revision: initial.revision,
      masterEnabled: initial.masterEnabled,
      identity: initial.identity,
      keyboard: initial.keyboard,
      storage: initial.storage,
      serial: initial.serial,
      ncm: initial.ncm,
      uvc: initial.uvc,
    );

    expect(repository.save(invalid), throwsArgumentError);
  });
}
