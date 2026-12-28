import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rovo_mobile/screens/ecu_warning_screen.dart';
import 'package:rovo_mobile/services/ble_service.dart';

Uint8List line(Map<String, dynamic> event) => Uint8List.fromList(
  utf8.encode(
    jsonEncode({'event': event, 'sender': 'ecu-1', 'signature': 'ab'}),
  ),
);

void main() {
  final pothole = {
    'type': 'pothole',
    'severity': 'medium',
    'device_id': 'ecu-1',
    'event_id': 'ecu-1-1-1',
    'detected_at': '2026-11-25T00:00:00.000Z',
    'gps_valid': false,
  };

  test('reads the hazard from a signed report line', () {
    final w = EcuWarning.fromReport(line(pothole))!;
    expect(w.type, 'pothole');
    expect(w.severity, 'medium');
    expect(w.hasPosition, isFalse);
  });

  test('ignores bytes that are not a report', () {
    expect(EcuWarning.fromReport(Uint8List.fromList([1, 2, 3])), isNull);
    expect(EcuWarning.fromReport(line({'type': 'pothole'})), isNull);
  });

  testWidgets('shows the warning without any network call', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: EcuWarningScreen(warning: EcuWarning.fromReport(line(pothole))!),
      ),
    );
    expect(find.text('Pothole detected'), findsOneWidget);
    expect(find.textContaining('Not confirmed yet'), findsOneWidget);
    expect(find.text('No position with this report'), findsOneWidget);
    await tester.pump(const Duration(seconds: 11)); // closes by itself
  });
}
