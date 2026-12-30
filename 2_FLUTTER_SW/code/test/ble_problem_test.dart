import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rovo_mobile/services/ble_problem.dart';

void main() {
  PlatformException scanError(String message) =>
      PlatformException(code: 'startScan', message: message);

  test('a refused permission is explained and not tried again', () {
    final problem = BleProblem.from(
      scanError(
        'Permission android.permission.BLUETOOTH_SCAN required to scan devices',
      ),
    );
    expect(problem, BleProblem.notAllowed);
    expect(problem.retry, isFalse);
    expect(problem.needsPermission, isTrue);
  });

  test('Bluetooth or location switched off is explained and tried again', () {
    final bluetooth = BleProblem.from(scanError('Bluetooth must be turned on'));
    final location = BleProblem.from(
      scanError('Location services are required for Bluetooth scan'),
    );
    expect(bluetooth, BleProblem.bluetoothOff);
    expect(location, BleProblem.locationOff);
    expect(bluetooth.retry && location.retry, isTrue);
  });

  test('up to Android 11 a refused location is explained', () {
    final problem = BleProblem.from(
      scanError(
        'Permission android.permission.ACCESS_FINE_LOCATION '
        'required to scan devices',
      ),
    );
    expect(problem, BleProblem.locationNotAllowed);
    expect(problem.retry, isFalse);
    expect(problem.needsPermission, isTrue);
  });

  test('any other error never shows its technical text', () {
    final problem = BleProblem.from(StateError('GATT 133'));
    expect(problem, BleProblem.failed);
    expect('$problem', isNot(contains('133')));
  });

  test('a known problem is kept', () {
    expect(BleProblem.from(BleProblem.notFound), BleProblem.notFound);
  });
}
