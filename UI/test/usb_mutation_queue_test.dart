import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:hyperusb_ui/core/usb/application/usb_mutation_queue.dart';

void main() {
  test('operations execute strictly in enqueue order', () async {
    final queue = UsbMutationQueue();
    final order = <String>[];

    // 第一个操作挂起期间第二个入队，仍必须等第一个完成后才开始。
    final firstGate = Completer<void>();
    final first = queue.enqueue(() async {
      order.add('a:start');
      await firstGate.future;
      order.add('a:end');
      return 'A';
    });
    final second = queue.enqueue(() async {
      order.add('b');
      return 'B';
    });
    await Future<void>.delayed(Duration.zero);
    expect(order, ['a:start'], reason: '后续操作不得在前面操作未完成时启动');

    firstGate.complete();
    expect(await first, 'A');
    expect(await second, 'B');
    expect(order, ['a:start', 'a:end', 'b']);
  });

  test('a failing operation never poisons the following ones', () async {
    final queue = UsbMutationQueue();
    final order = <String>[];

    final failing = queue.enqueue<int>(() async {
      order.add('boom');
      throw StateError('apply failed');
    });
    final healthy = queue.enqueue(() async {
      order.add('after');
      return 'ok';
    });

    await expectLater(failing, throwsStateError);
    expect(await healthy, 'ok');
    expect(order, ['boom', 'after']);
  });

  test('errors surface to the caller while the tail stays resolved', () async {
    final queue = UsbMutationQueue();
    await expectLater(
      queue.enqueue<void>(() => Future.error('first failure')),
      throwsA('first failure'),
    );
    // 连续失败同样逐次抛给各自调用方。
    await expectLater(
      queue.enqueue<void>(() => Future.error('second failure')),
      throwsA('second failure'),
    );
    final recovered = queue.enqueue(() async => 'recovered');
    expect(await recovered, 'recovered');
  });
}
