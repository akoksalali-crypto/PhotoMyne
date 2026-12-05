import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/models/scanned_photo.dart';
import '../../../../core/providers/app_providers.dart';

class CornerCropEditorDialog extends ConsumerStatefulWidget {
  final DetectedPhoto photo;
  final String originalImageUrl;

  const CornerCropEditorDialog({
    super.key,
    required this.photo,
    required this.originalImageUrl,
  });

  @override
  ConsumerState<CornerCropEditorDialog> createState() =>
      _CornerCropEditorDialogState();
}

class _CornerCropEditorDialogState
    extends ConsumerState<CornerCropEditorDialog> {
  late List<Offset> _corners;
  bool _isSaving = false;
  String? _errorText;
  Size? _naturalImageSize;

  static const List<String> _cornerLabels = [
    'Sol-Üst',
    'Sağ-Üst',
    'Sağ-Alt',
    'Sol-Alt'
  ];

  @override
  void initState() {
    super.initState();
    _corners = List<Offset>.from(widget.photo.cornersNormalized);
    _resolveNaturalImageSize();
  }

  void _resolveNaturalImageSize() {
    final api = ref.read(apiServiceProvider);
    final provider = NetworkImage(api.resolveMediaUrl(widget.originalImageUrl));
    final stream = provider.resolve(ImageConfiguration.empty);
    late final ImageStreamListener listener;
    listener = ImageStreamListener((info, _) {
      if (mounted) {
        setState(() {
          _naturalImageSize = Size(
            info.image.width.toDouble(),
            info.image.height.toDouble(),
          );
        });
      }
      stream.removeListener(listener);
    });
    stream.addListener(listener);
  }

  Rect _computeImageDisplayRect(Size boxSize) {
    final natural = _naturalImageSize;
    if (natural == null || natural.width <= 0 || natural.height <= 0) {
      return Offset.zero & boxSize;
    }
    final fitted = applyBoxFit(BoxFit.contain, natural, boxSize);
    final dst = fitted.destination;
    final dx = (boxSize.width - dst.width) / 2.0;
    final dy = (boxSize.height - dst.height) / 2.0;
    return Rect.fromLTWH(dx, dy, dst.width, dst.height);
  }

  void _updateCorner(int index, Offset globalDelta, Rect imageRect) {
    if (imageRect.width <= 0 || imageRect.height <= 0) return;
    setState(() {
      final current = _corners[index];
      final nextX =
          (current.dx + (globalDelta.dx / imageRect.width)).clamp(0.0, 1.0);
      final nextY =
          (current.dy + (globalDelta.dy / imageRect.height)).clamp(0.0, 1.0);
      _corners[index] = Offset(nextX, nextY);
    });
  }

  Future<void> _submitManualCrop() async {
    setState(() {
      _isSaving = true;
      _errorText = null;
    });
    try {
      final api = ref.read(apiServiceProvider);
      final updated = await api.manualCrop(
        photo: widget.photo,
        cornersNormalized: _corners,
      );
      if (mounted) {
        Navigator.of(context).pop(updated);
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isSaving = false;
          _errorText = 'Kırpma güncellenemedi: $e';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final api = ref.watch(apiServiceProvider);
    final imageUrl = api.resolveMediaUrl(widget.originalImageUrl);
    final colorScheme = Theme.of(context).colorScheme;

    return Dialog.fullscreen(
      child: Scaffold(
        appBar: AppBar(
          title: Text('Köşeleri Düzenle (Foto #${widget.photo.index})'),
          leading: IconButton(
            icon: const Icon(Icons.close),
            onPressed: _isSaving ? null : () => Navigator.of(context).pop(),
          ),
          actions: [
            TextButton.icon(
              onPressed: _isSaving
                  ? null
                  : () {
                      setState(() {
                        _corners =
                            List<Offset>.from(widget.photo.cornersNormalized);
                      });
                    },
              icon: const Icon(Icons.restart_alt),
              label: const Text('Sıfırla'),
            ),
            const SizedBox(width: 8),
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: FilledButton.icon(
                onPressed: _isSaving ? null : _submitManualCrop,
                icon: _isSaving
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.crop),
                label: Text(_isSaving ? 'Kırpılıyor...' : 'Yeniden Kırp'),
              ),
            ),
          ],
        ),
        body: Column(
          children: [
            if (_errorText != null)
              MaterialBanner(
                content: Text(_errorText!),
                backgroundColor: colorScheme.errorContainer,
                actions: [
                  TextButton(
                    onPressed: () => setState(() => _errorText = null),
                    child: const Text('Kapat'),
                  ),
                ],
              ),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              color:
                  colorScheme.surfaceContainerHighest.withValues(alpha: 0.45),
              child: const Row(
                children: [
                  Icon(Icons.touch_app_outlined, size: 18),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Perspektif düzeltmesi için 4 köşe tutamacını fotoğrafın kenarlarına sürükleyin.',
                      style: TextStyle(fontSize: 13),
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final boxSize =
                        Size(constraints.maxWidth, constraints.maxHeight);
                    final imageRect = _computeImageDisplayRect(boxSize);

                    final handlePoints = _corners
                        .map(
                          (norm) => Offset(
                            imageRect.left + norm.dx * imageRect.width,
                            imageRect.top + norm.dy * imageRect.height,
                          ),
                        )
                        .toList();

                    return Stack(
                      fit: StackFit.expand,
                      children: [
                        Image.network(
                          imageUrl,
                          fit: BoxFit.contain,
                          errorBuilder: (_, error, __) => Center(
                            child: Text('Orijinal görsel yüklenemedi: $error'),
                          ),
                        ),
                        IgnorePointer(
                          child: CustomPaint(
                            painter: _QuadCropPainter(
                              points: handlePoints,
                              accentColor: colorScheme.primary,
                            ),
                          ),
                        ),
                        for (int i = 0; i < handlePoints.length; i++)
                          Positioned(
                            left: math.max(0.0, handlePoints[i].dx - 22),
                            top: math.max(0.0, handlePoints[i].dy - 22),
                            child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onPanUpdate: (details) =>
                                  _updateCorner(i, details.delta, imageRect),
                              child: _CornerHandle(
                                label: _cornerLabels[i],
                                color: colorScheme.primary,
                              ),
                            ),
                          ),
                      ],
                    );
                  },
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CornerHandle extends StatelessWidget {
  final String label;
  final Color color;

  const _CornerHandle({required this.label, required this.color});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 44,
      height: 44,
      child: Center(
        child: Container(
          width: 28,
          height: 28,
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.92),
            shape: BoxShape.circle,
            border: Border.all(color: Colors.white, width: 2.5),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.35),
                blurRadius: 6,
                offset: const Offset(0, 2),
              ),
            ],
          ),
          child: Center(
            child: Tooltip(
              message: label,
              child: const Icon(Icons.open_with, size: 14, color: Colors.white),
            ),
          ),
        ),
      ),
    );
  }
}

class _QuadCropPainter extends CustomPainter {
  final List<Offset> points;
  final Color accentColor;

  _QuadCropPainter({required this.points, required this.accentColor});

  @override
  void paint(Canvas canvas, Size size) {
    if (points.length != 4) return;

    final quadPath = Path()..addPolygon(points, true);
    final overlayPath = Path()
      ..addRect(Offset.zero & size)
      ..addPath(quadPath, Offset.zero)
      ..fillType = PathFillType.evenOdd;

    canvas.drawPath(
      overlayPath,
      Paint()..color = Colors.black.withValues(alpha: 0.48),
    );

    // Subtle 3x3 perspective grid inside quadrilateral
    final gridPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.35)
      ..strokeWidth = 1.0
      ..style = PaintingStyle.stroke;

    for (final t in const [1 / 3, 2 / 3]) {
      final topPt = Offset.lerp(points[0], points[1], t)!;
      final bottomPt = Offset.lerp(points[3], points[2], t)!;
      canvas.drawLine(topPt, bottomPt, gridPaint);

      final leftPt = Offset.lerp(points[0], points[3], t)!;
      final rightPt = Offset.lerp(points[1], points[2], t)!;
      canvas.drawLine(leftPt, rightPt, gridPaint);
    }

    canvas.drawPath(
      quadPath,
      Paint()
        ..color = accentColor
        ..strokeWidth = 2.6
        ..style = PaintingStyle.stroke,
    );
  }

  @override
  bool shouldRepaint(covariant _QuadCropPainter oldDelegate) =>
      oldDelegate.points != points || oldDelegate.accentColor != accentColor;
}
