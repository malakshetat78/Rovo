import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import 'signed_queue.dart';

/// Beacon batches: the car's positions, signed by the device
/// (backend-mobile-contract.md). They wait here until the backend has them.
/// They have their own database and uploader, so they never delay a report.
class BeaconQueue extends ChangeNotifier implements SignedQueue {
  BeaconQueue({this._databasePath});

  static final BeaconQueue instance = BeaconQueue();

  /// About 14 hours of driving, 5 MB.
  static const maxQueued = 5000;

  /// The backend refuses a batch after 14 days.
  static const _lifetime = Duration(days: 13);

  /// How long the phone keeps its own positions back after the last batch.
  static const _deviceSendsFor = Duration(days: 14);

  static final _prefix = ascii.encode('{"beacons":');

  final String? _databasePath;

  Future<Database>? _database;
  Map<String, int> _accepted = {};
  int waiting = 0;
  String? lastProblem;

  Future<Database> get _db => _database ??= _open();

  static bool isBatch(Uint8List line) =>
      line.length > _prefix.length &&
      listEquals(Uint8List.sublistView(line, 0, _prefix.length), _prefix);

  Future<Database> _open() async {
    final path =
        _databasePath ?? p.join(await getDatabasesPath(), 'rovo_beacons.db');

    return openDatabase(
      path,
      version: 1,
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE batches (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            device_id TEXT NOT NULL,
            msg_id TEXT NOT NULL,
            line BLOB NOT NULL,
            expires_at INTEGER NOT NULL,
            UNIQUE (device_id, msg_id)
          )
        ''');
        await db.execute('''
          CREATE TABLE devices (
            device_id TEXT PRIMARY KEY,
            accepted_at INTEGER NOT NULL
          )
        ''');
      },
    );
  }

  /// Stores the signed line exactly as received. Throws FormatException for a
  /// line that is not a batch.
  Future<EnqueueResult> store(Uint8List line) async {
    final envelope = jsonDecode(utf8.decode(line));
    final batch = envelope is Map<String, dynamic> ? envelope['beacons'] : null;
    final deviceId = envelope is Map ? envelope['sender'] : null;
    final msgId = envelope is Map ? envelope['msg_id'] : null;
    final utcMs = envelope is Map ? envelope['utc_ms'] : null;

    if (batch is! Map ||
        deviceId is! String ||
        msgId is! String ||
        utcMs is! int) {
      throw const FormatException('Invalid beacon batch');
    }

    final db = await _db;
    final result = await db.transaction<EnqueueResult>((txn) async {
      final stored = await txn.query(
        'batches',
        columns: ['line'],
        where: 'device_id = ? AND msg_id = ?',
        whereArgs: [deviceId, msgId],
      );

      if (stored.isNotEmpty) {
        return listEquals(stored.first['line'] as Uint8List, line)
            ? EnqueueResult.duplicate
            : EnqueueResult.conflict;
      }

      await txn.rawDelete(
        'DELETE FROM batches WHERE id NOT IN '
        '(SELECT id FROM batches ORDER BY id DESC LIMIT ?)',
        [maxQueued - 1],
      );
      await txn.insert('batches', {
        'device_id': deviceId,
        'msg_id': msgId,
        'line': line,
        'expires_at': utcMs + _lifetime.inMilliseconds,
      });
      return EnqueueResult.stored;
    });

    await _refresh();
    return result;
  }

  /// True while the backend accepts this device's own positions. The phone
  /// must not send positions for the same car then: mixed points hide a pass.
  bool deviceSends(String deviceId) {
    final accepted = _accepted[deviceId];

    return accepted != null &&
        DateTime.now().millisecondsSinceEpoch - accepted <
            _deviceSendsFor.inMilliseconds;
  }

  @override
  Future<void> cleanUp() async {
    final db = await _db;

    await db.delete(
      'batches',
      where: 'expires_at <= ?',
      whereArgs: [DateTime.now().millisecondsSinceEpoch],
    );
    await _refresh();
  }

  @override
  Future<QueuedLine?> nextQueued() async {
    final db = await _db;
    final rows = await db.query('batches', orderBy: 'id', limit: 1);

    if (rows.isEmpty) return null;

    return QueuedLine(
      id: rows.first['id'] as int,
      line: rows.first['line'] as Uint8List,
    );
  }

  /// The backend checked the signature, so the device is known to send its
  /// own positions. A repeated batch is answered as a duplicate there, so
  /// nothing is kept here.
  @override
  Future<void> markSent(int id, String result) async {
    final db = await _db;

    await db.transaction((txn) async {
      await txn.rawInsert(
        'INSERT OR REPLACE INTO devices (device_id, accepted_at) '
        'SELECT device_id, ? FROM batches WHERE id = ?',
        [DateTime.now().millisecondsSinceEpoch, id],
      );
      await txn.delete('batches', where: 'id = ?', whereArgs: [id]);
    });
    lastProblem = null;
    await _refresh();
  }

  @override
  Future<void> markRejected(int id, String result) async {
    final db = await _db;

    await db.delete('batches', where: 'id = ?', whereArgs: [id]);
    debugPrint('Device positions refused: $result');
    lastProblem = 'Position not shared. Check your car device is linked.';
    await _refresh();
  }

  @override
  Future<void> recordFailure(int id, String result) async {
    debugPrint('Device positions waiting: $result');
    lastProblem = result == 'no connection'
        ? 'Position not shared yet. Check your internet.'
        : 'Position not shared yet. ROVO will try again.';
    notifyListeners();
  }

  Future<void> _refresh() async {
    final db = await _db;
    final count = await db.rawQuery('SELECT COUNT(*) FROM batches');
    final devices = await db.query('devices');

    waiting = Sqflite.firstIntValue(count) ?? 0;
    _accepted = {
      for (final row in devices)
        row['device_id'] as String: row['accepted_at'] as int,
    };
    notifyListeners();
  }
}
