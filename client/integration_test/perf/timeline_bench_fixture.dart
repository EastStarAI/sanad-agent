import 'dart:convert';
import 'dart:io';

import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';

/// Synthetic timeline benchmark fixture.
///
/// Schema:
/// `{ "name": "...", "repeat": 40, "events": [ { "op": "append" | "update",
/// "kind": "userMessage", "status": "done", "text": "...", "id": "optional" } ] }`
///
/// `repeat` expands the event templates into a deterministic script with unique
/// ids (`bench-<repeatIndex>-<templateIndex>`) and a fixed timestamp sequence so
/// runs are comparable across SHAs and machines.
class TimelineBenchEvent {
  const TimelineBenchEvent({
    required this.op,
    required this.kind,
    required this.status,
    required this.text,
    this.templateId,
  });

  final String op;
  final EventKind kind;
  final EventStatus status;
  final String text;
  final String? templateId;
}

class TimelineBenchFixture {
  const TimelineBenchFixture({
    required this.name,
    required this.events,
  });

  final String name;
  final List<TimelineBenchEvent> events;
}

TimelineBenchFixture loadTimelineBenchFixture(String path) {
  final raw = File(path).readAsStringSync();
  final decoded = jsonDecode(raw);
  if (decoded is! Map<String, dynamic>) {
    throw const FormatException('fixture root must be a JSON object');
  }
  final templates = decoded['events'];
  if (templates is! List || templates.isEmpty) {
    throw const FormatException('fixture events must be a non-empty list');
  }
  final repeat = decoded['repeat'] is int ? decoded['repeat'] as int : 1;
  final events = <TimelineBenchEvent>[];
  for (var r = 0; r < repeat; r++) {
    for (final template in templates) {
      if (template is! Map<String, dynamic>) {
        throw const FormatException('fixture event must be an object');
      }
      final op = template['op'] as String? ?? 'append';
      final kind = EventKind.values.firstWhere(
        (value) => value.name == (template['kind'] as String? ?? 'finalAnswer'),
      );
      final status = EventStatus.values.firstWhere(
        (value) => value.name == (template['status'] as String? ?? 'done'),
      );
      final text = template['text'] as String? ?? '';
      events.add(
        TimelineBenchEvent(
          op: op,
          kind: kind,
          status: status,
          text: text,
          templateId: template['id'] as String?,
        ),
      );
    }
  }
  return TimelineBenchFixture(
    name: decoded['name'] as String? ?? 'synthetic-timeline',
    events: events,
  );
}

/// Builds the concrete canonical event for one fixture script entry.
CanonicalEvent materializeBenchEvent(
  TimelineBenchFixture fixture,
  int index, {
  required String sessionId,
  required DateTime epoch,
}) {
  final entry = fixture.events[index];
  final templateId = entry.templateId ?? 'event-$index';
  return CanonicalEvent(
    id: 'bench-$index-$templateId',
    kind: entry.kind,
    status: entry.status,
    text: entry.text,
    timestamp: epoch.add(Duration(milliseconds: index)),
    sessionId: sessionId,
    runId: 'bench-run',
  );
}
