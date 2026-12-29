import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Keeps the app working with the screen off, with an Android foreground
/// service (DriveService.kt) and its notification. It runs only while there is
/// a reason: the link to the device, or a trip.
class BackgroundService {
  BackgroundService({
    required this.link,
    required this.trip,
    this.channel = const MethodChannel('rovo/background'),
  });

  final bool Function() link;
  final bool Function() trip;
  final MethodChannel channel;

  /// What Android was last told. Null after a refusal: it may still be running.
  (bool, bool)? _running = (false, false);

  void watch(Listenable changes) {
    changes.addListener(update);
    update();
  }

  Future<void> update() async {
    final wanted = (link(), trip());
    if (wanted == _running) return;
    _running = wanted;

    try {
      await channel.invokeMethod<void>('update', {
        'link': wanted.$1,
        'trip': wanted.$2,
      });
    } on MissingPluginException {
      // Android only. Elsewhere the app works while it is open.
    } on PlatformException catch (error) {
      debugPrint('Background service: $error');
      if (_running == wanted) _running = null; // sent again at the next change
    }
  }
}
