import 'dart:async';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/widgets.dart';

/// The warning sound. `SystemSound.play(SystemSoundType.alert)` is NOT used:
/// Flutter ignores it on Android and iOS, so the driver would hear nothing.
class AlertSound {
  AlertSound._();

  static const asset = 'sounds/hazard_alert.wav';

  static Future<void> play() async {
    final player = AudioPlayer();
    try {
      await player.setReleaseMode(ReleaseMode.release);
      await player.setVolume(1);
      unawaited(
        player.onPlayerComplete.first.then(
          (_) => player.dispose(),
          onError: (_) {}, // closed below, before the sound ended
        ),
      );
      await player.play(AssetSource(asset));
    } on Object catch (error) {
      debugPrint('Hazard alert sound failed: $error');
      await player.dispose();
    }
  }

  /// With the screen off, Flutter builds no screens until the app is opened
  /// again. A warning must then sound on its own, and its screen would come
  /// too late.
  static bool get screenHidden =>
      switch (WidgetsBinding.instance.lifecycleState) {
        AppLifecycleState.hidden ||
        AppLifecycleState.paused ||
        AppLifecycleState.detached => true,
        AppLifecycleState.resumed ||
        AppLifecycleState.inactive ||
        null => false,
      };
}
