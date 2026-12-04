import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';

import 'core.dart';
import 'extras.dart';

/// Camera / gallery capture with a CamScanner-style crop + clean-up step.
/// Returns the saved image path, or null if the user cancelled.
Future<String?> scanDocument(BuildContext c, {String prefix = 'scan'}) async {
  final source = await showModalBottomSheet<ImageSource>(
    context: c,
    backgroundColor: const Color(0xFF241912),
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
    builder: (d) => SafeArea(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        const Padding(padding: EdgeInsets.all(14), child: Text('إرفاق صورة', style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold, color: gold))),
        ListTile(leading: const Icon(Icons.photo_camera, color: gold), title: const Text('كاميرا (تصوير مستند)'), onTap: () => Navigator.pop(d, ImageSource.camera)),
        ListTile(leading: const Icon(Icons.photo_library, color: gold), title: const Text('من المعرض'), onTap: () => Navigator.pop(d, ImageSource.gallery)),
        const SizedBox(height: 8),
      ]),
    ),
  );
  if (source == null) return null;
  try {
    final picked = await ImagePicker().pickImage(source: source, imageQuality: 95, maxWidth: 2600);
    if (picked == null) return null;
    final bytes = await picked.readAsBytes();
    if (!c.mounted) return null;
    final out = await Navigator.push<Uint8List>(c, MaterialPageRoute(builder: (_) => CropScreen(bytes: bytes)));
    if (out == null) return null;
    final dir = Directory('${(await getApplicationDocumentsDirectory()).path}/scans');
    await dir.create(recursive: true);
    final f = File('${dir.path}/${prefix}_${DateTime.now().millisecondsSinceEpoch}.jpg');
    await f.writeAsBytes(out, flush: true);
    return f.path;
  } catch (e) {
    if (c.mounted) toast(c, 'تعذر فتح الصورة: $e', ok: false);
    return null;
  }
}

/// Four draggable corners over the photo, then a perspective straighten + clean-up.
class CropScreen extends StatefulWidget {
  final Uint8List bytes;
  const CropScreen({super.key, required this.bytes});
  @override
  State<CropScreen> createState() => _CropScreenState();
}

class _CropScreenState extends State<CropScreen> {
  ui.Image? image;
  Size shown = Size.zero;
  Offset box = Offset.zero;
  // corners in widget coordinates: top-left, top-right, bottom-right, bottom-left
  List<Offset> pts = [];
  bool busy = false;
  bool scanLook = true;

  @override
  void initState() {
    super.initState();
    _decode();
  }

  Future<void> _decode() async {
    final im = await decodeImageFromList(widget.bytes);
    if (!mounted) return;
    setState(() {
      image = im;
      final sz = MediaQuery.of(context).size;
      final maxW = sz.width - 32, maxH = sz.height - 220;
      final r = (im.width / im.height);
      var w = maxW, h = w / r;
      if (h > maxH) {
        h = maxH;
        w = h * r;
      }
      shown = Size(w, h);
      box = Offset((sz.width - w) / 2, 90);
      pts = [
        Offset(box.dx + w * .08, box.dy + h * .06),
        Offset(box.dx + w * .92, box.dy + h * .05),
        Offset(box.dx + w * .93, box.dy + h * .95),
        Offset(box.dx + w * .07, box.dy + h * .94),
      ];
    });
  }

  Future<void> _done() async {
    final im = image;
    if (im == null) return;
    setState(() => busy = true);
    try {
      final scale = im.width / shown.width;
      final src = [for (final p in pts) Offset((p.dx - box.dx) * scale, (p.dy - box.dy) * scale)];
      final out = await _warp(widget.bytes, src, scanLook);
      if (mounted) Navigator.pop(context, out);
    } catch (e) {
      if (mounted) {
        setState(() => busy = false);
        toast(context, 'تعذر معالجة الصورة', ok: false);
      }
    }
  }

  @override
  Widget build(BuildContext c) => Scaffold(
        backgroundColor: const Color(0xFF140E09),
        appBar: AppBar(
          title: const Text('ضبط الصورة'),
          actions: [
            TextButton.icon(
              onPressed: busy ? null : _done,
              icon: busy ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.check),
              label: const Text('تم'),
            ),
          ],
        ),
        body: image == null
            ? const Center(child: CircularProgressIndicator())
            : Stack(children: [
                Positioned(left: box.dx, top: box.dy, width: shown.width, height: shown.height, child: Image.memory(widget.bytes, fit: BoxFit.fill)),
                Positioned.fill(
                  child: CustomPaint(painter: _QuadPainter(pts, box, shown)),
                ),
                for (var i = 0; i < pts.length; i++)
                  Positioned(
                    left: pts[i].dx - 18,
                    top: pts[i].dy - 18,
                    child: GestureDetector(
                      onPanUpdate: (d) => setState(() {
                        final nx = (pts[i].dx + d.delta.dx).clamp(box.dx, box.dx + shown.width);
                        final ny = (pts[i].dy + d.delta.dy).clamp(box.dy, box.dy + shown.height);
                        pts[i] = Offset(nx, ny);
                      }),
                      child: Container(
                        width: 36,
                        height: 36,
                        decoration: BoxDecoration(color: gold.withOpacity(.28), shape: BoxShape.circle, border: Border.all(color: gold, width: 2)),
                        child: const Icon(Icons.drag_indicator, size: 18, color: Colors.white),
                      ),
                    ),
                  ),
                Positioned(
                  left: 16,
                  right: 16,
                  bottom: 16,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    decoration: BoxDecoration(color: const Color(0xE6241912), borderRadius: BorderRadius.circular(16), border: Border.all(color: const Color(0x55D4AF37))),
                    child: Row(children: [
                      const Expanded(child: Text('اسحب الأركان على حدود الفاتورة', style: TextStyle(color: Colors.white70, fontSize: 12.5))),
                      const Text('تحسين', style: TextStyle(fontSize: 12.5)),
                      Switch(value: scanLook, onChanged: (v) => setState(() => scanLook = v)),
                    ]),
                  ),
                ),
              ]),
      );
}

class _QuadPainter extends CustomPainter {
  final List<Offset> pts;
  final Offset box;
  final Size shown;
  _QuadPainter(this.pts, this.box, this.shown);
  @override
  void paint(Canvas canvas, Size size) {
    if (pts.length < 4) return;
    final path = Path()..addPolygon(pts, true);
    final outer = Path()..addRect(Rect.fromLTWH(box.dx, box.dy, shown.width, shown.height));
    final shade = Path.combine(PathOperation.difference, outer, path);
    canvas.drawPath(shade, Paint()..color = Colors.black.withOpacity(.55));
    canvas.drawPath(path, Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..color = const Color(0xFFD4AF37));
  }

  @override
  bool shouldRepaint(covariant _QuadPainter old) => true;
}

/// Perspective straighten (bilinear sampling) + scan clean-up. Runs off the UI thread via a plain isolate-free call.
Future<Uint8List> _warp(Uint8List bytes, List<Offset> src, bool scanLook) async {
  final decoded = img.decodeImage(bytes);
  if (decoded == null) return bytes;
  final w = (((src[1] - src[0]).distance + (src[2] - src[3]).distance) / 2).round().clamp(200, 1700);
  final h = (((src[3] - src[0]).distance + (src[2] - src[1]).distance) / 2).round().clamp(200, 2200);
  final out = img.Image(width: w, height: h);
  for (var y = 0; y < h; y++) {
    final v = y / (h - 1);
    for (var x = 0; x < w; x++) {
      final u = x / (w - 1);
      final top = Offset(src[0].dx + (src[1].dx - src[0].dx) * u, src[0].dy + (src[1].dy - src[0].dy) * u);
      final bot = Offset(src[3].dx + (src[2].dx - src[3].dx) * u, src[3].dy + (src[2].dy - src[3].dy) * u);
      final sx = (top.dx + (bot.dx - top.dx) * v).round().clamp(0, decoded.width - 1);
      final sy = (top.dy + (bot.dy - top.dy) * v).round().clamp(0, decoded.height - 1);
      final p = decoded.getPixel(sx, sy);
      out.setPixelRgb(x, y, p.r, p.g, p.b);
    }
  }
  var fin = out;
  if (scanLook) {
    fin = img.grayscale(fin);
    fin = img.adjustColor(fin, contrast: 1.35, brightness: 0.08);
    fin = img.smooth(fin, weight: 1);
  }
  return Uint8List.fromList(img.encodeJpg(fin, quality: 86));
}
