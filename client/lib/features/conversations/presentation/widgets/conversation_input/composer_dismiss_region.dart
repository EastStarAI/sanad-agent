import 'dart:async';

import 'package:flutter/gestures.dart' show kLongPressTimeout, kTouchSlop;
import 'package:flutter/widgets.dart';

/// Binds the composer's focus owner to the dismissal surface outside it.
///
/// The conversation screen creates one handle and passes it to the composer
/// overlay; [ConversationInputPanel] binds its field node while mounted, so
/// the screen's [ComposerDismissRegion] dismisses through the node the
/// composer owns without knowing that node.
class ComposerDismissHandle {
  Object? _owner;
  VoidCallback? _dismiss;

  void bind(Object owner, VoidCallback dismiss) {
    assert(_owner == null || identical(_owner, owner));
    _owner = owner;
    _dismiss = dismiss;
  }

  void unbind(Object owner) {
    if (!identical(_owner, owner)) return;
    _owner = null;
    _dismiss = null;
  }

  void dismiss() => _dismiss?.call();
}

/// Classifies a pointer gesture on the conversation body outside the composer.
///
/// One rule serves every pointer kind, touch and mouse alike: a gesture is a
/// deliberate tap only when it is released without ever moving farther than
/// [kTouchSlop] from its pointer-down position, without being held past
/// [kLongPressTimeout]. The maximum displacement is tracked for the whole
/// gesture, so a drag that returns near its origin is still a drag, and a
/// second touch or a long-press selection cancels the candidate. The decision
/// is made on pointer-up; pointer-down only records the start.
///
/// This uses a raw [Listener] on purpose: it never joins the gesture arena,
/// so scrolling, long-press selection, selection drags, link taps, and control
/// taps keep working unchanged. The widget wraps only the conversation body;
/// the composer is a later sibling, so its controls never reach this listener
/// by construction.
class ComposerDismissRegion extends StatefulWidget {
  final VoidCallback onDismiss;
  final Widget? child;

  const ComposerDismissRegion({
    super.key,
    required this.onDismiss,
    this.child,
  });

  @override
  State<ComposerDismissRegion> createState() => _ComposerDismissRegionState();
}

class _ComposerDismissRegionState extends State<ComposerDismissRegion> {
  int? _activePointer;
  Offset? _downPosition;
  double _maxDisplacement = 0;
  bool _multiPointer = false;
  bool _held = false;
  Timer? _holdTimer;

  void _handlePointerDown(PointerDownEvent event) {
    if (_activePointer != null) {
      // A second touch means the gesture is not a single-pointer tap.
      _multiPointer = true;
      _holdTimer?.cancel();
      _holdTimer = null;
      return;
    }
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
    final releaseDisplacement = down == null ? double.infinity : (event.position - down).distance;
    final maxDisplacement = releaseDisplacement > _maxDisplacement ? releaseDisplacement : _maxDisplacement;
    final isDeliberateTap = !_multiPointer && !_held && maxDisplacement <= kTouchSlop;
    _reset();
    if (isDeliberateTap) {
      widget.onDismiss();
    }
  }

  void _handlePointerCancel(PointerCancelEvent event) {
    if (event.pointer != _activePointer) return;
    _reset();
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
    return Listener(
      // Translucent keeps the timeline fully interactive behind this pass
      // through surface: hit testing continues to the earlier Stack sibling,
      // while this listener still receives the pointer sequence.
      behavior: HitTestBehavior.translucent,
      onPointerDown: _handlePointerDown,
      onPointerMove: _handlePointerMove,
      onPointerUp: _handlePointerUp,
      onPointerCancel: _handlePointerCancel,
      child: widget.child,
    );
  }
}
