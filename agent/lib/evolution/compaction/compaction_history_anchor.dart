import '../models/compaction_operation_record.dart';
import 'model_context_projection.dart';

/// Narrow row-index operations compaction anchor resolution needs.
///
/// History answers these from an already-loaded page; bounded status answers
/// them with targeted lookups or a streaming fingerprint fallback, so neither
/// needs to decode and retain a full message list.
abstract interface class CompactionAnchorLookup {
  bool containsRowId(int rowId);

  int? rowIdByFingerprintOccurrence({
    required String fingerprint,
    required int occurrence,
  });
}

/// Compaction lifecycle rows visible in whole-session history plus the latest
/// one, matching full-history placement order.
class CompactionHistoryVisibility {
  final int visibleCount;
  final CompactionOperationRecord? latest;

  const CompactionHistoryVisibility({
    required this.visibleCount,
    required this.latest,
  });

  static const CompactionHistoryVisibility empty = CompactionHistoryVisibility(
    visibleCount: 0,
    latest: null,
  );
}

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
  ) => resolveWith(operation, _PersistedMessageAnchorLookup(persistedMessages));

  static int resolveWith(
    CompactionOperationRecord operation,
    CompactionAnchorLookup lookup,
  ) {
    final originalRowId = operation.retainedTailRange.end.rowId;
    if (lookup.containsRowId(originalRowId)) return originalRowId;
    final fingerprint = operation.retainedTailEndFingerprint;
    final occurrence = operation.retainedTailEndOccurrence;
    if (fingerprint == null || occurrence == null) return originalRowId;
    return lookup.rowIdByFingerprintOccurrence(
          fingerprint: fingerprint,
          occurrence: occurrence,
        ) ??
        originalRowId;
  }

  /// Counts visible lifecycle rows and selects the last one in full-history
  /// placement order.
  ///
  /// Lifecycle rows are inserted after their resolved anchor row. A row whose
  /// anchor falls outside the active message range is not rendered. For equal
  /// insertion positions, later operations in [operations] are inserted after
  /// earlier ones and therefore win.
  static CompactionHistoryVisibility visibility({
    required List<CompactionOperationRecord> operations,
    required CompactionAnchorLookup lookup,
    required int? firstRowId,
    required int? lastRowId,
    required int Function(int anchorRowId) insertionRank,
  }) {
    if (operations.isEmpty || firstRowId == null || lastRowId == null) {
      return CompactionHistoryVisibility.empty;
    }
    var visibleCount = 0;
    CompactionOperationRecord? latest;
    var latestRank = -1;
    for (final operation in operations) {
      final anchor = resolveWith(operation, lookup);
      if (anchor < firstRowId || anchor > lastRowId) continue;
      visibleCount++;
      final rank = insertionRank(anchor);
      if (rank >= latestRank) {
        latest = operation;
        latestRank = rank;
      }
    }
    return CompactionHistoryVisibility(
      visibleCount: visibleCount,
      latest: latest,
    );
  }

  /// The compaction lifecycle row that would appear last on a full-history
  /// page, matching the reversed scan in `SessionShowCommand._latestCompaction`.
  static CompactionOperationRecord? latestVisible({
    required List<CompactionOperationRecord> operations,
    required List<PersistedMessage> persistedMessages,
  }) {
    if (operations.isEmpty || persistedMessages.isEmpty) return null;
    return visibility(
      operations: operations,
      lookup: _PersistedMessageAnchorLookup(persistedMessages),
      firstRowId: persistedMessages.first.rowId,
      lastRowId: persistedMessages.last.rowId,
      insertionRank: (anchorRowId) =>
          _insertionRank(anchorRowId, persistedMessages),
    ).latest;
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

final class _PersistedMessageAnchorLookup implements CompactionAnchorLookup {
  final List<PersistedMessage> _persistedMessages;

  const _PersistedMessageAnchorLookup(this._persistedMessages);

  @override
  bool containsRowId(int rowId) =>
      _persistedMessages.any((entry) => entry.rowId == rowId);

  @override
  int? rowIdByFingerprintOccurrence({
    required String fingerprint,
    required int occurrence,
  }) {
    var seen = 0;
    for (final entry in _persistedMessages) {
      if (CompactionMessageAnchor.fingerprint(entry.message) != fingerprint) {
        continue;
      }
      seen++;
      if (seen == occurrence) return entry.rowId;
    }
    return null;
  }
}
