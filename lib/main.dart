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

  String get _lastPho
