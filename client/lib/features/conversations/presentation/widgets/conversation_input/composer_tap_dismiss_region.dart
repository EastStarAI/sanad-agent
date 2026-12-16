import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:sanad_client/utils/app_platform.dart';

/// Classifies a deliberate tap on the conversation body outside the composer.
///
/// Mobile only: desktop and web render [child] unchanged, preserving their
/// existing pointer-down `onTapOutside` behavior. On mobile, a raw [Listener]
/// avoids joining the gesture arena, so scrolling, selection, links, and child
/// controls keep their own Flutter behavior. Only a primary-button release
/// whose maximum displacement stayed within the device hit slop, whose hold
/// stayed shorter than [kLongPressTimeout], and whose contact was the only
/// active pointer anywhere on screen dismisses focus.
///
/// Active contacts are tracked through a global pointer route so a second
/// finger on an inline editor, another region, or outside this widget
/// invalidates the candidate until every contact lifts. Accessibility dismissal
/// observes semantics tap actions directly (never long-press) and checks that
/// the asserted point really hits this region outside the [EditableText] tap
/// group, so child handlers keep their own semantics behavior.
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
  final GlobalKey _regionKey = GlobalKey();
  final Map<int, Offset> _globalPointers = <int, Offset>{};
  int? _activePointer;
  Offset? _downPosition;
  double _maxDisplacement = 0;
  double _slop = kTouchSlop;
  bool _multiPointer = false;
  bool _held = false;
  bool _routesRegistered = false;
  Timer? _holdTimer;

  bool _resultHitsEditableText(BoxHitTestResult result) {
    return result.path.any((entry) {
      final target = entry.target;
      return target is RenderTapRegion && target.groupId == EditableText;
    });
  }

  bool _hitsEditableText(PointerDownEvent event) {
    final result = BoxHitTestResult();
    RendererBinding.instance.hitTestInView(result, event.position, event.viewId);
    return _resultHitsEditableText(result);
  }

  bool _hasOtherActivePointers(int pointer) {
    return _globalPointers.keys.any((candidate) => candidate != pointer);
  }

  void _invalidate() {
    _holdTimer?.cancel();
    _holdTimer = null;
    _multiPointer = true;
  }

  void _handleGlobalPointerEvent(PointerEvent event) {
    if (event is PointerDownEvent) {
      _globalPointers[event.pointer] = event.position;
      if (_activePointer != null && event.pointer != _activePointer) {
        _invalidate();
      }
      return;
    }
    if (event is PointerMoveEvent) {
      if (_globalPointers.containsKey(event.pointer)) {
        _globalPointers[event.pointer] = event.position;
      }
      if (event.pointer == _activePointer && event.buttons != kPrimaryButton) {
        _invalidate();
      }
      return;
    }
    if (event is PointerUpEvent || event is PointerCancelEvent) {
      _globalPointers.remove(event.pointer);
      if (event is PointerCancelEvent && event.pointer == _activePointer) {
        _resetTapCandidate();
      }
    }
  }

  void _handlePointerDown(PointerDownEvent event) {
    if (event.buttons != kPrimaryButton) return;
    if (_activePointer != null) {
      _invalidate();
      return;
    }
    if (_hasOtherActivePointers(event.pointer)) return;
    if (_hitsEditableText(event)) return;
    _activePointer = event.pointer;
    _downPosition = event.position;
    _maxDisplacement = 0;
    _slop = computeHitSlop(event.kind, MediaQuery.maybeGestureSettingsOf(context));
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
    if (event.buttons != kPrimaryButton || _hasOtherActivePointers(event.pointer)) {
      _invalidate();
      return;
    }
    final down = _downPosition;
    if (down == null) return;
    final displacement = (event.position - down).distance;
    if (displacement > _maxDisplacement) {
      _maxDisplacement = displacement;
      if (_maxDisplacement > _slop) {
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
    final isDeliberateTap =
        !_multiPointer && !_held && maxDisplacement <= _slop && !_hasOtherActivePointers(event.pointer);
    _resetTapCandidate();
    if (isDeliberateTap) _dismiss();
  }

  void _handlePointerCancel(PointerCancelEvent event) {
    if (event.pointer == _activePointer) _resetTapCandidate();
  }

  void _handleSemanticsAction(ui.SemanticsActionEvent event) {
    if (!mounted || event.type != ui.SemanticsAction.tap) return;
    if (_globalPointers.isNotEmpty || _activePointer != null) return;
    final nodeRect = RendererBinding.instance.getRectOfSemanticsNodeInViewCoordinates(
      event.viewId,
      event.nodeId,
    );
    if (nodeRect == null) return;
    final result = BoxHitTestResult();
    RendererBinding.instance.hitTestInView(result, nodeRect.center, event.viewId);
    final regionTarget = _regionKey.currentContext?.findRenderObject();
    if (regionTarget == null || !result.path.any((entry) => entry.target == regionTarget)) return;
    if (_resultHitsEditableText(result)) return;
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

  void _resetTapCandidate() {
    _holdTimer?.cancel();
    _holdTimer = null;
    _activePointer = null;
    _downPosition = null;
    _maxDisplacement = 0;
    _multiPointer = false;
    _held = false;
  }

  @override
  void initState() {
    super.initState();
    if (!AppPlatform.isMobile) return;
    GestureBinding.instance.pointerRouter.addGlobalRoute(_handleGlobalPointerEvent);
    SemanticsBinding.instance.addSemanticsActionListener(_handleSemanticsAction);
    _routesRegistered = true;
  }

  @override
  void dispose() {
    _resetTapCandidate();
    _globalPointers.clear();
    if (_routesRegistered) {
      GestureBinding.instance.pointerRouter.removeGlobalRoute(_handleGlobalPointerEvent);
      SemanticsBinding.instance.removeSemanticsActionListener(_handleSemanticsAction);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!AppPlatform.isMobile) return widget.child;
    return Listener(
      key: _regionKey,
      behavior: HitTestBehavior.opaque,
      onPointerDown: _handlePointerDown,
      onPointerMove: _handlePointerMove,
      onPointerUp: _handlePointerUp,
      onPointerCancel: _handlePointerCancel,
      child: widget.child,
    );
  }
}
