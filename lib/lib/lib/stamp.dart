import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'models.dart';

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
