import 'dart:io';

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:gal/gal.dart';
import 'package:geocoding/geocoding.dart';
import 'package:geolocator/geolocator.dart';
import 'package:image/image.dart' as img;
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';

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

/// Runs in a background isolate: draws the info strip on the photo.
String stampImage(Map<String, dynamic> args) {
  final String path = args['path'] as String;
  final List<String> lines = (args['lines'] as List).cast<String>();

  var image = img.decodeImage(File(path).readAsBytesSync())!;
  image = img.bakeOrientation(image);
  if (image.width > 1280) {
    image = img.copyResize(image, width: 1280);
  }

  const lineHeight = 30;
  final stripHeight = lines.length * lineHeight + 20;
  img.fillRect(
    image,
    x1: 0,
    y1: image.height - stripHeight,
    x2: image.width,
    y2: image.height,
    color: img.ColorRgba8(0, 0, 0, 170),
  );

  for (var i = 0; i < lines.length; i++) {
    img.drawString(
      image,
      lines[i],
      font: img.arial24,
      x: 12,
      y: image.height - stripHeight + 10 + i * lineHeight,
      color: img.ColorRgb8(255, 255, 255),
    );
  }

  final outPath =
      '${Directory.systemTemp.path}/gps_${DateTime.now().millisecondsSinceEpoch}.jpg';
  File(outPath).writeAsBytesSync(img.encodeJpg(image, quality: 88));
  return outPath;
}

class CameraScreen extends StatefulWidget {
  const CameraScreen({super.key});

  @override
  State<CameraScreen> createState() => _CameraScreenState();
}

class _CameraScreenState extends State<CameraScreen>
    with WidgetsBindingObserver {
  CameraController? _controller;
  String _userId = '';
  bool _busy = false;
  String _status = 'Getting ready...';
  Position? _lastPosition;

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
    final prefs = await SharedPreferences.getInstance();
    _userId = prefs.getString('user_id') ?? '';
    await _startCamera();
    if (_userId.isEmpty && mounted) await _askUserId();
    await _ensureLocationPermission();
    _updateStatus();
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

  Future<void> _askUserId() async {
    final ctrl = TextEditingController(text: _userId);
    final id = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (_) => AlertDialog(
        title: const Text('Enter User ID'),
        content: TextField(
          controller: ctrl,
          textCapitalization: TextCapitalization.characters,
          decoration: const InputDecoration(hintText: 'e.g. EMP12345'),
        ),
        actions: [
          FilledButton(
            onPressed: () {
              if (ctrl.text.trim().isNotEmpty) {
                Navigator.pop(context, ctrl.text.trim());
              }
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (id != null) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('user_id', id);
      setState(() => _userId = id);
    }
  }

  void _updateStatus() {
    if (!mounted) return;
    setState(() => _status = 'User: $_userId');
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
      _lastPosition = pos;

      // Fake GPS check (Android reports this flag; iOS does not).
      if (pos.isMocked) {
        _snack('Fake/mock location detected. Capture blocked.');
        return;
      }

      String address = 'Address unavailable (offline)';
      try {
        final marks =
            await placemarkFromCoordinates(pos.latitude, pos.longitude);
        if (marks.isNotEmpty) {
          final p = marks.first;
          address = [
            p.name,
            p.subLocality,
            p.locality,
            p.administrativeArea,
            p.postalCode,
          ].where((e) => e != null && e.isNotEmpty).join(', ');
        }
      } catch (_) {}

      final now = DateTime.now();
      final lines = <String>[
        'Lat: ${pos.latitude.toStringAsFixed(6)}  '
            'Long: ${pos.longitude.toStringAsFixed(6)}',
        'Accuracy: ${pos.accuracy.toStringAsFixed(0)} m',
        DateFormat('dd-MM-yyyy  hh:mm:ss a').format(now),
        'User ID: $_userId',
        ..._wrap(address, 55),
      ];

      final shot = await controller.takePicture();
      final stamped =
          await compute(stampImage, {'path': shot.path, 'lines': lines});

      await Gal.putImage(stamped, album: 'GPS Camera');

      // Clean temporary files.
      try {
        File(shot.path).deleteSync();
        File(stamped).deleteSync();
      } catch (_) {}

      _snack('Photo saved to gallery (album: GPS Camera)');
    } on GeolocatorException catch (e) {
      _snack('Could not get location: ${e.toString()}');
    } catch (e) {
      _snack('Error: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  List<String> _wrap(String text, int width) {
    final words = text.split(' ');
    final out = <String>[];
    var cur = '';
    for (final w in words) {
      if (('$cur $w').trim().length > width) {
        out.add(cur.trim());
        cur = w;
      } else {
        cur = '$cur $w';
      }
    }
    if (cur.trim().isNotEmpty) out.add(cur.trim());
    return out;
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
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      _status,
                      style: const TextStyle(color: Colors.white70),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.person, color: Colors.white70),
                    onPressed: _askUserId,
                  ),
                ],
              ),
            ),
            Expanded(
              child: c != null && c.value.isInitialized
                  ? Center(child: CameraPreview(c))
                  : const Center(child: CircularProgressIndicator()),
            ),
            if (_lastPosition != null)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  'Last fix: ${_lastPosition!.latitude.toStringAsFixed(5)}, '
                  '${_lastPosition!.longitude.toStringAsFixed(5)}',
                  style: const TextStyle(color: Colors.white54, fontSize: 12),
                ),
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
