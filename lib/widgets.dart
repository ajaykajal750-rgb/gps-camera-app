import 'dart:typed_data';

import 'package:flutter/material.dart';

import 'models.dart';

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

class PanelBtn extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool active;

  const PanelBtn({
    super.key,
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

/// The panel that opens when the chevron is tapped.
class CamPanel extends StatelessWidget {
  final IconData flashIcon;
  final String flashLabel;
  final bool flashOn;
  final bool grid;
  final bool edited;
  final List<double> zoomStops;
  final double zoom;
  final VoidCallback onFlash;
  final VoidCallback onGrid;
  final VoidCallback onTemplate;
  final VoidCallback onAddress;
  final VoidCallback onFolder;
  final VoidCallback onSettings;
  final ValueChanged<double> onZoom;

  const CamPanel({
    super.key,
    required this.flashIcon,
    required this.flashLabel,
    required this.flashOn,
    required this.grid,
    required this.edited,
    required this.zoomStops,
    required this.zoom,
    required this.onFlash,
    required this.onGrid,
    required this.onTemplate,
    required this.onAddress,
    required this.onFolder,
    required this.onSettings,
    required this.onZoom,
  });

  Widget _chip(double z) {
    final sel = (z - zoom).abs() < 0.05;
    final label =
        z == z.roundToDouble() ? '${z.round()}x' : '${z.toStringAsFixed(1)}x';
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: ChoiceChip(
        label: Text(label),
        selected: sel,
        onSelected: (_) => onZoom(z),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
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
              PanelBtn(
                icon: flashIcon,
                label: flashLabel,
                active: flashOn,
                onTap: onFlash,
              ),
              PanelBtn(
                icon: Icons.grid_on,
                label: 'Grid',
                active: grid,
                onTap: onGrid,
              ),
              PanelBtn(
                icon: Icons.style,
                label: 'Template',
                onTap: onTemplate,
              ),
              PanelBtn(
                icon: Icons.edit_location_alt,
                label: 'Address',
                active: edited,
                onTap: onAddress,
              ),
              PanelBtn(
                icon: Icons.folder_open,
                label: 'Folder',
                onTap: onFolder,
              ),
              PanelBtn(
                icon: Icons.tune,
                label: 'Settings',
                onTap: onSettings,
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [for (final z in zoomStops) _chip(z)],
          ),
        ],
      ),
    );
  }
}

class ThumbButton extends StatelessWidget {
  final Uint8List? bytes;
  final bool busy;
  final VoidCallback onTap;

  const ThumbButton({
    super.key,
    required this.bytes,
    required this.busy,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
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
              child: bytes != null
                  ? Image.memory(
                      bytes!,
                      fit: BoxFit.cover,
                      cacheWidth: 200,
                      gaplessPlayback: true,
                    )
                  : const Icon(Icons.photo_library, color: Colors.white54),
            ),
            if (busy)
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
}

class ShutterButton extends StatelessWidget {
  final bool busy;
  final VoidCallback onTap;

  const ShutterButton({super.key, required this.busy, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 74,
        height: 74,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(color: Colors.white, width: 4),
          color: busy ? Colors.grey : Colors.white24,
        ),
        child: busy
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
}

/// Returns [title, address] to save, ['', ''] for automatic, null if closed.
Future<List<String>?> showAddressDialog(
  BuildContext context,
  String title,
  String address,
) async {
  final t = TextEditingController(text: title);
  final a = TextEditingController(text: address);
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
  if (res == 1) return [t.text.trim(), a.text.trim()];
  if (res == 0) return ['', ''];
  return null;
}

/// Returns the new folder (album) name, or null if cancelled.
Future<String?> showFolderDialog(BuildContext context, String current) async {
  final f = TextEditingController(text: current);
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
    return name.isEmpty ? 'GPS Camera' : name;
  }
  return null;
}

void showTemplateSheet(
  BuildContext context,
  int current,
  ValueChanged<int> onPick,
) {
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
              trailing: current == i
                  ? const Icon(Icons.check_circle, color: Color(0xFFFF5733))
                  : null,
              onTap: () {
                onPick(i);
                Navigator.pop(sheetCtx);
              },
            ),
          const SizedBox(height: 8),
        ],
      ),
    ),
  );
}

void showSettingsSheet(
  BuildContext context,
  AppSettings s,
  ValueChanged<int> onQuality,
  VoidCallback onStampChanged,
) {
  showModalBottomSheet<void>(
    context: context,
    builder: (_) => StatefulBuilder(
      builder: (ctx, setSheet) {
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
                  selected: {s.quality},
                  onSelectionChanged: (v) {
                    setSheet(() => s.quality = v.first);
                    onQuality(v.first);
                  },
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Show map on photo'),
                  value: s.showMap,
                  onChanged: (v) {
                    setSheet(() => s.showMap = v);
                    onStampChanged();
                  },
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Show weather on photo'),
                  value: s.showWeather,
                  onChanged: (v) {
                    setSheet(() => s.showWeather = v);
                    onStampChanged();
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
