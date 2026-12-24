import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderAbstractViewport, ScrollDirection;
import 'package:sanad_client/driver/driver_widget_filters.dart';
import 'package:sanad_client/driver/key_press_extension.dart';
import 'package:sanad_client/driver/ui_bounds.dart';
import 'package:sanad_client/driver/ui_obstruction.dart';

export 'package:sanad_client/driver/ui_obstruction.dart';

/// Press duration that keeps a dispatched tap a tap, in milliseconds.
const int tapPressDelayMs = 60;

/// Longest hold a `hold_ms` request may ask for, in milliseconds.
///
/// The bound keeps one driver call from pinning the Client's event loop or
/// turning a mistyped duration into an unbounded press. The driver CLI rejects
/// the same range before it connects, so this is the authoritative check rather
/// than the only one.
const int maxTapHoldMs = 5000;

/// Dwell a synthetic hover stays over its target when the caller asks for none.
const int hoverDefaultMs = 2000;

/// Longest dwell a `hover` request may ask for, in milliseconds.
///
/// A hover is held by the caller, not by the Client, so the Client keeps an
/// automatic exit at this bound plus [hoverExitGraceMs]. A driver process that
/// dies between entering and exiting a hover can therefore never leave a menu
/// or affordance expanded in the running Client.
const int maxHoverMs = 5000;

/// Extra time the Client keeps a synthetic hover alive past the requested
/// dwell, so a caller still observing the tree is never exited from under it.
const int hoverExitGraceMs = 500;

/// A resolved `ms` request: the dwell in milliseconds and, when the request was
/// invalid, the message that rejects it.
typedef HoverRequest = ({int ms, String? error});

/// Resolves a `hover` dwell into a bounded duration.
HoverRequest parseHoverMs(String? raw, {int defaultMs = hoverDefaultMs}) {
  if (raw == null || raw.trim().isEmpty) {
    return (ms: defaultMs, error: null);
  }
  final parsed = int.tryParse(raw.trim());
  if (parsed == null) {
    return (
      ms: defaultMs,
      error: 'ms must be an integer number of milliseconds',
    );
  }
  if (parsed < 0 || parsed > maxHoverMs) {
    return (ms: defaultMs, error: 'ms must be between 0 and $maxHoverMs');
  }
  return (ms: parsed, error: null);
}

/// Automatic exits for synthetic hover pointers, keyed by pointer id.
final Map<int, Timer> _hoverExitTimers = <int, Timer>{};

/// Dispatches an in-app synthetic mouse hover at [position].
///
/// The events enter this process's own pointer pipeline — `GestureBinding` and
/// `MouseTracker` — exactly as a real cursor would; no operating-system input is
/// synthesized, injected, or requested. `MouseRegion.onEnter`, hover-driven
/// `Visibility`, and hover cursor changes therefore react without a human
/// pointer, a window focus change, or an accessibility grant.
void dispatchSyntheticHoverEnter(int pointer, Offset position) {
  GestureBinding.instance.handlePointerEvent(
    PointerAddedEvent(
      pointer: pointer,
      position: position,
      kind: PointerDeviceKind.mouse,
    ),
  );
  GestureBinding.instance.handlePointerEvent(
    PointerHoverEvent(
      pointer: pointer,
      position: position,
      kind: PointerDeviceKind.mouse,
    ),
  );
}

/// Removes the synthetic pointer, which exits every region it was hovering.
///
/// `MouseTracker` maps a removal to an empty annotation set, so `onExit` fires
/// for each region the pointer had entered — the same sequence a cursor leaving
/// the window produces.
void dispatchSyntheticHoverExit(int pointer) {
  GestureBinding.instance.handlePointerEvent(
    PointerRemovedEvent(pointer: pointer, kind: PointerDeviceKind.mouse),
  );
}

/// Schedules the automatic exit that bounds one synthetic hover.
void _scheduleHoverExit(int pointer, int afterMs) {
  _hoverExitTimers.remove(pointer)?.cancel();
  _hoverExitTimers[pointer] = Timer(Duration(milliseconds: afterMs), () {
    _hoverExitTimers.remove(pointer);
    dispatchSyntheticHoverExit(pointer);
  });
}

/// Cancels a mechanical exit because the caller exited the hover itself.
void _cancelScheduledHoverExit(int pointer) {
  _hoverExitTimers.remove(pointer)?.cancel();
}

/// Schedules the automatic exit that bounds one synthetic hover.
///
/// Exposed so tests can drive the always-exit contract directly; production
/// code reaches it only through `ext.sanad_client.hover`.
@visibleForTesting
void scheduleSyntheticHoverExit(int pointer, int afterMs) =>
    _scheduleHoverExit(pointer, afterMs);

/// Cancels the scheduled automatic exit for [pointer], if any.
@visibleForTesting
void cancelSyntheticHoverExit(int pointer) => _cancelScheduledHoverExit(pointer);

/// Whether [pointer] still has an automatic exit pending.
@visibleForTesting
bool hasScheduledHoverExit(int pointer) =>
    _hoverExitTimers.containsKey(pointer);

/// A resolved `hold_ms` request: the duration to hold and, when the request was
/// invalid, the message that rejects it.
typedef TapHoldRequest = ({int holdMs, String? error});

/// Resolves a `hold_ms` parameter into a bounded press duration.
///
/// A long press is the same pointer sequence as a tap with a longer delay
/// between `PointerDown` and `PointerUp`, so the caller expresses it as data
/// instead of the driver hard-coding one press duration for every target.
TapHoldRequest parseTapHoldMs(
  String? raw, {
  int defaultHoldMs = tapPressDelayMs,
}) {
  if (raw == null || raw.trim().isEmpty) {
    return (holdMs: defaultHoldMs, error: null);
  }
  final parsed = int.tryParse(raw.trim());
  if (parsed == null) {
    return (
      holdMs: defaultHoldMs,
      error: 'hold_ms must be an integer number of milliseconds',
    );
  }
  if (parsed < 0 || parsed > maxTapHoldMs) {
    return (
      holdMs: defaultHoldMs,
      error: 'hold_ms must be between 0 and $maxTapHoldMs',
    );
  }
  return (holdMs: parsed, error: null);
}

/// Error details for a selector miss that means the target is absent.
///
/// The marker travels in the VM Service error details so the host CLI can
/// skip an optional step from structured data instead of message text.
String absentTargetError(String message) =>
    json.encode({'error': message, 'target_absent': true});

/// Scrolls only enclosing [Scrollable] viewports where [target] is not already
/// visible along that viewport's axis, using `Duration.zero` so a visible
/// control inside a `TabBarView`/`PageView` is never dragged sideways or left
/// ignoring pointers mid-scroll.
Future<bool> ensureTapTargetVisible(Element target) async {
  final renderObject = target.renderObject;
  if (renderObject is! RenderBox ||
      !renderObject.hasSize ||
      !renderObject.attached) {
    return false;
  }
  const tolerance = 0.5;
  final targetBounds = Offset.zero & renderObject.size;
  var scrolled = false;
  var scrollable = Scrollable.maybeOf(target);
  RenderObject? searchFrom = renderObject;
  while (scrollable != null) {
    final RenderObject? viewport = RenderAbstractViewport.maybeOf(searchFrom);
    if (viewport is! RenderBox || !viewport.hasSize) break;
    final rect = MatrixUtils.transformRect(
      renderObject.getTransformTo(viewport),
      targetBounds,
    );
    final viewportBounds = Offset.zero & viewport.size;
    final isHorizontal = scrollable.position.axis == Axis.horizontal;
    final alreadyVisible = isHorizontal
        ? (rect.width <= viewportBounds.width
              ? rect.left >= -tolerance &&
                    rect.right <= viewportBounds.width + tolerance
              : viewportBounds.contains(rect.center))
        : (rect.height <= viewportBounds.height
              ? rect.top >= -tolerance &&
                    rect.bottom <= viewportBounds.height + tolerance
              : viewportBounds.contains(rect.center));
    if (!alreadyVisible) {
      final before = scrollable.position.pixels;
      try {
        await scrollable.position.ensureVisible(
          renderObject,
          alignment: 0.5,
          duration: Duration.zero,
        );
        if (scrollable.position.pixels != before) scrolled = true;
      } catch (_) {}
    }
    searchFrom = viewport.parent;
    scrollable = Scrollable.maybeOf(scrollable.context);
  }
  return scrolled;
}

/// Waits for the frame that applies an auto-scroll before its target's position
/// is read.
///
/// A fixed delay raced the frame on a loaded device: the tap could be
/// dispatched to the coordinates the target had before the scroll.
Future<void> settleTapTargetFrame() => WidgetsBinding.instance.endOfFrame;

/// Dispatches one complete tap at [position]: pointer add, down, up, remove.
///
/// The sequence is a named function so a widget test protects the tap path
/// itself, not only the target lookup that precedes it.
Future<void> dispatchSyntheticTap(
  Offset position, {
  int holdMs = tapPressDelayMs,
}) async {
  final pointer = DateTime.now().millisecondsSinceEpoch;
  GestureBinding.instance.handlePointerEvent(
    PointerAddedEvent(
      pointer: pointer,
      position: position,
      kind: PointerDeviceKind.touch,
    ),
  );
  GestureBinding.instance.handlePointerEvent(
    PointerDownEvent(
      pointer: pointer,
      position: position,
      kind: PointerDeviceKind.touch,
    ),
  );
  await Future<void>.delayed(Duration(milliseconds: holdMs));
  GestureBinding.instance.handlePointerEvent(
    PointerUpEvent(
      pointer: pointer,
      position: position,
      kind: PointerDeviceKind.touch,
    ),
  );
  GestureBinding.instance.handlePointerEvent(
    PointerRemovedEvent(
      pointer: pointer,
      position: position,
      kind: PointerDeviceKind.touch,
    ),
  );
}

/// Collects tap targets for a selector in render order.
///
/// Shared by `ext.sanad_client.tap` and `ext.sanad_client.reveal` so the
/// inspected target and the tapped target can never disagree.
List<Element> locateTapTargets(
  Element scopeRoot, {
  required String? targetKey,
  required String? targetText,
  required String? targetType,
}) {
  final matchingElements = <Element>[];

  void walk(Element element) {
    final widget = element.widget;
    final key = widget.key;
    final keyStr = key is ValueKey ? key.value.toString() : key?.toString();

    String? textValue;
    if (widget is Text) {
      textValue = widget.data;
    } else if (widget is RichText) {
      textValue = widget.text.toPlainText();
    }

    bool isMatch = false;
    if (targetKey != null && keyStr == targetKey) {
      isMatch = true;
    } else if (targetText != null && textValue == targetText) {
      isMatch = true;
    } else if (targetType != null && widget.runtimeType.toString() == targetType) {
      isMatch = true;
    }

    if (isMatch) {
      final renderObject = element.renderObject;
      if (renderObject is RenderBox && renderObject.attached) {
        matchingElements.add(element);
      }
    }

    element.visitChildren(walk);
  }

  walk(scopeRoot);
  return matchingElements;
}

/// Registers the text entry extension without replacing the operating system text channel.
void registerEnterTextExtension() {
  developer.registerExtension('ext.sanad_client.enter_text', (
    method,
    parameters,
  ) async {
    try {
      final targetKey = parameters['key']?.trim();
      final targetText = parameters['text'];
      final root = WidgetsBinding.instance.rootElement;
      if (root == null) {
        return developer.ServiceExtensionResponse.error(
          developer.ServiceExtensionResponse.extensionError,
          json.encode({'error': 'Root element not found'}),
        );
      }
      if (targetText == null) {
        return developer.ServiceExtensionResponse.error(
          developer.ServiceExtensionResponse.extensionError,
          json.encode({'error': 'Text entry requires a text value'}),
        );
      }

      Element? keyedElement;
      if (targetKey != null && targetKey.isNotEmpty) {
        void findKeyedElement(Element element) {
          if (keyedElement != null) return;
          final key = element.widget.key;
          final keyValue = key is ValueKey ? key.value.toString() : key?.toString();
          if (keyValue == targetKey) {
            keyedElement = element;
            return;
          }
          element.visitChildren(findKeyedElement);
        }

        findKeyedElement(root);
        if (keyedElement == null) {
          return developer.ServiceExtensionResponse.error(
            developer.ServiceExtensionResponse.extensionError,
            absentTargetError('Text input key not found: $targetKey'),
          );
        }
      }

      EditableTextState? editableState;
      void findEditableState(Element element) {
        if (editableState != null) return;
        if (element is StatefulElement && element.state is EditableTextState) {
          final candidate = element.state as EditableTextState;
          if (keyedElement != null || candidate.widget.focusNode.hasFocus) {
            editableState = candidate;
            return;
          }
        }
        element.visitChildren(findEditableState);
      }

      findEditableState(keyedElement ?? root);
      if (editableState == null) {
        final unkeyed = targetKey == null || targetKey.isEmpty;
        return developer.ServiceExtensionResponse.error(
          developer.ServiceExtensionResponse.extensionError,
          unkeyed
              ? absentTargetError('No focused editable text field found')
              : json.encode({
                  'error': 'No editable text field found for key: $targetKey',
                }),
        );
      }

      editableState!.updateEditingValue(
        TextEditingValue(
          text: targetText,
          selection: TextSelection.collapsed(offset: targetText.length),
        ),
      );
      await Future<void>.delayed(Duration.zero);
      final controllerMatched =
          editableState!.widget.controller.text == targetText;
      return developer.ServiceExtensionResponse.result(
        json.encode({'status': 'ok', 'controller_matched': controllerMatched}),
      );
    } catch (error) {
      return developer.ServiceExtensionResponse.error(
        developer.ServiceExtensionResponse.extensionError,
        json.encode({'error': error.toString()}),
      );
    }
  });
}

/// Resolves the [ScrollableState] owned by [target], falling back to the
/// nearest enclosing scrollable when [target] is a descendant inside a list.
ScrollableState? resolveScrollableForTarget(Element target) {
  ScrollableState? found;
  void visit(Element element) {
    if (found != null) return;
    if (element is StatefulElement && element.state is ScrollableState) {
      found = element.state as ScrollableState;
      return;
    }
    element.visitChildren(visit);
  }

  visit(target);
  return found ?? Scrollable.maybeOf(target);
}

/// Computes the scroll offset targeted by one extension request.
///
/// `dx`/`dy` are signed offset deltas, not drag displacements: a positive value
/// moves toward a larger offset (down for a vertical list, right for a
/// horizontal one).
double resolveScrollTargetOffset({
  required ScrollPosition position,
  required double dx,
  required double dy,
  String? to,
}) {
  if (to == 'top') return position.minScrollExtent;
  if (to == 'bottom') return position.maxScrollExtent;
  final isHorizontal =
      position.axisDirection == AxisDirection.left ||
      position.axisDirection == AxisDirection.right;
  final delta = isHorizontal ? dx : dy;
  return (position.pixels + delta).clamp(
    position.minScrollExtent,
    position.maxScrollExtent,
  );
}

/// Registers the scroll extension.
void registerScrollExtension() {
  developer.registerExtension('ext.sanad_client.scroll', (
    method,
    parameters,
  ) async {
    try {
      final targetKey = parameters['key'];
      final dx = double.tryParse(parameters['dx'] ?? '0') ?? 0.0;
      final dy = double.tryParse(parameters['dy'] ?? '300') ?? 300.0;
      final to = parameters['to']?.toLowerCase();
      final root = WidgetsBinding.instance.rootElement;

      if (root == null) {
        return developer.ServiceExtensionResponse.error(
          developer.ServiceExtensionResponse.extensionError,
          json.encode({'error': 'Root element not found'}),
        );
      }

      ScrollableState? scrollableState;
      Element? matchedElement;

      void findElement(Element element) {
        if (matchedElement != null) return;
        final k = element.widget.key;
        final kStr = k is ValueKey ? k.value.toString() : k?.toString();
        if (targetKey != null && kStr == targetKey) {
          matchedElement = element;
          return;
        }
        element.visitChildren(findElement);
      }

      if (targetKey != null) {
        findElement(root);
        if (matchedElement == null) {
          return developer.ServiceExtensionResponse.error(
            developer.ServiceExtensionResponse.extensionError,
            absentTargetError('Scrollable target key not found: $targetKey'),
          );
        }
        scrollableState = resolveScrollableForTarget(matchedElement!);
      } else {
        scrollableState = resolveScrollableForTarget(root);
      }

      if (scrollableState == null) {
        // A matched key without a scrollable is a real failure, not absence.
        return developer.ServiceExtensionResponse.error(
          developer.ServiceExtensionResponse.extensionError,
          targetKey == null
              ? absentTargetError('No Scrollable found')
              : json.encode({'error': 'No Scrollable found'}),
        );
      }

      final position = scrollableState.position;
      final targetOffset = resolveScrollTargetOffset(
        position: position,
        dx: dx,
        dy: dy,
        to: to,
      );

      final emitsUserIntent = (targetOffset - position.pixels).abs() > 0.5;
      if (emitsUserIntent) {
        UserScrollNotification(
          metrics: position,
          context: scrollableState.context,
          direction: targetOffset < position.pixels ? ScrollDirection.forward : ScrollDirection.reverse,
        ).dispatch(scrollableState.context);
      }
      await position.animateTo(
        targetOffset,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOut,
      );
      if (emitsUserIntent) {
        ScrollEndNotification(
          metrics: position,
          context: scrollableState.context,
        ).dispatch(scrollableState.context);
      }

      return developer.ServiceExtensionResponse.result(
        json.encode({
          'status': 'ok',
          'offset': position.pixels,
          'min_extent': position.minScrollExtent,
          'max_extent': position.maxScrollExtent,
        }),
      );
    } catch (e) {
      return developer.ServiceExtensionResponse.error(
        developer.ServiceExtensionResponse.extensionError,
        json.encode({'error': e.toString()}),
      );
    }
  });
}

/// Registers the gesture / tap extension.
void registerTapExtension() {
  developer.registerExtension('ext.sanad_client.tap', (
    method,
    parameters,
  ) async {
    try {
      double? targetX = double.tryParse(parameters['x'] ?? '');
      double? targetY = double.tryParse(parameters['y'] ?? '');
      final targetKey = parameters['key'];
      final targetText = parameters['text']?.trim();
      final targetType = parameters['type']?.trim();
      final withinTarget = parameters['within']?.trim();
      final targetIndex = int.tryParse(parameters['index'] ?? '0') ?? 0;
      final holdRequest = parseTapHoldMs(parameters['hold_ms']);
      final holdError = holdRequest.error;
      if (holdError != null) {
        return developer.ServiceExtensionResponse.error(
          developer.ServiceExtensionResponse.extensionError,
          json.encode({'error': holdError}),
        );
      }
      final holdMs = holdRequest.holdMs;
      final root = WidgetsBinding.instance.rootElement;
      Element? targetElement;

      if (targetX == null || targetY == null) {
        if (root == null) {
          return developer.ServiceExtensionResponse.error(
            developer.ServiceExtensionResponse.extensionError,
            json.encode({'error': 'Root element not found'}),
          );
        }

        final startElement = findScopeRoot(root, withinTarget);
        final matchingElements = startElement == null
            ? <Element>[]
            : locateTapTargets(
                startElement,
                targetKey: targetKey,
                targetText: targetText,
                targetType: targetType,
              );

        if (matchingElements.isEmpty) {
          return developer.ServiceExtensionResponse.error(
            developer.ServiceExtensionResponse.extensionError,
            absentTargetError('No matching element found for tap'),
          );
        }

        if (targetIndex < 0 || targetIndex >= matchingElements.length) {
          return developer.ServiceExtensionResponse.error(
            developer.ServiceExtensionResponse.extensionError,
            json.encode({
              'error': 'Tap index $targetIndex is out of range',
              'match_count': matchingElements.length,
            }),
          );
        }
        targetElement = matchingElements[targetIndex];

        // Auto-scroll only viewports where the target is not already visible.
        if (await ensureTapTargetVisible(targetElement)) {
          await settleTapTargetFrame();
        }

        final renderBox = targetElement.renderObject as RenderBox;
        final translation = renderBox.getTransformTo(null).getTranslation();
        final size = renderBox.size;
        targetX = translation.x + size.width / 2;
        targetY = translation.y + size.height / 2;
      }

      final position = Offset(targetX, targetY);

      // A keyed target whose hit test does not include it is behind a route or
      // overlay. Dispatching anyway delivers the press to whatever is painted
      // on top, which is how a tap intended for the composer once landed on an
      // unrelated row. Report the obstruction instead of tapping.
      final keyedTarget = targetElement;
      if (keyedTarget != null) {
        final obstruction = describeObstruction(keyedTarget, position);
        if (obstruction != null) {
          return developer.ServiceExtensionResponse.result(
            json.encode({'status': 'obscured', ...obstruction}),
          );
        }
      }

      await dispatchSyntheticTap(position, holdMs: holdMs);

      return developer.ServiceExtensionResponse.result(
        json.encode({
          'status': 'ok',
          'hold_ms': holdMs,
          'tapped_at': {'x': targetX.round(), 'y': targetY.round()},
        }),
      );
    } catch (e) {
      return developer.ServiceExtensionResponse.error(
        developer.ServiceExtensionResponse.extensionError,
        json.encode({'error': e.toString()}),
      );
    }
  });
}

/// Reveals a selector without dispatching any pointer event.
///
/// `ext.sanad_client.tap` scrolls its target into view before tapping, which
/// moves bounds and would otherwise be indistinguishable from the tap's own
/// effect. A caller reveals first, captures the post-scroll tree, and only
/// then taps, so verification observes the tap alone. The extension is
/// separate from `tap` on purpose: a Client that does not register it fails
/// at isolate discovery instead of silently performing an unexpected tap.
void registerRevealExtension() {
  developer.registerExtension('ext.sanad_client.reveal', (
    method,
    parameters,
  ) async {
    try {
      final targetKey = parameters['key'];
      final targetText = parameters['text']?.trim();
      final targetType = parameters['type']?.trim();
      final withinTarget = parameters['within']?.trim();
      final targetIndex = int.tryParse(parameters['index'] ?? '0') ?? 0;
      final root = WidgetsBinding.instance.rootElement;
      if (root == null) {
        return developer.ServiceExtensionResponse.error(
          developer.ServiceExtensionResponse.extensionError,
          json.encode({'error': 'Root element not found'}),
        );
      }

      final startElement = findScopeRoot(root, withinTarget);
      final matchingElements = startElement == null
          ? <Element>[]
          : locateTapTargets(
              startElement,
              targetKey: targetKey,
              targetText: targetText,
              targetType: targetType,
            );

      if (matchingElements.isEmpty) {
        return developer.ServiceExtensionResponse.error(
          developer.ServiceExtensionResponse.extensionError,
          json.encode({'error': 'No matching element found to reveal'}),
        );
      }
      if (targetIndex < 0 || targetIndex >= matchingElements.length) {
        return developer.ServiceExtensionResponse.error(
          developer.ServiceExtensionResponse.extensionError,
          json.encode({
            'error': 'Reveal index $targetIndex is out of range',
            'match_count': matchingElements.length,
          }),
        );
      }

      final targetElement = matchingElements[targetIndex];
      await ensureTapTargetVisible(targetElement);

      final bounds = globalBoundsOf(targetElement.renderObject);
      return developer.ServiceExtensionResponse.result(
        json.encode({
          'status': 'ok',
          'revealed': true,
          'match_count': matchingElements.length,
          if (bounds != null) 'bounds': bounds,
        }),
      );
    } catch (e) {
      return developer.ServiceExtensionResponse.error(
        developer.ServiceExtensionResponse.extensionError,
        json.encode({'error': e.toString()}),
      );
    }
  });
}

/// Registers the synthetic hover extension (`ext.sanad_client.hover`).
///
/// Hover is a two-phase extension rather than one blocking call so the caller
/// can inspect the tree *while* the pointer is over the target: `phase: enter`
/// places the pointer and returns, and `phase: exit` removes it. Both phases
/// take the same caller-generated `pointer` id, so the Client keeps no state a
/// restarted driver could trip over beyond its own bounded automatic exit.
///
/// The events are in-app only. Nothing here reads, injects, or asks the
/// operating system for input, so a hover needs no window focus and no
/// accessibility or automation grant.
void registerHoverExtension() {
  developer.registerExtension('ext.sanad_client.hover', (
    method,
    parameters,
  ) async {
    try {
      final phase = (parameters['phase'] ?? 'enter').trim().toLowerCase();
      final pointer = int.tryParse(parameters['pointer'] ?? '');
      if (pointer == null) {
        return developer.ServiceExtensionResponse.error(
          developer.ServiceExtensionResponse.extensionError,
          json.encode({'error': 'hover requires an integer pointer id'}),
        );
      }

      if (phase == 'exit') {
        _cancelScheduledHoverExit(pointer);
        dispatchSyntheticHoverExit(pointer);
        return developer.ServiceExtensionResponse.result(
          json.encode({'status': 'ok', 'phase': 'exit', 'pointer': pointer}),
        );
      }
      if (phase != 'enter') {
        return developer.ServiceExtensionResponse.error(
          developer.ServiceExtensionResponse.extensionError,
          json.encode({
            'error': "hover phase must be 'enter' or 'exit'",
          }),
        );
      }

      final request = parseHoverMs(parameters['ms']);
      final requestError = request.error;
      if (requestError != null) {
        return developer.ServiceExtensionResponse.error(
          developer.ServiceExtensionResponse.extensionError,
          json.encode({'error': requestError}),
        );
      }

      double? targetX = double.tryParse(parameters['x'] ?? '');
      double? targetY = double.tryParse(parameters['y'] ?? '');
      Element? targetElement;

      if (targetX == null || targetY == null) {
        final root = WidgetsBinding.instance.rootElement;
        if (root == null) {
          return developer.ServiceExtensionResponse.error(
            developer.ServiceExtensionResponse.extensionError,
            json.encode({'error': 'Root element not found'}),
          );
        }
        final startElement = findScopeRoot(root, parameters['within']?.trim());
        final matchingElements = startElement == null
            ? <Element>[]
            : locateTapTargets(
                startElement,
                targetKey: parameters['key'],
                targetText: parameters['text']?.trim(),
                targetType: parameters['type']?.trim(),
              );
        if (matchingElements.isEmpty) {
          return developer.ServiceExtensionResponse.error(
            developer.ServiceExtensionResponse.extensionError,
            absentTargetError('No matching element found to hover'),
          );
        }
        final targetIndex = int.tryParse(parameters['index'] ?? '0') ?? 0;
        if (targetIndex < 0 || targetIndex >= matchingElements.length) {
          return developer.ServiceExtensionResponse.error(
            developer.ServiceExtensionResponse.extensionError,
            json.encode({
              'error':
                  'Hover index $targetIndex is out of range '
                  '(match_count: ${matchingElements.length})',
            }),
          );
        }

        targetElement = matchingElements[targetIndex];
        await ensureTapTargetVisible(targetElement);

        final renderBox = targetElement.renderObject as RenderBox;
        final translation = renderBox.getTransformTo(null).getTranslation();
        final size = renderBox.size;
        targetX = translation.x + size.width / 2;
        targetY = translation.y + size.height / 2;
      }

      final position = Offset(targetX, targetY);
      // A hover cannot click, so it is never refused for a covered target: the
      // pointer goes where the caller asked. Naming what is on top keeps a
      // "nothing changed" verdict honest instead of looking like a dead row.
      final keyedTarget = targetElement;
      final obstruction = keyedTarget == null
          ? null
          : describeObstruction(keyedTarget, position);

      _scheduleHoverExit(pointer, request.ms + hoverExitGraceMs);
      dispatchSyntheticHoverEnter(pointer, position);

      return developer.ServiceExtensionResponse.result(
        json.encode({
          'status': 'ok',
          'phase': 'enter',
          'pointer': pointer,
          'ms': request.ms,
          'position': {
            'x': targetX.round(),
            'y': targetY.round(),
          },
          if (obstruction != null) 'obstruction': obstruction,
        }),
      );
    } catch (e) {
      _cancelScheduledHoverExit(
        int.tryParse(parameters['pointer'] ?? '') ?? -1,
      );
      return developer.ServiceExtensionResponse.error(
        developer.ServiceExtensionResponse.extensionError,
        json.encode({'error': e.toString()}),
      );
    }
  });
}

/// Convenience function that registers all interaction service extensions:
/// `ext.sanad_client.enter_text`, `ext.sanad_client.scroll`, `ext.sanad_client.tap`,
/// `ext.sanad_client.reveal`, `ext.sanad_client.hover`, and
/// `ext.sanad_client.press_key`.
void registerInteractionExtensions() {
  registerEnterTextExtension();
  registerScrollExtension();
  registerTapExtension();
  registerRevealExtension();
  registerHoverExtension();
  registerPressKeyExtension();
}
