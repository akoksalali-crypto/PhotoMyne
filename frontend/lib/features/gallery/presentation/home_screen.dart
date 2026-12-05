import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gal/gal.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../../core/models/scanned_photo.dart';
import '../../../core/providers/app_providers.dart';
import '../../editor/presentation/photo_editor_screen.dart';
import '../../scanner/presentation/album_scanner_camera_screen.dart';
import '../../scanner/presentation/multi_scan_result_screen.dart';
import '../../settings/presentation/settings_screen.dart';

class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen> {
  final ImagePicker _picker = ImagePicker();
  final Set<String> _selectedIds = {};
  final TextEditingController _searchController = TextEditingController();
  bool _selectionModeActive = false;
  bool _isSearching = false;
  String _searchQuery = '';
  bool _isScanning = false;
  bool _isBatchExporting = false;
  String? _scanningProgressText;

  bool get _selectionMode => _selectionModeActive || _selectedIds.isNotEmpty;

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  void _toggleSelection(String id) {
    setState(() {
      if (_selectedIds.contains(id)) {
        _selectedIds.remove(id);
      } else {
        _selectedIds.add(id);
      }
    });
  }

  Future<void> _scanAlbumBytes(Uint8List bytes, String filename) async {
    setState(() {
      _isScanning = true;
      _scanningProgressText = 'Albüm sayfası analiz ediliyor ve kırpılıyor...';
    });
    try {
      final api = ref.read(apiServiceProvider);
      final now = DateTime.now();
      final albumLabel =
          '${now.day.toString().padLeft(2, '0')}.${now.month.toString().padLeft(2, '0')}.${now.year} Tarama';
      final session = await api.detectAndCrop(
        imageBytes: bytes,
        filename: filename,
        albumName: albumLabel,
      );

      ref.read(activeScanSessionProvider.notifier).state = session;
      await ref
          .read(albumGalleryProvider.notifier)
          .addOrUpdatePhotos(session.photos);

      if (!mounted) return;
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => MultiScanResultScreen(initialSession: session),
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Tarama başarısız: $e')),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _isScanning = false;
          _scanningProgressText = null;
        });
      }
    }
  }

  Future<void> _openAlbumScannerCamera() async {
    await Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const AlbumScannerCameraScreen()),
    );
  }

  Future<void> _batchScanItems(
    List<({Uint8List bytes, String name})> items,
    String albumLabel,
  ) async {
    if (items.isEmpty) return;
    if (items.length == 1) {
      await _scanAlbumBytes(items.first.bytes, items.first.name);
      return;
    }

    setState(() {
      _isScanning = true;
      _scanningProgressText = 'Sayfa 1/${items.length} analiz ediliyor...';
    });

    int totalPhotos = 0;
    try {
      final api = ref.read(apiServiceProvider);
      for (var i = 0; i < items.length; i++) {
        if (mounted) {
          setState(() {
            _scanningProgressText =
                'Sayfa ${i + 1}/${items.length} analiz ediliyor...';
          });
        }
        final session = await api.detectAndCrop(
          imageBytes: items[i].bytes,
          filename: items[i].name,
          albumName: albumLabel,
        );
        totalPhotos += session.photos.length;
        await ref
            .read(albumGalleryProvider.notifier)
            .addOrUpdatePhotos(session.photos);
      }

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              '${items.length} sayfadan $totalPhotos fotoğraf tespit edilip galeriye eklendi.',
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Toplu tarama başarısız: $e')),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _isScanning = false;
          _scanningProgressText = null;
        });
      }
    }
  }

  Future<void> _pickFromGallery() async {
    final List<XFile> files = await _picker.pickMultiImage();
    if (files.isEmpty) return;

    final now = DateTime.now();
    final albumLabel =
        '${now.day.toString().padLeft(2, '0')}.${now.month.toString().padLeft(2, '0')}.${now.year} Toplu Tarama';
    final items = <({Uint8List bytes, String name})>[];
    for (final f in files) {
      items.add((bytes: await f.readAsBytes(), name: f.name));
    }
    await _batchScanItems(items, albumLabel);
  }

  Future<void> _pickFolderAndScan() async {
    if (kIsWeb || !Platform.isWindows) return;
    try {
      final result = await Process.run('powershell', [
        '-NoProfile',
        '-STA',
        '-Command',
        "Add-Type -AssemblyName System.Windows.Forms; "
            "\$dlg = New-Object System.Windows.Forms.FolderBrowserDialog; "
            "\$dlg.Description = 'Albüm taramalarını içeren klasörü seçin'; "
            "if (\$dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) { Write-Output \$dlg.SelectedPath }",
      ]);
      final folderPath = result.stdout.toString().trim();
      if (folderPath.isEmpty) return;

      final dir = Directory(folderPath);
      if (!dir.existsSync()) return;

      const allowedExt = {'.jpg', '.jpeg', '.png', '.webp', '.bmp'};
      final imageFiles = dir
          .listSync()
          .whereType<File>()
          .where((f) => allowedExt.contains(p.extension(f.path).toLowerCase()))
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));

      if (imageFiles.isEmpty) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Seçilen klasörde desteklenen görsel bulunamadı.'),
            ),
          );
        }
        return;
      }

      final items = <({Uint8List bytes, String name})>[];
      for (final file in imageFiles) {
        items.add(
            (bytes: await file.readAsBytes(), name: p.basename(file.path)));
      }
      await _batchScanItems(items, p.basename(dir.path));
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Klasör seçimi başarısız: $e')),
        );
      }
    }
  }

  Future<void> _batchRestoreSelected(List<DetectedPhoto> allPhotos) async {
    final selectedList =
        allPhotos.where((p) => _selectedIds.contains(p.id)).toList();
    if (selectedList.isEmpty) return;

    setState(() {
      _isScanning = true;
      _scanningProgressText = 'Restore ediliyor 1/${selectedList.length}...';
    });

    int doneCount = 0;
    try {
      final api = ref.read(apiServiceProvider);
      final settings = ref.read(settingsProvider);
      final opts = RestoreOptions(
        scratchRepair: true,
        denoiseDeblur: true,
        autoColor: true,
        faceRestore: true,
        upscale: true,
        upscaleFactor: 2,
        faceModel: settings.faceModel,
        upscaleModel: settings.upscaleModel,
        colorizeModel: settings.colorizeModel,
      );

      for (var i = 0; i < selectedList.length; i++) {
        if (mounted) {
          setState(() {
            _scanningProgressText =
                'Restore ediliyor ${i + 1}/${selectedList.length}...';
          });
        }
        final photo = selectedList[i];
        final res = await api.enhancePhoto(
          imageUrl: photo.cropUrl,
          options: opts,
        );
        final updated = photo.copyWith(
          restoredUrl: res.resultUrl,
          width: res.width > 0 ? res.width : photo.width,
          height: res.height > 0 ? res.height : photo.height,
          appliedOperations: res.appliedOperations,
          enginesUsed: res.enginesUsed,
        );
        await ref
            .read(albumGalleryProvider.notifier)
            .updateSinglePhoto(updated);
        doneCount++;
      }

      if (mounted) {
        setState(() {
          _selectedIds.clear();
          _selectionModeActive = false;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('$doneCount fotoğraf başarıyla restore edildi.'),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Toplu restorasyon hatası: $e')),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _isScanning = false;
          _scanningProgressText = null;
        });
      }
    }
  }

  Future<void> _renameSelectedAlbum(List<DetectedPhoto> allPhotos) async {
    final selectedList =
        allPhotos.where((p) => _selectedIds.contains(p.id)).toList();
    if (selectedList.isEmpty) return;

    final controller =
        TextEditingController(text: selectedList.first.albumName);
    final newName = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Albüm Adını Düzenle'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: 'Albüm Adı',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('İptal'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(controller.text),
            child: const Text('Kaydet'),
          ),
        ],
      ),
    );
    controller.dispose();

    if (newName == null || newName.trim().isEmpty) return;
    await ref
        .read(albumGalleryProvider.notifier)
        .renameAlbum(Set<String>.from(_selectedIds), newName);
    if (mounted) {
      setState(() {
        _selectedIds.clear();
        _selectionModeActive = false;
      });
    }
  }

  Future<void> _exportSelectedPhotos(List<DetectedPhoto> allPhotos) async {
    final selectedList =
        allPhotos.where((p) => _selectedIds.contains(p.id)).toList();
    if (selectedList.isEmpty) return;

    setState(() => _isBatchExporting = true);
    try {
      final api = ref.read(apiServiceProvider);
      Directory? exportDir;
      if (kIsWeb || !(Platform.isAndroid || Platform.isIOS)) {
        final docsDir = await getApplicationDocumentsDirectory();
        exportDir = Directory(p.join(docsDir.path, 'PhotoMyneExports'));
        if (!exportDir.existsSync()) {
          exportDir.createSync(recursive: true);
        }
      }

      int saved = 0;
      for (final photo in selectedList) {
        final bytes = await api.downloadImageBytes(photo.displayUrl);
        final fileName =
            'photomyne_${photo.id}_${DateTime.now().millisecondsSinceEpoch}.png';
        if (!kIsWeb && (Platform.isAndroid || Platform.isIOS)) {
          await Gal.putImageBytes(bytes, name: fileName);
        } else if (exportDir != null) {
          final outFile = File(p.join(exportDir.path, fileName));
          await outFile.writeAsBytes(bytes);
        }
        saved++;
      }

      if (mounted) {
        setState(() {
          _selectedIds.clear();
          _selectionModeActive = false;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              exportDir != null
                  ? '$saved fotoğraf dışa aktarıldı: ${exportDir.path}'
                  : '$saved fotoğraf cihaz galerisine kaydedildi.',
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Toplu dışa aktarma hatası: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _isBatchExporting = false);
    }
  }

  Future<void> _syncServerCleanup() async {
    try {
      final remaining = ref.read(albumGalleryProvider);
      final keepUrls = <String>[];
      for (final p in remaining) {
        if (p.cropUrl.isNotEmpty) keepUrls.add(p.cropUrl);
        if (p.restoredUrl != null && p.restoredUrl!.isNotEmpty) {
          keepUrls.add(p.restoredUrl!);
        }
        if (p.originalPageUrl.isNotEmpty) keepUrls.add(p.originalPageUrl);
      }
      await ref.read(apiServiceProvider).cleanupStorage(keepUrls: keepUrls);
    } catch (_) {}
  }

  Future<bool> _confirmDeleteDialog(String title, String message) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('İptal'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Sil'),
          ),
        ],
      ),
    );
    return confirmed == true;
  }

  Future<void> _performDeleteWithUndo(
    List<DetectedPhoto> targets,
    String message,
  ) async {
    if (targets.isEmpty) return;
    final ids = targets.map((p) => p.id).toSet();
    await ref.read(albumGalleryProvider.notifier).removePhotos(ids);
    if (!mounted) return;

    bool undone = false;
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    final controller = messenger.showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 5),
        content: Text(message),
        action: SnackBarAction(
          label: 'Geri Al',
          onPressed: () {
            undone = true;
            unawaited(
              ref.read(albumGalleryProvider.notifier).restorePhotos(targets),
            );
          },
        ),
      ),
    );
    unawaited(
      controller.closed.then((_) {
        if (!undone) {
          unawaited(_syncServerCleanup());
        }
      }),
    );
  }

  Future<void> _deleteSelectedPhotos() async {
    final count = _selectedIds.length;
    if (count == 0) return;

    if (!await _confirmDeleteDialog(
      'Fotoğrafları Sil',
      '$count fotoğraf galeriden kaldırılacak. Devam edilsin mi?',
    )) {
      return;
    }

    final all = ref.read(albumGalleryProvider);
    final targets = all.where((p) => _selectedIds.contains(p.id)).toList();
    if (mounted) {
      setState(() {
        _selectedIds.clear();
        _selectionModeActive = false;
      });
    }
    await _performDeleteWithUndo(targets, '$count fotoğraf silindi.');
  }

  Future<void> _deleteSinglePhoto(DetectedPhoto photo) async {
    if (!await _confirmDeleteDialog(
      'Fotoğrafı Sil',
      'Foto #${photo.index} galeriden kaldırılacak. Devam edilsin mi?',
    )) {
      return;
    }

    await _performDeleteWithUndo([photo], 'Foto #${photo.index} silindi.');
  }

  Future<void> _deleteAlbumGroup(
    String groupLabel,
    List<DetectedPhoto> groupPhotos,
  ) async {
    if (!await _confirmDeleteDialog(
      'Albümü Sil',
      '"$groupLabel" içindeki ${groupPhotos.length} fotoğraf silinecek. Devam edilsin mi?',
    )) {
      return;
    }

    await _performDeleteWithUndo(
      List<DetectedPhoto>.from(groupPhotos),
      '${groupPhotos.length} fotoğraflı albüm silindi.',
    );
  }

  Future<void> _generateAndScanDemoAlbumPage() async {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder, const Rect.fromLTWH(0, 0, 1200, 900));

    // Album paper background
    canvas.drawRect(
      const Rect.fromLTWH(0, 0, 1200, 900),
      Paint()..color = const Color(0xFFF3EFE6),
    );

    // Photo 1 (slightly tilted warm vintage frame)
    canvas.save();
    canvas.translate(80, 70);
    canvas.rotate(0.03);
    canvas.drawRect(
      const Rect.fromLTWH(0, 0, 460, 340),
      Paint()
        ..shader = const LinearGradient(
          colors: [Color(0xFF476C9B), Color(0xFFD19C62)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ).createShader(const Rect.fromLTWH(0, 0, 460, 340)),
    );
    canvas.drawCircle(
        const Offset(230, 150), 65, Paint()..color = const Color(0xFFEBD2B4));
    canvas.restore();

    // Photo 2 (slightly tilted portrait frame)
    canvas.save();
    canvas.translate(650, 90);
    canvas.rotate(-0.04);
    canvas.drawRect(
      const Rect.fromLTWH(0, 0, 420, 480),
      Paint()
        ..shader = const LinearGradient(
          colors: [Color(0xFF3E6B52), Color(0xFF8FA876)],
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
        ).createShader(const Rect.fromLTWH(0, 0, 420, 480)),
    );
    canvas.drawRect(
      const Rect.fromLTWH(55, 70, 310, 320),
      Paint()
        ..color = Colors.white.withValues(alpha: 0.75)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 6,
    );
    canvas.restore();

    final picture = recorder.endRecording();
    final img = await picture.toImage(1200, 900);
    final byteData = await img.toByteData(format: ui.ImageByteFormat.png);
    if (byteData != null) {
      await _scanAlbumBytes(
          byteData.buffer.asUint8List(), 'demo_album_page.png');
    }
  }

  Map<String, List<DetectedPhoto>> _groupByDateAlbum(
      List<DetectedPhoto> photos) {
    final grouped = <String, List<DetectedPhoto>>{};
    for (final photo in photos) {
      final key = '${photo.albumName} • ${_formatDate(photo.createdAt)}';
      grouped.putIfAbsent(key, () => []).add(photo);
    }
    return grouped;
  }

  String _formatDate(DateTime dt) {
    final d = dt.day.toString().padLeft(2, '0');
    final m = dt.month.toString().padLeft(2, '0');
    return '$d.$m.${dt.year}';
  }

  Widget _buildModelDownloadBanner(
    BuildContext context,
    ModelsDownloadState downloadState,
  ) {
    final colorScheme = Theme.of(context).colorScheme;
    Future<dynamic> openSettings() => Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => const SettingsScreen()),
        );

    if (downloadState.isDownloading) {
      final active = downloadState.activeModel;
      final title = active != null
          ? 'AI Model İndiriliyor: ${active.filename}'
          : 'AI Modelleri İndiriliyor...';
      final hasTotal = active?.totalBytes != null && active!.totalBytes! > 0;
      final progressValue = active != null && hasTotal
          ? (active.progressPct / 100.0).clamp(0.0, 1.0)
          : (downloadState.overallProgressPct > 0
              ? (downloadState.overallProgressPct / 100.0).clamp(0.0, 1.0)
              : null);

      final parts = <String>[];
      if (active != null) {
        if (active.isValidating) {
          parts.add('Doğrulanıyor...');
        } else {
          parts.add('%${active.progressPct.toStringAsFixed(1)}');
          if (hasTotal) {
            parts.add(
              '${ModelDownloadItem.formatBytes(active.downloadedBytes)} / ${ModelDownloadItem.formatBytes(active.totalBytes!)}',
            );
          } else if (active.downloadedBytes > 0) {
            parts.add(ModelDownloadItem.formatBytes(active.downloadedBytes));
          }
          if (active.speedMbps > 0) {
            parts.add('${active.speedMbps.toStringAsFixed(1)} MB/s');
          }
          final eta = ModelDownloadItem.formatEta(active.etaSeconds);
          if (eta.isNotEmpty) {
            parts.add(eta);
          }
        }
      }

      return Material(
        color: colorScheme.primaryContainer.withValues(alpha: 0.55),
        child: InkWell(
          onTap: openSettings,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: colorScheme.primary,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ),
                    Text(
                      '${downloadState.readyCount}/${downloadState.requiredCount}',
                      style: Theme.of(context).textTheme.labelMedium,
                    ),
                    const SizedBox(width: 4),
                    const Icon(Icons.chevron_right, size: 18),
                  ],
                ),
                const SizedBox(height: 6),
                ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    value: progressValue,
                    minHeight: 6,
                  ),
                ),
                if (parts.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    parts.join(' • '),
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
              ],
            ),
          ),
        ),
      );
    }

    if (downloadState.hasFailures) {
      return Material(
        color: colorScheme.errorContainer.withValues(alpha: 0.7),
        child: InkWell(
          onTap: openSettings,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Row(
              children: [
                Icon(Icons.error_outline, color: colorScheme.error, size: 20),
                const SizedBox(width: 10),
                const Expanded(
                  child: Text(
                    'Bazı AI modelleri indirilemedi',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
                TextButton(
                  onPressed: () {
                    final missingOrFailed = downloadState.models
                        .where((m) => !m.isReady && (!m.optional || m.isFailed))
                        .map((m) => m.task)
                        .toList();
                    ref.read(modelDownloadProvider.notifier).startDownload(
                          models:
                              missingOrFailed.isEmpty ? null : missingOrFailed,
                          force: false,
                        );
                  },
                  child: const Text('Tekrar Dene'),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Material(
      color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.7),
      child: InkWell(
        onTap: openSettings,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Row(
            children: [
              Icon(Icons.download_outlined,
                  color: colorScheme.primary, size: 20),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Eksik AI modelleri var (${downloadState.readyCount}/${downloadState.requiredCount})',
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
              ),
              FilledButton.tonal(
                onPressed: () =>
                    ref.read(modelDownloadProvider.notifier).startDownload(),
                child: const Text('İndir'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final photos = ref.watch(albumGalleryProvider);
    final query = _searchQuery.trim().toLowerCase();
    final filteredPhotos = query.isEmpty
        ? photos
        : photos.where((p) {
            return p.albumName.toLowerCase().contains(query) ||
                p.photoYear.toLowerCase().contains(query) ||
                p.note.toLowerCase().contains(query);
          }).toList();
    final api = ref.watch(apiServiceProvider);
    final downloadState = ref.watch(modelDownloadProvider);
    final colorScheme = Theme.of(context).colorScheme;
    final grouped = _groupByDateAlbum(filteredPhotos);
    final showDownloadBanner = downloadState.reachable &&
        (downloadState.isDownloading ||
            downloadState.hasFailures ||
            downloadState.hasMissingRequired);

    return Scaffold(
      appBar: _selectionMode
          ? AppBar(
              leading: IconButton(
                tooltip: 'Seçimi Temizle',
                icon: const Icon(Icons.close),
                onPressed: () => setState(() {
                  _selectedIds.clear();
                  _selectionModeActive = false;
                }),
              ),
              title: Text('${_selectedIds.length} seçildi'),
              actions: [
                IconButton(
                  tooltip: 'Tümünü Seç',
                  icon: const Icon(Icons.select_all),
                  onPressed: () => setState(() {
                    _selectedIds
                      ..clear()
                      ..addAll(photos.map((p) => p.id));
                  }),
                ),
                IconButton(
                  tooltip: 'Seçilenleri Toplu Restore Et',
                  icon: const Icon(Icons.auto_fix_high),
                  onPressed:
                      _isScanning ? null : () => _batchRestoreSelected(photos),
                ),
                IconButton(
                  tooltip: 'Albüm Adını Düzenle',
                  icon: const Icon(Icons.drive_file_rename_outline),
                  onPressed: () => _renameSelectedAlbum(photos),
                ),
                IconButton(
                  tooltip: 'Seçilenleri Dışa Aktar',
                  icon: _isBatchExporting
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.download),
                  onPressed: _isBatchExporting
                      ? null
                      : () => _exportSelectedPhotos(photos),
                ),
                IconButton(
                  tooltip: 'Seçilenleri Sil',
                  icon: const Icon(Icons.delete_outline),
                  onPressed: _deleteSelectedPhotos,
                ),
              ],
            )
          : AppBar(
              title: _isSearching
                  ? TextField(
                      controller: _searchController,
                      autofocus: true,
                      decoration: const InputDecoration(
                        hintText: 'Albüm, yıl veya not ara...',
                        border: InputBorder.none,
                      ),
                      onChanged: (val) => setState(() => _searchQuery = val),
                    )
                  : Row(
                      children: [
                        Icon(Icons.photo_album_outlined,
                            color: colorScheme.primary),
                        const SizedBox(width: 10),
                        const Text('PhotoMyne AI'),
                      ],
                    ),
              actions: [
                if (photos.isNotEmpty)
                  IconButton(
                    tooltip: _isSearching ? 'Aramayı Kapat' : 'Ara',
                    icon: Icon(_isSearching ? Icons.close : Icons.search),
                    onPressed: () => setState(() {
                      if (_isSearching) {
                        _isSearching = false;
                        _searchQuery = '';
                        _searchController.clear();
                      } else {
                        _isSearching = true;
                      }
                    }),
                  ),
                if (photos.isNotEmpty)
                  IconButton(
                    tooltip: 'Çoklu Seçim',
                    icon: const Icon(Icons.checklist),
                    onPressed: () => setState(() {
                      _selectionModeActive = true;
                    }),
                  ),
                if (!kIsWeb && Platform.isWindows)
                  IconButton(
                    tooltip: 'Klasörden Toplu Tara',
                    icon: const Icon(Icons.create_new_folder_outlined),
                    onPressed: _isScanning ? null : _pickFolderAndScan,
                  ),
                IconButton(
                  tooltip: 'Galeriden Seç (Çoklu)',
                  icon: const Icon(Icons.photo_library_outlined),
                  onPressed: _isScanning ? null : _pickFromGallery,
                ),
                IconButton(
                  tooltip: 'Ayarlar',
                  icon: const Icon(Icons.settings_outlined),
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => const SettingsScreen()),
                  ),
                ),
              ],
            ),
      body: Column(
        children: [
          if (showDownloadBanner)
            _buildModelDownloadBanner(context, downloadState),
          Expanded(
            child: Stack(
              children: [
                if (photos.isEmpty)
                  Center(
                    child: Padding(
                      padding: const EdgeInsets.all(28),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 88,
                            height: 88,
                            decoration: BoxDecoration(
                              color: colorScheme.primaryContainer
                                  .withValues(alpha: 0.65),
                              shape: BoxShape.circle,
                            ),
                            child: Icon(
                              Icons.document_scanner_outlined,
                              size: 42,
                              color: colorScheme.primary,
                            ),
                          ),
                          const SizedBox(height: 18),
                          Text(
                            'Fiziksel Albümlerinizi Dijitalleştirin',
                            textAlign: TextAlign.center,
                            style: Theme.of(context)
                                .textTheme
                                .headlineSmall
                                ?.copyWith(fontWeight: FontWeight.w700),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            'Tek bir sayfa fotoğrafından birden fazla kareyi otomatik kesip yerel AI motorlarıyla renklendirin ve netleştirin.',
                            textAlign: TextAlign.center,
                            style: Theme.of(context).textTheme.bodyMedium,
                          ),
                          const SizedBox(height: 22),
                          OutlinedButton.icon(
                            onPressed: _isScanning
                                ? null
                                : _generateAndScanDemoAlbumPage,
                            icon: const Icon(Icons.auto_awesome),
                            label: const Text(
                                'Örnek Albüm Sayfası Oluştur & Tara'),
                          ),
                        ],
                      ),
                    ),
                  )
                else if (filteredPhotos.isEmpty)
                  const Center(
                    child: Text('Aramanızla eşleşen fotoğraf bulunamadı.'),
                  )
                else
                  ListView(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 100),
                    children: [
                      for (final entry in grouped.entries) ...[
                        Padding(
                          padding: const EdgeInsets.only(top: 12, bottom: 10),
                          child: Row(
                            children: [
                              Text(
                                entry.key,
                                style: Theme.of(context)
                                    .textTheme
                                    .titleMedium
                                    ?.copyWith(fontWeight: FontWeight.w700),
                              ),
                              const SizedBox(width: 8),
                              Chip(
                                visualDensity: VisualDensity.compact,
                                label: Text('${entry.value.length}'),
                              ),
                              const Spacer(),
                              if (!_selectionMode)
                                IconButton(
                                  tooltip: 'Albümü Sil',
                                  icon: const Icon(Icons.delete_sweep_outlined,
                                      size: 20),
                                  onPressed: () =>
                                      _deleteAlbumGroup(entry.key, entry.value),
                                ),
                            ],
                          ),
                        ),
                        GridView.builder(
                          shrinkWrap: true,
                          physics: const NeverScrollableScrollPhysics(),
                          itemCount: entry.value.length,
                          gridDelegate:
                              const SliverGridDelegateWithMaxCrossAxisExtent(
                            maxCrossAxisExtent: 220,
                            mainAxisSpacing: 12,
                            crossAxisSpacing: 12,
                            childAspectRatio: 0.85,
                          ),
                          itemBuilder: (context, idx) {
                            final photo = entry.value[idx];
                            final isSelected = _selectedIds.contains(photo.id);
                            return Card(
                              clipBehavior: Clip.antiAlias,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                                side: isSelected
                                    ? BorderSide(
                                        color: colorScheme.primary, width: 2.5)
                                    : BorderSide.none,
                              ),
                              child: InkWell(
                                onLongPress: () => _toggleSelection(photo.id),
                                onTap: () {
                                  if (_selectionMode) {
                                    _toggleSelection(photo.id);
                                    return;
                                  }
                                  Navigator.of(context).push(
                                    MaterialPageRoute(
                                      builder: (_) => PhotoEditorScreen(
                                          initialPhoto: photo),
                                    ),
                                  );
                                },
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    Expanded(
                                      child: Stack(
                                        fit: StackFit.expand,
                                        children: [
                                          Image.network(
                                            api.resolveMediaUrl(
                                                photo.displayUrl),
                                            fit: BoxFit.cover,
                                            errorBuilder: (_, __, ___) =>
                                                const Icon(Icons.photo_outlined,
                                                    size: 36),
                                          ),
                                          if (_selectionMode)
                                            Positioned(
                                              top: 6,
                                              left: 6,
                                              child: Container(
                                                width: 24,
                                                height: 24,
                                                decoration: BoxDecoration(
                                                  color: isSelected
                                                      ? colorScheme.primary
                                                      : Colors.black.withValues(
                                                          alpha: 0.45),
                                                  shape: BoxShape.circle,
                                                  border: Border.all(
                                                      color: Colors.white,
                                                      width: 1.5),
                                                ),
                                                child: isSelected
                                                    ? const Icon(Icons.check,
                                                        size: 15,
                                                        color: Colors.white)
                                                    : null,
                                              ),
                                            ),
                                          if (photo.isRestored)
                                            Positioned(
                                              top: 6,
                                              right: 6,
                                              child: Container(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                  horizontal: 8,
                                                  vertical: 3,
                                                ),
                                                decoration: BoxDecoration(
                                                  color: colorScheme.primary,
                                                  borderRadius:
                                                      BorderRadius.circular(14),
                                                ),
                                                child: const Text(
                                                  'Restore',
                                                  style: TextStyle(
                                                    color: Colors.white,
                                                    fontSize: 10,
                                                    fontWeight: FontWeight.w600,
                                                  ),
                                                ),
                                              ),
                                            ),
                                        ],
                                      ),
                                    ),
                                    Padding(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 10, vertical: 8),
                                      child: Row(
                                        children: [
                                          Expanded(
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                                Text(
                                                  'Foto #${photo.index}',
                                                  style: const TextStyle(
                                                      fontWeight:
                                                          FontWeight.w600,
                                                      fontSize: 13),
                                                ),
                                                if (photo
                                                        .photoYear.isNotEmpty ||
                                                    photo.note.isNotEmpty)
                                                  Text(
                                                    [
                                                      if (photo
                                                          .photoYear.isNotEmpty)
                                                        photo.photoYear,
                                                      if (photo.note.isNotEmpty)
                                                        photo.note,
                                                    ].join(' • '),
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    style: Theme.of(context)
                                                        .textTheme
                                                        .bodySmall
                                                        ?.copyWith(
                                                            fontSize: 11),
                                                  ),
                                              ],
                                            ),
                                          ),
                                          Text(
                                            '${photo.width}×${photo.height}',
                                            style: Theme.of(context)
                                                .textTheme
                                                .bodySmall,
                                          ),
                                          if (!_selectionMode) ...[
                                            const SizedBox(width: 4),
                                            IconButton(
                                              tooltip: 'Fotoğrafı Sil',
                                              visualDensity:
                                                  VisualDensity.compact,
                                              padding: EdgeInsets.zero,
                                              constraints: const BoxConstraints(
                                                minWidth: 28,
                                                minHeight: 28,
                                              ),
                                              icon: Icon(
                                                Icons.delete_outline,
                                                size: 18,
                                                color: colorScheme.error,
                                              ),
                                              onPressed: () =>
                                                  _deleteSinglePhoto(photo),
                                            ),
                                          ],
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                      ],
                    ],
                  ),
                if (_isScanning)
                  Container(
                    color: Colors.black.withValues(alpha: 0.45),
                    child: Center(
                      child: Card(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 26, vertical: 20),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const CircularProgressIndicator(),
                              const SizedBox(height: 14),
                              Text(
                                _scanningProgressText ??
                                    'Albüm sayfası analiz ediliyor ve kırpılıyor...',
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
      floatingActionButtonLocation: FloatingActionButtonLocation.centerFloat,
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _isScanning ? null : _openAlbumScannerCamera,
        icon: const Icon(Icons.document_scanner),
        label: const Text('Albüm Tara'),
      ),
    );
  }
}
