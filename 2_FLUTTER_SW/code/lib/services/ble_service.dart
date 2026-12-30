import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'beacon_queue.dart';
import 'ble_delivery_processor.dart';
import 'ble_link_keeper.dart';
import 'ble_problem.dart';
import 'device_message.dart';
import 'report_queue.dart';
import 'report_uploader.dart';

/// A hazard the user's own ECU just reported over Bluetooth. Shown at once,
/// with no Internet needed. It is the device's own detection, not a hazard
/// confirmed by other drivers or by the backend.
class EcuWarning {
  const EcuWarning({
    required this.type,
    required this.severity,
    required this.deviceId,
    required this.eventId,
    required this.detectedAt,
    required this.hasPosition,
  });

  final String type;
  final String? severity;
  final String deviceId;
  final String eventId;
  final String detectedAt;
  final bool hasPosition;

  /// A report is shown as a live warning only if it was detected this
  /// recently (either way, to allow for a small clock difference between the
  /// ECU's GNSS time and the phone). Older reports, for example a backlog the
  /// ECU kept while the phone was away, are saved and uploaded silently.
  static const freshFor = Duration(seconds: 60);

  bool isFresh(DateTime now) {
    final detected = DateTime.tryParse(detectedAt);
    if (detected == null) return false;
    return now.difference(detected).abs() <= freshFor;
  }

  /// Reads the event inside a signed report line (the bytes are not changed).
  static EcuWarning? fromReport(Uint8List bytes) {
    try {
      final envelope = jsonDecode(utf8.decode(bytes));
      if (envelope is! Map<String, dynamic>) return null;
      final event = envelope['event'];
      if (event is! Map<String, dynamic>) return null;
      final type = event['type'];
      final deviceId = event['device_id'];
      final eventId = event['event_id'];
      final detectedAt = event['detected_at'];
      if (type is! String ||
          deviceId is! String ||
          eventId is! String ||
          detectedAt is! String) {
        return null;
      }
      return EcuWarning(
        type: type,
        severity: event['severity'] as String?,
        deviceId: deviceId,
        eventId: eventId,
        detectedAt: detectedAt,
        hasPosition: event['gps_valid'] == true,
      );
    } on Object {
      return null;
    }
  }
}

/// BLE central for the ICVSP bench transport (firmware/ble/PROTOCOL.md).
/// No secure pairing/ownership handshake exists in firmware yet: not ready
/// for field deployment.
class BleService extends ChangeNotifier {
  BleService._();
  static final BleService instance = BleService._();

  static final Guid serviceId = Guid('7b100001-6a34-4c82-9b51-2f048e9a6300');
  static final Guid dataId = Guid('7b100002-6a34-4c82-9b51-2f048e9a6300');
  static final Guid ackId = Guid('7b100003-6a34-4c82-9b51-2f048e9a6300');

  final _warnings = StreamController<EcuWarning>.broadcast();

  /// New reports from the ECU, for the local warning screen.
  Stream<EcuWarning> get warnings => _warnings.stream;

  late final BleDeliveryProcessor _processor = BleDeliveryProcessor(
    // Saves the exact bytes. A conflict (same event_id, different bytes) is
    // not saved, so it must not be ACKed: the ECU keeps its copy.
    // The ECU keeps resending it; that is wanted, because a conflict means
    // an event_id was reused (an ECU bug) and must be visible, not dropped.
    persist: (bytes) async {
      final outcome = await saveDeviceMessage(
        bytes,
        reports: ReportQueue.instance,
        beacons: BeaconQueue.instance,
      );
      if (outcome == StoreOutcome.conflict) {
        debugPrint('BLE conflict: different message with a saved ID, no ACK');
        lastProblem = _notReceived;
        notifyListeners();
      }
      return outcome;
    },
    onStored: (bytes) {
      lastProblem = null; // the device's messages arrive again
      if (BeaconQueue.isBatch(bytes)) return;
      reportsReceived++;
      final warning = EcuWarning.fromReport(bytes);
      if (warning != null && warning.isFresh(DateTime.now())) {
        _warnings.add(warning);
      }
    },
    ack: (id) async {
      final characteristic = _ack;
      if (!connected || characteristic == null) {
        throw StateError('BLE disconnected before ACK');
      }
      await characteristic.write([
        (id >> 8) & 255,
        id & 255,
      ], withoutResponse: false);
      notifyListeners();
      ReportUploader.instance.kick(); // uploads later, when online
      ReportUploader.beacons.kick();
    },
  );
  StreamSubscription<List<ScanResult>>? _scanSubscription;
  StreamSubscription<List<int>>? _dataSubscription;
  StreamSubscription<BluetoothConnectionState>? _connectionSubscription;
  BluetoothDevice? _device;
  BluetoothCharacteristic? _ack;
  Completer<BluetoothDevice>? _found;
  Future<void> _serial = Future.value();

  static const _savedIdKey = 'ble_ecu_id';
  late final BleLinkKeeper _keeper = BleLinkKeeper(_connectOnce);

  /// The ECU the user connected to. Only this one is connected again: another
  /// car with a ROVO device may be closer.
  String? _ecuId;

  bool connecting = false;
  bool connected = false;
  int reportsReceived = 0;
  String? lastProblem;

  /// The driver refused a permission: the screen offers the phone settings.
  bool needsPermission = false;

  static const _notReceived =
      'A warning did not arrive. Move closer to the car device.';

  /// True while the app keeps the link: connected, or trying again.
  bool get active => _keeper.wanted;

  /// Connects to the nearest ECU and keeps the link until [disconnect].
  Future<void> connect() async {
    if (active) return;
    _ecuId = null;
    lastProblem = null;
    needsPermission = false;
    await _keeper.start();
  }

  /// At app start: goes back to the ECU the user was connected to.
  Future<void> resume() async {
    final preferences = await SharedPreferences.getInstance();
    final id = preferences.getString(_savedIdKey);
    if (id == null || active) return;
    _ecuId = id;
    await _keeper.start();
  }

  /// The user's disconnect: no more attempts, also after an app restart.
  Future<void> disconnect() async {
    _keeper.stop();
    lastProblem = null;
    needsPermission = false;
    final preferences = await SharedPreferences.getInstance();
    await preferences.remove(_savedIdKey);
    await _closeLink();
  }

  Future<bool> _connectOnce() async {
    if (connecting || connected) return connected;
    // Leftovers from a link that dropped by itself must not stay subscribed.
    if (_device != null ||
        _dataSubscription != null ||
        _connectionSubscription != null) {
      await _closeLink();
    }
    connecting = true;
    notifyListeners();
    try {
      if (!await FlutterBluePlus.isSupported) {
        throw BleProblem.notSupported;
      }
      await FlutterBluePlus.adapterState
          .where((state) => state == BluetoothAdapterState.on)
          .first
          .timeout(
            const Duration(seconds: 12),
            onTimeout: () => throw BleProblem.bluetoothOff,
          );

      final found = _found = Completer<BluetoothDevice>();
      found.future.ignore(); // the user may stop before it is awaited
      if (!active) throw StateError('Stopped');
      _scanSubscription = FlutterBluePlus.onScanResults.listen((results) {
        for (final result in results) {
          if (result.advertisementData.serviceUuids.contains(serviceId) &&
              (_ecuId == null || result.device.remoteId.str == _ecuId) &&
              !found.isCompleted) {
            found.complete(result.device);
            break;
          }
        }
      });
      await FlutterBluePlus.startScan(
        withServices: [serviceId],
        timeout: const Duration(seconds: 12),
      );
      final device = await found.future.timeout(
        const Duration(seconds: 13),
        onTimeout: () => throw BleProblem.notFound,
      );
      await FlutterBluePlus.stopScan();
      await _scanSubscription?.cancel();
      _scanSubscription = null;

      if (!active) throw StateError('Stopped');
      _device = device;
      await _connectWithRetry(device);
      _connectionSubscription = device.connectionState.listen((state) {
        if (state == BluetoothConnectionState.disconnected) {
          // The link dropped by itself: clean up exactly like a manual
          // disconnect, so the next connect does not add a second set of
          // listeners that would handle every fragment twice.
          unawaited(_closeLink().then((_) => _keeper.linkLost()));
        }
      });
      final services = await device.discoverServices();
      if (!identical(_device, device)) {
        throw StateError('The ECU disconnected during setup');
      }
      final service = services.where((s) => s.uuid == serviceId).firstOrNull;
      if (service == null) throw StateError('ICVSP service not found');
      final data = service.characteristics
          .where((c) => c.uuid == dataId)
          .firstOrNull;
      _ack = service.characteristics.where((c) => c.uuid == ackId).firstOrNull;
      if (data == null || _ack == null) {
        throw StateError('ICVSP report/ACK characteristics missing');
      }
      if (!data.properties.notify || !_ack!.properties.write) {
        throw StateError('Device BLE characteristics do not match protocol');
      }
      _processor.reset();
      _dataSubscription = data.onValueReceived.listen((value) {
        // Serialize SQLite commits and ACK writes: never ACK out of order.
        _serial = _serial
            .then((_) => _handleFragment(Uint8List.fromList(value)))
            .catchError((Object error, StackTrace stack) {
              debugPrint('BLE report rejected: $error');
              lastProblem = _notReceived;
              notifyListeners();
            });
      });
      connected = true;
      await data.setNotifyValue(true);
      if (!identical(_device, device)) {
        throw StateError('The ECU disconnected during setup');
      }
      lastProblem = null;
      _ecuId = device.remoteId.str;
      final preferences = await SharedPreferences.getInstance();
      if (active) await preferences.setString(_savedIdKey, _ecuId!);
    } catch (error) {
      debugPrint('BLE connection failed: $error');
      if (active) {
        final problem = BleProblem.from(error);
        lastProblem = problem.message;
        needsPermission = problem.needsPermission;
        if (!problem.retry) _keeper.stop();
      }
      await _closeLink();
    } finally {
      _found = null;
      connecting = false;
      notifyListeners();
    }
    return connected;
  }

  /// Android often fails a first BLE connect with GATT error 133 (a generic
  /// stack error, frequently right after a scan). Wait a moment after the
  /// scan and try up to three times before giving up.
  Future<void> _connectWithRetry(BluetoothDevice device) async {
    const attempts = 3;
    for (var attempt = 1; ; attempt++) {
      await Future<void>.delayed(const Duration(milliseconds: 600));
      try {
        await device.connect(timeout: const Duration(seconds: 12));
        return;
      } on Object catch (error) {
        debugPrint('BLE connect attempt $attempt/$attempts failed: $error');
        try {
          await device.disconnect(); // release the failed GATT client
        } on Object {
          // Nothing to release.
        }
        if (attempt >= attempts || !identical(_device, device)) rethrow;
      }
    }
  }

  Future<void> _handleFragment(Uint8List frame) async {
    try {
      await _processor.accept(frame);
    } on Object catch (error) {
      // Never ACK invalid fragments or failed SQLite writes.
      debugPrint('BLE report was not acknowledged: $error');
      lastProblem = _notReceived;
      notifyListeners();
    }
  }

  Future<void> _closeLink() async {
    final found = _found;
    if (found != null && !found.isCompleted) {
      found.completeError(StateError('Stopped'));
    }
    try {
      await FlutterBluePlus.stopScan();
    } on Exception {
      // Ignore scan stop if there was no active scan.
    }
    await _scanSubscription?.cancel();
    _scanSubscription = null;
    await _dataSubscription?.cancel();
    _dataSubscription = null;
    await _connectionSubscription?.cancel();
    _connectionSubscription = null;
    _processor.reset();
    final device = _device;
    _device = null;
    _ack = null;
    connected = false;
    if (device != null) {
      try {
        await device.disconnect();
      } on Exception {
        // Device might already be gone.
      }
    }
    notifyListeners();
  }
}
