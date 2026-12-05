import 'dart:collection';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Offset, Rect;

enum TiltZone {
  tooFlat,
  approachingIdeal,
  ideal,
  tooSteep,
}

class TiltEvaluation {
  final double pitchDegrees;
  final double rollDegrees;
  final double tiltDegrees;
  final TiltZone zone;
  final String message;
  final bool isIdeal;

  const TiltEvaluation({
    required this.pitchDegrees,
    required this.rollDegrees,
    required this.tiltDegrees,
    required this.zone,
    required this.message,
    required this.isIdeal,
  });
}

class GlareEvaluation {
  final double brightPixelRatio;
  final int brightPixelCount;
  final int sampledPixelCount;
  final bool hasGlare;
  final String? warningMessage;

  const GlareEvaluation({
    required this.brightPixelRatio,
    required this.brightPixelCount,
    required this.sampledPixelCount,
    required this.hasGlare,
    this.warningMessage,
  });
}

class DetectedPhotoRegion {
  final Rect normalizedRect;
  final List<Offset> normalizedCorners;

  const DetectedPhotoRegion({
    required this.normalizedRect,
    required this.normalizedCorners,
  });
}

class LowPassTiltFilter {
  final double alpha;
  bool _initialized = false;
  double _x = 0.0;
  double _y = 0.0;
  double _z = 9.81;

  LowPassTiltFilter({this.alpha = 0.18});

  ({double x, double y, double z}) update(double rawX, double rawY, double rawZ) {
    if (!_initialized) {
      _x = rawX;
      _y = rawY;
      _z = rawZ;
      _initialized = true;
    } else {
      _x = _x + alpha * (rawX - _x);
      _y = _y + alpha * (rawY - _y);
      _z = _z + alpha * (rawZ - _z);
    }
    return (x: _x, y: _y, z: _z);
  }

  void reset() {
    _initialized = false;
  }
}

class TiltGlareCalculator {
  static const int defaultLumaThreshold = 245;
  static const double defaultGlareRatioThreshold = 0.08;

  /// Compute pitch, roll, and total tilt angle (degrees) relative to a horizontal album page.
  /// Flat parallel to the page (0, 0, ±9.81) yields 0°.
  static ({double pitchDegrees, double rollDegrees, double tiltDegrees}) calculateTiltAngles(
    double x,
    double y,
    double z,
  ) {
    final mag = math.sqrt(x * x + y * y + z * z);
    if (mag < 1e-5) {
      return (pitchDegrees: 0.0, rollDegrees: 0.0, tiltDegrees: 0.0);
    }

    final pitchRad = math.atan2(x, math.sqrt(y * y + z * z));
    final rollRad = math.atan2(y, math.sqrt(x * x + z * z));
    final tiltRad = math.atan2(math.sqrt(x * x + y * y), z.abs());

    const radToDeg = 180.0 / math.pi;
    return (
      pitchDegrees: pitchRad * radToDeg,
      rollDegrees: rollRad * radToDeg,
      tiltDegrees: tiltRad * radToDeg,
    );
  }

  /// Evaluate tilt angle against anti-glare & perspective thresholds.
  static TiltEvaluation evaluateTiltAngle(
    double tiltDegrees, {
    double pitchDegrees = 0.0,
    double rollDegrees = 0.0,
  }) {
    final normalizedTilt = tiltDegrees.abs().clamp(0.0, 90.0);

    if (normalizedTilt < 12.0) {
      return TiltEvaluation(
        pitchDegrees: pitchDegrees,
        rollDegrees: rollDegrees,
        tiltDegrees: normalizedTilt,
        zone: TiltZone.tooFlat,
        message: 'Parlamayı önlemek için telefonu hafifçe eğin',
        isIdeal: false,
      );
    }

    if (normalizedTilt >= 15.0 && normalizedTilt <= 32.0) {
      return TiltEvaluation(
        pitchDegrees: pitchDegrees,
        rollDegrees: rollDegrees,
        tiltDegrees: normalizedTilt,
        zone: TiltZone.ideal,
        message: 'Harika açı! Parlama engellendi',
        isIdeal: true,
      );
    }

    if (normalizedTilt > 40.0) {
      return TiltEvaluation(
        pitchDegrees: pitchDegrees,
        rollDegrees: rollDegrees,
        tiltDegrees: normalizedTilt,
        zone: TiltZone.tooSteep,
        message: 'Perspektif bozulmasını önlemek için telefonu biraz düzeltin',
        isIdeal: false,
      );
    }

    return TiltEvaluation(
      pitchDegrees: pitchDegrees,
      rollDegrees: rollDegrees,
      tiltDegrees: normalizedTilt,
      zone: TiltZone.approachingIdeal,
      message: 'İdeal açıya çok yakın (15° - 32° aralığına getirin)',
      isIdeal: false,
    );
  }

  /// Convenience wrapper from raw/filtered accelerometer vector to full TiltEvaluation.
  static TiltEvaluation evaluateFromAccelerometer(double x, double y, double z) {
    final angles = calculateTiltAngles(x, y, z);
    return evaluateTiltAngle(
      angles.tiltDegrees,
      pitchDegrees: angles.pitchDegrees,
      rollDegrees: angles.rollDegrees,
    );
  }

  /// Check the center 50%x50% region of a luma buffer for specular light glare (luma > 245 over >8%).
  static GlareEvaluation detectCenterGlareFromLuma(
    Uint8List lumaBytes,
    int width,
    int height, {
    int rowStride = 0,
    int lumaThreshold = defaultLumaThreshold,
    double ratioThreshold = defaultGlareRatioThreshold,
  }) {
    if (width <= 0 || height <= 0 || lumaBytes.isEmpty) {
      return const GlareEvaluation(
        brightPixelRatio: 0.0,
        brightPixelCount: 0,
        sampledPixelCount: 0,
        hasGlare: false,
      );
    }

    final effectiveStride = rowStride >= width ? rowStride : width;
    final startX = (width * 0.25).floor();
    final endX = (width * 0.75).ceil().clamp(startX + 1, width);
    final startY = (height * 0.25).floor();
    final endY = (height * 0.75).ceil().clamp(startY + 1, height);

    int bright = 0;
    int total = 0;

    for (int y = startY; y < endY; y++) {
      final rowOffset = y * effectiveStride;
      if (rowOffset + endX > lumaBytes.length) break;
      for (int x = startX; x < endX; x++) {
        total++;
        if (lumaBytes[rowOffset + x] > lumaThreshold) {
          bright++;
        }
      }
    }

    if (total == 0) {
      return const GlareEvaluation(
        brightPixelRatio: 0.0,
        brightPixelCount: 0,
        sampledPixelCount: 0,
        hasGlare: false,
      );
    }

    final ratio = bright / total;
    final hasGlare = ratio > ratioThreshold;
    return GlareEvaluation(
      brightPixelRatio: ratio,
      brightPixelCount: bright,
      sampledPixelCount: total,
      hasGlare: hasGlare,
      warningMessage: hasGlare ? 'Işık yansıması algılandı, açıyı değiştirin' : null,
    );
  }

  /// Lightweight real-time multi-photo bounding box detector from a luma (Y-plane) buffer.
  static List<DetectedPhotoRegion> detectPhotosFromLumaGrid(
    Uint8List lumaBytes,
    int width,
    int height, {
    int rowStride = 0,
    int gridCols = 64,
    int gridRows = 48,
  }) {
    if (width < 16 || height < 16 || lumaBytes.isEmpty) {
      return const [];
    }

    final effectiveStride = rowStride >= width ? rowStride : width;
    final grid = Uint8List(gridCols * gridRows);
    final borderSamples = <int>[];

    for (int gy = 0; gy < gridRows; gy++) {
      final sy = ((gy + 0.5) * height / gridRows).floor().clamp(0, height - 1);
      final rowBase = sy * effectiveStride;
      for (int gx = 0; gx < gridCols; gx++) {
        final sx = ((gx + 0.5) * width / gridCols).floor().clamp(0, width - 1);
        final idx = rowBase + sx;
        final val = idx < lumaBytes.length ? lumaBytes[idx] : 0;
        grid[gy * gridCols + gx] = val;
        if (gy <= 1 || gy >= gridRows - 2 || gx <= 1 || gx >= gridCols - 2) {
          borderSamples.add(val);
        }
      }
    }

    borderSamples.sort();
    final bgMedian = borderSamples[borderSamples.length ~/ 2];

    // Binary foreground mask where pixel differs meaningfully from page background
    final mask = Uint8List(grid.length);
    for (int i = 0; i < grid.length; i++) {
      if ((grid[i] - bgMedian).abs() > 26) {
        mask[i] = 1;
      }
    }

    final visited = Uint8List(grid.length);
    final regions = <DetectedPhotoRegion>[];
    final totalCells = gridCols * gridRows;
    final minArea = (totalCells * 0.025).round();
    final maxArea = (totalCells * 0.85).round();

    for (int start = 0; start < grid.length; start++) {
      if (mask[start] == 0 || visited[start] == 1) continue;

      final queue = Queue<int>()..add(start);
      visited[start] = 1;
      int area = 0;
      int minX = gridCols, maxX = 0, minY = gridRows, maxY = 0;

      while (queue.isNotEmpty) {
        final curr = queue.removeFirst();
        final cx = curr % gridCols;
        final cy = curr ~/ gridCols;
        area++;

        if (cx < minX) minX = cx;
        if (cx > maxX) maxX = cx;
        if (cy < minY) minY = cy;
        if (cy > maxY) maxY = cy;

        for (final (nx, ny) in [
          (cx - 1, cy),
          (cx + 1, cy),
          (cx, cy - 1),
          (cx, cy + 1),
        ]) {
          if (nx < 0 || nx >= gridCols || ny < 0 || ny >= gridRows) continue;
          final nIdx = ny * gridCols + nx;
          if (mask[nIdx] == 1 && visited[nIdx] == 0) {
            visited[nIdx] = 1;
            queue.add(nIdx);
          }
        }
      }

      if (area < minArea || area > maxArea) continue;
      final boxW = (maxX - minX + 1);
      final boxH = (maxY - minY + 1);
      final boxArea = boxW * boxH;
      final fillRatio = area / math.max(1, boxArea);
      if (fillRatio < 0.45) continue;

      final left = (minX / gridCols).clamp(0.0, 1.0);
      final top = (minY / gridRows).clamp(0.0, 1.0);
      final right = ((maxX + 1) / gridCols).clamp(0.0, 1.0);
      final bottom = ((maxY + 1) / gridRows).clamp(0.0, 1.0);

      regions.add(
        DetectedPhotoRegion(
          normalizedRect: Rect.fromLTRB(left, top, right, bottom),
          normalizedCorners: [
            Offset(left, top),
            Offset(right, top),
            Offset(right, bottom),
            Offset(left, bottom),
          ],
        ),
      );
    }

    return regions;
  }
}
