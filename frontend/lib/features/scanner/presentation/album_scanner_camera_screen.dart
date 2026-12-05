import 'dart:io';
import 'dart:ui' as ui;

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';

import '../../../core/providers/app_providers.dart';
import '../application/live_photo_detector.dart';
import '../domain/tilt_glare_calculator.dart';
import 'multi_scan_result_screen.dart';
import 'widgets/glare_prevention_overlay.dart';

class AlbumScannerCameraScreen extends ConsumerStatefulWidget {
  const AlbumScannerCameraScreen({super.key});

  @override
  ConsumerState<AlbumScannerCameraScreen> createState() =>
      _AlbumScannerCameraScreenState();
}

class _AlbumScannerCameraScreenState
    extends ConsumerState<AlbumScannerCameraScreen>
    with SingleTickerProviderStateMixin {
  final ImagePicker _picker = ImagePicker();
  CameraController? _cameraController;
  late final AnimationController _pulseController;

  bool _isInitializing = true;
  bool _isUploading = false;
  bool _useFallbackMode = false;
  String? _statusNote;

  @override
  void initState() {
    super.initState();
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1100),
    )..repeat(reverse: true);
    _setupScanner();
  }

  bool get _isMobilePlatform =>
      !kIsWeb && (Platform.isAndroid || Platform.isIOS);

  Future<void> _setupScanner() async {
    final detector = ref.read(livePhotoDetectorProvider.notifier);

    if (!_isMobilePlatform) {
      detector.startSensors(forceSimulated: true);
      if (mounted) {
        setState(() {
          _isInitializing = false;
          _useFallbackMode = true;
          _statusNote =
              'Masaüstü ortamında canlı kamera akışı yerine Galeri Seçici ve Simüle Açı Kontrolü aktif.';
        });
      }
      return;
    }

    detector.startSensors(forceSimulated: false);

    try {
      final cameras = await availableCameras();
      if (cameras.isEmpty) {
        detector.startSensors(forceSimulated: true);
        if (mounted) {
          setState(() {
            _isInitializing = false;
            _useFallbackMode = true;
            _statusNote =
                'Kamera sensörü bulunamadı. Galeriden albüm sayfası seçebilirsiniz.';
          });
        }
        return;
      }

      final backCam = cameras.firstWhere(
        (c) => c.lensDirection == CameraLensDirection.back,
        orElse: () => cameras.first,
      );

      final ctrl = CameraController(
        backCam,
        ResolutionPreset.high,
        enableAudio: false,
        imageFormatGroup: Platform.isIOS
            ? ImageFormatGroup.bgra8888
            : ImageFormatGroup.yuv420,
      );

      await ctrl.initialize();
      await ctrl.startImageStream(detector.processCameraFrame);

      if (!mounted) {
        await ctrl.dispose();
        return;
      }

      setState(() {
        _cameraController = ctrl;
        _isInitializing = false;
        _useFallbackMode = false;
      });
    } catch (e) {
      detector.startSensors(forceSimulated: true);
      if (mounted) {
        setState(() {
          _isInitializing = false;
          _useFallbackMode = true;
          _statusNote =
              'Kamera akışı başlatılamadı ($e). Simüle kontrol ve galeriden seçim aktif.';
        });
      }
    }
  }

  Future<void> _submitScanBytes(Uint8List bytes, String filename) async {
    setState(() => _isUploading = true);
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
      await Navigator.of(context).pushReplacement(
        MaterialPageRoute(
          builder: (_) => MultiScanResultScreen(initialSession: session),
        ),
      );
    } catch (e) {
      if (mounted) {
        setState(() => _isUploading = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Tarama gönderilemedi: $e')),
        );
      }
    }
  }

  Future<void> _captureAndScan() async {
    if (_isUploading) return;

    final ctrl = _cameraController;
    if (ctrl != null && ctrl.value.isInitialized && !_useFallbackMode) {
      try {
        if (ctrl.value.isStreamingImages) {
          await ctrl.stopImageStream();
        }
        final XFile shot = await ctrl.takePicture();
        final bytes = await shot.readAsBytes();
        await _submitScanBytes(bytes, 'camera_album.jpg');
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Çekim hatası: $e')),
          );
        }
      }
      return;
    }

    // Fallback / Desktop shutter captures a synthetic 2-photo tilted album page
    final bytes = await _renderSimulatedAlbumBytes();
    if (bytes != null) {
      await _submitScanBytes(bytes, 'simulated_album_capture.png');
    }
  }

  Future<void> _pickFromGallery() async {
    if (_isUploading) return;
    final XFile? file = await _picker.pickImage(source: ImageSource.gallery);
    if (file == null) return;
    final bytes = await file.readAsBytes();
    await _submitScanBytes(bytes, file.name);
  }

  Future<Uint8List?> _renderSimulatedAlbumBytes() async {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder, const Rect.fromLTWH(0, 0, 1200, 900));

    canvas.drawRect(
      const Rect.fromLTWH(0, 0, 1200, 900),
      Paint()..color = const Color(0xFFF3EFE6),
    );

    canvas.save();
    canvas.translate(90, 90);
    canvas.rotate(0.03);
    canvas.drawRect(
      const Rect.fromLTWH(0, 0, 450, 340),
      Paint()
        ..shader = const LinearGradient(
          colors: [Color(0xFF476C9B), Color(0xFFD19C62)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ).createShader(const Rect.fromLTWH(0, 0, 450, 340)),
    );
    canvas.drawCircle(
        const Offset(225, 160), 60, Paint()..color = const Color(0xFFEBD2B4));
    canvas.restore();

    canvas.save();
    canvas.translate(640, 110);
    canvas.rotate(-0.035);
    canvas.drawRect(
      const Rect.fromLTWH(0, 0, 430, 470),
      Paint()
        ..shader = const LinearGradient(
          colors: [Color(0xFF3E6B52), Color(0xFF8FA876)],
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
        ).createShader(const Rect.fromLTWH(0, 0, 430, 470)),
    );
    canvas.restore();

    final picture = recorder.endRecording();
    final img = await picture.toImage(1200, 900);
    final byteData = await img.toByteData(format: ui.ImageByteFormat.png);
    return byteData?.buffer.asUint8List();
  }

  @override
  void dispose() {
    _pulseController.dispose();
    final ctrl = _cameraController;
    if (ctrl != null) {
      if (ctrl.value.isStreamingImages) {
        ctrl.stopImageStream().catchError((_) {});
      }
      ctrl.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scannerState = ref.watch(livePhotoDetectorProvider);
    final colorScheme = Theme.of(context).colorScheme;

    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: const Text('Akıllı Albüm Tarayıcı'),
        actions: [
          IconButton(
            tooltip: 'Galeriden Seç',
            onPressed: _isUploading ? null : _pickFromGallery,
            icon: const Icon(Icons.photo_library_outlined),
          ),
        ],
      ),
      body: Stack(
        fit: StackFit.expand,
        children: [
          if (_isInitializing)
            const Center(child: CircularProgressIndicator(color: Colors.white))
          else if (!_useFallbackMode && _cameraController != null)
            CameraPreview(_cameraController!)
          else
            _DesktopSimulatedPreview(
              tiltDegrees: scannerState.simulatedTiltDegrees,
              hasGlare: scannerState.glare.hasGlare,
              statusNote: _statusNote,
            ),

          // Live multi-photo bounding boxes with animated corner accents
          if (!_isInitializing)
            IgnorePointer(
              child: AnimatedBuilder(
                animation: _pulseController,
                builder: (context, _) {
                  return CustomPaint(
                    painter: _LiveDetectedFramesPainter(
                      regions: scannerState.detectedPhotos,
                      pulse: _pulseController.value,
                      accentColor: scannerState.tilt.isIdeal
                          ? const Color(0xFF22C55E)
                          : colorScheme.primary,
                    ),
                  );
                },
              ),
            ),

          // Spirit level tilt indicator & glare prevention warnings
          if (!_isInitializing)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: GlarePreventionOverlay(scannerState: scannerState),
            ),

          // Simulated tilt slider on Desktop / sensorless fallback
          if (_useFallbackMode && !_isInitializing)
            Positioned(
              bottom: 112,
              left: 20,
              right: 20,
              child: Card(
                color: Colors.black.withValues(alpha: 0.72),
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          const Icon(Icons.screen_rotation,
                              color: Colors.white70, size: 18),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Simüle Cihaz Eğim Açısı: ${scannerState.simulatedTiltDegrees.toStringAsFixed(0)}°',
                              style: const TextStyle(
                                  color: Colors.white, fontSize: 12.5),
                            ),
                          ),
                        ],
                      ),
                      Slider(
                        value: scannerState.simulatedTiltDegrees,
                        min: 0,
                        max: 50,
                        divisions: 50,
                        label: '${scannerState.simulatedTiltDegrees.round()}°',
                        onChanged: (val) => ref
                            .read(livePhotoDetectorProvider.notifier)
                            .updateSimulatedTilt(val),
                      ),
                    ],
                  ),
                ),
              ),
            ),

          // Bottom controls: Gallery Picker + High-Res Shutter
          Positioned(
            bottom: 24,
            left: 24,
            right: 24,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                FilledButton.tonalIcon(
                  onPressed: _isUploading ? null : _pickFromGallery,
                  icon: const Icon(Icons.photo_library_outlined),
                  label: const Text('Galeri'),
                ),
                GestureDetector(
                  onTap: _isUploading ? null : _captureAndScan,
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 200),
                    width: 76,
                    height: 76,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: scannerState.tilt.isIdeal
                            ? const Color(0xFF22C55E)
                            : Colors.white,
                        width: 4.5,
                      ),
                      color: Colors.white.withValues(alpha: 0.2),
                    ),
                    child: Center(
                      child: Container(
                        width: 58,
                        height: 58,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: _isUploading ? Colors.grey : Colors.white,
                        ),
                        child: _isUploading
                            ? const Padding(
                                padding: EdgeInsets.all(16),
                                child:
                                    CircularProgressIndicator(strokeWidth: 2.5),
                              )
                            : Icon(
                                _useFallbackMode
                                    ? Icons.document_scanner
                                    : Icons.camera_alt,
                                color: Colors.black87,
                                size: 28,
                              ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 96),
              ],
            ),
          ),

          if (_isUploading)
            Container(
              color: Colors.black.withValues(alpha: 0.55),
              child: const Center(
                child: Card(
                  child: Padding(
                    padding: EdgeInsets.symmetric(horizontal: 24, vertical: 18),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        CircularProgressIndicator(),
                        SizedBox(height: 12),
                        Text('Yüksek çözünürlüklü kare kesiliyor...'),
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _DesktopSimulatedPreview extends StatelessWidget {
  final double tiltDegrees;
  final bool hasGlare;
  final String? statusNote;

  const _DesktopSimulatedPreview({
    required this.tiltDegrees,
    required this.hasGlare,
    this.statusNote,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          colors: [Color(0xFF1F242D), Color(0xFF13161C)],
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
        ),
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Center(
            child: Transform(
              alignment: Alignment.center,
              transform: Matrix4.identity()
                ..setEntry(3, 2, 0.001)
                ..rotateX((tiltDegrees - 20) * 0.006),
              child: Container(
                width: 340,
                height: 250,
                decoration: BoxDecoration(
                  color: const Color(0xFFF3EFE6),
                  borderRadius: BorderRadius.circular(14),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.45),
                      blurRadius: 20,
                    ),
                  ],
                ),
                child: Stack(
                  children: [
                    if (hasGlare)
                      Positioned.fill(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(14),
                            gradient: RadialGradient(
                              colors: [
                                Colors.white.withValues(alpha: 0.85),
                                Colors.white.withValues(alpha: 0.0),
                              ],
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
          if (statusNote != null)
            Positioned(
              bottom: 220,
              left: 24,
              right: 24,
              child: Text(
                statusNote!,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white60, fontSize: 12),
              ),
            ),
        ],
      ),
    );
  }
}

class _LiveDetectedFramesPainter extends CustomPainter {
  final List<DetectedPhotoRegion> regions;
  final double pulse;
  final Color accentColor;

  _LiveDetectedFramesPainter({
    required this.regions,
    required this.pulse,
    required this.accentColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final fillPaint = Paint()
      ..color = accentColor.withValues(alpha: 0.12 + 0.08 * pulse)
      ..style = PaintingStyle.fill;

    final borderPaint = Paint()
      ..color = accentColor.withValues(alpha: 0.78)
      ..strokeWidth = 2.0
      ..style = PaintingStyle.stroke;

    final cornerPaint = Paint()
      ..color = Colors.white
      ..strokeWidth = 3.5
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;

    for (final region in regions) {
      final rect = Rect.fromLTRB(
        region.normalizedRect.left * size.width,
        region.normalizedRect.top * size.height,
        region.normalizedRect.right * size.width,
        region.normalizedRect.bottom * size.height,
      );

      final rrect = RRect.fromRectAndRadius(rect, const Radius.circular(8));
      canvas.drawRRect(rrect, fillPaint);
      canvas.drawRRect(rrect, borderPaint);

      final cornerLen = (rect.shortestSide * 0.18).clamp(12.0, 28.0);
      // Top-left bracket
      canvas.drawLine(
          rect.topLeft, rect.topLeft + Offset(cornerLen, 0), cornerPaint);
      canvas.drawLine(
          rect.topLeft, rect.topLeft + Offset(0, cornerLen), cornerPaint);
      // Top-right bracket
      canvas.drawLine(
          rect.topRight, rect.topRight - Offset(cornerLen, 0), cornerPaint);
      canvas.drawLine(
          rect.topRight, rect.topRight + Offset(0, cornerLen), cornerPaint);
      // Bottom-right bracket
      canvas.drawLine(rect.bottomRight, rect.bottomRight - Offset(cornerLen, 0),
          cornerPaint);
      canvas.drawLine(rect.bottomRight, rect.bottomRight - Offset(0, cornerLen),
          cornerPaint);
      // Bottom-left bracket
      canvas.drawLine(
          rect.bottomLeft, rect.bottomLeft + Offset(cornerLen, 0), cornerPaint);
      canvas.drawLine(
          rect.bottomLeft, rect.bottomLeft - Offset(0, cornerLen), cornerPaint);
    }
  }

  @override
  bool shouldRepaint(covariant _LiveDetectedFramesPainter oldDelegate) =>
      oldDelegate.regions != regions ||
      oldDelegate.pulse != pulse ||
      oldDelegate.accentColor != accentColor;
}
