import 'dart:convert';
import 'dart:developer' as developer;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import 'interaction_extensions.dart';

/// Default duration of one synthetic drag, in milliseconds.
const int dragDefaultDurationMs = 300;

/// Longest duration one drag request may ask for, in milliseconds.
///
/// The bound keeps a mistyped duration from pinning the Client for minutes;
/// the driver CLI validates the same range before connecting.
const int maxDragDurationMs = 5000;

/// Number of intermediate move events one drag emits.
const int dragStepCount = 8;

/// Dispatches one complete synthetic touch drag from [start] by [delta].
///
/// The events enter this process's own pointer pipeline (`GestureBinding`)
/// exactly as a real touch drag would, so a `GestureDetector.onPanUpdate`, a
/// slider, or a resize handle reacts without operating-system input or window
/// focus. The pointer sequence is one named, widget-tested function.
Future<void> dispatchSyntheticDrag(
  Offset start,
  Offset delta, {
  int durationMs = dragDefaultDurationMs,
  int steps = dragStepCount,
}) async {
  if (durationMs < 0 || durationMs > maxDragDurationMs) {
    throw ArgumentError.value(
      durationMs,
      'durationMs',
      'must be between 0 and $maxDragDurationMs',
    );
  }
  final pointer = DateTime.now().millisecondsSinceEpoch;
  final end = start + delta;
  GestureBinding.instance.handlePointerEvent(
    PointerAddedEvent(pointer: pointer, position: start, kind: PointerDeviceKind.touch),
  );
  GestureBinding.instance.handlePointerEvent(
    PointerDownEvent(
      pointer: pointer,
      position: start,
      kind: PointerDeviceKind.touch,
      buttons: kPrimaryButton,
    ),
  );
  final moveCount = steps < 1 ? 1 : steps;
  final interval = durationMs ~/ moveCount;
  for (var index = 1; index <= moveCount; index++) {
    if (interval > 0) {
      await Future<void>.delayed(Duration(milliseconds: interval));
    }
    final position = start + delta * (index / moveCount);
    final stepDelta = delta / moveCount.toDouble();
    GestureBinding.instance.handlePointerEvent(
      PointerMoveEvent(
        pointer: pointer,
        position: position,
        delta: stepDelta,
        kind: PointerDeviceKind.touch,
        buttons: kPrimaryButton,
      ),
    );
  }
  GestureBinding.instance.handlePointerEvent(
    PointerUpEvent(
      pointer: pointer,
      position: end,
      kind: PointerDeviceKind.touch,
      buttons: kPrimaryButton,
    ),
  );
  GestureBinding.instance.handlePointerEvent(
    PointerRemovedEvent(pointer: pointer, position: end, kind: PointerDeviceKind.touch),
  );
}

/// Registers the drag extension (`ext.sanad_client.drag`).
void registerDragExtension() {
  developer.registerExtension('ext.sanad_client.drag', (
    method,
    parameters,
  ) async {
    try {
      final targetKey = parameters['key'];
      final targetText = parameters['text']?.trim();
      final targetType = parameters['type']?.trim();
      final withinTarget = parameters['within']?.trim();
      final targetIndex = int.tryParse(parameters['index'] ?? '0') ?? 0;
      final dx = double.tryParse(parameters['dx'] ?? '0') ?? 0.0;
      final dy = double.tryParse(parameters['dy'] ?? '0') ?? 0.0;
      final durationRequest = parameters['duration_ms']?.trim();
      final durationMs = durationRequest == null || durationRequest.isEmpty
          ? dragDefaultDurationMs
          : int.tryParse(durationRequest);
      if (durationMs == null || durationMs < 0 || durationMs > maxDragDurationMs) {
        return developer.ServiceExtensionResponse.error(
          developer.ServiceExtensionResponse.extensionError,
          json.encode({
            'error': 'duration_ms must be between 0 and $maxDragDurationMs',
          }),
        );
      }
      if (dx == 0 && dy == 0) {
        return developer.ServiceExtensionResponse.error(
          developer.ServiceExtensionResponse.extensionError,
          json.encode({'error': 'drag requires a non-zero dx or dy'}),
        );
      }
      final explicitX = double.tryParse(parameters['x'] ?? '');
      final explicitY = double.tryParse(parameters['y'] ?? '');
      final hasSelector =
          targetKey != null || targetText != null || targetType != null;
      if (!hasSelector && (explicitX == null || explicitY == null)) {
        return developer.ServiceExtensionResponse.error(
          developer.ServiceExtensionResponse.extensionError,
          json.encode({
            'error': 'drag requires a selector (key, text, type) or x,y coordinates',
          }),
        );
      }

      Offset? start = explicitX != null && explicitY != null
          ? Offset(explicitX, explicitY)
          : null;
      if (start == null) {
        final root = WidgetsBinding.instance.rootElement;
        if (root == null) {
          return developer.ServiceExtensionResponse.error(
            developer.ServiceExtensionResponse.extensionError,
            json.encode({'error': 'Root element not found'}),
          );
        }
        final scopeRoot = withinTarget != null && withinTarget.isNotEmpty
            ? findDragScope(root, withinTarget)
            : root;
        if (scopeRoot == null) {
          return developer.ServiceExtensionResponse.error(
            developer.ServiceExtensionResponse.extensionError,
            json.encode({
              'error': 'Drag scope not found: $withinTarget',
              'target_absent': true,
            }),
          );
        }
        final matches = locateTapTargets(
          scopeRoot,
          targetKey: targetKey,
          targetText: targetText,
          targetType: targetType,
        );
        if (matches.isEmpty) {
          return developer.ServiceExtensionResponse.error(
            developer.ServiceExtensionResponse.extensionError,
            absentTargetError(
              'Drag target not found: ${targetKey ?? targetText ?? targetType}',
            ),
          );
        }
        if (targetIndex < 0 || targetIndex >= matches.length) {
          return developer.ServiceExtensionResponse.error(
            developer.ServiceExtensionResponse.extensionError,
            json.encode({
              'error':
                  'Drag target index $targetIndex out of range (${matches.length} matched)',
            }),
          );
        }
        final targetElement = matches[targetIndex];
        final renderObject = targetElement.renderObject;
        if (renderObject is! RenderBox ||
            !renderObject.hasSize ||
            !renderObject.attached) {
          return developer.ServiceExtensionResponse.error(
            developer.ServiceExtensionResponse.extensionError,
            json.encode({'error': 'Drag target has no rendered bounds'}),
          );
        }
        if (await ensureTapTargetVisible(targetElement)) {
          await settleTapTargetFrame();
        }
        final translation = renderObject.getTransformTo(null).getTranslation();
        start = Offset(
          translation.x + renderObject.size.width / 2,
          translation.y + renderObject.size.height / 2,
        );
      }

      final delta = Offset(dx, dy);
      await dispatchSyntheticDrag(start, delta, durationMs: durationMs);
      final end = start + delta;
      return developer.ServiceExtensionResponse.result(
        json.encode({
          'status': 'ok',
          'x': start.dx,
          'y': start.dy,
          'to_x': end.dx,
          'to_y': end.dy,
          'dx': dx,
          'dy': dy,
          'duration_ms': durationMs,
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

/// Finds the element whose key is [key] and returns it as a drag scope.
Element? findDragScope(Element root, String key) {
  final keyed = locateTapTargets(
    root,
    targetKey: key,
    targetText: null,
    targetType: null,
  );
  return keyed.isEmpty ? null : keyed.first;
}
