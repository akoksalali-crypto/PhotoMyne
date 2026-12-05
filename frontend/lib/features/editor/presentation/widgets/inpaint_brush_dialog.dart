import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/providers/app_providers.dart';

class _BrushStrokeData {
  final List<Offset> points;
  final double radius;

  _BrushStrokeData({required this.points, required this.radius});
}

class InpaintBrushDialog extends ConsumerStatefulWidget {
  final String imageUrl;

  const InpaintBrushDialog({super.key, required this.imageUrl});

  @override
  ConsumerState<InpaintBrushDialog> createState() => _InpaintBrushDialogState();
}

class _InpaintBrushDialogState extends ConsumerState<InpaintBrushDialog> {
  final List<_BrushStrokeData> _strokes = [];
  _BrushStrokeData? _activeStroke;
  double _brushRadius = 0.025;
  bool _isApplying = false;
  String? _errorText;
  Size? _naturalSize;

  @override
  void initState() {
    super.initState();
    _resolveImageSize();
  }

  void _resolveImageSize() {
    final api = ref.read(apiServiceProvider);
    final provider = NetworkImage(api.resolveMediaUrl(widget.imageUrl));
    final stream = provider.resolve(ImageConfiguration.empty);
    late final ImageStreamListener listener;
    listener = ImageStreamListener((info, _) {
      if (mounted) {
        setState(() {
          _naturalSize = Size(
            info.image.width.toDouble(),
            info.image.height.toDouble(),
          );
        });
      }
      stream.removeListener(listener);
    });
    stream.addListener(listener);
  }

  Rect _computeImageRect(Size boxSize) {
    final natural = _naturalSize;
    if (natural == null || natural.width <= 0 || natural.height <= 0) {
      return Offset.zero & boxSize;
    }
    final fitted = applyBoxFit(BoxFit.contain, natural, boxSize);
    final dst = fitted.destination;
    return Rect.fromLTWH(
      (boxSize.width - dst.width) / 2.0,
      (boxSize.height - dst.height) / 2.0,
      dst.width,
      dst.height,
    );
  }

  Offset? _toNormalized(Offset localPos, Rect imageRect) {
    if (imageRect.width <= 0 || imageRect.height <= 0) return null;
    final nx = ((localPos.dx - imageRect.left) / imageRect.width).clamp(0.0, 1.0);
    final ny = ((localPos.dy - imageRect.top) / imageRect.height).clamp(0.0, 1.0);
    return Offset(nx, ny);
  }

  Future<void> _applyInpaint() async {
    if (_strokes.isEmpty) return;
    setState(() {
      _isApplying = true;
      _errorText = null;
    });
    try {
      final api = ref.read(apiServiceProvider);
      final payload = _strokes
          .map((s) => {
                'radius': s.radius,
                'points': s.points
                    .map((pt) => [
                          double.parse(pt.dx.toStringAsFixed(5)),
                          double.parse(pt.dy.toStringAsFixed(5)),
                        ])
                    .toList(),
              })
          .toList();
      final res = await api.inpaintMask(
        imageUrl: widget.imageUrl,
        strokes: payload,
      );
      if (mounted) {
        Navigator.of(context).pop(res);
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isApplying = false;
          _errorText = e.toString();
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final api = ref.read(apiServiceProvider);
    final fullUrl = api.resolveMediaUrl(widget.imageUrl);

    return Dialog.fullscreen(
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Fırça ile Leke & Yırtık Sil'),
          actions: [
            IconButton(
              tooltip: 'Son Çizimi Geri Al',
              onPressed: (_isApplying || _strokes.isEmpty)
                  ? null
                  : () => setState(() => _strokes.removeLast()),
              icon: const Icon(Icons.undo),
            ),
            IconButton(
              tooltip: 'Temizle',
              onPressed: (_isApplying || _strokes.isEmpty)
                  ? null
                  : () => setState(() => _strokes.clear()),
              icon: const Icon(Icons.clear_all),
            ),
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: FilledButton.icon(
                onPressed:
                    (_isApplying || _strokes.isEmpty) ? null : _applyInpaint,
                icon: _isApplying
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.auto_fix_high, size: 18),
                label: const Text('Onar'),
              ),
            ),
          ],
        ),
        body: Column(
          children: [
            if (_errorText != null)
              Padding(
                padding: const EdgeInsets.all(8),
                child: Text(
                  _errorText!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Container(
                  color: Colors.black,
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final boxSize = constraints.biggest;
                      final imageRect = _computeImageRect(boxSize);

                      return GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onPanStart: (details) {
                          final norm =
                              _toNormalized(details.localPosition, imageRect);
                          if (norm == null) return;
                          final stroke = _BrushStrokeData(
                            points: [norm],
                            radius: _brushRadius,
                          );
                          setState(() {
                            _activeStroke = stroke;
                            _strokes.add(stroke);
                          });
                        },
                        onPanUpdate: (details) {
                          final stroke = _activeStroke;
                          if (stroke == null) return;
                          final norm =
                              _toNormalized(details.localPosition, imageRect);
                          if (norm == null) return;
                          setState(() => stroke.points.add(norm));
                        },
                        onPanEnd: (_) => _activeStroke = null,
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            Image.network(fullUrl, fit: BoxFit.contain),
                            IgnorePointer(
                              child: CustomPaint(
                                painter: _BrushOverlayPainter(
                                  strokes: _strokes,
                                  imageRect: imageRect,
                                ),
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 6, 20, 16),
              child: Row(
                children: [
                  const Text('Fırça Boyutu:'),
                  Expanded(
                    child: Slider(
                      min: 0.008,
                      max: 0.07,
                      value: _brushRadius,
                      onChanged: (v) => setState(() => _brushRadius = v),
                    ),
                  ),
                  Text('${(_brushRadius * 100).toStringAsFixed(1)}%'),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _BrushOverlayPainter extends CustomPainter {
  final List<_BrushStrokeData> strokes;
  final Rect imageRect;

  _BrushOverlayPainter({required this.strokes, required this.imageRect});

  @override
  void paint(Canvas canvas, Size size) {
    final minDim = math.max(1.0, math.min(imageRect.width, imageRect.height));
    for (final stroke in strokes) {
      final strokeWidth = stroke.radius * minDim * 2.0;
      final paint = Paint()
        ..color = Colors.redAccent.withValues(alpha: 0.55)
        ..strokeWidth = strokeWidth
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..style = PaintingStyle.stroke;

      if (stroke.points.length == 1) {
        final pt = _denorm(stroke.points.first);
        canvas.drawCircle(
          pt,
          strokeWidth / 2.0,
          Paint()..color = Colors.redAccent.withValues(alpha: 0.55),
        );
      } else if (stroke.points.length > 1) {
        final path = Path();
        final first = _denorm(stroke.points.first);
        path.moveTo(first.dx, first.dy);
        for (var i = 1; i < stroke.points.length; i++) {
          final p = _denorm(stroke.points[i]);
          path.lineTo(p.dx, p.dy);
        }
        canvas.drawPath(path, paint);
      }
    }
  }

  Offset _denorm(Offset n) {
    return Offset(
      imageRect.left + n.dx * imageRect.width,
      imageRect.top + n.dy * imageRect.height,
    );
  }

  @override
  bool shouldRepaint(covariant _BrushOverlayPainter oldDelegate) => true;
}
