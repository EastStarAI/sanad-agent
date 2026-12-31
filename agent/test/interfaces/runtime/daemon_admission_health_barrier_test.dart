// 639b deterministic admission barrier: an authenticated loopback `/health`
// must answer successfully while a turn still owns admission. HTTP failures
// fail the test; no wall-clock threshold and no worker are involved.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:sanad_agent/capabilities/runtime/local_runtime_catalog.dart';
import 'package:sanad_agent/core/auth/auth_manager.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/llm_finish_reason.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/local_gateway_credentials.dart';
import 'package:sanad_agent/interfaces/runtime/local_runtime_orchestrator.dart';
import 'package:test/test.dart';

import '../../support/memory_agent_secret_store.dart';
import 'daemon_admission_probe_support.dart';
import 'turn_stage_trace_review_fixture.dart';

const int _rows = 486;

List<Message> _fixedLongHistory() => List<Message>.generate(_rows, (index) {
  final turn = index ~/ 2 + 1;
  final isUser = index.isEven;
  return Message(
    role: isUser ? MessageRole.user : MessageRole.assistant,
    content: '${isUser ? 'u' : 'a'}$turn',
    finishReason: LLMFinishReason.stop,
    metadata: {
      'message_id': 'seed-${isUser ? 'u' : 'a'}-$turn',
      'turn_id': 'seed-t-$turn',
      if (isUser) 'request_id': 'seed-req-$turn',
      if (isUser) 'input_kind': 'root_turn',
    },
  );
});

/// Pauses turn admission after the durable work item owns the session and
/// before provider execution, so the barrier is deterministic.
class _BarrierRuntimeOrchestrator extends LocalRuntimeOrchestrator {
  _BarrierRuntimeOrchestrator(
    super.workspaceRuntimeService,
    super.runtimeCatalog, {
    required this.entered,
    required this.release,
  });

  final Completer<void> entered;
  final Completer<void> release;

  @override
  Future<Map<String, dynamic>> buildSessionMetadata(
    AgentTurnRequest request, {
    String? platformId,
  }) async {
    if (!entered.isCompleted) entered.complete();
    await release.future;
    return super.buildSessionMetadata(request, platformId: platformId);
  }
}

Future<({int statusCode, Map<String, dynamic>? body})> _getHealth(
  int port, {
  String? token,
}) async {
  final client = HttpClient();
  try {
    final request = await client.getUrl(
      Uri.parse('http://127.0.0.1:$port/health'),
    );
    if (token != null) {
      request.headers.set(LocalGatewayCredentials.headerName, token);
    }
    final response = await request.close();
    final text = await response.transform(utf8.decoder).join();
    Map<String, dynamic>? decoded;
    try {
      decoded = Map<String, dynamic>.from(jsonDecode(text) as Map);
    } catch (_) {
      decoded = null;
    }
    return (statusCode: response.statusCode, body: decoded);
  } finally {
    client.close(force: true);
  }
}

void main() {
  test(
    'authenticated /health succeeds while a turn still owns admission',
    () async {
      final harness = await TurnTraceTestHarness.create(
        traceEnabled: false,
        mcpServerCount: 0,
        mcpDelay: Duration.zero,
        initialMessages: _fixedLongHistory(),
        adapter: TurnTraceTestAdapter('barrier answer'),
      );
      final entered = Completer<void>();
      final release = Completer<void>();
      HttpServer? healthServer;
      try {
        getIt.registerSingleton<AuthManager>(
          AuthManager(secretStore: MemoryAgentSecretStore()),
        );
        getIt.registerSingleton<LocalRuntimeOrchestrator>(
          _BarrierRuntimeOrchestrator(
            harness.workspace,
            getIt<LocalRuntimeCatalog>(),
            entered: entered,
            release: release,
          ),
        );
        healthServer = await startDaemonAdmissionHealthRoute(
          harness.tempDir.path,
        );
        final port = healthServer.port;

        final admission = harness.orchestrator.handleEvent(
          GatewayEvent(
            sessionId: harness.sessionId,
            platformId: 'test-platform',
            type: 'message',
            message: Message(role: MessageRole.user, content: 'barrier turn'),
            runId: 'run-barrier-1',
            turnRequest: harness
                .buildEvent(requestId: 'req-barrier-1')
                .turnRequest!
                .copyWith(
                  sessionId: harness.sessionId,
                  message: 'barrier turn',
                  requestId: 'req-barrier-1',
                  workspaceId: harness.workspaceId,
                ),
            metadata: {
              'command': 'message',
              'payload': {
                'session_id': harness.sessionId,
                'request_id': 'req-barrier-1',
                'message': 'barrier turn',
              },
            },
          ),
        );
        await entered.future.timeout(const Duration(seconds: 5));

        // The turn still owns admission: it is blocked on the barrier, the
        // session is busy, and the durable work item is the active owner.
        expect(entered.isCompleted, isTrue);
        expect(harness.orchestrator.isSessionBusy(harness.sessionId), isTrue);
        final activeWork = getIt<PersistedRuntimeStateRepository>()
            .findActiveWorkItem(harness.sessionId);
        expect(activeWork, isNotNull);
        expect(activeWork!.state.name, 'running');

        // Unauthenticated health is rejected; authenticated health succeeds
        // while admission is still owned. Any transport or HTTP failure fails
        // this test because every request is awaited and asserted.
        final unauthenticated = await _getHealth(port);
        expect(
          unauthenticated.statusCode,
          HttpStatus.unauthorized,
          reason: 'health must stay behind the local credential gate',
        );
        final authenticated = await _getHealth(
          port,
          token: daemonAdmissionProbeToken,
        );
        expect(
          authenticated.statusCode,
          HttpStatus.ok,
          reason: 'a busy admission owner must not block /health',
        );
        expect(authenticated.body?['status'], 'ok');

        release.complete();
        await admission.timeout(const Duration(seconds: 5));
      } finally {
        if (!release.isCompleted) release.complete();
        await healthServer?.close(force: true);
        await harness.dispose();
      }
    },
  );
}
