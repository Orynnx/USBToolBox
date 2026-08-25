import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:hyperusb_ui/core/usb/application/ports/runtime_ports.dart';

void main() {
  group('boundedTimeout', () {
    test('null deadline returns the preferred duration unchanged', () {
      expect(
        boundedTimeout(const Duration(seconds: 30), null),
        const Duration(seconds: 30),
      );
    });

    test('ample remaining time keeps the preferred duration', () {
      final deadline = DateTime.now().add(const Duration(minutes: 5));
      expect(
        boundedTimeout(const Duration(seconds: 30), deadline),
        const Duration(seconds: 30),
      );
    });

    test('tight remaining time truncates the preferred duration', () {
      final deadline = DateTime.now().add(const Duration(milliseconds: 800));
      final bounded = boundedTimeout(const Duration(seconds: 30), deadline);
      expect(bounded, lessThan(const Duration(seconds: 1)));
      expect(bounded, greaterThan(Duration.zero));
    });

    test('expired deadline fails fast instead of returning a timeout', () {
      final deadline = DateTime.now().subtract(const Duration(seconds: 1));
      expect(
        () => boundedTimeout(const Duration(seconds: 30), deadline),
        throwsA(isA<TimeoutException>()),
      );
      // 恰好到期同样视为过期。
      expect(
        () => boundedTimeout(
          const Duration(seconds: 30),
          DateTime.now(),
        ),
        throwsA(isA<TimeoutException>()),
      );
    });
  });

  group('ensureDeadline', () {
    test('null and future deadlines are no-ops', () {
      ensureDeadline(null);
      ensureDeadline(DateTime.now().add(const Duration(hours: 1)));
    });

    test('past deadlines throw immediately', () {
      expect(
        () => ensureDeadline(
          DateTime.now().subtract(const Duration(milliseconds: 1)),
        ),
        throwsA(isA<TimeoutException>()),
      );
    });
  });
}
