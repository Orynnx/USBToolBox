import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hyperusb_ui/core/daemon/root_shell_service.dart';
import 'package:hyperusb_ui/core/usb/infrastructure/runtime/ncm_script_installer.dart';

void main() {
  test(
    'installer rejects empty or CRLF script assets before root deployment',
    () {
      expect(
        () => NcmScriptInstaller.validateAsset(Uint8List(0)),
        throwsA(
          isA<RootShellException>().having(
            (error) => error.code,
            'code',
            'ncm_runtime_asset_missing',
          ),
        ),
      );
      expect(
        () =>
            NcmScriptInstaller.validateAsset(Uint8List.fromList([0x0d, 0x0a])),
        throwsA(
          isA<RootShellException>().having(
            (error) => error.code,
            'code',
            'ncm_runtime_asset_crlf',
          ),
        ),
      );
      expect(
        () =>
            NcmScriptInstaller.validateAsset(Uint8List.fromList([0x23, 0x0a])),
        returnsNormally,
      );
    },
  );
}
