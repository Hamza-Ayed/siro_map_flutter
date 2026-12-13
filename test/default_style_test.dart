import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:siro_map/siro_map.dart';
import 'package:siro_map/src/style_loader.dart';

void main() {
  testWidgets('without a styleUrl the map asks the server with the API key',
      (tester) async {
    final asked = <String>[];
    SiroMap.debugStyleLoader = SiroStyleLoader(
      client: MockClient((request) async {
        asked.add(request.url.toString());
        return http.Response('{"layers":[]}', 200);
      }),
      cacheDirectory: () async => throw UnsupportedError('no storage'),
    );
    addTearDown(() => SiroMap.debugStyleLoader = null);

    for (final type in [SiroMapType.light, SiroMapType.satellite]) {
      await tester.pumpWidget(MaterialApp(
        home: SiroMap(
          key: ValueKey(type),
          apiKey: 'test-key',
          mapType: type,
          initialCameraPosition:
              const CameraPosition(target: LatLng(31.95, 35.91), zoom: 12),
        ),
      ));
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)));
    }
    await tester.pumpWidget(const SizedBox());
    // The API key also starts telemetry; stop its timers before the test ends.
    await tester.runAsync(SiroTelemetryService.instance.dispose);

    expect(asked, [
      'https://map-saas.intaleqapp.com/style.json?api_key=test-key',
      'https://map-saas.intaleqapp.com/style-satellite.json?api_key=test-key',
    ]);
  });
}
