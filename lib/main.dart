import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:gal/gal.dart';
import 'package:geolocator/geolocator.dart';
import 'package:intl/intl.dart' show DateFormat;
import 'package:shared_preferences/shared_preferences.dart';

import 'models.dart';
import 'stamp.dart';
import 'widgets.dart';

late List<CameraDescription> _cameras;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
  try {
    _cameras = await availableCameras();
  } catch (_) {
    _cameras = [];
  }
  runApp(const GpsCameraApp());
}

class GpsCameraApp extends StatelessWidget {
  const GpsCameraApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'GPS Camera',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorSchemeSeed: const Color(0xFF0B5FA5),
        useMaterial3: true,
      ),
      home: const CameraScreen(),
    );
  }
}

class CameraScreen extends StatefulWidget {
  const CameraScreen({super.key});

  @override
  State<CameraScreen> createState() => _CameraScreenState();
}

class _CameraScreenState extends State<CameraScreen>
    with WidgetsBindingObserver {
  CameraController? _controller;
  final AppSettings _s = AppSettings();

  bool _starting = false;
  bool _panelOpen = false;
  bool _shooting = false;
  int _pending = 0;
  Future<void> _queue = Future<void>.value();
  String _status = 'Getting ready...';

  StreamSubscription<Position>? _posSub;
  Position? _pos;
  DateTime? _posAt;
  GeoContext? _ctx;
  Future<GeoContext?>? _ctxFuture;
  ui.Image? _logo;

  Uint8List? _lastThumb;
  String _customTitle = '';
  String _customAddress = '';

  double _minZoom = 1;
  double _maxZoom = 1;
  double _zoom = 1;

  String get _lastPhotoPath => '${Directory.systemTemp.path}/gps_last_photo.jpg';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _init();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _posSub?.cancel();
    _controller?.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused) {
      _posSub?.cancel();
      _posSub = null;
      final c = _controller;
      _controller = null;
      c?.dispose();
      if (mounted) setState(() {});
    } else if (state == AppLifecycleState.resumed) {
      _startCamera();
      if (_pos != null || _posAt != null) _startPositionStream();
    }
  }

  // ------------------------------------------------------------ startup --

  Future<void> _init() async {
    await _loadSettings();
    _logo = await loadLogo();
    try {
      final f = File(_lastPhotoPath);
      if (f.existsSync()) _lastThumb = await f.readAsBytes();
    } catch (_) {}
    await _startCamera();
    final ok = await _ensureLocationPermission();
    if (ok) _startPositionStream();
    if (!mounted) return;
    setState(() => _status = ok ? 'Waiting for GPS...' : 'Location permission needed');
  }

  Future<void> _loadSettings() async {
    try {
      final p = await SharedPreferences.getInstance();
      _s.template = p.getInt('template') ?? 0;
      _s.quality = p.getInt('quality') ?? 1;
      _s.flash = p.getInt('flash') ?? 0;
      _s.grid = p.getBool('grid') ?? false;
      _s.showMap = p.getBool('showMap') ?? true;
      _s.showWeather = p.getBool('showWeather') ?? true;
      _s.album = p.getString('album') ?? 'GPS Camera';
    } catch (_) {}
  }

  Future<void> _saveSettings() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setInt('template', _s.template);
      await p.setInt('quality', _s.quality);
      await p.setInt('flash', _s.flash);
      await p.setBool('grid', _s.grid);
      await p.setBool('showMap', _s.showMap);
      await p.setBool('showWeather', _s.showWeather);
      await p.setString('album', _s.album);
    } catch (_) {}
  }

  ResolutionPreset _preset(int q) {
    if (q == 0) return ResolutionPreset.high;
    if (q == 2) return ResolutionPreset.ultraHigh;
    return ResolutionPreset.veryHigh;
  }

  FlashMode _flashMode(int i) {
    if (i == 1) return FlashMode.auto;
    if (i == 2) return FlashMode.always;
    return FlashMode.off;
  }

  Future<void> _startCamera() async {
    if (_starting) return;
    _starting = true;
    try {
      if (_cameras.isEmpty) {
        if (mounted) setState(() => _status = 'No camera found');
        return;
      }
      final old = _controller;
      _controller = null;
      await old?.dispose();

      final back = _cameras.firstWhere(
        (c) => c.lensDirection == CameraLensDirection.back,
        orElse: () => _cameras.first,
      );
      final controller = CameraController(
        back,
        _preset(_s.quality),
        enableAudio: false,
      );
      await controller.initialize();
      try {
        _minZoom = await controller.getMinZoomLevel();
        _maxZoom = await controller.getMaxZoomLevel();
      } catch (_) {
        _minZoom = 1;
        _maxZoom = 1;
      }
      _zoom = math.max(_minZoom, math.min(_maxZoom, 1.0));
      try {
        await controller.setFlashMode(_flashMode(_s.flash));
      } catch (_) {}
      if (!mounted) {
        await controller.dispose();
        return;
      }
      setState(() => _controller = controller);
    } on CameraException catch (e) {
      if (mounted) setState(() => _status = 'Camera error: ${e.description}');
    } finally {
      _starting = false;
    }
  }

  Future<bool> _ensureLocationPermission() async {
    if (!await Geolocator.isLocationServiceEnabled()) {
      _snack('Please turn on Location (GPS).');
      return false;
    }
    var perm = await Geolocator.checkPermission();
    if (perm == LocationPermission.denied) {
      perm = await Geolocator.requestPermission();
    }
    if (perm == LocationPermission.denied ||
        perm == LocationPermission.deniedForever) {
      _snack('Location permission is required.');
      return false;
    }
    return true;
  }

  // ------------------------------------------- live GPS + prefetched info --

  void _startPositionStream() {
    _posSub?.cancel();
    _posSub = Geolocator.getPositionStream(
      locationSettings: const LocationSettings(
        accuracy: LocationAccuracy.best,
        distanceFilter: 3,
      ),
    ).listen((p) {
      _pos = p;
      _posAt = DateTime.now();
      _maybeRefreshContext(p);
      final t = p.isMocked
          ? 'Fake GPS detected'
          : 'GPS ready   ±${p.accuracy.round()} m';
      if (mounted && t != _status) setState(() => _status = t);
    }, onError: (_) {});
  }

  void _maybeRefreshContext(Position p) {
    if (_ctxFuture != null) return;
    final c = _ctx;
    var stale = c == null;
    if (c != null) {
      final age = DateTime.now().difference(c.at).inSeconds;
      final far =
          Geolocator.distanceBetween(c.lat, c.lon, p.latitude, p.longitude) > 40;
      final missing =
          (_s.showMap && c.map == null) || (_s.showWeather && c.weather == null);
      stale = far || age > 180 || (missing && age > 20);
    }
    if (stale) _ctxFuture = _refreshContext(p);
  }

  Future<GeoContext?> _refreshContext(Position p) async {
    try {
      final futures = <Future<Object?>>[
        reverseGeocode(p.latitude, p.longitude),
        _s.showWeather
            ? fetchWeather(p.latitude, p.longitude)
            : Future<Object?>.value(null),
        _s.showMap
            ? fetchMapImage(p.latitude, p.longitude)
            : Future<Object?>.value(null),
      ];
      final r = await Future.wait<Object?>(futures);
      final a = r[0] as Addr;
      final g = GeoContext(
        lat: p.latitude,
        lon: p.longitude,
        title: a.title,
        address: a.address,
        weather: r[1] as Map<String, dynamic>?,
        map: r[2] as ui.Image?,
      );
      _ctx = g;
      return g;
    } catch (_) {
      return null;
    } finally {
      _ctxFuture = null;
    }
  }

  void _onStampSettingChanged() {
    _ctx = null;
    _saveSettings();
    final p = _pos;
    if (p != null) _maybeRefreshContext(p);
  }

  // ------------------------------------------------------------ capture --

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(msg),
        duration: const Duration(seconds: 2),
      ));
  }

  List<StampRow> _buildRows(Map<String, dynamic>? weather, Position pos) {
    final rows = <StampRow>[];
    if (weather != null) {
      final t = weather['temperature_2m'] as num?;
      final ws = weather['wind_speed_10m'] as num?;
      final wd = weather['wind_direction_10m'] as num?;
      final hu = weather['relative_humidity_2m'] as num?;
      if (t != null) {
        rows.add(StampRow(Icons.thermostat, '${t.round()}°C'));
      }
      if (ws != null) {
        final dir = wd != null ? ' ${compass(wd)}' : '';
        rows.add(StampRow(Icons.air, '${ws.round()} km/h$dir'));
      }
      if (hu != null) {
        rows.add(StampRow(Icons.water_drop, '${hu.round()}%'));
      }
    }
    rows.add(StampRow(Icons.terrain, '${pos.altitude.round()} m'));
    if (weather == null) {
      rows.add(StampRow(Icons.gps_fixed, '±${pos.accuracy.round()} m'));
    }
    return rows;
  }

  Future<void> _capture() async {
    final controller = _controller;
    if (_shooting || controller == null || !controller.value.isInitialized) {
      return;
    }
    setState(() => _shooting = true);

    try {
      HapticFeedback.lightImpact();

      // 1. Location: use the live GPS fix, fall back only if it is old.
      Position? pos = _pos;
      final age = _posAt == null
          ? 9999
          : DateTime.now().difference(_posAt!).inSeconds;
      if (pos == null || age > 20) {
        if (!await _ensureLocationPermission()) return;
        if (_posSub == null) _startPositionStream();
        try {
          pos = await Geolocator.getCurrentPosition(
            locationSettings: const LocationSettings(
              accuracy: LocationAccuracy.high,
              timeLimit: Duration(seconds: 8),
            ),
          );
        } catch (_) {
          pos = await Geolocator.getLastKnownPosition();
        }
      }
      if (pos == null) {
        _snack('GPS location nahi mili. Khule me jaakar try karo.');
        return;
      }
      final Position p = pos;

      // Fake GPS check (Android reports this flag; iOS does not).
      if (p.isMocked) {
        _snack('Fake/mock location detected. Capture blocked.');
        return;
      }

      // 2. Address, map, weather: normally already prefetched.
      GeoContext? g = _ctx;
      if (g == null ||
          Geolocator.distanceBetween(g.lat, g.lon, p.latitude, p.longitude) >
              150) {
        final Future<GeoContext?> f = _ctxFuture ?? _refreshContext(p);
        g = await f.timeout(const Duration(seconds: 4), onTimeout: () => _ctx);
      }
      if (g != null &&
          Geolocator.distanceBetween(g.lat, g.lon, p.latitude, p.longitude) >
              300) {
        g = null;
      }

      final customT = _customTitle.trim();
      final customA = _customAddress.trim();
      final title = customT.isNotEmpty ? customT : (g?.title ?? 'Location');
      var address = customA.isNotEmpty
          ? customA
          : (g?.address ?? 'Address unavailable (offline)');
      if (customT.isNotEmpty || customA.isNotEmpty) address = '$address (edited)';

      // 3. Take the picture right away.
      final shot = await controller.takePicture();
      final now = DateTime.now();
      final off = now.timeZoneOffset;
      final sign = off.isNegative ? '-' : '+';
      final hh = off.inHours.abs().toString().padLeft(2, '0');
      final mm = (off.inMinutes.abs() % 60).toString().padLeft(2, '0');
      final dateText =
          '${DateFormat('EEEE, dd MMMM yyyy hh:mm:ss a').format(now)} $sign$hh:$mm';
      final coordText = 'Lat ${p.latitude.toStringAsFixed(6)}   '
          'Long ${p.longitude.toStringAsFixed(6)}';

      final job = StampJob(
        path: shot.path,
        template: _s.template,
        maxShort: const [720, 1080, 1440][_s.quality],
        album: _s.album.trim().isEmpty ? 'GPS Camera' : _s.album.trim(),
        data: StampData(
          title: title,
          address: address,
          dateText: dateText,
          coordText: coordText,
          rows: _buildRows(g?.weather, p),
          map: _s.showMap ? g?.map : null,
          logo: _logo,
        ),
      );

      // 4. Stamp + save in the background; shutter is ready again at once.
      setState(() => _pending++);
      _queue = _queue.then((_) => _processJob(job));
    } catch (e) {
      _snack('Error: $e');
    } finally {
      if (mounted) setState(() => _shooting = false);
    }
  }

  Future<void> _processJob(StampJob j) async {
    try {
      final bytes = await File(j.path).readAsBytes();
      final stamped = await composeStamp(
        photoBytes: bytes,
        template: j.template,
        maxShort: j.maxShort,
        data: j.data,
      );
      final jpg = await compute(encodeJpgFromRgba, {
        'rgba': stamped.rgba,
        'w': stamped.w,
        'h': stamped.h,
        'q': 88,
      });

      final out =
          '${Directory.systemTemp.path}/gps_${DateTime.now().millisecondsSinceEpoch}.jpg';
      await File(out).writeAsBytes(jpg);
      await Gal.putImage(out, album: j.album);

      try {
        await File(_lastPhotoPath).writeAsBytes(jpg);
        File(j.path).deleteSync();
        File(out).deleteSync();
      } catch (_) {}

      if (mounted) setState(() => _lastThumb = jpg);
      _snack('Photo saved (album: ${j.album})');
    } catch (e) {
      _snack('Error: $e');
    } finally {
      if (mounted) setState(() => _pending--);
    }
  }

  // ----------------------------------------------------------- controls --

  Future<void> _cycleFlash() async {
    final next = (_s.flash + 1) % 3;
    setState(() => _s.flash = next);
    try {
      await _controller?.setFlashMode(_flashMode(next));
    } catch (_) {}
    _saveSettings();
  }

  Future<void> _setZoom(double z) async {
    final c = _controller;
    if (c == null) return;
    final v = math.max(_minZoom, math.min(_maxZoom, z));
    try {
      await c.setZoomLevel(v);
      if (mounted) setState(() => _zoom = v);
    } catch (_) {}
  }

  List<double> _zoomStops() {
    final stops = <double>[];
    if (_minZoom < 0.95) stops.add(_minZoom);
    stops.add(1.0);
    if (_maxZoom >= 2.0) stops.add(2.0);
    if (_maxZoom >= 5.0) stops.add(5.0);
    return stops;
  }

  IconData _flashIcon() {
    if (_s.flash == 1) return Icons.flash_auto;
    if (_s.flash == 2) return Icons.flash_on;
    return Icons.flash_off;
  }

  String _flashLabel() {
    if (_s.flash == 1) return 'Flash auto';
    if (_s.flash == 2) return 'Flash on';
    return 'Flash off';
  }

  Future<void> _changeQuality(int q) async {
    _s.quality = q;
    _saveSettings();
    await _startCamera();
  }

  Future<void> _editAddress() async {
    final r = await showAddressDialog(
      context,
      _customTitle.isNotEmpty ? _customTitle : (_ctx?.title ?? ''),
      _customAddress.isNotEmpty ? _customAddress : (_ctx?.address ?? ''),
    );
    if (r == null) return;
    setState(() {
      _customTitle = r[0];
      _customAddress = r[1];
    });
  }

  Future<void> _editFolder() async {
    final name = await showFolderDialog(context, _s.album);
    if (name == null) return;
    setState(() => _s.album = name);
    _saveSettings();
  }

  void _pickTemplate() {
    showTemplateSheet(context, _s.template, (i) {
      setState(() => _s.template = i);
      _saveSettings();
    });
  }

  void _openSettings() {
    showSettingsSheet(
      context,
      _s,
      (q) => _changeQuality(q),
      _onStampSettingChanged,
    );
  }

  // ----------------------------------------------------------------- UI --

  Widget _panel() {
    return CamPanel(
      flashIcon: _flashIcon(),
      flashLabel: _flashLabel(),
      flashOn: _s.flash != 0,
      grid: _s.grid,
      edited: _customTitle.isNotEmpty || _customAddress.isNotEmpty,
      zoomStops: _zoomStops(),
      zoom: _zoom,
      onFlash: _cycleFlash,
      onGrid: () {
        setState(() => _s.grid = !_s.grid);
        _saveSettings();
      },
      onTemplate: _pickTemplate,
      onAddress: _editAddress,
      onFolder: _editFolder,
      onSettings: _openSettings,
      onZoom: _setZoom,
    );
  }

  Widget _thumb() {
    return ThumbButton(
      bytes: _lastThumb,
      busy: _pending > 0,
      onTap: () async {
        try {
          await Gal.open();
        } catch (_) {}
      },
    );
  }

  Widget _shutter() => ShutterButton(busy: _shooting, onTap: _capture);

  @override
  Widget build(BuildContext context) {
    final c = _controller;
    Widget preview;
    if (c != null && c.value.isInitialized) {
      preview = Center(
        child: AspectRatio(
          aspectRatio: 1 / c.value.aspectRatio,
          child: Stack(
            children: [
              Positioned.fill(child: CameraPreview(c)),
              if (_s.grid)
                Positioned.fill(
                  child: IgnorePointer(child: CustomPaint(painter: GridPainter())),
                ),
            ],
          ),
        ),
      );
    } else {
      preview = const Center(child: CircularProgressIndicator());
    }

    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
              child: Row(
                children: [
                  const Icon(Icons.location_on, color: Color(0xFFFF5733)),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      _status,
                      style: const TextStyle(color: Colors.white70),
                    ),
                  ),
                  IconButton(
                    onPressed: () => setState(() => _panelOpen = !_panelOpen),
                    icon: Icon(
                      _panelOpen ? Icons.expand_less : Icons.expand_more,
                      color: Colors.white,
                      size: 30,
                    ),
                  ),
                ],
              ),
            ),
            AnimatedSize(
              duration: const Duration(milliseconds: 200),
              alignment: Alignment.topCenter,
              child: _panelOpen
                  ? _panel()
                  : const SizedBox(width: double.infinity, height: 0),
            ),
            Expanded(child: preview),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 12, 24, 20),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  _thumb(),
                  _shutter(),
                  const SizedBox(width: 62),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
