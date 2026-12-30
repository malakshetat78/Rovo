import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:rovo_mobile/services/ble_link_keeper.dart';

void main() {
  testWidgets('tries again with longer waits until connected', (tester) async {
    var attempts = 0;
    final keeper = BleLinkKeeper(() async => ++attempts == 4);

    await keeper.start();
    expect(attempts, 1);
    await tester.pump(const Duration(milliseconds: 1999));
    expect(attempts, 1);
    await tester.pump(const Duration(milliseconds: 1));
    expect(attempts, 2);
    await tester.pump(const Duration(seconds: 5));
    expect(attempts, 3);
    await tester.pump(const Duration(seconds: 10));
    expect(attempts, 4);

    await tester.pump(const Duration(minutes: 10));
    expect(attempts, 4); // connected: nothing more to try
  });

  testWidgets('a lost link is tried again soon, also after failures', (
    tester,
  ) async {
    var attempts = 0;
    final keeper = BleLinkKeeper(() async => ++attempts >= 3);

    await keeper.start();
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(seconds: 5));
    expect(attempts, 3);

    keeper.linkLost();
    await tester.pump(const Duration(seconds: 2));
    expect(attempts, 4);
  });

  testWidgets('stops when the user disconnects', (tester) async {
    var attempts = 0;
    final keeper = BleLinkKeeper(() async {
      attempts++;
      return false;
    });

    await keeper.start();
    keeper.stop();
    keeper.linkLost();
    await tester.pump(const Duration(minutes: 5));
    expect(attempts, 1);
    expect(keeper.wanted, isFalse);
  });

  testWidgets('a stop during an attempt schedules nothing', (tester) async {
    final running = Completer<bool>();
    var attempts = 0;
    final keeper = BleLinkKeeper(() {
      attempts++;
      return running.future;
    });

    unawaited(keeper.start());
    keeper.stop();
    running.complete(false);
    await tester.pump(const Duration(minutes: 5));
    expect(attempts, 1);
  });

  testWidgets('never runs two attempts at once', (tester) async {
    final running = Completer<bool>();
    var attempts = 0;
    final keeper = BleLinkKeeper(() {
      attempts++;
      return running.future;
    });

    unawaited(keeper.start());
    keeper.linkLost();
    unawaited(keeper.start());
    await tester.pump(const Duration(seconds: 5));
    expect(attempts, 1);
    running.complete(true);
    await tester.pump(const Duration(minutes: 5));
    expect(attempts, 1);
  });

  test('the wait never grows above 30 seconds', () {
    expect(BleLinkKeeper.delay(100), const Duration(seconds: 30));
  });
}
