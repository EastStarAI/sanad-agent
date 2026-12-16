import '../models/compaction_operation_record.dart';
import 'model_context_projection.dart';

/// Resolves compaction lifecycle anchors against the active durable history.
///
/// History placement and the bounded status projection share this owner so a
/// relocated retained-tail endpoint, or the order of operations placed at the
/// same anchor, resolves identically in both surfaces.
abstract final class CompactionHistoryAnchor {
  CompactionHistoryAnchor._();

  static int resolve(
    CompactionOperationRecord operation,
    List<PersistedMessage> persistedMessages,
  ) {
    final originalRowId = operation.retainedTailRange.end.rowId;
    if (persistedMessages.any((entry) => entry.rowId == originalRowId)) {
      return originalRowId;
    }
    final fingerprint = operation.retainedTailEndFingerprint;
    final occurrence = operation.retainedTailEndOccurrence;
    if (fingerprint == null || occurrence == null) return originalRowId;

    var seen = 0;
    for (final entry in persistedMessages) {
      if (CompactionMessageAnchor.fingerprint(entry.message) != fingerprint) {
        continue;
      }
      seen++;
      if (seen == occurrence) return entry.rowId;
    }
    return originalRowId;
  }

  /// The compaction lifecycle row that would appear last on a full-history
  /// page, matching the reversed scan in `SessionShowCommand._latestCompaction`.
  ///
  /// Lifecycle rows are inserted after their resolved anchor row. A row whose
  /// anchor falls outside the active message range is not rendered. For equal
  /// insertion positions, later operations in [operations] are inserted after
  /// earlier ones and therefore win.
  static CompactionOperationRecord? latestVisible({
    required List<CompactionOperationRecord> operations,
    required List<PersistedMessage> persistedMessages,
  }) {
    if (operations.isEmpty || persistedMessages.isEmpty) return null;
    final firstRowId = persistedMessages.first.rowId;
    final lastRowId = persistedMessages.last.rowId;
    CompactionOperationRecord? latest;
    var latestRank = -1;
    for (final operation in operations) {
      final anchor = resolve(operation, persistedMessages);
      if (anchor < firstRowId || anchor > lastRowId) continue;
      final rank = _insertionRank(anchor, persistedMessages);
      if (rank >= latestRank) {
        latest = operation;
        latestRank = rank;
      }
    }
    return latest;
  }

  static int _insertionRank(
    int anchorRowId,
    List<PersistedMessage> persistedMessages,
  ) {
    var low = 0;
    var high = persistedMessages.length;
    while (low < high) {
      final mid = low + ((high - low) >> 1);
      if (persistedMessages[mid].rowId <= anchorRowId) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    return low;
  }
}
