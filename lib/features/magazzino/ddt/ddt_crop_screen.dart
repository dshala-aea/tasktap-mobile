// dart format width=100
import 'dart:io' show File;
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:tasktap_mobile/core/icons/app_lucide_icons.dart';

import '../../../core/files/capture_store.dart';
import '../../../core/theme/app_palette.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/widgets/widgets.dart';
import '../../../data/magazzino/ddt_api_client.dart' show kDdtMaxFileBytes;
import 'ddt_image_crop.dart';

enum _CropCorner { topLeft, topRight, bottomLeft, bottomRight, move }

/// Simple crop overlay for one captured DDT page: drag a corner (or the rectangle interior) to
/// trim the page to the document area. Confirming returns a new durable [CapturedFile] in JPEG.
class DdtCropScreen extends ConsumerStatefulWidget {
  const DdtCropScreen({
    super.key,
    required this.imagePath,
    required this.fileName,
  });

  final String imagePath;
  final String fileName;

  @override
  ConsumerState<DdtCropScreen> createState() => _DdtCropScreenState();
}

class _DdtCropScreenState extends ConsumerState<DdtCropScreen> {
  Rect _crop = const Rect.fromLTRB(0.04, 0.04, 0.96, 0.96);
  DdtCropPixels? _imageSize;
  Object? _loadError;
  bool _busy = false;
  _CropCorner? _drag;

  @override
  void initState() {
    super.initState();
    Future.microtask(_loadImageSize);
  }

  Future<void> _loadImageSize() async {
    try {
      final size = await readDdtImageSize(widget.imagePath);
      if (!mounted) return;
      if (size == null) {
        setState(() => _loadError = const DdtCropUnsupportedException());
      } else {
        setState(() => _imageSize = size);
      }
    } catch (e) {
      if (mounted) setState(() => _loadError = e);
    }
  }

  _CropCorner _pickCorner(Offset local, Size size) {
    final nx = size.width <= 0 ? 0.0 : local.dx / size.width;
    final ny = size.height <= 0 ? 0.0 : local.dy / size.height;
    final corners = <(_CropCorner, Offset)>[
      (_CropCorner.topLeft, _crop.topLeft),
      (_CropCorner.topRight, _crop.topRight),
      (_CropCorner.bottomLeft, _crop.bottomLeft),
      (_CropCorner.bottomRight, _crop.bottomRight),
    ];
    _CropCorner best = _CropCorner.topLeft;
    var bestDist = double.infinity;
    for (final (corner, point) in corners) {
      final d = math.sqrt(math.pow(nx - point.dx, 2) + math.pow(ny - point.dy, 2));
      if (d < bestDist) {
        bestDist = d;
        best = corner;
      }
    }
    if (bestDist <= 0.16) return best;
    if (_crop.contains(Offset(nx.clamp(0.0, 1.0), ny.clamp(0.0, 1.0)))) {
      return _CropCorner.move;
    }
    return best;
  }

  void _dragBy(Offset normalizedDelta) {
    const minSize = 0.08;
    var l = _crop.left;
    var t = _crop.top;
    var r = _crop.right;
    var b = _crop.bottom;
    final corner = _drag;
    if (corner == null) return;
    if (corner == _CropCorner.move) {
      final dx = normalizedDelta.dx.clamp(-l, 1.0 - r);
      final dy = normalizedDelta.dy.clamp(-t, 1.0 - b);
      setState(() {
        _crop = Rect.fromLTRB(l + dx, t + dy, r + dx, b + dy);
      });
      return;
    }
    switch (corner) {
      case _CropCorner.topLeft:
        l = (l + normalizedDelta.dx).clamp(0.0, r - minSize);
        t = (t + normalizedDelta.dy).clamp(0.0, b - minSize);
      case _CropCorner.topRight:
        r = (r + normalizedDelta.dx).clamp(l + minSize, 1.0);
        t = (t + normalizedDelta.dy).clamp(0.0, b - minSize);
      case _CropCorner.bottomLeft:
        l = (l + normalizedDelta.dx).clamp(0.0, r - minSize);
        b = (b + normalizedDelta.dy).clamp(t + minSize, 1.0);
      case _CropCorner.bottomRight:
        r = (r + normalizedDelta.dx).clamp(l + minSize, 1.0);
        b = (b + normalizedDelta.dy).clamp(t + minSize, 1.0);
      case _CropCorner.move:
        break;
    }
    setState(() => _crop = Rect.fromLTRB(l, t, r, b));
  }

  Future<void> _confirm() async {
    final size = _imageSize;
    if (_busy || size == null) return;
    setState(() => _busy = true);
    try {
      final px = ddtCropPixelsForNormalizedRect(
        left: _crop.left,
        top: _crop.top,
        right: _crop.right,
        bottom: _crop.bottom,
        imageWidth: size.width,
        imageHeight: size.height,
      );
      // Decode, crop and encode off the UI isolate: a 10 MB page takes long enough to freeze the
      // preview/gestures otherwise.
      final cropped = await cropDdtImageFileInIsolate(
        widget.imagePath,
        x: px.x,
        y: px.y,
        width: px.width,
        height: px.height,
      );
      if (cropped == null) throw const DdtCropUnsupportedException();
      if (cropped.length > kDdtMaxFileBytes) {
        if (mounted) {
          showAppToast(
            context,
            message: 'Pagina troppo grande: massimo 10 MB.',
            tone: ToastTone.error,
          );
        }
        return;
      }
      final store = await ref.read(captureStoreProvider.future);
      final base = p.basenameWithoutExtension(widget.fileName);
      final saved = await store.saveBytes(
        cropped,
        fileName: '${base.isEmpty ? 'ddt' : base}.jpg',
        contentType: 'image/jpeg',
      );
      if (mounted) {
        Navigator.of(context).pop(saved);
      } else {
        // The screen was disposed while the crop was saving: nobody can receive this file.
        await store.discard(saved);
      }
    } on DdtCropUnsupportedException {
      if (mounted) {
        showAppToast(
          context,
          message: 'Formato non supportato per il ritaglio. Usa la pagina così com\'è.',
          tone: ToastTone.error,
        );
      }
    } catch (_) {
      if (mounted) {
        showAppToast(
          context,
          message: 'Ritaglio non riuscito. Riprova.',
          tone: ToastTone.error,
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.colors.bg2,
      body: SafeArea(
        child: Column(
          children: [
            ScreenHeader(
              title: 'Ritaglia pagina',
              subtitle: 'Trascina gli angoli per ritagliare il documento',
              showBack: true,
            ),
            Expanded(
              child: _loadError != null
                  ? EmptyState(
                      icon: LucideIcons.imageOff,
                      title: 'Ritaglio non disponibile',
                      body: 'Questo formato non può essere ritagliato sul telefono. '
                          'Puoi comunque caricare la pagina così com\'è.',
                    )
                  : _imageSize == null
                  ? const Center(child: CircularProgressIndicator())
                  : Padding(
                      padding: const EdgeInsets.all(AppSpacing.md),
                      child: _CropSurface(
                        imagePath: widget.imagePath,
                        imageSize: _imageSize!,
                        crop: _crop,
                        onPanStart: (local, size) => _drag = _pickCorner(local, size),
                        onPanUpdate: (delta, size) {
                          if (size.width <= 0 || size.height <= 0) return;
                          _dragBy(
                            Offset(delta.dx / size.width, delta.dy / size.height),
                          );
                        },
                        onPanEnd: () => _drag = null,
                      ),
                    ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.pagePadding,
                AppSpacing.sm,
                AppSpacing.pagePadding,
                AppSpacing.base,
              ),
              child: Row(
                children: [
                  Expanded(
                    child: AppButton.secondary(
                      label: 'Annulla',
                      onPressed: _busy ? null : () => Navigator.of(context).pop(),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.md),
                  Expanded(
                    child: AppButton(
                      label: _busy ? 'Ritaglio…' : 'Usa ritaglio',
                      icon: const Icon(LucideIcons.check, size: 16),
                      onPressed: _busy || _imageSize == null ? null : _confirm,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CropSurface extends StatelessWidget {
  const _CropSurface({
    required this.imagePath,
    required this.imageSize,
    required this.crop,
    required this.onPanStart,
    required this.onPanUpdate,
    required this.onPanEnd,
  });

  final String imagePath;
  final DdtCropPixels imageSize;
  final Rect crop;
  final void Function(Offset local, Size size) onPanStart;
  final void Function(Offset delta, Size size) onPanUpdate;
  final VoidCallback onPanEnd;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final avail = Size(constraints.maxWidth, constraints.maxHeight);
        final fitted = applyBoxFit(
          BoxFit.contain,
          Size(imageSize.width.toDouble(), imageSize.height.toDouble()),
          avail,
        );
        final dst = Alignment.center.inscribe(fitted.destination, Offset.zero & avail);
        return Center(
          child: SizedBox(
            width: dst.width,
            height: dst.height,
            // Bare on purpose: the gesture is a drag of the crop corners, not a press. The frame
            // following the finger is the feedback, and an ink splash would cover the page.
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onPanStart: (d) => onPanStart(d.localPosition, dst.size),
              onPanUpdate: (d) => onPanUpdate(d.delta, dst.size),
              onPanEnd: (_) => onPanEnd(),
              onPanCancel: onPanEnd,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Image.file(
                    File(imagePath),
                    fit: BoxFit.fill,
                    gaplessPlayback: true,
                    cacheWidth: 1200,
                    errorBuilder: (_, _, _) => const ColoredBox(
                      color: Colors.black12,
                      child: Center(child: Icon(LucideIcons.imageOff)),
                    ),
                  ),
                  CustomPaint(painter: _CropOverlayPainter(crop: crop)),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _CropOverlayPainter extends CustomPainter {
  const _CropOverlayPainter({required this.crop});

  final Rect crop;

  @override
  void paint(Canvas canvas, Size size) {
    final px = Rect.fromLTRB(
      crop.left * size.width,
      crop.top * size.height,
      crop.right * size.width,
      crop.bottom * size.height,
    );
    final outside = Path()
      ..addRect(Offset.zero & size)
      ..addRect(px)
      ..fillType = PathFillType.evenOdd;
    canvas.drawPath(outside, Paint()..color = Colors.black.withAlpha(140));

    // Rule-of-thirds guides.
    final guide = Paint()
      ..color = Colors.white.withAlpha(90)
      ..strokeWidth = 1;
    for (var i = 1; i < 3; i++) {
      final dx = px.left + px.width * i / 3;
      final dy = px.top + px.height * i / 3;
      canvas.drawLine(Offset(dx, px.top), Offset(dx, px.bottom), guide);
      canvas.drawLine(Offset(px.left, dy), Offset(px.right, dy), guide);
    }

    canvas.drawRect(
      px,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..color = Colors.white,
    );

    // Corner grips.
    final grip = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.fill;
    const r = 7.0;
    for (final corner in [px.topLeft, px.topRight, px.bottomLeft, px.bottomRight]) {
      canvas.drawCircle(corner, r, grip);
      canvas.drawCircle(
        corner,
        r,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = Colors.black54,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _CropOverlayPainter oldDelegate) => oldDelegate.crop != crop;
}
