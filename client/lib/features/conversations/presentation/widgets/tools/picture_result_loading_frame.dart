import 'package:flutter/material.dart';
import 'package:sanad_client/core/presentation/widgets/app_progress_indicator.dart';

const double generatedPictureRadius = 12;

/// The waiting frame of one generated picture: a faint border with a moving
/// light and the app's loading ring, so the picture lands without a jump.
class GeneratedPictureLoadingFrame extends StatefulWidget {
  const GeneratedPictureLoadingFrame({super.key, this.animated = true});

  /// False for a shown picture: the same plain frame, without the sweep.
  final bool animated;

  @override
  State<GeneratedPictureLoadingFrame> createState() =>
      _GeneratedPictureLoadingFrameState();
}

class _GeneratedPictureLoadingFrameState extends State<GeneratedPictureLoadingFrame>
    with SingleTickerProviderStateMixin {
  late final AnimationController _sweep = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1400),
  )..repeat();

  @override
  void dispose() {
    _sweep.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final radius = BorderRadius.circular(generatedPictureRadius);
    return Container(
      decoration: BoxDecoration(
        borderRadius: radius,
        border: Border.all(color: colors.outline.withValues(alpha: 0.20)),
      ),
      child: ClipRRect(
        borderRadius: radius,
        child: LayoutBuilder(
          builder: (context, constraints) => Stack(
            fit: StackFit.expand,
            children: [
              if (widget.animated)
              AnimatedBuilder(
                animation: _sweep,
                builder: (context, child) => Transform.translate(
                  offset: Offset((_sweep.value * 2 - 1) * constraints.maxWidth, 0),
                  child: child,
                ),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      colors: [
                        colors.onSurface.withValues(alpha: 0),
                        colors.onSurface.withValues(alpha: 0.06),
                        colors.onSurface.withValues(alpha: 0),
                      ],
                    ),
                  ),
                ),
              ),
              const Center(
                child: SizedBox(
                  width: 18,
                  height: 18,
                  child: AppProgressIndicator(strokeWidth: 2.5),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
