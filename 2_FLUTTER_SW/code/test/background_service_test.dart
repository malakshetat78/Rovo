import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rovo_mobile/services/alert_sound.dart';
import 'package:rovo_mobile/services/background_service.dart';

void main() {
  const channel = MethodChannel('rovo/background');
  final calls = <Object?>[];
  var refuse = false;

  setUp(() {
    calls.clear();
    refuse = false;
    TestWidgetsFlutterBinding.ensureInitialized();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call.arguments);
          if (refuse) throw PlatformException(code: 'not_allowed');
          return null;
        });
  });

  test('runs while the link or a trip needs it, then stops', () async {
    var link = false, trip = false;
    final changes = ValueNotifier(0);
    BackgroundService(link: () => link, trip: () => trip).watch(changes);
    expect(calls, isEmpty); // nothing to keep running

    link = true;
    changes.value++;
    changes.value++; // for example a new report: no second start
    trip = true;
    changes.value++;
    link = false;
    changes.value++;
    trip = false;
    changes.value++;
    await pumpEventQueue();

    expect(calls, [
      {'link': true, 'trip': false},
      {'link': true, 'trip': true},
      {'link': false, 'trip': true},
      {'link': false, 'trip': false},
    ]);
  });

  test('a refused start is tried again at the next change', () async {
    final service = BackgroundService(link: () => true, trip: () => false);

    refuse = true;
    await service.update();
    refuse = false;
    await service.update();
    await service.update();

    expect(calls, hasLength(2));
  });

  test('a stop is sent even after a refused change', () async {
    var link = true, trip = false;
    final service = BackgroundService(link: () => link, trip: () => trip);
    await service.update();

    refuse = true;
    trip = true;
    await service.update();
    refuse = false;
    link = trip = false;
    await service.update();

    expect(calls.last, {'link': false, 'trip': false});
    expect(calls, hasLength(3));
  });

  testWidgets('knows when the screen is off', (tester) async {
    expect(AlertSound.screenHidden, isFalse);
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    expect(AlertSound.screenHidden, isTrue);
    for (final state in [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    expect(AlertSound.screenHidden, isFalse);
  });
}
