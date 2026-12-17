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
}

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
  int toolSummaryMembersVisited = 0;
  int canonicalIndexEntries = 0;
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

  // Unchanged content: reuse previous items by identity, no scans or copies.
  if (spans.isEmpty && previousEvents.length == nextEvents.length) {
    work.fastPath = TimelineFastPath.unchanged;
    final running = _countRunning(nextEvents, work);
    final replayRoot = _latestReplayableRootIndex(
      nextEvents,
      hasNewerHistory,
      work,
    );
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
  if (spans.isNotEmpty && !diff.compatibleLineage) {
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
      final duplicate = _hasDuplicateIdsInSpan(nextEvents, span) ||
          _hasDuplicateCanonicalIds(nextEvents);
      if (sameIds && !duplicate) {
        var rolesOk = true;
        for (var offset = 0; offset < span.oldLength; offset++) {
          final oldEvent = previousEvents[span.oldStart + offset];
          final newEvent = nextEvents[span.newStart + offset];
          if (!hasSameVisibleRole(oldEvent, newEvent)) {
            rolesOk = false;
            break;
          }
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
        } else {
          fallbackReason = TimelineFallbackReason.idChange;
        }
      } else if (!sameIds) {
        fallbackReason = TimelineFallbackReason.idChange;
      } else {
        fallbackReason = TimelineFallbackReason.duplicateIds;
      }
    } else if (span.oldLength == 0 && span.oldEnd == previousEvents.length) {
      // Pure append: the old prefix is unchanged by the diff construction.
      var duplicate = false;
      final oldIds = <String>{};
      work.previousIdSetRebuilt = true;
      work.previousItemMapRebuilt = previousItems.isNotEmpty;
      work.previousItemMapSize = previousItems.length;
      for (final event in previousEvents) {
        oldIds.add(event.id);
      }
      work.previousIdSetSize = oldIds.length;
      for (var index = span.newStart; index < span.newEnd; index++) {
        if (oldIds.contains(nextEvents[index].id)) {
          duplicate = true;
          break;
        }
      }
      if (duplicate || _hasDuplicateCanonicalIds(nextEvents)) {
        fallbackReason = TimelineFallbackReason.duplicateIds;
      } else if (isHiddenAskUserAtBoundary(previousItems, nextEvents, span)) {
        fallbackReason = TimelineFallbackReason.hiddenAskUserBoundary;
      } else {
        fastPath = TimelineFastPath.newItemAppend;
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
    final updated = _applyAppend(
      previousItems: previousItems,
      previousEvents: previousEvents,
      nextEvents: nextEvents,
      previousWasEmpty: previousWasEmpty,
      isHistoricalAppend: isHistoricalAppend,
      work: work,
    );
    if (updated == null) {
      fastPath = TimelineFastPath.fullFallback;
      fallbackReason = TimelineFallbackReason.unprovenGrouping;
    } else {
      final span = spans.single;
      items = updated;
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
    work.fallbackReason = fallbackReason ?? TimelineFallbackReason.firstProjection;
    work.fastPath = TimelineFastPath.fullFallback;
    final previousSnapshotItems = previousItems;
    final nextItems = projectConversationTimeline(
      nextEvents,
      previousItems: previousSnapshotItems,
      activityEligible: activityEligible,
      includeActivityItem: includeActivityItem,
      recorder: workRecorder,
    );
    items = nextItems;
    work.projectedEventCount = nextEvents.length;
    final previousIds = <String>{};
    work.previousIdSetRebuilt = previousItems.isNotEmpty || previousEvents.isNotEmpty;
    work.previousIdSetSize = previousEvents.length;
    for (final event in previousEvents) {
      previousIds.add(event.id);
    }
    if (previousIds.isEmpty) {
      work.previousIdSetSize = 0;
    }
    final lastExistingIndex = previousIds.isEmpty
        ? -1
        : nextEvents.lastIndexWhere((event) => previousIds.contains(event.id));
    final collected = <CanonicalEvent>[];
    for (var index = lastExistingIndex + 1; index < nextEvents.length; index++) {
      final event = nextEvents[index];
      if (!previousIds.contains(event.id)) collected.add(event);
    }
    if (isHistoricalAppend) {
      appended = const <CanonicalEvent>[];
    } else {
      appended = collected;
      containsNewUser = appended.any((e) => e.kind == EventKind.userMessage);
      containsNewAgent = appended.any((e) => e.kind != EventKind.userMessage);
      if (containsNewUser) {
        newUserIndex = nextEvents.lastIndexWhere(
          (event) => !previousIds.contains(event.id) && event.kind == EventKind.userMessage,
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

  final running = _countRunning(nextEvents, work);
  final replayRoot = _latestReplayableRootIndex(nextEvents, hasNewerHistory, work);

  work.fastPath = fastPath;
  work.fallbackReason = fastPath == TimelineFastPath.fullFallback ? work.fallbackReason : null;
  work.snapshotDirectoryCopies = nextEvents.directoryCopyEntries;
  work.snapshotElementCopies = nextEvents.elementCopyEntries;
  if (items is TimelineSnapshot<ConversationTimelineItem>) {
    work.itemSnapshotDirectoryCopies = items.directoryCopyEntries;
    work.itemSnapshotElementCopies = items.elementCopyEntries;
  }
  return TimelineApplyPlan(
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
}

bool _hasDuplicateCanonicalIds(TimelineSnapshot<CanonicalEvent> events) {
  final seen = <String>{};
  for (final event in events) {
    if (!seen.add(event.id)) return true;
  }
  return false;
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
  final index = _buildCanonicalItemIndex(base, work);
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
        work.toolSummaryMembersVisited += 1;
      }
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

/// Owned lookup from canonical event id to (item index, member index). Alias
/// `eventId`s are deliberately ignored; duplicate canonical ids invalidate
/// the index so callers fall back rather than guessing a position.
Map<String, _CanonicalEventPosition>? _buildCanonicalItemIndex(
  List<ConversationTimelineItem> items,
  TimelineApplyWork work,
) {
  final positions = <String, _CanonicalEventPosition>{};
  for (var itemIndex = 0; itemIndex < items.length; itemIndex++) {
    final item = items[itemIndex];
    for (var memberIndex = 0; memberIndex < item.events.length; memberIndex++) {
      final id = item.events[memberIndex].id;
      if (positions.containsKey(id)) return null;
      positions[id] = _CanonicalEventPosition(itemIndex, memberIndex);
    }
  }
  work.canonicalIndexEntries = positions.length;
  return positions;
}

class _CanonicalEventPosition {
  const _CanonicalEventPosition(this.itemIndex, this.memberIndex);
  final int itemIndex;
  final int memberIndex;
}

List<ConversationTimelineItem>? _applyAppend({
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
  var items = baseItems;
  final openRun = _openTrailingToolRun(previousEvents);
  var trailingTools = <CanonicalEvent>[];
  if (openRun.isNotEmpty) {
    if (items.isEmpty) return null;
    final last = items.last;
    final expectedGroup = openRun.length > 1;
    if (last.isToolGroup != expectedGroup ||
        last.events.length != openRun.length) {
      return null;
    }
    for (var index = 0; index < openRun.length; index++) {
      if (!identical(last.events[index], openRun[index])) return null;
    }
    trailingTools = List<CanonicalEvent>.of(openRun);
    // Continue the trailing open run instead of appending a second item.
    items = TimelineSnapshot<ConversationTimelineItem>.fromList(
      items.sublist(0, items.length - 1),
      lineage: items.lineage,
      revision: items.revision,
    );
  }
  final appendedItems = <ConversationTimelineItem>[];
  void flushTools() {
    if (trailingTools.isEmpty) return;
    appendedItems.add(
      trailingTools.length > 1
          ? ConversationTimelineItem.toolGroup(trailingTools)
          : ConversationTimelineItem.event(trailingTools.single),
    );
    work.toolSummaryMembersVisited += trailingTools.length;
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
  if (appendedItems.isEmpty) return items;
  return items.appendAll(appendedItems);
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

int _findItemIndex(
  List<ConversationTimelineItem> items,
  String id,
  String? eventId,
) {
  for (var index = 0; index < items.length; index++) {
    final item = items[index];
    if (item.id == id) return item.containsEventId(id) ? index : index;
    if (eventId != null && item.containsEventId(eventId)) return index;
  }
  for (var index = 0; index < items.length; index++) {
    if (items[index].containsEventId(id)) return index;
  }
  return -1;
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
