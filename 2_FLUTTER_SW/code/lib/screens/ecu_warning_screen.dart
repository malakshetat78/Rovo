import 'dart:async';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/app_colors.dart';
import '../services/ble_service.dart';

/// Local warning for a hazard the user's own ECU reported over Bluetooth.
/// Works with no Internet: nothing here waits for the backend. It says the
/// device detected it, not that the hazard is confirmed.
class EcuWarningScreen extends StatefulWidget {
  const EcuWarningScreen({super.key, required this.warning, this.playAlert});

  final EcuWarning warning;

  /// Plays the warning sound. Defaults to the bundled alert; tests pass a
  /// stub. `SystemSound.play(SystemSoundType.alert)` is NOT used: Flutter
  /// ignores it on Android and iOS, so the driver would hear nothing.
  final Future<void> Function()? playAlert;

  static const alertAsset = 'sounds/hazard_alert.wav';

  static Future<void> playBundledAlert() async {
    final player = AudioPlayer();
    try {
      await player.setReleaseMode(ReleaseMode.release);
      await player.setVolume(1);
      unawaited(player.onPlayerComplete.first.then((_) => player.dispose()));
      await player.play(AssetSource(alertAsset));
    } on Object catch (error) {
      debugPrint('Hazard alert sound failed: $error');
      await player.dispose();
    }
  }

  static String titleFor(String type) => switch (type) {
    'pothole' => 'Pothole',
    'speed_bump' => 'Speed bump',
    _ => 'Road hazard',
  };

  @override
  State<EcuWarningScreen> createState() => _EcuWarningScreenState();
}

class _EcuWarningScreenState extends State<EcuWarningScreen> {
  /// The driver should not have to touch the phone to clear a warning.
  static const _closeAfter = Duration(seconds: 10);

  Timer? _timer;

  @override
  void initState() {
    super.initState();
    unawaited((widget.playAlert ?? EcuWarningScreen.playBundledAlert)());
    unawaited(HapticFeedback.heavyImpact());
    _timer = Timer(_closeAfter, _closeThisWarning);
  }

  /// Closes THIS warning only. Navigator.maybePop would close whatever is on
  /// top, for example a newer warning pushed over this one.
  void _closeThisWarning() {
    if (!mounted) return;
    final route = ModalRoute.of(context);
    if (route == null || !route.isActive) return;
    if (route.isCurrent) {
      Navigator.of(context).pop();
    } else {
      Navigator.of(context).removeRoute(route);
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final w = widget.warning;
    final severity = w.severity == null ? '' : ', ${w.severity} severity';

    return Scaffold(
      backgroundColor: AppColors.navy,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(28),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 380),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    'YOUR DEVICE',
                    style: TextStyle(
                      color: AppColors.cream,
                      fontSize: 15,
                      letterSpacing: 3,
                    ),
                  ),
                  const SizedBox(height: 36),
                  const Icon(
                    Icons.warning_amber_rounded,
                    color: AppColors.coral,
                    size: 120,
                  ),
                  const SizedBox(height: 24),
                  Text(
                    '${EcuWarningScreen.titleFor(w.type)} detected',
                    key: const Key('ecu-warning-title'),
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      color: AppColors.cream,
                      fontSize: 30,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    'Slow down safely',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: AppColors.cream, fontSize: 22),
                  ),
                  const SizedBox(height: 28),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.cream,
                      borderRadius: BorderRadius.circular(24),
                    ),
                    child: Text(
                      'Detected by your device$severity. Not confirmed yet.',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: AppColors.navy,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (!w.hasPosition) ...[
                    const SizedBox(height: 12),
                    const Text(
                      'No position with this report',
                      style: TextStyle(color: Color(0xFF9AA8BA), fontSize: 13),
                    ),
                  ],
                  const SizedBox(height: 36),
                  SizedBox(
                    width: double.infinity,
                    height: 54,
                    child: ElevatedButton(
                      onPressed: () => Navigator.pop(context),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppColors.turquoise,
                        foregroundColor: AppColors.navy,
                        elevation: 0,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16),
                        ),
                      ),
                      child: const Text(
                        'Got it',
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
