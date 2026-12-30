import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

/// One turn's view of the directories touched by instruction and skill
/// discovery.
///
/// A directory is listed at most once inside one turn; candidate-presence
/// checks read that listing instead of probing each path on the filesystem.
/// The snapshot lives only for the call that created it and is never retained
/// across turns, so added, changed, and removed entries are seen next turn.
class TurnDirectorySnapshot {
  static final Object _zoneKey = Object();
  static const int maxDirectories = 64;

  final Map<String, Map<String, FileSystemEntity>?> _listings =
      <String, Map<String, FileSystemEntity>?>{};

  /// The snapshot active for the current turn/scope, if any.
  static TurnDirectorySnapshot? get current {
    final value = Zone.current[_zoneKey];
    return value is TurnDirectorySnapshot ? value : null;
  }

  /// Runs [body] with this snapshot visible to nested discovery owners.
  R runWith<R>(R Function() body) =>
      Zone.current.fork(zoneValues: {_zoneKey: this}).run(body);

  /// Directory entries in listing order, or null when the path is not a
  /// directory. A real directory read failure still surfaces.
  Future<List<FileSystemEntity>?> list(String path) async {
    final entries = await _entriesFor(path);
    if (entries == null) return null;
    return entries.values.toList(growable: false);
  }

  /// Whether [directoryPath]/[name] exists as a directory (`Directory.exists`
  /// follows links).
  Future<bool> hasDirectory(String directoryPath, String name) async {
    final entry = (await _entriesFor(directoryPath))?[name];
    if (entry == null) return false;
    if (entry is Directory) return true;
    if (entry is Link) return Directory(entry.path).exists();
    return false;
  }

  /// Whether [directoryPath]/[name] exists as a file (`File.exists` follows
  /// links).
  Future<bool> hasFile(String directoryPath, String name) async {
    final entry = (await _entriesFor(directoryPath))?[name];
    if (entry == null) return false;
    if (entry is File) return true;
    if (entry is Link) return File(entry.path).exists();
    return false;
  }

  Future<Map<String, FileSystemEntity>?> _entriesFor(String path) async {
    if (_listings.containsKey(path)) return _listings[path];
    Map<String, FileSystemEntity>? entries;
    try {
      final listed = await Directory(path).list(followLinks: false).toList();
      entries = <String, FileSystemEntity>{
        for (final entity in listed) p.basename(entity.path): entity,
      };
    } on PathNotFoundException {
      entries = null;
    } on FileSystemException {
      final stat = await FileStat.stat(path);
      if (stat.type != FileSystemEntityType.directory) {
        entries = null;
      } else {
        rethrow;
      }
    }
    if (_listings.length < maxDirectories) {
      _listings[path] = entries;
    }
    return entries;
  }
}
