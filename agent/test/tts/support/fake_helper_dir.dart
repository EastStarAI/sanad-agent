// Builds a fake helper folder for the Egyptian TTS worker tests.
//
// The folder's `eghelper` is a POSIX shell wrapper around the compiled fake
// helper kernel, so the production worker starts it exactly like the real
// helper: `<helperDir>/eghelper` with its minimal environment.
import 'dart:io';

import 'package:path/path.dart' as p;

/// One temporary fake-helper folder and its state log.
class FakeHelperDir {
  FakeHelperDir._(this.root, this.state, this.kernel);

  final Directory root;
  final File state;
  final File kernel;

  String get path => root.path;

  /// Lines the fake helper appended so far.
  List<String> get notes {
    if (!state.existsSync()) return const <String>[];
    return state
        .readAsLinesSync()
        .where((line) => line.trim().isNotEmpty)
        .toList();
  }

  int count(String prefix) =>
      notes.where((line) => line.startsWith(prefix)).length;

  /// PIDs the fake helper reported, in start order.
  List<int> get pids => notes
      .where((line) => line.startsWith('start '))
      .map((line) => int.parse(line.substring(6).trim()))
      .toList();

  Future<void> dispose() async {
    if (root.existsSync()) await root.delete(recursive: true);
  }
}

String _quote(String value) => "'${value.replaceAll("'", "'\\''")}'";

/// Writes the wrapper for [mode] beside the compiled [kernel].
Future<FakeHelperDir> createFakeHelperDir(File kernel, String mode) async {
  final root = await Directory.systemTemp.createTemp('sanad_tts_${mode}_');
  final state = File(p.join(root.path, 'state.log'));
  final wrapper = File(p.join(root.path, 'eghelper'));
  wrapper.writeAsStringSync(
    '#!/bin/sh\n'
    'unset SANAD_HOME SANAD_STATE_HOME\n'
    'exec /usr/bin/env -u PWD -u SHLVL -u __CF_USER_TEXT_ENCODING -u _ '
    '${_quote(Platform.resolvedExecutable)} ${_quote(kernel.path)} '
    '${_quote(mode)} ${_quote(state.path)}\n',
  );
  await Process.run('chmod', <String>['755', wrapper.path]);
  return FakeHelperDir._(root, state, kernel);
}
