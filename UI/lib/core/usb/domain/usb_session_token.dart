class UsbSessionToken {
  const UsbSessionToken({
    required this.coreInstanceId,
    required this.generation,
  });

  final String coreInstanceId;
  final int generation;

  Map<String, Object> toJson() => {
    'coreInstanceId': coreInstanceId,
    'generation': generation,
  };

  factory UsbSessionToken.fromJson(Map<String, Object?> json) =>
      UsbSessionToken(
        coreInstanceId: json['coreInstanceId'] as String? ?? '',
        generation: (json['generation'] as num?)?.toInt() ?? 0,
      );

  @override
  bool operator ==(Object other) =>
      other is UsbSessionToken &&
      other.coreInstanceId == coreInstanceId &&
      other.generation == generation;

  @override
  int get hashCode => Object.hash(coreInstanceId, generation);
}
