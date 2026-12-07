import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:gal/gal.dart';
import 'package:geocoding/geocoding.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:image/image.dart' as img;
import 'package:intl/intl.dart' show DateFormat;

late List<CameraDescription> _cameras;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  _cameras = await availableCameras();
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

// ---------------------------------------------------------------------------
// Background isolate helpers
// ---------------------------------------------------------------------------

/// Fixes rotation and shrinks the photo to max 1280 px wide.
Uint8List prepareImage(String path) {
  var im = img.decodeImage(File(path).readAsBytesSync())!;
  im = img.bakeOrientation(im);
  if (im.width > 1280) {
    im = img.copyResize(im, width: 1280);
  }
  return Uint8List.fromList(img.encodeJpg(im, quality: 92));
}

/// Turns raw RGBA pixels into a JPEG.
Uint8List encodeJpgFromRgba(Map<String, dynamic> args) {
  final Uint8List rgba = args['rgba'] as Uint8List;
  final int w = args['w'] as int;
  final int h = args['h'] as int;
  final im = img.Image.fromBytes(
    width: w,
    height: h,
    bytes: rgba.buffer,
    bytesOffset: rgba.offsetInBytes,
    numChannels: 4,
  );
  return Uint8List.fromList(img.encodeJpg(im, quality: 90));
}

// ---------------------------------------------------------------------------
// Drawing helpers
// ---------------------------------------------------------------------------

class StampRow {
  final IconData icon;
  final String text;
  const StampRow(this.icon, this.text);
}

double drawText(
  Canvas c,
  String text,
  Offset o, {
  required double size,
  FontWeight weight = FontWeight.w500,
  Color color = Colors.white,
  double maxWidth = 1000,
  int maxLines = 1,
}) {
  final tp = TextPainter(
    text: TextSpan(
      text: text,
      style: TextStyle(
        fontSize: size,
        fontWeight: weight,
        color: color,
        height: 1.15,
      ),
    ),
    textDirection: TextDirection.ltr,
    maxLines: maxLines,
    ellipsis: '...',
  )..layout(maxWidth: maxWidth);
  tp.paint(c, o);
  return tp.height;
}

void drawIcon(Canvas c, IconData d, Offset o, double size, Color color) {
  final tp = TextPainter(
    text: TextSpan(
      text: String.fromCharCode(d.codePoint),
      style: TextStyle(
        fontFamily: d.fontFamily,
        package: d.fontPackage,
        fontSize: size,
        color: color,
      ),
    ),
    textDirection: TextDirection.ltr,
  )..layout();
  tp.paint(c, o);
}

String compass(num deg) {
  const dirs = ['N', 'NE', 'E', 'SE', 'S', 'SW', 'W', 'NW'];
  return dirs[((deg + 22.5) / 45).floor() % 8];
}

/// Builds a small map picture (OpenStreetMap tiles) with a pin on the spot.
Future<ui.Image?> fetchMapImage(double lat, double lon) async {
  try {
    const zoom = 16;
    final n = math.pow(2, zoom).toDouble();
    final x = (lon + 180) / 360 * n;
    final latRad = lat * math.pi / 180;
    final y =
        (1 - math.log(math.tan(latRad) + 1 / math.cos(latRad)) / math.pi) /
            2 *
            n;
    final tx0 = (x - 0.5).floor();
    final ty0 = (y - 0.5).floor();

    Future<ui.Image> tile(int tx, int ty) async {
      final res = await http.get(
        Uri.parse('https://tile.openstreetmap.org/$zoom/$tx/$ty.png'),
        headers: {'User-Agent': 'GpsCameraApp/1.0'},
      ).timeout(const Duration(seconds: 8));
      if (res.statusCode != 200) throw Exception('tile ${res.statusCode}');
      final codec = await ui.instantiateImageCodec(res.bodyBytes);
      return (await codec.getNextFrame()).image;
    }

    final tiles = await Future.wait([
      tile(tx0, ty0),
      tile(tx0 + 1, ty0),
      tile(tx0, ty0 + 1),
      tile(tx0 + 1, ty0 + 1),
    ]);

    const size = 256.0;
    final rec = ui.PictureRecorder();
    final c = Canvas(rec);
    final ox = size / 2 - (x - tx0) * 256;
    final oy = size / 2 - (y - ty0) * 256;
    for (var i = 0; i < 4; i++) {
      final dx = i % 2;
      final dy = i ~/ 2;
      c.drawImage(tiles[i], Offset(ox + dx * 256, oy + dy * 256), Paint());
    }
    drawIcon(
      c,
      Icons.location_on,
      const Offset(size / 2 - 36, size / 2 - 68),
      72,
      const Color(0xFFE53935),
    );
    final pic = rec.endRecording();
    return await pic.toImage(256, 256);
  } catch (_) {
    return null;
  }
}

Future<Map<String, dynamic>?> fetchWeather(double lat, double lon) async {
  try {
    final uri = Uri.parse(
      'https://api.open-meteo.com/v1/forecast?latitude=$lat&longitude=$lon'
      '&current=temperature_2m,relative_humidity_2m,wind_speed_10m,wind_direction_10m',
    );
    final res = await http.get(uri).timeout(const Duration(seconds: 8));
    if (res.statusCode != 200) return null;
    final data = jsonDecode(res.body) as Map<String, dynamic>;
    return data['current'] as Map<String, dynamic>?;
  } catch (_) {
    return null;
  }
}

Future<ui.Image?> loadLogo() async {
  try {
    final data = await rootBundle.load('assets/logo.png');
    final codec = await ui.instantiateImageCodec(data.buffer.asUint8List());
    return (await codec.getNextFrame()).image;
  } catch (_) {
    return null;
  }
}

/// Draws the photo with the info card at the bottom. Returns RGBA pixels.
Future<({Uint8List rgba, int w, int h})> composeStamp({
  required Uint8List photoJpg,
  required String title,
  required String address,
  required String dateText,
  required String coordText,
  required List<StampRow> rows,
  ui.Image? map,
  ui.Image? logo,
}) async {
  final codec = await ui.instantiateImageCodec(photoJpg);
  final photo = (await codec.getNextFrame()).image;
  final w = photo.width;
  final h = photo.height;
  final s = w / 1080.0;

  final rec = ui.PictureRecorder();
  final canvas = Canvas(rec);
  canvas.drawImage(photo, Offset.zero, Paint());

  // Card
  final cardLeft = 20 * s;
  final cardRight = w - 20 * s;
  final cardBottom = h - 20 * s;
  final cardH = 270 * s;
  final cardTop = cardBottom - cardH;
  canvas.drawRRect(
    RRect.fromLTRBR(
        cardLeft, cardTop, cardRight, cardBottom, Radius.circular(20 * s)),
    Paint()..color = const Color(0xCC1B1B1B),
  );

  // Map thumbnail
  final mapSize = 230 * s;
  final mapRect = Rect.fromLTWH(
    cardLeft + 18 * s,
    cardTop + (cardH - mapSize) / 2,
    mapSize,
    mapSize,
  );
  canvas.save();
  canvas.clipRRect(RRect.fromRectAndRadius(mapRect, Radius.circular(14 * s)));
  if (map != null) {
    canvas.drawImageRect(
      map,
      Rect.fromLTWH(0, 0, map.width.toDouble(), map.height.toDouble()),
      mapRect,
      Paint()..filterQuality = FilterQuality.medium,
    );
  } else {
    canvas.drawRect(mapRect, Paint()..color = const Color(0xFF3A3A3A));
    drawIcon(
      canvas,
      Icons.location_on,
      Offset(mapRect.center.dx - 40 * s, mapRect.center.dy - 48 * s),
      80 * s,
      const Color(0xFFE53935),
    );
  }
  canvas.restore();

  // Text block
  final x0 = mapRect.right + 22 * s;
  final colWidth = 200 * s;
  final colX = cardRight - 16 * s - colWidth;
  final textWidth = colX - x0 - 10 * s;
  var ty = cardTop + 22 * s;
  ty += drawText(canvas, title, Offset(x0, ty),
          size: 38 * s, weight: FontWeight.bold, maxWidth: textWidth) +
      4 * s;
  ty += drawText(canvas, address, Offset(x0, ty),
          size: 27 * s,
          maxWidth: textWidth,
          maxLines: 2,
          color: const Color(0xFFEEEEEE)) +
      6 * s;
  ty += drawText(canvas, dateText, Offset(x0, ty),
          size: 25 * s, maxWidth: textWidth) +
      6 * s;
  drawText(canvas, coordText, Offset(x0, ty),
      size: 25 * s, maxWidth: textWidth);

  // Logo (top right of card)
  final logoSize = 60 * s;
  if (logo != null) {
    final logoRect = Rect.fromLTWH(
      cardRight - 16 * s - logoSize,
      cardTop + 14 * s,
      logoSize,
      logoSize,
    );
    canvas.save();
    canvas.clipRRect(RRect.fromRectAndRadius(logoRect, Radius.circular(12 * s)));
    canvas.drawImageRect(
      logo,
      Rect.fromLTWH(0, 0, logo.width.toDouble(), logo.height.toDouble()),
      logoRect,
      Paint()..filterQuality = FilterQuality.medium,
    );
    canvas.restore();
  }

  // Weather / altitude rows (right column)
  var ry = cardTop + 84 * s;
  for (final r in rows) {
    drawIcon(canvas, r.icon, Offset(colX, ry), 30 * s, const Color(0xFF7FD6F5));
    drawText(canvas, r.text, Offset(colX + 42 * s, ry + 1 * s),
        size: 27 * s, maxWidth: colWidth - 42 * s);
    ry += 38 * s;
  }

  final picture = rec.endRecording();
  final out = await picture.toImage(w, h);
  final bytes = await out.toByteData(format: ui.ImageByteFormat.rawRgba);
  photo.dispose();
  out.dispose();
  return (rgba: bytes!.buffer.asUint8List(), w: w, h: h);
}

// ---------------------------------------------------------------------------
// Screen
// ---------------------------------------------------------------------------

class CameraScreen extends StatefulWidget {
  const CameraScreen({super.key});

  @override
  State<CameraScreen> createState() => _CameraScreenState();
}

class _CameraScreenState extends State<CameraScreen>
    with WidgetsBindingObserver {
  CameraController? _controller;
  bool _busy = false;
  String _status = 'Getting ready...';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _init();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controller?.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final c = _controller;
    if (c == null || !c.value.isInitialized) return;
    if (state == AppLifecycleState.inactive) {
      c.dispose();
    } else if (state == AppLifecycleState.resumed) {
      _startCamera();
    }
  }

  Future<void> _init() async {
    await _startCamera();
    final ok = await _ensureLocationPermission();
    if (!mounted) return;
    setState(() => _status = ok ? 'GPS Camera' : 'Location permission needed');
  }

  Future<void> _startCamera() async {
    if (_cameras.isEmpty) {
      setState(() => _status = 'No camera found');
      return;
    }
    final back = _cameras.firstWhere(
      (c) => c.lensDirection == CameraLensDirection.back,
      orElse: () => _cameras.first,
    );
    final controller = CameraController(
      back,
      ResolutionPreset.high,
      enableAudio: false,
    );
    try {
      await controller.initialize();
      if (!mounted) return;
      setState(() => _controller = controller);
    } on CameraException catch (e) {
      setState(() => _status = 'Camera error: ${e.description}');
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

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _capture() async {
    final controller = _controller;
    if (_busy || controller == null || !controller.value.isInitialized) return;
    setState(() => _busy = true);

    try {
      if (!await _ensureLocationPermission()) return;

      final pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.best,
          timeLimit: Duration(seconds: 15),
        ),
      );

      // Fake GPS check (Android reports this flag; iOS does not).
      if (pos.isMocked) {
        _snack('Fake/mock location detected. Capture blocked.');
        return;
      }

      // Address
      String title = 'Location';
      String address = 'Address unavailable (offline)';
      try {
        final marks =
            await placemarkFromCoordinates(pos.latitude, pos.longitude);
        if (marks.isNotEmpty) {
          final p = marks.first;
          String clean(String? v) => (v ?? '').trim();
          final place = [
            clean(p.locality).isNotEmpty
                ? clean(p.locality)
                : clean(p.subAdministrativeArea),
            clean(p.administrativeArea),
            clean(p.country),
          ].where((e) => e.isNotEmpty).toList();
          if (place.isNotEmpty) title = place.join(', ');
          final addr = <String>[
            clean(p.name),
            clean(p.street),
            clean(p.subLocality),
            clean(p.locality),
            clean(p.postalCode),
          ].where((e) => e.isNotEmpty).toSet().toList();
          if (addr.isNotEmpty) address = addr.join(', ');
        }
      } catch (_) {}

      // Date and time with time-zone offset
      final now = DateTime.now();
      final off = now.timeZoneOffset;
      final sign = off.isNegative ? '-' : '+';
      final hh = off.inHours.abs().toString().padLeft(2, '0');
      final mm = (off.inMinutes.abs() % 60).toString().padLeft(2, '0');
      final dateText =
          '${DateFormat('EEEE, dd MMMM yyyy hh:mm:ss a').format(now)} $sign$hh:$mm';
      final coordText = 'Lat ${pos.latitude.toStringAsFixed(6)}   '
          'Long ${pos.longitude.toStringAsFixed(6)}';

      // Photo
      final shot = await controller.takePicture();
      final photoJpg = await compute(prepareImage, shot.path);

      // Map, weather and logo (need internet; skipped quietly if offline)
      final mapF = fetchMapImage(pos.latitude, pos.longitude);
      final weatherF = fetchWeather(pos.latitude, pos.longitude);
      final logoF = loadLogo();
      final map = await mapF;
      final weather = await weatherF;
      final logo = await logoF;

      final rows = <StampRow>[];
      if (weather != null) {
        final t = weather['temperature_2m'] as num?;
        final ws = weather['wind_speed_10m'] as num?;
        final wd = weather['wind_direction_10m'] as num?;
        final hu = weather['relative_humidity_2m'] as num?;
        if (t != null) {
          rows.add(StampRow(Icons.thermostat, '${t.round()}\u00B0C'));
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
        rows.add(StampRow(Icons.gps_fixed, '\u00B1${pos.accuracy.round()} m'));
      }

      final stamped = await composeStamp(
        photoJpg: photoJpg,
        title: title,
        address: address,
        dateText: dateText,
        coordText: coordText,
        rows: rows,
        map: map,
        logo: logo,
      );
      final jpg = await compute(
        encodeJpgFromRgba,
        {'rgba': stamped.rgba, 'w': stamped.w, 'h': stamped.h},
      );

      final outPath =
          '${Directory.systemTemp.path}/gps_${DateTime.now().millisecondsSinceEpoch}.jpg';
      await File(outPath).writeAsBytes(jpg);
      await Gal.putImage(outPath, album: 'GPS Camera');

      try {
        File(shot.path).deleteSync();
        File(outPath).deleteSync();
      } catch (_) {}

      _snack('Photo saved to gallery (album: GPS Camera)');
    } catch (e) {
      _snack('Error: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = _controller;
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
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
                ],
              ),
            ),
            Expanded(
              child: c != null && c.value.isInitialized
                  ? Center(child: CameraPreview(c))
                  : const Center(child: CircularProgressIndicator()),
            ),
            Padding(
              padding: const EdgeInsets.all(20),
              child: GestureDetector(
                onTap: _capture,
                child: Container(
                  width: 74,
                  height: 74,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(color: Colors.white, width: 4),
                    color: _busy ? Colors.grey : Colors.white24,
                  ),
                  child: _busy
                      ? const Padding(
                          padding: EdgeInsets.all(22),
                          child: CircularProgressIndicator(
                            strokeWidth: 3,
                            color: Colors.white,
                          ),
                        )
                      : const Icon(Icons.camera_alt,
                          color: Colors.white, size: 32),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
