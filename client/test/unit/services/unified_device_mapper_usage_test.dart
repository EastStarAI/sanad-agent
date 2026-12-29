import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/data/mappers/unified_device_mapper.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/llm_usage_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/stores/canonical_timeline_reconciler.dart';

void main() {
  test('maps workspace file identity on live and history tool rows', () {
    final mapper = UnifiedDeviceMapper();
    const row = {
      'type': 'tool_use',
      'tool': 'file_read',
      'input': {'path': '/real/repo/lib/a.dart'},
      'workspace_relative_path': 'lib/a.dart',
    };
    expect(
      mapper.mapLiveEvent({'event': 'tool_use', 'payload': row})?.tool?['workspace_relative_path'],
      'lib/a.dart',
      reason: 'live tool_use',
    );
    expect(
      mapper.mapHistory([row]).single.tool?['workspace_relative_path'],
      'lib/a.dart',
      reason: 'history tool_use',
    );
    final legacy = {...row}..remove('workspace_relative_path');
    expect(mapper.mapLiveEvent(legacy)?.tool?.containsKey('workspace_relative_path'), isFalse);
    expect(mapper.mapHistory([legacy]).single.tool?.containsKey('workspace_relative_path'), isFalse);
  });

  test('maps background_move false on live and history tool rows', () {
    final mapper = UnifiedDeviceMapper();
    const row = {
      'type': 'tool_use',
      'tool': 'shell_execute',
      'status': 'running',
      'background_move': false,
    };
    expect(
      mapper.mapLiveEvent({'event': 'tool_use', 'payload': row})!.backgroundMoveAllowed,
      isFalse,
      reason: 'live tool_use',
    );
    expect(
      mapper.mapHistory([row]).single.backgroundMoveAllowed,
      isFalse,
      reason: 'history tool_use',
    );
    final allowed = mapper.mapLiveEvent({
      'event': 'tool_use',
      'payload': const {
        'type': 'tool_use',
        'tool': 'shell_execute',
        'status': 'running',
      },
    })!;
    expect(allowed.backgroundMoveAllowed, isTrue);
  });

  test('maps latest context usage and cached input without cache write', () {
    final event = UnifiedDeviceMapper().mapLiveEvent({
      'event': 'tool_use',
      'payload': {
        'session_id': 'session-1',
        'run_id': 'run-1',
        'model_step_id': 'step-1',
        'tool_call_id': 'tool-1',
        'tool': 'search',
        'context_usage': {
          'input_tokens': 194000,
          'output_tokens': 2500,
          'total_tokens': 196500,
          'cached_tokens': 120000,
          'context_window_tokens': 258000,
          'model_id': 'model-1',
        },
      },
    });

    expect(event, isNotNull);
    expect(event!.contextUsage!.inputTokens, 194000);
    expect(event.contextUsage!.cachedTokens, 120000);
    expect(event.contextUsage!.contextWindowTokens, 258000);
    expect(event.contextUsage!.usageFraction, closeTo(194000 / 258000, 0.0001));
  });

  test('latest context usage selects the last available invocation', () {
    final mapper = UnifiedDeviceMapper();
    final events = [
      mapper.mapLiveEvent({
        'event': 'tool_use',
        'payload': {
          'tool': 'first',
          'context_usage': {
            'input_tokens': 100,
            'context_window_tokens': 1000,
          },
        },
      })!,
      mapper.mapLiveEvent({
        'event': 'tool_use',
        'payload': {
          'tool': 'second',
          'context_usage': {
            'input_tokens': 250,
            'context_window_tokens': 1000,
          },
        },
      })!,
    ];

    expect(latestContextUsage(events)!.inputTokens, 250);
  });

  test('history rows restore context usage', () {
    final events = UnifiedDeviceMapper().mapHistory([
      {
        'id': 'answer-1',
        'type': 'final_answer',
        'session_id': 'session-1',
        'content': 'Done',
        'created_at': '2026-07-18T10:00:00Z',
        'context_usage': {
          'input_tokens': 500,
          'cached_tokens': 320,
          'context_window_tokens': 1000,
        },
      },
    ]);

    expect(events.single.contextUsage!.inputTokens, 500);
    expect(events.single.contextUsage!.cachedTokens, 320);
  });

  test('latest usage falls back to completed compaction metadata', () {
    final usage = latestContextUsage([
      CanonicalEvent(
        id: 'old-usage',
        kind: EventKind.finalAnswer,
        timestamp: DateTime.utc(2026, 8, 31, 8, 0),
        contextUsage: const LlmUsageSnapshot(
          inputTokens: 136000,
          cachedTokens: 135000,
          contextWindowTokens: 400000,
          modelId: 'gpt-5.6-sol',
        ),
      ),
      CanonicalEvent(
        id: 'compaction-1',
        kind: EventKind.informational,
        status: EventStatus.done,
        timestamp: DateTime.utc(2026, 8, 31, 8, 30),
        metadata: const {
          'compaction_event': true,
          'compaction_status': 'done',
          'context_window_tokens': 128000,
          'estimated_request_tokens_after': 8977,
          'model_id': 'gpt-5.6-sol',
        },
      ),
    ]);

    expect(usage?.inputTokens, 8977);
    expect(usage?.contextWindowTokens, 400000);
    expect(usage?.cachedTokens, isNull);
    expect(usage?.modelId, 'gpt-5.6-sol');
  });

  test('a cancelled compaction is a terminal that contributes no context usage', () {
    final mapper = UnifiedDeviceMapper();
    final before = mapper.mapLiveEvent({
      'event': 'tool_use',
      'payload': {
        'tool': 'search',
        'context_usage': {'input_tokens': 500, 'context_window_tokens': 1000},
      },
    })!;
    final cancelled = mapper.mapLiveEvent({
      'event': 'context_compaction.failed',
      'payload': {
        'session_id': 'session-1',
        'compaction_id': 'cmp-cancelled',
        'trigger': 'manual',
        'status': 'failed',
        'operation_status': 'cancelled',
        'context_window_tokens': 128000,
        'estimated_request_tokens_after': 8977,
        'completed_at': '2026-08-31T08:30:37.072Z',
      },
    })!;

    expect(cancelled.status, EventStatus.cancelled);
    expect(cancelled.contextUsage, isNull);
    // The cancelled terminal keeps the prior boundary: the last real usage
    // stays authoritative instead of being replaced by a cancelled run.
    expect(latestContextUsage([before, cancelled])!.inputTokens, 500);
  });

  test('mapHistory preserves authoritative tool timing across tool_use and tool_result merge', () {
    final mapper = UnifiedDeviceMapper();
    final events = mapper.mapHistory([
      {
        'id': 1,
        'type': 'tool_use',
        'tool': 'shell_execute',
        'input': '{"command": "curl api"}',
        'status': 'done',
        'started_at': '2026-07-02T10:00:05.100Z',
        'created_at': '2026-07-02T10:00:01.000Z', // synthetic baseTime
        'tool_call_id': 'call-123',
      },
      {
        'id': 2,
        'type': 'tool_result',
        'tool': 'shell_execute',
        'output': '200 OK',
        'status': 'done',
        'started_at': '2026-07-02T10:00:05.100Z',
        'terminal_at': '2026-07-02T10:00:13.600Z',
        'runtime_ms': 8500,
        'created_at': '2026-07-02T10:00:13.600Z',
        'tool_call_id': 'call-123',
      },
    ]);

    expect(events.length, 2);
    final toolUse = events[0];
    final toolResult = events[1];

    expect(toolUse.timestamp, DateTime.parse('2026-07-02T10:00:05.100Z'));
    expect(toolResult.timestamp, DateTime.parse('2026-07-02T10:00:13.600Z'));
    expect(toolResult.runtimeMs, 8500);

    // When client merges tool_result into tool_use:
    final merged = toolUse.merge(toolResult);
    expect(merged.runtimeMs, 8500);

    // When folded via CanonicalTimelineReconciler:
    final folded = CanonicalTimelineReconciler.fold(events);
    expect(folded.length, 1);
    expect(folded.first.runtimeMs, 8500);
  });
}
