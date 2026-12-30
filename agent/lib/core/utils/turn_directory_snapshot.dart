import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'turn_stage_trace.dart';

/// One turn's view of the real skill root directories it lists.
///
/// Only confirmed skill roots are passed here; ancestor directories, `HOME`,
/// and `SANAD_HOME` are never listed. Each normalized root is listed at most
/// once inside one turn, and the snapshot lives only for the call that created
/// it so added, changed, and removed skill entries are seen next turn.
class TurnDirectorySnapshot {
  static final Object _zoneKey = Object();
  static const int maxDirectories = 64;

  final Map<String, List<FileSystemEntity>?> _listings =
      <String, List<FileSystemEntity>?>{};

  /// The snapshot active for the current turn/scope, if any.
  static TurnDirectorySnapshot? get current {
    final value = Zone.current[_zoneKey];
    return value is TurnDirectorySnapshot ? value : null;
  }

  /// Runs [body] with this snapshot visible to nested discovery owners.
  R runWith<R>(R Function() body) =>
      Zone.current.fork(zoneValues: {_zoneKey: this}).run(body);

  /// Directory entries in listing order, or null when the path is not a
  /// readable directory. [path] must be a real skill root confirmed by its
  /// owner, never an ancestor directory or home directory probe.
  Future<List<FileSystemEntity>?> list(String path) async {
    final key = p.normalize(p.absolute(path));
    if (_listings.containsKey(key)) return _listings[key];
    List<FileSystemEntity>? entries;
    try {
      entries = await TurnStageTrace.trackFileAccess(
        () => Directory(key).list(followLinks: false).toList(),
      );
    } on FileSystemException {
      entries = null;
    }
    if (_listings.length < maxDirectories) {
      _listings[key] = entries;
    }
    return entries;
  }
}
