import 'usb_feature_config.dart';

sealed class UsbIntent {
  const UsbIntent();
}

class SetMasterEnabled extends UsbIntent {
  const SetMasterEnabled(this.enabled);
  final bool enabled;
}

class SetKeyboardEnabled extends UsbIntent {
  const SetKeyboardEnabled(this.enabled);
  final bool enabled;
}

class SetDiskEnabled extends UsbIntent {
  const SetDiskEnabled({required this.diskId, required this.enabled});
  final String diskId;
  final bool enabled;
}

class ClearEnabledDisks extends UsbIntent {
  const ClearEnabledDisks();
}

class SetSerialMode extends UsbIntent {
  const SetSerialMode(this.mode);
  final SerialMode mode;
}

class SetNcmEnabled extends UsbIntent {
  const SetNcmEnabled(this.enabled);
  final bool enabled;
}

class UpdateNcmConfig extends UsbIntent {
  const UpdateNcmConfig(this.config);
  final NcmDesiredConfig config;
}

class SetUvcEnabled extends UsbIntent {
  const SetUvcEnabled(this.enabled);
  final bool enabled;
}

class SetUvcSource extends UsbIntent {
  const SetUvcSource({required this.source, this.fileUri});
  final UvcSource source;
  final String? fileUri;
}

class SetUvcRotation extends UsbIntent {
  const SetUvcRotation(this.rotation);
  final int rotation;
}

class ReconcileUsb extends UsbIntent {
  const ReconcileUsb();
}
