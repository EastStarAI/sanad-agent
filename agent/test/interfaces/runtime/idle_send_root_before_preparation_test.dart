/// Plan 1068 step 2: an idle Send commits running ownership and its root user
/// row in one admission transaction, echoes the user message before any
/// preparation, and reuses that root in the turn without another append or
/// history read.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:sanad_agent/capabilities/hooks/hook_command_runner.dart';
import 'package:sanad_agent/core/auth/auth_manager.dart';
import 'package:sanad_agent/capabilities/hooks/session_start_hooks.dart';
import 'package:sanad_agent/capabilities/mcp/sanad_settings_store.dart';
import 'package:sanad_agent/capabilities/registry/tools_registry.dart';
import 'package:sanad_agent/capabilities/runtime/runtime_context_builder.dart';
import 'package:sanad_agent/capabilities/skills/skill_registry.dart';
import 'package:sanad_agent/capabilities/models/tool_schema.dart';
import 'package:sanad_agent/capabilities/runtime/local_runtime_catalog.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/agent_response.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/engine/agent_runner.dart';
import 'package:sanad_agent/engine/adapters/llm_adapter.dart';
import 'package:sanad_agent/engine/adapters/llm_request_options.dart';
import 'package:sanad_agent/evolution/db/message_history_identity.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/capabilities.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/sanad_protocol_bridge.dart';
import 'package:sanad_agent/interfaces/runtime/local_runtime_orchestrator.dart';
import 'package:sanad_agent/interfaces/runtime/session_run_orchestrator.dart';
import 'package:sanad_agent/engine/runtime/run_cancellation_scope.dart';
import 'package:sanad_agent/interfaces/runtime/session_turn_executor.dart';
import 'package:sanad_agent/interfaces/runtime/turn_replay_service.dart';
import 'package:test/test.dart';

import 'turn_stage_trace_review_fixture.dart';

const _mainBaselineTopLevelTransactions = 7;

class _CapturingAdapter implements LLMAdapter {
  _CapturingAdapter([this.answer = 'BASELINE_ANSWER']);

  final String answer;
  int calls = 0;
  final List<Map<String, dynamic>> requests = [];

  @override
  Future<AgentResponse> generateResponse(
    List<dynamic> history, {
    List<dynamic>? tools,
    String? modelOverride,
    LLMRequestOptions options = const LLMRequestOptions(),
  }) async => AgentResponse(
    message: Message(role: MessageRole.assistant, content: answer),
  );

  @override
  Stream<AgentResponse> generateStream(
    List<dynamic> history, {
    List<dynamic>? tools,
    String? modelOverride,
    LLMRequestOptions options = const LLMRequestOptions(),
  }) async* {
    calls++;
    requests.add({
      'model': modelOverride,
      'thinking_mode': options.thinkingMode,
      'messages': [
        for (final raw in history)
          if (raw is Message)
            {
              'role': raw.role.name,
              'content': raw.content,
              if (raw.attachments.isNotEmpty)
                'attachments': [
                  for (final a in raw.attachments)
                    {
                      'kind': a.kind.name,
                      'name': a.safeName,
                      'mime': a.mimeType,
                      'size': a.sizeBytes,
                    },
                ],
              if (raw.toolCalls != null)
                'tool_calls': [
                  for (final t in raw.toolCalls!)
                    {'id': t.id, 'name': t.name, 'arguments': t.arguments},
                ],
              if (raw.toolCallId != null) 'tool_call_id': raw.toolCallId,
              'finish_reason': raw.finishReason.name,
            }
          else
            {'raw': raw.toString()},
      ],
      if (tools != null)
        'tools': [
          for (final tool in tools)
            tool is ToolSchema ? tool.toJson() : tool.toString(),
        ],
    });
    yield AgentResponse(
      message: Message(role: MessageRole.assistant, content: answer),
    );
  }

  @override
  Future<int> getContextLimit([String? modelOverride]) async => 1 << 20;

  @override
  Future<List<ModelOption>> getAvailableModels() async => const [];
}

class _GateRuntimeOrchestrator extends LocalRuntimeOrchestrator {
  _GateRuntimeOrchestrator(
    super.workspaceRuntimeService,
    super.runtimeCatalog, {
    super.runtimeContextBuilder,
    this.entered,
    this.release,
  });

  final Completer<void>? entered;
  final Completer<void>? release;
  Object? failure;

  @override
  Future<Map<String, dynamic>> buildSessionMetadata(
    AgentTurnRequest request, {
    String? platformId,
  }) async {
    final entered = this.entered;
    if (entered != null && !entered.isCompleted) {
      entered.complete();
      final release = this.release;
      if (release != null) await release.future;
    }
    final error = failure;
    if (error != null) throw error;
    return super.buildSessionMetadata(request, platformId: platformId);
  }
}

class _HoldingPluginManager extends ControlledPluginManager {
  _HoldingPluginManager({this.entered, this.release});

  final Completer<void>? entered;
  final Completer<void>? release;
  final List<Message> notified = [];

  int get rootNotifications =>
      notified.where((message) => message.role == MessageRole.user).length;

  @override
  Future<void> notifyMessage(Message message) async {
    notified.add(message);
    entered?.complete();
    final release = this.release;
    if (release != null) await release.future;
    await super.notifyMessage(message);
  }
}

class _ScriptedHookRunner extends HookCommandRunner {
  _ScriptedHookRunner({this.blockedCommand, this.entered, this.hold});

  final String? blockedCommand;
  final Completer<void>? entered;
  final Completer<void>? hold;
  final List<String> commands = [];

  @override
  Future<HookCommandResult> run({
    required String command,
    required String workingDirectory,
    required Map<String, dynamic> stdinPayload,
    required int timeoutMs,
    RunCancellationScope? cancellationScope,
    String warningLabel = 'SessionStart',
  }) async {
    commands.add(command);
    if (command == blockedCommand) {
      final entered = this.entered;
      if (entered != null && !entered.isCompleted) entered.complete();
      final hold = this.hold;
      if (hold != null) await hold.future;
      return const HookCommandResult();
    }
    return HookCommandResult(text: '$command-output');
  }
}

class _ResponseRecorder {
  _ResponseRecorder(SessionRunOrchestrator orchestrator) {
    _subscription = orchestrator.responses.listen(_items.add);
  }

  final List<GatewayResponse> _items = [];
  late final StreamSubscription<GatewayResponse> _subscription;

  List<GatewayResponse> get items => _items;

  int userEchoes(String requestId) => _items
      .where(
        (response) =>
            response.message.role == MessageRole.user &&
            response.message.metadata?['request_id'] == requestId,
      )
      .length;

  int liveUserEchoes(String requestId) => _items
      .where(
        (response) =>
            response.message.role == MessageRole.user &&
            response.message.metadata?['request_id'] == requestId &&
            response.message.metadata?['queued'] != true,
      )
      .length;

  bool hasCanonical(String type) => _items.any(
    (response) => response.message.metadata?['canonical_event_type'] == type,
  );

  bool hasErrorCode(String code) => _items.any(
    (response) => response.message.metadata?['error_code'] == code,
  );

  Future<void> dispose() => _subscription.cancel();
}

Future<void> _waitFor(
  bool Function() condition, {
  String reason = 'condition',
  int attempts = 400,
}) async {
  for (var attempt = 0; attempt < attempts; attempt++) {
    if (condition()) return;
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  fail('Timed out waiting for $reason');
}

List<Message> _allRoots(TurnTraceTestHarness harness) => harness.sessions
    .getMessages(harness.sessionId)
    .where(
      (message) =>
          message.role == MessageRole.user &&
          MessageHistoryIdentity.isRootUser(message),
    )
    .toList();

List<Message> _roots(TurnTraceTestHarness harness, String requestId) => harness
    .sessions
    .getMessages(harness.sessionId)
    .where(
      (message) =>
          message.role == MessageRole.user &&
          MessageHistoryIdentity.isRootUser(message) &&
          message.metadata?['request_id'] == requestId,
    )
    .toList();

String _normalize(String raw, TurnTraceTestHarness harness) {
  var out = raw;
  out = out.replaceAll(harness.sessionId, '<session>');
  out = out.replaceAll(harness.workspaceId, '<workspace>');
  // Machine-dependent paths appear raw and, on Windows, JSON-escaped; the
  // temp root also appears resolved (/private/... on macOS). Replace every
  // form of the temp root and of this machine's home directory so the bytes
  // compare identically on any host. Everything else stays byte-exact.
  final tempPaths = <String>{harness.tempDir.path};
  try {
    tempPaths.add(Directory(harness.tempDir.path).resolveSymbolicLinksSync());
  } catch (_) {}
  if (Platform.isMacOS && harness.tempDir.path.startsWith('/var/')) {
    tempPaths.add('/private${harness.tempDir.path}');
  }
  final home = Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'];
  final needles = <String>[
    ...tempPaths,
    if (home != null && home.isNotEmpty) home,
  ]..sort((a, b) => b.length.compareTo(a.length));
  for (final needle in needles) {
    out = out.replaceAll(needle, '<home>');
    out = out.replaceAll(needle.replaceAll(r'\', r'\\'), '<home>');
  }
  out = out.replaceAll(r'\\workspace', '/workspace');
  out = out.replaceAll(RegExp(r'Host: [^\\]*'), 'Host: <host>');
  // OS-conditional hint paragraphs (Windows hostname note and cmd shell
  // hint, WSL hint) are machine-dependent like the Host line; the baseline
  // was captured without them, so drop them in the captured bytes too.
  out = out.replaceAll(RegExp(r'\\nNote: on Windows,.*?never the hostname\.'), '');
  out = out.replaceAll(
    RegExp(r'\\n\\nShell: on this Windows host.*?installed and available in PATH\.'),
    '',
  );
  out = out.replaceAll(
    RegExp(r'\\n\\nYou are running inside WSL.*?username if needed\.'),
    '',
  );
  out = out.replaceAll(RegExp(r'Date: \d{4}-\d{2}-\d{2}'), 'Date: <date>');
  return out;
}

Map<String, String> _fields(String line) {
  final fields = <String, String>{};
  for (final token in line.split(' ').skip(1)) {
    final separator = token.indexOf('=');
    if (separator <= 0) continue;
    fields[token.substring(0, separator)] = token.substring(separator + 1);
  }
  return fields;
}

List<(String, Map<String, String>)> _stages(List<String> lines) => [
  for (final line in lines)
    if (line.startsWith('turn_stage '))
      (_fields(line)['stage']!, _fields(line)),
];

void main() {
  test(
    'idle Send echoes its stored root before preparation and sends baseline bytes',
    () async {
      final adapter = _CapturingAdapter();
      final metadataEntered = Completer<void>();
      final metadataRelease = Completer<void>();
      final mcpEntered = Completer<void>();
      final mcpRelease = Completer<void>();
      final pluginEntered = Completer<void>();
      final pluginRelease = Completer<void>();
      final pluginManager = _HoldingPluginManager(
        entered: pluginEntered,
        release: pluginRelease,
      );
      final harness = await TurnTraceTestHarness.create(
        adapter: adapter,
        pluginManager: pluginManager,
        mcpServerCount: 1,
        mcpDelay: Duration.zero,
        mcpGate: () {
          if (!mcpEntered.isCompleted) {
            mcpEntered.complete();
            return mcpRelease.future;
          }
          return Future<void>.value();
        },
      );
      final responses = _ResponseRecorder(harness.orchestrator);
      try {
        getIt.registerSingleton<LocalRuntimeOrchestrator>(
          _GateRuntimeOrchestrator(
            harness.workspace,
            getIt<LocalRuntimeCatalog>(),
            // The byte-exact baseline must not depend on skills installed
            // under the developer's real HOME: pin discovery to the harness
            // temp home, which holds only the seeded workspace skill.
            runtimeContextBuilder: RuntimeContextBuilder(
              skillRegistry: SkillRegistry(
                environment: {
                  'SANAD_HOME': harness.tempDir.path,
                  'HOME': harness.tempDir.path,
                },
              ),
            ),
            entered: metadataEntered,
            release: metadataRelease,
          ),
        );
        final turn = harness.orchestrator.handleEvent(
          harness.buildEvent(
            requestId: 'req-baseline',
            message: 'baseline message',
            runId: 'run-baseline',
          ),
        );

        await metadataEntered.future.timeout(const Duration(seconds: 5));
        void expectShown(String stage) {
          expect(_roots(harness, 'req-baseline'), hasLength(1), reason: stage);
          expect(responses.userEchoes('req-baseline'), 1, reason: stage);
          expect(adapter.calls, 0, reason: stage);
        }

        expectShown('metadata gate');
        expect(pluginManager.notified, isEmpty);

        metadataRelease.complete();
        await mcpEntered.future.timeout(const Duration(seconds: 5));
        expectShown('mcp gate');
        expect(pluginManager.notified, isEmpty);

        mcpRelease.complete();
        await pluginEntered.future.timeout(const Duration(seconds: 5));
        expectShown('plugin gate');
        expect(pluginManager.rootNotifications, 1);

        pluginRelease.complete();
        await turn.timeout(const Duration(seconds: 10));
        await _waitFor(() => adapter.calls == 1, reason: 'model request');
        expect(_roots(harness, 'req-baseline'), hasLength(1));
        expect(responses.userEchoes('req-baseline'), 1);
        expect(pluginManager.rootNotifications, 1);

        final body = _normalize(jsonEncode(adapter.requests.single), harness);
        final baseline = File(
          'test/interfaces/runtime/fixtures/idle_send_request_main_baseline.json',
        ).readAsStringSync();
        expect(body, equals(baseline));
      } finally {
        await responses.dispose();
        await harness.dispose();
      }
    },
  );

  test(
    'Stop while held keeps the stored root and sends no model request, then retry works',
    () async {
      final adapter = _CapturingAdapter('STOP_RETRY_ANSWER');
      final metadataEntered = Completer<void>();
      final metadataRelease = Completer<void>();
      final harness = await TurnTraceTestHarness.create(
        adapter: adapter,
        mcpServerCount: 0,
        mcpDelay: Duration.zero,
      );
      final responses = _ResponseRecorder(harness.orchestrator);
      try {
        getIt.registerSingleton<LocalRuntimeOrchestrator>(
          _GateRuntimeOrchestrator(
            harness.workspace,
            getIt<LocalRuntimeCatalog>(),
            entered: metadataEntered,
            release: metadataRelease,
          ),
        );
        final stoppedTurn = harness.orchestrator.handleEvent(
          harness.buildEvent(requestId: 'req-stop', message: 'stop while held'),
        );
        await metadataEntered.future.timeout(const Duration(seconds: 5));
        expect(_roots(harness, 'req-stop'), hasLength(1));
        expect(responses.userEchoes('req-stop'), 1);

        final stop = harness.orchestrator.requestStop(harness.sessionId);
        metadataRelease.complete();
        await stop.timeout(const Duration(seconds: 8));
        await stoppedTurn.timeout(const Duration(seconds: 5));

        expect(responses.hasCanonical('stopped'), isTrue);
        expect(adapter.calls, 0);
        expect(_roots(harness, 'req-stop'), hasLength(1));
        expect(responses.userEchoes('req-stop'), 1);

        final retry = harness.orchestrator.handleEvent(
          harness.buildEvent(
            requestId: 'req-after-stop',
            message: 'retry after stop',
          ),
        );
        await _waitFor(() => adapter.calls == 1, reason: 'retry model send');
        await retry.timeout(const Duration(seconds: 5));
        expect(_roots(harness, 'req-stop'), hasLength(1));
        expect(_roots(harness, 'req-after-stop'), hasLength(1));
        expect(responses.userEchoes('req-after-stop'), 1);
      } finally {
        await responses.dispose();
        await harness.dispose();
      }
    },
  );

  test(
    'preparation failure keeps the stored root and typed failure, then retry works',
    () async {
      final adapter = _CapturingAdapter('RETRY_ANSWER');
      final metadataEntered = Completer<void>();
      final metadataRelease = Completer<void>();
      final harness = await TurnTraceTestHarness.create(
        adapter: adapter,
        mcpServerCount: 0,
        mcpDelay: Duration.zero,
      );
      final responses = _ResponseRecorder(harness.orchestrator);
      final gate = _GateRuntimeOrchestrator(
        harness.workspace,
        getIt<LocalRuntimeCatalog>(),
        entered: metadataEntered,
        release: metadataRelease,
      )..failure = StateError('preparation failed');
      try {
        getIt.registerSingleton<LocalRuntimeOrchestrator>(gate);
        final failedTurn = harness.orchestrator.handleEvent(
          harness.buildEvent(
            requestId: 'req-prep-fail',
            message: 'prep failure',
          ),
        );
        await metadataEntered.future.timeout(const Duration(seconds: 5));
        metadataRelease.complete();
        await _waitFor(
          () => responses.hasErrorCode(SessionTurnExecutor.turnFailedErrorCode),
          reason: 'typed turn failure',
        );
        await failedTurn.timeout(const Duration(seconds: 5));
        expect(adapter.calls, 0);
        expect(_roots(harness, 'req-prep-fail'), hasLength(1));
        expect(responses.userEchoes('req-prep-fail'), 1);

        gate.failure = null;
        final retry = harness.orchestrator.handleEvent(
          harness.buildEvent(
            requestId: 'req-prep-retry',
            message: 'retry after prep failure',
          ),
        );
        await _waitFor(() => adapter.calls == 1, reason: 'retry model send');
        await retry.timeout(const Duration(seconds: 5));
        expect(_roots(harness, 'req-prep-fail'), hasLength(1));
        expect(_roots(harness, 'req-prep-retry'), hasLength(1));
        expect(responses.userEchoes('req-prep-retry'), 1);
      } finally {
        await responses.dispose();
        await harness.dispose();
      }
    },
  );

  test(
    'runner construction failure keeps the stored root and typed failure, then retry works',
    () async {
      final adapter = _CapturingAdapter('CTOR_RETRY_ANSWER');
      final harness = await TurnTraceTestHarness.create(
        adapter: adapter,
        mcpServerCount: 0,
        mcpDelay: Duration.zero,
      );
      final responses = _ResponseRecorder(harness.orchestrator);
      try {
        var failConstruction = true;
        getIt.registerFactoryParam<AgentRunner, String?, dynamic>((
          sessionId,
          _,
        ) {
          if (failConstruction) {
            throw StateError('runner construction failed');
          }
          return AgentRunner(
            adapter,
            ToolsRegistry(),
            harness.sessions,
            pluginManager: harness.pluginManager,
            existingSessionId: sessionId,
          );
        });
        await harness.orchestrator.handleEvent(
          harness.buildEvent(
            requestId: 'req-ctor-fail',
            message: 'runner construction failure',
          ),
        );
        expect(
          responses.hasErrorCode(SessionTurnExecutor.turnFailedErrorCode),
          isTrue,
        );
        expect(adapter.calls, 0);
        expect(_roots(harness, 'req-ctor-fail'), hasLength(1));
        expect(responses.userEchoes('req-ctor-fail'), 1);
        expect(harness.runtime.findActiveWorkItem(harness.sessionId), isNull);

        failConstruction = false;
        final retry = harness.orchestrator.handleEvent(
          harness.buildEvent(
            requestId: 'req-ctor-retry',
            message: 'retry after runner construction failure',
          ),
        );
        await _waitFor(() => adapter.calls == 1, reason: 'retry model send');
        await retry.timeout(const Duration(seconds: 5));
        expect(_roots(harness, 'req-ctor-fail'), hasLength(1));
        expect(_roots(harness, 'req-ctor-retry'), hasLength(1));
        expect(responses.userEchoes('req-ctor-retry'), 1);
      } finally {
        await responses.dispose();
        await harness.dispose();
      }
    },
  );

  test(
    'root store failure rolls back ownership and echo, then retry works',
    () async {
      final adapter = _CapturingAdapter('STORE_RETRY_ANSWER');
      final harness = await TurnTraceTestHarness.create(
        adapter: adapter,
        mcpServerCount: 0,
        mcpDelay: Duration.zero,
      );
      final responses = _ResponseRecorder(harness.orchestrator);
      try {
        harness.state.db.execute('''
          CREATE TRIGGER fail_idle_root_insert
          BEFORE INSERT ON messages
          WHEN NEW.request_id = 'req-store-fail'
          BEGIN
            SELECT RAISE(ABORT, 'simulated root store failure');
          END;
        ''');
        Object? failure;
        try {
          await harness.orchestrator.handleEvent(
            harness.buildEvent(
              requestId: 'req-store-fail',
              message: 'store failure',
            ),
          );
        } catch (error) {
          failure = error;
        }
        expect(failure, isNotNull);
        expect(_roots(harness, 'req-store-fail'), isEmpty);
        expect(responses.userEchoes('req-store-fail'), 0);
        expect(adapter.calls, 0);
        expect(harness.runtime.findActiveWorkItem(harness.sessionId), isNull);
        expect(
          harness.orchestrator.getQueuedEvents(harness.sessionId),
          isEmpty,
        );

        harness.state.db.execute('DROP TRIGGER fail_idle_root_insert');
        final retry = harness.orchestrator.handleEvent(
          harness.buildEvent(
            requestId: 'req-store-fail',
            message: 'store failure',
          ),
        );
        await _waitFor(() => adapter.calls == 1, reason: 'retry model send');
        await retry.timeout(const Duration(seconds: 5));
        expect(_roots(harness, 'req-store-fail'), hasLength(1));
        expect(responses.userEchoes('req-store-fail'), 1);
      } finally {
        await responses.dispose();
        await harness.dispose();
      }
    },
  );

  test(
    'duplicate Send while held keeps one root, echo, and model request',
    () async {
      final adapter = _CapturingAdapter('DUPLICATE_ANSWER');
      final metadataEntered = Completer<void>();
      final metadataRelease = Completer<void>();
      final pluginManager = _HoldingPluginManager();
      final harness = await TurnTraceTestHarness.create(
        adapter: adapter,
        pluginManager: pluginManager,
        mcpServerCount: 0,
        mcpDelay: Duration.zero,
      );
      final responses = _ResponseRecorder(harness.orchestrator);
      try {
        getIt.registerSingleton<LocalRuntimeOrchestrator>(
          _GateRuntimeOrchestrator(
            harness.workspace,
            getIt<LocalRuntimeCatalog>(),
            entered: metadataEntered,
            release: metadataRelease,
          ),
        );
        final first = harness.orchestrator.handleEvent(
          harness.buildEvent(
            requestId: 'req-dup',
            message: 'duplicate message',
          ),
        );
        await metadataEntered.future.timeout(const Duration(seconds: 5));
        final duplicate = harness.orchestrator.handleEvent(
          harness.buildEvent(
            requestId: 'req-dup',
            message: 'duplicate message',
          ),
        );
        await duplicate.timeout(const Duration(seconds: 5));
        expect(_roots(harness, 'req-dup'), hasLength(1));
        expect(responses.userEchoes('req-dup'), 1);
        expect(adapter.calls, 0);

        metadataRelease.complete();
        await first.timeout(const Duration(seconds: 10));
        await _waitFor(() => adapter.calls == 1, reason: 'single model send');
        expect(_roots(harness, 'req-dup'), hasLength(1));
        expect(responses.userEchoes('req-dup'), 1);
        expect(pluginManager.rootNotifications, 1);
      } finally {
        await responses.dispose();
        await harness.dispose();
      }
    },
  );

  test(
    'restart while held keeps one root, one echo, and one model request',
    () async {
      final adapter = _CapturingAdapter('RESTART_ANSWER');
      final metadataEntered = Completer<void>();
      final metadataRelease = Completer<void>();
      final pluginManager = _HoldingPluginManager();
      final harness = await TurnTraceTestHarness.create(
        adapter: adapter,
        pluginManager: pluginManager,
        mcpServerCount: 0,
        mcpDelay: Duration.zero,
      );
      final responses = _ResponseRecorder(harness.orchestrator);
      SessionRunOrchestrator? restarted;
      _ResponseRecorder? restartedResponses;
      try {
        getIt.registerSingleton<LocalRuntimeOrchestrator>(
          _GateRuntimeOrchestrator(
            harness.workspace,
            getIt<LocalRuntimeCatalog>(),
            entered: metadataEntered,
            release: metadataRelease,
          ),
        );
        unawaited(
          harness.orchestrator.handleEvent(
            harness.buildEvent(
              requestId: 'req-restart',
              message: 'restart while held',
            ),
          ),
        );
        await metadataEntered.future.timeout(const Duration(seconds: 5));
        expect(_roots(harness, 'req-restart'), hasLength(1));
        expect(responses.userEchoes('req-restart'), 1);
        expect(adapter.calls, 0);

        restarted = SessionRunOrchestrator();
        restartedResponses = _ResponseRecorder(restarted);
        await restarted.restorePersistedState();
        await _waitFor(() => adapter.calls == 1, reason: 'restored model send');
        await _waitFor(
          () => harness.runtime.findActiveWorkItem(harness.sessionId) == null,
          reason: 'restored work item terminal',
        );

        expect(_roots(harness, 'req-restart'), hasLength(1));
        expect(responses.userEchoes('req-restart'), 1);
        expect(restartedResponses.userEchoes('req-restart'), 0);
        expect(pluginManager.rootNotifications, 1);
      } finally {
        await restartedResponses?.dispose();
        restarted?.dispose();
        await responses.dispose();
        await harness.dispose();
      }
    },
  );

  test(
    'racing idle Sends queue the second without precommitting its root',
    () async {
      final adapter = _CapturingAdapter('RACE_ANSWER');
      final metadataEntered = Completer<void>();
      final metadataRelease = Completer<void>();
      final pluginManager = _HoldingPluginManager();
      final harness = await TurnTraceTestHarness.create(
        adapter: adapter,
        pluginManager: pluginManager,
        mcpServerCount: 0,
        mcpDelay: Duration.zero,
      );
      final responses = _ResponseRecorder(harness.orchestrator);
      SessionRunOrchestrator? restarted;
      _ResponseRecorder? restartedResponses;
      try {
        getIt.registerSingleton<LocalRuntimeOrchestrator>(
          _GateRuntimeOrchestrator(
            harness.workspace,
            getIt<LocalRuntimeCatalog>(),
            entered: metadataEntered,
            release: metadataRelease,
          ),
        );
        final chainBarrier = Completer<void>();
        final heldChain = harness.orchestrator.stopCoordinator
            .serializeSessionOperation(
              harness.sessionId,
              () => chainBarrier.future,
            );
        unawaited(
          harness.orchestrator.handleEvent(
            harness.buildEvent(
              requestId: 'req-race-first',
              message: 'first racing send',
            ),
          ),
        );
        unawaited(
          harness.orchestrator.handleEvent(
            harness.buildEvent(
              requestId: 'req-race-second',
              message: 'second racing send',
            ),
          ),
        );
        await Future<void>.delayed(Duration.zero);
        chainBarrier.complete();
        await heldChain;
        await metadataEntered.future.timeout(const Duration(seconds: 5));
        await _waitFor(
          () => responses.userEchoes('req-race-second') == 1,
          reason: 'queued acknowledgement for the second send',
        );
        final queued = harness.runtime.workItems.findByRequestId(
          harness.sessionId,
          'req-race-second',
        );
        expect(queued?.state, SessionWorkState.queued);
        expect(
          (queued?.payload['eventMetadata'] as Map?)?['root_precommitted'],
          isNot(true),
        );
        expect(_roots(harness, 'req-race-first'), hasLength(1));
        expect(_roots(harness, 'req-race-second'), isEmpty);

        restarted = SessionRunOrchestrator();
        restartedResponses = _ResponseRecorder(restarted);
        await restarted.restorePersistedState();
        await _waitFor(
          () =>
              _roots(harness, 'req-race-second').length == 1 &&
              harness.runtime
                  .findRestorableWorkItems(harness.sessionId)
                  .isEmpty,
          reason: 'restored queued send completed',
        );
        await _waitFor(
          () => adapter.calls == 2,
          reason: 'both racing sends reached the model once',
        );

        expect(_roots(harness, 'req-race-second'), hasLength(1));
        expect(responses.liveUserEchoes('req-race-second'), 0);
        expect(restartedResponses.liveUserEchoes('req-race-second'), 1);
        expect(
          adapter.requests
              .where(
                (request) => (request['messages'] as List).any(
                  (message) =>
                      message is Map &&
                      message['role'] == 'user' &&
                      message['content'] == 'second racing send',
                ),
              )
              .length,
          1,
          reason: 'queued message sent once',
        );
      } finally {
        await restartedResponses?.dispose();
        restarted?.dispose();
        await responses.dispose();
        await harness.dispose();
      }
    },
  );

  test(
    'existing durable root without work item is not re-notified to plugins',
    () async {
      final adapter = _CapturingAdapter('ROOT_ONCE_ANSWER');
      final pluginManager = _HoldingPluginManager();
      final harness = await TurnTraceTestHarness.create(
        adapter: adapter,
        pluginManager: pluginManager,
        mcpServerCount: 0,
        mcpDelay: Duration.zero,
      );
      final responses = _ResponseRecorder(harness.orchestrator);
      try {
        await harness.orchestrator.handleEvent(
          harness.buildEvent(
            requestId: 'req-root-once',
            message: 'notify root once',
          ),
        );
        await _waitFor(() => adapter.calls == 1, reason: 'first model send');
        expect(pluginManager.rootNotifications, 1);
        final work = harness.runtime.workItems.findByRequestId(
          harness.sessionId,
          'req-root-once',
        );
        expect(work, isNotNull);
        harness.runtime.workItems.deleteWorkItem(work!.workItemId);

        await harness.orchestrator.handleEvent(
          harness.buildEvent(
            requestId: 'req-root-once',
            message: 'notify root once',
          ),
        );
        await _waitFor(() => adapter.calls == 2, reason: 'reused root send');

        expect(_roots(harness, 'req-root-once'), hasLength(1));
        expect(pluginManager.rootNotifications, 1);
      } finally {
        await responses.dispose();
        await harness.dispose();
      }
    },
  );

  test(
    'idle admission keeps one root commit transaction and no extra history read',
    () async {
      final adapter = _CapturingAdapter('COUNT_ANSWER');
      final harness = await TurnTraceTestHarness.create(
        adapter: adapter,
        traceEnabled: true,
        controlled: true,
        mcpServerCount: 1,
        mcpDelay: Duration.zero,
      );
      final capture = TurnTraceTestLogCapture();
      final responses = _ResponseRecorder(harness.orchestrator);
      try {
        final before = harness.controlledDb!.topLevelTransactions;
        final turn = harness.orchestrator.handleEvent(
          harness.buildEvent(requestId: 'req-count', message: 'count message'),
        );
        await _waitFor(() => adapter.calls == 1, reason: 'counted send');
        await turn.timeout(const Duration(seconds: 5));
        final transactions =
            harness.controlledDb!.topLevelTransactions - before;
        final stages = _stages(capture.lines);
        final appendRoots = stages
            .where((entry) => entry.$1 == 'append_root')
            .toList();
        final historyReads = stages
            .where(
              (entry) => entry.$1 == 'ctor' || entry.$1 == 'reload_history',
            )
            .toList();

        expect(_roots(harness, 'req-count'), hasLength(1));
        expect(responses.userEchoes('req-count'), 1);
        expect(adapter.calls, 1);
        expect(
          transactions,
          lessThan(_mainBaselineTopLevelTransactions),
          reason: 'combined admission removes one top-level transaction',
        );
        expect(transactions, equals(6));
        expect(appendRoots, hasLength(1));
        expect(appendRoots.single.$2['inserted'], equals('true'));
        final fullReads = historyReads
            .where((entry) => entry.$2['cache'] == 'miss')
            .toList();
        final cachedReads = historyReads
            .where((entry) => entry.$2['cache'] == 'hit')
            .toList();
        expect(fullReads, hasLength(1), reason: 'one full history read');
        expect(fullReads.single.$1, equals('ctor'));
        expect(fullReads.single.$2['rows'], equals('2'));
        expect(cachedReads, hasLength(1));
        expect(cachedReads.single.$1, equals('reload_history'));
        expect(cachedReads.single.$2['rows'], equals('2'));
      } finally {
        await responses.dispose();
        await capture.dispose();
        await harness.dispose();
      }
    },
  );

  test(
    'session start hook sees history before the stored root on an empty session',
    () async {
      final adapter = _CapturingAdapter('HOOK_ANSWER');
      final harness = await TurnTraceTestHarness.create(
        adapter: adapter,
        mcpServerCount: 0,
        mcpDelay: Duration.zero,
        initialMessages: const [],
      );
      final responses = _ResponseRecorder(harness.orchestrator);
      try {
        final store = SanadSettingsStore(
          homeDirectoryPath: harness.tempDir.path,
        );
        await store.saveWorkspaceSettingsDocument(harness.workspaceDir.path, {
          'hooks': {
            'SessionStart': [
              {
                'matcher': 'startup',
                'hooks': [
                  {'type': 'command', 'command': 'printf startup-hook-marker'},
                ],
              },
              {
                'matcher': 'resume',
                'hooks': [
                  {'type': 'command', 'command': 'printf resume-hook-marker'},
                ],
              },
            ],
          },
        });
        getIt.registerSingleton<SessionStartHookService>(
          SessionStartHookService(
            settingsStore: store,
            workspacePathFor: (_) => harness.workspaceDir.path,
            userHomeDirectory: harness.workspaceDir.path,
          ),
        );
        final turn = harness.orchestrator.handleEvent(
          harness.buildEvent(
            requestId: 'req-hook',
            message: 'first message on empty session',
          ),
        );
        await _waitFor(() => adapter.calls == 1, reason: 'hooked send');
        await turn.timeout(const Duration(seconds: 5));
        final hookEntries = harness.sessions
            .getMessages(harness.sessionId)
            .where(MessageHistoryIdentity.isHookOutput)
            .toList();
        expect(hookEntries, hasLength(1));
        expect(hookEntries.single.content, equals('startup-hook-marker'));
        expect(hookEntries.single.metadata?['hook_source'], equals('startup'));
        expect(_roots(harness, 'req-hook'), hasLength(1));
        expect(responses.userEchoes('req-hook'), 1);
      } finally {
        await responses.dispose();
        await harness.dispose();
      }
    },
  );

  test(
    'restart after startup hook acted but before first checkpoint uses resume source',
    () async {
      final adapter = _CapturingAdapter('HOOK_RESTART_ANSWER');
      final harness = await TurnTraceTestHarness.create(
        adapter: adapter,
        mcpServerCount: 0,
        mcpDelay: Duration.zero,
        initialMessages: const [],
      );
      final responses = _ResponseRecorder(harness.orchestrator);
      SessionRunOrchestrator? restarted;
      _ResponseRecorder? restartedResponses;
      try {
        final store = SanadSettingsStore(
          homeDirectoryPath: harness.tempDir.path,
        );
        await store.saveWorkspaceSettingsDocument(harness.workspaceDir.path, {
          'hooks': {
            'SessionStart': [
              {
                'matcher': 'startup',
                'hooks': [
                  {'type': 'command', 'command': 'startup-act'},
                  {'type': 'command', 'command': 'startup-wait'},
                ],
              },
              {
                'matcher': 'resume',
                'hooks': [
                  {'type': 'command', 'command': 'resume-after-restart'},
                ],
              },
            ],
          },
        });
        final entered = Completer<void>();
        final hold = Completer<void>();
        getIt.registerSingleton<SessionStartHookService>(
          SessionStartHookService(
            settingsStore: store,
            commandRunner: _ScriptedHookRunner(
              blockedCommand: 'startup-wait',
              entered: entered,
              hold: hold,
            ),
            workspacePathFor: (_) => harness.workspaceDir.path,
            userHomeDirectory: harness.workspaceDir.path,
          ),
        );
        unawaited(
          harness.orchestrator.handleEvent(
            harness.buildEvent(
              requestId: 'req-hook-restart',
              message: 'startup hook before checkpoint',
            ),
          ),
        );
        await entered.future.timeout(const Duration(seconds: 5));
        expect(_roots(harness, 'req-hook-restart'), hasLength(1));
        expect(adapter.calls, 0);

        getIt.unregister<SessionStartHookService>();
        final resumeRunner = _ScriptedHookRunner();
        getIt.registerSingleton<SessionStartHookService>(
          SessionStartHookService(
            settingsStore: store,
            commandRunner: resumeRunner,
            workspacePathFor: (_) => harness.workspaceDir.path,
            userHomeDirectory: harness.workspaceDir.path,
          ),
        );
        restarted = SessionRunOrchestrator();
        restartedResponses = _ResponseRecorder(restarted);
        await restarted.restorePersistedState();
        await _waitFor(
          () => adapter.calls == 1,
          reason: 'restored hooked send',
        );
        await _waitFor(
          () => harness.runtime.findActiveWorkItem(harness.sessionId) == null,
          reason: 'restored work item terminal',
        );

        expect(resumeRunner.commands, equals(['resume-after-restart']));
        expect(_roots(harness, 'req-hook-restart'), hasLength(1));
        expect(responses.userEchoes('req-hook-restart'), 1);
        expect(restartedResponses.userEchoes('req-hook-restart'), 0);
        final hookEntries = harness.sessions
            .getMessages(harness.sessionId)
            .where(MessageHistoryIdentity.isHookOutput)
            .toList();
        expect(
          hookEntries.where(
            (entry) => entry.metadata?['hook_source'] == 'resume',
          ),
          isNotEmpty,
        );
        expect(
          hookEntries.where(
            (entry) => entry.metadata?['hook_source'] == 'startup',
          ),
          isEmpty,
        );
      } finally {
        await restartedResponses?.dispose();
        restarted?.dispose();
        await responses.dispose();
        await harness.dispose();
      }
    },
  );

  test(
    'edit and resend of the first message after restart uses resume source',
    () async {
      final adapter = _CapturingAdapter('EDIT_ANSWER');
      final harness = await TurnTraceTestHarness.create(
        adapter: adapter,
        mcpServerCount: 0,
        mcpDelay: Duration.zero,
        initialMessages: const [],
      );
      final responses = _ResponseRecorder(harness.orchestrator);
      SessionRunOrchestrator? restarted;
      _ResponseRecorder? restartedResponses;
      try {
        final store = SanadSettingsStore(
          homeDirectoryPath: harness.tempDir.path,
        );
        await store.saveWorkspaceSettingsDocument(harness.workspaceDir.path, {
          'hooks': {
            'SessionStart': [
              {
                'matcher': 'startup',
                'hooks': [
                  {'type': 'command', 'command': 'startup-edit'},
                ],
              },
              {
                'matcher': 'resume',
                'hooks': [
                  {'type': 'command', 'command': 'resume-edit'},
                ],
              },
            ],
          },
        });
        final startupRunner = _ScriptedHookRunner();
        getIt.registerSingleton<SessionStartHookService>(
          SessionStartHookService(
            settingsStore: store,
            commandRunner: startupRunner,
            workspacePathFor: (_) => harness.workspaceDir.path,
            userHomeDirectory: harness.workspaceDir.path,
          ),
        );
        final first = harness.orchestrator.handleEvent(
          harness.buildEvent(
            requestId: 'req-edit-origin',
            message: 'first message before edit',
          ),
        );
        await _waitFor(
          () => adapter.calls == 1,
          reason: 'first send before edit',
        );
        await first.timeout(const Duration(seconds: 5));
        expect(startupRunner.commands, equals(['startup-edit']));

        getIt.unregister<SessionStartHookService>();
        final resumeRunner = _ScriptedHookRunner();
        getIt.registerSingleton<SessionStartHookService>(
          SessionStartHookService(
            settingsStore: store,
            commandRunner: resumeRunner,
            workspacePathFor: (_) => harness.workspaceDir.path,
            userHomeDirectory: harness.workspaceDir.path,
          ),
        );
        restarted = SessionRunOrchestrator();
        restartedResponses = _ResponseRecorder(restarted);
        await restarted.restorePersistedState();

        final replay = TurnReplayService(
          sessionManager: harness.sessions,
          persistedState: harness.runtime,
        );
        final inspection = replay.inspect(
          sessionId: harness.sessionId,
          targetRequestId: 'req-edit-origin',
        );
        expect(inspection.canReplay, isTrue);
        final replacement = replay.admitReplacement(
          inspection: inspection,
          replacementRequestId: 'req-edit-replacement',
          replacementText: 'edited first message',
          action: 'edit',
        );
        expect(replacement, isNotNull);

        final edited = restarted.handleEvent(
          harness.buildEvent(
            requestId: 'req-edit-replacement',
            message: 'edited first message',
            turnMetadata: const {'turn_replay_action': 'edit'},
          ),
        );
        await _waitFor(() => adapter.calls == 2, reason: 'edited resend');
        await edited.timeout(const Duration(seconds: 5));

        expect(resumeRunner.commands, equals(['resume-edit']));
        expect(_roots(harness, 'req-edit-replacement'), hasLength(1));
        expect(_roots(harness, 'req-edit-origin'), isEmpty);
        final hookEntries = harness.sessions
            .getMessages(harness.sessionId)
            .where(MessageHistoryIdentity.isHookOutput)
            .toList();
        expect(hookEntries, hasLength(1));
        expect(hookEntries.single.content, equals('resume-edit-output'));
        expect(hookEntries.single.metadata?['hook_source'], equals('resume'));
      } finally {
        await restartedResponses?.dispose();
        restarted?.dispose();
        await responses.dispose();
        await harness.dispose();
      }
    },
  );

  test(
    'requestless Send stores effective request id and restart keeps one root and answer',
    () async {
      final adapter = _CapturingAdapter('REQUESTLESS_ANSWER');
      final metadataEntered = Completer<void>();
      final metadataRelease = Completer<void>();
      final harness = await TurnTraceTestHarness.create(
        adapter: adapter,
        mcpServerCount: 0,
        mcpDelay: Duration.zero,
        initialMessages: const [],
      );
      final responses = _ResponseRecorder(harness.orchestrator);
      SessionRunOrchestrator? restarted;
      _ResponseRecorder? restartedResponses;
      try {
        getIt.registerSingleton<LocalRuntimeOrchestrator>(
          _GateRuntimeOrchestrator(
            harness.workspace,
            getIt<LocalRuntimeCatalog>(),
            entered: metadataEntered,
            release: metadataRelease,
          ),
        );
        final requestless = GatewayEvent(
          sessionId: harness.sessionId,
          platformId: 'legacy',
          message: Message(
            role: MessageRole.user,
            content: 'requestless message',
          ),
          turnRequest: AgentTurnRequest(
            sessionId: harness.sessionId,
            message: 'requestless message',
            workspaceId: harness.workspaceId,
            providerInstanceId: 'inst-trace',
            model: 'trace-model',
          ),
        );
        unawaited(harness.orchestrator.handleEvent(requestless));
        await metadataEntered.future.timeout(const Duration(seconds: 5));
        final roots = _allRoots(harness);
        expect(roots, hasLength(1));
        final effectiveRequestId =
            roots.single.metadata?['request_id'] as String?;
        expect(effectiveRequestId, isNotNull);
        expect(effectiveRequestId, isNotEmpty);
        final active = harness.runtime.findActiveWorkItem(harness.sessionId);
        expect(active, isNotNull);
        expect(active!.requestId, equals(effectiveRequestId));
        expect(adapter.calls, 0);

        restarted = SessionRunOrchestrator();
        restartedResponses = _ResponseRecorder(restarted);
        await restarted.restorePersistedState();
        await _waitFor(
          () => adapter.calls == 1,
          reason: 'recovered requestless send',
        );
        await _waitFor(
          () => harness.runtime.findActiveWorkItem(harness.sessionId) == null,
          reason: 'recovered requestless work item terminal',
        );
        expect(_allRoots(harness), hasLength(1));
        expect(
          harness.sessions
              .getMessages(harness.sessionId)
              .where((message) => message.role == MessageRole.assistant),
          hasLength(1),
        );
        expect(responses.userEchoes(effectiveRequestId!), 1);
        expect(restartedResponses.userEchoes(effectiveRequestId), 0);
      } finally {
        await restartedResponses?.dispose();
        restarted?.dispose();
        await responses.dispose();
        await harness.dispose();
      }
    },
  );

  test(
    'delete conversation during slow preparation stops before the model request',
    () async {
      final adapter = _CapturingAdapter('DELETED_ANSWER');
      final mcpEntered = Completer<void>();
      final mcpRelease = Completer<void>();
      final harness = await TurnTraceTestHarness.create(
        adapter: adapter,
        mcpServerCount: 1,
        mcpDelay: Duration.zero,
        mcpGate: () async {
          if (!mcpEntered.isCompleted) mcpEntered.complete();
          await mcpRelease.future;
        },
      );
      final responses = _ResponseRecorder(harness.orchestrator);
      try {
        unawaited(
          harness.orchestrator.handleEvent(
            harness.buildEvent(
              requestId: 'req-delete-prep',
              message: 'delete during preparation',
            ),
          ),
        );
        await mcpEntered.future.timeout(const Duration(seconds: 5));
        expect(_roots(harness, 'req-delete-prep'), hasLength(1));
        expect(responses.userEchoes('req-delete-prep'), 1);
        expect(adapter.calls, 0);

        if (!getIt.isRegistered<AuthManager>()) {
          getIt.registerSingleton<AuthManager>(AuthManager());
        }
        final bridge = SanadProtocolBridge();
        final deleted = <Map<String, dynamic>>[];
        await bridge.handleProtocolEvent(
          CanonicalEvent(
            type: CanonicalEventTypes.deleteSession,
            sessionId: harness.sessionId,
            payload: const {'request_id': 'delete-during-prep'},
          ),
          (envelope) async => deleted.add(envelope),
        );
        expect(
          deleted.single['event'],
          equals(CanonicalEventTypes.sessionDeleted),
        );
        expect(harness.sessions.getSessionRecord(harness.sessionId), isNull);

        mcpRelease.complete();
        await _waitFor(
          () => !harness.orchestrator.isSessionBusy(harness.sessionId),
          reason: 'deleted session turn settles',
        );
        await Future<void>.delayed(Duration.zero);
        expect(adapter.calls, 0);
        expect(
          responses.items.where(
            (response) => response.message.role == MessageRole.assistant,
          ),
          isEmpty,
        );
      } finally {
        if (!mcpRelease.isCompleted) mcpRelease.complete();
        try {
          await _waitFor(
            () => !harness.orchestrator.isSessionBusy(harness.sessionId),
            reason: 'cleanup turn settle',
            attempts: 100,
          );
        } catch (_) {}
        await responses.dispose();
        await harness.dispose();
      }
    },
  );
}
