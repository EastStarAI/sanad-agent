import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// One key a debug-only press may synthesize: its logical identity and the
/// physical key whose pressed state the framework tracks.
typedef PressKey = ({LogicalKeyboardKey logical, PhysicalKeyboardKey physical});

/// Keys `ext.sanad_client.press_key` may press, by lower-case request name.
///
/// This is a debug seam for shortcuts the typed commands cannot express (for
/// example Cmd+Enter to queue a message); it is registered only by the driver
/// entry point, never by the release Client. Single ASCII letters and digits are
/// also accepted through [_pressKeyFor].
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
void _dispatchKey(PressKey key, {required bool down, String? character}) {
  // ignore: deprecated_member_use
  ServicesBinding.instance.keyEventManager.handleKeyData(
    ui.KeyData(
      type: down ? ui.KeyEventType.down : ui.KeyEventType.up,
      physical: key.physical.usbHidUsage,
      logical: key.logical.keyId,
      timeStamp: Duration.zero,
      character: down ? (character ?? key.logical.keyLabel) : null,
      synthesized: true,
    ),
  );
}

/// Resolves a named key, or one ASCII letter/digit to its identity.
///
/// Letters use their ASCII code point as the logical key id and the USB HID
/// keyboard usage (`0x04`–`0x1D` for `a`–`z`, `0x1E`–`0x27` for `1`–`0`),
/// matching Flutter's fixed `LogicalKeyboardKey` and `PhysicalKeyboardKey`
/// values for those keys.
PressKey? _pressKeyFor(String name) {
  final named = pressableKeys[name];
  if (named != null) return named;
  if (name.length != 1) return null;
  final unit = name.codeUnitAt(0);
  int physical;
  if (unit >= 0x61 && unit <= 0x7a) {
    physical = 0x00070004 + (unit - 0x61);
  } else if (unit >= 0x31 && unit <= 0x39) {
    physical = 0x0007001e + (unit - 0x31);
  } else if (unit == 0x30) {
    physical = 0x00070027;
  } else {
    return null;
  }
  return (
    logical: LogicalKeyboardKey(unit),
    physical: PhysicalKeyboardKey(physical),
  );
}

/// Presses [keyName] with [modifiers] held for the duration, then releases.
///
/// The dispatch path reports no handled result, so callers verify the UI
/// effect. An unknown key or modifier throws [ArgumentError] before any event
/// is dispatched, so a typo cannot half-press a modifier.
void dispatchSyntheticKeyPress(String keyName, Set<String> modifiers) {
  final key = _pressKeyFor(keyName);
  if (key == null) {
    throw ArgumentError.value(
      keyName,
      'key',
      'one of ${pressableKeys.keys.join(', ')}, or one letter a-z / digit 0-9',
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
  final character = keyName.length == 1 ? (modifiers.contains('shift') ? keyName.toUpperCase() : keyName) : null;
  for (final modifier in held) {
    _dispatchKey(modifier, down: true);
  }
  _dispatchKey(key, down: true, character: character);
  if (character != null && !_hasTextBlockingModifier(modifiers)) {
    _insertIntoFocusedField(character);
  }
  _dispatchKey(key, down: false);
  for (final modifier in held.reversed) {
    _dispatchKey(modifier, down: false);
  }
}

bool _hasTextBlockingModifier(Set<String> modifiers) =>
    modifiers.contains('control') ||
    modifiers.contains('meta') ||
    modifiers.contains('alt');

/// Inserts [character] at the caret of the focused text field.
///
/// A synthetic key event reaches focus and shortcuts but the framework's text
/// input path is not driven by `KeyEventManager.handleKeyData`; without this
/// step a batch `press_key` letter would be seen by `Shortcuts` and ignored by
/// an `EditableText`. Only the focused `EditableTextState` is touched, and
/// only for unmodified/shift text keys, so shortcuts such as Cmd+V keep their
/// normal path.
void _insertIntoFocusedField(String character) {
  final focus = FocusManager.instance.primaryFocus;
  final context = focus?.context;
  if (context == null) return;
  final state = context.findAncestorStateOfType<EditableTextState>();
  if (state == null || state.widget.readOnly) return;
  final value = state.textEditingValue;
  final selection = value.selection.isValid
      ? value.selection
      : TextSelection.collapsed(offset: value.text.length);
  final newText = value.text.replaceRange(
    selection.start,
    selection.end,
    character,
  );
  state.userUpdateTextEditingValue(
    value.copyWith(
      text: newText,
      selection: TextSelection.collapsed(
        offset: selection.start + character.length,
      ),
      composing: TextRange.empty,
    ),
    SelectionChangedCause.keyboard,
  );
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
