import 'dart:convert';
import 'dart:ui';

import 'package:sanad_client/features/conversations/data/repositories/view_image_media_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';
import 'package:sanad_client/features/conversations/presentation/utils/text_utils.dart';
import 'package:sanad_client/features/conversations/presentation/utils/tool_presentation_helper.dart';

enum ConversationActivityKind { reasoning, runningTool, thinking }

class ConversationActivity {
  const ConversationActivity._({
    required this.kind,
    this.event,
  });

  const ConversationActivity.reasoning(CanonicalEvent event)
    : this._(kind: ConversationActivityKind.reasoning, event: event);

  const ConversationActivity.runningTool(CanonicalEvent event)
    : this._(kind: ConversationActivityKind.runningTool, event: event);

  const ConversationActivity.thinking() : this._(kind: ConversationActivityKind.thinking);

  final ConversationActivityKind kind;
  final CanonicalEvent? event;
}

class ConversationTimelineItem {
  const ConversationTimelineItem._({
    required this.id,
    required this.events,
    this.toolSummary,
    this.generatedPictures = false,
    this.activity,
    this.pendingCards = const [],
  });

  factory ConversationTimelineItem.event(CanonicalEvent event) => ConversationTimelineItem._(
    id: event.id,
    events: [event],
  );

  /// Generated pictures of one run, drawn outside every tool group in call
  /// order so each picture keeps its own place in the timeline.
  factory ConversationTimelineItem.generatedPictures(List<CanonicalEvent> events) {
    assert(events.isNotEmpty);
    final stableEvents = List<CanonicalEvent>.unmodifiable(events);
    return ConversationTimelineItem._(
      id: stableEvents.first.id,
      events: stableEvents,
      generatedPictures: true,
    );
  }

  factory ConversationTimelineItem.toolGroup(List<CanonicalEvent> events) {
    assert(events.isNotEmpty);
    final stableEvents = List<CanonicalEvent>.unmodifiable(events);
    return ConversationTimelineItem._(
      id: stableEvents.first.id,
      events: stableEvents,
      toolSummary: ToolGroupSummary.fromEvents(stableEvents),
    );
  }

  factory ConversationTimelineItem.activity({
    required String id,
    required ConversationActivity activity,
  }) => ConversationTimelineItem._(
    id: id,
    events: const [],
    activity: activity,
  );

  /// One waiting run at its place in the timeline: the pending cards that
  /// belong after the same call, in request order.
  ///
  /// [anchorId] is the call id (or `tail` for requests whose call is not in the
  /// loaded window), so the row keeps its identity while cards are added to or
  /// answered from the run.
  factory ConversationTimelineItem.pendingCards(
    List<DeviceSuspendedRequest> cards, {
    required String anchorId,
  }) => ConversationTimelineItem._(
    id: 'pending-cards:$anchorId',
    events: const [],
    pendingCards: List<DeviceSuspendedRequest>.unmodifiable(cards),
  );

  final String id;
  final List<CanonicalEvent> events;
  final ToolGroupSummary? toolSummary;

  /// Whether this row holds generated pictures drawn outside a tool group.
  final bool generatedPictures;
  final ConversationActivity? activity;

  /// The waiting cards rendered after this row, in request order. Empty for
  /// every event row.
  final List<DeviceSuspendedRequest> pendingCards;

  bool get isToolGroup => toolSummary != null;
  bool get isGeneratedPictures => generatedPictures;
  bool get isActivity => activity != null;
  bool get isPendingCards => pendingCards.isNotEmpty;
  CanonicalEvent get event => events.single;
  bool containsEventId(String eventId) => events.any(
    (event) => event.id == eventId || event.eventId == eventId,
  );
}

List<ConversationTimelineItem> projectConversationTimeline(
  List<CanonicalEvent> events, {
  List<ConversationTimelineItem> previousItems = const [],
  bool activityEligible = false,
  bool includeActivityItem = true,
  List<DeviceSuspendedRequest> pendingCards = const [],
}) {
  final items = <ConversationTimelineItem>[];
  final toolRun = <CanonicalEvent>[];
  final generatedRun = <CanonicalEvent>[];
  final runCallIds = <String>[];
  final previousById = {
    for (final item in previousItems) item.id: item,
  };
  final cardsByCallId = <String, List<DeviceSuspendedRequest>>{};
  for (final request in pendingCards) {
    final callId = request.toolCallId;
    if (callId == null || callId.isEmpty) continue;
    (cardsByCallId[callId] ??= <DeviceSuspendedRequest>[]).add(request);
  }
  final placedRequestIds = <String>{};

  /// Renders the cards of [callId] right after the row that call belongs to.
  /// A card whose call never appears stays for the tail run at the end.
  void appendPendingCardsFor(String? callId) {
    if (callId == null || callId.isEmpty) return;
    final cards = cardsByCallId.remove(callId);
    if (cards == null) return;
    placedRequestIds.addAll(cards.map((card) => card.requestId));
    items.add(
      ConversationTimelineItem.pendingCards(cards, anchorId: callId),
    );
  }

  final currentTurnStart = events.lastIndexWhere(
    (event) => event.kind == EventKind.userMessage && !event.isBackgroundResult,
  );
  final currentTurnEvents = events.skip(currentTurnStart + 1).toList(growable: false);
  // The first entry of every moved call, by the task id both entries carry, so
  // a finished background tool can be drawn again from its own call.
  final callByTaskId = <String, CanonicalEvent>{};
  for (final event in events) {
    final taskId = event.background?.taskId;
    if (taskId == null) continue;
    final existing = callByTaskId[taskId];
    if (existing == null || (existing.toolInput == null && event.toolInput != null)) {
      callByTaskId[taskId] = event;
    }
  }

  ConversationTimelineItem reuseOrCreate(
    List<CanonicalEvent> projectedEvents, {
    required bool asGroup,
    bool asPictures = false,
  }) {
    final previous = previousById[projectedEvents.first.id];
    if (previous != null &&
        previous.isToolGroup == asGroup &&
        previous.isGeneratedPictures == asPictures &&
        previous.events.length == projectedEvents.length &&
        _sameEventInstances(previous.events, projectedEvents)) {
      return previous;
    }
    return asPictures
        ? ConversationTimelineItem.generatedPictures(projectedEvents)
        : asGroup
        ? ConversationTimelineItem.toolGroup(projectedEvents)
        : ConversationTimelineItem.event(projectedEvents.single);
  }

  void flushTools() {
    if (toolRun.isEmpty) return;
    items.add(
      reuseOrCreate(toolRun, asGroup: toolRun.length > 1),
    );
    toolRun.clear();
    for (final callId in runCallIds) {
      appendPendingCardsFor(callId);
    }
    runCallIds.clear();
  }

  void flushGeneratedPictures() {
    if (generatedRun.isEmpty) return;
    items.add(reuseOrCreate(generatedRun, asGroup: false, asPictures: true));
    generatedRun.clear();
  }

  void flushRuns() {
    flushTools();
    flushGeneratedPictures();
  }

  for (final event in events) {
    if (event.isBackgroundResult) {
      // Only terminal results join the surrounding tool run. Other results
      // keep their standalone presentation.
      final toolEvent = _backgroundResultToolEvent(event, callByTaskId[event.backgroundTaskId]);
      if (toolEvent != null && toolEvent.toolName == 'shell_execute') {
        toolRun.add(toolEvent);
        if (toolEvent.toolCallId case final callId? when callId.isNotEmpty) {
          runCallIds.add(callId);
        }
        continue;
      }
      flushRuns();
      items.add(reuseOrCreate([toolEvent ?? event], asGroup: false));
      appendPendingCardsFor(event.toolCallId);
      continue;
    }
    if (event.isFailedTurn) {
      // A failed-turn card is a standalone row, never collapsed into a tool
      // group or replaced by running activity.
      flushRuns();
      items.add(reuseOrCreate([event], asGroup: false));
      appendPendingCardsFor(event.toolCallId);
      continue;
    }
    if (event.kind == EventKind.reasoning) {
      continue;
    }
    final isAskUser = event.kind == EventKind.toolCall && event.toolName == 'system_ask_user';
    if (isAskUser) {
      flushRuns();
      if (event.status != EventStatus.running) {
        items.add(reuseOrCreate([event], asGroup: false));
      }
      // A running ask row is hidden; its waiting card holds the place.
      appendPendingCardsFor(event.toolCallId);
      continue;
    }

    if (event.kind == EventKind.toolCall) {
      // Generated calls are no boundary for the ordinary group: the turn's
      // ordinary calls group exactly as if the generated ones were absent,
      // while the generated calls of the turn collect in call order.
      if (_isGeneratedPicture(event, cardsByCallId)) {
        generatedRun.add(event);
        continue;
      }
      toolRun.add(event);
      if (event.toolCallId case final callId? when callId.isNotEmpty) {
        runCallIds.add(callId);
      }
      continue;
    }

    flushRuns();
    items.add(reuseOrCreate([event], asGroup: false));
    appendPendingCardsFor(event.toolCallId);
  }

  flushRuns();
  if (includeActivityItem) {
    ConversationTimelineItem? previousActivity;
    for (final item in previousItems.reversed) {
      if (item.isActivity) {
        previousActivity = item;
        break;
      }
    }
    _appendCurrentActivity(
      items,
      currentTurnEvents,
      activityEligible: activityEligible,
      previousActivity: previousActivity,
    );
  }
  final unplaced = [
    for (final request in pendingCards)
      if (!placedRequestIds.contains(request.requestId)) request,
  ];
  if (unplaced.isNotEmpty) {
    // A request whose call is not in the loaded window is never dropped.
    items.add(ConversationTimelineItem.pendingCards(unplaced, anchorId: 'tail'));
  }
  return List<ConversationTimelineItem>.unmodifiable(items);
}

/// The index of the newest timeline item that carries a user message, or -1.
int lastUserTimelineItemIndex(List<ConversationTimelineItem> items) {
  for (var index = items.length - 1; index >= 0; index--) {
    if (items[index].events.any((event) => event.kind == EventKind.userMessage)) {
      return index;
    }
  }
  return -1;
}

/// Whether [event] is a generated picture that stands outside every tool
/// group.
///
/// A running call stands outside only on positive evidence that it really
/// began executing (its permission gate passed or it needed none): the
/// Agent's additive `execution_started` marker, never the mere absence of a
/// waiting card, so no frame appears before the user allowed it. A call whose
/// suspension still waits for the user stays in the tool run as today. A
/// terminal call (picture, failed, or cancelled) keeps its outside place so
/// cancellation never moves it back among the ordinary tools.
bool _isGeneratedPicture(
  CanonicalEvent event,
  Map<String, List<DeviceSuspendedRequest>> pendingByCallId,
) {
  if (event.kind != EventKind.toolCall) return false;
  final toolName = ToolPresentationHelper.resolveToolCall(event).name;
  if (toolName != 'generate_image' && toolName != 'show_image') {
    return false;
  }
  final shown = toolName == 'show_image';
  switch (event.status) {
    case EventStatus.cancelled:
    // A failed shown picture stays inside the tool group as a normal row.
    case EventStatus.error:
      return !shown;
    case EventStatus.done:
      return event.viewImageMedia != null;
    case EventStatus.running:
      if (event.tool?['execution_started'] != true) return false;
      final callId = event.toolCallId;
      if (callId != null &&
          (pendingByCallId[callId]?.isNotEmpty ?? false)) {
        return false;
      }
      return true;
  }
}

/// The tool output carried by a machine-origin background result entry.
///
/// The second entry's text is the Agent's own summary (`Background task ...`,
/// `Tool: ...`, then `Output:` followed by the tool output). A reader that
/// wants only the tool output reads this section.
// shortcut: the `Output:` section is pinned by the Agent's background result
// copy; if that wording changes, expose the structured output on the entry.
String? backgroundResultToolOutput(CanonicalEvent event) {
  if (!event.isBackgroundResult) return null;
  final text = event.text;
  const marker = '\nOutput:\n';
  final index = text.indexOf(marker);
  if (index < 0) return null;
  final output = text.substring(index + marker.length).trimRight();
  return output.isEmpty ? null : output;
}

/// The second appearance of a finished background tool: the same ordinary tool
/// row, placed where its result arrived.
///
/// The entry is paired with its call by task id. When the call is outside the
/// loaded history window the entry's own tool name and arguments are used, so
/// the row still names the tool it ran. An entry that carries neither keeps its
/// plain readable row ([null]).
CanonicalEvent? _backgroundResultToolEvent(CanonicalEvent entry, CanonicalEvent? call) {
  final toolName = call?.toolName ?? _entryText('background_tool_name', entry);
  final input = call?.toolInput ?? _decodedArguments(entry.metadata?['background_tool_arguments']);
  if (toolName == null || input == null) return null;
  // The whole run, never a completion interval: the entry arrives after the
  // call ended, so `entry.timestamp - started_at` is only the time to the
  // move. The Agent carries the settlement duration on the entry (live and
  // reloaded); a still-loaded call row keeps its own recorded runtime.
  final runtimeMs = _entryRuntimeMs(entry) ?? call?.runtimeMs;
  final statusToken = (entry.backgroundTaskStatus ?? '').replaceAll('_', '').toLowerCase();
  final completed =
      entry.status == EventStatus.done &&
      (statusToken.isEmpty ||
          const {'done', 'delivered', 'finished', 'completed'}.contains(statusToken));
  return CanonicalEvent(
    id: '${entry.id}:result',
    kind: EventKind.toolCall,
    status: entry.status,
    timestamp: entry.timestamp,
    sessionId: entry.sessionId,
    runId: entry.runId,
    toolCallId: toolName == 'shell_execute' ? call?.toolCallId ?? entry.toolCallId : null,
    metadata: completed ? const {'background_result_finished': true} : null,
    tool: {
      'name': toolName,
      'input': input,
      'output': backgroundResultToolOutput(entry) ?? entry.text,
      'isError': entry.status == EventStatus.error,
    },
    runtimeMs: runtimeMs != null && runtimeMs >= 0 ? runtimeMs : null,
  );
}

String? _entryText(String key, CanonicalEvent event) {
  final value = event.metadata?[key]?.toString().trim();
  return value == null || value.isEmpty ? null : value;
}

/// The whole-run duration the Agent carried from the task's settlement, if
/// any. Absent for an entry written by an older Agent and for a
/// restart-recovered task that had no live start to measure.
int? _entryRuntimeMs(CanonicalEvent entry) {
  final value = entry.metadata?['background_runtime_ms'];
  if (value is int) return value;
  if (value is num) return value.toInt();
  return null;
}

dynamic _decodedArguments(Object? raw) {
  if (raw is Map) return Map<String, dynamic>.from(raw);
  if (raw is String) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } catch (_) {}
  }
  return null;
}

ConversationActivity? resolveCurrentActivity(
  List<CanonicalEvent> events, {
  bool activityEligible = false,
}) {
  if (!activityEligible || events.isEmpty) return null;

  final currentTurnStart = events.lastIndexWhere(
    (event) => event.kind == EventKind.userMessage && !event.isBackgroundResult,
  );
  final currentTurnEvents = events.skip(currentTurnStart + 1).toList(growable: false);
  if (currentTurnEvents.isEmpty) return null;

  final latestEvent = currentTurnEvents.last;
  if (latestEvent.isFailedTurn || latestEvent.status == EventStatus.error || latestEvent.kind == EventKind.error) {
    return null;
  }

  final activeReasoning = latestEvent.kind == EventKind.reasoning && latestEvent.status == EventStatus.running
      ? latestEvent
      : null;

  CanonicalEvent? runningTool;
  for (final event in currentTurnEvents.reversed) {
    if (event.kind == EventKind.toolCall &&
        event.toolName != 'system_ask_user' &&
        event.status == EventStatus.running) {
      runningTool = event;
      break;
    }
  }

  if (activeReasoning != null) {
    return ConversationActivity.reasoning(activeReasoning);
  } else if (runningTool != null) {
    return ConversationActivity.runningTool(runningTool);
  }

  return const ConversationActivity.thinking();
}

String? resolveLatestToolDescription(List<CanonicalEvent> events) {
  final currentTurnStart = events.lastIndexWhere(
    (event) => event.kind == EventKind.userMessage && !event.isBackgroundResult,
  );
  final currentTurnEvents = events.skip(currentTurnStart + 1);
  for (final event in currentTurnEvents.toList().reversed) {
    if (event.kind == EventKind.toolCall && event.status == EventStatus.running) {
      final input = event.toolInput;
      Map<String, dynamic> mapInput = {};
      if (input is Map) {
        mapInput = Map<String, dynamic>.from(input);
      } else if (input is String) {
        try {
          final decoded = jsonDecode(input);
          if (decoded is Map) mapInput = Map<String, dynamic>.from(decoded);
        } catch (_) {}
      }
      final desc = mapInput['description']?.toString().trim();
      if (desc != null && desc.isNotEmpty) {
        return desc;
      }
    }
  }
  return null;
}

bool resolveConversationIsRtl(List<CanonicalEvent> events) {
  for (final event in events.reversed) {
    if (event.kind == EventKind.userMessage &&
        !event.isBackgroundResult &&
        event.text.trim().isNotEmpty) {
      return TextUtils.getTextDirection(event.text) == TextDirection.rtl;
    }
  }
  return false;
}

void _appendCurrentActivity(
  List<ConversationTimelineItem> items,
  List<CanonicalEvent> currentTurnEvents, {
  required bool activityEligible,
  required ConversationTimelineItem? previousActivity,
}) {
  if (!activityEligible || currentTurnEvents.isEmpty) return;

  final latestEvent = currentTurnEvents.last;
  if (latestEvent.isFailedTurn || latestEvent.status == EventStatus.error || latestEvent.kind == EventKind.error) {
    return;
  }

  final activeReasoning = latestEvent.kind == EventKind.reasoning && latestEvent.status == EventStatus.running
      ? latestEvent
      : null;
  ConversationTimelineItem? activeGroup;
  if (latestEvent.kind == EventKind.toolCall && latestEvent.toolName != 'system_ask_user') {
    for (final item in items.reversed) {
      if (item.isToolGroup && item.containsEventId(latestEvent.id)) {
        activeGroup = item;
        break;
      }
    }
  }

  ConversationActivity? activity;
  if (activeReasoning != null) {
    activity = ConversationActivity.reasoning(activeReasoning);
  } else if (activeGroup != null) {
    CanonicalEvent? runningTool;
    for (final event in activeGroup.events.reversed) {
      if (event.status == EventStatus.running) {
        runningTool = event;
        break;
      }
    }
    activity = runningTool == null
        ? const ConversationActivity.thinking()
        : ConversationActivity.runningTool(runningTool);
  }

  if (activity == null) {
    final isTemporaryStandaloneTool =
        latestEvent.kind == EventKind.toolCall && latestEvent.toolName != 'system_ask_user';
    if (isTemporaryStandaloneTool && previousActivity != null) {
      items.add(previousActivity);
    }
    return;
  }
  final identityEvent = activeGroup?.events.first ?? activeReasoning!;
  final turnIdentity = identityEvent.runId ?? identityEvent.sessionId ?? identityEvent.modelStepId ?? identityEvent.id;
  items.add(
    ConversationTimelineItem.activity(
      id: 'conversation-activity:$turnIdentity',
      activity: activity,
    ),
  );
}

bool _sameEventInstances(
  List<CanonicalEvent> previous,
  List<CanonicalEvent> current,
) {
  for (var index = 0; index < current.length; index++) {
    if (!identical(previous[index], current[index])) return false;
  }
  return true;
}

class ToolGroupCountMetric {
  const ToolGroupCountMetric({
    required this.key,
    required this.value,
    required this.singularLabel,
    required this.pluralLabel,
  });

  final String key;
  final int value;
  final String singularLabel;
  final String pluralLabel;

  String get suffix => ' ${value == 1 ? singularLabel : pluralLabel}';
}

class ToolGroupSummary {
  const ToolGroupSummary({
    required this.toolCounts,
    required this.readFiles,
    required this.modifiedFiles,
    required this.addedLines,
    required this.removedLines,
  });

  factory ToolGroupSummary.fromEvents(List<CanonicalEvent> events) {
    final toolCounts = <String, int>{};
    final readFiles = <String>{};
    final modifiedFiles = <String>{};
    var addedLines = 0;
    var removedLines = 0;

    for (final event in events) {
      final resolved = ToolPresentationHelper.resolveToolCall(event);
      final name = resolved.name.isEmpty ? 'tool' : resolved.name;
      // A shown or generated picture never counts in the group title.
      if (name == 'show_image' || name == 'generate_image') continue;
      final label = _summaryLabel(name);
      toolCounts[label] = (toolCounts[label] ?? 0) + 1;

      if (!_isFileRead(name) && !_isFileMutation(name)) continue;
      final input = _mapValue(resolved.input);
      final output = _mapValue(event.toolOutput);
      final path = _canonicalPath(
        input['path'] ?? input['file_path'] ?? output['filePath'] ?? output['path'] ?? _nestedFilePath(output['file']),
      );

      if (_isFileRead(name) && path != null) {
        readFiles.add(path);
      }
      if (_isFileMutation(name) && path != null) {
        modifiedFiles.add(path);
      }

      final changes = _lineChanges(name, input, output);
      addedLines += changes.$1;
      removedLines += changes.$2;
    }

    return ToolGroupSummary(
      toolCounts: Map<String, int>.unmodifiable(toolCounts),
      readFiles: Set<String>.unmodifiable(readFiles),
      modifiedFiles: Set<String>.unmodifiable(modifiedFiles),
      addedLines: addedLines,
      removedLines: removedLines,
    );
  }

  final Map<String, int> toolCounts;
  final Set<String> readFiles;
  final Set<String> modifiedFiles;
  final int addedLines;
  final int removedLines;

  List<String> get activitySegments => [
    for (final entry in toolCounts.entries) '${entry.value} ${entry.value == 1 ? entry.key : _pluralLabel(entry.key)}',
  ];

  List<ToolGroupCountMetric> get headerMetrics {
    final metrics = <ToolGroupCountMetric>[];
    const fileLabels = {
      'file read',
      'file write',
      'file edit',
      'file search',
    };
    final skillLoads = toolCounts['skill load'] ?? 0;
    if (skillLoads > 0) {
      metrics.add(
        ToolGroupCountMetric(
          key: 'skill-load',
          value: skillLoads,
          singularLabel: 'skill load',
          pluralLabel: 'skill loads',
        ),
      );
    }
    for (final entry in toolCounts.entries) {
      if (fileLabels.contains(entry.key) || entry.key == 'skill load') {
        continue;
      }
      metrics.add(
        ToolGroupCountMetric(
          key: entry.key,
          value: entry.value,
          singularLabel: entry.key,
          pluralLabel: _pluralLabel(entry.key),
        ),
      );
    }

    final fileSearches = toolCounts['file search'] ?? 0;
    if (fileSearches > 0) {
      metrics.add(
        ToolGroupCountMetric(
          key: 'file-search',
          value: fileSearches,
          singularLabel: 'file search',
          pluralLabel: 'file searches',
        ),
      );
    }
    final fileReads = toolCounts['file read'] ?? 0;
    if (fileReads > 0) {
      metrics.add(
        ToolGroupCountMetric(
          key: 'file-read',
          value: fileReads,
          singularLabel: 'file explore',
          pluralLabel: 'file explores',
        ),
      );
    }
    if (modifiedFiles.isNotEmpty) {
      metrics.add(
        ToolGroupCountMetric(
          key: 'modified-files',
          value: modifiedFiles.length,
          singularLabel: 'file modified',
          pluralLabel: 'files modified',
        ),
      );
    }
    return List<ToolGroupCountMetric>.unmodifiable(metrics);
  }

  static String _pluralLabel(String label) {
    if (label.endsWith('search')) return '${label}es';
    if (label.endsWith('fetch')) return '${label}es';
    if (label.endsWith('y')) return '${label.substring(0, label.length - 1)}ies';
    return '${label}s';
  }

  static String _summaryLabel(String rawName) {
    final name = rawName.toLowerCase();
    if (name.startsWith('mcp__')) {
      final parts = name.split('__');
      final server = parts.length > 1 && parts[1].isNotEmpty ? parts[1].replaceAll(RegExp(r'[_-]+'), ' ') : 'mcp';
      return '$server tool';
    }
    if (name == 'file_read' || name.endsWith('__file_read')) {
      return 'file read';
    }
    if (name == 'file_write' || name.endsWith('__file_write')) {
      return 'file write';
    }
    if (name == 'file_edit' || name.endsWith('__file_edit')) {
      return 'file edit';
    }
    if (name == 'search_glob' ||
        name == 'search_grep' ||
        name.endsWith('__search_glob') ||
        name.endsWith('__search_grep')) {
      return 'file search';
    }
    if (name == 'shell_execute' || name.contains('terminal')) {
      return 'terminal run';
    }
    if (name == 'web_search') return 'web search';
    if (name == 'web_fetch') return 'web fetch';
    if (name == 'skill_load') return 'skill load';
    if (name == 'view_image' || name.endsWith('__view_image')) return 'view image';
    if (name == 'tool_search') return 'capability search';
    return ToolPresentationHelper.cleanToolTitle(rawName).toLowerCase();
  }

  static bool _isFileRead(String name) {
    final normalized = name.toLowerCase();
    return normalized == 'file_read' || normalized.endsWith('__file_read');
  }

  static bool _isFileMutation(String name) {
    final normalized = name.toLowerCase();
    return normalized == 'file_write' ||
        normalized == 'file_edit' ||
        normalized.endsWith('__file_write') ||
        normalized.endsWith('__file_edit');
  }

  static (int, int) _lineChanges(
    String name,
    Map<String, dynamic> input,
    Map<String, dynamic> output,
  ) {
    final normalized = name.toLowerCase();
    if (normalized == 'file_write' || normalized.endsWith('__file_write')) {
      return (_lineCount(input['content']?.toString()), 0);
    }
    if (normalized != 'file_edit' && !normalized.endsWith('__file_edit')) {
      return (0, 0);
    }

    final oldString = input['old_string']?.toString();
    final newString = input['new_string']?.toString();
    if (oldString != null || newString != null) {
      return (_lineCount(newString), _lineCount(oldString));
    }

    final patch = output['patch']?.toString();
    if (patch == null || patch.trim().isEmpty) return (0, 0);
    var added = 0;
    var removed = 0;
    for (final line in const LineSplitter().convert(patch)) {
      if (line.startsWith('+') && !line.startsWith('+++')) {
        added++;
      } else if (line.startsWith('-') && !line.startsWith('---')) {
        removed++;
      }
    }
    return (added, removed);
  }

  static int _lineCount(String? value) {
    if (value == null || value.isEmpty) return 0;
    return '\n'.allMatches(value).length + 1;
  }

  static Map<String, dynamic> _mapValue(dynamic value) {
    if (value is Map) return Map<String, dynamic>.from(value);
    if (value is String) {
      try {
        final decoded = jsonDecode(value);
        if (decoded is Map) return Map<String, dynamic>.from(decoded);
      } catch (_) {}
    }
    return const {};
  }

  static dynamic _nestedFilePath(dynamic value) {
    if (value is! Map) return null;
    return value['filePath'] ?? value['path'];
  }

  static String? _canonicalPath(dynamic value) {
    final path = value?.toString().trim();
    if (path == null || path.isEmpty) return null;
    return path.replaceAll('\\', '/').replaceAll(RegExp(r'/+$'), '');
  }
}
