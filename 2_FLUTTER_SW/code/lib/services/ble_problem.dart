import 'package:flutter/services.dart';

/// A Bluetooth problem in words the driver can act on.
class BleProblem implements Exception {
  const BleProblem(
    this.message, {
    this.retry = true,
    this.needsPermission = false,
  });

  static const bluetoothOff = BleProblem('Bluetooth is off. Turn it on.');
  static const notFound = BleProblem(
    'Car device not found. Switch it on and move closer.',
  );
  static const notAllowed = BleProblem(
    'ROVO needs your permission. Allow "Nearby devices" in settings.',
    retry: false,
    needsPermission: true,
  );

  /// Up to Android 11 the phone asks for location to use Bluetooth.
  static const locationNotAllowed = BleProblem(
    'ROVO needs your permission. Allow "Location" in settings.',
    retry: false,
    needsPermission: true,
  );
  static const notSupported = BleProblem(
    'This phone has no Bluetooth support. Try another phone.',
    retry: false,
  );
  static const locationOff = BleProblem('Location is off. Turn it on.');
  static const failed = BleProblem(
    'Could not connect. Restart the car device.',
  );

  /// The plugin only tells these cases apart in the text of its error.
  factory BleProblem.from(Object error) {
    if (error is BleProblem) return error;
    if (error is PlatformException) {
      final text = error.message ?? '';
      if (text.startsWith('Permission ')) {
        return text.contains('LOCATION') ? locationNotAllowed : notAllowed;
      }
      if (text.startsWith('Location services')) return locationOff;
      if (text == 'Bluetooth must be turned on') return bluetoothOff;
    }
    return failed;
  }

  final String message;

  /// False when trying again would only ask the driver the same question.
  final bool retry;

  /// True when the driver can solve it on ROVO's page in the phone settings.
  final bool needsPermission;

  @override
  String toString() => message;
}
