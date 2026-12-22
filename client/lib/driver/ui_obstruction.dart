import 'package:flutter/gestures.dart' show HitTestResult;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart'
    show
        RenderAbsorbPointer,
        RenderAbstractViewport,
        RenderClipOval,
        RenderClipPath,
        RenderClipRRect,
        RenderClipRect,
        RenderIgnorePointer,
        RenderMouseRegion,
        RenderOffstage,
        RenderPointerListener,
        RenderSemanticsAnnotations,
        RenderSemanticsGestureHandler,
        RendererBinding;
import 'package:sanad_client/driver/ui_bounds.dart';

/// Deepest render-object ancestor chain walked when matching a hit to a target.
const int maxHitTestAncestorDepth = 256;

/// Most elements probed when naming the widget that covers a tap target.
const int maxObstructionProbeElements = 4000;

/// Whether [candidate] is [root] or one of its render descendants.
bool _renderSubtreeContains(RenderObject? candidate, RenderObject root) {
  var node = candidate;
  for (var depth = 0; node != null && depth <= maxHitTestAncestorDepth; depth++) {
    if (identical(node, root)) return true;
    node = node.parent;
  }
  return false;
}

/// Hit-tests [position] inside the view that owns [element].
///
/// Returns null when the owning view cannot be resolved, so a caller can skip
/// the obstruction check instead of reporting a false obstruction for every
/// tap in an unusual embedding.
HitTestResult? hitTestElementAt(Element element, Offset position) {
  final view = View.maybeOf(element);
  if (view == null) return null;
  final result = HitTestResult();
  RendererBinding.instance.hitTestInView(result, position, view.viewId);
  return result;
}

/// Whether a hit-test path reaches [root] or something inside it.
bool hitPathIncludesRenderSubtree(HitTestResult hitPath, RenderObject? root) {
  if (root == null) return false;
  for (final entry in hitPath.path) {
    final target = entry.target;
    if (target is RenderObject && _renderSubtreeContains(target, root)) {
      return true;
    }
  }
  return false;
}

/// The render object that would receive a pointer event instead of the target.
///
/// Only meaningful when [hitPathIncludesRenderSubtree] is false: the first path
/// entry is then whatever is painted above the target at that point. Returns
/// null when the path already reaches the target or is empty.
RenderObject? topmostHitObstruction(
  HitTestResult hitPath,
  RenderObject? root,
) {
  if (root == null || hitPathIncludesRenderSubtree(hitPath, root)) {
    return null;
  }
  for (final entry in hitPath.path) {
    final target = entry.target;
    if (target is RenderObject) return target;
  }
  return null;
}

/// Bounded element lookup by the render object it owns.
typedef RenderObjectElementProbe = ({Element? element, bool truncated});

/// Finds the element whose own render object is [renderObject].
///
/// Reaching the probe bound without a match reports truncation, so a caller
/// never presents an unsearched tree as a widget without a blocker.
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
    element.visitChildren(visit);
  }

  visit(root);
  return (element: found, truncated: found == null && visited >= maxVisited);
}

/// Nearest key carried by [element] or one of its ancestors.
String? nearestKeyedLabel(Element element) {
  String? labelOf(Widget widget) {
    final key = widget.key;
    if (key == null) return null;
    final value = key is ValueKey ? key.value.toString() : key.toString();
    return value.isEmpty ? null : value;
  }

  final own = labelOf(element.widget);
  if (own != null) return own;

  String? found;
  element.visitAncestorElements((ancestor) {
    final label = labelOf(ancestor.widget);
    if (label == null) return true;
    found = label;
    return false;
  });
  return found;
}

/// True when [blocker] is a gesture/semantics/hover ancestor wrapping [target]
/// with no absorbing, ignoring, offstage, or clipping-out wrapper in between.
bool _ancestorOwnsTarget(
  RenderObject target,
  RenderObject blocker,
  Offset position,
) {
  if (blocker.parent == null) return false;
  if (blocker is! RenderPointerListener &&
      blocker is! RenderSemanticsGestureHandler &&
      blocker is! RenderMouseRegion &&
      blocker is! RenderSemanticsAnnotations) {
    return false;
  }
  RenderObject? node = target;
  for (var depth = 0; node != null && depth <= maxHitTestAncestorDepth; depth++) {
    if ((node is RenderAbsorbPointer && node.absorbing) ||
        (node is RenderIgnorePointer && node.ignoring) ||
        (node is RenderOffstage && node.offstage)) {
      return false;
    }
    if (node is RenderClipRect ||
        node is RenderClipRRect ||
        node is RenderClipOval ||
        node is RenderClipPath ||
        node is RenderAbstractViewport) {
      final bounds = globalBoundsOf(node);
      if (bounds != null) {
        final rect = Rect.fromLTWH(
          (bounds['x'] as num).toDouble(),
          (bounds['y'] as num).toDouble(),
          (bounds['width'] as num).toDouble(),
          (bounds['height'] as num).toDouble(),
        );
        if (!rect.contains(position)) return false;
      }
    }
    if (identical(node, blocker)) return true;
    node = node.parent;
  }
  return false;
}

/// Nearest page, dialog, or overlay widget covering [blocker] but not [target].
String? _coveringPageName(Element blocker, Element target) {
  final targetAncestors = <Element>{};
  target.visitAncestorElements((ancestor) {
    targetAncestors.add(ancestor);
    return true;
  });
  bool isPageLike(String name) =>
      name == 'Dialog' ||
      name == 'AlertDialog' ||
      name == 'SimpleDialog' ||
      name == 'BottomSheet' ||
      name == 'ModalBarrier' ||
      name == 'PopupMenu' ||
      name.endsWith('Screen') ||
      name.endsWith('Page') ||
      name.endsWith('Dialog') ||
      name.endsWith('Sheet') ||
      name.endsWith('Overlay') ||
      name.endsWith('Drawer');
  final ownType = blocker.widget.runtimeType.toString();
  if (!targetAncestors.contains(blocker) && isPageLike(ownType)) return ownType;
  String? found;
  blocker.visitAncestorElements((ancestor) {
    if (targetAncestors.contains(ancestor)) return false;
    final name = ancestor.widget.runtimeType.toString();
    if (isPageLike(name)) {
      found = name;
      return false;
    }
    return true;
  });
  return found;
}

/// Describes what covers [target] at [position].
///
/// Returns null when the hit test reaches the target itself or its own
/// enclosing gesture/semantics wrapper.
Map<String, dynamic>? describeObstruction(Element target, Offset position) {
  final renderObject = target.renderObject;
  if (renderObject == null) return null;

  final hitPath = hitTestElementAt(target, position);
  if (hitPath == null) return null;
  if (hitPathIncludesRenderSubtree(hitPath, renderObject)) return null;

  final blocker = topmostHitObstruction(hitPath, renderObject);
  if (blocker != null && _ancestorOwnsTarget(renderObject, blocker, position)) {
    return null;
  }
  final root = WidgetsBinding.instance.rootElement;
  final probe = blocker == null || root == null
      ? (element: null, truncated: false)
      : probeElementForRenderObject(root, blocker);
  final blockerElement = probe.element;
  final blockerKey = blockerElement == null
      ? null
      : nearestKeyedLabel(blockerElement);
  final blockerPage = blockerElement == null
      ? null
      : _coveringPageName(blockerElement, target);

  return {
    'obscured': true,
    'resolved_at': {
      'x': position.dx.round(),
      'y': position.dy.round(),
    },
    if (globalBoundsOf(renderObject) case final bounds?)
      'target_bounds': bounds,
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
