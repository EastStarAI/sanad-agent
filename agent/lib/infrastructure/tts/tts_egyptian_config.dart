/// Configuration for the Egyptian read-aloud helper.
library;

import 'dart:io';

import 'package:yaml/yaml.dart';

import 'tts_engine.dart';

/// How long the helper stays warm after the last sentence before it is stopped.
const Duration egyptianTtsIdleTimeout = Duration(minutes: 2);

/// Bound on waiting for the helper's `ready` line (first start is ~6.5 s).
const Duration egyptianTtsReadyTimeout = Duration(seconds: 60);

/// Bound on waiting for a polite `quit` before the helper is killed.
const Duration egyptianTtsShutdownTimeout = Duration(seconds: 3);

/// The Egyptian helper settings the daemon reads once.
class TtsEgyptianConfig {
  const TtsEgyptianConfig({
    this.helperDir,
    this.idleTimeout = egyptianTtsIdleTimeout,
    this.readyTimeout = egyptianTtsReadyTimeout,
    this.shutdownTimeout = egyptianTtsShutdownTimeout,
  });

  /// Folder that holds the `eghelper` executable. Null means not installed.
  final String? helperDir;

  final Duration idleTimeout;
  final Duration readyTimeout;
  final Duration shutdownTimeout;

  /// Reads `tts.egyptian_helper_dir` from `<sanadHome>/config.yaml`.
  ///
  /// An absent key or file is the ordinary "not installed" state; a wrong
  /// type fails loudly with the offending key.
  static TtsEgyptianConfig load({required String sanadHome}) {
    final file = File('$sanadHome/config.yaml');
    if (!file.existsSync()) return const TtsEgyptianConfig();
    final Object? root;
    try {
      root = loadYaml(file.readAsStringSync());
    } on YamlException catch (error) {
      throw TtsException(
        'config_invalid',
        'config.yaml is not valid YAML: $error',
      );
    }
    if (root is! YamlMap) return const TtsEgyptianConfig();
    final section = root['tts'];
    if (section == null) return const TtsEgyptianConfig();
    if (section is! YamlMap) {
      throw const TtsException('config_invalid', 'tts must be a mapping');
    }
    final value = section['egyptian_helper_dir'];
    if (value == null) return const TtsEgyptianConfig();
    if (value is! String) {
      throw const TtsException(
        'config_invalid',
        'tts.egyptian_helper_dir must be a string',
      );
    }
    final trimmed = value.trim();
    return TtsEgyptianConfig(helperDir: trimmed.isEmpty ? null : trimmed);
  }
}
