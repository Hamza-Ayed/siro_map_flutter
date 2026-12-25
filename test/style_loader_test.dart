import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:siro_gl/siro_gl.dart' as mgl;
import 'package:siro_map/siro_map.dart';
import 'package:siro_map/src/style_loader.dart';

const url = 'https://example.test/style-dark.json?v=1';
String style(String name) => '{"version":8,"name":"$name","layers":[]}';

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('siro_style_test'));
  tearDown(() => dir.deleteSync(recursive: true));

  // A long first wait by default, so a busy test machine does not turn a fast
  // server into a slow one.
  SiroStyleLoader loader(
    Future<http.Response> Function(http.Request) handler, {
    Duration firstWait = const Duration(seconds: 5),
    Duration checkInterval = Duration.zero,
    DateTime Function()? now,
  }) =>
      SiroStyleLoader(
        client: MockClient(handler),
        cacheDirectory: () async => dir,
        firstWait: firstWait,
        checkInterval: checkInterval,
        now: now,
        retryDelays: const [Duration(milliseconds: 10)],
      );

  Future<List<String>> resolve(SiroStyleLoader l, [String u = url]) =>
      l.resolve(u, fallback: () async => style('bundled')).toList();

  test('a fast server gives only the server style', () async {
    final l = loader((_) async => http.Response(style('server'), 200));
    expect(await resolve(l), [style('server')]);
  });

  test('a slow server: fallback first, then the server style', () async {
    final l = loader((_) async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
      return http.Response(style('server'), 200);
    }, firstWait: const Duration(milliseconds: 50));
    expect(await resolve(l), [style('bundled'), style('server')]);
  });

  test('a failed request is retried', () async {
    var calls = 0;
    final l = loader((_) async => ++calls == 1
        ? http.Response('busy', 503)
        : http.Response(style('server'), 200));
    expect(await resolve(l), [style('bundled'), style('server')]);
  });

  test('the saved copy is shown at once and refreshed for next time', () async {
    await resolve(loader((_) async => http.Response(style('old'), 200)));
    final l = loader((_) async => http.Response(style('new'), 200));
    expect(await resolve(l), [style('old')]);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(await resolve(l), [style('new')]);
  });

  test('a new version is downloaded; offline keeps the older copy', () async {
    await resolve(loader((_) async => http.Response(style('v1'), 200)));
    const v2 = 'https://example.test/style-dark.json?v=2';
    final online = loader((_) async => http.Response(style('v2'), 200));
    final offline = loader((_) async => throw const SocketException('offline'));
    expect(await resolve(offline, v2), [style('v1')]);
    expect(await resolve(online, v2), [style('v2')]);
  });

  test('a broken response is not saved', () async {
    final l = loader((_) async => http.Response('{"error":"x"}', 200));
    expect(await resolve(l), [style('bundled')]);
    expect(dir.listSync(recursive: true).whereType<File>(), isEmpty);
  });

  test('skips server check for 4 days, then refreshes via ETag', () async {
    var clock = DateTime(2026, 12, 25, 10, 0);
    var calls = 0;
    final l = loader(
      (req) async {
        calls++;
        if (req.headers['If-None-Match'] == '"v1"') {
          return http.Response('', 304);
        }
        return http.Response(style('v1'), 200, headers: {'etag': '"v1"'});
      },
      checkInterval: const Duration(days: 4),
      now: () => clock,
    );

    expect(await resolve(l), [style('v1')]);
    expect(calls, 1);

    // Day 2: still within 4 days -> zero network calls.
    clock = clock.add(const Duration(days: 2));
    expect(await resolve(l), [style('v1')]);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(calls, 1);

    // Day 4: checks server with If-None-Match -> 304 updates timestamp.
    clock = clock.add(const Duration(days: 2));
    expect(await resolve(l), [style('v1')]);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(calls, 2);

    // Stored file on disk is compressed/encrypted, not plain JSON.
    final files = dir.listSync(recursive: true).whereType<File>().toList();
    expect(files.length, 1);
    final raw = files.single.readAsBytesSync();
    expect(String.fromCharCodes(raw).contains('"layers"'), isFalse);
  });

  testWidgets('a slow older theme never overwrites the newer one', (tester) async {
    final light = Completer<http.Response>();
    SiroMap.debugStyleLoader = SiroStyleLoader(
      client: MockClient((r) async => r.url.path.contains('dark')
          ? http.Response(style('dark'), 200)
          : await light.future),
      cacheDirectory: () async => throw const FileSystemException('no disk'),
    );
    addTearDown(() => SiroMap.debugStyleLoader = null);

    Widget map(String u) => MaterialApp(
          home: SiroMap(
            apiKey: '',
            styleUrl: u,
            initialCameraPosition:
                const CameraPosition(target: mgl.LatLng(31.95, 35.93)),
          ),
        );

    await tester.pumpWidget(map('https://example.test/style.json'));
    await tester.pumpWidget(map('https://example.test/style-dark.json'));
    await tester.pumpAndSettle();
    light.complete(http.Response(style('light'), 200));
    await tester.pump(const Duration(seconds: 40));

    expect(tester.widget<mgl.SiroMap>(find.byType(mgl.SiroMap)).styleString,
        style('dark'));

    // There is no native map in tests, so disposing its view throws.
    await tester.pumpWidget(const SizedBox());
    tester.takeException();
  });
}
