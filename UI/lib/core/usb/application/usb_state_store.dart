import 'dart:async';

import '../domain/usb_system_state.dart';

class UsbStateStore {
  UsbStateStore(this._current);

  UsbSystemState _current;
  final _changes = StreamController<UsbSystemState>.broadcast();

  UsbSystemState get current => _current;
  Stream<UsbSystemState> get changes => _changes.stream;

  void publish(UsbSystemState value) {
    _current = value;
    _changes.add(value);
  }

  Future<void> dispose() => _changes.close();
}
