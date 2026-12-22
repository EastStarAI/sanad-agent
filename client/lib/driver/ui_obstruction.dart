import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:sanad_client/driver/ui_bounds.dart';
import 'package:sanad_client/driver/ui_inspection_state.dart';

/// Deepest render-object ancestor chain walked when matching a hit to a target.
const int maxHitTestAncestorDepth = 256;

/// Most elements probed when naming the widget that covers a tap target.
const int maxObstructionProbeElements = 4000;

bool _renderSubtreeContains(RenderObject? candidate, RenderObject root) {
  var node = candidate;
  for (var depth = 0; node != null && depth <= maxHitTestAncestorDepth; depth++) {
    if (identical(node, root)) return true;
    node = node.parent;
  }
  return false;
}

RenderObject? _firstHitRenderObject(HitTestResult hitPath) {
  for (final entry in hitPath.path) {
    if (entry.target is RenderObject) return entry.target as RenderObject;
  }
  return null;
}

/// Hit-tests [position] inside the view that owns [element].
HitTestResult? hitTestElementAt(Element element, Offset position) {
  final view = View.maybeOf(element);
  if (view == null) return null;
  final result = HitTestResult();
  RendererBinding.instance.hitTestInView(result, position, view.viewId);
  return result;
}

/// Whether the first receiving hit-test entry belongs to [root]'s subtree.
bool hitPathIncludesRenderSubtree(HitTestResult hitPath, RenderObject? root) {
  final first = _firstHitRenderObject(hitPath);
  return root != null && first != null && _renderSubtreeContains(first, root);
}

/// The first render object that receives the pointer instead of [root].
RenderObject? topmostHitObstruction(HitTestResult hitPath, RenderObject? root) {
  if (root == null) return null;
  final first = _firstHitRenderObject(hitPath);
  return (first == null || _renderSubtreeContains(first, root)) ? null : first;
}

/// Bounded element lookup by the render object it owns.
typedef RenderObjectElementProbe = ({Element? element, bool truncated});

/// Finds the element owning [renderObject], visiting topmost painted children first.
RenderObjectElementProbe probeElementForRenderObject(
  Element root,
  RenderObject renderObject, {
  int maxVisited = maxObstructionProbeElements,
}) {
  Element? found;
  var visited = 0;
  void visit(Element element) {
    if (found != null || visited >= maxVisited) return;
    visited++;
    if (element is RenderObjectElement &&
        identical(element.renderObject, renderObject)) {
      found = element;
      return;
    }
    final children = <Element>[];
    element.visitChildren(children.add);
    for (var i = children.length - 1; i >= 0; i--) {
      visit(children[i]);
    }
  }

  visit(root);
  return (element: found, truncated: found == null && visited >= maxVisited);
}

/// Nearest key carried by [element] or one of its ancestors.
String? nearestKeyedLabel(Element element) {
  String? labelOf(Widget w) {
    final key = w.key;
    if (key == null) return null;
    final value = key is ValueKey ? key.value.toString() : key.toString();
    return value.isEmpty ? null : value;
  }

  final own = labelOf(element.widget);
  if (own != null) return own;
  String? found;
  element.visitAncestorElements((ancestor) {
    found = labelOf(ancestor.widget);
    return found == null;
  });
  return found;
}

bool _isGestureWrapper(RenderObject node) =>
    node is RenderPointerListener ||
    node is RenderSemanticsGestureHandler ||
    node is RenderMouseRegion ||
    node is RenderSemanticsAnnotations;

bool _inEllipse(Rect rect, Offset local) {
  if (rect.isEmpty) return false;
  final dx = (local.dx - rect.center.dx) / (rect.width / 2);
  final dy = (local.dy - rect.center.dy) / (rect.height / 2);
  return dx * dx + dy * dy <= 1.0;
}

bool _insideClip(RenderObject node, Offset position) {
  if (node is! RenderBox || !node.hasSize) return true;
  final local = node.globalToLocal(position);
  final bounds = Offset.zero & node.size;
  return switch (node) {
    RenderClipRect(:final clipBehavior, :final clipper)
        when clipBehavior != Clip.none =>
      (clipper?.getClip(node.size) ?? bounds).contains(local),
    RenderClipRRect(
      :final clipBehavior,
      :final clipper,
      :final borderRadius,
      :final textDirection,
    )
        when clipBehavior != Clip.none =>
      (clipper?.getClip(node.size) ??
              borderRadius
                  .resolve(textDirection ?? TextDirection.ltr)
                  .toRRect(bounds))
          .contains(local),
    RenderClipOval(:final clipBehavior, :final clipper)
        when clipBehavior != Clip.none =>
      _inEllipse(clipper?.getClip(node.size) ?? bounds, local),
    RenderClipPath(:final clipBehavior, :final clipper)
        when clipBehavior != Clip.none =>
      clipper?.getClip(node.size).contains(local) ?? bounds.contains(local),
    RenderAbstractViewport() => bounds.contains(local),
    _ => true,
  };
}

bool _isBlockedByAncestor(RenderObject target, Offset position) {
  RenderObject? node = target;
  for (var depth = 0; node != null && depth <= maxHitTestAncestorDepth; depth++) {
    if ((node is RenderAbsorbPointer && node.absorbing) ||
        (node is RenderIgnorePointer && node.ignoring) ||
        (node is RenderOffstage && node.offstage) ||
        !_insideClip(node, position)) {
      return true;
    }
    node = node.parent;
  }
  return false;
}

const Set<String> _pageExactNames = {
  'Dialog',
  'AlertDialog',
  'SimpleDialog',
  'BottomSheet',
  'ModalBarrier',
  'PopupMenu',
};

bool _isPageLike(String name) =>
    _pageExactNames.contains(name) ||
    name.endsWith('Screen') ||
    name.endsWith('Page') ||
    name.endsWith('Dialog') ||
    name.endsWith('Sheet') ||
    name.endsWith('Overlay') ||
    name.endsWith('Drawer');

String? _coveringPageName(Element blocker, Element target) {
  final targetAncestors = <Element>{};
  target.visitAncestorElements((ancestor) {
    targetAncestors.add(ancestor);
    return true;
  });
  final ownType = blocker.widget.runtimeType.toString();
  if (!targetAncestors.contains(blocker) && _isPageLike(ownType)) return ownType;
  String? found;
  blocker.visitAncestorElements((ancestor) {
    if (targetAncestors.contains(ancestor)) return false;
    final name = ancestor.widget.runtimeType.toString();
    if (!_isPageLike(name)) return true;
    found = name;
    return false;
  });
  return found;
}

/// Describes why [target] cannot receive a tap at [position], or null when ready.
Map<String, dynamic>? describeObstruction(Element target, Offset position) {
  final renderObject = target.renderObject;
  if (renderObject == null) return null;

  final resolvedAt = {'x': position.dx.round(), 'y': position.dy.round()};
  final targetBounds = globalBoundsOf(renderObject);

  if (inspectableElementEnabled(target) == false) {
    return {
      'obscured': true,
      'reason': 'disabled',
      'resolved_at': resolvedAt,
      if (targetBounds != null) 'target_bounds': targetBounds,
      'blocker': {'type': 'disabled'},
    };
  }

  final hitPath = hitTestElementAt(target, position);
  if (hitPath == null) return null;

  final blocker = _firstHitRenderObject(hitPath);
  final ownsPointer =
      blocker != null &&
      (_renderSubtreeContains(blocker, renderObject) ||
          (_isGestureWrapper(blocker) &&
              blocker.parent != null &&
              _renderSubtreeContains(renderObject, blocker)));
  if (ownsPointer && !_isBlockedByAncestor(renderObject, position)) {
    return null;
  }

  final root = WidgetsBinding.instance.rootElement;
  final probe = blocker == null || root == null
      ? (element: null, truncated: false)
      : probeElementForRenderObject(root, blocker);
  final blockerElement = probe.element;
  final blockerKey = blockerElement == null ? null : nearestKeyedLabel(blockerElement);
  final blockerPage =
      blockerElement == null ? null : _coveringPageName(blockerElement, target);

  return {
    'obscured': true,
    'resolved_at': resolvedAt,
    if (targetBounds != null) 'target_bounds': targetBounds,
    if (blocker != null)
      'blocker': {
        'type':
            blockerElement?.widget.runtimeType.toString() ??
            blocker.runtimeType.toString(),
        if (globalBoundsOf(blocker) case final blockerBounds?)
          'bounds': blockerBounds,
      },
    if (blockerKey != null) 'blocker_key': blockerKey,
    if (blockerPage != null) 'blocker_page': blockerPage,
    if (probe.truncated) 'blocker_probe_truncated': true,
  };
}
