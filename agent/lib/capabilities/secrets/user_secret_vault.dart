import 'dart:collection';

import 'package:sanad_agent/capabilities/permissions/child_process_security_contract.dart';
import 'package:sanad_agent/core/auth/agent_secret_namespaces.dart';
import 'package:sanad_agent/core/auth/secret_vault.dart';

/// Owner of user secrets acquired through `system_request_secret` (Plan 84).
///
/// Entries live only in the Agent vault's `custom:` namespace, keyed by their
/// environment variable name. Nothing here returns a value to a model-visible
/// surface: [resolve] exists only for the shell backend that injects the
/// explicitly requested names into one child process.
class UserSecretVault {
  UserSecretVault({SecretVaults? Function()? vaults})
    : _vaults = vaults ?? (() => SecretVaults.current);

  final SecretVaults? Function() _vaults;

  static final _namePattern = RegExp(r'^[A-Za-z_][A-Za-z0-9_]{0,63}$');

  /// Upper bound for one stored value.
  static const maxValueLength = 16384;

  /// Why [name] cannot name a user secret: `invalid_name` when it is not a
  /// portable environment name, `reserved_name` when it would replace a
  /// protected operator variable or the vault index. `null` when acceptable.
  ///
  /// A provider or config credential name (for example `GROQ_API_KEY`) is
  /// acceptable: the value still comes only from this `custom:` namespace,
  /// never from Sanad's own environment, and Sanad credentials are removed
  /// from every inherited child environment before injection.
  static String? nameRejection(String name) {
    if (!_namePattern.hasMatch(name)) return 'invalid_name';
    if (ChildProcessSecurityContract.isProtectedOperatorKey(name) ||
        AgentSecretNamespaces.customKey(name) ==
            AgentSecretNamespaces.customIndexKey) {
      return 'reserved_name';
    }
    return null;
  }

  SecretVaultNamespace? get _namespace => _vaults()?.custom;

  /// Whether the platform vault can store user secrets now.
  bool get available => _vaults()?.available ?? false;

  /// Stored secret names, sorted. Never values.
  List<String> names() => (_namespace?.ids.toList() ?? <String>[])..sort();

  /// Writes [entries] with read-back verification. Throws when the vault is
  /// unavailable or verification fails; nothing is written to any file.
  Future<void> store(Map<String, String> entries) async {
    final vaults = _vaults();
    if (vaults == null) {
      throw StateError('The Agent credential vault is not open.');
    }
    for (final name in entries.keys) {
      if (nameRejection(name) != null) {
        throw ArgumentError.value(name, 'name', 'not a valid secret name');
      }
    }
    await vaults.put(vaults.custom, entries);
  }

  /// Deletes [names]; returns the names that existed.
  Future<List<String>> remove(Iterable<String> names) async {
    final vaults = _vaults();
    if (vaults == null) return const [];
    final existing = vaults.custom.ids.toSet();
    final targets = [
      for (final name in names.toSet())
        if (existing.contains(name)) name,
    ]..sort();
    await vaults.remove(vaults.custom, targets);
    return targets;
  }

  /// Values for exactly [names]; unknown names are reported in `missing`.
  ({Map<String, String> values, List<String> missing}) resolve(
    Iterable<String> names,
  ) {
    final namespace = _namespace;
    final values = <String, String>{};
    final missing = <String>[];
    for (final name in names.toSet()) {
      final value = namespace?.read(name);
      if (value == null) {
        missing.add(name);
      } else {
        values[name] = value;
      }
    }
    missing.sort();
    return (values: values, missing: missing);
  }
}

/// Replaces injected secret values in command output before it becomes a
/// tool result, progress checkpoint, history row or request dump.
///
/// This catches verbatim echoes only. A command that transforms a value
/// (encoding, splitting, reversing) is not detected.
class SecretOutputRedactor {
  SecretOutputRedactor(Map<String, String> secrets)
    : _entries = [
        for (final entry in secrets.entries)
          if (entry.value.isNotEmpty) (name: entry.key, value: entry.value),
      ]..sort((a, b) => b.value.length.compareTo(a.value.length));

  const SecretOutputRedactor.none() : _entries = const [];

  final List<({String name, String value})> _entries;

  bool get isEmpty => _entries.isEmpty;

  /// A redactor for one output stream that arrives in pieces.
  SecretOutputStream stream() => SecretOutputStream._(_entries);

  String redact(String text) {
    var out = text;
    for (final entry in _entries) {
      out = out.replaceAll(entry.value, '[REDACTED:${entry.name}]');
    }
    return out;
  }
}

/// Redacts text piece by piece. It holds back only an ending that could still
/// become a value, so what it returns never contains part of one. One
/// Knuth-Morris-Pratt matcher per value keeps the time linear and the held text
/// shorter than the longest value.
class SecretOutputStream {
  SecretOutputStream._(this._entries)
    : _fallbacks = [for (final e in _entries) _fallbackTable(e.value)],
      _matched = List.filled(_entries.length, 0),
      _markers = [for (final e in _entries) _safeMarker(e.name, _entries)];

  final List<({String name, String value})> _entries;
  final List<List<int>> _fallbacks;

  /// Per value: how much of its beginning the text currently ends with.
  final List<int> _matched;
  final List<String> _markers;

  /// Complete values not yet returned, by start position in the stream.
  final _found = <int, ({int end, String marker})>{};

  final _held = ListQueue<int>();
  int _heldStart = 0;
  int _redactedUntil = 0;

  /// The redacted text that is safe to show after [piece] arrived.
  String add(String piece) {
    if (_entries.isEmpty) return piece;
    var position = _heldStart + _held.length;
    final out = StringBuffer();
    for (final unit in piece.codeUnits) {
      _held.addLast(unit);
      position++;
      var keep = 0;
      for (var i = 0; i < _entries.length; i++) {
        final value = _entries[i].value;
        var length = _matched[i];
        while (length > 0 && value.codeUnitAt(length) != unit) {
          length = _fallbacks[i][length - 1];
        }
        if (value.codeUnitAt(length) == unit) length++;
        if (length == value.length) {
          final start = position - length;
          // The longest value wins when two begin at the same place.
          if (position > (_found[start]?.end ?? 0)) {
            _found[start] = (end: position, marker: _markers[i]);
          }
          length = _fallbacks[i].last;
        }
        _matched[i] = length;
        if (length > keep) keep = length;
      }
      _release(position - keep, out);
    }
    return out.toString();
  }

  /// The rest, once no more text can arrive.
  String close() {
    final out = StringBuffer();
    _release(_heldStart + _held.length, out);
    return out.toString();
  }

  void _release(int until, StringBuffer out) {
    for (; _heldStart < until; _heldStart++) {
      final unit = _held.removeFirst();
      final found = _found.remove(_heldStart);
      // An overlapping value that reaches further gets its own marker.
      if (found != null && found.end > _redactedUntil) {
        out.write(found.marker);
        _redactedUntil = found.end;
      }
      if (_heldStart >= _redactedUntil) out.writeCharCode(unit);
    }
  }

  static String _safeMarker(
    String name,
    List<({String name, String value})> entries,
  ) {
    // A name or the marker itself can coincidentally be another stored value.
    for (final marker in ['[REDACTED:$name]', '[REDACTED]']) {
      if (!entries.any((entry) => marker.contains(entry.value))) return marker;
    }
    return '';
  }

  static List<int> _fallbackTable(String value) {
    final table = List.filled(value.length, 0);
    for (var i = 1, length = 0; i < value.length; i++) {
      while (length > 0 && value.codeUnitAt(i) != value.codeUnitAt(length)) {
        length = table[length - 1];
      }
      if (value.codeUnitAt(i) == value.codeUnitAt(length)) length++;
      table[i] = length;
    }
    return table;
  }
}
