import 'usb_feature_config.dart';

class DesiredUsbState {
  const DesiredUsbState({
    required this.schemaVersion,
    required this.managerInstanceId,
    required this.revision,
    required this.masterEnabled,
    required this.identity,
    required this.keyboard,
    required this.storage,
    required this.serial,
    required this.ncm,
    required this.uvc,
  });

  static const currentSchemaVersion = 1;

  final int schemaVersion;
  final String managerInstanceId;
  final int revision;
  final bool masterEnabled;
  final UsbDeviceIdentity identity;
  final KeyboardDesiredConfig keyboard;
  final StorageDesiredConfig storage;
  final SerialDesiredConfig serial;
  final NcmDesiredConfig ncm;
  final UvcDesiredConfig uvc;

  factory DesiredUsbState.initial({required String managerInstanceId}) =>
      DesiredUsbState(
        schemaVersion: currentSchemaVersion,
        managerInstanceId: managerInstanceId,
        revision: 0,
        masterEnabled: true,
        identity: const UsbDeviceIdentity(
          manufacturer: 'HyperUSB',
          product: 'HyperUSB Composite',
          serialNumber: '',
        ),
        keyboard: const KeyboardDesiredConfig(),
        storage: const StorageDesiredConfig(),
        serial: const SerialDesiredConfig(),
        ncm: const NcmDesiredConfig(),
        uvc: const UvcDesiredConfig(),
      );

  DesiredUsbState copyWith({
    int? revision,
    bool? masterEnabled,
    UsbDeviceIdentity? identity,
    KeyboardDesiredConfig? keyboard,
    StorageDesiredConfig? storage,
    SerialDesiredConfig? serial,
    NcmDesiredConfig? ncm,
    UvcDesiredConfig? uvc,
  }) => DesiredUsbState(
    schemaVersion: schemaVersion,
    managerInstanceId: managerInstanceId,
    revision: revision ?? this.revision,
    masterEnabled: masterEnabled ?? this.masterEnabled,
    identity: identity ?? this.identity,
    keyboard: keyboard ?? this.keyboard,
    storage: storage ?? this.storage,
    serial: serial ?? this.serial,
    ncm: ncm ?? this.ncm,
    uvc: uvc ?? this.uvc,
  );

  Map<String, Object?> toJson() => {
    'schemaVersion': schemaVersion,
    'managerInstanceId': managerInstanceId,
    'revision': revision,
    'masterEnabled': masterEnabled,
    'identity': identity.toJson(),
    'keyboard': keyboard.toJson(),
    'storage': storage.toJson(),
    'serial': serial.toJson(),
    'ncm': ncm.toJson(),
    'uvc': uvc.toJson(),
  };

  factory DesiredUsbState.fromJson(Map<String, Object?> json) {
    Map<String, Object?> section(String name) {
      final value = json[name];
      return value is Map
          ? Map<String, Object?>.from(value)
          : const <String, Object?>{};
    }

    final managerInstanceId = json['managerInstanceId'] as String?;
    if (managerInstanceId == null || managerInstanceId.isEmpty) {
      throw FormatException('desired_usb_state is missing managerInstanceId');
    }
    return DesiredUsbState(
      schemaVersion: (json['schemaVersion'] as num?)?.toInt() ?? 0,
      managerInstanceId: managerInstanceId,
      revision: (json['revision'] as num?)?.toInt() ?? 0,
      masterEnabled: json['masterEnabled'] != false,
      identity: UsbDeviceIdentity.fromJson(section('identity')),
      keyboard: KeyboardDesiredConfig.fromJson(section('keyboard')),
      storage: StorageDesiredConfig.fromJson(section('storage')),
      serial: SerialDesiredConfig.fromJson(section('serial')),
      ncm: NcmDesiredConfig.fromJson(section('ncm')),
      uvc: UvcDesiredConfig.fromJson(section('uvc')),
    );
  }
}
