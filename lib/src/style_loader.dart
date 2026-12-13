// وظيفة الملف: جلب ستايل الخريطة من السيرفر مع حفظ آخر نسخة سليمة على الجهاز.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

/// Resolves a remote map style without ever replacing it with a stale or
/// wrong-theme copy when the network is only slow.
///
/// Order of preference:
/// 1. The copy saved on the device for this exact URL, shown at once while a
///    fresh one is downloaded for the next start.
/// 2. The server, waiting [firstWait].
/// 3. An older saved copy of the same style (another `v=`), or the bundled
///    fallback, while the download goes on; the server style follows as soon
///    as it arrives.
class SiroStyleLoader {
  SiroStyleLoader({
    http.Client? client,
    Future<Directory> Function()? cacheDirectory,
    this.firstWait = const Duration(seconds: 6),
    this.requestTimeout = const Duration(seconds: 30),
    this.retryDelays = const [
      Duration(seconds: 3),
      Duration(seconds: 10),
      Duration(seconds: 30),
      Duration(seconds: 60),
    ],
  })  : _client = client ?? http.Client(),
        _cacheDirectory = cacheDirectory ?? getApplicationSupportDirectory;

  final http.Client _client;
  final Future<Directory> Function() _cacheDirectory;
  final Duration firstWait;
  final Duration requestTimeout;
  final List<Duration> retryDelays;

  /// Emits the style JSON to show, then a better one if it arrives later.
  ///
  /// [fallback] supplies the bundled style used when nothing else is available.
  /// [isCancelled] stops the retries once the caller no longer wants [url].
  Stream<String> resolve(
    String url, {
    required Future<String> Function() fallback,
    bool Function()? isCancelled,
  }) async* {
    final cancelled = isCancelled ?? () => false;
    final saved = await _read(url);
    if (saved != null && saved.isForSameUrl) {
      unawaited(_fetch(url));
      yield saved.body;
      return;
    }

    final pending = _fetch(url);
    var body = await pending.timeout(firstWait, onTimeout: () => null);
    if (body != null) {
      yield body;
      return;
    }
    if (cancelled()) return;
    yield saved?.body ?? await fallback();

    body = await pending;
    for (final delay in retryDelays) {
      if (body != null || cancelled()) break;
      await Future<void>.delayed(delay);
      if (cancelled()) return;
      body = await _fetch(url);
    }
    if (body != null) yield body;
  }

  Future<String?> _fetch(String url) async {
    try {
      final res = await _client.get(Uri.parse(url)).timeout(requestTimeout);
      if (res.statusCode != 200) return null;
      final body = utf8.decode(res.bodyBytes);
      final style = jsonDecode(body);
      if (style is! Map || style['layers'] is! List) return null;
      await _write(url, body);
      return body;
    } catch (_) {
      return null;
    }
  }

  Future<File> _file(String url) async {
    final dir = await _cacheDirectory();
    final uri = Uri.parse(url);
    // One saved copy per style: a new `v=` replaces the old one.
    final query = Map<String, String>.of(uri.queryParameters)..remove('v');
    final key = _hash(uri.replace(queryParameters: query).toString());
    return File('${dir.path}/siro_styles/$key.style');
  }

  // First line: hash of the full URL (it may carry an API key, so the URL
  // itself is not written). The rest: the style.
  Future<_SavedStyle?> _read(String url) async {
    try {
      final text = await (await _file(url)).readAsString();
      final split = text.indexOf('\n');
      if (split < 0) return null;
      final body = text.substring(split + 1);
      jsonDecode(body);
      return _SavedStyle(body, text.substring(0, split) == _hash(url));
    } catch (_) {
      return null;
    }
  }

  Future<void> _write(String url, String body) async {
    try {
      final file = await _file(url);
      await file.parent.create(recursive: true);
      final part = File('${file.path}.part');
      await part.writeAsString('${_hash(url)}\n$body', flush: true);
      await part.rename(file.path);
    } catch (_) {
      // Without storage the style is simply downloaded again next time.
    }
  }

  static String _hash(String value) {
    var hash = 0x811c9dc5;
    for (final unit in value.codeUnits) {
      hash = ((hash ^ unit) * 0x01000193) & 0xffffffff;
    }
    return hash.toRadixString(16).padLeft(8, '0');
  }
}

class _SavedStyle {
  _SavedStyle(this.body, this.isForSameUrl);
  final String body;
  final bool isForSameUrl;
}
