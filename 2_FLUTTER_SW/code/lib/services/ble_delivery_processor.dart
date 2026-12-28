import 'dart:typed_data';

import 'ble_report_assembler.dart';

/// What happened to a complete report handed to the phone's queue.
enum StoreOutcome { stored, alreadyStored, full, conflict }

/// Testable BLE -> durable SQLite -> ACK boundary (firmware/ble/PROTOCOL.md).
/// The transport ACK is only sent for bytes saved (or already saved). Any
/// storage error, full queue or ID conflict leaves the ECU as the owner.
class BleDeliveryProcessor {
  BleDeliveryProcessor({
    required this.persist,
    required this.ack,
    this.onStored,
    BleReportAssembler? assembler,
  }) : assembler = assembler ?? BleReportAssembler();

  final Future<StoreOutcome> Function(Uint8List) persist;
  final Future<void> Function(int transportId) ack;

  /// Called once per report that is new on this phone, right after it is
  /// saved and before the ACK, so the driver is warned even if the ACK write
  /// fails. A repeated delivery of a saved report does not call it.
  final void Function(Uint8List bytes)? onStored;
  final BleReportAssembler assembler;

  void reset() => assembler.reset();

  Future<bool> accept(Uint8List frame) async {
    final report = assembler.add(frame);
    if (report == null) return false;
    final outcome = await persist(report.bytes);
    if (outcome != StoreOutcome.stored &&
        outcome != StoreOutcome.alreadyStored) {
      return false;
    }
    if (outcome == StoreOutcome.stored) onStored?.call(report.bytes);
    await ack(report.transportId);
    return true;
  }
}
