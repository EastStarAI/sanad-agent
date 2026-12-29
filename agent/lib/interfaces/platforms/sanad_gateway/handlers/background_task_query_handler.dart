import 'dart:convert';

import 'package:sanad_agent/capabilities/runtime/interactive_request_answer.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/engine/runtime/tool_background_registry.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/background_tool_task_repository.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/runtime/background_result_delivery.dart';
import 'package:sanad_agent/interfaces/runtime/tool_argument_display.dart';
import 'package:sanad_agent/interfaces/wire_instant.dart';

import '../sanad_protocol_bridge.dart';

/// The Client's background task source (Task 927): one session's live tasks
/// plus a page of its finished ones, and the output of one task.
///
/// Both reads answer from the durable `background_tool_tasks` rows and the
/// live registry, never from the loaded history window, so a task that moved
/// outside the history tail is still listed. A finished task's outcome,
/// arguments and runtime come from its delivered second entry in history,
/// which survives a daemon restart; a running one answers its latest partial
/// output from the registry.
class BackgroundTaskQueryHandler {
  static const int defaultLimit = 10;
  static const int maxLimit = 50;

  /// Longest output tail one read returns; a longer output keeps its end.
  static const int maxOutputChars = 8000;

  final SessionManager _sessionManager;
  final SanadProtocolBridge _bridge;
  final PersistedRuntimeStateRepository? _persistedState;
  final ToolBackgroundRegistry? _backgroundTasks;
  final BackgroundResultDeliveryService? _delivery;

  BackgroundTaskQueryHandler({
    required SessionManager sessionManager,
    required SanadProtocolBridge bridge,
    PersistedRuntimeStateRepository? persistedState,
    ToolBackgroundRegistry? backgroundTasks,
    BackgroundResultDeliveryService? delivery,
  }) : _sessionManager = sessionManager,
       _bridge = bridge,
       _persistedState = persistedState,
       _backgroundTasks = backgroundTasks,
       _delivery = delivery;

  BackgroundToolTaskRepository? get _records => _persistedState?.backgroundTasks;

  Map<String, dynamic> buildListEnvelope(CanonicalEvent event) {
    final requestId = event.payload['request_id'];
    final sessionId = _sessionIdOf(event);
    if (sessionId.isEmpty) {
      return _error(
        CanonicalEventTypes.backgroundTasksList,
        requestId,
        'invalid_request',
        'session_id is required',
      );
    }
    final limit = _limitOf(event.payload['limit']);
    if (limit == null) {
      return _error(
        CanonicalEventTypes.backgroundTasksList,
        requestId,
        'invalid_limit',
        'limit must be an integer from 1 through $maxLimit.',
      );
    }
    final cursor = event.payload['cursor'];
    final pageCursor = cursor == null ? null : _decodeCursor(cursor, sessionId);
    if (cursor != null && pageCursor == null) {
      return _error(
        CanonicalEventTypes.backgroundTasksList,
        requestId,
        'invalid_cursor',
        'The cursor is not valid for this session.',
      );
    }
    final records = _records;
    final live = records?.findUnfinishedTasksForSession(sessionId) ?? const [];
    // The finished section lists terminal command tasks only; a question or a
    // secret request is shown while it waits, never among finished tasks.
    final page = records?.findFinishedPage(
          sessionId,
          limit: limit,
          beforeUpdatedAt: pageCursor?.updatedAt,
          beforeTaskId: pageCursor?.taskId,
          commandsOnly: true,
        ) ??
        (records: const <BackgroundToolTaskRecord>[], hasMore: false);
    final entries = _sessionManager.db.activeMessagesByMessageIds(
      sessionId,
      [
        for (final record in page.records)
          if (record.resultMessageId != null) record.resultMessageId!,
      ],
    );
    final nextCursor = page.hasMore && page.records.isNotEmpty
        ? _encodeCursor(sessionId, page.records.last)
        : null;
    return _bridge.buildAgentEventEnvelope(
      CanonicalEvent(
        type: CanonicalEventTypes.backgroundTasksList,
        sessionId: sessionId,
        payload: {
          'request_id': requestId,
          'session_id': sessionId,
          BackgroundTaskSourceWire.liveKey: [
            for (final record in live) _liveItem(record),
          ],
          BackgroundTaskSourceWire.finishedKey: [
            for (final record in page.records)
              _finishedItem(
                record,
                _entryFor(record, entries[record.resultMessageId]),
              ),
          ],
          BackgroundTaskSourceWire.hasMoreKey: page.hasMore,
          BackgroundTaskSourceWire.nextCursorKey: ?nextCursor,
        },
      ),
    );
  }

  Map<String, dynamic> buildOutputEnvelope(CanonicalEvent event) {
    final requestId = event.payload['request_id'];
    final sessionId = _sessionIdOf(event);
    final taskId = event.payload['task_id']?.toString().trim() ?? '';
    if (sessionId.isEmpty || taskId.isEmpty) {
      return _error(
        CanonicalEventTypes.backgroundTaskOutput,
        requestId,
        'invalid_request',
        'session_id and task_id are required',
      );
    }
    final record = _records?.findTask(taskId);
    if (record == null || record.sessionId != sessionId) {
      return _error(
        CanonicalEventTypes.backgroundTaskOutput,
        requestId,
        'task_not_found',
        'No background task with this id in this session.',
      );
    }
    final live = _backgroundTasks?.task(taskId);
    if (!record.status.isTerminal &&
        live != null &&
        live.sessionId == sessionId) {
      return _outputReply(
        requestId,
        sessionId,
        taskId,
        state: live.status.storageName,
        output: live.partialOutput.trimRight(),
      );
    }
    final messageId = record.resultMessageId;
    final entry = _entryFor(
      record,
      messageId == null
          ? null
          : _sessionManager.db
                .activeMessagesByMessageIds(sessionId, [messageId])[messageId],
    );
    return _outputReply(
      requestId,
      sessionId,
      taskId,
      state:
          entry?.metadata?['background_task_status']?.toString() ??
          record.status.storageName,
      output: entry == null ? '' : _deliveredOutput(entry),
      preserveOutputEnvelope: true,
    );
  }

  /// The delivered second entry of [record], or the one its delivery owner
  /// already settled while an active turn defers the delivery. A restored
  /// terminal record with neither answers empty.
  Message? _entryFor(BackgroundToolTaskRecord record, Message? delivered) {
    if (delivered != null || !record.status.isTerminal) return delivered;
    return _delivery?.pendingSecondEntry(record);
  }

  /// One live task: its durable row with the live start and arguments when the
  /// registry holds it, and the originating call's arguments otherwise (a card
  /// preserved across a restart has no live task).
  Map<String, dynamic> _liveItem(BackgroundToolTaskRecord record) {
    final live = _backgroundTasks?.task(record.taskId);
    final arguments =
        live?.arguments ??
        _sessionManager.db
                .findOriginatingToolCall(
                  record.sessionId,
                  toolCallId: record.toolCallId,
                )
                ?.toolCall
                .arguments ??
        const <String, dynamic>{};
    return {
      BackgroundTaskSourceWire.taskId: record.taskId,
      BackgroundTaskSourceWire.toolCallId: record.toolCallId,
      BackgroundTaskSourceWire.toolName: record.toolName,
      BackgroundTaskSourceWire.arguments: _displayArguments(
        record.toolName,
        arguments,
      ),
      BackgroundTaskSourceWire.state:
          live?.status.storageName ?? record.status.storageName,
      BackgroundTaskSourceWire.startedAt: WireInstant.encode(
        live?.startedAt ?? record.createdAt,
      ),
      BackgroundTaskSourceWire.movedAt: ?WireInstant.encodeOrNull(
        record.movedAt,
      ),
    };
  }

  /// One finished task. Its state, arguments and runtime are the delivered
  /// second entry's; without an entry yet (a terminal record whose delivery is
  /// still owed) the record's own finish answers and no runtime is claimed.
  Map<String, dynamic> _finishedItem(
    BackgroundToolTaskRecord record,
    Message? entry,
  ) {
    final metadata = entry?.metadata;
    final rawArguments = metadata?['background_tool_arguments'];
    final runtimeMs = metadata?['background_runtime_ms'];
    final runtime = runtimeMs is int && runtimeMs > 0 ? runtimeMs : null;
    final finishedAt = record.updatedAt.toUtc();
    return {
      BackgroundTaskSourceWire.taskId: record.taskId,
      BackgroundTaskSourceWire.toolCallId: record.toolCallId,
      BackgroundTaskSourceWire.toolName: record.toolName,
      BackgroundTaskSourceWire.arguments: rawArguments is Map
          ? Map<String, dynamic>.from(rawArguments)
          : const <String, dynamic>{},
      BackgroundTaskSourceWire.state:
          metadata?['background_task_status']?.toString() ??
          record.status.storageName,
      BackgroundTaskSourceWire.startedAt: WireInstant.encode(
        runtime == null
            ? record.createdAt
            : finishedAt.subtract(Duration(milliseconds: runtime)),
      ),
      BackgroundTaskSourceWire.movedAt: ?WireInstant.encodeOrNull(
        record.movedAt,
      ),
      BackgroundTaskSourceWire.finishedAt: WireInstant.encode(finishedAt),
      BackgroundTaskSourceWire.runtimeMs: ?runtime,
    };
  }

  Map<String, dynamic> _outputReply(
    Object? requestId,
    String sessionId,
    String taskId, {
    required String state,
    required String output,
    bool preserveOutputEnvelope = false,
  }) {
    final bounded = preserveOutputEnvelope
        ? _boundedDeliveredOutput(output)
        : _tail(output);
    return _bridge.buildAgentEventEnvelope(
      CanonicalEvent(
        type: CanonicalEventTypes.backgroundTaskOutput,
        sessionId: sessionId,
        payload: {
          'request_id': requestId,
          'session_id': sessionId,
          BackgroundTaskSourceWire.taskId: taskId,
          BackgroundTaskSourceWire.state: state,
          BackgroundTaskSourceWire.output: bounded.output,
          if (bounded.truncated) BackgroundTaskSourceWire.truncated: true,
        },
      ),
    );
  }

  /// Like the ordinary background result row, fall back to the whole entry
  /// when there is no `Output:` section (for example a permission refusal).
  static String _deliveredOutput(Message entry) {
    final text = entry.content ?? '';
    const marker = '\nOutput:\n';
    final index = text.indexOf(marker);
    if (index >= 0) return text.substring(index + marker.length).trimRight();
    return text.trimRight();
  }

  /// A finished shell result may be one JSON envelope whose `output` holds the
  /// large text. Keep the envelope whole and bound that field instead, so the
  /// Client can still parse it; plain text keeps the ordinary tail bound.
  static ({String output, bool truncated}) _boundedDeliveredOutput(
    String text,
  ) {
    final trimmed = text.trim();
    if (!trimmed.startsWith('{')) return _tail(text);
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is! Map || decoded['output'] is! String) return _tail(text);
      final envelope = Map<String, dynamic>.from(decoded);
      final output = envelope['output'] as String;
      final bounded = _tail(output);
      if (!bounded.truncated) return (output: text, truncated: false);
      const stderrMarker = 'STDERR:\n';
      final stderr = output.indexOf(stderrMarker);
      // If the cut reaches stderr, keep its marker so the Client still labels it.
      envelope['output'] =
          stderr >= 0 && stderr < output.length - bounded.output.length
          ? stderrMarker +
                _tail(
                  output.substring(stderr + stderrMarker.length),
                  limit: maxOutputChars - stderrMarker.length,
                ).output
          : bounded.output;
      return (output: jsonEncode(envelope), truncated: true);
    } catch (_) {
      return _tail(text);
    }
  }

  /// The same display projection the ordinary tool row uses, names only for a
  /// secret request.
  static Map<String, dynamic> _displayArguments(
    String toolName,
    Map<String, dynamic> arguments,
  ) {
    if (toolName == InteractiveRequestAnswer.secretRequestToolName) {
      return ToolArgumentDisplay.secretRequestNamesOnly(arguments);
    }
    return ToolArgumentDisplay.visible(toolName, arguments);
  }

  /// The last [maxOutputChars] of [text]; a cut never splits a surrogate pair.
  static ({String output, bool truncated}) _tail(
    String text, {
    int limit = maxOutputChars,
  }) {
    if (text.length <= limit) {
      return (output: text, truncated: false);
    }
    var start = text.length - limit;
    final unit = text.codeUnitAt(start);
    if (unit >= 0xDC00 && unit <= 0xDFFF) start += 1;
    return (output: text.substring(start), truncated: true);
  }

  static String _sessionIdOf(CanonicalEvent event) =>
      (event.sessionId ?? event.payload['session_id']?.toString())?.trim() ?? '';

  static int? _limitOf(Object? raw) {
    if (raw == null) return defaultLimit;
    final limit = raw is int ? raw : int.tryParse(raw.toString());
    if (limit == null || limit <= 0 || limit > maxLimit) return null;
    return limit;
  }

  /// Opaque keyset cursor of one finished page: the session it was read for
  /// and the last row's finish pair (`updated_at`, `task_id`).
  static String _encodeCursor(
    String sessionId,
    BackgroundToolTaskRecord record,
  ) {
    final json = jsonEncode({
      'v': 1,
      's': sessionId,
      'u': record.updatedAt.toUtc().toIso8601String(),
      't': record.taskId,
    });
    return base64Url.encode(utf8.encode(json)).replaceAll('=', '');
  }

  static ({DateTime updatedAt, String taskId})? _decodeCursor(
    Object? raw,
    String sessionId,
  ) {
    if (raw is! String || raw.isEmpty) return null;
    try {
      final padded = raw.padRight((raw.length + 3) ~/ 4 * 4, '=');
      final decoded = jsonDecode(utf8.decode(base64Url.decode(padded)));
      if (decoded is! Map) return null;
      if (decoded['v'] != 1 || decoded['s'] != sessionId) return null;
      final updatedAt = DateTime.tryParse(decoded['u']?.toString() ?? '');
      final taskId = decoded['t']?.toString() ?? '';
      if (updatedAt == null || taskId.isEmpty) return null;
      return (updatedAt: updatedAt.toUtc(), taskId: taskId);
    } catch (_) {
      return null;
    }
  }

  Map<String, dynamic> _error(
    String type,
    Object? requestId,
    String code,
    String message,
  ) => _bridge.buildAgentEventEnvelope(
    CanonicalEvent(
      type: type,
      payload: {
        'request_id': requestId,
        'error': {'code': code, 'message': message},
      },
    ),
  );
}
