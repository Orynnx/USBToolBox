enum SerialMode { off, user, shell }

enum NcmEgressMode { direct, clash }

enum UvcSource { back, front, screen, file }

class UsbDeviceIdentity {
  const UsbDeviceIdentity({
    required this.manufacturer,
    required this.product,
    required this.serialNumber,
  });

  final String manufacturer;
  final String product;
  final String serialNumber;

  Map<String, Object> toJson() => {
    'manufacturer': manufacturer,
    'product': product,
    'serialNumber': serialNumber,
  };

  factory UsbDeviceIdentity.fromJson(Map<String, Object?> json) =>
      UsbDeviceIdentity(
        manufacturer: json['manufacturer'] as String? ?? 'HyperUSB',
        product: json['product'] as String? ?? 'HyperUSB Composite',
        serialNumber: json['serialNumber'] as String? ?? '',
      );
}

class KeyboardDesiredConfig {
  const KeyboardDesiredConfig({this.enabled = false});

  final bool enabled;

  KeyboardDesiredConfig copyWith({bool? enabled}) =>
      KeyboardDesiredConfig(enabled: enabled ?? this.enabled);

  Map<String, Object> toJson() => {'enabled': enabled};

  factory KeyboardDesiredConfig.fromJson(Map<String, Object?> json) =>
      KeyboardDesiredConfig(enabled: json['enabled'] == true);
}

class StorageDesiredConfig {
  const StorageDesiredConfig({this.enabledDiskIds = const {}});

  final Set<String> enabledDiskIds;

  StorageDesiredConfig copyWith({Set<String>? enabledDiskIds}) =>
      StorageDesiredConfig(
        enabledDiskIds: Set.unmodifiable(enabledDiskIds ?? this.enabledDiskIds),
      );

  Map<String, Object> toJson() => {
    'enabledDiskIds': enabledDiskIds.toList(growable: false)..sort(),
  };

  factory StorageDesiredConfig.fromJson(Map<String, Object?> json) {
    final values = json['enabledDiskIds'];
    return StorageDesiredConfig(
      enabledDiskIds: values is List
          ? Set.unmodifiable(
              values.whereType<String>().where((id) => id.isNotEmpty),
            )
          : const {},
    );
  }
}

class SerialDesiredConfig {
  const SerialDesiredConfig({this.mode = SerialMode.off});

  final SerialMode mode;

  bool get enabled => mode != SerialMode.off;

  SerialDesiredConfig copyWith({SerialMode? mode}) =>
      SerialDesiredConfig(mode: mode ?? this.mode);

  Map<String, Object> toJson() => {'mode': mode.name};

  factory SerialDesiredConfig.fromJson(Map<String, Object?> json) =>
      SerialDesiredConfig(
        mode: SerialMode.values.firstWhere(
          (value) => value.name == json['mode'],
          orElse: () => SerialMode.off,
        ),
      );
}

class NcmDesiredConfig {
  const NcmDesiredConfig({
    this.enabled = false,
    this.deviceMac,
    this.hostMac,
    this.phoneIp = '192.168.42.129',
    this.computerIp = '192.168.42.2',
    this.dhcpEnabled = true,
    this.egressMode = NcmEgressMode.direct,
  });

  final bool enabled;
  final String? deviceMac;
  final String? hostMac;
  final String phoneIp;
  final String computerIp;
  final bool dhcpEnabled;
  final NcmEgressMode egressMode;

  NcmDesiredConfig copyWith({
    bool? enabled,
    String? deviceMac,
    String? hostMac,
    String? phoneIp,
    String? computerIp,
    bool? dhcpEnabled,
    NcmEgressMode? egressMode,
  }) => NcmDesiredConfig(
    enabled: enabled ?? this.enabled,
    deviceMac: deviceMac ?? this.deviceMac,
    hostMac: hostMac ?? this.hostMac,
    phoneIp: phoneIp ?? this.phoneIp,
    computerIp: computerIp ?? this.computerIp,
    dhcpEnabled: dhcpEnabled ?? this.dhcpEnabled,
    egressMode: egressMode ?? this.egressMode,
  );

  Map<String, Object?> toJson() => {
    'enabled': enabled,
    'deviceMac': deviceMac,
    'hostMac': hostMac,
    'phoneIp': phoneIp,
    'computerIp': computerIp,
    'dhcpEnabled': dhcpEnabled,
    'egressMode': egressMode.name,
  };

  factory NcmDesiredConfig.fromJson(Map<String, Object?> json) =>
      NcmDesiredConfig(
        enabled: json['enabled'] == true,
        deviceMac: json['deviceMac'] as String?,
        hostMac: json['hostMac'] as String?,
        phoneIp: json['phoneIp'] as String? ?? '192.168.42.129',
        computerIp: json['computerIp'] as String? ?? '192.168.42.2',
        dhcpEnabled: json['dhcpEnabled'] != false,
        egressMode: NcmEgressMode.values.firstWhere(
          (value) => value.name == json['egressMode'],
          orElse: () => NcmEgressMode.direct,
        ),
      );
}

class UvcDesiredConfig {
  const UvcDesiredConfig({
    this.enabled = false,
    this.source = UvcSource.back,
    this.fileUri,
    this.rotation = 0,
    this.outputProfileId = 'mjpeg-1280x720-30',
  });

  final bool enabled;
  final UvcSource source;
  final String? fileUri;
  final int rotation;
  final String outputProfileId;

  UvcDesiredConfig copyWith({
    bool? enabled,
    UvcSource? source,
    String? fileUri,
    int? rotation,
    String? outputProfileId,
  }) => UvcDesiredConfig(
    enabled: enabled ?? this.enabled,
    source: source ?? this.source,
    fileUri: fileUri ?? this.fileUri,
    rotation: rotation ?? this.rotation,
    outputProfileId: outputProfileId ?? this.outputProfileId,
  );

  Map<String, Object?> toJson() => {
    'enabled': enabled,
    'source': source.name,
    'fileUri': fileUri,
    'rotation': rotation,
    'outputProfileId': outputProfileId,
  };

  factory UvcDesiredConfig.fromJson(Map<String, Object?> json) =>
      UvcDesiredConfig(
        enabled: json['enabled'] == true,
        source: UvcSource.values.firstWhere(
          (value) => value.name == json['source'],
          orElse: () => UvcSource.back,
        ),
        fileUri: json['fileUri'] as String?,
        rotation: (json['rotation'] as num?)?.toInt() ?? 0,
        outputProfileId:
            json['outputProfileId'] as String? ?? 'mjpeg-1280x720-30',
      );
}
