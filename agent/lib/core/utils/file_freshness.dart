import 'dart:io';

/// File metadata identity used to decide whether cached text is still fresh.
///
/// Dart's [FileStat] does not expose an inode, so size, modification time,
/// changed time (ctime), and mode together detect edits, replacements that
/// preserve size and modification time, permission changes, and re-links.
typedef FileFreshness = ({
  int size,
  int modifiedMicros,
  int changedMicros,
  int mode,
});

/// Captures the freshness key exposed by [stat].
FileFreshness fileFreshnessOf(FileStat stat) => (
  size: stat.size,
  modifiedMicros: stat.modified.microsecondsSinceEpoch,
  changedMicros: stat.changed.microsecondsSinceEpoch,
  mode: stat.mode,
);
