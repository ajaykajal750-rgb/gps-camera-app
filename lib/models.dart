import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:geocoding/geocoding.dart';
import 'package:http/http.dart' as http;
import 'package:image/image.dart' as img;

import 'stamp.dart';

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

class StampJob {
  final String path;
  final int template;
  final int maxShort;
  final String album;
  final StampData data;

  StampJob({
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
