import 'package:material_ui/material_ui.dart';

class BeforeAfterSlider extends StatefulWidget {
  final Widget before;
  final Widget after;
  final String beforeLabel;
  final String afterLabel;

  const BeforeAfterSlider({
    super.key,
    required this.before,
    required this.after,
    this.beforeLabel = 'Orijinal',
    this.afterLabel = 'Restore Edilmiş',
  });

  @override
  State<BeforeAfterSlider> createState() => _BeforeAfterSliderState();
}

class _BeforeAfterSliderState extends State<BeforeAfterSlider> {
  double _splitRatio = 0.5;

  void _updateSplit(Offset localPosition, double totalWidth) {
    if (totalWidth <= 0) return;
    setState(() {
      _splitRatio = (localPosition.dx / totalWidth).clamp(0.02, 0.98);
    });
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final dividerX = width * _splitRatio;

        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onHorizontalDragStart: (details) =>
              _updateSplit(details.localPosition, width),
          onHorizontalDragUpdate: (details) =>
              _updateSplit(details.localPosition, width),
          onTapDown: (details) => _updateSplit(details.localPosition, width),
          child: Stack(
            fit: StackFit.expand,
            children: [
              // Left/base layer: Processed (After) full frame, or Before clipped on left
              Positioned.fill(child: widget.after),
              Positioned.fill(
                child: ClipRect(
                  clipper: _SplitRectClipper(splitRatio: _splitRatio),
                  child: widget.before,
                ),
              ),
              Positioned(
                top: 12,
                left: 12,
                child: _BadgePill(text: widget.beforeLabel),
              ),
              Positioned(
                top: 12,
                right: 12,
                child: _BadgePill(
                  text: widget.afterLabel,
                  backgroundColor: colorScheme.primary.withValues(alpha: 0.85),
                ),
              ),
              Positioned(
                left: dividerX - 1.5,
                top: 0,
                bottom: 0,
                child: Container(
                  width: 3,
                  color: Colors.white.withValues(alpha: 0.92),
                ),
              ),
              Positioned(
                left:
                    (dividerX - 20).clamp(0.0, (width - 40).clamp(0.0, width)),
                top: (constraints.maxHeight / 2) - 20,
                child: Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: colorScheme.primary,
                    shape: BoxShape.circle,
                    border: Border.all(color: Colors.white, width: 2.5),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.35),
                        blurRadius: 8,
                        offset: const Offset(0, 2),
                      ),
                    ],
                  ),
                  child: const Icon(Icons.compare_arrows,
                      color: Colors.white, size: 20),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _SplitRectClipper extends CustomClipper<Rect> {
  final double splitRatio;

  _SplitRectClipper({required this.splitRatio});

  @override
  Rect getClip(Size size) {
    return Rect.fromLTWH(0, 0, size.width * splitRatio, size.height);
  }

  @override
  bool shouldReclip(covariant _SplitRectClipper oldClipper) =>
      oldClipper.splitRatio != splitRatio;
}

class _BadgePill extends StatelessWidget {
  final String text;
  final Color? backgroundColor;

  const _BadgePill({required this.text, this.backgroundColor});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: backgroundColor ?? Colors.black.withValues(alpha: 0.65),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        text,
        style: const TextStyle(
          color: Colors.white,
          fontSize: 11,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}
