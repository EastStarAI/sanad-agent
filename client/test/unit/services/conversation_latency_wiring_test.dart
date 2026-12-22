import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:sanad_client/features/conversations/data/mappers/unified_device_mapper.dart';
import 'package:sanad_client/features/conversations/data/transport/conversation_command_gateway.dart';
import 'package:sanad_client/features/conversations/data/transport/conversation_commands.dart';
import 'package:sanad_client/features/conversations/data/transport/conversation_event_handler.dart';
import 'package:sanad_client/features/conversations/domain/diagnostics/conversation_latency_trace.dart';
import 'package:sanad_client/features/conversations/domain/models/session_execution_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/stores/device_conversation_store.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';

import '../../mocks/mock_socket_service.dart';

const _testLoggerName = 'ConversationLatencyWiring';

class _FakeClock {
  int micros = 1000000;
  int calls = 0;

  int call() {
    calls += 1;
    return micros;
  }

  void advanceMs(int ms) {
    micros += ms * 1000;
  }
}

class _LogCapture {
  _LogCapture(this.loggerName);

  final String loggerName;
  final List<String> messages = [];
  Level? _previousLevel;
  StreamSubscription<LogRecord>? _subscription;

  void start() {
    _previousLevel = Logger.root.level;
    Logger.root.level = Level.ALL;
    _subscription = Logger.root.onRecord.listen((record) {
      if (record.loggerName == loggerName) {
        messages.add(record.message);
      }
    });
  }

  Future<void> stop() async {
    final previous = _previousLevel;
    if (previous != null) Logger.root.level = previous;
    await _subscription?.cancel();
  }
}

void main() {
  late _FakeClock clock;
  late _LogCapture logs;
  late ConversationLatencyTrace trace;
  late FakeSanadSocketService socket;
  late SocketConversationCommandGateway gateway;
  late DeviceConversationStore store;
  late ConversationCommands commands;
  late ConversationEventHandler handler;

  const sessionId = 'session-latency-wiring';
  const canary = 'private-wiring-message-canary-9f2d';

  setUp(() {
    clock = _FakeClock();
    logs = _LogCapture(_testLoggerName)..start();
    trace = ConversationLatencyTrace(
      logger: Logger(_testLoggerName),
      monotonicMicros: clock.call,
      enabled: true,
    );
    socket = FakeSanadSocketService()..setConnected(true);
    final device = DeviceConfig(id: 'agent-1', name: 'SanadAgent');
    gateway = SocketConversationCommandGateway(config: device, controller: socket);
    store = DeviceConversationStore(latencyTrace: trace)..activateSession(sessionId);
    commands = ConversationCommands(
      gateway: gateway,
      conversationStore: store,
      mapper: UnifiedDeviceMapper(),
      latencyTrace: trace,
    );
    handler = ConversationEventHandler(
      device: device,
      gateway: gateway,
      conversationStore: store,
      mapper: UnifiedDeviceMapper(),
      latencyTrace: trace,
    );
  });

  tearDown(() async {
    handler.dispose();
    gateway.dispose();
    store.dispose();
    socket.dispose();
    await logs.stop();
  });

  Iterable<String> marker(String token) =>
      logs.messages.where((message) => message.contains('marker=$token'));

  test('send and completion markers fire once through commands, handler, and store without content', () async {
    final sendStamp = trace.captureSendStamp();
    clock.advanceMs(80);
    await commands.sendMessage(canary, sessionId: sessionId, sendStamp: sendStamp);

    final command = socket.capturedCommands.single;
    expect(command['command'], 'think');
    final requestId = (command['payload'] as Map<String, dynamic>)['request_id'] as String;

    clock.advanceMs(250);
    handler.handleIncomingEvent(
      _envelope('user_message', {
        'content': canary,
        'status': 'done',
        'session_id': sessionId,
        'request_id': requestId,
        'id': 'message-1',
      }),
    );
    // Duplicate echo copy must not duplicate the marker.
    handler.handleIncomingEvent(
      _envelope('user_message', {
        'content': canary,
        'status': 'done',
        'session_id': sessionId,
        'request_id': requestId,
        'id': 'message-1',
      }),
    );

    handler.handleIncomingEvent(
      _executionEnvelope(
        sessionId,
        state: 'running',
        revision: 1,
        requestId: requestId,
      ),
    );
    for (var index = 0; index < 3; index++) {
      clock.advanceMs(10);
      handler.handleIncomingEvent(
        _envelope('thought_stream', {
          'content': '$canary-delta-$index',
          'session_id': sessionId,
          'run_id': 'run-1',
        }),
      );
    }
    clock.advanceMs(400);
    handler.handleIncomingEvent(
      _executionEnvelope(sessionId, state: 'idle', revision: 2),
    );
    clock.advanceMs(35);
    trace.recordCompletionPaint(sessionId);
    await Future<void>.delayed(Duration.zero);

    expect(marker('send.dispatch'), hasLength(1));
    expect(marker('send.echo'), hasLength(1));
    expect(marker('completion.idle'), hasLength(1));
    expect(marker('completion.paint'), hasLength(1));
    expect(marker('execution.apply'), hasLength(2));

    final dispatch = marker('send.dispatch').single;
    final requestToken = RegExp(r'request_id=([0-9a-f]{8})')
        .firstMatch(dispatch)!
        .group(1)!;
    final sessionToken = RegExp(r'session_id=([0-9a-f]{8})')
        .firstMatch(dispatch)!
        .group(1)!;
    expect(dispatch, contains('intent=auto'));
    expect(dispatch, contains('attachment_count=0'));
    expect(dispatch, contains('tap_to_dispatch_ms=80'));

    final echo = marker('send.echo').single;
    expect(echo, contains('request_id=$requestToken'));
    expect(echo, contains('session_id=$sessionToken'));
    expect(echo, contains('dispatch_to_echo_ms=250'));

    final idle = marker('completion.idle').single;
    expect(idle, contains('session_id=$sessionToken'));
    expect(idle, contains('request_id=$requestToken'));
    expect(idle, contains('revision=2'));
    expect(idle, contains('disposition=applied'));
    expect(idle, contains('last_chunk_to_idle_ms=400'));
    expect(idle, contains('chunks=3'));

    final paint = marker('completion.paint').single;
    expect(paint, contains('idle_to_paint_ms=35'));
    expect(paint, contains('request_id=$requestToken'));

    for (final message in logs.messages) {
      expect(message, isNot(contains(canary)));
      expect(message, isNot(contains(requestId)));
      expect(message, isNot(contains(sessionId)));
      expect(message, isNot(contains('content=')));
      expect(message, isNot(contains('payload=')));
      expect(
        message.length,
        lessThanOrEqualTo(ConversationLatencyTrace.maxLineLength),
      );
    }
  });

  test('attachment dispatch logs one marker with counts and no payload', () async {
    final sendStamp = trace.captureSendStamp();
    clock.advanceMs(30);
    await commands.sendMessageWithAttachments(
      'inspect attachment canary',
      sessionId: sessionId,
      sendStamp: sendStamp,
      attachments: const [
        {
          'name': 'private-file-canary.png',
          'mime_type': 'image/png',
          'size_bytes': 3,
          'sha256': 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
          'data_base64': 'cHJpdmF0ZQ==',
        },
      ],
    );
    await Future<void>.delayed(Duration.zero);

    final command = socket.capturedCommands.single;
    expect(command['command'], 'think');
    final payload = command['payload'] as Map<String, dynamic>;
    expect(payload['attachment_ids'], hasLength(1));

    final dispatch = marker('send.dispatch').toList();
    expect(dispatch, hasLength(1));
    expect(
      dispatch.single,
      matches(RegExp(r'session_id=[0-9a-f]{8} ')),
    );
    expect(dispatch.single, isNot(contains(sessionId)));
    expect(dispatch.single, contains('attachment_count=1'));
    expect(dispatch.single, contains('tap_to_dispatch_ms=30'));
    for (final message in logs.messages) {
      expect(message, isNot(contains('private-file-canary')));
      expect(message, isNot(contains('cHJpdmF0ZQ==')));
      expect(message, isNot(contains('inspect attachment canary')));
    }
  });

  test('disabled trace stays silent and reads no clock for events, streams, and applies', () async {
    final silentClock = _FakeClock();
    final disabled = ConversationLatencyTrace(
      logger: Logger(_testLoggerName),
      monotonicMicros: silentClock.call,
      enabled: false,
    );
    final disabledStore = DeviceConversationStore(latencyTrace: disabled)
      ..activateSession(sessionId);
    final disabledHandler = ConversationEventHandler(
      device: DeviceConfig(id: 'agent-1', name: 'SanadAgent'),
      gateway: gateway,
      conversationStore: disabledStore,
      mapper: UnifiedDeviceMapper(),
      latencyTrace: disabled,
    );
    addTearDown(() {
      disabledHandler.dispose();
      disabledStore.dispose();
    });

    disabledHandler.handleIncomingEvent(
      _envelope('user_message', {
        'content': canary,
        'status': 'done',
        'session_id': sessionId,
        'request_id': 'req-disabled',
        'id': 'message-1',
      }),
    );
    for (var index = 0; index < 16; index++) {
      disabledHandler.handleIncomingEvent(
        _envelope('thought_stream', {
          'content': '$canary-$index',
          'session_id': sessionId,
          'run_id': 'run-1',
        }),
      );
    }
    disabledHandler.handleIncomingEvent(
      _executionEnvelope(sessionId, state: 'running', revision: 1),
    );
    disabledHandler.handleIncomingEvent(
      _executionEnvelope(sessionId, state: 'idle', revision: 2),
    );
    disabled.recordCompletionPaint(sessionId);
    await Future<void>.delayed(Duration.zero);

    expect(silentClock.calls, 0);
    expect(marker('execution.apply'), isEmpty);
    expect(logs.messages, isEmpty);
  });

  test('overlapping sends attribute completion to the completing execution and ignore late deltas', () async {
    final stampA = trace.captureSendStamp()!;
    clock.advanceMs(50);
    final stampB = trace.captureSendStamp()!;
    // Second submission dispatches first; each carries its own stamp.
    clock.advanceMs(20);
    await commands.sendMessage(
      'second overlap',
      sessionId: sessionId,
      sendStamp: stampB,
    );
    clock.advanceMs(30);
    await commands.sendMessage(
      'first overlap',
      sessionId: sessionId,
      sendStamp: stampA,
    );
    final requestIds = socket.capturedCommands
        .map((command) => (command['payload'] as Map<String, dynamic>)['request_id'] as String)
        .toList();
    expect(requestIds, hasLength(2));
    final requestA = requestIds[1];
    final requestB = requestIds[0];

    handler.handleIncomingEvent(
      _executionEnvelope(
        sessionId,
        state: 'running',
        revision: 1,
        requestId: requestA,
      ),
    );
    for (var index = 0; index < 2; index++) {
      clock.advanceMs(25);
      handler.handleIncomingEvent(
        _envelope('thought_stream', {
          'content': '$canary-delta-$index',
          'session_id': sessionId,
          'run_id': 'run-a',
        }),
      );
    }
    clock.advanceMs(50);
    handler.handleIncomingEvent(
      _executionEnvelope(sessionId, state: 'idle', revision: 2),
    );
    // Late delta from the completed run must not become the next turn's chunk.
    clock.advanceMs(10);
    handler.handleIncomingEvent(
      _envelope('thought_stream', {
        'content': '$canary-late',
        'session_id': sessionId,
        'run_id': 'run-a',
      }),
    );

    handler.handleIncomingEvent(
      _executionEnvelope(
        sessionId,
        state: 'running',
        revision: 3,
        requestId: requestB,
      ),
    );
    handler.handleIncomingEvent(
      _executionEnvelope(sessionId, state: 'idle', revision: 4),
    );
    await Future<void>.delayed(Duration.zero);

    final dispatches = marker('send.dispatch').toList();
    expect(dispatches, hasLength(2));
    expect(dispatches[0], contains('tap_to_dispatch_ms=20'));
    expect(dispatches[1], contains('tap_to_dispatch_ms=100'));
    final tokenB = RegExp(r'request_id=([0-9a-f]{8})')
        .firstMatch(dispatches[0])!
        .group(1)!;
    final tokenA = RegExp(r'request_id=([0-9a-f]{8})')
        .firstMatch(dispatches[1])!
        .group(1)!;

    final idles = marker('completion.idle').toList();
    expect(idles, hasLength(2));
    expect(idles[0], contains('request_id=$tokenA'));
    expect(idles[0], isNot(contains('request_id=$tokenB')));
    expect(idles[0], contains('chunks=2'));
    expect(idles[0], contains('last_chunk_to_idle_ms=50'));
    expect(idles[1], contains('request_id=$tokenB'));
    expect(idles[1], contains('chunks=0'));
    expect(idles[1], contains('last_chunk_to_idle_ms=-1'));
  });

  test('retained running reconciliation logs conflicting and newer idle dispositions with source', () async {
    handler.handleIncomingEvent(
      _executionEnvelope(
        sessionId,
        state: 'running',
        revision: 7,
        requestId: 'req-reconcile',
      ),
    );
    await Future<void>.delayed(Duration.zero);
    final liveLine = marker('execution.apply').single;
    expect(liveLine, contains('disposition=applied'));
    expect(liveLine, contains('source=live'));
    final requestToken = RegExp(r'request_id=([0-9a-f]{8})')
        .firstMatch(liveLine)!
        .group(1)!;
    logs.messages.clear();

    // Equal-revision conflicting idle from reconciliation is rejected and
    // explained; the retained running state remains.
    store.hydrateSessionState(
      {
        'execution_snapshot': _executionPayload(
          sessionId,
          state: 'idle',
          revision: 7,
        ),
      },
      sessionId: sessionId,
      source: ExecutionApplySource.reconciliation,
    );
    await Future<void>.delayed(Duration.zero);
    final conflict = marker('execution.apply').single;
    expect(conflict, contains('state=idle'));
    expect(conflict, contains('disposition=rejectedConflictingRevision'));
    expect(conflict, contains('source=reconciliation'));
    expect(conflict, contains('current_state=running'));
    expect(marker('completion.idle'), isEmpty);
    expect(
      store.attentionStateFor(sessionId).executionSnapshot.state,
      SessionExecutionState.running,
    );

    // Newer idle from reconciliation applies visibly; the completion is
    // attributed to the prior accepted running execution and tagged with its
    // reconciliation source.
    logs.messages.clear();
    store.hydrateSessionState(
      {
        'execution_snapshot': _executionPayload(
          sessionId,
          state: 'idle',
          revision: 8,
        ),
      },
      sessionId: sessionId,
      source: ExecutionApplySource.reconciliation,
    );
    await Future<void>.delayed(Duration.zero);
    final applied = marker('execution.apply').single;
    expect(applied, contains('disposition=applied'));
    expect(applied, contains('source=reconciliation'));
    expect(applied, contains('state=idle'));
    final idle = marker('completion.idle').single;
    expect(idle, contains('request_id=$requestToken'));
    expect(idle, contains('revision=8'));
    expect(idle, contains('source=reconciliation'));
    clock.advanceMs(20);
    trace.recordCompletionPaint(sessionId, revision: 8);
    await Future<void>.delayed(Duration.zero);
    final paint = marker('completion.paint').single;
    expect(paint, contains('source=reconciliation'));
    expect(paint, contains('request_id=$requestToken'));
  });

  test('hydrated running baseline is quiet and attributes the following live idle', () async {
    store.hydrateSessionState(
      {
        'execution_snapshot': _executionPayload(
          sessionId,
          state: 'running',
          revision: 4,
          requestId: 'req-hydrated',
        ),
      },
      sessionId: sessionId,
      source: ExecutionApplySource.hydration,
    );
    await Future<void>.delayed(Duration.zero);
    expect(logs.messages, isEmpty);

    clock.advanceMs(25);
    handler.handleIncomingEvent(
      _executionEnvelope(sessionId, state: 'idle', revision: 5),
    );
    await Future<void>.delayed(Duration.zero);
    final idle = marker('completion.idle').single;
    expect(idle, matches(RegExp(r'request_id=[0-9a-f]{8} ')));
    expect(idle, isNot(contains('request_id=unattributed')));
    expect(idle, matches(RegExp(r'turn_id=[0-9a-f]{8} ')));
    expect(idle, contains('revision=5'));
    expect(idle, contains('source=live'));
    expect(idle, contains('chunks=0'));
  });

  test('reconciliation over virtual idle seeds quietly and stays unattributed only when unknown', () async {
    store.hydrateSessionState(
      {
        'execution_snapshot': _executionPayload(
          sessionId,
          state: 'running',
          revision: 2,
          requestId: 'req-seeded',
        ),
      },
      sessionId: sessionId,
      source: ExecutionApplySource.reconciliation,
    );
    await Future<void>.delayed(Duration.zero);
    expect(logs.messages, isEmpty);

    handler.handleIncomingEvent(
      _executionEnvelope(sessionId, state: 'idle', revision: 3),
    );
    await Future<void>.delayed(Duration.zero);
    final idle = marker('completion.idle').single;
    expect(idle, matches(RegExp(r'request_id=[0-9a-f]{8} ')));
    expect(idle, isNot(contains('request_id=unattributed')));
    expect(idle, contains('source=live'));
  });

  test('live execution events log conflicting, stale, and refreshed dispositions once each', () async {
    handler.handleIncomingEvent(
      _executionEnvelope(sessionId, state: 'running', revision: 3),
    );
    handler.handleIncomingEvent(
      _executionEnvelope(sessionId, state: 'waiting', revision: 3),
    );
    handler.handleIncomingEvent(
      _executionEnvelope(sessionId, state: 'blocked', revision: 2),
    );
    await Future<void>.delayed(Duration.zero);

    var applies = marker('execution.apply').toList();
    expect(applies, hasLength(3));
    expect(
      applies.where((line) => line.contains('disposition=applied')),
      hasLength(1),
    );
    expect(
      applies.where((line) => line.contains('disposition=rejectedConflictingRevision')),
      hasLength(1),
    );
    expect(
      applies.where((line) => line.contains('disposition=rejectedStaleRevision')),
      hasLength(1),
    );

    logs.messages.clear();
    const turnStartedAt = '2026-07-15T10:00:00.000Z';
    handler.handleIncomingEvent(
      _executionEnvelope(
        sessionId,
        state: 'running',
        revision: 4,
        elapsedMs: 1000,
        turnStartedAt: turnStartedAt,
      ),
    );
    handler.handleIncomingEvent(
      _executionEnvelope(
        sessionId,
        state: 'running',
        revision: 4,
        elapsedMs: 2000,
        turnStartedAt: turnStartedAt,
      ),
    );
    await Future<void>.delayed(Duration.zero);

    applies = marker('execution.apply').toList();
    expect(applies, hasLength(2));
    final refreshed = applies.singleWhere(
      (line) => line.contains('disposition=refreshedObservation'),
    );
    expect(refreshed, matches(RegExp(r'session_id=[0-9a-f]{8} ')));
    expect(refreshed, isNot(contains(sessionId)));
    expect(refreshed, contains('revision=4'));
    expect(refreshed, contains('state=running'));
    expect(logs.messages.any((line) => line.contains(canary)), isFalse);
  });
}

Map<String, dynamic> _envelope(String event, Map<String, dynamic> payload) => {
  'device_id': 'agent-1',
  'event': event,
  'payload': payload,
};

Map<String, dynamic> _executionEnvelope(
  String sessionId, {
  required String state,
  required int revision,
  String? requestId,
  int? elapsedMs,
  String? turnStartedAt,
}) => _envelope(
  'session.execution_state_changed',
  _executionPayload(
    sessionId,
    state: state,
    revision: revision,
    requestId: requestId,
    elapsedMs: elapsedMs,
    turnStartedAt: turnStartedAt,
  ),
);

Map<String, dynamic> _executionPayload(
  String sessionId, {
  required String state,
  required int revision,
  String? requestId,
  int? elapsedMs,
  String? turnStartedAt,
}) => {
  'session_id': sessionId,
  'state': state,
  'work_item_id': state == 'idle' ? null : 'work-$sessionId',
  'request_id': state == 'idle' ? null : requestId,
  'revision': revision,
  'updated_at': '2026-07-15T10:00:00Z',
  if (turnStartedAt != null) 'turn_started_at': turnStartedAt,
  if (elapsedMs != null) 'elapsed_ms': elapsedMs,
};
