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

Future<void> noSound() async {}

void main() {
  final pothole = {
    'type': 'pothole',
    'severity': 'medium',
    'device_id': 'ecu-1',
    'event_id': 'ecu-1-1-1',
    'detected_at': '2026-11-25T00:00:00.000Z',
    'gps_valid': false,
  };

  EcuWarning warningAt(String detectedAt, {String id = 'ecu-1-1-1'}) =>
      EcuWarning.fromReport(
        line({...pothole, 'detected_at': detectedAt, 'event_id': id}),
      )!;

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

  test('only a recent report is a live warning', () {
    final now = DateTime.utc(2026, 12, 28, 12);
    expect(warningAt('2026-12-28T11:59:30.000Z').isFresh(now), isTrue);
    // A small ECU/phone clock difference the other way is fine.
    expect(warningAt('2026-12-28T12:00:20.000Z').isFresh(now), isTrue);
    // A backlog report the ECU kept while the phone was away is not.
    expect(warningAt('2026-12-28T09:00:00.000Z').isFresh(now), isFalse);
    expect(warningAt('not a time').isFresh(now), isFalse);
  });

  testWidgets('shows the warning without any network call', (tester) async {
    var sounds = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: EcuWarningScreen(
          warning: EcuWarning.fromReport(line(pothole))!,
          playAlert: () async => sounds++,
        ),
      ),
    );
    expect(find.text('Pothole detected'), findsOneWidget);
    expect(
      find.textContaining('Not confirmed by other drivers yet'),
      findsOneWidget,
    );
    expect(find.text('The exact place is not known'), findsOneWidget);
    expect(sounds, 1);
    await tester.pump(const Duration(seconds: 11)); // closes by itself
  });

  testWidgets('each warning closes only itself, not a newer one on top', (
    tester,
  ) async {
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        home: const Scaffold(body: Text('home')),
      ),
    );

    void push(String id) => navigator.currentState!.push(
      MaterialPageRoute<void>(
        builder: (_) => EcuWarningScreen(
          key: Key(id),
          warning: warningAt('2026-12-28T12:00:00.000Z', id: id),
          playAlert: noSound,
        ),
      ),
    );

    push('first');
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 5));
    push('second');
    await tester.pumpAndSettle();

    // At 10 s the first warning's timer fires: it must remove itself only.
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('second')), findsOneWidget);
    expect(find.byKey(const Key('first')), findsNothing);

    // At 15 s the second closes, and the home screen stays.
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('second')), findsNothing);
    expect(find.text('home'), findsOneWidget);
  });
}
