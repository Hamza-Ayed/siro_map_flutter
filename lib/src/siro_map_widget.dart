// وظيفة الملف: تنفيذ أو إعداد siro map widget ضمن هذا الجزء من المشروع.
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:siro_gl/siro_gl.dart' as mgl;
import 'siro_map_controller.dart';
import 'offline_service.dart';
import 'telemetry_service.dart';
import 'style_loader.dart';
import 'models/geometry.dart';
import 'models/types.dart';

/// A widget displaying an Siro map.
///
/// ## Drop-in replacement for `GoogleMap`
///
/// ```dart
/// // Before (Google Maps Flutter)
/// GoogleMap(
///   initialCameraPosition: CameraPosition(target: LatLng(33.5, 36.2), zoom: 14),
///   markers: _markers,
///   onMapCreated: (ctrl) => _controller = ctrl,
/// )
///
/// // After (Siro Maps)
/// SiroMap(
///   apiKey: 'YOUR_KEY',
///   initialCameraPosition: CameraPosition(target: LatLng(33.5, 36.2), zoom: 14),
///   markers: _markers,
///   onMapCreated: (ctrl) => _controller = ctrl,
/// )
/// ```
///
/// All overlay collections ([markers], [polylines], [circles], [polygons])
/// are **declarative**: just call `setState` with a new `Set` and the map
/// will reconcile additions, updates, and removals automatically.
class SiroMap extends StatefulWidget {
  const SiroMap({
    super.key,
    required this.apiKey,
    required this.initialCameraPosition,
    this.mapType = SiroMapType.normal,
    this.styleUrl,
    this.markers = const {},
    this.polylines = const {},
    this.circles = const {},
    this.polygons = const {},

    this.onLongPress,
    this.onMapCreated,
    this.onStyleLoaded,
    this.onTap,
    this.onCameraMove,
    this.onCameraMoveStarted,
    this.onCameraIdle,
    this.myLocationEnabled = false,
    this.myLocationButtonEnabled = false,
    this.zoomControlsEnabled = false,
    this.compassEnabled = false,
    this.rotateGesturesEnabled = true,
    this.scrollGesturesEnabled = true,
    this.tiltGesturesEnabled = true,
    this.zoomGesturesEnabled = true,
    this.autoCache = false,
    this.minMaxZoomPreference = MinMaxZoomPreference.unbounded,
    this.cameraTargetBounds = CameraTargetBounds.unbounded,
  });

  // ── Required ───────────────────────────────────────────────

  /// Your Siro Maps API key.
  final String apiKey;

  /// Starting camera position (target + zoom).
  final CameraPosition initialCameraPosition;

  // ── Map style ──────────────────────────────────────────────

  /// Base tile style. Ignored when [styleUrl] is provided.
  final SiroMapType mapType;

  /// Override with a custom MapLibre style URL.
  final String? styleUrl;

  /// Automatically download tiles around the camera center when idle.
  final bool autoCache;

  // ── Overlays (declarative — mirrors GoogleMap) ─────────────

  final Set<Marker> markers;
  final Set<Polyline> polylines;
  final Set<Circle> circles;
  final Set<Polygon> polygons;

  // ── Lifecycle callbacks ────────────────────────────────────

  /// Called once the map is ready. Use [SiroMapController] for all operations.
  final MapCreatedCallback? onMapCreated;

  /// Note: If this callback returns a Future, the widget will await it before
  /// adding declarative markers and polylines.
  final Function()? onStyleLoaded;

  // ── Interaction callbacks ──────────────────────────────────

  /// Called when the user taps the map (not on a marker).
  final ArgumentCallback<mgl.LatLng>? onTap;

  /// Called on a long-press on the map.
  final ArgumentCallback<mgl.LatLng>? onLongPress;

  /// Called repeatedly while the camera is moving.
  final CameraPositionCallback? onCameraMove;

  /// Called when the camera starts moving.
  final VoidCallback? onCameraMoveStarted;

  /// Called when the camera becomes idle.
  final VoidCallback? onCameraIdle;

  // ── UI controls ────────────────────────────────────────────

  final bool myLocationEnabled;
  final bool myLocationButtonEnabled;
  final bool zoomControlsEnabled;
  final bool compassEnabled;

  // ── Gesture controls ───────────────────────────────────────

  final bool rotateGesturesEnabled;
  final bool scrollGesturesEnabled;
  final bool tiltGesturesEnabled;
  final bool zoomGesturesEnabled;

  // ── Camera constraints ─────────────────────────────────────

  final MinMaxZoomPreference minMaxZoomPreference;
  final CameraTargetBounds cameraTargetBounds;

  /// Replaces the downloader of remote styles in tests.
  @visibleForTesting
  static SiroStyleLoader? debugStyleLoader;

  @override
  State<SiroMap> createState() => _SiroMapState();
}

class _SiroMapState extends State<SiroMap> {
  SiroMapController? _controller;
  bool _isCameraMoving = false;
  String? _styleString;
  bool _isLoadingStyle = true;
  bool _isNativeStyleLoaded = false;

  /// Bumped on every style request; a slower, older request is discarded.
  int _styleRequest = 0;

  @override
  void initState() {
    super.initState();
    if (widget.apiKey.isNotEmpty) {
      SiroTelemetryService.instance.initialize(apiKey: widget.apiKey);
    }
    _loadStyle();
  }

  Future<void> _loadStyle() async {
    final request = ++_styleRequest;
    bool isStale() => !mounted || request != _styleRequest;
    try {
      final url = _resolvedStyleUrl;
      print("🔥 [SiroMap] Resolving style: $url");

      final isRemote = url.startsWith('http://') || url.startsWith('https://');
      final wantsSatellite = widget.mapType == SiroMapType.satellite ||
          url.contains('theme=satellite');

      if (isRemote) {
        // `theme=satellite` API links are served by the published hybrid style.
        final remote =
            wantsSatellite ? _serverStyle('style-satellite.json') : url;
        final loader = SiroMap.debugStyleLoader ?? SiroStyleLoader();
        await for (final style in loader.resolve(
          remote,
          fallback: () => _bundledStyle(_fallbackAsset(remote)),
          isCancelled: isStale,
        )) {
          if (isStale()) return;
          print("🔥 [SiroMap] Applying style (${style.length} bytes)");
          _applyStyle(style);
        }
        return;
      }

      final style = await _localStyle(url);
      if (!isStale()) _applyStyle(style);
    } catch (e) {
      print("❌ [SiroMap] Failed to load style: $e");
      if (!isStale() && _styleString == null) _applyStyle('about:blank');
    }
  }

  void _applyStyle(String style) {
    setState(() {
      // A different style drops the native overlays until it has loaded.
      if (style != _styleString) _isNativeStyleLoaded = false;
      _styleString = style;
      _isLoadingStyle = false;
    });
  }

  /// The basic bundled style closest to [url], for a start with no network.
  String _fallbackAsset(String url) {
    if (url.contains('satellite')) return 'style-satellite.json';
    if (widget.mapType == SiroMapType.terrain || url.contains('terrain')) {
      return 'style-3d-terrain.json';
    }
    final isDark = url.contains('dark') ||
        url.contains('night') ||
        url.contains('obsidian');
    return isDark ? 'style_dark.json' : 'style.json';
  }

  Future<String> _bundledStyle(String name) async {
    try {
      return await rootBundle.loadString('packages/siro_map/assets/$name');
    } catch (_) {
      return rootBundle.loadString('assets/$name');
    }
  }

  /// Raw JSON, asset path or local file.
  Future<String> _localStyle(String url) async {
    if (url.startsWith('{')) return url;
    if (url.startsWith('file://')) {
      final file = File(url.replaceFirst('file://', ''));
      return await file.exists() ? await file.readAsString() : url;
    }
    final assetPath = url.replaceFirst('asset://', '');
    try {
      return await rootBundle.loadString(assetPath);
    } catch (_) {
      try {
        return await rootBundle.loadString('packages/siro_map/$assetPath');
      } catch (_) {
        return url;
      }
    }
  }

  @override
  void didUpdateWidget(SiroMap oldWidget) {
    super.didUpdateWidget(oldWidget);

    if (oldWidget.mapType != widget.mapType ||
        oldWidget.styleUrl != widget.styleUrl) {
      _loadStyle();
    }

    final ctrl = _controller;
    if (ctrl == null || !_isNativeStyleLoaded) return;

    // Reconcile each overlay set when widget rebuilds.
    ctrl.diffMarkers(oldWidget.markers, widget.markers);
    ctrl.diffPolylines(oldWidget.polylines, widget.polylines);
    ctrl.diffCircles(oldWidget.circles, widget.circles);
    ctrl.diffPolygons(oldWidget.polygons, widget.polygons);
  }

  String get _resolvedStyleUrl {
    if (widget.styleUrl != null) return widget.styleUrl!;
    // The full map design is served by Siro; the package only carries a basic
    // map for a first start without a connection.
    return switch (widget.mapType) {
      SiroMapType.normal => _serverStyle('style-dark.json'),
      SiroMapType.light => _serverStyle('style.json'),
      SiroMapType.satellite => _serverStyle('style-satellite.json'),
      SiroMapType.terrain => _serverStyle('style-3d-terrain.json'),
      SiroMapType.none => 'about:blank',
    };
  }

  String _serverStyle(String name) {
    final key = widget.apiKey.isEmpty
        ? ''
        : '?api_key=${Uri.encodeQueryComponent(widget.apiKey)}';
    return 'https://map-saas.intaleqapp.com/$name$key';
  }

  Future<void> _onMapCreated(mgl.SiroMapController rawCtrl) async {
    print("🗺️ [SiroMapWidget] _onMapCreated: Native MapLibre controller attached.");
    rawCtrl.onSymbolTapped.add(_onSymbolTapped);
    rawCtrl.onLineTapped.add(_onLineTapped);

    final ctrl = await SiroMapController.create(
      raw: rawCtrl,
      apiKey: widget.apiKey,
    );
    _controller = ctrl;
    print("🗺️ [SiroMapWidget] Invoking widget.onMapCreated callback...");
    widget.onMapCreated?.call(ctrl);

    // The style can finish loading while the controller above is still being
    // created (it awaits an image). That early call found no controller and
    // returned, so replay it now, or onStyleLoaded never reaches the widget.
    if (_isNativeStyleLoaded) {
      print("🎨 [SiroMapWidget] Style loaded before the controller; replaying onStyleLoaded.");
      await _onStyleLoaded();
    }
  }

  void _onSymbolTapped(mgl.Symbol symbol) =>
      _controller?.onSymbolTapped(symbol);

  void _onLineTapped(mgl.Line line) => _controller?.onLineTapped(line);

  Future<void> _onStyleLoaded() async {
    print("🎨 [SiroMapWidget] _onStyleLoaded: MapLibre native style finished loading.");
    _isNativeStyleLoaded = true;
    final ctrl = _controller;
    if (ctrl == null) {
      print("⚠️ [SiroMapWidget] _onStyleLoaded: _controller is null!");
      return;
    }

    await ctrl.onStyleLoaded();
    print("🎨 [SiroMapWidget] Invoking widget.onStyleLoaded callback...");
    final callbackResult = widget.onStyleLoaded?.call();
    if (callbackResult is Future) {
      await callbackResult;
    }

    print("📌 [SiroMapWidget] Re-rendering overlays: markers=${widget.markers.length}, polylines=${widget.polylines.length}, circles=${widget.circles.length}, polygons=${widget.polygons.length}");
    for (final m in widget.markers) await ctrl.addMarker(m);
    for (final p in widget.polylines) await ctrl.addPolyline(p);
    for (final c in widget.circles) await ctrl.addCircle(c);
    for (final g in widget.polygons) await ctrl.addPolygon(g);
    
    // Apply defaults AFTER markers have initialized the symbol layer
    await ctrl.applyMarkerVisibilityDefaults();

    // Safely refresh to enable native location layer after style is ready on iOS
    if (widget.myLocationEnabled && mounted) {
      print("📍 [SiroMapWidget] Enabling native location layer after style is loaded.");
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoadingStyle) {
      return const Center(child: CircularProgressIndicator());
    }

    final bool canEnableLocation = _isNativeStyleLoaded && widget.myLocationEnabled;

    return mgl.SiroMap(
      styleString: _styleString!,
      initialCameraPosition: widget.initialCameraPosition.toMapLibre(),
      onMapCreated: _onMapCreated,
      onStyleLoadedCallback: _onStyleLoaded,
      onMapClick: widget.onTap != null
          ? (point, latlng) => widget.onTap!(latlng)
          : null,
      onMapLongClick: widget.onLongPress != null
          ? (point, latlng) => widget.onLongPress!(latlng)
          : null,
      onCameraIdle: () {
        _isCameraMoving = false;
        final url = _resolvedStyleUrl;
        final isRemote = url.startsWith('http://') || url.startsWith('https://');
        if (widget.autoCache && isRemote) {
          final pos = _controller?.cameraPosition;
          if (pos != null) {
            SiroOfflineService.instance.downloadRegion(
              pos.target,
              styleUrl: url,
            );
          }
        }
        widget.onCameraIdle?.call();
      },
      onCameraTrackingChanged: null,
      myLocationEnabled: canEnableLocation,
      myLocationRenderMode: canEnableLocation
          ? mgl.MyLocationRenderMode.normal
          : mgl.MyLocationRenderMode.normal,
      myLocationTrackingMode: mgl.MyLocationTrackingMode.none,
      compassEnabled: widget.compassEnabled,
      rotateGesturesEnabled: widget.rotateGesturesEnabled,
      scrollGesturesEnabled: widget.scrollGesturesEnabled,
      tiltGesturesEnabled: widget.tiltGesturesEnabled,
      zoomGesturesEnabled: widget.zoomGesturesEnabled,
      minMaxZoomPreference: mgl.MinMaxZoomPreference(
        widget.minMaxZoomPreference.minZoom,
        widget.minMaxZoomPreference.maxZoom,
      ),
      cameraTargetBounds: widget.cameraTargetBounds.bounds != null
          ? mgl.CameraTargetBounds(widget.cameraTargetBounds.bounds!)
          : mgl.CameraTargetBounds.unbounded,
      trackCameraPosition:
          widget.onCameraMove != null ||
              widget.onCameraMoveStarted != null ||
              widget.onCameraIdle != null,
      onCameraMove: (pos) {
        if (!_isCameraMoving && widget.onCameraMoveStarted != null) {
          _isCameraMoving = true;
          widget.onCameraMoveStarted!();
        }
        widget.onCameraMove?.call(CameraPosition.fromMapLibre(pos));
      },
      onCameraTrackingDismissed: null,
    );
  }
}

/// Backward compatibility alias for developers migrating from `google_maps_flutter`.
typedef GoogleMap = SiroMap;


