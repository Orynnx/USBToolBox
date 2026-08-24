import 'dart:async';

/// Serializes configuration mutations while allowing data-plane work to remain
/// outside the queue. Errors never poison the following operation.
class UsbMutationQueue {
  Future<void> _tail = Future<void>.value();

  Future<T> enqueue<T>(Future<T> Function() operation) {
    final result = _tail.then((_) => operation());
    _tail = result.then<void>((_) {}, onError: (_, _) {});
    return result;
  }
}
