import 'dart:async';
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
import 'package:shared_preferences/shared_preferences.dart';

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

// ---------------------------------------------------------------------------
// Data classes
// ---------------------------------------------------------------------------

class AppSettings {
  int template = 0; // 0 classic, 1 compact, 2 minimal
  int quality = 1; // 0 fast, 1 normal, 2 hd
  int flash = 0; // 0 off, 1 auto, 2 on
  bool grid = false;
  bool showMap = true;
  bool showWeather = true;
  String album = 'GPS Camera';
}

class StampRow {
  final IconData icon;
  final String text;
  const StampRow(this.icon, this.text);
}

class StampResult {
  final Uint8List rgba;
  final int w;
  final int h;
  StampResult(this.rgba, this.w, this.h);
}

class Addr {
  final String title;
  final String address;
  const Addr(this.title, this.address);
}

class GeoContext {
  final double lat;
  final double lon;
  final String title;
  final String address;
  final Map<String, dynamic>? weather;
  final ui.Image? map;
  final DateTime at;

  GeoContext({
    required this.lat,
    required this.lon,
    required this.title,
    required this.address,
    this.weather,
    this.map,
  }) : at = DateTime.now();
}

class StampData {
  final String title;
  final String address;
  final String dateText;
  final String coordText;
  final List<StampRow> rows;
  final ui.Image? map;
  final ui.Image? logo;

  const StampData({
    required this.title,
    required this.address,
    required this.dateText,
    required this.coordText,
    required this.rows,
    this.map,
    this.logo,
  });
}

class _Job {
  final String path;
  final int template;
  final int maxShort;
  final String album;
  final StampData data;

  _Job({
    required this.path,
    required this.template,
    required this.maxShort,
    required this.album,
    required this.data,
  });
}

// ---------------------------------------------------------------------------
// Background isolate helper
// ---------------------------------------------------------------------------

/// Turns raw RGBA pixels into a JPEG (runs in a background isolate).
Uint8List encodeJpgFromRgba(Map<String, dynamic> args) {
  final Uint8List rgba = args['rgba'] as Uint8List;
  final int w = args['w'] as int;
  final int h = args['h'] as int;
  final int q = args['q'] as int;
  final im = img.Image.fromBytes(
    width: w,
    height: h,
    bytes: rgba.buffer,
    bytesOffset: rgba.offsetInBytes,
    numChannels: 4,
  );
  return Uint8List.fromList(img.encodeJpg(im, quality: q));
}

// ---------------------------------------------------------------------------
// Network helpers (address, map, weather)
// ---------------------------------------------------------------------------

Future<Addr> reverseGeocode(double lat, double lon) async {
  try {
    final marks = await placemarkFromCoordinates(lat, lon)
        .timeout(const Duration(seconds: 5));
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
      final addr = <String>[
        clean(p.name),
        clean(p.street),
        clean(p.subLocality),
        clean(p.locality),
        clean(p.postalCode),
      ].where((e) => e.isNotEmpty).toSet().toList();
      return Addr(
        place.isNotEmpty ? place.join(', ') : 'Location',
        addr.isNotEmpty ? addr.join(', ') : 'Address unavailable',
      );
    }
  } catch (_) {}
  return const Addr('Location', 'Address unavailable (offline)');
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
      ).timeout(const Duration(seconds: 5));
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
    final res = await http.get(uri).timeout(const Duration(seconds: 5));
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

String compass(num deg) {
  const dirs = ['N', 'NE', 'E', 'SE', 'S', 'SW', 'W', 'NW'];
  return dirs[((deg + 22.5) / 45).floor() % 8];
}

// ---------------------------------------------------------------------------
// Drawing helpers
// ---------------------------------------------------------------------------

TextStyle _ts(double size, FontWeight weight, Color color, bool shadow) {
  return TextStyle(
    fontSize: size,
    fontWeight: weight,
    color: color,
    height: 1.15,
    shadows: shadow
        ? const [
            Shadow(color: Color(0xE6000000), blurRadius: 6, offset: Offset(0, 2))
          ]
        : null,
  );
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
  bool shadow = false,
}) {
  final tp = TextPainter(
    text: TextSpan(text: text, style: _ts(size, weight, color, shadow)),
    textDirection: TextDirection.ltr,
    maxLines: maxLines,
    ellipsis: '...',
  )..layout(maxWidth: maxWidth);
  tp.paint(c, o);
  return tp.height;
}

/// Single line text that shrinks until it fits the given width.
double drawFitText(
  Canvas c,
  String text,
  Offset o, {
  required double maxSize,
  required double minSize,
  required double maxWidth,
  FontWeight weight = FontWeight.w500,
  bool shadow = false,
}) {
  var size = maxSize;
  late TextPainter tp;
  while (true) {
    tp = TextPainter(
      text: TextSpan(text: text, style: _ts(size, weight, Colors.white, shadow)),
      textDirection: TextDirection.ltr,
      maxLines: 1,
      ellipsis: '...',
    )..layout();
    if (tp.width <= maxWidth || size <= minSize) break;
    size -= 2;
  }
  tp.layout(maxWidth: maxWidth);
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

void drawImageRounded(Canvas canvas, ui.Image im, Rect r, double radius) {
  canvas.save();
  canvas.clipRRect(RRect.fromRectAndRadius(r, Radius.circular(radius)));
  canvas.drawImageRect(
    im,
    Rect.fromLTWH(0, 0, im.width.toDouble(), im.height.toDouble()),
    r,
    Paint()..filterQuality = FilterQuality.medium,
  );
  canvas.restore();
}

// Template 1: map on the left, text in the middle, weather on the right.
void stampClassic(Canvas canvas, double w, double h, double s, StampData d) {
  final cardLeft = 20 * s;
  final cardRight = w - 20 * s;
  final cardBottom = h - 20 * s;
  final cardH = 260 * s;
  final cardTop = cardBottom - cardH;
  canvas.drawRRect(
    RRect.fromLTRBR(
        cardLeft, cardTop, cardRight, cardBottom, Radius.circular(20 * s)),
    Paint()..color = const Color(0xCC1B1B1B),
  );

  var x0 = cardLeft + 24 * s;
  if (d.map != null) {
    final mapSize = 220 * s;
    final mapRect = Rect.fromLTWH(
      cardLeft + 18 * s,
      cardTop + (cardH - mapSize) / 2,
      mapSize,
      mapSize,
    );
    drawImageRounded(canvas, d.map!, mapRect, 14 * s);
    x0 = mapRect.right + 22 * s;
  }

  final logoSize = 60 * s;
  final colWidth = 190 * s;
  final colX = cardRight - 16 * s - colWidth;
  final wideW = cardRight - 16 * s - logoSize - 12 * s - x0;
  final textW = colX - x0 - 8 * s;

  var y = cardTop + 20 * s;
  y += drawFitText(canvas, d.title, Offset(x0, y),
          maxSize: 38 * s,
          minSize: 22 * s,
          maxWidth: wideW,
          weight: FontWeight.bold) +
      4 * s;
  y += drawText(canvas, d.address, Offset(x0, y),
          size: 26 * s,
          maxWidth: textW,
          maxLines: 2,
          color: const Color(0xFFEEEEEE)) +
      6 * s;
  y += drawFitText(canvas, d.dateText, Offset(x0, y),
          maxSize: 24 * s, minSize: 16 * s, maxWidth: textW) +
      6 * s;
  drawFitText(canvas, d.coordText, Offset(x0, y),
      maxSize: 24 * s, minSize: 16 * s, maxWidth: textW);

  if (d.logo != null) {
    drawImageRounded(
      canvas,
      d.logo!,
      Rect.fromLTWH(
          cardRight - 16 * s - logoSize, cardTop + 14 * s, logoSize, logoSize),
      12 * s,
    );
  }

  var ry = cardTop + 84 * s;
  for (final r in d.rows) {
    drawIcon(canvas, r.icon, Offset(colX, ry), 30 * s, const Color(0xFF7FD6F5));
    drawText(canvas, r.text, Offset(colX + 40 * s, ry + 2 * s),
        size: 26 * s, maxWidth: colWidth - 40 * s);
    ry += 40 * s;
  }
}

// Template 2: slim bar.
void stampCompact(Canvas canvas, double w, double h, double s, StampData d) {
  final cardLeft = 20 * s;
  final cardRight = w - 20 * s;
  final cardBottom = h - 20 * s;
  final cardH = 190 * s;
  final cardTop = cardBottom - cardH;
  canvas.drawRRect(
    RRect.fromLTRBR(
        cardLeft, cardTop, cardRight, cardBottom, Radius.circular(18 * s)),
    Paint()..color = const Color(0xCC101820),
  );

  var x0 = cardLeft + 22 * s;
  if (d.map != null) {
    final ms = 150 * s;
    final mapRect = Rect.fromLTWH(
        cardLeft + 16 * s, cardTop + (cardH - ms) / 2, ms, ms);
    drawImageRounded(canvas, d.map!, mapRect, 12 * s);
    x0 = mapRect.right + 20 * s;
  }

  final logoSize = 50 * s;
  final colWidth = 150 * s;
  final colX = cardRight - 14 * s - colWidth;
  final textW = colX - x0 - 6 * s;
  final wideW = cardRight - 14 * s - logoSize - 10 * s - x0;

  var y = cardTop + 18 * s;
  y += drawFitText(canvas, d.title, Offset(x0, y),
          maxSize: 32 * s,
          minSize: 20 * s,
          maxWidth: wideW,
          weight: FontWeight.bold) +
      3 * s;
  y += drawFitText(canvas, d.address, Offset(x0, y),
          maxSize: 22 * s, minSize: 15 * s, maxWidth: textW) +
      5 * s;
  y += drawFitText(canvas, d.dateText, Offset(x0, y),
          maxSize: 21 * s, minSize: 14 * s, maxWidth: textW) +
      5 * s;
  drawFitText(canvas, d.coordText, Offset(x0, y),
      maxSize: 21 * s, minSize: 14 * s, maxWidth: textW);

  if (d.logo != null) {
    drawImageRounded(
      canvas,
      d.logo!,
      Rect.fromLTWH(
          cardRight - 14 * s - logoSize, cardTop + 12 * s, logoSize, logoSize),
      10 * s,
    );
  }

  var ry = cardTop + 74 * s;
  for (final r in d.rows.take(3)) {
    drawIcon(canvas, r.icon, Offset(colX, ry), 26 * s, const Color(0xFF7FD6F5));
    drawText(canvas, r.text, Offset(colX + 34 * s, ry + 2 * s),
        size: 22 * s, maxWidth: colWidth - 34 * s);
    ry += 36 * s;
  }
}

// Template 3: no box, text with shadow over a soft gradient.
void stampMinimal(Canvas canvas, double w, double h, double s, StampData d) {
  final fadeH = 330 * s;
  canvas.drawRect(
    Rect.fromLTWH(0, h - fadeH, w, fadeH),
    Paint()
      ..shader = ui.Gradient.linear(
        Offset(0, h - fadeH),
        Offset(0, h),
        const [Color(0x00000000), Color(0xB3000000)],
      ),
  );

  final left = 28 * s;
  final logoSize = 84 * s;
  final textW = w - left - 28 * s - logoSize - 16 * s;
  var y = h - 24 * s - 215 * s;

  y += drawFitText(canvas, d.title, Offset(left, y),
          maxSize: 44 * s,
          minSize: 26 * s,
          maxWidth: textW,
          weight: FontWeight.bold,
          shadow: true) +
      4 * s;
  y += drawText(canvas, d.address, Offset(left, y),
          size: 27 * s, maxWidth: textW, maxLines: 2, shadow: true) +
      4 * s;
  y += drawFitText(canvas, d.dateText, Offset(left, y),
          maxSize: 25 * s, minSize: 16 * s, maxWidth: textW, shadow: true) +
      4 * s;
  y += drawFitText(canvas, d.coordText, Offset(left, y),
          maxSize: 25 * s, minSize: 16 * s, maxWidth: textW, shadow: true) +
      4 * s;
  final weatherLine = d.rows.map((e) => e.text).join('    ');
  drawFitText(canvas, weatherLine, Offset(left, y),
      maxSize: 24 * s, minSize: 15 * s, maxWidth: textW, shadow: true);

  if (d.logo != null) {
    drawImageRounded(
      canvas,
      d.logo!,
      Rect.fromLTWH(w - 28 * s - logoSize, h - 24 * s - logoSize, logoSize,
          logoSize),
      16 * s,
    );
  }
}

/// Draws the photo with the chosen stamp. Returns raw RGBA pixels.
Future<StampResult> composeStamp({
  required Uint8List photoBytes,
  required int template,
  required int maxShort,
  required StampData data,
}) async {
  final codec = await ui.instantiateImageCodec(photoBytes);
  final frame = await codec.getNextFrame();
  final photo = frame.image;
  final srcW = photo.width;
  final srcH = photo.height;
  final shortSide = math.min(srcW, srcH);
  final k = shortSide > maxShort ? maxShort / shortSide : 1.0;
  final w = (srcW * k).round();
  final h = (srcH * k).round();
  final s = math.min(w, h) / 1080.0;

  final rec = ui.PictureRecorder();
  final canvas = Canvas(rec);
  canvas.drawImageRect(
    photo,
    Rect.fromLTWH(0, 0, srcW.toDouble(), srcH.toDouble()),
    Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
    Paint()..filterQuality = FilterQuality.medium,
  );

  final wd = w.toDouble();
  final hd = h.toDouble();
  if (template == 1) {
    stampCompact(canvas, wd, hd, s, data);
  } else if (template == 2) {
    stampMinimal(canvas, wd, hd, s, data);
  } else {
    stampClassic(canvas, wd, hd, s, data);
  }

  final picture = rec.endRecording();
  final out = await picture.toImage(w, h);
  final bytes = await out.toByteData(format: ui.ImageByteFormat.rawRgba);
  photo.dispose();
  out.dispose();
  codec.dispose();
  final rgba = bytes!.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes);
  return StampResult(rgba, w, h);
}

// ---------------------------------------------------------------------------
// Small widgets
// ---------------------------------------------------------------------------

class GridPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = const Color(0x88FFFFFF)
      ..strokeWidth = 1;
    for (var i = 1; i < 3; i++) {
      final x = size.width * i / 3;
      final y = size.height * i / 3;
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), p);
      canvas.drawLine(Offset(0, y), Offset(size.width, y), p);
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _PanelBtn extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool active;

  const _PanelBtn({
    required this.icon,
    required this.label,
    required this.onTap,
    this.active = false,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: SizedBox(
        width: 74,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 46,
              height: 46,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: active
                    ? const Color(0xFFFF7A33)
                    : const Color(0xFF3A3A3A),
              ),
              child: Icon(icon, color: Colors.white, size: 24),
            ),
            const SizedBox(height: 4),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white70, fontSize: 12),
            ),
          ],
        ),
      ),
    );
  }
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

      final job = _Job(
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

  Future<void> _processJob(_Job j) async {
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
    final t = TextEditingController(
        text: _customTitle.isNotEmpty ? _customTitle : (_ctx?.title ?? ''));
    final a = TextEditingController(
        text: _customAddress.isNotEmpty ? _customAddress : (_ctx?.address ?? ''));
    final res = await showDialog<int>(
      context: context,
      builder: (dctx) => AlertDialog(
        title: const Text('Address change'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: t,
                decoration: const InputDecoration(labelText: 'Place name'),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: a,
                maxLines: 3,
                decoration: const InputDecoration(labelText: 'Address'),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dctx, 0),
            child: const Text('Auto address'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dctx, 1),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (res == 1) {
      setState(() {
        _customTitle = t.text.trim();
        _customAddress = a.text.trim();
      });
    } else if (res == 0) {
      setState(() {
        _customTitle = '';
        _customAddress = '';
      });
    }
  }

  Future<void> _editFolder() async {
    final f = TextEditingController(text: _s.album);
    final res = await showDialog<bool>(
      context: context,
      builder: (dctx) => AlertDialog(
        title: const Text('Save folder'),
        content: TextField(
          controller: f,
          decoration: const InputDecoration(
            labelText: 'Gallery album / folder name',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dctx, true),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (res == true) {
      final name = f.text.trim();
      setState(() => _s.album = name.isEmpty ? 'GPS Camera' : name);
      _saveSettings();
    }
  }

  void _pickTemplate() {
    const names = [
      'Classic - map + weather',
      'Compact - slim bar',
      'Minimal - text only',
    ];
    showModalBottomSheet<void>(
      context: context,
      builder: (sheetCtx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.all(16),
              child: Text(
                'Photo template',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
              ),
            ),
            for (var i = 0; i < names.length; i++)
              ListTile(
                title: Text(names[i]),
                trailing: _s.template == i
                    ? const Icon(Icons.check_circle, color: Color(0xFFFF5733))
                    : null,
                onTap: () {
                  setState(() => _s.template = i);
                  _saveSettings();
                  Navigator.pop(sheetCtx);
                },
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  void _openSettings() {
    showModalBottomSheet<void>(
      context: context,
      builder: (_) => StatefulBuilder(
        builder: (context, setSheet) {
          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Camera settings',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 14),
                  const Text('Photo quality'),
                  const SizedBox(height: 6),
                  SegmentedButton<int>(
                    segments: const <ButtonSegment<int>>[
                      ButtonSegment<int>(value: 0, label: Text('Fast')),
                      ButtonSegment<int>(value: 1, label: Text('Normal')),
                      ButtonSegment<int>(value: 2, label: Text('HD')),
                    ],
                    selected: {_s.quality},
                    onSelectionChanged: (v) {
                      setSheet(() {});
                      _changeQuality(v.first);
                    },
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Show map on photo'),
                    value: _s.showMap,
                    onChanged: (v) {
                      setSheet(() => _s.showMap = v);
                      _onStampSettingChanged();
                    },
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Show weather on photo'),
                    value: _s.showWeather,
                    onChanged: (v) {
                      setSheet(() => _s.showWeather = v);
                      _onStampSettingChanged();
                    },
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  // ----------------------------------------------------------------- UI --

  Widget _zoomChip(double z) {
    final sel = (z - _zoom).abs() < 0.05;
    final label = z == z.roundToDouble() ? '${z.round()}x' : '${z.toStringAsFixed(1)}x';
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: ChoiceChip(
        label: Text(label),
        selected: sel,
        onSelected: (_) => _setZoom(z),
      ),
    );
  }

  Widget _panel() {
    final edited = _customTitle.isNotEmpty || _customAddress.isNotEmpty;
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xE6202020),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceEvenly,
            spacing: 8,
            runSpacing: 12,
            children: [
              _PanelBtn(
                icon: _flashIcon(),
                label: _flashLabel(),
                active: _s.flash != 0,
                onTap: _cycleFlash,
              ),
              _PanelBtn(
                icon: Icons.grid_on,
                label: 'Grid',
                active: _s.grid,
                onTap: () {
                  setState(() => _s.grid = !_s.grid);
                  _saveSettings();
                },
              ),
              _PanelBtn(
                icon: Icons.style,
                label: 'Template',
                onTap: _pickTemplate,
              ),
              _PanelBtn(
                icon: Icons.edit_location_alt,
                label: 'Address',
                active: edited,
                onTap: _editAddress,
              ),
              _PanelBtn(
                icon: Icons.folder_open,
                label: 'Folder',
                onTap: _editFolder,
              ),
              _PanelBtn(
                icon: Icons.tune,
                label: 'Settings',
                onTap: _openSettings,
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [for (final z in _zoomStops()) _zoomChip(z)],
          ),
        ],
      ),
    );
  }

  Widget _thumb() {
    return GestureDetector(
      onTap: () async {
        try {
          await Gal.open();
        } catch (_) {}
      },
      child: SizedBox(
        width: 62,
        height: 62,
        child: Stack(
          alignment: Alignment.center,
          children: [
            Container(
              width: 58,
              height: 58,
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                color: const Color(0xFF2A2A2A),
                border: Border.all(color: Colors.white54, width: 1.5),
              ),
              child: _lastThumb != null
                  ? Image.memory(
                      _lastThumb!,
                      fit: BoxFit.cover,
                      cacheWidth: 200,
                      gaplessPlayback: true,
                    )
                  : const Icon(Icons.photo_library, color: Colors.white54),
            ),
            if (_pending > 0)
              const SizedBox(
                width: 30,
                height: 30,
                child: CircularProgressIndicator(
                  strokeWidth: 3,
                  color: Colors.white,
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _shutter() {
    return GestureDetector(
      onTap: _capture,
      child: Container(
        width: 74,
        height: 74,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(color: Colors.white, width: 4),
          color: _shooting ? Colors.grey : Colors.white24,
        ),
        child: _shooting
            ? const Padding(
                padding: EdgeInsets.all(22),
                child: CircularProgressIndicator(
                  strokeWidth: 3,
                  color: Colors.white,
                ),
              )
            : const Icon(Icons.camera_alt, color: Colors.white, size: 32),
      ),
    );
  }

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
