part of 'timeline_apply_plan.dart';

class _SnapshotEventIndex {
  const _SnapshotEventIndex.root(this._overrides)
    : base = null,
      entries = _overrides.length,
      hasDuplicates = false;

  const _SnapshotEventIndex.child({
    required _SnapshotEventIndex this.base,
    required Map<String, int> overrides,
    required this.entries,
    required this.hasDuplicates,
  }) : _overrides = overrides;

  final _SnapshotEventIndex? base;
  final Map<String, int> _overrides;
  final int entries;
  final bool hasDuplicates;

  bool get isEmpty => entries == 0;

  bool containsKey(String id) {
    _SnapshotEventIndex? node = this;
    while (node != null) {
      if (node._overrides.containsKey(id)) return true;
      node = node.base;
    }
    return false;
  }

  int? operator [](String id) {
    _SnapshotEventIndex? node = this;
    while (node != null) {
      final value = node._overrides[id];
      if (value != null) return value;
      node = node.base;
    }
    return null;
  }
}

final Expando<_SnapshotEventIndex> _snapshotEventIndexCache =
    Expando<_SnapshotEventIndex>();

_SnapshotEventIndex _buildEventIndex(
  TimelineSnapshot<CanonicalEvent> snapshot,
  TimelineApplyWork work, {
  required bool isPrevious,
}) {
  final positions = <String, int>{};
  var hasDuplicates = false;
  var scans = 0;
  for (var index = 0; index < snapshot.length; index++) {
    scans += 1;
    final id = snapshot[index].id;
    if (positions.containsKey(id)) {
      hasDuplicates = true;
    } else {
      positions[id] = index;
    }
  }
  work.eventIdIndexBuilds += 1;
  work.eventIdIndexScans += scans;
  work.eventIdIndexEntries += positions.length;
  work.allocationEntries += positions.length;
  if (isPrevious) {
    work.previousIdSetRebuilt = true;
    work.previousIdSetSize = positions.length;
  }
  final index = _SnapshotEventIndex.root(positions);
  return hasDuplicates
      ? _SnapshotEventIndex.child(
          base: index,
          overrides: positions,
          entries: positions.length,
          hasDuplicates: true,
        )
      : index;
}

_SnapshotEventIndex _eventIndexFor(
  TimelineSnapshot<CanonicalEvent> snapshot,
  TimelineApplyWork work, {
  required bool isPrevious,
}) {
  final cached = _snapshotEventIndexCache[snapshot];
  if (cached != null) {
    work.eventIdIndexReuses += 1;
    if (isPrevious) work.previousIdSetSize = cached.entries;
    return cached;
  }
  final built = _buildEventIndex(snapshot, work, isPrevious: isPrevious);
  _snapshotEventIndexCache[snapshot] = built;
  return built;
}

_SnapshotEventIndex _extendEventIndex(
  _SnapshotEventIndex previous,
  TimelineSnapshot<CanonicalEvent> nextEvents,
  int oldLength,
  TimelineApplyWork work,
) {
  final overrides = <String, int>{};
  var hasDuplicates = previous.hasDuplicates;
  for (var index = oldLength; index < nextEvents.length; index++) {
    final id = nextEvents[index].id;
    if (previous.containsKey(id) || overrides.containsKey(id)) {
      hasDuplicates = true;
      continue;
    }
    overrides[id] = index;
  }
  if (overrides.isNotEmpty) {
    work.eventIdIndexExtends += 1;
    work.eventIdIndexEntries += overrides.length;
    work.allocationEntries += overrides.length;
  }
  return _SnapshotEventIndex.child(
    base: previous,
    overrides: overrides,
    entries: previous.entries + overrides.length,
    hasDuplicates: hasDuplicates,
  );
}

void _attachEventIndexForNext({
  required TimelineSnapshot<CanonicalEvent> previousEvents,
  required TimelineSnapshot<CanonicalEvent> nextEvents,
  required TimelineFastPath fastPath,
  required TimelineApplyWork work,
}) {
  if (identical(previousEvents, nextEvents)) return;
  if (_snapshotEventIndexCache[nextEvents] != null) return;
  final previousIndex = _snapshotEventIndexCache[previousEvents];
  if (fastPath == TimelineFastPath.sameIdUpdate && previousIndex != null) {
    _snapshotEventIndexCache[nextEvents] = previousIndex;
    return;
  }
  if (fastPath == TimelineFastPath.newItemAppend && previousIndex != null) {
    _snapshotEventIndexCache[nextEvents] = _extendEventIndex(
      previousIndex,
      nextEvents,
      previousEvents.length,
      work,
    );
    return;
  }
  if (fastPath == TimelineFastPath.fullFallback) {
    _snapshotEventIndexCache[nextEvents] = _buildEventIndex(
      nextEvents,
      work,
      isPrevious: false,
    );
  }
}

class _ItemIndexResult {
  const _ItemIndexResult(this.positions);
  final _ItemIndexView? positions;
}

class _ItemIndexView {
  const _ItemIndexView.root(this._overrides, this.entries)
    : base = null,
      hasDuplicates = false;

  const _ItemIndexView.child({
    required _ItemIndexView this.base,
    required Map<String, _CanonicalEventPosition> overrides,
    required this.entries,
    required this.hasDuplicates,
  }) : _overrides = overrides;

  final _ItemIndexView? base;
  final Map<String, _CanonicalEventPosition> _overrides;
  final int entries;
  final bool hasDuplicates;

  bool get isEmpty => entries == 0;

  bool containsKey(String id) {
    _ItemIndexView? node = this;
    while (node != null) {
      if (node._overrides.containsKey(id)) return true;
      node = node.base;
    }
    return false;
  }

  _CanonicalEventPosition? operator [](String id) {
    _ItemIndexView? node = this;
    while (node != null) {
      final value = node._overrides[id];
      if (value != null) return value;
      node = node.base;
    }
    return null;
  }
}

final Expando<_ItemIndexResult> _itemIndexCache = Expando<_ItemIndexResult>();

/// Owned lookup from canonical event id to (item index, member index), cached
/// per previous-items object and extended across fast-path revisions. Alias
/// `eventId`s are ignored; duplicate canonical ids invalidate the index so
/// callers fall back rather than guessing.
_ItemIndexResult _itemIndexFor(
  List<ConversationTimelineItem> items,
  TimelineApplyWork work,
) {
  final cached = _itemIndexCache[items];
  if (cached != null) {
    work.itemIndexReuses += 1;
    final positions = cached.positions;
    if (positions != null) work.canonicalIndexEntries = positions.entries;
    return cached;
  }
  final result = _buildItemIndex(items, work);
  _itemIndexCache[items] = result;
  return result;
}

_ItemIndexResult _buildItemIndex(
  List<ConversationTimelineItem> items,
  TimelineApplyWork work,
) {
  final positions = <String, _CanonicalEventPosition>{};
  var duplicate = false;
  var scans = 0;
  for (var itemIndex = 0; itemIndex < items.length; itemIndex++) {
    final item = items[itemIndex];
    for (var memberIndex = 0; memberIndex < item.events.length; memberIndex++) {
      scans += 1;
      final id = item.events[memberIndex].id;
      if (positions.containsKey(id)) {
        duplicate = true;
        break;
      }
      positions[id] = _CanonicalEventPosition(itemIndex, memberIndex);
    }
    if (duplicate) break;
  }
  work.itemIndexBuilds += 1;
  work.itemIndexScans += scans;
  if (duplicate) {
    return const _ItemIndexResult(null);
  }
  work.itemIndexEntries += positions.length;
  work.canonicalIndexEntries = positions.length;
  work.allocationEntries += positions.length;
  return _ItemIndexResult(_ItemIndexView.root(positions, positions.length));
}

void _attachItemIndexForNext({
  required List<ConversationTimelineItem> previousItems,
  required List<ConversationTimelineItem> nextItems,
  required TimelineFastPath fastPath,
  required int appendChangedStart,
  required TimelineApplyWork work,
}) {
  if (identical(previousItems, nextItems)) return;
  if (previousItems is! TimelineSnapshot<ConversationTimelineItem>) return;
  if (nextItems is! TimelineSnapshot<ConversationTimelineItem>) return;
  if (_itemIndexCache[nextItems] != null) return;
  final previousLookup = _itemIndexCache[previousItems]?.positions;
  if (previousLookup == null) {
    _itemIndexCache[nextItems] = _buildItemIndex(nextItems, work);
    return;
  }
  if (fastPath == TimelineFastPath.sameIdUpdate) {
    _itemIndexCache[nextItems] = _ItemIndexResult(previousLookup);
    return;
  }
  if (fastPath == TimelineFastPath.newItemAppend && appendChangedStart >= 0) {
    final overrides = <String, _CanonicalEventPosition>{};
    var newEntries = 0;
    for (
      var itemIndex = appendChangedStart;
      itemIndex < nextItems.length;
      itemIndex++
    ) {
      final item = nextItems[itemIndex];
      for (var memberIndex = 0; memberIndex < item.events.length; memberIndex++) {
        final id = item.events[memberIndex].id;
        overrides[id] = _CanonicalEventPosition(itemIndex, memberIndex);
        if (!previousLookup.containsKey(id)) newEntries += 1;
      }
    }
    work.itemIndexExtends += 1;
    work.itemIndexEntries += newEntries;
    work.allocationEntries += overrides.length;
    _itemIndexCache[nextItems] = _ItemIndexResult(
      _ItemIndexView.child(
        base: previousLookup,
        overrides: overrides,
        entries: previousLookup.entries + newEntries,
        hasDuplicates: previousLookup.hasDuplicates,
      ),
    );
  }
}

class _CanonicalEventPosition {
  const _CanonicalEventPosition(this.itemIndex, this.memberIndex);
  final int itemIndex;
  final int memberIndex;
}

