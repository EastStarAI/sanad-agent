// 639b disposable seeded-DB admission / health responsiveness measurement
// fixture. Prints fixed-shape counters and milliseconds only: no content,
// message text, or filesystem paths.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:sanad_agent/core/auth/auth_manager.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/llm_finish_reason.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/handlers/session_query_handler.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/local_gateway_credentials.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/sanad_protocol_bridge.dart';
import 'package:test/test.dart';

import '../../support/memory_agent_secret_store.dart';
import 'daemon_admission_probe_support.dart';
import 'turn_stage_trace_review_fixture.dart';

const int _rows = 486;
const int _contentChars = 1024;

List<Message> _fixedLongHistory({String prefix = 'seed'}) =>
    List<Message>.generate(_rows, (index) {
      final turn = index ~/ 2 + 1;
      final isUser = index.isEven;
      return Message(
        role: isUser ? MessageRole.user : MessageRole.assistant,
        content:
            '${isUser ? 'u' : 'a'}$turn:${'x' * (_contentChars - 12)}',
        finishReason: LLMFinishReason.stop,
        metadata: {
          'message_id': '$prefix-${isUser ? 'u' : 'a'}-$turn',
          'turn_id': '$prefix-t-$turn',
          if (isUser) 'request_id': '$prefix-req-$turn',
          if (isUser) 'input_kind': 'root_turn',
        },
      );
    }, growable: false);

GatewayEvent _eventFor(
  TurnTraceTestHarness harness, {
  required String sessionId,
  required String requestId,
  required String message,
}) => GatewayEvent(
  sessionId: sessionId,
  platformId: 'test-platform',
  type: 'message',
  message: Message(role: MessageRole.user, content: message),
  runId: 'run-$requestId',
  turnRequest: harness.buildEvent(requestId: requestId).turnRequest!.copyWith(
    sessionId: sessionId,
    message: message,
    requestId: requestId,
    workspaceId: harness.workspaceId,
  ),
  metadata: {
    'command': 'message',
    'payload': {
      'session_id': sessionId,
      'request_id': requestId,
      'message': message,
    },
  },
);

/// External health probe driver. Runs in its own isolate so the request
/// driver's clock and event loop are never blocked by daemon admission work.
Future<void> _healthDriverMain(List<Object?> args) async {
  final mainPort = args[0] as SendPort;
  final url = Uri.parse(args[1] as String);
  final token = args[2] as String;
  final inbox = ReceivePort();
  mainPort.send(inbox.sendPort);
  var stop = false;
  inbox.listen((message) {
    if (message == 'stop') stop = true;
  });
  final client = HttpClient();
  final probes = <List<int>>[];
  var errors = 0;
  while (!stop) {
    final start = DateTime.now().microsecondsSinceEpoch;
    try {
      final request = await client.getUrl(url);
      request.headers.set(LocalGatewayCredentials.headerName, token);
      final response = await request.close();
      await response.drain<void>();
      final end = DateTime.now().microsecondsSinceEpoch;
      if (response.statusCode == HttpStatus.ok) {
        probes.add([start, end]);
      } else {
        errors++;
      }
    } catch (_) {
      errors++;
    }
  }
  client.close(force: true);
  inbox.close();
  mainPort.send(<Object?>[probes, errors]);
}

class _HealthDriver {
  _HealthDriver._(this._isolate, this._inbox, this._done, this._results);

  final Isolate _isolate;
  final SendPort _inbox;
  final Completer<List<List<int>>> _done;
  final ReceivePort _results;

  static Future<_HealthDriver> start({required int port}) async {
    final results = ReceivePort();
    final ready = Completer<SendPort>();
    final done = Completer<List<List<int>>>();
    results.listen((message) {
      if (message is SendPort && !ready.isCompleted) {
        ready.complete(message);
      } else if (message is List && !done.isCompleted) {
        final probes = (message[0] as List)
            .whereType<List>()
            .map((entry) => entry.cast<int>().toList(growable: false))
            .toList(growable: false);
        done.complete(probes);
      }
    });
    final isolate = await Isolate.spawn(_healthDriverMain, <Object?>[
      results.sendPort,
      'http://127.0.0.1:$port/health',
      daemonAdmissionProbeToken,
    ]);
    final inbox = await ready.future.timeout(const Duration(seconds: 5));
    return _HealthDriver._(isolate, inbox, done, results);
  }

  Future<List<List<int>>> stop() async {
    _inbox.send('stop');
    final probes = await _done.future.timeout(const Duration(seconds: 5));
    _results.close();
    _isolate.kill(priority: Isolate.beforeNextEvent);
    return probes;
  }
}

double _percentileMs(List<int> micros, double percentile) {
  if (micros.isEmpty) return 0;
  final ordered = [...micros]..sort();
  final index = ((ordered.length - 1) * percentile).round();
  return ordered[index] / 1000;
}

Map<String, Object> _summarize(List<List<int>> probes) {
  final latencies = [for (final probe in probes) probe[1] - probe[0]];
  final sorted = [...latencies]..sort();
  return {
    'count': latencies.length,
    'p50_ms': double.parse(_percentileMs(latencies, 0.50).toStringAsFixed(2)),
    'p95_ms': double.parse(_percentileMs(latencies, 0.95).toStringAsFixed(2)),
    'max_ms': sorted.isEmpty
        ? 0.0
        : double.parse((sorted.last / 1000).toStringAsFixed(2)),
  };
}

Future<Map<String, Object>> _measureHealthSpan({
  required int port,
  required Future<void> Function() runAdmission,
}) async {
  final driver = await _HealthDriver.start(port: port);
  try {
    await Future<void>.delayed(const Duration(milliseconds: 250));
    final admissionStart = DateTime.now().microsecondsSinceEpoch;
    final watch = Stopwatch()..start();
    await runAdmission();
    watch.stop();
    final admissionEnd = DateTime.now().microsecondsSinceEpoch;
    await Future<void>.delayed(const Duration(milliseconds: 250));
    final probes = await driver.stop();
    final baseline = <List<int>>[];
    final during = <List<int>>[];
    for (final probe in probes) {
      if (probe[1] <= admissionStart) {
        baseline.add(probe);
      } else if (probe[0] <= admissionEnd && probe[1] >= admissionStart) {
        during.add(probe);
      }
    }
    return <String, Object>{
      'admission_ms': double.parse(
        (watch.elapsedMicroseconds / 1000).toStringAsFixed(2),
      ),
      'baseline': _summarize(baseline),
      'during': _summarize(during),
    };
  } finally {
    await driver.stop().catchError((_) => <List<int>>[]);
  }
}

void main() {
  test('639b baseline admission attribution and /health responsiveness', () async {
    final harness = await TurnTraceTestHarness.create(
      traceEnabled: true,
      mcpServerCount: 0,
      mcpDelay: Duration.zero,
      initialMessages: _fixedLongHistory(),
      adapter: TurnTraceTestAdapter('probe answer'),
    );
    final capture = TurnTraceTestLogCapture();
    HttpServer? healthServer;
    try {
      getIt.registerSingleton<AuthManager>(
        AuthManager(secretStore: MemoryAgentSecretStore()),
      );
      healthServer = await startDaemonAdmissionHealthRoute(
        harness.tempDir.path,
      );
      final port = healthServer.port;

      final persisted = harness.state.db
          .select(
            'SELECT SUM(LENGTH(data)) AS bytes, COUNT(*) AS rows '
            'FROM messages',
          )
          .first;
      print(
        'PROBE fixture rows=$_rows chars=$_contentChars '
        'persisted_rows=${persisted['rows']} '
        'persisted_bytes=${persisted['bytes']}',
      );

      final sessions = harness.sessions;
      final primaryId = harness.sessionId;

      // Direct metadata-only record vs full-history hydration, separate from
      // turn admission. Cache is cold after seeding.
      var sw = Stopwatch()..start();
      final record = sessions.getSessionRecord(primaryId);
      sw.stop();
      expect(record, isNotNull);
      final recordColdMs = sw.elapsedMicroseconds / 1000;
      sw = Stopwatch()..start();
      final fullSession = sessions.getSession(primaryId);
      sw.stop();
      expect(fullSession!.messages.length, _rows);
      final getSessionColdMs = sw.elapsedMicroseconds / 1000;
      sw = Stopwatch()..start();
      sessions.getSession(primaryId);
      sw.stop();
      final getSessionWarmMs = sw.elapsedMicroseconds / 1000;
      print(
        'PROBE direct get_session_record_cold_ms='
        '${recordColdMs.toStringAsFixed(2)} '
        'get_session_cold_ms=${getSessionColdMs.toStringAsFixed(2)} '
        'get_session_warm_ms=${getSessionWarmMs.toStringAsFixed(2)}',
      );

      // History envelope direct cost, separately from admission.
      sessions.invalidateHistorySnapshot(primaryId);
      final handler = SessionQueryHandler(
        sessionManager: sessions,
        bridge: SanadProtocolBridge(),
      );
      sw = Stopwatch()..start();
      handler.buildHistoryEnvelope(
        CanonicalEvent(
          type: CanonicalEventTypes.getSessionHistory,
          sessionId: primaryId,
          payload: const {'request_id': 'probe-envelope-cold', 'limit': 20},
        ),
      );
      sw.stop();
      final envelopeColdMs = sw.elapsedMicroseconds / 1000;
      sw = Stopwatch()..start();
      handler.buildHistoryEnvelope(
        CanonicalEvent(
          type: CanonicalEventTypes.getSessionHistory,
          sessionId: primaryId,
          payload: const {'request_id': 'probe-envelope-warm', 'limit': 20},
        ),
      );
      sw.stop();
      final envelopeWarmMs = sw.elapsedMicroseconds / 1000;
      print(
        'PROBE envelope_cold_ms=${envelopeColdMs.toStringAsFixed(2)} '
        'envelope_warm_ms=${envelopeWarmMs.toStringAsFixed(2)}',
      );
      // Cold turn admission needs an empty history cache.
      sessions.invalidateHistorySnapshot(primaryId);

      final cold = await _measureHealthSpan(
        port: port,
        runAdmission: () async {
          await harness.orchestrator.handleEvent(
            harness.buildEvent(
              requestId: 'probe-cold-1',
              message: 'cold turn',
            ),
          );
        },
      );
      print(
        'PROBE cold admission_ms=${cold['admission_ms']} '
        'health_baseline=${jsonEncode(cold['baseline'])} '
        'health_during=${jsonEncode(cold['during'])}',
      );
      for (final line in capture.lines) {
        print('PROBE TRACE cold $line');
      }
      capture.records.clear();

      final warm = await _measureHealthSpan(
        port: port,
        runAdmission: () async {
          await harness.orchestrator.handleEvent(
            harness.buildEvent(
              requestId: 'probe-warm-1',
              message: 'warm turn',
            ),
          );
        },
      );
      print(
        'PROBE warm admission_ms=${warm['admission_ms']} '
        'health_baseline=${jsonEncode(warm['baseline'])} '
        'health_during=${jsonEncode(warm['during'])}',
      );
      for (final line in capture.lines) {
        print('PROBE TRACE warm $line');
      }
      capture.records.clear();

      // Burst: three simultaneous cold admissions on separate long sessions,
      // matching delegated resume bursts on one daemon isolate.
      final burstIds = <String>[
        primaryId,
        for (var index = 0; index < 2; index++)
          sessions.createSession('trace-model', providerId: 'inst-trace').sessionId,
      ];
      for (final id in burstIds.skip(1)) {
        sessions.db.replaceMessages(
          id,
          _fixedLongHistory(prefix: 'seed-$id'),
        );
      }
      for (final id in burstIds) {
        sessions.invalidateHistorySnapshot(id);
      }
      final burst = await _measureHealthSpan(
        port: port,
        runAdmission: () async {
          await Future.wait([
            for (var index = 0; index < burstIds.length; index++)
              harness.orchestrator.handleEvent(
                _eventFor(
                  harness,
                  sessionId: burstIds[index],
                  requestId: 'probe-burst-$index',
                  message: 'burst $index',
                ),
              ),
          ]);
        },
      );
      print(
        'PROBE burst sessions=${burstIds.length} '
        'admission_ms=${burst['admission_ms']} '
        'health_baseline=${jsonEncode(burst['baseline'])} '
        'health_during=${jsonEncode(burst['during'])}',
      );
      expect((cold['during'] as Map)['count'], greaterThan(0));
      expect((warm['during'] as Map)['count'], greaterThan(0));
      expect((burst['during'] as Map)['count'], greaterThan(0));
      expect((burst['during'] as Map)['max_ms'], greaterThan(0));
    } finally {
      await healthServer?.close(force: true);
      await capture.dispose();
      await harness.dispose();
    }
  });
}
