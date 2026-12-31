import 'package:flutter/material.dart';

double _smooth(double value) {
  final t = value.clamp(0.0, 1.0);
  return t * t * (3 - 2 * t);
}

/// The composer's single animated action row (design `gen.py` `dict_row`).
///
/// One fixed 48 pt row holds both modes: the typing chips stay mounted and
/// only fade, sink and scale while the meter grows in the same middle box.
/// A press during the change reverses from the current position; reduced
/// motion changes instantly; the controller runs only while changing.
/// Tap, focus and semantics follow the same fade that is painted: a chip
/// layer at or above [chipsUsableOpacity] is usable, below it is not.
class ComposerModeRow extends StatefulWidget {
  const ComposerModeRow({
    super.key,
    required this.dictating,
    required this.chips,
    required this.leadingBuilder,
    required this.meterBuilder,
    required this.sendBuilder,
    this.micBuilder,
  });

  /// Design row height; the same in every state and through every frame.
  static const double height = 48;

  /// Design change duration (about 350 ms, smoothstep applied to progress).
  static const Duration duration = Duration(milliseconds: 350);

  /// The one availability threshold for the typing chips: at or above this
  /// painted opacity they take taps, focus and semantics; below it they do
  /// not. Painting (the fade) and interaction read the same values.
  static const double chipsUsableOpacity = 0.5;

  /// Target mode: true while a dictation session is active.
  final bool dictating;

  /// Typing-mode controls, mounted in both modes.
  final Widget chips;

  final Widget Function(BuildContext context, double progress) leadingBuilder;
  final Widget Function(BuildContext context, double progress) meterBuilder;
  final Widget Function(BuildContext context, bool recordingLook) sendBuilder;
  final Widget Function(BuildContext context, bool recordingLook)? micBuilder;

  @override
  State<ComposerModeRow> createState() => _ComposerModeRowState();
}

class _ComposerModeRowState extends State<ComposerModeRow> with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final AnimationController _controller;
  bool _recordingLook = false;
  bool _mediaDisableAnimations = false;
  bool _syncing = false;

  double _progress() => _smooth(_controller.value);

  bool get _reduceMotion =>
      _mediaDisableAnimations || WidgetsBinding.instance.platformDispatcher.accessibilityFeatures.reduceMotion;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _controller = AnimationController(
      vsync: this,
      duration: ComposerModeRow.duration,
      value: widget.dictating ? 1 : 0,
    )..addListener(_onTick);
    _recordingLook = _progress() > 0.5;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _mediaDisableAnimations = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (_reduceMotion) _snapToTarget();
  }

  @override
  void didUpdateWidget(covariant ComposerModeRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.dictating == widget.dictating) return;
    _syncTarget();
  }

  @override
  void didChangeAccessibilityFeatures() {
    if (!mounted || !_reduceMotion) return;
    _snapToTarget();
    final look = _progress() > 0.5;
    if (look != _recordingLook) setState(() => _recordingLook = look);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controller.removeListener(_onTick);
    _controller.dispose();
    super.dispose();
  }

  void _onTick() {
    if (_syncing) return;
    final look = _progress() > 0.5;
    if (look == _recordingLook) return;
    setState(() => _recordingLook = look);
  }

  void _snapToTarget() {
    _syncing = true;
    _controller.stop();
    _controller.value = widget.dictating ? 1 : 0;
    _syncing = false;
    _recordingLook = _progress() > 0.5;
  }

  void _syncTarget() {
    final target = widget.dictating ? 1.0 : 0.0;
    if (_reduceMotion) {
      _snapToTarget();
      return;
    }
    final distance = (target - _controller.value).abs();
    if (distance == 0) {
      // Already at the new target (a press reversed before the first tick):
      // stop the previous run toward the opposite endpoint, or it would
      // finish the old change after the mode already came back.
      _controller.stop();
      _recordingLook = _progress() > 0.5;
      return;
    }
    _controller.animateTo(
      target,
      duration: Duration(
        microseconds: (ComposerModeRow.duration.inMicroseconds * distance).round(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final chips = AnimatedBuilder(
      animation: _controller,
      child: widget.chips,
      builder: (context, child) {
        final raw = _controller.value;
        final o = _smooth(raw);
        final fade = 1 - _smooth(raw * 2);
        final unavailable = fade < ComposerModeRow.chipsUsableOpacity;
        return IgnorePointer(
          ignoring: unavailable,
          child: ExcludeFocus(
            excluding: unavailable,
            child: ExcludeSemantics(
              excluding: unavailable,
              child: Opacity(
                opacity: fade,
                child: Transform.translate(
                  offset: Offset(0, 6 * o),
                  child: Transform.scale(
                    scale: 1 - 0.06 * o,
                    child: ClipRect(child: child),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
    final meter = AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        final progress = _progress();
        if (!widget.dictating && progress <= 0) return const SizedBox.shrink();
        return ExcludeSemantics(
          child: IgnorePointer(child: widget.meterBuilder(context, progress)),
        );
      },
    );
    final leading = AnimatedBuilder(
      animation: _controller,
      builder: (context, _) => widget.leadingBuilder(context, _progress()),
    );
    final micBuilder = widget.micBuilder;
    return SizedBox(
      height: ComposerModeRow.height,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            leading,
            const SizedBox(width: 5),
            Expanded(
              child: SizedBox(
                height: 36,
                child: Stack(
                  children: [
                    Positioned.fill(child: chips),
                    Positioned.fill(child: meter),
                  ],
                ),
              ),
            ),
            if (micBuilder != null) ...[
              const SizedBox(width: 5),
              Builder(builder: (context) => micBuilder(context, _recordingLook)),
            ],
            const SizedBox(width: 5),
            Builder(builder: (context) => widget.sendBuilder(context, _recordingLook)),
          ],
        ),
      ),
    );
  }
}
