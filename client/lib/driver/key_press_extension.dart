import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:ui' as ui;

import 'package:flutter/services.dart';

/// One key a debug-only press may synthesize: its logical identity and the
/// physical key whose pressed state the framework tracks.
typedef PressKey = ({
  LogicalKeyboardKey logical,
  PhysicalKeyboardKey physical,
});

/// Keys `ext.sanad_client.press_key` may press, by lower-case request name.
///
/// This is a debug seam for shortcuts the typed commands cannot express (for
/// example Cmd+Enter to queue a message); it is registered only by the driver
/// entry point, never by the release Client.
const Map<String, PressKey> pressableKeys = {
  'enter': (
    logical: LogicalKeyboardKey.enter,
    physical: PhysicalKeyboardKey.enter,
  ),
  'escape': (
    logical: LogicalKeyboardKey.escape,
    physical: PhysicalKeyboardKey.escape,
  ),
  'tab': (logical: LogicalKeyboardKey.tab, physical: PhysicalKeyboardKey.tab),
  'space': (
    logical: LogicalKeyboardKey.space,
    physical: PhysicalKeyboardKey.space,
  ),
  'backspace': (
    logical: LogicalKeyboardKey.backspace,
    physical: PhysicalKeyboardKey.backspace,
  ),
  'arrow_up': (
    logical: LogicalKeyboardKey.arrowUp,
    physical: PhysicalKeyboardKey.arrowUp,
  ),
  'arrow_down': (
    logical: LogicalKeyboardKey.arrowDown,
    physical: PhysicalKeyboardKey.arrowDown,
  ),
  'arrow_left': (
    logical: LogicalKeyboardKey.arrowLeft,
    physical: PhysicalKeyboardKey.arrowLeft,
  ),
  'arrow_right': (
    logical: LogicalKeyboardKey.arrowRight,
    physical: PhysicalKeyboardKey.arrowRight,
  ),
};

/// Modifier names `press_key` accepts, and the left-side key each holds.
const Map<String, PressKey> pressKeyModifiers = {
  'shift': (
    logical: LogicalKeyboardKey.shiftLeft,
    physical: PhysicalKeyboardKey.shiftLeft,
  ),
  'control': (
    logical: LogicalKeyboardKey.controlLeft,
    physical: PhysicalKeyboardKey.controlLeft,
  ),
  'alt': (
    logical: LogicalKeyboardKey.altLeft,
    physical: PhysicalKeyboardKey.altLeft,
  ),
  'meta': (
    logical: LogicalKeyboardKey.metaLeft,
    physical: PhysicalKeyboardKey.metaLeft,
  ),
};

/// Routes one key event through the engine's key-data entry, the only complete
/// dispatch path: it feeds both `HardwareKeyboard` and the focus system's
/// message handler, exactly as a hardware keyboard does. The framework's own
/// key simulation uses the same API; `HardwareKeyboard.handleKeyEvent` alone
/// skips focus and would never reach a `Shortcuts` binding.
void _dispatchKey(PressKey key, {required bool down}) {
  // ignore: deprecated_member_use
  ServicesBinding.instance.keyEventManager.handleKeyData(
    ui.KeyData(
      type: down ? ui.KeyEventType.down : ui.KeyEventType.up,
      physical: key.physical.usbHidUsage,
      logical: key.logical.keyId,
      timeStamp: Duration.zero,
      character: down ? key.logical.keyLabel : null,
      synthesized: true,
    ),
  );
}

/// Presses [keyName] with [modifiers] held for the duration, then releases.
///
/// The dispatch path reports no handled result, so callers verify the UI
/// effect. An unknown key or modifier throws [ArgumentError] before any event
/// is dispatched, so a typo cannot half-press a modifier.
void dispatchSyntheticKeyPress(String keyName, Set<String> modifiers) {
  final key = pressableKeys[keyName];
  if (key == null) {
    throw ArgumentError.value(
      keyName,
      'key',
      'one of ${pressableKeys.keys.join(', ')}',
    );
  }
  final unknown = modifiers.difference(pressKeyModifiers.keys.toSet());
  if (unknown.isNotEmpty) {
    throw ArgumentError.value(
      unknown.join(', '),
      'modifiers',
      'one of ${pressKeyModifiers.keys.join(', ')}',
    );
  }
  final held = [
    for (final name in pressKeyModifiers.keys)
      if (modifiers.contains(name)) pressKeyModifiers[name]!,
  ];
  for (final modifier in held) {
    _dispatchKey(modifier, down: true);
  }
  _dispatchKey(key, down: true);
  _dispatchKey(key, down: false);
  for (final modifier in held.reversed) {
    _dispatchKey(modifier, down: false);
  }
}

/// Registers `ext.sanad_client.press_key`.
///
/// `--args '{"key":"enter","meta":true}'` presses Cmd+Enter, the composer's
/// queue shortcut; modifiers are `shift`, `control`, `alt`, and `meta`.
void registerPressKeyExtension() {
  developer.registerExtension('ext.sanad_client.press_key', (
    method,
    parameters,
  ) async {
    final keyName = (parameters['key'] ?? '').trim().toLowerCase();
    final modifiers = {
      for (final name in pressKeyModifiers.keys)
        if (parameters[name] == 'true') name,
    };
    try {
      dispatchSyntheticKeyPress(keyName, modifiers);
      return developer.ServiceExtensionResponse.result(
        json.encode({
          'status': 'ok',
          'key': keyName,
          'modifiers': modifiers.toList()..sort(),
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
