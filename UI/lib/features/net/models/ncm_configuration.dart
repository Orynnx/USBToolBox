class NcmConfiguration {
  const NcmConfiguration({required this.deviceMac, required this.hostMac});

  final String deviceMac;
  final String hostMac;

  Map<String, dynamic> toJson() => {
    'enabled': true,
    'deviceMac': deviceMac,
    'hostMac': hostMac,
  };
}

class NcmIpConfiguration {
  const NcmIpConfiguration({
    required this.phoneIp,
    required this.computerIp,
    required this.dhcpEnabled,
  });

  final String phoneIp;
  final String computerIp;
  final bool dhcpEnabled;
}
