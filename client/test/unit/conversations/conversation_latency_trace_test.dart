import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:sanad_client/features/conversations/domain/diagnostics/conversation_latency_trace.dart';
import 'package:sanad_client/features/conversations/domain/diagnostics/execution_apply_trace_ingress.dart';
import 'package:sanad_client/features/conversations/domain/models/session_execution_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/stores/session_execution_registry.dart';

const _testLoggerName = 'ConversationLatencyUnitTest';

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

class _CountingRegistry extends SessionExecutionRegistry {
  int snapshotCalls = 0;

  @override
  SessionExecutionSnapshot snapshotFor(String sessionId) {
    snapshotCalls += 1;
    return super.snapshotFor(sessionId);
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
  late SessionExecutionRegistry registry;

  setUp(() {
    clock = _FakeClock();
    logs = _LogCapture(_testLoggerName)..start();
    trace = ConversationLatencyTrace(
      logger: Logger(_testLoggerName),
      monotonicMicros: clock.call,
      enabled: true,
    );
    registry = SessionExecutionRegistry();
  });

  tearDown(() async {
    await logs.stop();
  });

  Iterable<String> marker(String token) =>
      logs.messages.where((message) => message.contains('marker=$token'));

  String? fieldToken(String line, String field) =>
      RegExp('$field=([0-9a-f]{8}|unattributed|-)').firstMatch(line)?.group(1);

  test('four markers fire once per send with durations and no content', () async {
    const secret = 'private-message-body-canary-never-logged';
    clock.advanceMs(10);
    final sendStamp = trace.captureSendStamp();
    clock.advanceMs(120);
    trace.recordDispatch(
      requestId: 'req-latency-1',
      sessionId: 'session-latency-1',
      intent: 'auto',
      attachmentCount: 2,
      stamp: sendStamp,
    );
    clock.advanceMs(350);
    trace.recordUserMessageEcho(
      requestId: 'req-latency-1',
      sessionId: 'session-latency-1',
    );
    // Duplicate echo must not log again.
    trace.recordUserMessageEcho(
      requestId: 'req-latency-1',
      sessionId: 'session-latency-1',
    );

    _apply(
      registry,
      trace,
      _snapshot(
        revision: 1,
        state: SessionExecutionState.running,
        requestId: 'req-latency-1',
      ),
    );
    for (var index = 0; index < 64; index++) {
      clock.advanceMs(5);
      trace.recordStreamChunk('session-latency-1');
    }
    clock.advanceMs(900);
    _apply(
      registry,
      trace,
      _snapshot(revision: 2, state: SessionExecutionState.idle),
    );
    clock.advanceMs(40);
    // A stale revision frame must not consume the pending completion.
    trace.recordCompletionPaint('session-latency-1', revision: 1);
    trace.recordCompletionPaint('session-latency-1', revision: 2);
    // A second post-frame for the same completion must not log again.
    trace.recordCompletionPaint('session-latency-1', revision: 2);
    await Future<void>.delayed(Duration.zero);

    expect(marker('send.dispatch'), hasLength(1));
    expect(marker('send.echo'), hasLength(1));
    expect(marker('completion.idle'), hasLength(1));
    expect(marker('completion.paint'), hasLength(1));
    expect(marker('execution.apply'), hasLength(2));
    expect(logs.messages, hasLength(6));

    final dispatch = marker('send.dispatch').single;
    final requestToken = fieldToken(dispatch, 'request_id')!;
    final sessionToken = fieldToken(dispatch, 'session_id')!;
    expect(requestToken, matches(RegExp(r'^[0-9a-f]{8}$')));
    expect(sessionToken, matches(RegExp(r'^[0-9a-f]{8}$')));
    expect(dispatch, contains('intent=auto'));
    expect(dispatch, contains('attachment_count=2'));
    expect(dispatch, contains('tap_to_dispatch_ms=120'));

    final echo = marker('send.echo').single;
    expect(echo, contains('request_id=$requestToken'));
    expect(echo, contains('session_id=$sessionToken'));
    expect(echo, contains('dispatch_to_echo_ms=350'));

    final idle = marker('completion.idle').single;
    expect(idle, contains('session_id=$sessionToken'));
    expect(idle, contains('request_id=$requestToken'));
    expect(idle, matches(RegExp(r'turn_id=[0-9a-f]{8} ')));
    expect(idle, contains('revision=2'));
    expect(idle, contains('state=idle'));
    expect(idle, contains('disposition=applied'));
    expect(idle, contains('last_chunk_to_idle_ms=900'));
    expect(idle, contains('chunks=64'));

    final paint = marker('completion.paint').single;
    expect(paint, contains('session_id=$sessionToken'));
    expect(paint, contains('request_id=$requestToken'));
    expect(paint, contains('idle_to_paint_ms=40'));
    expect(paint, contains('last_chunk_to_paint_ms=940'));
    expect(paint, contains('chunks=64'));

    for (final message in logs.messages) {
      expect(message.length, lessThanOrEqualTo(ConversationLatencyTrace.maxLineLength));
      expect(message, isNot(contains('req-latency-1')));
      expect(message, isNot(contains('session-latency-1')));
      expect(message, isNot(contains(secret)));
      expect(message, isNot(contains('content=')));
      expect(message, isNot(contains('payload=')));
      expect(message, isNot(contains('message=')));
      expect(message, isNot(contains('base64')));
      expect(message, isNot(contains('/Users')));
    }
  });

  test('overlength and multiline fields are sanitized into bounded single-line tokens', () async {
    final longRequest = 'req-${'x' * 500}\nmarker=forged request_id=raw';
    final longSession = 'session-${'y' * 500}\r\nforged=1';
    final longIntent = 'auto\nmarker=evil${'z' * 100}';

    trace.recordDispatch(
      requestId: longRequest,
      sessionId: longSession,
      intent: longIntent,
      attachmentCount: 1,
    );
    trace.recordUserMessageEcho(
      requestId: longRequest,
      sessionId: longSession,
    );
    _apply(
      registry,
      trace,
      _snapshot(
        sessionId: longSession,
        revision: 1,
        state: SessionExecutionState.running,
        requestId: longRequest,
      ),
    );
    trace.recordStreamChunk(longSession);
    _apply(
      registry,
      trace,
      _snapshot(
        sessionId: longSession,
        revision: 2,
        state: SessionExecutionState.idle,
      ),
    );
    trace.recordCompletionPaint(longSession);
    await Future<void>.delayed(Duration.zero);

    expect(marker('send.dispatch'), hasLength(1));
    expect(marker('send.echo'), hasLength(1));
    expect(marker('completion.idle'), hasLength(1));
    expect(marker('completion.paint'), hasLength(1));
    expect(logs.messages, hasLength(6));

    final dispatch = marker('send.dispatch').single;
    final requestToken = fieldToken(dispatch, 'request_id')!;
    final sessionToken = fieldToken(dispatch, 'session_id')!;
    expect(requestToken, matches(RegExp(r'^[0-9a-f]{8}$')));
    expect(sessionToken, matches(RegExp(r'^[0-9a-f]{8}$')));
    expect(
      RegExp(r'intent=([^\s]+)').firstMatch(dispatch)!.group(1)!.length,
      lessThanOrEqualTo(ConversationLatencyTrace.maxFieldLength),
    );

    final printableLine = RegExp(r'^[\x20-\x7E]+$');
    for (final message in logs.messages) {
      expect(message, matches(printableLine));
      expect(message, isNot(contains('\n')));
      expect(message, isNot(contains('\r')));
      expect(
        message.length,
        lessThanOrEqualTo(ConversationLatencyTrace.maxLineLength),
      );
      expect(message, isNot(contains('forged')));
      expect(message, isNot(contains('xxxx')));
      expect(message, isNot(contains('yyyy')));
      expect(message, isNot(contains('marker=marker=')));
      for (final match in RegExp(r'(?:request_id|session_id)=([^\s]+)')
          .allMatches(message)) {
        expect(match.group(1)!.length, lessThanOrEqualTo(8));
      }
    }
    expect(marker('completion.paint').single, contains('request_id=$requestToken'));
    expect(marker('completion.paint').single, contains('session_id=$sessionToken'));
  });

  test('disabled trace performs no clock read, map work, or logging', () async {
    expect(ConversationLatencyTrace.defaultEnabled, isFalse);
    final silentClock = _FakeClock();
    final disabled = ConversationLatencyTrace(
      logger: Logger(_testLoggerName),
      monotonicMicros: silentClock.call,
      enabled: false,
    );
    expect(disabled.captureSendStamp(), isNull);
    disabled.recordDispatch(
      requestId: 'req-disabled',
      sessionId: 'session-disabled',
      intent: 'auto',
      attachmentCount: 1,
      stamp: disabled.captureSendStamp(),
    );
    disabled.recordUserMessageEcho(
      requestId: 'req-disabled',
      sessionId: 'session-disabled',
    );
    for (var index = 0; index < 64; index++) {
      disabled.recordStreamChunk('session-disabled');
    }
    disabled.recordExecutionApply(
      registry.apply(
        _snapshot(
          sessionId: 'session-disabled',
          revision: 1,
          state: SessionExecutionState.running,
        ),
      ),
    );
    disabled.recordExecutionApply(
      registry.apply(
        _snapshot(
          sessionId: 'session-disabled',
          revision: 2,
          state: SessionExecutionState.idle,
        ),
      ),
    );
    disabled.recordCompletionPaint('session-disabled');
    await Future<void>.delayed(Duration.zero);

    expect(silentClock.calls, 0);
    expect(logs.messages, isEmpty);

    // Enabling later replays no state captured while disabled.
    disabled.enabled = true;
    disabled.recordCompletionPaint('session-disabled');
    await Future<void>.delayed(Duration.zero);
    expect(silentClock.calls, 0);
    expect(logs.messages, isEmpty);
  });

  test('disabled apply ingress skips registry lookups and starts no clock', () {
    final counting = _CountingRegistry();
    final lazy = ConversationLatencyTrace(
      logger: Logger(_testLoggerName),
      enabled: false,
    );
    final ingress = ExecutionApplyTraceIngress(lazy);
    expect(ingress.enabled, isFalse);
    expect(lazy.captureSendStamp(), isNull);
    expect(lazy.captureArrivalMicros(), isNull);
    lazy.recordStreamChunk('session-disabled');
    expect(ingress.hadRetainedState(counting, 'session-disabled'), isFalse);
    expect(ingress.captureArrival(), isNull);
    expect(counting.snapshotCalls, 0);
    expect(lazy.hasStartedMonotonicClockForTesting, isFalse);

    lazy.enabled = true;
    expect(ingress.captureArrival(), isNotNull);
    expect(lazy.hasStartedMonotonicClockForTesting, isTrue);
  });

  test('dispatch without a stamp emits a missing duration and interleaved stamps stay bound to their submission', () async {
    trace.recordDispatch(
      requestId: 'req-no-stamp',
      sessionId: 'session-no-stamp',
      intent: 'queued',
      attachmentCount: 0,
    );
    final stampA = trace.captureSendStamp()!;
    clock.advanceMs(50);
    final stampB = trace.captureSendStamp()!;
    clock.advanceMs(20);
    trace.recordDispatch(
      requestId: 'req-interleaved-b',
      sessionId: 'session-no-stamp',
      intent: 'auto',
      attachmentCount: 0,
      stamp: stampB,
    );
    clock.advanceMs(30);
    trace.recordDispatch(
      requestId: 'req-interleaved-a',
      sessionId: 'session-no-stamp',
      intent: 'auto',
      attachmentCount: 0,
      stamp: stampA,
    );
    // An echo without a dispatch record stays silent.
    trace.recordUserMessageEcho(
      requestId: 'req-unknown',
      sessionId: 'session-no-stamp',
    );
    await Future<void>.delayed(Duration.zero);

    final dispatches = marker('send.dispatch').toList();
    expect(dispatches, hasLength(3));
    expect(dispatches[0], contains('tap_to_dispatch_ms=-1'));
    expect(dispatches[1], contains('tap_to_dispatch_ms=20'));
    expect(dispatches[2], contains('tap_to_dispatch_ms=100'));
    expect(marker('send.echo'), isEmpty);
  });

  test('execution apply dispositions log once and suppress idempotent replays', () async {
    final startedAt = DateTime.utc(2026, 7, 15, 10);
    final running = _snapshot(
      revision: 2,
      state: SessionExecutionState.running,
      requestId: 'req-disposition',
      turnStartedAt: startedAt,
      elapsedMs: 1000,
    );
    _apply(registry, trace, running);
    _apply(registry, trace, running); // identical replay → idempotent

    _apply(
      registry,
      trace,
      _snapshot(
        revision: 2,
        state: SessionExecutionState.waiting,
        requestId: 'req-disposition',
      ),
    );
    _apply(
      registry,
      trace,
      _snapshot(
        revision: 1,
        state: SessionExecutionState.blocked,
        requestId: 'req-disposition',
      ),
    );

    final refreshed = _snapshot(
      revision: 3,
      state: SessionExecutionState.running,
      requestId: 'req-refresh',
      turnStartedAt: startedAt,
      elapsedMs: 1000,
    );
    _apply(registry, trace, refreshed);
    _apply(
      registry,
      trace,
      _snapshot(
        revision: 3,
        state: SessionExecutionState.running,
        requestId: 'req-refresh',
        turnStartedAt: startedAt,
        elapsedMs: 2000,
      ),
    );
    await Future<void>.delayed(Duration.zero);

    final applies = marker('execution.apply').toList();
    expect(applies, hasLength(5));
    expect(
      applies.where((line) => line.contains('disposition=applied')),
      hasLength(2),
    );
    expect(
      applies.where((line) => line.contains('disposition=idempotent')),
      isEmpty,
    );
    final conflict = applies.singleWhere(
      (line) => line.contains('disposition=rejectedConflictingRevision'),
    );
    final sessionToken = fieldToken(conflict, 'session_id')!;
    expect(sessionToken, matches(RegExp(r'^[0-9a-f]{8}$')));
    expect(conflict, contains('session_id=$sessionToken'));
    expect(conflict, contains('revision=2'));
    expect(conflict, contains('state=waiting'));
    expect(conflict, contains('current_revision=2'));
    expect(conflict, contains('current_state=running'));

    final stale = applies.singleWhere(
      (line) => line.contains('disposition=rejectedStaleRevision'),
    );
    expect(stale, contains('revision=1'));
    expect(stale, contains('state=blocked'));
    expect(stale, contains('current_revision=2'));
    expect(stale, contains('current_state=running'));

    final refreshedLine = applies.singleWhere(
      (line) => line.contains('disposition=refreshedObservation'),
    );
    expect(refreshedLine, contains('revision=3'));
    expect(refreshedLine, contains('state=running'));
    expect(refreshedLine, contains('current_revision=3'));
    for (final line in applies) {
      expect(line, isNot(contains('content')));
      expect(line, isNot(contains('payload')));
      expect(line.length, lessThanOrEqualTo(ConversationLatencyTrace.maxLineLength));
      expect(line, isNot(contains('session-latency-1')));
      expect(line, isNot(contains('req-disposition')));
    }
  });

  test('streamed chunks never log per event and diagnostic state stays bounded', () async {
    _apply(
      registry,
      trace,
      _snapshot(
        sessionId: 'session-heavy',
        revision: 1,
        state: SessionExecutionState.running,
        requestId: 'req-heavy',
      ),
    );
    logs.messages.clear();
    for (var index = 0; index < 5000; index++) {
      trace.recordStreamChunk('session-heavy', runId: 'run-heavy');
    }
    await Future<void>.delayed(Duration.zero);
    expect(logs.messages, isEmpty);

    clock.advanceMs(75);
    _apply(
      registry,
      trace,
      _snapshot(
        sessionId: 'session-heavy',
        revision: 2,
        state: SessionExecutionState.idle,
      ),
    );
    await Future<void>.delayed(Duration.zero);
    expect(marker('completion.idle'), hasLength(1));
    expect(marker('completion.idle').single, contains('chunks=5000'));
    expect(marker('completion.idle').single, contains('last_chunk_to_idle_ms=75'));
    expect(marker('execution.apply'), hasLength(1));

    // More sessions than the bounded tracker capacity: the oldest session's
    // active turn and chunk state are evicted instead of growing diagnostic
    // memory.
    for (var index = 0; index < ConversationLatencyTrace.maxTrackedEntries + 4; index++) {
      final sessionId = 'session-many-$index';
      _apply(
        registry,
        trace,
        _snapshot(
          sessionId: sessionId,
          revision: 1,
          state: SessionExecutionState.running,
          requestId: 'req-many-$index',
        ),
      );
      trace.recordStreamChunk(sessionId, runId: 'run-many-$index');
    }
    logs.messages.clear();
    _apply(
      registry,
      trace,
      _snapshot(
        sessionId: 'session-many-0',
        revision: 2,
        state: SessionExecutionState.idle,
      ),
    );
    await Future<void>.delayed(Duration.zero);
    expect(marker('completion.idle'), isEmpty);
    expect(marker('execution.apply'), hasLength(1));
  });

  test('completion is attributed to the completing execution, not the latest dispatch', () async {
    trace.recordDispatch(
      requestId: 'req-overlap-a',
      sessionId: 'session-overlap',
      intent: 'auto',
      attachmentCount: 0,
    );
    clock.advanceMs(10);
    trace.recordDispatch(
      requestId: 'req-overlap-b',
      sessionId: 'session-overlap',
      intent: 'auto',
      attachmentCount: 0,
    );
    clock.advanceMs(5);
    _apply(
      registry,
      trace,
      _snapshot(
        sessionId: 'session-overlap',
        revision: 1,
        state: SessionExecutionState.running,
        requestId: 'req-overlap-a',
      ),
    );
    clock.advanceMs(20);
    trace.recordStreamChunk('session-overlap', runId: 'run-a');
    clock.advanceMs(30);
    trace.recordStreamChunk('session-overlap', runId: 'run-a');
    clock.advanceMs(50);
    _apply(
      registry,
      trace,
      _snapshot(
        sessionId: 'session-overlap',
        revision: 2,
        state: SessionExecutionState.idle,
      ),
    );
    clock.advanceMs(5);
    trace.recordCompletionPaint('session-overlap');
    // Late delta from the completed run must not start a chunk record.
    trace.recordStreamChunk('session-overlap', runId: 'run-a');

    // A later dispatch is accepted as a zero-chunk turn.
    clock.advanceMs(10);
    _apply(
      registry,
      trace,
      _snapshot(
        sessionId: 'session-overlap',
        revision: 3,
        state: SessionExecutionState.running,
        requestId: 'req-overlap-b',
      ),
    );
    // A late delta from the retired run is ignored even under the new turn.
    trace.recordStreamChunk('session-overlap', runId: 'run-a');
    clock.advanceMs(20);
    trace.recordStreamChunk('session-overlap', runId: 'run-b');
    clock.advanceMs(40);
    _apply(
      registry,
      trace,
      _snapshot(
        sessionId: 'session-overlap',
        revision: 4,
        state: SessionExecutionState.idle,
      ),
    );
    clock.advanceMs(15);
    trace.recordCompletionPaint('session-overlap');
    await Future<void>.delayed(Duration.zero);

    final dispatches = marker('send.dispatch').toList();
    expect(dispatches, hasLength(2));
    final tokenA = fieldToken(dispatches[0], 'request_id')!;
    final tokenB = fieldToken(dispatches[1], 'request_id')!;
    expect(tokenA, isNot(tokenB));

    final idles = marker('completion.idle').toList();
    expect(idles, hasLength(2));
    expect(idles[0], contains('request_id=$tokenA'));
    expect(idles[0], isNot(contains('request_id=$tokenB')));
    expect(idles[0], contains('chunks=2'));
    expect(idles[0], contains('last_chunk_to_idle_ms=50'));
    expect(idles[1], contains('request_id=$tokenB'));
    expect(idles[1], contains('chunks=1'));
    expect(idles[1], contains('last_chunk_to_idle_ms=40'));

    final paints = marker('completion.paint').toList();
    expect(paints, hasLength(2));
    expect(paints[0], contains('request_id=$tokenA'));
    expect(paints[1], contains('request_id=$tokenB'));
  });

  test('completion reports unattributed when the active execution identity is unknown', () async {
    trace.recordDispatch(
      requestId: 'req-guess-never-used',
      sessionId: 'session-unattr',
      intent: 'auto',
      attachmentCount: 0,
    );
    _apply(
      registry,
      trace,
      const SessionExecutionSnapshot(
        sessionId: 'session-unattr',
        state: SessionExecutionState.running,
        workItemId: null,
        requestId: null,
        revision: 1,
        updatedAt: null,
      ),
    );
    clock.advanceMs(10);
    trace.recordStreamChunk('session-unattr', runId: 'run-unknown');
    clock.advanceMs(25);
    _apply(
      registry,
      trace,
      _snapshot(
        sessionId: 'session-unattr',
        revision: 2,
        state: SessionExecutionState.idle,
      ),
    );
    clock.advanceMs(30);
    trace.recordCompletionPaint('session-unattr');
    await Future<void>.delayed(Duration.zero);

    final dispatch = marker('send.dispatch').single;
    final guessToken = fieldToken(dispatch, 'request_id')!;
    final idle = marker('completion.idle').single;
    expect(idle, contains('request_id=unattributed'));
    expect(idle, contains('turn_id=unattributed'));
    expect(idle, isNot(contains(guessToken)));
    expect(idle, contains('chunks=1'));
    expect(idle, contains('last_chunk_to_idle_ms=25'));
    final paint = marker('completion.paint').single;
    expect(paint, contains('request_id=unattributed'));
    expect(paint, contains('turn_id=unattributed'));
    expect(paint, isNot(contains(guessToken)));
  });

  test('idle arrival timestamp is shared by chunk-to-idle and idle-to-paint', () async {
    _apply(
      registry,
      trace,
      _snapshot(
        sessionId: 'session-arrival',
        revision: 1,
        state: SessionExecutionState.running,
        requestId: 'req-arrival',
      ),
    );
    trace.recordStreamChunk('session-arrival', runId: 'run-arrival');
    clock.advanceMs(10);
    final arrivedAt = clock.call();
    // Apply/publication work happens after the live payload arrival.
    clock.advanceMs(100);
    final result = registry.apply(
      _snapshot(
        sessionId: 'session-arrival',
        revision: 2,
        state: SessionExecutionState.idle,
      ),
    );
    trace.recordExecutionApply(result, arrivedAtMicros: arrivedAt);
    clock.advanceMs(40);
    trace.recordCompletionPaint('session-arrival');
    await Future<void>.delayed(Duration.zero);

    final idle = marker('completion.idle').single;
    expect(idle, contains('last_chunk_to_idle_ms=10'));
    final paint = marker('completion.paint').single;
    // 100 ms of apply/publication plus 40 ms until the matching frame.
    expect(paint, contains('idle_to_paint_ms=140'));
  });

  test('completion markers require an active turn and do not log idle hydration', () async {
    await Future<void>.delayed(Duration.zero);
    _apply(
      registry,
      trace,
      _snapshot(
        revision: 1,
        state: SessionExecutionState.idle,
      ),
    );
    await Future<void>.delayed(Duration.zero);
    expect(marker('completion.idle'), isEmpty);
    expect(marker('execution.apply'), hasLength(1));

    _apply(
      registry,
      trace,
      _snapshot(revision: 2, state: SessionExecutionState.running),
    );
    logs.messages.clear();
    // A new turn clears a stale completion before its first frame.
    clock.advanceMs(5);
    _apply(
      registry,
      trace,
      _snapshot(revision: 3, state: SessionExecutionState.idle),
    );
    trace.recordCompletionPaint('session-latency-1');
    _apply(
      registry,
      trace,
      _snapshot(revision: 4, state: SessionExecutionState.running),
    );
    trace.recordCompletionPaint('session-latency-1');
    await Future<void>.delayed(Duration.zero);
    expect(marker('completion.idle'), hasLength(1));
    expect(marker('completion.paint'), hasLength(1));
  });

  test('repeated unsafe session and run ids keep one bounded active turn', () async {
    final longSession = 'SESSION-${'x' * 80}';
    final longRun = 'RUN-${'y' * 80}';
    _apply(
      registry,
      trace,
      _snapshot(
        sessionId: longSession,
        revision: 1,
        state: SessionExecutionState.running,
        requestId: 'req-unsafe',
      ),
    );
    logs.messages.clear();
    for (var index = 0; index < 5000; index++) {
      trace.recordStreamChunk(longSession, runId: longRun);
    }
    await Future<void>.delayed(Duration.zero);
    expect(logs.messages, isEmpty);

    clock.advanceMs(35);
    _apply(
      registry,
      trace,
      _snapshot(
        sessionId: longSession,
        revision: 2,
        state: SessionExecutionState.idle,
      ),
    );
    await Future<void>.delayed(Duration.zero);
    final idle = marker('completion.idle').single;
    expect(idle, contains('chunks=5000'));
    expect(idle, contains('last_chunk_to_idle_ms=35'));
    expect(idle, isNot(contains(longSession)));
  });
}

void _apply(
  SessionExecutionRegistry registry,
  ConversationLatencyTrace trace,
  SessionExecutionSnapshot snapshot,
) {
  trace.recordExecutionApply(registry.apply(snapshot));
}

SessionExecutionSnapshot _snapshot({
  String sessionId = 'session-latency-1',
  required int revision,
  required SessionExecutionState state,
  String? requestId,
  DateTime? turnStartedAt,
  int? elapsedMs,
}) {
  final isIdle = state == SessionExecutionState.idle;
  return SessionExecutionSnapshot(
    sessionId: sessionId,
    state: state,
    workItemId: isIdle ? null : 'work-latency-1',
    requestId: isIdle ? null : requestId,
    revision: revision,
    updatedAt: DateTime.utc(2026, 7, 15, 10),
    turnStartedAt: turnStartedAt,
    elapsedMs: elapsedMs,
    baselineReceivedAt: elapsedMs == null ? null : DateTime.utc(2026, 7, 15, 10, 1),
  );
}
