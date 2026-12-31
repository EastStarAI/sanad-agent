import 'dart:convert';
import 'dart:developer' as developer;

import 'package:flutter/widgets.dart';
import 'package:sanad_client/utils/app_platform.dart';
import 'package:window_manager/window_manager.dart';

/// Clear refusal for platforms without a desktop window manager.
const String windowResizeUnsupportedMessage =
    'resize_window is only supported on desktop (macOS, Windows, Linux); '
    'phones and other platforms have no resizable desktop window.';

/// Resizes the desktop window to [width] x [height], at [x]/[y] when given.
///
/// Omitted [x]/[y] keep the window's current top-left position. The call is
/// made through the existing `windowManager.setBounds`; this module is loaded
/// only by the driver entry point and never by the release Client.
Future<Map<String, dynamic>> dispatchWindowResize({
  required double width,
  required double height,
  double? x,
  double? y,
}) async {
  if (!AppPlatform.isDesktop) throw UnsupportedError(windowResizeUnsupportedMessage);
  if (!width.isFinite || !height.isFinite || width <= 0 || height <= 0) {
    throw ArgumentError('width and height must be positive finite numbers');
  }
  if ((x != null && !x.isFinite) || (y != null && !y.isFinite)) {
    throw ArgumentError('x and y must be finite numbers');
  }
  Rect? current;
  if (x == null || y == null) {
    current = await windowManager.getBounds();
  }
  final bounds = Rect.fromLTWH(
    x ?? current?.left ?? 0,
    y ?? current?.top ?? 0,
    width,
    height,
  );
  await windowManager.setBounds(bounds);
  return {
    'status': 'ok',
    'x': bounds.left,
    'y': bounds.top,
    'width': bounds.width,
    'height': bounds.height,
  };
}

/// Registers `ext.sanad_client.resize_window` for the driver entry only.
void registerWindowResizeExtension() {
  developer.registerExtension('ext.sanad_client.resize_window', (
    method,
    parameters,
  ) async {
    try {
      double? number(String name) {
        final raw = parameters[name]?.trim();
        if (raw == null || raw.isEmpty) return null;
        final value = double.tryParse(raw);
        if (value == null) {
          throw ArgumentError('$name must be a number');
        }
        return value;
      }

      final width = number('width');
      final height = number('height');
      if (width == null || height == null) {
        throw ArgumentError('width and height are required');
      }
      final result = await dispatchWindowResize(
        width: width,
        height: height,
        x: number('x'),
        y: number('y'),
      );
      return developer.ServiceExtensionResponse.result(json.encode(result));
    } on UnsupportedError catch (error) {
      return developer.ServiceExtensionResponse.error(
        developer.ServiceExtensionResponse.extensionError,
        json.encode({'error': error.message ?? error.toString()}),
      );
    } catch (error) {
      return developer.ServiceExtensionResponse.error(
        developer.ServiceExtensionResponse.extensionError,
        json.encode({'error': error.toString()}),
      );
    }
  });
}
