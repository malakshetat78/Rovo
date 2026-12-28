import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import 'ble_delivery_processor.dart';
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
    // enqueue saves the exact bytes; false means this event is already saved.
    persist: (bytes) async => await ReportQueue.instance.enqueue(bytes)
        ? StoreOutcome.stored
        : StoreOutcome.alreadyStored,
    onStored: (bytes) {
      final warning = EcuWarning.fromReport(bytes);
      if (warning != null) _warnings.add(warning);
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
      reportsReceived++;
      notifyListeners();
      ReportUploader.instance.kick(); // uploads later, when online
    },
  );
  StreamSubscription<List<ScanResult>>? _scanSubscription;
  StreamSubscription<List<int>>? _dataSubscription;
  StreamSubscription<BluetoothConnectionState>? _connectionSubscription;
  BluetoothDevice? _device;
  BluetoothCharacteristic? _ack;
  Future<void> _serial = Future.value();

  bool connecting = false;
  bool connected = false;
  int reportsReceived = 0;
  String? lastProblem;

  Future<void> connect() async {
    if (connecting || connected) return;
    connecting = true;
    lastProblem = null;
    notifyListeners();
    try {
      if (!await FlutterBluePlus.isSupported) {
        throw StateError('BLE is not available on this phone');
      }
      await FlutterBluePlus.adapterState
          .where((state) => state == BluetoothAdapterState.on)
          .first
          .timeout(const Duration(seconds: 12));

      final found = Completer<BluetoothDevice>();
      _scanSubscription = FlutterBluePlus.onScanResults.listen((results) {
        for (final result in results) {
          if (result.advertisementData.serviceUuids.contains(serviceId) &&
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
      final device = await found.future.timeout(const Duration(seconds: 13));
      await FlutterBluePlus.stopScan();
      await _scanSubscription?.cancel();
      _scanSubscription = null;

      _device = device;
      await _connectWithRetry(device);
      _connectionSubscription = device.connectionState.listen((state) {
        if (state == BluetoothConnectionState.disconnected) {
          connected = false;
          _ack = null;
          _processor.reset();
          notifyListeners();
        }
      });
      final services = await device.discoverServices();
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
              lastProblem = 'BLE report rejected: $error';
              notifyListeners();
            });
      });
      connected = true;
      await data.setNotifyValue(true);
    } catch (error) {
      lastProblem = 'Bluetooth connection failed: $error';
      await disconnect();
    } finally {
      connecting = false;
      notifyListeners();
    }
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
        if (attempt >= attempts) rethrow;
      }
    }
  }

  Future<void> _handleFragment(Uint8List frame) async {
    try {
      await _processor.accept(frame);
    } on Object catch (error) {
      // Never ACK invalid fragments or failed SQLite writes.
      lastProblem = 'BLE report was not acknowledged: $error';
      notifyListeners();
    }
  }

  Future<void> disconnect() async {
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
