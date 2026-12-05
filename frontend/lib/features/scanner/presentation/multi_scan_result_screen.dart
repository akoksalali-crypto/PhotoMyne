import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/scanned_photo.dart';
import '../../../core/providers/app_providers.dart';
import '../../editor/presentation/photo_editor_screen.dart';
import 'widgets/corner_crop_editor.dart';

class MultiScanResultScreen extends ConsumerStatefulWidget {
  final ScanSession initialSession;

  const MultiScanResultScreen({super.key, required this.initialSession});

  @override
  ConsumerState<MultiScanResultScreen> createState() =>
      _MultiScanResultScreenState();
}

class _MultiScanResultScreenState extends ConsumerState<MultiScanResultScreen> {
  late ScanSession _session;
  bool _savedAll = false;

  @override
  void initState() {
    super.initState();
    _session = widget.initialSession;
  }

  Future<void> _editCorners(DetectedPhoto targetPhoto) async {
    final updated = await showDialog<DetectedPhoto>(
      context: context,
      useSafeArea: false,
      builder: (_) => CornerCropEditorDialog(
        photo: targetPhoto,
        originalImageUrl: _session.originalUrl,
      ),
    );

    if (updated == null || !mounted) return;
    setState(() {
      _session = _session.copyWith(
        photos: _session.photos
            .map((p) => p.id == updated.id ? updated : p)
            .toList(),
      );
    });
    await ref.read(albumGalleryProvider.notifier).updateSinglePhoto(updated);

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
            content:
                Text('Foto #${updated.index} köşeleri başarıyla güncellendi.')),
      );
    }
  }

  Future<void> _openEditor(DetectedPhoto photo) async {
    final updated = await Navigator.of(context).push<DetectedPhoto>(
      MaterialPageRoute(
        builder: (_) => PhotoEditorScreen(initialPhoto: photo),
      ),
    );
    if (updated != null && mounted) {
      setState(() {
        _session = _session.copyWith(
          photos: _session.photos
              .map((p) => p.id == updated.id ? updated : p)
              .toList(),
        );
      });
    }
  }

  Future<void> _saveAllToAlbum() async {
    await ref
        .read(albumGalleryProvider.notifier)
        .addOrUpdatePhotos(_session.photos);
    if (mounted) {
      setState(() => _savedAll = true);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
              '${_session.photos.length} fotoğraf albüm galerisine kaydedildi.'),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final api = ref.watch(apiServiceProvider);
    final colorScheme = Theme.of(context).colorScheme;
    final originalFullUrl = api.resolveMediaUrl(_session.originalUrl);

    return Scaffold(
      appBar: AppBar(
        title: Text('Tespit Edilen Fotoğraflar (${_session.photos.length})'),
        actions: [
          FilledButton.tonalIcon(
            onPressed: _saveAllToAlbum,
            icon: Icon(_savedAll ? Icons.check_circle : Icons.save_alt),
            label: Text(_savedAll ? 'Kaydedildi' : 'Tümünü Kaydet'),
          ),
          const SizedBox(width: 12),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            clipBehavior: Clip.antiAlias,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
                  child: Row(
                    children: [
                      Icon(Icons.auto_awesome_mosaic,
                          color: colorScheme.primary),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Orijinal Albüm Sayfası (${_session.originalWidth}×${_session.originalHeight})',
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                      ),
                    ],
                  ),
                ),
                SizedBox(
                  height: 240,
                  width: double.infinity,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        return Stack(
                          fit: StackFit.expand,
                          children: [
                            ClipRRect(
                              borderRadius: BorderRadius.circular(12),
                              child: Image.network(
                                originalFullUrl,
                                fit: BoxFit.contain,
                                errorBuilder: (_, __, ___) => const Center(
                                  child: Text(
                                      'Albüm sayfası önizlemesi yüklenemedi'),
                                ),
                              ),
                            ),
                            if (_session.originalWidth > 0 &&
                                _session.originalHeight > 0)
                              IgnorePointer(
                                child: CustomPaint(
                                  painter: _DetectedQuadsOverviewPainter(
                                    photos: _session.photos,
                                    naturalSize: Size(
                                      _session.originalWidth.toDouble(),
                                      _session.originalHeight.toDouble(),
                                    ),
                                    accent: colorScheme.primary,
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
          const SizedBox(height: 16),
          Text(
            'Kırpılan Fotoğraflar',
            style: Theme.of(context)
                .textTheme
                .titleMedium
                ?.copyWith(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 10),
          GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: _session.photos.length,
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 340,
              mainAxisSpacing: 14,
              crossAxisSpacing: 14,
              childAspectRatio: 0.78,
            ),
            itemBuilder: (context, index) {
              final photo = _session.photos[index];
              final thumbUrl = api.resolveMediaUrl(photo.displayUrl);

              return Card(
                clipBehavior: Clip.antiAlias,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      child: InkWell(
                        onTap: () => _openEditor(photo),
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            Container(
                              color: colorScheme.surfaceContainerHighest
                                  .withValues(alpha: 0.35),
                              child: Image.network(
                                thumbUrl,
                                fit: BoxFit.contain,
                                errorBuilder: (_, __, ___) =>
                                    const Icon(Icons.broken_image, size: 40),
                              ),
                            ),
                            Positioned(
                              top: 8,
                              left: 8,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 10, vertical: 4),
                                decoration: BoxDecoration(
                                  color: Colors.black.withValues(alpha: 0.65),
                                  borderRadius: BorderRadius.circular(20),
                                ),
                                child: Text(
                                  '#${photo.index} • ${photo.width}×${photo.height}',
                                  style: const TextStyle(
                                      color: Colors.white, fontSize: 11),
                                ),
                              ),
                            ),
                            if (photo.isRestored)
                              Positioned(
                                top: 8,
                                right: 8,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 8, vertical: 4),
                                  decoration: BoxDecoration(
                                    color: colorScheme.primary,
                                    borderRadius: BorderRadius.circular(20),
                                  ),
                                  child: const Text(
                                    'AI Restore',
                                    style: TextStyle(
                                      color: Colors.white,
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.all(10),
                      child: Row(
                        children: [
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: () => _editCorners(photo),
                              icon: const Icon(Icons.crop_free, size: 17),
                              label: const Text(
                                'Köşeleri Düzenle',
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: FilledButton.icon(
                              onPressed: () => _openEditor(photo),
                              icon: const Icon(Icons.auto_fix_high, size: 17),
                              label: const Text(
                                'Restore Et',
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ],
      ),
    );
  }
}

class _DetectedQuadsOverviewPainter extends CustomPainter {
  final List<DetectedPhoto> photos;
  final Size naturalSize;
  final Color accent;

  _DetectedQuadsOverviewPainter({
    required this.photos,
    required this.naturalSize,
    required this.accent,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final fitted = applyBoxFit(BoxFit.contain, naturalSize, size);
    final dst = fitted.destination;
    final rect = Rect.fromLTWH(
      (size.width - dst.width) / 2.0,
      (size.height - dst.height) / 2.0,
      dst.width,
      dst.height,
    );

    final strokePaint = Paint()
      ..color = accent
      ..strokeWidth = 2.0
      ..style = PaintingStyle.stroke;

    final fillPaint = Paint()
      ..color = accent.withValues(alpha: 0.14)
      ..style = PaintingStyle.fill;

    for (final p in photos) {
      if (p.cornersNormalized.length != 4) continue;
      final pts = p.cornersNormalized
          .map((c) => Offset(
              rect.left + c.dx * rect.width, rect.top + c.dy * rect.height))
          .toList();
      final path = Path()..addPolygon(pts, true);
      canvas.drawPath(path, fillPaint);
      canvas.drawPath(path, strokePaint);
    }
  }

  @override
  bool shouldRepaint(covariant _DetectedQuadsOverviewPainter oldDelegate) =>
      oldDelegate.photos != photos;
}
