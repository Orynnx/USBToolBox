class UsbFailure {
  const UsbFailure({
    required this.code,
    required this.stage,
    required this.message,
    this.retryable = false,
    this.rollbackFailure,
  });

  final String code;
  final String stage;
  final String message;
  final bool retryable;
  final UsbFailure? rollbackFailure;
}
