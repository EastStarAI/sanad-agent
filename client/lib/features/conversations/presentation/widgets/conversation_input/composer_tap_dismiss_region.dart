import 'dart:async';

import 'package:flutter/gestures.dart' show kLongPressTimeout, kTouchSlop;
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Classifies a deliberate tap on the conversation body outside the composer.
///
/// A raw [Listener] avoids joining the gesture arena, so scrolling, selection,
/// links, and child controls keep their own Flutter behavior. Only a
/// single-pointer release whose maximum displacement never exceeded
/// [kTouchSlop], and whose hold stayed shorter than [kLongPressTimeout],
/// dismisses focus.
///
/// A [TapRegion] wraps the [Listener] so VoiceOver and TalkBack tap dismissal
/// still works. Physical pointer-down reaches the inner listener first, which
/// lets the semantics callback distinguish a synthetic action from a real
/// gesture. Hit testing ignores the built-in [EditableText] tap group so the
/// inline message editor and its [TextFieldTapRegion] controls stay inside.
class ComposerTapDismissRegion extends StatefulWidget {
  const ComposerTapDismissRegion({
    super.key,
    required this.child,
    this.onDismiss,
  });

  final Widget child;
  final VoidCallback? onDismiss;

  @override
  State<ComposerTapDismissRegion> createState() => _ComposerTapDismissRegionState();
}

class _ComposerTapDismissRegionState extends State<ComposerTapDismissRegion> {
  int? _activePointer;
  Offset? _downPosition;
  double _maxDisplacement = 0;
  bool _multiPointer = false;
  bool _held = false;
  Timer? _holdTimer;

  bool _hitsEditableText(PointerDownEvent event) {
    final result = BoxHitTestResult();
    RendererBinding.instance.hitTestInView(result, event.position, event.viewId);
    return result.path.any((entry) {
      final target = entry.target;
      return target is RenderTapRegion && target.groupId == EditableText;
    });
  }

  void _handlePointerDown(PointerDownEvent event) {
    if (_activePointer != null) {
      _multiPointer = true;
      _holdTimer?.cancel();
      _holdTimer = null;
      return;
    }
    if (_hitsEditableText(event)) return;
    _activePointer = event.pointer;
    _downPosition = event.position;
    _maxDisplacement = 0;
    _multiPointer = false;
    _held = false;
    _holdTimer?.cancel();
    _holdTimer = Timer(kLongPressTimeout, () {
      if (_activePointer == null || _multiPointer) return;
      _held = true;
    });
  }

  void _handlePointerMove(PointerMoveEvent event) {
    if (event.pointer != _activePointer || _multiPointer) return;
    final down = _downPosition;
    if (down == null) return;
    final displacement = (event.position - down).distance;
    if (displacement > _maxDisplacement) {
      _maxDisplacement = displacement;
      if (_maxDisplacement > kTouchSlop) {
        _holdTimer?.cancel();
        _holdTimer = null;
      }
    }
  }

  void _handlePointerUp(PointerUpEvent event) {
    if (event.pointer != _activePointer) return;
    final down = _downPosition;
    final release = down == null ? double.infinity : (event.position - down).distance;
    final maxDisplacement = release > _maxDisplacement ? release : _maxDisplacement;
    final isDeliberateTap = !_multiPointer && !_held && maxDisplacement <= kTouchSlop;
    _reset();
    if (isDeliberateTap) _dismiss();
  }

  void _handlePointerCancel(PointerCancelEvent event) {
    if (event.pointer == _activePointer) _reset();
  }

  void _handleSemanticsTapInside(PointerDownEvent event) {
    // Physical pointer-down reaches the inner Listener first, so an active
    // pointer means a real gesture owns this event. Semantics actions arrive
    // without one and only call onTapInside (never onTapUpInside).
    if (_activePointer != null || _hitsEditableText(event)) return;
    _dismiss();
  }

  void _dismiss() {
    final onDismiss = widget.onDismiss;
    if (onDismiss != null) {
      onDismiss();
      return;
    }
    FocusManager.instance.primaryFocus?.unfocus();
  }

  void _reset() {
    _holdTimer?.cancel();
    _holdTimer = null;
    _activePointer = null;
    _downPosition = null;
    _maxDisplacement = 0;
    _multiPointer = false;
    _held = false;
  }

  @override
  void dispose() {
    _reset();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // TapRegion stays outside Listener: hit-test dispatch reaches the inner
    // Listener first, letting the physical pointer guard win for real touches.
    return TapRegion(
      onTapInside: _handleSemanticsTapInside,
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: _handlePointerDown,
        onPointerMove: _handlePointerMove,
        onPointerUp: _handlePointerUp,
        onPointerCancel: _handlePointerCancel,
        child: widget.child,
      ),
    );
  }
}
