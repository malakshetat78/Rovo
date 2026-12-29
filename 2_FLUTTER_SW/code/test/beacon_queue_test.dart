import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:rovo_mobile/services/beacon_queue.dart';
import 'package:rovo_mobile/services/beacon_service.dart';
import 'package:rovo_mobile/services/ble_delivery_processor.dart';
import 'package:rovo_mobile/services/device_message.dart';
import 'package:rovo_mobile/services/report_queue.dart';
import 'package:rovo_mobile/services/report_uploader.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Uint8List batch(int seq, {DateTime? at, bool detectorOn = true}) {
  final ms = (at ?? DateTime.now()).millisecondsSinceEpoch;

  return Uint8List.fromList(
    utf8.encode(
      '{"beacons":{"schema_version":1,"device_id":"car-a","boot_id":1,'
      '"batch_seq":$seq,"points":[[$ms,30.044400,31.235700,10.0,90.0,'
      '$detectorOn]]},"sender":"car-a","msg_id":"car-a-1-b$seq",'
      '"utc_ms":$ms,"signature":"ab"}',
    ),
  );
}

Uint8List report() => Uint8List.fromList(
  utf8.encode(
    '{"event":{"event_id":"car-a-1-1","device_id":"car-a","type":"pothole",'
    '"detected_at":"${DateTime.now().toUtc().toIso8601String()}"},'
    '"signature":"ab"}',
  ),
);

/// The device's BLE frames of one line: [id, id, index, count, ...bytes].
Iterable<Uint8List> frames(int id, Uint8List line) sync* {
  const size = 240;
  final count = (line.length / size).ceil();
  for (var i = 0; i < count; i++) {
    final end = (i + 1) * size < line.length ? (i + 1) * size : line.length;
    yield Uint8List.fromList([
      id >> 8,
      id & 255,
      i,
      count,
      ...line.sublist(i * size, end),
    ]);
  }
}

Position position() => Position(
  latitude: 30.0444,
  longitude: 31.2357,
  timestamp: DateTime.now(),
  accuracy: 3,
  altitude: 0,
  altitudeAccuracy: 0,
  heading: 90,
  headingAccuracy: 1,
  speed: 10,
  speedAccuracy: 1,
);

void main() {
  late String folder;
  late BeaconQueue queue;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() {
    folder = Directory.systemTemp.createTempSync('rovo_test').path;
    queue = BeaconQueue(databasePath: p.join(folder, 'beacons.db'));
  });

  ReportUploader uploader(int status, {List<http.Request>? sent}) =>
      ReportUploader(
        queue: queue,
        path: '/beacons/device',
        client: MockClient((request) async {
          sent?.add(request);
          return http.Response(
            '{"status":"accepted","code":"bad_signature"}',
            status,
          );
        }),
      );

  test('a batch and a report over Bluetooth reach their own queue', () async {
    final reports = ReportQueue(databasePath: p.join(folder, 'reports.db'));
    final acked = <int>[];
    final processor = BleDeliveryProcessor(
      persist: (line) =>
          saveDeviceMessage(line, reports: reports, beacons: queue),
      ack: (id) async => acked.add(id),
    );
    final positions = batch(1), hazard = report();

    for (final frame in [...frames(7, positions), ...frames(8, hazard)]) {
      await processor.accept(frame);
    }

    expect(acked, [7, 8]);
    expect((await queue.nextQueued())!.line, positions);
    expect((await reports.nextQueued())!.line, hazard);
    expect((await reports.recent()), hasLength(1));
  });

  test('a repeat is acknowledged, a changed batch is not', () async {
    final now = DateTime.now();

    expect(await queue.store(batch(1, at: now)), EnqueueResult.stored);
    expect(await queue.store(batch(1, at: now)), EnqueueResult.duplicate);
    expect(
      await queue.store(batch(1, at: now, detectorOn: false)),
      EnqueueResult.conflict,
    );
    expect(queue.waiting, 1);
  });

  test('a broken batch is not saved', () async {
    final broken = Uint8List.fromList(utf8.encode('{"beacons":{},"sender":1}'));

    expect(BeaconQueue.isBatch(broken), isTrue);
    expect(BeaconQueue.isBatch(report()), isFalse);
    await expectLater(queue.store(broken), throwsFormatException);
    expect(await queue.nextQueued(), isNull);
  });

  test('sends the exact bytes, in order, to the device address', () async {
    final sent = <http.Request>[], first = batch(1), second = batch(2);

    await queue.store(first);
    await queue.store(second);
    await uploader(201, sent: sent).run();

    expect(sent.map((r) => r.url.path), everyElement('/beacons/device'));
    expect(sent.map((r) => r.bodyBytes), [first, second]);
    expect(await queue.nextQueued(), isNull);
    expect(queue.waiting, 0);
  });

  test('keeps a batch while the server is down', () async {
    await queue.store(batch(1));
    final sender = uploader(503);
    await sender.run();
    sender.dispose();

    expect(await queue.nextQueued(), isNotNull);
    expect(queue.lastProblem, contains('not shared yet'));
    expect(queue.lastProblem, isNot(contains('503'))); // for the log only
    expect(queue.deviceSends('car-a'), isFalse);
  });

  test('a refused batch does not block the next one', () async {
    await queue.store(batch(1));
    await uploader(401).run();

    expect(await queue.nextQueued(), isNull);
    expect(queue.lastProblem, contains('not shared'));
    expect(queue.lastProblem, isNot(contains('bad_signature')));
    expect(queue.deviceSends('car-a'), isFalse);
  });

  test('a batch the server would find too old is dropped', () async {
    await queue.store(
      batch(1, at: DateTime.now().subtract(const Duration(days: 13))),
    );
    await queue.store(batch(2));
    await queue.cleanUp();

    expect(queue.waiting, 1);
  });

  test('a full queue drops the oldest batch', () async {
    await queue.store(batch(0));
    final db = await openDatabase(p.join(folder, 'beacons.db'));
    await db.rawInsert(
      '''
      WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n
        WHERE i < ?)
      INSERT INTO batches (device_id, msg_id, line, expires_at)
        SELECT 'car-a', 'old-' || i, x'00', 9000000000000 FROM n
      ''',
      [BeaconQueue.maxQueued - 1],
    );
    await queue.store(batch(9999));

    expect(queue.waiting, BeaconQueue.maxQueued);
    expect((await queue.nextQueued())!.line, [0]); // batch 0 is gone
  });

  test('the phone stops its own positions once the server took a '
      'batch, also after a restart', () async {
    final trip = BeaconService.forTest(queue, 'car-a')..addPosition(position());
    expect(trip.waitingCount, 1);

    await queue.store(batch(1));
    trip.addPosition(position());
    expect(trip.waitingCount, 2); // not checked by the server yet

    await uploader(201).run();
    trip.addPosition(position());
    expect(trip.waitingCount, 0);

    final reopened = BeaconQueue(databasePath: p.join(folder, 'beacons.db'));
    await reopened.cleanUp();
    expect(reopened.deviceSends('car-a'), isTrue);
    expect(reopened.deviceSends('car-b'), isFalse);

    final other = BeaconService.forTest(reopened, 'car-b')
      ..addPosition(position());
    expect(other.waitingCount, 1);
  });
}
