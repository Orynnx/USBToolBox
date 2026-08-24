class UsbOperation {
  const UsbOperation({
    required this.id,
    required this.revision,
    required this.enqueuedAt,
    required this.deadline,
  });

  final String id;
  final int revision;
  final DateTime enqueuedAt;
  final DateTime deadline;
}
