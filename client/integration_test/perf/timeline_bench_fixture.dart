import 'dart:convert';
import 'dart:io';

import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';

/// One scripted benchmark operation expanded from a fixture phase.
///
/// `expectedRetained` is the handed-down retained-window expectation after the
/// operation. The harness verifies the real store window against it.
class TimelineBenchOperation {
  const TimelineBenchOperation({
    required this.op,
    required this.expectedRetained,
    this.kind,
    this.status,
    this.id,
    this.eventId,
    this.text = '',
    this.runId,
    this.metadata,
    this.tool,
    this.historyPairs = 0,
    this.targetRequestId,
    this.targetTurnId,
    this.targetRunId,
    this.targetMessageId,
  });

  final String op;
  final int expectedRetained;
  final EventKind? kind;
  final EventStatus? status;
  final String? id;
  final String? eventId;
  final String text;
  final String? runId;
  final Map<String, dynamic>? metadata;
  final Map<String, dynamic>? tool;
  final int historyPairs;
  final String? targetRequestId;
  final String? targetTurnId;
  final String? targetRunId;
  final String? targetMessageId;
}

class TimelineBenchFixture {
  const TimelineBenchFixture({
    required this.name,
    required this.operations,
    required this.expectedRetainedEvents,
  });

  final String name;
  final List<TimelineBenchOperation> operations;
  final int expectedRetainedEvents;
}

Object? _expandPlaceholders(Object? value, int repeatIndex) {
  if (value is String) {
    return value.replaceAll('{r}', '$repeatIndex');
  }
  if (value is List) {
    return <Object?>[
      for (final entry in value) _expandPlaceholders(entry, repeatIndex),
    ];
  }
  if (value is Map) {
    return <String, dynamic>{
      for (final entry in value.entries) entry.key.toString(): _expandPlaceholders(entry.value, repeatIndex),
    };
  }
  return value;
}

Map<String, dynamic> _expandedMap(Object? value, int repeatIndex) {
  final expanded = _expandPlaceholders(value, repeatIndex);
  if (expanded is! Map<String, dynamic>) {
    throw const FormatException('fixture map field must be an object');
  }
  return expanded;
}

T _enumByName<T extends Enum>(List<T> values, String name, String label) {
  for (final value in values) {
    if (value.name == name) return value;
  }
  throw FormatException('unknown $label "$name"');
}

TimelineBenchOperation _parseOperation(
  Map<String, dynamic> template,
  int repeatIndex,
  int previousExpectedRetained,
) {
  final expanded = _expandedMap(template, repeatIndex);
  final op = (expanded['op'] as String? ?? 'append').toLowerCase();
  final rawExpected = expanded['expectedRetained'];
  final rawDelta = expanded['expectedRetainedDelta'];
  final int expectedRetained;
  if (rawExpected is int) {
    expectedRetained = rawExpected;
  } else if (rawDelta is int) {
    expectedRetained = previousExpectedRetained + rawDelta;
  } else if (op == 'history') {
    expectedRetained = preliminaryHistoryPairs(expanded) * 2;
  } else {
    throw FormatException(
      'fixture operation "$op" must declare expectedRetained or expectedRetainedDelta',
    );
  }
  if (op == 'history') {
    return TimelineBenchOperation(
      op: op,
      expectedRetained: expectedRetained,
      historyPairs: preliminaryHistoryPairs(expanded),
    );
  }
  if (op == 'replay') {
    return TimelineBenchOperation(
      op: op,
      expectedRetained: expectedRetained,
      targetRequestId: expanded['targetRequestId'] as String?,
      targetTurnId: expanded['targetTurnId'] as String?,
      targetRunId: expanded['targetRunId'] as String?,
      targetMessageId: expanded['targetMessageId'] as String?,
    );
  }
  if (op != 'append' && op != 'update') {
    throw FormatException('unsupported fixture operation "$op"');
  }
  final kind = _enumByName(
    EventKind.values,
    expanded['kind'] as String? ?? 'finalAnswer',
    'event kind',
  );
  final status = _enumByName(
    EventStatus.values,
    expanded['status'] as String? ?? 'done',
    'event status',
  );
  return TimelineBenchOperation(
    op: op,
    expectedRetained: expectedRetained,
    kind: kind,
    status: status,
    id: expanded['id'] as String?,
    eventId: expanded['eventId'] as String?,
    text: expanded['text'] as String? ?? '',
    runId: expanded['runId'] as String?,
    metadata: expanded['metadata'] == null ? null : _expandedMap(expanded['metadata'], repeatIndex),
    tool: expanded['tool'] == null ? null : _expandedMap(expanded['tool'], repeatIndex),
  );
}

int preliminaryHistoryPairs(Map<String, dynamic> expanded) {
  final pairs = expanded['historyPairs'];
  if (pairs is! int || pairs < 0) {
    throw const FormatException('history operation requires non-negative historyPairs');
  }
  return pairs;
}

TimelineBenchFixture loadTimelineBenchFixture(String path) {
  final raw = File(path).readAsStringSync();
  final decoded = jsonDecode(raw);
  if (decoded is! Map<String, dynamic>) {
    throw const FormatException('fixture root must be a JSON object');
  }
  final phases = decoded['phases'];
  if (phases is! List || phases.isEmpty) {
    throw const FormatException('fixture phases must be a non-empty list');
  }
  final operations = <TimelineBenchOperation>[];
  var expectedRetained = 0;
  for (final phaseValue in phases) {
    if (phaseValue is! Map<String, dynamic>) {
      throw const FormatException('fixture phase must be an object');
    }
    final repeatValue = phaseValue['repeat'];
    final repeat = repeatValue is int && repeatValue > 0 ? repeatValue : 1;
    final templates = phaseValue['operations'];
    if (templates is! List || templates.isEmpty) {
      throw const FormatException('fixture phase operations must be a non-empty list');
    }
    for (var r = 0; r < repeat; r++) {
      for (final template in templates) {
        if (template is! Map<String, dynamic>) {
          throw const FormatException('fixture operation must be an object');
        }
        final operation = _parseOperation(template, r, expectedRetained);
        expectedRetained = operation.expectedRetained;
        operations.add(operation);
      }
    }
    final postTemplates = phaseValue['postOperations'];
    if (postTemplates != null) {
      if (postTemplates is! List) {
        throw const FormatException('fixture postOperations must be a list');
      }
      for (final template in postTemplates) {
        if (template is! Map<String, dynamic>) {
          throw const FormatException('fixture postOperation must be an object');
        }
        final operation = _parseOperation(template, repeat - 1, expectedRetained);
        expectedRetained = operation.expectedRetained;
        operations.add(operation);
      }
    }
  }
  if (operations.isEmpty) {
    throw const FormatException('fixture must expand to at least one operation');
  }
  return TimelineBenchFixture(
    name: decoded['name'] as String? ?? 'synthetic-timeline',
    operations: operations,
    expectedRetainedEvents: expectedRetained,
  );
}

CanonicalEvent materializeBenchOperationEvent(
  TimelineBenchOperation operation, {
  required int index,
  required String sessionId,
  required DateTime epoch,
}) {
  if (operation.id == null || operation.kind == null) {
    throw const FormatException('only append/update operations materialize events');
  }
  return CanonicalEvent(
    id: operation.id!,
    eventId: operation.eventId,
    kind: operation.kind!,
    status: operation.status ?? EventStatus.done,
    text: operation.text,
    timestamp: epoch.add(Duration(milliseconds: index)),
    sessionId: sessionId,
    runId: operation.runId,
    metadata: operation.metadata,
    tool: operation.tool,
  );
}

List<CanonicalEvent> materializeBenchHistory(
  TimelineBenchOperation operation, {
  required int index,
  required String sessionId,
  required DateTime epoch,
}) {
  final events = <CanonicalEvent>[];
  for (var pair = 0; pair < operation.historyPairs; pair++) {
    final turnId = 'history-turn-$index-$pair';
    final runId = 'history-run-$index-$pair';
    final timestamp = epoch.add(Duration(milliseconds: index * 100 + pair * 2));
    events.add(
      CanonicalEvent(
        id: 'history-$index-$pair-root',
        kind: EventKind.userMessage,
        text: 'Synthetic history prompt $index/$pair for retained-window measurement.',
        timestamp: timestamp,
        sessionId: sessionId,
        runId: runId,
        metadata: <String, dynamic>{
          'turn_id': turnId,
          'request_id': 'history-req-$index-$pair',
          'message_id': 'history-msg-$index-$pair',
          'input_kind': 'root_turn',
          'replay_eligible': true,
        },
      ),
    );
    events.add(
      CanonicalEvent(
        id: 'history-$index-$pair-answer',
        kind: EventKind.finalAnswer,
        status: EventStatus.done,
        text: 'Synthetic history answer $index/$pair for retained-window measurement.',
        timestamp: timestamp.add(const Duration(milliseconds: 1)),
        sessionId: sessionId,
        runId: runId,
        metadata: <String, dynamic>{'turn_id': turnId},
      ),
    );
  }
  return events;
}
