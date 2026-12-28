import 'dart:async';
import 'dart:math';

/// Keeps the Bluetooth link to the device: after a lost link or a failed
/// attempt it tries again, until the user stops it.
class BleLinkKeeper {
  BleLinkKeeper(this._attempt);

  static const _delays = [2, 5, 10, 20, 30];

  /// One attempt to connect. True when connected.
  final Future<bool> Function() _attempt;

  Timer? _timer;
  bool _trying = false;
  int _failures = 0;

  /// True from the user's connect until the user's disconnect.
  bool wanted = false;

  static Duration delay(int failures) =>
      Duration(seconds: _delays[min(failures, _delays.length - 1)]);

  Future<void> start() async {
    wanted = true;
    _failures = 0;
    _timer?.cancel();
    await _try();
  }

  void stop() {
    wanted = false;
    _timer?.cancel();
  }

  void linkLost() {
    if (_trying) return; // the attempt itself fails and schedules the next one
    _schedule();
  }

  void _schedule() {
    _timer?.cancel();
    if (!wanted) return;
    _timer = Timer(delay(_failures), () => unawaited(_try()));
  }

  Future<void> _try() async {
    if (_trying) return;
    _trying = true;
    var connected = false;
    try {
      connected = await _attempt();
    } finally {
      _trying = false;
      if (connected) {
        _failures = 0;
      } else {
        _schedule();
        _failures++;
      }
    }
  }
}
