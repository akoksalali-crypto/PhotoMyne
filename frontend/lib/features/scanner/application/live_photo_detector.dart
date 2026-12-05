import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_mlkit_object_detection/google_mlkit_object_detection.dart';
import 'package:sensors_plus/sensors_plus.dart';
import 'package:vibration/vibration.dart';

import '../domain/tilt_glare_calculator.dart';

class LiveScannerState {
  final TiltEvaluation tilt;
  final GlareEvaluation glare;
  final List<DetectedPhotoRegion> detectedPhotos;
  final bool isDesktopOrSimulated;
  final double simulatedTiltDegrees;
  final bool isSensorAvailable;

  const LiveScannerState({
    required this.tilt,
    required this.glare,
    required this.detectedPhotos,
    this.isDesktopOrSimulated = false,
    this.simulatedTiltDegrees = 20.0,
    this.isSensorAvailable = false,
  });

  factory LiveScannerState.initial({bool simulated = false}) {
    const initialAngle = 20.0;
    return LiveScannerState(
      tilt: TiltGlareCalculator.evaluateTiltAngle(initialAngle),
      glare: const GlareEvaluation(
        brightPixelRatio: 0.0,
        brightPixelCount: 0,
        sampledPixelCount: 0,
        hasGlare: false,
      ),
      detectedPhotos: const [],
      isDesktopOrSimulated: simulated,
      simulatedTiltDegrees: initialAngle,
      isSensorAvailable: !simulated,
    );
  }

  LiveScannerState copyWith({
    TiltEvaluation? tilt,
    GlareEvaluation? glare,
    List<DetectedPhotoRegion>? detectedPhotos,
    bool? isDesktopOrSimulated,
    double? simulatedTiltDegrees,
    bool? isSensorAvailable,
  }) {
    return LiveScannerState(
      tilt: tilt ?? this.tilt,
      glare: glare ?? this.glare,
      detectedPhotos: detectedPhotos ?? this.detectedPhotos,
      isDesktopOrSimulated: isDesktopOrSimulated ?? this.isDesktopOrSimulated,
      simulatedTiltDegrees: simulatedTiltDegrees ?? this.simulatedTiltDegrees,
      isSensorAvailable: isSensorAvailable ?? this.isSensorAvailable,
    );
  }
}

class LivePhotoDetectorNotifier extends StateNotifier<LiveScannerState> {
  final LowPassTiltFilter _tiltFilter = LowPassTiltFilter(alpha: 0.2);
  StreamSubscription<AccelerometerEvent>? _accelSub;
  ObjectDetector? _mlkitDetector;

  DateTime _lastFrameProcessedAt = DateTime.fromMillisecondsSinceEpoch(0);
  bool _isFrameBusy = false;
  bool _wasInIdealZone = false;
  DateTime _lastHapticAt = DateTime.fromMillisecondsSinceEpoch(0);

  LivePhotoDetectorNotifier() : super(LiveScannerState.initial());

  bool get _supportsMobileHardware =>
      !kIsWeb && (Platform.isAndroid || Platform.isIOS);

  void startSensors({bool forceSimulated = false}) {
    _accelSub?.cancel();
    if (forceSimulated || !_supportsMobileHardware) {
      state = LiveScannerState.initial(simulated: true).copyWith(
        detectedPhotos: _defaultSimulatedFrames(),
      );
      return;
    }

    _initOptionalMlKit();
    try {
      _accelSub = accelerometerEventStream(
        samplingPeriod: SensorInterval.uiInterval,
      ).listen(
        (event) {
          final filtered = _tiltFilter.update(event.x, event.y, event.z);
          final eval = TiltGlareCalculator.evaluateFromAccelerometer(
            filtered.x,
            filtered.y,
            filtered.z,
          );
          _triggerHapticOnIdealEntry(eval.isIdeal);
          state = state.copyWith(
            tilt: eval,
            isSensorAvailable: true,
            isDesktopOrSimulated: false,
          );
        },
        onError: (_) {
          state = state.copyWith(
            isDesktopOrSimulated: true,
            isSensorAvailable: false,
          );
        },
      );
    } catch (_) {
      state = LiveScannerState.initial(simulated: true).copyWith(
        detectedPhotos: _defaultSimulatedFrames(),
      );
    }
  }

  void _initOptionalMlKit() {
    if (!_supportsMobileHardware || _mlkitDetector != null) return;
    try {
      _mlkitDetector = ObjectDetector(
        options: ObjectDetectorOptions(
          mode: DetectionMode.stream,
          classifyObjects: false,
          multipleObjects: true,
        ),
      );
    } catch (_) {
      _mlkitDetector = null;
    }
  }

  Future<void> _triggerHapticOnIdealEntry(bool isIdeal) async {
    final now = DateTime.now();
    if (isIdeal &&
        !_wasInIdealZone &&
        now.difference(_lastHapticAt).inMilliseconds > 750) {
      _lastHapticAt = now;
      try {
        await HapticFeedback.lightImpact();
        if (_supportsMobileHardware) {
          final hasVibrator = await Vibration.hasVibrator();
          if (hasVibrator == true) {
            await Vibration.vibrate(duration: 28, amplitude: 80);
          }
        }
      } catch (_) {}
    }
    _wasInIdealZone = isIdeal;
  }

  void updateSimulatedTilt(double degrees) {
    final clamped = degrees.clamp(0.0, 60.0);
    final eval = TiltGlareCalculator.evaluateTiltAngle(
      clamped,
      pitchDegrees: clamped,
      rollDegrees: 0.0,
    );
    _triggerHapticOnIdealEntry(eval.isIdeal);
    final glareRatio = clamped < 10.0 ? 0.14 : 0.01;
    final hasGlare = glareRatio > TiltGlareCalculator.defaultGlareRatioThreshold;
    state = state.copyWith(
      simulatedTiltDegrees: clamped,
      tilt: eval,
      glare: GlareEvaluation(
        brightPixelRatio: glareRatio,
        brightPixelCount: (glareRatio * 1000).round(),
        sampledPixelCount: 1000,
        hasGlare: hasGlare,
        warningMessage: hasGlare ? 'Işık yansıması algılandı, açıyı değiştirin' : null,
      ),
    );
  }

  void setSimulatedDetectedPhotos(List<DetectedPhotoRegion> regions) {
    state = state.copyWith(detectedPhotos: regions);
  }

  /// Process incoming CameraImage frames throttled at ~6 FPS without blocking UI thread.
  void processCameraFrame(CameraImage image) {
    final now = DateTime.now();
    if (_isFrameBusy || now.difference(_lastFrameProcessedAt).inMilliseconds < 150) {
      return;
    }
    if (image.planes.isEmpty) return;

    _isFrameBusy = true;
    _lastFrameProcessedAt = now;

    try {
      final yPlane = image.planes.first;
      final Uint8List bytes = yPlane.bytes;
      final int width = image.width;
      final int height = image.height;
      final int stride = yPlane.bytesPerRow;

      // On iOS BGRA8888 format, bytesPerPixel == 4; extract green/luma channel cleanly
      Uint8List lumaBuffer = bytes;
      int effectiveStride = stride;
      if (image.format.group == ImageFormatGroup.bgra8888 && bytes.length >= width * height * 4) {
        final extracted = Uint8List(width * height);
        for (int y = 0; y < height; y++) {
          final srcRow = y * stride;
          final dstRow = y * width;
          for (int x = 0; x < width; x++) {
            final p = srcRow + x * 4;
            if (p + 2 < bytes.length) {
              // BT.601 luma approximation from BGR
              extracted[dstRow + x] =
                  ((bytes[p] * 29 + bytes[p + 1] * 150 + bytes[p + 2] * 77) >> 8).clamp(0, 255);
            }
          }
        }
        lumaBuffer = extracted;
        effectiveStride = width;
      }

      final glareEval = TiltGlareCalculator.detectCenterGlareFromLuma(
        lumaBuffer,
        width,
        height,
        rowStride: effectiveStride,
      );

      final regions = TiltGlareCalculator.detectPhotosFromLumaGrid(
        lumaBuffer,
        width,
        height,
        rowStride: effectiveStride,
      );

      state = state.copyWith(
        glare: glareEval,
        detectedPhotos: regions,
      );
    } finally {
      _isFrameBusy = false;
    }
  }

  static List<DetectedPhotoRegion> _defaultSimulatedFrames() {
    return const [
      DetectedPhotoRegion(
        normalizedRect: Rect.fromLTRB(0.08, 0.14, 0.47, 0.48),
        normalizedCorners: [
          Offset(0.08, 0.14),
          Offset(0.47, 0.15),
          Offset(0.46, 0.48),
          Offset(0.09, 0.47),
        ],
      ),
      DetectedPhotoRegion(
        normalizedRect: Rect.fromLTRB(0.53, 0.15, 0.92, 0.56),
        normalizedCorners: [
          Offset(0.53, 0.15),
          Offset(0.92, 0.14),
          Offset(0.91, 0.56),
          Offset(0.54, 0.55),
        ],
      ),
    ];
  }

  @override
  void dispose() {
    _accelSub?.cancel();
    _mlkitDetector?.close();
    super.dispose();
  }
}

final livePhotoDetectorProvider =
    StateNotifierProvider.autoDispose<LivePhotoDetectorNotifier, LiveScannerState>(
  (ref) => LivePhotoDetectorNotifier(),
);

/// Helper to clamp/project angle smoothly for UI spirit level rendering.
double normalizeLevelOffset(double pitchDeg, {double maxDegrees = 45.0}) {
  return (pitchDeg / math.max(1.0, maxDegrees)).clamp(-1.0, 1.0);
}
