import 'package:flutter/foundation.dart' show kReleaseMode;
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/timeline_snapshot.dart';
import 'package:sanad_client/features/conversations/presentation/utils/conversation_timeline_projection.dart';

/// Labels for the apply path that produced a plan.
enum TimelineFastPath {
  unchanged,
  sameIdUpdate,
  newItemAppend,
  fullFallback,
}

/// Reason a publication fell back to full projection, or `null` when a
/// proof-gated fast path was taken.
class TimelineFallbackReason {
  static const String lineageMismatch = 'lineageMismatch';
  static const String firstProjection = 'firstProjection';
  static const String idChange = 'idChange';
  static const String duplicateIds = 'duplicateIds';
  static const String interiorInsert = 'interiorInsert';
  static const String removal = 'removal';
  static const String reorder = 'reorder';
  static const String prepend = 'prepend';
  static const String historyReplace = 'historyReplace';
  static const String multiSpan = 'multiSpan';
  static const String hiddenAskUserBoundary = 'hiddenAskUserBoundary';
  static const String unprovenGrouping = 'unprovenGrouping';
  static const String ambiguousIds = 'ambiguousIds';
  static const String legacyArm = 'legacyArm';
}

/// Compile-time benchmark-only legacy path. Default off and forced off in
/// release builds; when enabled, every publication takes the full projection
/// fallback instead of proof-gated fast paths.
const bool kTimelineLegacyBenchmarkArm =
    !kReleaseMode &&
    bool.fromEnvironment('SANAD_TIMELINE_BENCH_LEGACY');

/// Real work recorded by one apply-plan computation.
class TimelineApplyWork {
  int projectedEventCount = 0;
  bool previousIdSetRebuilt = false;
  bool previousItemMapRebuilt = false;
  int previousIdSetSize = 0;
  int previousItemMapSize = 0;
  int snapshotDirectoryCopies = 0;
  int snapshotElementCopies = 0;
  int itemSnapshotDirectoryCopies = 0;
  int itemSnapshotElementCopies = 0;
  int comparedDirectoryEntries = 0;
  int comparedElementEntries = 0;
  int replayRootScanVisits = 0;
  int runningScanVisits = 0;
  int anchorScanVisits = 0;
  int canonicalIndexEntries = 0;
  int eventIdIndexBuilds = 0;
  int eventIdIndexEntries = 0;
  int eventIdIndexScans = 0;
  int eventIdIndexReuses = 0;
  int eventIdIndexExtends = 0;
  int itemIndexBuilds = 0;
  int itemIndexEntries = 0;
  int itemIndexScans = 0;
  int itemIndexReuses = 0;
  int itemIndexExtends = 0;
  int allocationEntries = 0;
  int nextSnapshotLogicalDirectoryEntries = 0;
  int itemSnapshotLogicalDirectoryEntries = 0;
  int previousItemLookupEntries = 0;
  int toolGroupBuilds = 0;
  int memberCopyEntries = 0;
  int toolSummaryMemberVisits = 0;
  int projectionClassificationVisits = 0;
  TimelineFastPath fastPath = TimelineFastPath.fullFallback;
  String? fallbackReason;
}

/// Result of one lineage-aware timeline application.
class TimelineApplyPlan {
  const TimelineApplyPlan({
    required this.items,
    required this.work,
    required this.appendedNewEvents,
    required this.containsNewUserMessage,
    required this.containsNewAgentEvent,
    required this.newUserIndex,
    required this.openAnchorIndex,
    required this.anchorRemapped,
    required this.anchorBecameAvailable,
    required this.runningEventCount,
    required this.latestReplayableRootIndex,
    required this.replayableRootScanVisits,
  });

  final List<ConversationTimelineItem> items;
  final TimelineApplyWork work;
  final List<CanonicalEvent> appendedNewEvents;
  final bool containsNewUserMessage;
  final bool containsNewAgentEvent;
  final int newUserIndex;
  final int openAnchorIndex;
  final bool anchorRemapped;
  final bool anchorBecameAvailable;
  final int runningEventCount;
  final int latestReplayableRootIndex;
  final int replayableRootScanVisits;
}

/// Adopts [values] as an immutable snapshot when it is still a plain list.
/// Callers pass the view's stable lineage token so repeated adoption reuses
/// the same lineage.
TimelineSnapshot<T> adoptTimelineSnapshot<T>(List<T> values, Object lineage) =>
    values is TimelineSnapshot<T>
        ? values
        : TimelineSnapshot<T>.fromList(values, lineage: lineage);

/// Projection role predicate shared with the full projector.
bool isHiddenReasoning(CanonicalEvent event) =>
    event.kind == EventKind.reasoning;

bool isRunningAskUser(CanonicalEvent event) =>
    event.kind == EventKind.toolCall &&
    event.toolName == 'system_ask_user' &&
    event.status == EventStatus.running;

/// Whether two events have the same single-item projection role for an
/// in-place same-id replacement.
bool hasSameVisibleRole(CanonicalEvent previous, CanonicalEvent next) {
  if (previous.id != next.id) return false;
  if (previous.kind != next.kind) return false;
  if (isHiddenReasoning(previous) || isHiddenReasoning(next)) {
    return isHiddenReasoning(previous) && isHiddenReasoning(next);
  }
  if (previous.kind == EventKind.toolCall) {
    if (isRunningAskUser(previous) || isRunningAskUser(next)) {
      // Ask-user visibility or boundary changes are never same-role updates.
      return false;
    }
    if (previous.toolName != next.toolName) return false;
  }
  return true;
}

/// Optional diagnostic sink for owning-boundary apply work. Production leaves
/// this null; tests and benchmark harnesses observe plans without altering the
/// view API or shipping behavior.
typedef TimelineApplyObserver = void Function(TimelineApplyPlan plan);
TimelineApplyObserver? timelineApplyPlanObserver;

/// Computes the apply plan for a publication.
///
/// Fast paths are proof-gated; every unproved change records a fallback
/// reason and projects from the exact full path.
TimelineApplyPlan buildTimelineApplyPlan({
  required TimelineSnapshot<CanonicalEvent> previousEvents,
  required TimelineSnapshot<CanonicalEvent> nextEvents,
  required List<ConversationTimelineItem> previousItems,
  required int openAnchorIndex,
  required bool isOpeningSession,
  required bool isHistoricalAppend,
  required bool hasNewerHistory,
  required String? savedAnchorEventId,
  required bool anchorPresentBefore,
  required bool activityEligible,
  required bool includeActivityItem,
  int? previousRunningEventCount,
  TimelineWorkRecorder? workRecorder,
}) {
  final work = TimelineApplyWork();
  final diff = nextEvents.diffFrom(previousEvents);
  work.comparedDirectoryEntries = diff.comparedDirectoryEntries;
  work.comparedElementEntries = diff.comparedElementEntries;
  final spans = diff.changedSpans;

  final previousWasEmpty = previousEvents.isEmpty;
  final anchorPresentAfter = savedAnchorEventId != null &&
      _snapshotContainsAnchor(nextEvents, savedAnchorEventId);
  if (!anchorPresentAfter && savedAnchorEventId != null) {
    work.anchorScanVisits = nextEvents.length;
  }
  final anchorBecameAvailable =
      savedAnchorEventId != null && !anchorPresentBefore && anchorPresentAfter;

  final legacyArm = kTimelineLegacyBenchmarkArm;
  // Unchanged content: reuse previous items by identity, no scans or copies.
  if (!legacyArm && spans.isEmpty && previousEvents.length == nextEvents.length) {
    work.fastPath = TimelineFastPath.unchanged;
    final running = previousRunningEventCount ?? _countRunning(nextEvents, work);
    final replayRoot = _latestReplayableRootIndex(
      nextEvents,
      hasNewerHistory,
      work,
    );
    _recordSnapshotWork(work, nextEvents, previousItems);
    if (!identical(previousEvents, nextEvents)) {
      final cached = _snapshotEventIndexCache[previousEvents];
      if (cached != null) _snapshotEventIndexCache[nextEvents] = cached;
    }
    return TimelineApplyPlan(
      items: previousItems,
      work: work,
      appendedNewEvents: const <CanonicalEvent>[],
      containsNewUserMessage: false,
      containsNewAgentEvent: false,
      newUserIndex: -1,
      openAnchorIndex: openAnchorIndex,
      anchorRemapped: false,
      anchorBecameAvailable: anchorBecameAvailable,
      runningEventCount: running,
      latestReplayableRootIndex: replayRoot,
      replayableRootScanVisits: work.replayRootScanVisits,
    );
  }

  // Classify single-span edits. Edits are gated on compatible lineage and
  // live publication intent; historical pages and fresh owners always take
  // the exact full fallback.
  String? fallbackReason;
  var fastPath = TimelineFastPath.fullFallback;
  var fastPathRunningDelta = 0;
  if (legacyArm) {
    fallbackReason = TimelineFallbackReason.legacyArm;
  } else if (spans.isNotEmpty && !diff.compatibleLineage) {
    fallbackReason = TimelineFallbackReason.lineageMismatch;
  } else if (spans.isNotEmpty && isHistoricalAppend) {
    fallbackReason = TimelineFallbackReason.historyReplace;
  } else if (spans.isEmpty) {
    fallbackReason = TimelineFallbackReason.lineageMismatch;
  } else if (spans.length > 1) {
    fallbackReason = TimelineFallbackReason.multiSpan;
  } else {
    final span = spans.single;
    if (span.oldLength == span.newLength && span.oldLength > 0) {
      final sameIds = _sameIdSpan(previousEvents, nextEvents, span);
      final previousIndex = _eventIndexFor(
        previousEvents,
        work,
        isPrevious: true,
      );
      final duplicate = previousIndex.hasDuplicates ||
          _hasDuplicateIdsInSpan(nextEvents, span);
      if (sameIds && !duplicate) {
        var rolesOk = true;
        var runningDelta = 0;
        for (var offset = 0; offset < span.oldLength; offset++) {
          final oldEvent = previousEvents[span.oldStart + offset];
          final newEvent = nextEvents[span.newStart + offset];
          if (!hasSameVisibleRole(oldEvent, newEvent)) {
            rolesOk = false;
            break;
          }
          runningDelta +=
              (newEvent.status == EventStatus.running ? 1 : 0) -
              (oldEvent.status == EventStatus.running ? 1 : 0);
          if (isHiddenReasoning(oldEvent)) {
            work.projectedEventCount += 1;
          } else if (oldEvent.kind == EventKind.toolCall) {
            // Group membership changes are unproved without a full walk; only
            // allow member replacement inside an existing group.
            if (!_isToolMemberInPrevious(previousItems, oldEvent.id) &&
                !_isSingleToolItem(previousItems, oldEvent.id)) {
              rolesOk = false;
              break;
            }
            work.projectedEventCount += 1;
          } else {
            work.projectedEventCount += 1;
          }
        }
        if (rolesOk) {
          fastPath = TimelineFastPath.sameIdUpdate;
          fastPathRunningDelta = runningDelta;
        } else {
          fallbackReason = TimelineFallbackReason.idChange;
        }
      } else if (!sameIds) {
        fallbackReason = TimelineFallbackReason.idChange;
      } else {
        fallbackReason = TimelineFallbackReason.duplicateIds;
      }
    } else if (span.oldLength == 0 && span.oldEnd == previousEvents.length) {
      // Pure append: reuse the snapshot-owned id lookup to prove uniqueness
      // across the prior owner and the appended batch.
      final previousIndex = _eventIndexFor(
        previousEvents,
        work,
        isPrevious: true,
      );
      var duplicate = previousIndex.hasDuplicates;
      final seenBatchIds = <String>{};
      var appendDelta = 0;
      for (var index = span.newStart; index < span.newEnd; index++) {
        final event = nextEvents[index];
        if (event.status == EventStatus.running) appendDelta += 1;
        if (duplicate) continue;
        if (previousIndex.containsKey(event.id) ||
            !seenBatchIds.add(event.id)) {
          duplicate = true;
        }
      }
      work.allocationEntries += seenBatchIds.length;
      if (duplicate) {
        fallbackReason = TimelineFallbackReason.duplicateIds;
      } else if (isHiddenAskUserAtBoundary(previousItems, nextEvents, span)) {
        fallbackReason = TimelineFallbackReason.hiddenAskUserBoundary;
      } else {
        fastPath = TimelineFastPath.newItemAppend;
        fastPathRunningDelta = appendDelta;
      }
    } else if (span.newLength == 0) {
      fallbackReason = TimelineFallbackReason.removal;
    } else if (span.oldLength < span.newLength && span.oldStart > 0) {
      fallbackReason = TimelineFallbackReason.interiorInsert;
    } else if (span.oldLength > 0 && span.newLength > 0) {
      fallbackReason = TimelineFallbackReason.idChange;
    } else {
      fallbackReason = TimelineFallbackReason.historyReplace;
    }
  }

  // New ids for reveal/animation are computed only by the full projection
  // fallback where legacy id-membership rules apply, and never inferred from
  // index shape on unproved same-length edits.
  List<CanonicalEvent> appended = const <CanonicalEvent>[];
  var newUserIndex = -1;
  var containsNewUser = false;
  var containsNewAgent = false;
  List<ConversationTimelineItem> items = previousItems;
  var anchorRemapped = false;
  var nextAnchorIndex = openAnchorIndex;
  var appendChangedStart = -1;

  if (fastPath == TimelineFastPath.sameIdUpdate) {
    final updated = _applySameIdUpdate(
      previousItems: previousItems,
      previousEvents: previousEvents,
      nextEvents: nextEvents,
      span: spans.single,
      work: work,
    );
    if (updated == null) {
      fastPath = TimelineFastPath.fullFallback;
      fallbackReason = TimelineFallbackReason.ambiguousIds;
    } else {
      items = updated;
    }
  }

  if (fastPath == TimelineFastPath.newItemAppend) {
    final outcome = _applyAppend(
      previousItems: previousItems,
      previousEvents: previousEvents,
      nextEvents: nextEvents,
      previousWasEmpty: previousWasEmpty,
      isHistoricalAppend: isHistoricalAppend,
      work: work,
    );
    if (outcome == null) {
      fastPath = TimelineFastPath.fullFallback;
      fallbackReason = TimelineFallbackReason.unprovenGrouping;
    } else {
      final span = spans.single;
      items = outcome.items;
      appendChangedStart = outcome.changedStartIndex;
      if (!isHistoricalAppend) {
        for (var index = span.newStart; index < span.newEnd; index++) {
          final event = nextEvents[index];
          appended = [...appended, event];
          if (event.kind == EventKind.userMessage) {
            newUserIndex = index;
            containsNewUser = true;
          } else {
            containsNewAgent = true;
          }
        }
      }
    }
  }

  if (fastPath == TimelineFastPath.fullFallback) {
    work.fallbackReason = legacyArm
        ? TimelineFallbackReason.legacyArm
        : fallbackReason ?? TimelineFallbackReason.firstProjection;
    work.fastPath = TimelineFastPath.fullFallback;
    final previousSnapshotItems = previousItems;
    final projectionRecorder = workRecorder ?? TimelineWorkRecorder();
    final nextItems = projectConversationTimeline(
      nextEvents,
      previousItems: previousSnapshotItems,
      activityEligible: activityEligible,
      includeActivityItem: includeActivityItem,
      recorder: projectionRecorder,
    );
    final previousItemLineage =
        previousItems is TimelineSnapshot<ConversationTimelineItem>
        ? previousItems.lineage
        : Object();
    final previousItemRevision =
        previousItems is TimelineSnapshot<ConversationTimelineItem>
        ? previousItems.revision
        : 0;
    final TimelineSnapshot<ConversationTimelineItem> projectedSnapshot =
        nextItems is TimelineSnapshot<ConversationTimelineItem>
        ? nextItems
        : TimelineSnapshot<ConversationTimelineItem>.fromList(
            nextItems,
            lineage: previousItemLineage,
            revision: previousItemRevision + 1,
          );
    items = projectedSnapshot;
    work.allocationEntries +=
        projectedSnapshot.length + projectedSnapshot.directoryCopyEntries;
    work.projectedEventCount = projectionRecorder.projectedEventCount;
    work.projectionClassificationVisits += projectionRecorder.classificationVisits;
    work.previousItemLookupEntries += projectionRecorder.previousItemLookupEntries;
    work.toolGroupBuilds += projectionRecorder.toolGroupBuilds;
    work.memberCopyEntries += projectionRecorder.memberCopyEntries;
    work.toolSummaryMemberVisits += projectionRecorder.toolSummaryMemberVisits;
    work.previousItemMapRebuilt = previousItems.isNotEmpty;
    work.previousItemMapSize = previousItems.length;
    work.allocationEntries += previousItems.length;
    final previousIndex = _eventIndexFor(
      previousEvents,
      work,
      isPrevious: true,
    );
    final lastExistingIndex = previousIndex.isEmpty
        ? -1
        : nextEvents.lastIndexWhere(
            (event) => previousIndex.containsKey(event.id),
          );
    final collected = <CanonicalEvent>[];
    for (var index = lastExistingIndex + 1; index < nextEvents.length; index++) {
      final event = nextEvents[index];
      if (!previousIndex.containsKey(event.id)) collected.add(event);
    }
    if (isHistoricalAppend) {
      appended = const <CanonicalEvent>[];
    } else {
      appended = collected;
      containsNewUser = appended.any((e) => e.kind == EventKind.userMessage);
      containsNewAgent = appended.any((e) => e.kind != EventKind.userMessage);
      if (containsNewUser) {
        newUserIndex = nextEvents.lastIndexWhere(
          (event) => !previousIndex.containsKey(event.id) && event.kind == EventKind.userMessage,
        );
      }
    }
    // Anchor remap uses baseline item-id/event-id lookup.
    if (!isOpeningSession && items.isNotEmpty) {
      final anchorIds = openAnchorIndex >= 0 && openAnchorIndex < previousItems.length
          ? previousItems[openAnchorIndex].events.map((event) => event.id).toSet()
          : const <String>{};
      if (anchorIds.isNotEmpty) {
        final projectedAnchor = items.indexWhere(
          (item) => item.events.any((event) => anchorIds.contains(event.id)),
        );
        final resolved = projectedAnchor >= 0
            ? projectedAnchor
            : openAnchorIndex.clamp(0, items.length - 1).toInt();
        anchorRemapped = resolved != openAnchorIndex;
        nextAnchorIndex = resolved;
      }
    }
  } else if (!isOpeningSession) {
    // Fast paths retain the anchor when the item containing it kept its index.
    if (openAnchorIndex >= 0 && openAnchorIndex < previousItems.length) {
      final anchorItem = previousItems[openAnchorIndex];
      if (openAnchorIndex < items.length &&
          _itemPreservedAnchor(anchorItem, items[openAnchorIndex])) {
        nextAnchorIndex = openAnchorIndex;
      } else {
        final remapped = items.indexWhere(
          (item) => item.id == anchorItem.id,
        );
        if (remapped >= 0) {
          nextAnchorIndex = remapped;
          anchorRemapped = remapped != openAnchorIndex;
        } else {
          nextAnchorIndex = openAnchorIndex.clamp(0, items.length - 1).toInt();
          anchorRemapped = true;
        }
      }
    }
  }

  final int running;
  if (fastPath == TimelineFastPath.fullFallback) {
    running = _countRunning(nextEvents, work);
  } else if (previousRunningEventCount != null) {
    running = previousRunningEventCount + fastPathRunningDelta;
  } else {
    running = _countRunning(nextEvents, work);
  }
  final replayRoot = _latestReplayableRootIndex(nextEvents, hasNewerHistory, work);

  work.fastPath = fastPath;
  work.fallbackReason = fastPath == TimelineFastPath.fullFallback ? work.fallbackReason : null;
  _recordSnapshotWork(work, nextEvents, items);
  _attachEventIndexForNext(
    previousEvents: previousEvents,
    nextEvents: nextEvents,
    fastPath: fastPath,
    work: work,
  );
  _attachItemIndexForNext(
    previousItems: previousItems,
    nextItems: items,
    fastPath: fastPath,
    appendChangedStart: appendChangedStart,
    work: work,
  );
  final plan = TimelineApplyPlan(
    items: items,
    work: work,
    appendedNewEvents: appended,
    containsNewUserMessage: containsNewUser,
    containsNewAgentEvent: containsNewAgent,
    newUserIndex: newUserIndex,
    openAnchorIndex: nextAnchorIndex,
    anchorRemapped: anchorRemapped,
    anchorBecameAvailable: anchorBecameAvailable,
    runningEventCount: running,
    latestReplayableRootIndex: replayRoot,
    replayableRootScanVisits: work.replayRootScanVisits,
  );
  timelineApplyPlanObserver?.call(plan);
  return plan;
}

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

void _recordSnapshotWork(
  TimelineApplyWork work,
  TimelineSnapshot<CanonicalEvent> nextEvents,
  List<ConversationTimelineItem> items,
) {
  work.nextSnapshotLogicalDirectoryEntries = nextEvents.directoryCopyEntries;
  work.snapshotDirectoryCopies = nextEvents.directoryCopyEntries;
  work.snapshotElementCopies = nextEvents.elementCopyEntries;
  if (items is TimelineSnapshot<ConversationTimelineItem>) {
    work.itemSnapshotLogicalDirectoryEntries = items.directoryCopyEntries;
    work.itemSnapshotDirectoryCopies = items.directoryStagingEntries;
    work.itemSnapshotElementCopies = items.elementCopyEntries;
  }
}

bool _snapshotContainsAnchor(
  TimelineSnapshot<CanonicalEvent> events,
  String anchorId,
) {
  for (final event in events) {
    if (event.id == anchorId || event.eventId == anchorId) return true;
  }
  return false;
}

bool _sameIdSpan(
  TimelineSnapshot<CanonicalEvent> previous,
  TimelineSnapshot<CanonicalEvent> next,
  TimelineSpan span,
) {
  for (var offset = 0; offset < span.oldLength; offset++) {
    if (previous[span.oldStart + offset].id != next[span.newStart + offset].id) {
      return false;
    }
  }
  return true;
}

bool _hasDuplicateIdsInSpan(
  TimelineSnapshot<CanonicalEvent> next,
  TimelineSpan span,
) {
  final seen = <String>{};
  for (var index = span.newStart; index < span.newEnd; index++) {
    if (!seen.add(next[index].id)) return true;
  }
  return false;
}

bool _isToolMemberInPrevious(
  List<ConversationTimelineItem> items,
  String eventId,
) {
  for (final item in items) {
    if (item.isToolGroup && item.containsEventId(eventId)) return true;
  }
  return false;
}

bool _isSingleToolItem(List<ConversationTimelineItem> items, String eventId) {
  for (final item in items) {
    if (!item.isToolGroup && !item.containsEventId(eventId)) continue;
    if (!item.isToolGroup &&
        item.events.length == 1 &&
        item.events.first.kind == EventKind.toolCall &&
        item.events.first.toolName != 'system_ask_user') {
      return true;
    }
  }
  return false;
}

bool isHiddenAskUserAtBoundary(
  List<ConversationTimelineItem> previousItems,
  TimelineSnapshot<CanonicalEvent> next,
  TimelineSpan span,
) {
  // Any appended hidden ask-user only creates an item when it is not running;
  // running ask-user is hidden but still closes a tool run, so appending after
  // an open tool group is not a simple item append.
  var previousEndsWithTool = false;
  if (previousItems.isNotEmpty) {
    final last = previousItems.last;
    previousEndsWithTool = last.events.isNotEmpty &&
        last.events.last.kind == EventKind.toolCall &&
        last.events.last.toolName != 'system_ask_user';
  }
  for (var index = span.newStart; index < span.newEnd; index++) {
    final event = next[index];
    if (event.kind == EventKind.toolCall) {
      if (isRunningAskUser(event)) {
        if (previousEndsWithTool) return true;
        previousEndsWithTool = false;
      } else {
        previousEndsWithTool = true;
      }
    } else if (event.kind != EventKind.reasoning) {
      previousEndsWithTool = false;
    }
  }
  return false;
}

List<ConversationTimelineItem>? _applySameIdUpdate({
  required List<ConversationTimelineItem> previousItems,
  required TimelineSnapshot<CanonicalEvent> previousEvents,
  required TimelineSnapshot<CanonicalEvent> nextEvents,
  required TimelineSpan span,
  required TimelineApplyWork work,
}) {
  final base = previousItems is TimelineSnapshot<ConversationTimelineItem>
      ? previousItems
      : TimelineSnapshot<ConversationTimelineItem>.fromList(
          previousItems,
          lineage: Object(),
        );
  final index = _itemIndexFor(base, work).positions;
  if (index == null) return null;
  var items = base;
  for (var offset = 0; offset < span.oldLength; offset++) {
    final oldEvent = previousEvents[span.oldStart + offset];
    final newEvent = nextEvents[span.newStart + offset];
    if (isHiddenReasoning(oldEvent)) continue;
    if (identical(oldEvent, newEvent)) continue;
    final position = index[oldEvent.id];
    if (position == null) return null;
    final itemIndex = position.itemIndex;
    final item = items[itemIndex];
    if (item.isToolGroup) {
      if (position.memberIndex >= item.events.length ||
          item.events[position.memberIndex].id != oldEvent.id) {
        return null;
      }
      final members = <CanonicalEvent>[];
      for (var memberIndex = 0;
          memberIndex < item.events.length;
          memberIndex++) {
        members.add(
          memberIndex == position.memberIndex
              ? newEvent
              : item.events[memberIndex],
        );
        work.toolSummaryMemberVisits += 1;
      }
      work.toolGroupBuilds += 1;
      work.memberCopyEntries += members.length;
      items = items.replaceAt(
        itemIndex,
        ConversationTimelineItem.toolGroup(members),
      );
      continue;
    }
    if (item.events.length != 1 ||
        position.memberIndex != 0 ||
        item.events.first.id != oldEvent.id ||
        item.id != newEvent.id) {
      return null;
    }
    items = items.replaceAt(
      itemIndex,
      ConversationTimelineItem.event(newEvent),
    );
  }
  return items;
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

class _AppendOutcome {
  const _AppendOutcome(this.items, this.changedStartIndex);
  final List<ConversationTimelineItem> items;
  final int changedStartIndex;
}

_AppendOutcome? _applyAppend({
  required List<ConversationTimelineItem> previousItems,
  required TimelineSnapshot<CanonicalEvent> previousEvents,
  required TimelineSnapshot<CanonicalEvent> nextEvents,
  required bool previousWasEmpty,
  required bool isHistoricalAppend,
  required TimelineApplyWork work,
}) {
  // Tail-group state comes from the previous projected item tail; the
  // previous projection already carries its trailing group as one item.
  final baseItems = previousItems is TimelineSnapshot<ConversationTimelineItem>
      ? previousItems
      : TimelineSnapshot<ConversationTimelineItem>.fromList(
          previousItems,
          lineage: Object(),
        );
  final openRun = _openTrailingToolRun(previousEvents);
  var trailingTools = <CanonicalEvent>[];
  var prefixLength = baseItems.length;
  if (openRun.isNotEmpty) {
    if (baseItems.isEmpty) return null;
    final last = baseItems.last;
    final expectedGroup = openRun.length > 1;
    if (last.isToolGroup != expectedGroup ||
        last.events.length != openRun.length) {
      return null;
    }
    for (var index = 0; index < openRun.length; index++) {
      if (!identical(last.events[index], openRun[index])) return null;
    }
    trailingTools = List<CanonicalEvent>.of(openRun);
    work.allocationEntries += trailingTools.length;
    work.memberCopyEntries += trailingTools.length;
    // Replace only the proven open tail; prefix chunks stay shared.
    prefixLength = baseItems.length - 1;
  }
  final appendedItems = <ConversationTimelineItem>[];
  void flushTools() {
    if (trailingTools.isEmpty) return;
    if (trailingTools.length > 1) {
      work.toolGroupBuilds += 1;
      work.memberCopyEntries += trailingTools.length;
    }
    appendedItems.add(
      trailingTools.length > 1
          ? ConversationTimelineItem.toolGroup(trailingTools)
          : ConversationTimelineItem.event(trailingTools.single),
    );
    work.toolSummaryMemberVisits += trailingTools.length;
    trailingTools = <CanonicalEvent>[];
  }

  for (var index = previousEvents.length; index < nextEvents.length; index++) {
    final event = nextEvents[index];
    if (event.kind == EventKind.reasoning) continue;
    final isAskUser =
        event.kind == EventKind.toolCall && event.toolName == 'system_ask_user';
    if (isAskUser) {
      flushTools();
      if (event.status != EventStatus.running) {
        appendedItems.add(ConversationTimelineItem.event(event));
      }
      work.projectedEventCount += 1;
      continue;
    }
    if (event.kind == EventKind.toolCall) {
      trailingTools.add(event);
      work.projectedEventCount += 1;
      continue;
    }
    flushTools();
    appendedItems.add(ConversationTimelineItem.event(event));
    work.projectedEventCount += 1;
  }
  flushTools();
  if (appendedItems.isEmpty) {
    return _AppendOutcome(baseItems, openRun.isNotEmpty ? prefixLength : baseItems.length);
  }
  work.allocationEntries += appendedItems.length;
  final updated = openRun.isNotEmpty
      ? baseItems.replaceSuffix(prefixLength, appendedItems)
      : baseItems.appendAll(appendedItems);
  return _AppendOutcome(
    updated,
    openRun.isNotEmpty ? prefixLength : baseItems.length,
  );
}


/// Canonical open tool run at the tail of [events]: the contiguous ordinary
/// tool calls after the last boundary, skipping reasoning (the only kind the
/// full projector ignores). Any ask-user row closes an earlier run; rows after
/// it start a new open run.
List<CanonicalEvent> _openTrailingToolRun(
  TimelineSnapshot<CanonicalEvent> events,
) {
  final run = <CanonicalEvent>[];
  for (var index = events.length - 1; index >= 0; index--) {
    final event = events[index];
    if (event.kind == EventKind.reasoning) continue;
    if (event.kind == EventKind.toolCall) {
      if (event.toolName == 'system_ask_user') break;
      run.add(event);
      continue;
    }
    break;
  }
  return run.reversed.toList(growable: false);
}

bool _itemPreservedAnchor(
  ConversationTimelineItem previous,
  ConversationTimelineItem current,
) {
  if (identical(previous, current)) return true;
  if (previous.id != current.id) return false;
  if (previous.events.length != current.events.length) return false;
  for (var index = 0; index < previous.events.length; index++) {
    if (!identical(previous.events[index], current.events[index])) return false;
  }
  return true;
}

int _countRunning(
  TimelineSnapshot<CanonicalEvent> events,
  TimelineApplyWork work,
) {
  var count = 0;
  for (final event in events) {
    work.runningScanVisits += 1;
    if (event.status == EventStatus.running) count += 1;
  }
  return count;
}

int _latestReplayableRootIndex(
  TimelineSnapshot<CanonicalEvent> events,
  bool hasNewerHistory,
  TimelineApplyWork work,
) {
  if (hasNewerHistory) return -1;
  // Scan backward through chunks without materializing.
  for (var index = events.length - 1; index >= 0; index--) {
    work.replayRootScanVisits += 1;
    final event = events[index];
    if (event.isReplayableRootTurn) return index;
  }
  return -1;
}
