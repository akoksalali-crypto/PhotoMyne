import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gal/gal.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../../core/models/scanned_photo.dart';
import '../../../core/network/api_client.dart';
import '../../../core/providers/app_providers.dart';
import '../../../core/services/local_backend_manager.dart';
import '../../scanner/presentation/widgets/corner_crop_editor.dart';
import 'widgets/before_after_slider.dart';
import 'widgets/inpaint_brush_dialog.dart';

enum _PreviewMode { split, original, processed }

class PhotoEditorScreen extends ConsumerStatefulWidget {
  final DetectedPhoto initialPhoto;

  const PhotoEditorScreen({super.key, required this.initialPhoto});

  @override
  ConsumerState<PhotoEditorScreen> createState() => _PhotoEditorScreenState();
}

class _PhotoEditorScreenState extends ConsumerState<PhotoEditorScreen> {
  late DetectedPhoto _photo;
  late RestoreOptions _options;
  _PreviewMode _previewMode = _PreviewMode.split;
  bool _isProcessing = false;
  bool _isExporting = false;
  bool _showAdjustments = false;
  double _brightness = 0.0;
  double _contrast = 1.0;
  double _warmth = 0.0;
  double _sharpness = 0.0;
  String? _statusMessage;
  List<String> _warnings = const [];

  @override
  void initState() {
    super.initState();
    _photo = widget.initialPhoto;
    final settings = ref.read(settingsProvider);
    _options = RestoreOptions(
      autoColor: _photo.appliedOperations.contains('auto_color'),
      faceRestore: _photo.appliedOperations.contains('face_restore'),
      colorize: _photo.appliedOperations.contains('colorize'),
      upscale: _photo.appliedOperations.any((op) => op.startsWith('upscale')),
      upscaleFactor: _photo.appliedOperations.contains('upscale_4x') ? 4 : 2,
      scratchRepair: _photo.appliedOperations.contains('scratch_repair'),
      denoiseDeblur: _photo.appliedOperations.contains('denoise_deblur'),
      glareRemove: _photo.appliedOperations.contains('glare_remove'),
      defadeRestore: _photo.appliedOperations.contains('defade_restore'),
      motionDeblur: _photo.appliedOperations.contains('motion_deblur'),
      faceModel: settings.faceModel,
      upscaleModel: settings.upscaleModel,
      colorizeModel: settings.colorizeModel,
    );
  }

  Future<void> _runEnhance({RestoreOptions? overrideOptions}) async {
    final opts = overrideOptions ?? _options;
    if (!opts.hasAnyOperation) {
      await _resetToOriginal();
      return;
    }

    setState(() {
      _options = opts;
      _isProcessing = true;
      _statusMessage = 'AI restorasyon işleniyor...';
      _warnings = const [];
    });

    try {
      final api = ref.read(apiServiceProvider);
      // Always enhance from the non-destructive cropped original
      EnhanceResult res;
      try {
        res = await api.enhancePhoto(
          imageUrl: _photo.cropUrl,
          options: opts,
        );
      } on DioException catch (e) {
        final isConnIssue = e.type == DioExceptionType.connectionError ||
            e.type == DioExceptionType.connectionTimeout;
        if (!isConnIssue || kIsWeb || !Platform.isWindows) rethrow;

        if (mounted) {
          setState(() {
            _statusMessage = 'Yerel sunucu yeniden başlatılıyor...';
          });
        }
        final revived = await LocalBackendManager.instance.ensureRunning(
          serverUrl: api.baseUrl,
        );
        if (!revived) rethrow;
        if (mounted) {
          setState(() {
            _statusMessage = 'AI restorasyon yeniden deneniyor...';
          });
        }
        res = await api.enhancePhoto(
          imageUrl: _photo.cropUrl,
          options: opts,
        );
      }

      final updated = _photo.copyWith(
        restoredUrl: res.resultUrl,
        width: res.width > 0 ? res.width : _photo.width,
        height: res.height > 0 ? res.height : _photo.height,
        appliedOperations: res.appliedOperations,
        enginesUsed: res.enginesUsed,
      );

      await ref.read(albumGalleryProvider.notifier).updateSinglePhoto(updated);

      if (mounted) {
        setState(() {
          _photo = updated;
          _brightness = 0.0;
          _contrast = 1.0;
          _warmth = 0.0;
          _sharpness = 0.0;
          _isProcessing = false;
          _previewMode = _PreviewMode.split;
          _warnings = res.warnings;
          _statusMessage =
              'Motor: ${res.activeProvider} • ${res.width}×${res.height}';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isProcessing = false;
          _statusMessage = null;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Restorasyon hatası: ${PhotoMyneApiService.formatError(e)}',
            ),
          ),
        );
      }
    }
  }

  Future<void> _resetToOriginal() async {
    final resetPhoto = _photo.copyWith(
      clearRestoredUrl: true,
      appliedOperations: const [],
      enginesUsed: const {},
    );
    await ref.read(albumGalleryProvider.notifier).updateSinglePhoto(resetPhoto);
    if (mounted) {
      setState(() {
        _photo = resetPhoto;
        _options = const RestoreOptions();
        _warnings = const [];
        _statusMessage = 'Orijinal sürüme dönüldü (tahribatsız).';
      });
    }
  }

  Future<void> _rotatePhoto(int angle) async {
    setState(() {
      _isProcessing = true;
      _statusMessage = 'Fotoğraf döndürülüyor...';
    });
    try {
      final api = ref.read(apiServiceProvider);
      final cropRes = await api.rotatePhoto(
        imageUrl: _photo.cropUrl,
        angle: angle,
      );
      String? rotatedRestoredUrl;
      if (_photo.isRestored && _photo.restoredUrl != null) {
        final restRes = await api.rotatePhoto(
          imageUrl: _photo.restoredUrl!,
          angle: angle,
        );
        rotatedRestoredUrl = restRes['result_url']?.toString();
      }

      final updated = _photo.copyWith(
        cropUrl: cropRes['result_url']?.toString() ?? _photo.cropUrl,
        restoredUrl: rotatedRestoredUrl ?? _photo.restoredUrl,
        width: (cropRes['width'] as num?)?.toInt() ?? _photo.height,
        height: (cropRes['height'] as num?)?.toInt() ?? _photo.width,
      );
      await ref.read(albumGalleryProvider.notifier).updateSinglePhoto(updated);

      if (mounted) {
        setState(() {
          _photo = updated;
          _isProcessing = false;
          _statusMessage = '${updated.width}×${updated.height}';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isProcessing = false;
          _statusMessage = null;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Döndürme hatası: ${PhotoMyneApiService.formatError(e)}',
            ),
          ),
        );
      }
    }
  }

  Future<void> _openBrushInpaint() async {
    final targetUrl = _photo.isRestored && _photo.restoredUrl != null
        ? _photo.restoredUrl!
        : _photo.cropUrl;
    final res = await showDialog<Map<String, dynamic>>(
      context: context,
      useSafeArea: false,
      builder: (_) => InpaintBrushDialog(imageUrl: targetUrl),
    );
    if (res == null || !mounted) return;
    final updated = _photo.copyWith(
      restoredUrl: res['result_url']?.toString() ?? _photo.restoredUrl,
      width: (res['width'] as num?)?.toInt() ?? _photo.width,
      height: (res['height'] as num?)?.toInt() ?? _photo.height,
      appliedOperations: [
        ..._photo.appliedOperations.where((e) => e != 'inpaint_brush'),
        'inpaint_brush',
      ],
      enginesUsed: {
        ..._photo.enginesUsed,
        'inpaint_brush': res['engine']?.toString() ?? 'lama',
      },
    );
    await ref.read(albumGalleryProvider.notifier).updateSinglePhoto(updated);
    if (mounted) {
      setState(() {
        _photo = updated;
        _previewMode = _PreviewMode.split;
        _statusMessage = 'Fırça onarımı uygulandı (${res['engine']})';
      });
    }
  }

  Future<void> _runFullRestore() async {
    await _runEnhance(
      overrideOptions: _options.copyWith(
        scratchRepair: true,
        denoiseDeblur: true,
        autoColor: true,
        faceRestore: true,
        upscale: true,
      ),
    );
  }

  Future<void> _editCorners() async {
    if (_photo.originalPageUrl.isEmpty) return;
    final updated = await showDialog<DetectedPhoto>(
      context: context,
      useSafeArea: false,
      builder: (_) => CornerCropEditorDialog(
        photo: _photo,
        originalImageUrl: _photo.originalPageUrl,
      ),
    );
    if (updated == null || !mounted) return;
    await ref.read(albumGalleryProvider.notifier).updateSinglePhoto(updated);
    if (mounted) {
      setState(() {
        _photo = updated;
        _options = const RestoreOptions();
        _warnings = const [];
        _statusMessage = 'Köşeler güncellendi: ${updated.width}×${updated.height}';
      });
    }
  }

  Future<void> _editMetadata() async {
    final albumCtrl = TextEditingController(text: _photo.albumName);
    final yearCtrl = TextEditingController(text: _photo.photoYear);
    final noteCtrl = TextEditingController(text: _photo.note);

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Fotoğraf Bilgileri'),
        content: SizedBox(
          width: 400,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: albumCtrl,
                decoration: const InputDecoration(
                  labelText: 'Albüm Adı',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: yearCtrl,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: 'Yıl (ör. 1984)',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: noteCtrl,
                maxLines: 2,
                decoration: const InputDecoration(
                  labelText: 'Açıklama / Not (EXIF olarak kaydedilir)',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('İptal'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Kaydet'),
          ),
        ],
      ),
    );

    final nextAlbum = albumCtrl.text.trim();
    final nextYear = yearCtrl.text.trim();
    final nextNote = noteCtrl.text.trim();
    albumCtrl.dispose();
    yearCtrl.dispose();
    noteCtrl.dispose();

    if (saved != true || !mounted) return;
    final updated = _photo.copyWith(
      albumName: nextAlbum.isEmpty ? _photo.albumName : nextAlbum,
      photoYear: nextYear,
      note: nextNote,
    );
    await ref.read(albumGalleryProvider.notifier).updateSinglePhoto(updated);
    if (mounted) {
      setState(() {
        _photo = updated;
        _statusMessage = 'Bilgiler güncellendi.';
      });
    }
  }

  bool get _hasPendingAdjustments =>
      _brightness.abs() > 0.01 ||
      (_contrast - 1.0).abs() > 0.01 ||
      _warmth.abs() > 0.01 ||
      _sharpness > 0.01;

  Widget _applyLivePreviewFilter(Widget child) {
    if (!_hasPendingAdjustments) return child;
    final c = (_contrast + _sharpness * 0.12).clamp(0.3, 2.5);
    final b = _brightness - (_sharpness * 10.0);
    final w = _warmth * 1.1;
    return ColorFiltered(
      colorFilter: ColorFilter.matrix(<double>[
        c, 0, 0, 0, b + w,
        0, c, 0, 0, b,
        0, 0, c, 0, b - w,
        0, 0, 0, 1, 0,
      ]),
      child: child,
    );
  }

  Future<void> _applyAdjustments() async {
    setState(() {
      _isProcessing = true;
      _statusMessage = 'Renk & keskinlik uygulanıyor...';
    });
    try {
      final api = ref.read(apiServiceProvider);
      final targetUrl = _photo.isRestored && _photo.restoredUrl != null
          ? _photo.restoredUrl!
          : _photo.cropUrl;
      final res = await api.adjustPhoto(
        imageUrl: targetUrl,
        brightness: _brightness,
        contrast: _contrast,
        warmth: _warmth,
        sharpness: _sharpness,
      );
      final updated = _photo.copyWith(
        restoredUrl: res['result_url']?.toString() ?? _photo.restoredUrl,
        width: (res['width'] as num?)?.toInt() ?? _photo.width,
        height: (res['height'] as num?)?.toInt() ?? _photo.height,
        appliedOperations: [
          ..._photo.appliedOperations.where((e) => e != 'adjust'),
          'adjust',
        ],
        enginesUsed: {
          ..._photo.enginesUsed,
          'adjust': 'opencv:tone_sharp',
        },
      );
      await ref.read(albumGalleryProvider.notifier).updateSinglePhoto(updated);
      if (mounted) {
        setState(() {
          _photo = updated;
          _brightness = 0.0;
          _contrast = 1.0;
          _warmth = 0.0;
          _sharpness = 0.0;
          _isProcessing = false;
          _previewMode = _PreviewMode.split;
          _statusMessage = 'İnce ayar uygulandı (${updated.width}×${updated.height})';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isProcessing = false;
          _statusMessage = null;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'İnce ayar hatası: ${PhotoMyneApiService.formatError(e)}',
            ),
          ),
        );
      }
    }
  }

  Future<void> _saveToGalleryOrDisk() async {
    String? customFileName;
    String? customDirPath;
    String exportFormat = 'png';
    int exportQuality = 92;

    if (kIsWeb || !(Platform.isAndroid || Platform.isIOS)) {
      final docsDir = await getApplicationDocumentsDirectory();
      final defaultDir = p.join(docsDir.path, 'PhotoMyneExports');
      final defaultName = 'photomyne_${_photo.id}';
      if (!mounted) return;

      final nameController = TextEditingController(text: defaultName);
      final dirController = TextEditingController(text: defaultDir);
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setDlgState) => AlertDialog(
            title: const Text('Fotoğrafı Kaydet'),
            content: SizedBox(
              width: 440,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextField(
                    controller: nameController,
                    decoration: const InputDecoration(
                      labelText: 'Dosya Adı',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: dirController,
                    decoration: const InputDecoration(
                      labelText: 'Hedef Klasör',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      const Text('Biçim:',
                          style: TextStyle(fontWeight: FontWeight.w600)),
                      const SizedBox(width: 12),
                      SegmentedButton<String>(
                        segments: const [
                          ButtonSegment(value: 'png', label: Text('PNG')),
                          ButtonSegment(value: 'jpeg', label: Text('JPEG')),
                        ],
                        selected: {exportFormat},
                        onSelectionChanged: (sel) =>
                            setDlgState(() => exportFormat = sel.first),
                      ),
                    ],
                  ),
                  if (exportFormat == 'jpeg') ...[
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Text('Kalite: %$exportQuality'),
                        Expanded(
                          child: Slider(
                            min: 75,
                            max: 100,
                            divisions: 25,
                            value: exportQuality.toDouble(),
                            onChanged: (v) => setDlgState(
                              () => exportQuality = v.round(),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(false),
                child: const Text('İptal'),
              ),
              FilledButton(
                onPressed: () => Navigator.of(ctx).pop(true),
                child: const Text('Kaydet'),
              ),
            ],
          ),
        ),
      );
      customFileName = nameController.text.trim();
      customDirPath = dirController.text.trim();
      nameController.dispose();
      dirController.dispose();

      if (confirmed != true) return;
    }

    setState(() => _isExporting = true);
    try {
      final api = ref.read(apiServiceProvider);
      final targetUrl = _previewMode == _PreviewMode.original
          ? _photo.cropUrl
          : _photo.displayUrl;
      final bytes = (_photo.note.isNotEmpty ||
              _photo.photoYear.isNotEmpty ||
              exportFormat == 'jpeg')
          ? await api.exportPhotoBytes(
              imageUrl: targetUrl,
              format: exportFormat,
              quality: exportQuality,
              note: _photo.note,
              year: _photo.photoYear,
            )
          : await api.downloadImageBytes(targetUrl);

      final ext = exportFormat == 'jpeg' ? '.jpg' : '.png';
      var fileName = customFileName != null && customFileName.isNotEmpty
          ? customFileName
          : 'photomyne_${_photo.id}_${DateTime.now().millisecondsSinceEpoch}$ext';
      if (!fileName.toLowerCase().endsWith('.png') &&
          !fileName.toLowerCase().endsWith('.jpg') &&
          !fileName.toLowerCase().endsWith('.jpeg')) {
        fileName = '$fileName$ext';
      }

      if (!kIsWeb && (Platform.isAndroid || Platform.isIOS)) {
        await Gal.putImageBytes(bytes, name: fileName);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
                content: Text(
                    'Fotoğraf cihaz galerisine yüksek kalitede kaydedildi.')),
          );
        }
      } else {
        final exportDir = Directory(customDirPath!);
        if (!exportDir.existsSync()) {
          exportDir.createSync(recursive: true);
        }
        final outFile = File(p.join(exportDir.path, fileName));
        await outFile.writeAsBytes(bytes);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Dışa aktarıldı: ${outFile.path}')),
          );
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Kaydetme hatası: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _isExporting = false);
    }
  }

  Future<void> _sharePhoto() async {
    setState(() => _isExporting = true);
    try {
      final api = ref.read(apiServiceProvider);
      final targetUrl = _previewMode == _PreviewMode.original
          ? _photo.cropUrl
          : _photo.displayUrl;
      final bytes = await api.downloadImageBytes(targetUrl);
      final tempDir = await getTemporaryDirectory();
      final tempFile = File(p.join(tempDir.path, 'share_${_photo.id}.png'));
      await tempFile.writeAsBytes(bytes);

      await Share.shareXFiles(
        [XFile(tempFile.path)],
        text: 'PhotoMyne AI ile tarandı ve restore edildi.',
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Paylaşım hatası: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _isExporting = false);
    }
  }

  Future<void> _deletePhoto() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Fotoğrafı Sil'),
        content: Text(
          'Foto #${_photo.index} galeriden kaldırılacak. Devam edilsin mi?',
        ),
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

    if (confirmed != true) return;
    await ref.read(albumGalleryProvider.notifier).removePhoto(_photo.id);
    unawaited(() async {
      try {
        final remaining = ref.read(albumGalleryProvider);
        final keepUrls = <String>[];
        for (final item in remaining) {
          if (item.cropUrl.isNotEmpty) keepUrls.add(item.cropUrl);
          if (item.restoredUrl != null && item.restoredUrl!.isNotEmpty) {
            keepUrls.add(item.restoredUrl!);
          }
          if (item.originalPageUrl.isNotEmpty) {
            keepUrls.add(item.originalPageUrl);
          }
        }
        await ref.read(apiServiceProvider).cleanupStorage(keepUrls: keepUrls);
      } catch (_) {}
    }());

    if (mounted) {
      Navigator.of(context).pop(null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final api = ref.watch(apiServiceProvider);
    final colorScheme = Theme.of(context).colorScheme;
    final originalFullUrl = api.resolveMediaUrl(_photo.cropUrl);
    final processedFullUrl = api.resolveMediaUrl(_photo.displayUrl);

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.keyS, control: true): () {
          if (!_isExporting) unawaited(_saveToGalleryOrDisk());
        },
        const SingleActivator(LogicalKeyboardKey.keyZ, control: true): () {
          if (!_isProcessing && _photo.isRestored) {
            unawaited(_resetToOriginal());
          }
        },
        const SingleActivator(LogicalKeyboardKey.keyR, control: true): () {
          if (!_isProcessing) unawaited(_rotatePhoto(90));
        },
        const SingleActivator(LogicalKeyboardKey.delete): () {
          if (!_isProcessing && !_isExporting) unawaited(_deletePhoto());
        },
      },
      child: Focus(
        autofocus: true,
        child: PopScope(
          canPop: false,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) {
              Navigator.of(context).pop(_photo);
            }
          },
          child: Scaffold(
      appBar: AppBar(
        title: const Text('AI Restorasyon Stüdyosu'),
        actions: [
          if (_photo.originalPageUrl.isNotEmpty)
            IconButton(
              tooltip: 'Köşeleri Düzelt',
              onPressed: _isProcessing ? null : _editCorners,
              icon: const Icon(Icons.crop),
            ),
          IconButton(
            tooltip: 'Fırça ile Leke & Yırtık Sil',
            onPressed: _isProcessing ? null : _openBrushInpaint,
            icon: const Icon(Icons.brush),
          ),
          IconButton(
            tooltip: 'Not & Yıl Ekle',
            onPressed: _isProcessing ? null : _editMetadata,
            icon: const Icon(Icons.edit_note),
          ),
          IconButton(
            tooltip: '90° Sola Döndür',
            onPressed: _isProcessing ? null : () => _rotatePhoto(270),
            icon: const Icon(Icons.rotate_left),
          ),
          IconButton(
            tooltip: '90° Sağa Döndür (Ctrl+R)',
            onPressed: _isProcessing ? null : () => _rotatePhoto(90),
            icon: const Icon(Icons.rotate_right),
          ),
          if (_photo.isRestored)
            IconButton(
              tooltip: 'Orijinale Dön',
              onPressed: _isProcessing ? null : _resetToOriginal,
              icon: const Icon(Icons.undo),
            ),
          IconButton(
            tooltip: 'Paylaş',
            onPressed: _isExporting ? null : _sharePhoto,
            icon: const Icon(Icons.share_outlined),
          ),
          IconButton(
            tooltip: 'Fotoğrafı Sil',
            onPressed:
                (_isProcessing || _isExporting) ? null : _deletePhoto,
            icon: const Icon(Icons.delete_outline),
          ),
          Padding(
            padding: const EdgeInsets.only(right: 10),
            child: FilledButton.icon(
              onPressed: _isExporting ? null : _saveToGalleryOrDisk,
              icon: _isExporting
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.download_done, size: 18),
              label: const Text('Kaydet'),
            ),
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            child: Row(
              children: [
                SegmentedButton<_PreviewMode>(
                  segments: const [
                    ButtonSegment(
                      value: _PreviewMode.split,
                      label: Text('Karşılaştır'),
                      icon: Icon(Icons.compare, size: 16),
                    ),
                    ButtonSegment(
                      value: _PreviewMode.original,
                      label: Text('Orijinal'),
                    ),
                    ButtonSegment(
                      value: _PreviewMode.processed,
                      label: Text('İşlenmiş'),
                    ),
                  ],
                  selected: {_previewMode},
                  onSelectionChanged: (sel) =>
                      setState(() => _previewMode = sel.first),
                ),
                const Spacer(),
                if (_statusMessage != null)
                  Flexible(
                    child: Text(
                      _statusMessage!,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
              ],
            ),
          ),
          if (_warnings.isNotEmpty)
            Container(
              margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: colorScheme.tertiaryContainer.withValues(alpha: 0.6),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(
                children: [
                  const Icon(Icons.info_outline, size: 18),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _warnings.first,
                      style: const TextStyle(fontSize: 12),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(18),
                child: Container(
                  color: Colors.black.withValues(alpha: 0.88),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      if (_previewMode == _PreviewMode.original ||
                          (!_photo.isRestored && !_hasPendingAdjustments))
                        InteractiveViewer(
                          minScale: 1.0,
                          maxScale: 5.0,
                          child: Image.network(
                            originalFullUrl,
                            fit: BoxFit.contain,
                            errorBuilder: (_, __, ___) => const Center(
                                child: Icon(Icons.broken_image,
                                    color: Colors.white54)),
                          ),
                        )
                      else if (_previewMode == _PreviewMode.processed)
                        InteractiveViewer(
                          minScale: 1.0,
                          maxScale: 5.0,
                          child: _applyLivePreviewFilter(
                            Image.network(
                              processedFullUrl,
                              fit: BoxFit.contain,
                              errorBuilder: (_, __, ___) => const Center(
                                  child: Icon(Icons.broken_image,
                                      color: Colors.white54)),
                            ),
                          ),
                        )
                      else
                        BeforeAfterSlider(
                          before: Image.network(originalFullUrl,
                              fit: BoxFit.contain),
                          after: _applyLivePreviewFilter(
                            Image.network(processedFullUrl,
                                fit: BoxFit.contain),
                          ),
                        ),
                      if (_isProcessing)
                        Container(
                          color: Colors.black.withValues(alpha: 0.45),
                          child: const Center(
                            child: Card(
                              child: Padding(
                                padding: EdgeInsets.symmetric(
                                    horizontal: 24, vertical: 18),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    CircularProgressIndicator(),
                                    SizedBox(height: 12),
                                    Text('AI Restorasyon uygulanıyor...'),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          _buildBottomToolbar(colorScheme),
        ],
      ),
    ),
    ),
    ),
    );
  }

  Widget _buildBottomToolbar(ColorScheme colorScheme) {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
      decoration: BoxDecoration(
        color: colorScheme.surface,
        border: Border(
          top: BorderSide(
              color: colorScheme.outlineVariant.withValues(alpha: 0.45)),
        ),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 290),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  FilledButton.tonalIcon(
                    onPressed: _isProcessing ? null : _runFullRestore,
                    icon: const Icon(Icons.auto_fix_high, size: 18),
                    label: const Text('Tam Restorasyon'),
                  ),
                  _AiToolButton(
                    icon: Icons.palette_outlined,
                    label: 'Otomatik Renk & Kontrast',
                    selected: _options.autoColor,
                    onTap: _isProcessing
                        ? null
                        : () => _runEnhance(
                              overrideOptions: _options.copyWith(
                                  autoColor: !_options.autoColor),
                            ),
                  ),
                  _AiToolButton(
                    icon: Icons.healing,
                    label: 'Çizik & Leke Onar',
                    selected: _options.scratchRepair,
                    onTap: _isProcessing
                        ? null
                        : () => _runEnhance(
                              overrideOptions: _options.copyWith(
                                  scratchRepair: !_options.scratchRepair),
                            ),
                  ),
                  _AiToolButton(
                    icon: Icons.flare,
                    label: 'Parlama Gider',
                    selected: _options.glareRemove,
                    onTap: _isProcessing
                        ? null
                        : () => _runEnhance(
                              overrideOptions: _options.copyWith(
                                  glareRemove: !_options.glareRemove),
                            ),
                  ),
                  _AiToolButton(
                    icon: Icons.deblur,
                    label: 'Gren & Bulanıklık Gider',
                    selected: _options.denoiseDeblur,
                    onTap: _isProcessing
                        ? null
                        : () => _runEnhance(
                              overrideOptions: _options.copyWith(
                                  denoiseDeblur: !_options.denoiseDeblur),
                            ),
                  ),
                  _AiToolButton(
                    icon: Icons.center_focus_strong,
                    label: 'Odak / Hareket Netleştir',
                    selected: _options.motionDeblur,
                    onTap: _isProcessing
                        ? null
                        : () => _runEnhance(
                              overrideOptions: _options.copyWith(
                                  motionDeblur: !_options.motionDeblur),
                            ),
                  ),
                  _AiToolButton(
                    icon: Icons.wb_sunny_outlined,
                    label: 'Sararma & Solma Düzelt',
                    selected: _options.defadeRestore,
                    onTap: _isProcessing
                        ? null
                        : () => _runEnhance(
                              overrideOptions: _options.copyWith(
                                  defadeRestore: !_options.defadeRestore),
                            ),
                  ),
                  _AiToolButton(
                    icon: Icons.face_retouching_natural,
                    label: 'Yüz Netleştir',
                    selected: _options.faceRestore,
                    onTap: _isProcessing
                        ? null
                        : () => _runEnhance(
                              overrideOptions: _options.copyWith(
                                  faceRestore: !_options.faceRestore),
                            ),
                  ),
                  _AiToolButton(
                    icon: Icons.gradient,
                    label: 'Siyah-Beyaz Renklendir',
                    selected: _options.colorize,
                    onTap: _isProcessing
                        ? null
                        : () => _runEnhance(
                              overrideOptions:
                                  _options.copyWith(colorize: !_options.colorize),
                            ),
                  ),
                  _AiToolButton(
                    icon: Icons.hd_outlined,
                    label: '${_options.upscaleFactor}x Çözünürlük Artır',
                    selected: _options.upscale,
                    onTap: _isProcessing
                        ? null
                        : () => _runEnhance(
                              overrideOptions:
                                  _options.copyWith(upscale: !_options.upscale),
                            ),
                  ),
                  ChoiceChip(
                    visualDensity: VisualDensity.compact,
                    label: const Text('2x'),
                    selected: _options.upscaleFactor == 2,
                    onSelected: _isProcessing
                        ? null
                        : (_) {
                            final next = _options.copyWith(upscaleFactor: 2);
                            if (next.upscale) {
                              _runEnhance(overrideOptions: next);
                            } else {
                              setState(() => _options = next);
                            }
                          },
                  ),
                  ChoiceChip(
                    visualDensity: VisualDensity.compact,
                    label: const Text('4x'),
                    selected: _options.upscaleFactor == 4,
                    onSelected: _isProcessing
                        ? null
                        : (_) {
                            final next = _options.copyWith(upscaleFactor: 4);
                            if (next.upscale) {
                              _runEnhance(overrideOptions: next);
                            } else {
                              setState(() => _options = next);
                            }
                          },
                  ),
                  FilterChip(
                    visualDensity: VisualDensity.compact,
                    avatar: const Icon(Icons.tune, size: 18),
                    label: const Text('İnce Ayar'),
                    selected: _showAdjustments,
                    onSelected: (val) => setState(() => _showAdjustments = val),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  _ModelPickerChip(
                    label: 'Yüz',
                    valueLabel: _faceModelLabel(_options.faceModel),
                    items: const [
                      PopupMenuItem(
                        value: 'gpen_bfr_1024',
                        child: Text('GPEN-BFR 1024 (Üst Düzey)'),
                      ),
                      PopupMenuItem(
                        value: 'restoreformer_plus_plus',
                        child: Text('RestoreFormer++ (Doğal)'),
                      ),
                      PopupMenuItem(
                        value: 'codeformer',
                        child: Text('CodeFormer 512 (Hızlı)'),
                      ),
                    ],
                    onSelected: _isProcessing
                        ? null
                        : (val) {
                            final next = _options.copyWith(faceModel: val);
                            if (next.faceRestore) {
                              _runEnhance(overrideOptions: next);
                            } else {
                              setState(() => _options = next);
                            }
                          },
                  ),
                  _ModelPickerChip(
                    label: 'Upscale',
                    valueLabel: _upscaleModelLabel(_options.upscaleModel),
                    items: const [
                      PopupMenuItem(
                        value: 'clear_reality_x4',
                        child: Text('ClearReality x4 (Üst Düzey)'),
                      ),
                      PopupMenuItem(
                        value: 'ultra_sharp_x4',
                        child: Text('4x-UltraSharp (Keskin)'),
                      ),
                      PopupMenuItem(
                        value: 'realesr-general-x4v3',
                        child: Text('Real-ESRGAN x4 (Standart)'),
                      ),
                    ],
                    onSelected: _isProcessing
                        ? null
                        : (val) {
                            final next = _options.copyWith(upscaleModel: val);
                            if (next.upscale) {
                              _runEnhance(overrideOptions: next);
                            } else {
                              setState(() => _options = next);
                            }
                          },
                  ),
                  _ModelPickerChip(
                    label: 'Renk',
                    valueLabel: _colorizeModelLabel(_options.colorizeModel),
                    items: const [
                      PopupMenuItem(
                        value: 'ddcolor_artistic',
                        child: Text('DDColor Artistic (Canlı)'),
                      ),
                      PopupMenuItem(
                        value: 'ddcolor_modelscope',
                        child: Text('DDColor ModelScope (Doğal)'),
                      ),
                    ],
                    onSelected: _isProcessing
                        ? null
                        : (val) {
                            final next = _options.copyWith(colorizeModel: val);
                            if (next.colorize) {
                              _runEnhance(overrideOptions: next);
                            } else {
                              setState(() => _options = next);
                            }
                          },
                  ),
                ],
              ),
              if (_showAdjustments) ...[
                const SizedBox(height: 10),
                Wrap(
                  spacing: 14,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    _AdjustmentSlider(
                      label: 'Parlaklık',
                      valueLabel: _brightness >= 0
                          ? '+${_brightness.round()}'
                          : '${_brightness.round()}',
                      value: _brightness,
                      min: -60,
                      max: 60,
                      onChanged: (v) => setState(() => _brightness = v),
                    ),
                    _AdjustmentSlider(
                      label: 'Kontrast',
                      valueLabel: '${_contrast.toStringAsFixed(2)}x',
                      value: _contrast,
                      min: 0.5,
                      max: 1.8,
                      onChanged: (v) => setState(() => _contrast = v),
                    ),
                    _AdjustmentSlider(
                      label: 'Sıcaklık',
                      valueLabel: _warmth >= 0
                          ? '+${_warmth.round()}'
                          : '${_warmth.round()}',
                      value: _warmth,
                      min: -35,
                      max: 35,
                      onChanged: (v) => setState(() => _warmth = v),
                    ),
                    _AdjustmentSlider(
                      label: 'Keskinlik',
                      valueLabel: _sharpness.toStringAsFixed(2),
                      value: _sharpness,
                      min: 0.0,
                      max: 1.5,
                      onChanged: (v) => setState(() => _sharpness = v),
                    ),
                    TextButton(
                      onPressed: _isProcessing
                          ? null
                          : () => setState(() {
                                _brightness = 0.0;
                                _contrast = 1.0;
                                _warmth = 0.0;
                                _sharpness = 0.0;
                              }),
                      child: const Text('Sıfırla'),
                    ),
                    FilledButton.tonal(
                      onPressed: (_isProcessing || !_hasPendingAdjustments)
                          ? null
                          : _applyAdjustments,
                      child: const Text('Uygula'),
                    ),
                  ],
                ),
              ],
              if (_photo.enginesUsed.isNotEmpty) ...[
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: _photo.enginesUsed.entries
                        .map(
                          (entry) => Chip(
                            visualDensity: VisualDensity.compact,
                            label: Text(
                              '${entry.key}: ${entry.value}',
                              style: const TextStyle(fontSize: 11),
                            ),
                          ),
                        )
                        .toList(),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
  String _faceModelLabel(String key) => switch (key) {
        'gpen_bfr_1024' => 'GPEN 1024',
        'restoreformer_plus_plus' => 'RestoreFormer++',
        _ => 'CodeFormer',
      };

  String _upscaleModelLabel(String key) => switch (key) {
        'clear_reality_x4' => 'ClearReality x4',
        'ultra_sharp_x4' => 'UltraSharp x4',
        _ => 'Real-ESRGAN x4',
      };

  String _colorizeModelLabel(String key) => switch (key) {
        'ddcolor_artistic' => 'DDColor Artistic',
        _ => 'DDColor Doğal',
      };
}

class _ModelPickerChip extends StatelessWidget {
  final String label;
  final String valueLabel;
  final List<PopupMenuEntry<String>> items;
  final ValueChanged<String>? onSelected;

  const _ModelPickerChip({
    required this.label,
    required this.valueLabel,
    required this.items,
    required this.onSelected,
  });

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<String>(
      enabled: onSelected != null,
      onSelected: onSelected,
      itemBuilder: (_) => items,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          border: Border.all(
            color: Theme.of(context)
                .colorScheme
                .outlineVariant
                .withValues(alpha: 0.8),
          ),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '$label: $valueLabel',
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500),
            ),
            const SizedBox(width: 2),
            const Icon(Icons.arrow_drop_down, size: 16),
          ],
        ),
      ),
    );
  }
}

class _AiToolButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback? onTap;

  const _AiToolButton({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return FilterChip(
      visualDensity: VisualDensity.compact,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      avatar: Icon(icon, size: 18),
      label: Text(label),
      selected: selected,
      onSelected: onTap == null ? null : (_) => onTap!(),
    );
  }
}

class _AdjustmentSlider extends StatelessWidget {
  final String label;
  final String valueLabel;
  final double value;
  final double min;
  final double max;
  final ValueChanged<double> onChanged;

  const _AdjustmentSlider({
    required this.label,
    required this.valueLabel,
    required this.value,
    required this.min,
    required this.max,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 245,
      child: Row(
        children: [
          SizedBox(
            width: 62,
            child: Text(label, style: const TextStyle(fontSize: 12)),
          ),
          Expanded(
            child: Slider(
              value: value.clamp(min, max),
              min: min,
              max: max,
              onChanged: onChanged,
            ),
          ),
          SizedBox(
            width: 40,
            child: Text(
              valueLabel,
              textAlign: TextAlign.right,
              style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }
}
