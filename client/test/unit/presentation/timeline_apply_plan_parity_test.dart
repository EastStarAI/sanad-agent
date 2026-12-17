import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/timeline_snapshot.dart';
import 'package:sanad_client/features/conversations/presentation/utils/conversation_timeline_projection.dart';
import 'package:sanad_client/features/conversations/presentation/utils/timeline_apply_plan.dart';

CanonicalEvent _user(
  String id, {
  String? turnId,
  String? requestId,
  String? messageId,
  bool replayable = false,
  bool superseded = false,
}) {
  return CanonicalEvent(
    id: id,
    kind: EventKind.userMessage,
    text: id,
    timestamp: DateTime.utc(2026, 12, 17),
    sessionId: 'session-1',
    runId: turnId == null ? null : 'run-$turnId',
    metadata: <String, dynamic>{
      if (requestId != null) 'request_id': requestId,
      if (messageId != null) 'message_id': messageId,
      if (turnId != null) 'turn_id': turnId,
      if (replayable) 'input_kind': 'root_turn',
      if (replayable) 'replay_eligible': true,
      if (superseded) 'history_status': 'superseded',
    },
  );
}

CanonicalEvent _answer(
  String id,
  String text, {
  EventStatus status = EventStatus.done,
  String? turnId,
}) {
  return CanonicalEvent(
    id: id,
    kind: EventKind.finalAnswer,
    status: status,
    text: text,
    timestamp: DateTime.utc(2026, 12, 17),
    sessionId: 'session-1',
    metadata: <String, dynamic>{if (turnId != null) 'turn_id': turnId},
  );
}

CanonicalEvent _reasoning(String id, String text, {EventStatus status = EventStatus.done}) {
  return CanonicalEvent(
    id: id,
    kind: EventKind.reasoning,
    status: status,
    text: text,
    timestamp: DateTime.utc(2026, 12, 17),
    sessionId: 'session-1',
    metadata: <String, dynamic>{'hidden': true},
  );
}

CanonicalEvent _tool(
  String id, {
  required String name,
  EventStatus status = EventStatus.done,
}) {
  return CanonicalEvent(
    id: id,
    kind: EventKind.toolCall,
    status: status,
    timestamp: DateTime.utc(2026, 12, 17),
    sessionId: 'session-1',
    tool: <String, dynamic>{
      'name': name,
      'status': status.name,
      'input': <String, dynamic>{'path': '/tmp/$id'},
      'output': <String, dynamic>{'output': 'done'},
    },
  );
}

TimelineSnapshot<CanonicalEvent> _snapshot(List<CanonicalEvent> events, {Object? lineage}) {
  return TimelineSnapshot<CanonicalEvent>.fromList(
    events,
    lineage: lineage ?? Object(),
  );
}

TimelineApplyPlan _plan({
  required List<CanonicalEvent> previousEvents,
  required List<CanonicalEvent> nextEvents,
  List<ConversationTimelineItem>? previousItems,
  int openAnchorIndex = 0,
  bool isOpeningSession = false,
  bool isHistoricalAppend = false,
  bool hasNewerHistory = false,
  String? savedAnchorEventId,
  bool anchorPresentBefore = false,
  bool activityEligible = false,
  bool includeActivityItem = false,
  TimelineWorkRecorder? workRecorder,
  bool mismatchedLineage = false,
}) {
  final lineage = Object();
  final previousSnapshot = _snapshot(previousEvents, lineage: lineage);
  final nextSnapshot = _snapshot(
    nextEvents,
    lineage: mismatchedLineage ? Object() : lineage,
  );
  final items =
      previousItems ??
      projectConversationTimeline(
        previousEvents,
        activityEligible: activityEligible,
        includeActivityItem: includeActivityItem,
      );
  return buildTimelineApplyPlan(
    previousEvents: previousSnapshot,
    nextEvents: nextSnapshot,
    previousItems: items,
    openAnchorIndex: openAnchorIndex,
    isOpeningSession: isOpeningSession,
    isHistoricalAppend: isHistoricalAppend,
    hasNewerHistory: hasNewerHistory,
    savedAnchorEventId: savedAnchorEventId,
    anchorPresentBefore: anchorPresentBefore,
    activityEligible: activityEligible,
    includeActivityItem: includeActivityItem,
    workRecorder: workRecorder,
  );
}

void _expectItemsParity(
  List<ConversationTimelineItem> actual,
  List<ConversationTimelineItem> expected,
) {
  expect(actual.map((item) => item.id).toList(), expected.map((item) => item.id).toList());
  for (var index = 0; index < expected.length; index++) {
    final a = actual[index];
    final e = expected[index];
    expect(a.isToolGroup, e.isToolGroup, reason: 'group flag at $index');
    expect(a.events.map((event) => event.id).toList(), e.events.map((event) => event.id).toList());
    expect(a.toolSummary?.toolCounts, e.toolSummary?.toolCounts);
    expect(a.toolSummary?.readFiles, e.toolSummary?.readFiles);
    expect(a.toolSummary?.modifiedFiles, e.toolSummary?.modifiedFiles);
    expect(a.toolSummary?.addedLines, e.toolSummary?.addedLines);
    expect(a.toolSummary?.removedLines, e.toolSummary?.removedLines);
    expect(a.activity?.kind, e.activity?.kind);
  }
}

void _expectParityMatchesFullProjection(
  TimelineApplyPlan plan,
  List<CanonicalEvent> nextEvents, {
  bool includeActivityItem = false,
}) {
  final full = projectConversationTimeline(
    nextEvents,
    includeActivityItem: includeActivityItem,
  );
  _expectItemsParity(plan.items, full);
  if (plan.work.fastPath == TimelineFastPath.fullFallback) {
    expect(plan.work.fallbackReason, isNotNull);
  } else {
    expect(plan.work.fallbackReason, isNull);
  }
}

void main() {
  test('unchanged publication reuses previous items without copying', () {
    final events = [
      _user('u1'),
      _answer('a1', 'first'),
      _user('u2'),
      _answer('a2', 'second'),
    ];
    final plan = _plan(previousEvents: events, nextEvents: events);
    expect(plan.work.fastPath, TimelineFastPath.unchanged);
    expect(plan.appendedNewEvents, isEmpty);
    expect(plan.work.fallbackReason, isNull);
    expect(plan.runningEventCount, 0);
    _expectParityMatchesFullProjection(plan, events);
  });

  test('same-id tail and interior replacements preserve untouched item identity', () {
    final tailUser = _user('u1');
    final tailEvents = [tailUser, _answer('a1', 'running', status: EventStatus.running)];
    final tailNext = [tailUser, _answer('a1', 'done')];
    final tailItems = projectConversationTimeline(tailEvents, includeActivityItem: false);
    final tailPlan = _plan(
      previousEvents: tailEvents,
      nextEvents: tailNext,
      previousItems: tailItems,
    );
    expect(tailPlan.work.fastPath, TimelineFastPath.sameIdUpdate);
    expect(identical(tailPlan.items.first, tailItems.first), isTrue);
    _expectParityMatchesFullProjection(tailPlan, tailNext);

    final interiorUserOne = _user('u1');
    final interiorUserTwo = _user('u2');
    final interiorTail = _answer('a2', 'tail answer');
    final interiorEvents = [
      interiorUserOne,
      _answer('a1', 'old answer'),
      interiorUserTwo,
      interiorTail,
    ];
    final interiorNext = [
      interiorUserOne,
      _answer('a1', 'replaced answer'),
      interiorUserTwo,
      interiorTail,
    ];
    final interiorItems = projectConversationTimeline(interiorEvents, includeActivityItem: false);
    final interiorPlan = _plan(
      previousEvents: interiorEvents,
      nextEvents: interiorNext,
      previousItems: interiorItems,
    );
    expect(interiorPlan.work.fastPath, TimelineFastPath.sameIdUpdate);
    expect(identical(interiorPlan.items[0], interiorItems[0]), isTrue);
    expect(identical(interiorPlan.items[2], interiorItems[2]), isTrue);
    expect(identical(interiorPlan.items[3], interiorItems[3]), isTrue);
    expect(interiorPlan.items[1].events.single.text, 'replaced answer');
    _expectParityMatchesFullProjection(interiorPlan, interiorNext);
  });

  test('hidden reasoning updates stay hidden and preserve parity', () {
    final reasoningUser = _user('u1');
    final reasoningAnswer = _answer('a1', 'answer');
    final previous = [reasoningUser, _reasoning('r1', 'partial'), reasoningAnswer];
    final next = [reasoningUser, _reasoning('r1', 'complete'), reasoningAnswer];
    final items = projectConversationTimeline(previous, includeActivityItem: false);
    final plan = _plan(previousEvents: previous, nextEvents: next, previousItems: items);
    expect(plan.work.fastPath, TimelineFastPath.sameIdUpdate);
    expect(plan.items.where((item) => item.events.any((e) => e.id == 'r1')), isEmpty);
    _expectParityMatchesFullProjection(plan, next);
  });

  test('append new answer and user rows keep prefix identities and reveal indexes', () {
    final previous = [_user('u1'), _answer('a1', 'first')];
    final withAnswer = [...previous, _answer('a2', 'streamed')];
    final previousUser = previous[0];
    final items = projectConversationTimeline(previous, includeActivityItem: false);
    final answerPlan = _plan(
      previousEvents: previous,
      nextEvents: withAnswer,
      previousItems: items,
    );
    expect(answerPlan.work.fastPath, TimelineFastPath.newItemAppend);
    expect(answerPlan.appendedNewEvents.map((e) => e.id), ['a2']);
    expect(answerPlan.containsNewAgentEvent, isTrue);
    expect(answerPlan.containsNewUserMessage, isFalse);
    expect(identical(answerPlan.items.first, items.first), isTrue);
    _expectParityMatchesFullProjection(answerPlan, withAnswer);

    final withUser = [previousUser, previous[1], _user('u2'), _answer('a3', 'reply')];
    final userPlan = _plan(
      previousEvents: previous,
      nextEvents: withUser,
      previousItems: items,
    );
    expect(userPlan.work.fastPath, TimelineFastPath.newItemAppend);
    expect(userPlan.containsNewUserMessage, isTrue);
    expect(userPlan.newUserIndex, 2);
    _expectParityMatchesFullProjection(userPlan, withUser);
  });

  test('tool group transitions match full projection across append and replace', () {
    final toolUser = _user('u1');
    final toolOne = _tool('t1', name: 'read_file');
    final previous = [toolUser, toolOne];
    final appendedSecond = [toolUser, toolOne, _tool('t2', name: 'read_file')];
    final items = projectConversationTimeline(previous, includeActivityItem: false);
    final appendPlan = _plan(
      previousEvents: previous,
      nextEvents: appendedSecond,
      previousItems: items,
    );
    _expectParityMatchesFullProjection(appendPlan, appendedSecond);
    expect(appendPlan.items.where((item) => item.isToolGroup).single.isToolGroup, isTrue);

    final groupItems = projectConversationTimeline(appendedSecond, includeActivityItem: false);
    final replacingMember = [
      toolUser,
      toolOne,
      _tool('t2', name: 'read_file', status: EventStatus.running),
    ];
    final replacePlan = _plan(
      previousEvents: appendedSecond,
      nextEvents: replacingMember,
      previousItems: groupItems,
    );
    expect(replacePlan.work.fallbackReason, isNull);
    _expectParityMatchesFullProjection(replacePlan, replacingMember);

    final joinTool = [...previous, _answer('a1', 'answer'), _tool('t3', name: 'shell_execute')];
    final visibleItems = projectConversationTimeline(previous, includeActivityItem: false);
    final visibleChange = [
      previous[0],
      _answer('a1', 'answer'),
      previous[1],
    ];
    final splitPlan = _plan(
      previousEvents: previous,
      nextEvents: visibleChange,
      previousItems: visibleItems,
    );
    expect(splitPlan.work.fastPath, TimelineFastPath.fullFallback);
    expect(splitPlan.work.fallbackReason, isNotNull);
    _expectParityMatchesFullProjection(splitPlan, visibleChange);
    final joinPlan = _plan(
      previousEvents: previous,
      nextEvents: joinTool,
      previousItems: visibleItems,
    );
    _expectParityMatchesFullProjection(joinPlan, joinTool);
  });

  test('unproved transitions take the full fallback with complete reasons', () {
    final baseUser = _user('u1');
    final baseAnswer = _answer('a1', 'answer');
    final base = [baseUser, baseAnswer];
    final baseItems = projectConversationTimeline(base, includeActivityItem: false);

    final interiorInsert = [baseUser, _answer('inserted', 'inserted'), baseAnswer];
    final insertPlan = _plan(
      previousEvents: base,
      nextEvents: interiorInsert,
      previousItems: baseItems,
    );
    expect(insertPlan.work.fastPath, TimelineFastPath.fullFallback);
    expect(insertPlan.work.fallbackReason, TimelineFallbackReason.interiorInsert);
    expect(insertPlan.work.previousItemLookupEntries, 2);
    expect(insertPlan.work.projectedEventCount, 3);
    expect(insertPlan.work.snapshotDirectoryCopies, greaterThan(0));
    expect(insertPlan.work.itemSnapshotDirectoryCopies, greaterThan(0));
    expect(insertPlan.work.itemSnapshotLogicalDirectoryEntries, greaterThan(0));
    _expectParityMatchesFullProjection(insertPlan, interiorInsert);

    final removed = [baseUser];
    final removePlan = _plan(previousEvents: base, nextEvents: removed, previousItems: baseItems);
    expect(removePlan.work.fastPath, TimelineFastPath.fullFallback);
    expect(removePlan.work.fallbackReason, TimelineFallbackReason.removal);
    _expectParityMatchesFullProjection(removePlan, removed);

    final idChange = [baseUser, _answer('replacement', 'answer')];
    final idPlan = _plan(previousEvents: base, nextEvents: idChange, previousItems: baseItems);
    expect(idPlan.work.fastPath, TimelineFastPath.fullFallback);
    expect(idPlan.work.fallbackReason, TimelineFallbackReason.idChange);
    _expectParityMatchesFullProjection(idPlan, idChange);

    final duplicateAppend = [baseUser, baseAnswer, _answer('a1', 'duplicate id')];
    final duplicatePlan = _plan(
      previousEvents: base,
      nextEvents: duplicateAppend,
      previousItems: baseItems,
    );
    expect(duplicatePlan.work.fastPath, TimelineFastPath.fullFallback);
    expect(duplicatePlan.work.fallbackReason, TimelineFallbackReason.duplicateIds);
    _expectParityMatchesFullProjection(duplicatePlan, duplicateAppend);

    final multiSpan = [_answer('u1', 'changed'), baseAnswer, _answer('tail', 'new')];
    final multiPlan = _plan(
      previousEvents: base,
      nextEvents: multiSpan,
      previousItems: baseItems,
    );
    expect(multiPlan.work.fastPath, TimelineFastPath.fullFallback);
    expect(multiPlan.work.fallbackReason, isNotNull);
    _expectParityMatchesFullProjection(multiPlan, multiSpan);

    final runningAskUser = _tool('ask', name: 'system_ask_user', status: EventStatus.running);
    final askUser = _user('u1');
    final askTool = _tool('t1', name: 'read_file');
    final askPrevious = [askUser, askTool];
    final askNext = [askUser, askTool, runningAskUser];
    final askPlan = _plan(
      previousEvents: askPrevious,
      nextEvents: askNext,
      previousItems: projectConversationTimeline(askPrevious, includeActivityItem: false),
    );
    expect(askPlan.work.fastPath, TimelineFastPath.fullFallback);
    expect(askPlan.work.fallbackReason, TimelineFallbackReason.hiddenAskUserBoundary);
    _expectParityMatchesFullProjection(askPlan, askNext);
  });

  test('anchor remap, newly available saved anchor, and clamp follow baseline rules', () {
    final previous = [_answer('old-0', 'zero'), _answer('old-1', 'one'), _answer('old-2', 'two')];
    final items = projectConversationTimeline(previous, includeActivityItem: false);
    final inserted = [
      _answer('prepended', 'new head'),
      previous[0],
      previous[1],
      previous[2],
    ];
    final remap = _plan(
      previousEvents: previous,
      nextEvents: inserted,
      previousItems: items,
      openAnchorIndex: 1,
    );
    expect(remap.openAnchorIndex, 2);
    expect(remap.anchorRemapped, isTrue);
    expect(remap.items[remap.openAnchorIndex].containsEventId('old-1'), isTrue);

    final newlyAvailable = _plan(
      previousEvents: previous,
      nextEvents: [previous[0], previous[1], previous[2], _answer('saved', 'arrived')],
      previousItems: items,
      savedAnchorEventId: 'saved',
      anchorPresentBefore: false,
    );
    expect(newlyAvailable.anchorBecameAvailable, isTrue);

    final alreadyPresent = _plan(
      previousEvents: previous,
      nextEvents: previous,
      previousItems: items,
      savedAnchorEventId: 'old-1',
      anchorPresentBefore: true,
    );
    expect(alreadyPresent.anchorBecameAvailable, isFalse);

    final clamped = _plan(
      previousEvents: previous,
      nextEvents: [previous[0]],
      previousItems: items,
      openAnchorIndex: 2,
    );
    expect(clamped.openAnchorIndex, 0);
  });

  test('append after a hidden running ask-user keeps the canonical tool boundary', () {
    final ordinaryA = _tool('tool-a', name: 'read_file');
    final runningAsk = _tool(
      'ask-q',
      name: 'system_ask_user',
      status: EventStatus.running,
    );
    final ordinaryB = _tool('tool-b', name: 'read_file');
    final previous = [ordinaryA, runningAsk];
    final next = [ordinaryA, runningAsk, ordinaryB];
    final previousItems = projectConversationTimeline(
      previous,
      includeActivityItem: false,
    );
    final plan = _plan(
      previousEvents: previous,
      nextEvents: next,
      previousItems: previousItems,
      openAnchorIndex: 0,
    );
    _expectParityMatchesFullProjection(plan, next);
    expect(plan.items.map((item) => item.id).toList(), ['tool-a', 'tool-b']);
    expect(plan.items.where((item) => item.isToolGroup), isEmpty);
    expect(plan.openAnchorIndex, 0);
  });

  test('historical append suppresses reveal classification for new rows', () {
    final userOne = _user('u1');
    final answerOne = _answer('a1', 'first');
    final previous = [userOne, answerOne];
    final next = [userOne, answerOne, _user('u2'), _answer('a2', 'newer page')];
    final items = projectConversationTimeline(previous, includeActivityItem: false);
    final plan = _plan(
      previousEvents: previous,
      nextEvents: next,
      previousItems: items,
      isHistoricalAppend: true,
    );
    expect(plan.appendedNewEvents, isEmpty);
    expect(plan.containsNewUserMessage, isFalse);
    expect(plan.containsNewAgentEvent, isFalse);
    expect(plan.newUserIndex, -1);
    _expectParityMatchesFullProjection(plan, next);
  });

  test('live hidden reasoning append preserves legacy reveal classification', () {
    final userOne = _user('u1');
    final answerOne = _answer('a1', 'answer');
    final previous = [userOne, answerOne];
    final hidden = _reasoning('r-live', 'hidden reasoning');
    final next = [userOne, answerOne, hidden];
    final items = projectConversationTimeline(previous, includeActivityItem: false);
    final plan = _plan(
      previousEvents: previous,
      nextEvents: next,
      previousItems: items,
    );
    expect(plan.appendedNewEvents.map((event) => event.id), ['r-live']);
    expect(plan.containsNewAgentEvent, isTrue);
    expect(plan.containsNewUserMessage, isFalse);
    _expectParityMatchesFullProjection(plan, next);
  });

  test('anchor remap precedes opening and new-user overrides', () {
    final userOne = _user('u1');
    final firstAnswer = _answer('a1', 'first');
    final secondAnswer = _answer('a2', 'second');
    final previous = [userOne, firstAnswer, secondAnswer];
    final next = [userOne, _answer('inserted', 'inserted'), firstAnswer, secondAnswer, _user('u2')];
    final items = projectConversationTimeline(previous, includeActivityItem: false);
    final plan = _plan(
      previousEvents: previous,
      nextEvents: next,
      previousItems: items,
      openAnchorIndex: 2,
    );
    expect(plan.containsNewUserMessage, isTrue);
    expect(plan.newUserIndex, 4);
    expect(plan.openAnchorIndex, 3);
    expect(plan.items[3].containsEventId('a2'), isTrue);
  });

  test('fresh lineage append publication falls back as lineage mismatch', () {
    final userOne = _user('u1');
    final answerOne = _answer('a1', 'first');
    final previous = [userOne, answerOne];
    final next = [userOne, answerOne, _answer('a2', 'suffix')];
    final items = projectConversationTimeline(previous, includeActivityItem: false);
    final plan = _plan(
      previousEvents: previous,
      nextEvents: next,
      previousItems: items,
      mismatchedLineage: true,
    );
    expect(plan.work.fastPath, TimelineFastPath.fullFallback);
    expect(plan.work.fallbackReason, TimelineFallbackReason.lineageMismatch);
    _expectParityMatchesFullProjection(plan, next);
  });

  test('duplicate canonical ids inside an appended batch force fallback', () {
    final userOne = _user('u1');
    final answerOne = _answer('a1', 'first');
    final previous = [userOne, answerOne];
    final next = [userOne, answerOne, _answer('dup', 'one'), _answer('dup', 'two')];
    final items = projectConversationTimeline(previous, includeActivityItem: false);
    final plan = _plan(
      previousEvents: previous,
      nextEvents: next,
      previousItems: items,
    );
    expect(plan.work.fastPath, TimelineFastPath.fullFallback);
    expect(plan.work.fallbackReason, TimelineFallbackReason.duplicateIds);
    _expectParityMatchesFullProjection(plan, next);
  });

  test('duplicate id outside the changed span forces fallback instead of wrong replacement', () {
    final first = _answer('dup', 'first');
    final second = _answer('dup', 'second');
    final userOne = _user('u1');
    final previous = [first, second, userOne];
    final changedSecond = _answer('dup', 'second-changed');
    final next = [first, changedSecond, userOne];
    final items = projectConversationTimeline(previous, includeActivityItem: false);
    final plan = _plan(
      previousEvents: previous,
      nextEvents: next,
      previousItems: items,
    );
    expect(plan.work.fastPath, TimelineFastPath.fullFallback);
    expect(plan.work.fallbackReason, TimelineFallbackReason.duplicateIds);
    _expectParityMatchesFullProjection(plan, next);
  });

  test('alias eventId does not shadow canonical id lookup inside a tool group', () {
    final holder = CanonicalEvent(
      id: 'holder',
      kind: EventKind.finalAnswer,
      text: 'holder',
      timestamp: DateTime.utc(2026, 12, 17),
      sessionId: 'session-1',
      eventId: 'target',
    );
    final toolA = _tool('tool-a', name: 'read_file');
    final toolTarget = _tool('target', name: 'read_file');
    final userOne = _user('u1');
    final previous = [holder, userOne, toolA, toolTarget];
    final changedTool = _tool('target', name: 'read_file', status: EventStatus.running);
    final next = [holder, userOne, toolA, changedTool];
    final items = projectConversationTimeline(previous, includeActivityItem: false);
    final plan = _plan(
      previousEvents: previous,
      nextEvents: next,
      previousItems: items,
    );
    expect(plan.work.fastPath, TimelineFastPath.sameIdUpdate);
    expect(plan.work.fallbackReason, isNull);
    _expectParityMatchesFullProjection(plan, next);
    expect(plan.items[0].events.single.id, 'holder');
    expect(plan.items.last.events.last.id, 'target');
    expect(plan.items.last.events.last.status, EventStatus.running);
  });

  test('append after an open tool tail shares prefix chunks without repacking', () {
    final events = <CanonicalEvent>[
      for (var index = 0; index < 140; index += 1) _answer('row-$index', 'answer-$index'),
      _tool('tool-a', name: 'read_file'),
    ];
    final next = [...events, _tool('tool-b', name: 'read_file')];
    final previousItems = projectConversationTimeline(events, includeActivityItem: false);
    final previousSnapshot = TimelineSnapshot<ConversationTimelineItem>.fromList(
      previousItems,
      lineage: Object(),
    );
    final eventsSnapshot = _snapshot(events);
    final nextSnapshot = eventsSnapshot.append(next.last);
    final plan = buildTimelineApplyPlan(
      previousEvents: eventsSnapshot,
      nextEvents: nextSnapshot,
      previousItems: previousSnapshot,
      openAnchorIndex: 0,
      isOpeningSession: false,
      isHistoricalAppend: false,
      hasNewerHistory: false,
      savedAnchorEventId: null,
      anchorPresentBefore: false,
      activityEligible: false,
      includeActivityItem: false,
    );
    expect(plan.work.fastPath, TimelineFastPath.newItemAppend);
    expect(plan.items, isA<TimelineSnapshot<ConversationTimelineItem>>());
    final planSnapshot = plan.items as TimelineSnapshot<ConversationTimelineItem>;
    expect(planSnapshot.length, 141);
    expect(identical(planSnapshot.chunksCopy[0], previousSnapshot.chunksCopy[0]), isTrue);
    expect(identical(planSnapshot.chunksCopy[1], previousSnapshot.chunksCopy[1]), isTrue);
    expect(plan.work.itemSnapshotElementCopies, lessThanOrEqualTo(14));
    expect(plan.work.itemSnapshotLogicalDirectoryEntries, 3);
    expect(plan.work.itemSnapshotDirectoryCopies, 3);
    expect(plan.work.toolGroupBuilds, 1);
    expect(plan.work.memberCopyEntries, 3);
    expect(plan.work.toolSummaryMemberVisits, 2);
    expect(plan.work.nextSnapshotLogicalDirectoryEntries, 3);
    expect(plan.work.snapshotDirectoryCopies, 3);
    _expectParityMatchesFullProjection(plan, next);
  });

  test('append hot path reuses snapshot id index without rescanning running state', () {
    final events = <CanonicalEvent>[
      _user('u1'),
      _answer('a1', 'first', status: EventStatus.running),
      for (var index = 0; index < 398; index += 1) _answer('row-$index', 'answer-$index'),
    ];
    final next = [...events, _answer('a2', 'second', status: EventStatus.running)];
    final items = projectConversationTimeline(events, includeActivityItem: false);
    final previousSnapshot = _snapshot(events);
    TimelineApplyPlan run(List<CanonicalEvent> appended) {
      return buildTimelineApplyPlan(
        previousEvents: previousSnapshot,
        nextEvents: previousSnapshot.append(appended.first),
        previousItems: items,
        openAnchorIndex: 0,
        isOpeningSession: false,
        isHistoricalAppend: false,
        hasNewerHistory: false,
        savedAnchorEventId: null,
        anchorPresentBefore: false,
        activityEligible: false,
        includeActivityItem: false,
        previousRunningEventCount: 1,
      );
    }

    final warm = run([next.last]);
    expect(warm.work.fastPath, TimelineFastPath.newItemAppend);
    expect(warm.work.eventIdIndexBuilds, 1);
    expect(warm.runningEventCount, 2);
    final plan = run([_answer('a3', 'third', status: EventStatus.running)]);
    expect(plan.work.fastPath, TimelineFastPath.newItemAppend);
    expect(plan.work.previousIdSetRebuilt, isFalse);
    expect(plan.work.previousItemMapRebuilt, isFalse);
    expect(plan.work.eventIdIndexBuilds, 0);
    expect(plan.work.eventIdIndexReuses, 1);
    expect(plan.work.runningScanVisits, 0);
    expect(plan.runningEventCount, 2);
  });

  test('composite lookup chains flatten at a bounded depth and preserve all ids', () {
    final initialEvents = <CanonicalEvent>[
      _user('root-0'),
      _answer('base-0', 'base'),
    ];
    var previousEvents = _snapshot(initialEvents);
    List<ConversationTimelineItem> previousItems = TimelineSnapshot<ConversationTimelineItem>.fromList(
      projectConversationTimeline(
        initialEvents,
        includeActivityItem: false,
      ),
      lineage: Object(),
    );
    final eventFlattenSteps = <int>[];
    final itemFlattenSteps = <int>[];
    for (var step = 0; step < timelineLookupChainMaxDepth * 2 + 4; step++) {
      final path = previousEvents;
      final itemPath = previousItems;
      final nextEvents = path.append(_answer('append-$step', 'append-$step'));
      final plan = buildTimelineApplyPlan(
        previousEvents: path,
        nextEvents: nextEvents,
        previousItems: itemPath,
        openAnchorIndex: 0,
        isOpeningSession: false,
        isHistoricalAppend: false,
        hasNewerHistory: false,
        savedAnchorEventId: null,
        anchorPresentBefore: false,
        activityEligible: false,
        includeActivityItem: false,
        previousRunningEventCount: 0,
      );
      expect(
        plan.work.fastPath,
        TimelineFastPath.newItemAppend,
        reason: 'step $step stays on append fast path',
      );
      if (step > 0 && plan.work.eventIdIndexBuilds > 0) {
        expect(
          plan.work.eventIdIndexScans,
          greaterThan(0),
          reason: 'event chain flatten counts index scans',
        );
        expect(
          plan.work.eventIdIndexEntries,
          greaterThan(0),
          reason: 'event chain flatten counts index entries',
        );
        expect(
          plan.work.allocationEntries,
          greaterThan(0),
          reason: 'event chain flatten counts allocation entries',
        );
        eventFlattenSteps.add(step);
      }
      if (step > 1 && plan.work.itemIndexBuilds > 0) {
        expect(
          plan.work.itemIndexScans,
          greaterThan(0),
          reason: 'item chain flatten counts index scans',
        );
        expect(
          plan.work.itemIndexEntries,
          greaterThan(0),
          reason: 'item chain flatten counts index entries',
        );
        expect(
          plan.work.allocationEntries,
          greaterThan(0),
          reason: 'item chain flatten counts allocation entries',
        );
        itemFlattenSteps.add(step);
      }
      previousEvents = plan.nextEvents;
      previousItems = plan.items;
    }
    expect(
      eventFlattenSteps,
      isNotEmpty,
      reason: 'event lookup chain must flatten periodically',
    );
    expect(
      itemFlattenSteps,
      isNotEmpty,
      reason: 'item lookup chain must flatten periodically',
    );
    for (var index = 1; index < eventFlattenSteps.length; index++) {
      expect(
        eventFlattenSteps[index] - eventFlattenSteps[index - 1],
        lessThanOrEqualTo(timelineLookupChainMaxDepth + 1),
        reason: 'event flatten interval stays bounded',
      );
    }
    for (var index = 1; index < itemFlattenSteps.length; index++) {
      expect(
        itemFlattenSteps[index] - itemFlattenSteps[index - 1],
        lessThanOrEqualTo(timelineLookupChainMaxDepth + 1),
        reason: 'item flatten interval stays bounded',
      );
    }
    final duplicateNext = previousEvents.append(_answer('root-0', 'duplicate'));
    final duplicatePlan = buildTimelineApplyPlan(
      previousEvents: previousEvents,
      nextEvents: duplicateNext,
      previousItems: previousItems,
      openAnchorIndex: 0,
      isOpeningSession: false,
      isHistoricalAppend: false,
      hasNewerHistory: false,
      savedAnchorEventId: null,
      anchorPresentBefore: false,
      activityEligible: false,
      includeActivityItem: false,
      previousRunningEventCount: 0,
    );
    expect(
      duplicatePlan.work.fallbackReason,
      TimelineFallbackReason.duplicateIds,
      reason: 'flattened event index still finds the earliest id',
    );
    final replacedNext = previousEvents.replaceAt(
      1,
      _answer('base-0', 'updated'),
    );
    final updatePlan = buildTimelineApplyPlan(
      previousEvents: previousEvents,
      nextEvents: replacedNext,
      previousItems: previousItems,
      openAnchorIndex: 0,
      isOpeningSession: false,
      isHistoricalAppend: false,
      hasNewerHistory: false,
      savedAnchorEventId: null,
      anchorPresentBefore: false,
      activityEligible: false,
      includeActivityItem: false,
      previousRunningEventCount: 0,
    );
    expect(
      updatePlan.work.fastPath,
      TimelineFastPath.sameIdUpdate,
      reason: 'flattened item index still finds an early id',
    );
    _expectParityMatchesFullProjection(updatePlan, replacedNext);
  });

  test('full fallback records tool member copies and summary scans', () {
    final next = [
      _tool('tool-a', name: 'read_file'),
      _tool('tool-b', name: 'read_file'),
    ];
    final plan = _plan(
      previousEvents: const [],
      nextEvents: next,
      isHistoricalAppend: true,
    );
    expect(plan.work.fastPath, TimelineFastPath.fullFallback);
    expect(plan.work.fallbackReason, TimelineFallbackReason.historyReplace);
    expect(plan.work.projectedEventCount, 2);
    expect(plan.work.toolGroupBuilds, 1);
    expect(plan.work.memberCopyEntries, 2);
    expect(plan.work.toolSummaryMemberVisits, 2);
  });

  test('same-id replacement reuses item and event indexes without running scans', () {
    final events = <CanonicalEvent>[
      _user('u1'),
      _answer('a1', 'first', status: EventStatus.running),
      _answer('a2', 'second', status: EventStatus.running),
      _answer('a3', 'third'),
    ];
    final items = TimelineSnapshot<ConversationTimelineItem>.fromList(
      projectConversationTimeline(events, includeActivityItem: false),
      lineage: Object(),
    );
    final previousSnapshot = _snapshot(events);
    TimelineApplyPlan run(CanonicalEvent replacement, int index) {
      return buildTimelineApplyPlan(
        previousEvents: previousSnapshot,
        nextEvents: previousSnapshot.replaceAt(index, replacement),
        previousItems: items,
        openAnchorIndex: 0,
        isOpeningSession: false,
        isHistoricalAppend: false,
        hasNewerHistory: false,
        savedAnchorEventId: null,
        anchorPresentBefore: false,
        activityEligible: false,
        includeActivityItem: false,
        previousRunningEventCount: 2,
      );
    }

    final warm = run(_answer('a1', 'first', status: EventStatus.done), 1);
    expect(warm.work.fastPath, TimelineFastPath.sameIdUpdate);
    expect(warm.work.itemIndexBuilds, 1);
    expect(warm.work.itemIndexEntries, 4);
    expect(warm.work.itemIndexScans, 4);
    expect(warm.work.runningScanVisits, 0);
    expect(warm.runningEventCount, 1);
    final plan = run(_answer('a2', 'second', status: EventStatus.done), 2);
    expect(plan.work.fastPath, TimelineFastPath.sameIdUpdate);
    expect(plan.work.itemIndexBuilds, 0);
    expect(plan.work.itemIndexReuses, 1);
    expect(plan.work.eventIdIndexBuilds, 0);
    expect(plan.work.eventIdIndexReuses, 1);
    expect(plan.work.previousIdSetRebuilt, isFalse);
    expect(plan.work.runningScanVisits, 0);
    expect(plan.runningEventCount, 1);
  });

  test('running count and replayable root invalidation match event state', () {
    final events = [
      _user('root-old', turnId: 't1', requestId: 'r1', messageId: 'm1', replayable: true),
      _answer('a1', 'done', turnId: 't1'),
      _user(
        'root-superseded',
        turnId: 't2',
        requestId: 'r2',
        messageId: 'm2',
        replayable: true,
        superseded: true,
      ),
      _user('root-latest', turnId: 't3', requestId: 'r3', messageId: 'm3', replayable: true),
      _answer('running-answer', 'streaming', status: EventStatus.running, turnId: 't3'),
    ];
    final items = projectConversationTimeline(events, includeActivityItem: false);
    final plan = _plan(
      previousEvents: events,
      nextEvents: events,
      previousItems: items,
    );
    expect(plan.runningEventCount, 1);
    expect(plan.work.runningScanVisits, events.length);
    expect(plan.latestReplayableRootIndex, 3);
    expect(plan.replayableRootScanVisits, 2);
    expect(plan.items.firstWhere((item) => item.id == 'root-latest'), isNotNull);

    final newer = _plan(
      previousEvents: events,
      nextEvents: events,
      previousItems: items,
      hasNewerHistory: true,
    );
    expect(newer.latestReplayableRootIndex, -1);
    expect(newer.replayableRootScanVisits, 0);
  });
}
