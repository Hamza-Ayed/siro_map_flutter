// وظيفة الملف: جلب ستايل الخريطة من السيرفر مع فحص دوري للتحديث وحفظ آخر نسخة سليمة بشكل مضغوط على الجهاز.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

/// Resolves a remote map style without ever replacing it with a stale or
/// wrong-theme copy when the network is only slow.
///
/// Order of preference:
/// 1. The copy saved on the device for this exact URL, shown at once
///    without redundant JSON parsing. If [checkInterval] has elapsed, a
///    lightweight conditional check refreshes it for the next start.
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
    this.checkInterval = const Duration(days: 4),
    DateTime Function()? now,
    this.retryDelays = const [
      Duration(seconds: 3),
      Duration(seconds: 10),
      Duration(seconds: 30),
      Duration(seconds: 60),
    ],
  })  : _client = client ?? http.Client(),
        _cacheDirectory = cacheDirectory ?? getApplicationSupportDirectory,
        _now = now ?? DateTime.now;

  static const MethodChannel _vault = MethodChannel('com.siro.siro_maps/style_vault');
  static const List<int> _magicNative = [0x53, 0x56, 0x30, 0x32]; // SV02 (AES-GCM)
  static const List<int> _magicDart = [0x53, 0x56, 0x30, 0x31]; // SV01 (gzip + keystream)
  static const int _fallbackKeySeed = 0x5349524F;

  final http.Client _client;
  final Future<Directory> Function() _cacheDirectory;
  final Duration firstWait;
  final Duration requestTimeout;
  final Duration checkInterval;
  final DateTime Function() _now;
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
      if (_now().difference(saved.checkedAt) >= checkInterval) {
        unawaited(_refreshIfNeeded(url, saved));
      }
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

  Future<void> _refreshIfNeeded(String url, _SavedStyle saved) async {
    try {
      final headers = <String, String>{};
      if (saved.etag.isNotEmpty) headers['If-None-Match'] = saved.etag;
      final res = await _client.get(Uri.parse(url), headers: headers).timeout(requestTimeout);
      if (res.statusCode == 304) {
        await _write(url, saved.body, saved.etag);
        return;
      }
      if (res.statusCode != 200) return;
      final body = utf8.decode(res.bodyBytes);
      final style = jsonDecode(body);
      if (style is! Map || style['layers'] is! List) return;
      final minified = jsonEncode(style);
      final etag = res.headers['etag'] ?? '';
      await _write(url, minified, etag);
    } catch (_) {}
  }

  Future<String?> _fetch(String url) async {
    try {
      final res = await _client.get(Uri.parse(url)).timeout(requestTimeout);
      if (res.statusCode != 200) return null;
      final body = utf8.decode(res.bodyBytes);
      final style = jsonDecode(body);
      if (style is! Map || style['layers'] is! List) return null;
      final minified = jsonEncode(style);
      final etag = res.headers['etag'] ?? '';
      await _write(url, minified, etag);
      return minified;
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

  // Header line: "<urlHash>|<checkedAtMs>|<etag>\n" followed by compact cached bytes.
  Future<_SavedStyle?> _read(String url) async {
    try {
      final bytes = await (await _file(url)).readAsBytes();
      final split = bytes.indexOf(0x0A); // '\n'
      if (split < 0) return null;

      final header = utf8.decode(bytes.sublist(0, split)).split('|');
      final urlHash = header[0];
      final checkedAtMs = header.length > 1 ? int.tryParse(header[1]) ?? 0 : 0;
      final etag = header.length > 2 ? header[2] : '';

      final payload = bytes.sublist(split + 1);
      final body = await _unseal(payload);
      if (body == null) return null;

      return _SavedStyle(
        body: body,
        isForSameUrl: urlHash == _hash(url),
        checkedAt: DateTime.fromMillisecondsSinceEpoch(checkedAtMs),
        etag: etag,
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> _write(String url, String body, String etag) async {
    try {
      final file = await _file(url);
      await file.parent.create(recursive: true);
      final safeEtag = etag.replaceAll('\n', '').replaceAll('|', '');
      final header = utf8.encode('${_hash(url)}|${_now().millisecondsSinceEpoch}|$safeEtag\n');
      final sealed = await _seal(body);
      final out = BytesBuilder(copy: false)
        ..add(header)
        ..add(sealed);
      final part = File('${file.path}.part');
      await part.writeAsBytes(out.takeBytes(), flush: true);
      await part.rename(file.path);
    } catch (_) {
      // Without storage the style is simply downloaded again next time.
    }
  }

  Future<Uint8List> _seal(String body) async {
    final gz = Uint8List.fromList(gzip.encode(utf8.encode(body)));
    try {
      final enc = await _vault.invokeMethod<Uint8List>('encrypt', {'data': gz});
      if (enc != null) {
        return Uint8List.fromList([..._magicNative, ...enc]);
      }
    } catch (_) {}
    return Uint8List.fromList([..._magicDart, ..._xorStream(gz)]);
  }

  Future<String?> _unseal(Uint8List payload) async {
    if (payload.length > 4 && _startsWith(payload, _magicNative)) {
      try {
        final dec = await _vault.invokeMethod<Uint8List>(
          'decrypt',
          {'data': Uint8List.sublistView(payload, 4)},
        );
        if (dec != null) return utf8.decode(gzip.decode(dec));
      } catch (_) {
        return null;
      }
    }
    if (payload.length > 4 && _startsWith(payload, _magicDart)) {
      final dec = _xorStream(Uint8List.sublistView(payload, 4));
      return utf8.decode(gzip.decode(dec));
    }
    // Legacy plain-text format fallback: validate once, then next refresh upgrades it.
    final legacy = utf8.decode(payload);
    jsonDecode(legacy);
    return legacy;
  }

  static bool _startsWith(Uint8List data, List<int> magic) =>
      data[0] == magic[0] && data[1] == magic[1] && data[2] == magic[2] && data[3] == magic[3];

  static Uint8List _xorStream(Uint8List input) {
    final out = Uint8List(input.length);
    var s = _fallbackKeySeed;
    for (var i = 0; i < input.length; i++) {
      s = (s * 1664525 + 1013904223) & 0xffffffff;
      out[i] = input[i] ^ ((s >> 16) & 0xff);
    }
    return out;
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
  _SavedStyle({
    required this.body,
    required this.isForSameUrl,
    required this.checkedAt,
    required this.etag,
  });

  final String body;
  final bool isForSameUrl;
  final DateTime checkedAt;
  final String etag;
}
