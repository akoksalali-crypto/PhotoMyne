import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:photomyne_app/features/scanner/domain/tilt_glare_calculator.dart';

void main() {
  group('TiltGlareCalculator - Tilt Angle Math & Thresholds', () {
    test('flat parallel device yields 0 degrees and tooFlat warning', () {
      final eval = TiltGlareCalculator.evaluateFromAccelerometer(0.0, 0.0, 9.81);
      expect(eval.pitchDegrees, closeTo(0.0, 0.1));
      expect(eval.rollDegrees, closeTo(0.0, 0.1));
      expect(eval.tiltDegrees, closeTo(0.0, 0.1));
      expect(eval.zone, TiltZone.tooFlat);
      expect(eval.isIdeal, isFalse);
      expect(eval.message, contains('hafifçe eğin'));
    });

    test('22 degree tilt yields ideal anti-glare zone', () {
      const targetDeg = 22.0;
      const rad = targetDeg * math.pi / 180.0;
      final x = 9.81 * math.sin(rad);
      final z = 9.81 * math.cos(rad);

      final eval = TiltGlareCalculator.evaluateFromAccelerometer(x, 0.0, z);
      expect(eval.pitchDegrees, closeTo(targetDeg, 0.2));
      expect(eval.tiltDegrees, closeTo(targetDeg, 0.2));
      expect(eval.zone, TiltZone.ideal);
      expect(eval.isIdeal, isTrue);
      expect(eval.message, contains('Harika açı'));
    });

    test('48 degree steep tilt yields tooSteep perspective warning', () {
      const targetDeg = 48.0;
      const rad = targetDeg * math.pi / 180.0;
      final y = 9.81 * math.sin(rad);
      final z = 9.81 * math.cos(rad);

      final eval = TiltGlareCalculator.evaluateFromAccelerometer(0.0, y, z);
      expect(eval.rollDegrees, closeTo(targetDeg, 0.2));
      expect(eval.tiltDegrees, closeTo(targetDeg, 0.2));
      expect(eval.zone, TiltZone.tooSteep);
      expect(eval.isIdeal, isFalse);
      expect(eval.message, contains('Perspektif bozulmasını'));
    });

    test('LowPassTiltFilter smooths sudden spikes', () {
      final filter = LowPassTiltFilter(alpha: 0.2);
      final first = filter.update(0.0, 0.0, 9.81);
      expect(first.z, closeTo(9.81, 0.01));

      final spiked = filter.update(8.0, 0.0, 9.81);
      expect(spiked.x, closeTo(1.6, 0.01));
    });
  });

  group('TiltGlareCalculator - Center Glare & Live Photo Detection', () {
    test('detectCenterGlareFromLuma flags glare when >8% center pixels exceed 245', () {
      const width = 100;
      const height = 100;
      final buffer = Uint8List.fromList(List<int>.filled(width * height, 110));

      // Paint a bright specular highlight covering >12% of the center ROI (50x50 = 2500 px)
      for (int y = 40; y < 56; y++) {
        for (int x = 40; x < 65; x++) {
          buffer[y * width + x] = 252;
        }
      }

      final glare = TiltGlareCalculator.detectCenterGlareFromLuma(buffer, width, height);
      expect(glare.hasGlare, isTrue);
      expect(glare.brightPixelRatio, greaterThan(0.08));
      expect(glare.warningMessage, contains('Işık yansıması'));
    });

    test('detectCenterGlareFromLuma ignores non-glare normal scene', () {
      const width = 100;
      const height = 100;
      final buffer = Uint8List.fromList(List<int>.filled(width * height, 140));

      // Tiny 2x2 highlight (< 1% of center ROI)
      for (int y = 48; y < 50; y++) {
        for (int x = 48; x < 50; x++) {
          buffer[y * width + x] = 250;
        }
      }

      final glare = TiltGlareCalculator.detectCenterGlareFromLuma(buffer, width, height);
      expect(glare.hasGlare, isFalse);
      expect(glare.brightPixelRatio, lessThan(0.08));
      expect(glare.warningMessage, isNull);
    });

    test('detectPhotosFromLumaGrid detects two separated rectangular photo regions', () {
      const width = 128;
      const height = 96;
      // Bright paper album page background
      final buffer = Uint8List.fromList(List<int>.filled(width * height, 235));

      // Photo 1 on left
      for (int y = 16; y < 48; y++) {
        for (int x = 12; x < 52; x++) {
          buffer[y * width + x] = 85;
        }
      }

      // Photo 2 on right
      for (int y = 20; y < 74; y++) {
        for (int x = 72; x < 114; x++) {
          buffer[y * width + x] = 105;
        }
      }

      final regions = TiltGlareCalculator.detectPhotosFromLumaGrid(buffer, width, height);
      expect(regions.length, 2);
    });
  });
}
