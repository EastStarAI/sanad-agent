/// Portable owner-work snapshot consumed by the timeline benchmark metrics.
///
/// This value object has no dependency on plan or snapshot internals so the
/// same benchmark driver can run in a pinned-base worktree where owner work
/// counters do not exist yet. The current probe exports a populated snapshot;
/// the pinned-base probe reports `instrumented: false` and never fabricates
/// work counters.
class TimelineBenchWork {
  const TimelineBenchWork(this.values);

  final Map<String, Object?> values;

  int _int(String key) => (values[key] as int?) ?? 0;
  bool _bool(String key) => values[key] == true;

  String get fastPath => values['fastPath'] as String? ?? 'unknown';
  String? get fallbackReason => values['fallbackReason'] as String?;

  int get projectedEventCount => _int('projectedEventCount');
  bool get previousIdSetRebuilt => _bool('previousIdSetRebuilt');
  bool get previousItemMapRebuilt => _bool('previousItemMapRebuilt');
  int get eventIdIndexBuilds => _int('eventIdIndexBuilds');
  int get eventIdIndexEntries => _int('eventIdIndexEntries');
  int get eventIdIndexScans => _int('eventIdIndexScans');
  int get eventIdIndexReuses => _int('eventIdIndexReuses');
  int get eventIdIndexExtends => _int('eventIdIndexExtends');
  int get itemIndexBuilds => _int('itemIndexBuilds');
  int get itemIndexEntries => _int('itemIndexEntries');
  int get itemIndexScans => _int('itemIndexScans');
  int get itemIndexReuses => _int('itemIndexReuses');
  int get itemIndexExtends => _int('itemIndexExtends');
  int get allocationEntries => _int('allocationEntries');
  int get previousItemLookupEntries => _int('previousItemLookupEntries');
  int get toolGroupBuilds => _int('toolGroupBuilds');
  int get memberCopyEntries => _int('memberCopyEntries');
  int get toolSummaryMemberVisits => _int('toolSummaryMemberVisits');
  int get projectionClassificationVisits => _int('projectionClassificationVisits');
  int get snapshotDirectoryCopies => _int('snapshotDirectoryCopies');
  int get snapshotElementCopies => _int('snapshotElementCopies');
  int get itemSnapshotDirectoryCopies => _int('itemSnapshotDirectoryCopies');
  int get itemSnapshotElementCopies => _int('itemSnapshotElementCopies');
  int get nextSnapshotLogicalDirectoryEntries => _int('nextSnapshotLogicalDirectoryEntries');
  int get itemSnapshotLogicalDirectoryEntries => _int('itemSnapshotLogicalDirectoryEntries');
  int get runningScanVisits => _int('runningScanVisits');
  int get replayRootScanVisits => _int('replayRootScanVisits');
  int get anchorScanVisits => _int('anchorScanVisits');
  int get comparedDirectoryEntries => _int('comparedDirectoryEntries');
  int get comparedElementEntries => _int('comparedElementEntries');
}
