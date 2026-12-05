import 'package:material_ui/material_ui.dart';

import '../../application/live_photo_detector.dart';
import '../../domain/tilt_glare_calculator.dart';

class GlarePreventionOverlay extends StatelessWidget {
  final LiveScannerState scannerState;

  const GlarePreventionOverlay({super.key, required this.scannerState});

  Color _zoneColor(TiltZone zone) {
    return switch (zone) {
      TiltZone.tooFlat => const Color(0xFFF59E0B), // Amber/Orange
      TiltZone.approachingIdeal => const Color(0xFF38BDF8), // Sky blue
      TiltZone.ideal => const Color(0xFF22C55E), // Green
      TiltZone.tooSteep => const Color(0xFFEF4444), // Red
    };
  }

  IconData _zoneIcon(TiltZone zone) {
    return switch (zone) {
      TiltZone.tooFlat => Icons.screen_rotation_alt,
      TiltZone.approachingIdeal => Icons.tune,
      TiltZone.ideal => Icons.check_circle_outline,
      TiltZone.tooSteep => Icons.warning_amber_rounded,
    };
  }

  @override
  Widget build(BuildContext context) {
    final tilt = scannerState.tilt;
    final glare = scannerState.glare;
    final zoneColor = _zoneColor(tilt.zone);
    final detectedCount = scannerState.detectedPhotos.length;

    return IgnorePointer(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                _OverlayPill(
                  color: zoneColor.withValues(alpha: 0.92),
                  icon: _zoneIcon(tilt.zone),
                  text: '${tilt.tiltDegrees.toStringAsFixed(0)}° Eğim',
                ),
                AnimatedSwitcher(
                  duration: const Duration(milliseconds: 220),
                  child: _OverlayPill(
                    key: ValueKey<int>(detectedCount),
                    color: Colors.black.withValues(alpha: 0.72),
                    icon: Icons.photo_library_outlined,
                    text: '$detectedCount fotoğraf algılandı',
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Center(
              child: SizedBox(
                width: 240,
                height: 54,
                child: CustomPaint(
                  painter: _SpiritLevelPainter(
                    tiltDegrees: tilt.tiltDegrees,
                    pitchDegrees: tilt.pitchDegrees,
                    rollDegrees: tilt.rollDegrees,
                    zoneColor: zoneColor,
                    isIdeal: tilt.isIdeal,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 10),
            Center(
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                decoration: BoxDecoration(
                  color: zoneColor.withValues(alpha: 0.88),
                  borderRadius: BorderRadius.circular(24),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.3),
                      blurRadius: 8,
                      offset: const Offset(0, 2),
                    ),
                  ],
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(_zoneIcon(tilt.zone), color: Colors.white, size: 17),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        tilt.message,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w600,
                          fontSize: 12.5,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (glare.hasGlare && glare.warningMessage != null) ...[
              const SizedBox(height: 8),
              Center(
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                  decoration: BoxDecoration(
                    color: const Color(0xFFDC2626).withValues(alpha: 0.92),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.flare, color: Colors.white, size: 16),
                      const SizedBox(width: 6),
                      Text(
                        '${glare.warningMessage!} (%${(glare.brightPixelRatio * 100).toStringAsFixed(0)})',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _OverlayPill extends StatelessWidget {
  final Color color;
  final IconData icon;
  final String text;

  const _OverlayPill({
    super.key,
    required this.color,
    required this.icon,
    required this.text,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: Colors.white.withValues(alpha: 0.25)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, color: Colors.white, size: 15),
          const SizedBox(width: 6),
          Text(
            text,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

class _SpiritLevelPainter extends CustomPainter {
  final double tiltDegrees;
  final double pitchDegrees;
  final double rollDegrees;
  final Color zoneColor;
  final bool isIdeal;

  _SpiritLevelPainter({
    required this.tiltDegrees,
    required this.pitchDegrees,
    required this.rollDegrees,
    required this.zoneColor,
    required this.isIdeal,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final trackRect = RRect.fromRectAndRadius(
      Rect.fromLTWH(8, size.height * 0.28, size.width - 16, 22),
      const Radius.circular(11),
    );

    // Outer glass tube background
    canvas.drawRRect(
      trackRect,
      Paint()..color = Colors.black.withValues(alpha: 0.58),
    );

    // Ideal 15°-32° target window mapped over 0°..50° scale
    const maxScaleDeg = 50.0;
    final usableWidth = size.width - 28;
    final idealStartX = 14 + (15.0 / maxScaleDeg) * usableWidth;
    final idealEndX = 14 + (32.0 / maxScaleDeg) * usableWidth;

    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTRB(idealStartX, size.height * 0.28 + 3, idealEndX,
            size.height * 0.28 + 19),
        const Radius.circular(8),
      ),
      Paint()..color = const Color(0xFF22C55E).withValues(alpha: 0.35),
    );

    // Target tick marks for 15° and 32°
    final tickPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.7)
      ..strokeWidth = 1.5;
    canvas.drawLine(
      Offset(idealStartX, size.height * 0.24),
      Offset(idealStartX, size.height * 0.28 + 24),
      tickPaint,
    );
    canvas.drawLine(
      Offset(idealEndX, size.height * 0.24),
      Offset(idealEndX, size.height * 0.28 + 24),
      tickPaint,
    );

    // Outer stroke
    canvas.drawRRect(
      trackRect,
      Paint()
        ..color = Colors.white.withValues(alpha: 0.5)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4,
    );

    // Spirit bubble representing current tilt angle
    final norm = (tiltDegrees / maxScaleDeg).clamp(0.0, 1.0);
    final bubbleX = 14 + norm * usableWidth;
    final bubbleY = size.height * 0.28 + 11;

    canvas.drawCircle(
      Offset(bubbleX, bubbleY),
      9.5,
      Paint()..color = zoneColor,
    );
    canvas.drawCircle(
      Offset(bubbleX, bubbleY),
      9.5,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = isIdeal ? 2.4 : 1.5,
    );
  }

  @override
  bool shouldRepaint(covariant _SpiritLevelPainter oldDelegate) =>
      oldDelegate.tiltDegrees != tiltDegrees ||
      oldDelegate.zoneColor != zoneColor ||
      oldDelegate.isIdeal != isIdeal;
}
