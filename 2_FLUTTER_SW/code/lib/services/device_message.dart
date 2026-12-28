import 'dart:typed_data';

import 'beacon_queue.dart';
import 'ble_delivery_processor.dart';
import 'report_queue.dart';

/// Saves a line from the device in the queue it belongs to: a beacon batch
/// (positions) or a hazard report. The bytes are not changed.
Future<StoreOutcome> saveDeviceMessage(
  Uint8List line, {
  required ReportQueue reports,
  required BeaconQueue beacons,
}) async {
  final result = BeaconQueue.isBatch(line)
      ? await beacons.store(line)
      : await reports.store(line);

  return switch (result) {
    EnqueueResult.stored => StoreOutcome.stored,
    EnqueueResult.duplicate => StoreOutcome.alreadyStored,
    EnqueueResult.conflict => StoreOutcome.conflict,
  };
}
