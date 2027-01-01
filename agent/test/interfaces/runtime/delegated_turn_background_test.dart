/// Task 805: no tool moves to the background inside a delegated turn
/// (`sanad run` or `delegate_task`), while ordinary turns keep the full
/// feature.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:sanad_agent/capabilities/models/local_tool_spec.dart';
import 'package:sanad_agent/capabilities/permissions/command_authority.dart';
import 'package:sanad_agent/capabilities/registry/tools_registry.dart';
import 'package:sanad_agent/capabilities/runtime/local_runtime_catalog.dart';
import 'package:sanad_agent/capabilities/tools/background_call_arguments.dart';
import 'package:sanad_agent/capabilities/tools/base_tool.dart';
import 'package:sanad_agent/capabilities/tools/delegate_task_tool.dart';
import 'package:sanad_agent/capabilities/tools/runtime/spec_backed_tool.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/models/tool_call.dart';
import 'package:sanad_agent/core/models/tool_execution_result.dart';
import 'package:sanad_agent/core/provider_runtime/route_capability_resolver.dart';
import 'package:sanad_agent/engine/agent_runner.dart';
import 'package:sanad_agent/engine/runtime/continuation_checkpoint_coordinator.dart';
import 'package:sanad_agent/engine/runtime/run_cancellation_scope.dart';
import 'package:sanad_agent/engine/runtime/tool_background_registry.dart';
import 'package:sanad_agent/engine/runtime/tool_execution_coordinator.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';
import 'package:sanad_agent/interfaces/notifications/session_notification_switch.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/translators/canonical_to_agent.dart';
import 'package:sanad_agent/interfaces/runtime/local_runtime_orchestrator.dart';
import 'package:sanad_agent/interfaces/runtime/local_workspace_runtime_service.dart';
import 'package:sanad_agent/interfaces/runtime/session_queue_coordinator.dart';
import 'package:sanad_agent/interfaces/runtime/session_recovery_restorer.dart';
import 'package:sanad_agent/interfaces/runtime/session_run_orchestrator.dart';
import 'package:sanad_agent/plugins/plugin_manager.dart';
import 'package:test/fake.dart';
import 'package:test/test.dart';

import '../../support/isolated_sanad_test_home.dart';

class _SlowCapableTool extends SpecBackedTool {
  _SlowCapableTool(this.toolName, {required this.run});

  final String toolName;
  final Future<ToolExecutionResult> Function(ToolContext context) run;
  Map<String, dynamic>? lastArguments;

  @override
  bool get backgroundCapable => true;

  @override
  bool get restartReplaySafe => true;

  @override
  LocalToolSpec get toolSpec => LocalToolSpec(
    name: toolName,
    displayName: toolName,
    description: 'Slow background-capable test tool.',
    inputSchema: const {
      'type': 'object',
      'properties': {
        'cmd': {'type': 'string'},
      },
      'required': ['cmd'],
      'additionalProperties': false,
    },
    source: const {'type': 'builtin_local', 'id': 'sanad-agent.system'},
    category: 'core',
    workspaceRequired: false,
    approval: const {'mode': 'default', 'sensitive': false},
    execution: const {'target': 'local_runtime'},
    serverName: 'system',
  );

  @override
  Future<ToolExecutionResult> executeResult(
    Map<String, dynamic> args, {
    ToolContext? context,
  }) {
    lastArguments = args;
    return run(context!);
  }

  @override
  Future<String> execute(
    Map<String, dynamic> args, {
    ToolContext? context,
  }) async => (await executeResult(args, context: context)).displayText;
}

class _Callbacks implements ToolExecutionCallbacks {
  final Map<String, String> results = {};

  @override
  Future<void> addToolMessage(
    ToolCall toolCall,
    String result, {
    required bool isError,
    DateTime? startedAt,
    DateTime? terminalAt,
    int? runtimeMs,
  }) async {
    results[toolCall.id] = result;
  }

  @override
  void applyPendingSteerToToolResults(int numToolCalls) {}

  @override
  int currentHistoryLength() => results.length;

  @override
  RouteImageSupport currentImageSupport() => RouteImageSupport.unknown;

  @override
  bool isToolMessagePresent(String toolCallId) =>
      results.containsKey(toolCallId);

  @override
  void saveHistory() {}
}

class _CaptureSubRunner extends Fake implements AgentRunner {
  _CaptureSubRunner(this.sessionId, this.onSend);

  @override
  bool isSubAgentRunner = false;
  @override
  final String sessionId;
  @override
  final ToolsRegistry registry = ToolsRegistry();
  final List<String> systemMessages = [];
  final Future<void> Function(_CaptureSubRunner runner) onSend;
  RunCancellationScope? attachedScope;
  bool sawAttachedScope = false;
  RunCancellationState? scopeStateAfterSend;

  @override
  void addSystemMessage(String content) => systemMessages.add(content);

  @override
  void attachCancellationScope(RunCancellationScope scope) {
    attachedScope = scope;
  }

  @override
  void detachCancellationScope(RunCancellationScope scope) {
    if (identical(attachedScope, scope)) attachedScope = null;
  }

  @override
  RunCancellationScope? get cancellationScope => attachedScope;

  @override
  Future<Message> sendMessage(
    String? userContent, {
    String? requestId,
    String? runtimeSystemPrompt,
    String? providerId,
    String? model,
    String? thinkingMode,
    DateTime? receivedAt,
  }) async {
    final scope = attachedScope;
    sawAttachedScope = scope != null;
    await onSend(this);
    scopeStateAfterSend = scope?.state;
    return Message(role: MessageRole.assistant, content: 'sub done: $userContent');
  }
}

void main() {
  useIsolatedSanadTestHome();

  const sessionId = 'session-805';
  const workItemId = 'work-805';

  late Directory workspaceDir;
  late AgentStateDatabase state;
  late PersistedRuntimeStateRepository persisted;
  late ToolBackgroundRegistry background;
  late LocalRuntimeCatalog catalog;

  setUp(() async {
    workspaceDir = await Directory.systemTemp.createTemp('sanad-805-ws-');
    await getIt.reset();
    state = AgentStateDatabase();
    persisted = PersistedRuntimeStateRepository.fromState(state);
    background = ToolBackgroundRegistry(
      repository: persisted.backgroundTasks,
      moveAfter: const Duration(milliseconds: 30),
    );
    getIt.registerSingleton<PersistedRuntimeStateRepository>(persisted);
    getIt.registerSingleton<ToolBackgroundRegistry>(background);

    state.db.execute('''
      INSERT INTO sessions (session_id, model, created_at, updated_at)
      VALUES ('$sessionId', 'gpt-4o', '2026-12-24', '2026-12-24')
    ''');
    persisted.executionState.enqueueWorkItem(
      workItemId: workItemId,
      sessionId: sessionId,
      state: SessionWorkState.running,
    );

    catalog = LocalRuntimeCatalog(
      workspaceRuntimeService: LocalWorkspaceRuntimeService(
        sanadHomePath: workspaceDir.path,
        currentWorkingDirectory: workspaceDir.path,
      ),
    );
  });

  tearDown(() async {
    SessionManager.resetForTesting();
    await getIt.reset();
    state.dispose();
    if (workspaceDir.existsSync()) {
      workspaceDir.deleteSync(recursive: true);
    }
  });

  AgentTurnRequest turnRequest({
    bool runCommand = false,
    String requestId = 'req-805',
  }) => AgentTurnRequest(
    sessionId: sessionId,
    message: 'do work',
    workspaceId: workspaceDir.path,
    requestId: requestId,
    metadata: CommandAuthority.stampTurnMetadata({
      'execution_root': workspaceDir.path,
      if (runCommand) runCommandTurnMetadataKey: true,
    }, CommandAuthority.owner),
  );

  ToolExecutionCoordinator coordinatorFor(ToolsRegistry registry) =>
      ToolExecutionCoordinator(
        sessionId: sessionId,
        registry: registry,
        sessionManager: SessionManager(),
        pluginManager: PluginManager(),
        checkpointCoordinator: ContinuationCheckpointCoordinator(
          sessionId: sessionId,
        ),
      );

  RunCancellationScope runScope() => RunCancellationScope(
    sessionId: sessionId,
    runId: 'run-805',
    workItemId: workItemId,
    generation: 1,
  );

  test(
    'a delegated turn keeps a slow call in the foreground past the move limit',
    () async {
      final registry = ToolsRegistry();
      final tools = await catalog.buildTools(
        registry: registry,
        request: turnRequest(runCommand: true),
      );
      registry.registerTools(tools);

      final gate = Completer<ToolExecutionResult>();
      var returned = false;
      final slowTool = _SlowCapableTool(
        'slow_delegated',
        run: (_) => gate.future,
      );
      registry.registerTool(slowTool);
      final callbacks = _Callbacks();

      final execution = coordinatorFor(registry)
          .executeToolCalls(
            [
              ToolCall(
                id: 'call-slow-delegated',
                name: 'slow_delegated',
                arguments: const {'cmd': 'work'},
              ),
            ],
            parallel: false,
            callbacks: callbacks,
            ctx: (currentTurnStartIndex: 0, currentModelStepId: 'step-1'),
            cancellationScope: runScope(),
          )
          .then((_) => returned = true);

      // Wait past the 30 ms move limit: the delegated turn must not move it,
      // and a move request is refused too.
      await Future<void>.delayed(const Duration(milliseconds: 90));
      expect(background.requestMove(sessionId, 'call-slow-delegated'), isFalse);
      expect(returned, isFalse);
      expect(persisted.backgroundTasks.findTasksForSession(sessionId), isEmpty);

      gate.complete(ToolExecutionResult.text('finished foreground'));
      await execution;

      expect(callbacks.results['call-slow-delegated'], 'finished foreground');
      expect(persisted.backgroundTasks.findTasksForSession(sessionId), isEmpty);
    },
  );

  test(
    'a delegated turn ignores background args with notes and keeps timeout_ms',
    () async {
      final registry = ToolsRegistry();
      final tools = await catalog.buildTools(
        registry: registry,
        request: turnRequest(runCommand: true),
      );
      registry.registerTools(tools);

      final gate = Completer<ToolExecutionResult>();
      final tool = _SlowCapableTool('slow_args', run: (_) => gate.future);
      registry.registerTool(tool);
      final callbacks = _Callbacks();

      final execution = coordinatorFor(registry).executeToolCalls(
        [
          ToolCall(
            id: 'call-bg-true',
            name: 'slow_args',
            arguments: const {
              'cmd': 'work',
              'background': true,
              'background_after_ms': 1000,
            },
          ),
        ],
        parallel: false,
        callbacks: callbacks,
        ctx: (currentTurnStartIndex: 0, currentModelStepId: 'step-1'),
        cancellationScope: runScope(),
      );

      await Future<void>.delayed(const Duration(milliseconds: 70));
      expect(tool.lastArguments, {'cmd': 'work'});
      expect(persisted.backgroundTasks.findTasksForSession(sessionId), isEmpty);

      gate.complete(ToolExecutionResult.text('real result'));
      await execution;

      final result = callbacks.results['call-bg-true']!;
      expect(result, contains('background is not available in this turn; ignored.'));
      expect(
        result,
        contains('background_after_ms is not available in this turn; ignored.'),
      );
      expect(result, endsWith('real result'));

      // timeout_ms still cancels a slow call inside the delegated turn.
      final timeoutGate = Completer<ToolExecutionResult>();
      final timeoutTool = _SlowCapableTool(
        'slow_timeout',
        run: (context) {
          context.cancellationScope!.register('process', () async {
            if (!timeoutGate.isCompleted) {
              timeoutGate.complete(
                ToolExecutionResult.text(
                  'Command timed out.',
                  isError: true,
                  errorCode: ToolResultErrorCode.timedOut,
                ),
              );
            }
          });
          return timeoutGate.future;
        },
      );
      registry.registerTool(timeoutTool);
      final timeoutCallbacks = _Callbacks();
      final timeoutEvents = <Map<String, dynamic>>[];

      await coordinatorFor(registry)
          .executeToolCalls(
            [
              ToolCall(
                id: 'call-timeout-delegated',
                name: 'slow_timeout',
                arguments: const {'cmd': 'hang', 'timeout_ms': 60},
              ),
            ],
            parallel: false,
            callbacks: timeoutCallbacks,
            ctx: (currentTurnStartIndex: 0, currentModelStepId: 'step-2'),
            cancellationScope: runScope(),
            onToolEvent:
                ({
                  required String toolName,
                  String? input,
                  String? output,
                  dynamic media,
                  required bool isError,
                  required bool isStart,
                  String? toolRunId,
                  DateTime? startedAt,
                  DateTime? terminalAt,
                  int? runtimeMs,
                  String? errorCode,
                  Map<String, dynamic>? background,
                  bool? backgroundMove,
                  String? displayError,
                  bool? executionStarted,
                }) async {
                  timeoutEvents.add({
                    'is_start': isStart,
                    'error_code': errorCode,
                    'background': background,
                    'background_move': backgroundMove,
                  });
                },
          )
          .timeout(const Duration(seconds: 1));

      final doneEvent = timeoutEvents.singleWhere(
        (event) => event['is_start'] == false,
      );
      expect(doneEvent['error_code'], 'timed_out');
      expect(doneEvent['background'], isNull);
      final startEvent = timeoutEvents.singleWhere(
        (event) => event['is_start'] == true,
      );
      expect(startEvent['background_move'], isFalse);
      expect(persisted.backgroundTasks.findTasksForSession(sessionId), isEmpty);
    },
  );

  test(
    'schemas differ between delegated and ordinary turns on the same session',
    () async {
      final registry = ToolsRegistry();

      // Delegated turn omits background, background_after_ms, suffix, and
      // background_task while keeping timeout_ms.
      final delegatedTools = await catalog.buildTools(
        registry: registry,
        request: turnRequest(runCommand: true, requestId: 'req-delegated'),
      );
      registry.registerTools(delegatedTools);
      final delegatedNames = registry.payloadSpecs.map((s) => s.name).toSet();
      expect(delegatedNames, isNot(contains('background_task')));
      expect(
        registry.payloadSchemas.map((s) => s.name),
        isNot(contains('background_task')),
      );
      expect(registry.getSpec('background_task'), isNull);
      for (final name in ['shell_execute', 'system_ask_user', 'system_secrets']) {
        final spec = registry.payloadSchemas.singleWhere((s) => s.name == name);
        final properties =
            spec.parameters['properties'] as Map<String, dynamic>;
        expect(properties.keys, isNot(contains('background')), reason: name);
        expect(
          properties.keys,
          isNot(contains('background_after_ms')),
          reason: name,
        );
        expect(properties.keys, contains('timeout_ms'), reason: name);
        expect(
          spec.description,
          isNot(
            contains(BackgroundCallArguments.commandWording.descriptionSuffix),
          ),
          reason: name,
        );
      }

      // The marker belongs to the turn, not the conversation: a later owner
      // turn in the same session has the full feature.
      final sessionMetadata = await LocalRuntimeOrchestrator(
        LocalWorkspaceRuntimeService(
          sanadHomePath: workspaceDir.path,
          currentWorkingDirectory: workspaceDir.path,
        ),
        catalog,
      ).buildSessionMetadata(turnRequest(runCommand: true));
      expect(sessionMetadata.containsKey(runCommandTurnMetadataKey), isFalse);

      final ownerTools = await catalog.buildTools(
        registry: registry,
        request: turnRequest(runCommand: false, requestId: 'req-owner'),
      );
      registry.registerTools(ownerTools);
      expect(
        registry.payloadSchemas.map((s) => s.name),
        contains('background_task'),
      );
      for (final name in ['shell_execute', 'system_ask_user', 'system_secrets']) {
        final spec = registry.payloadSchemas.singleWhere((s) => s.name == name);
        final properties =
            spec.parameters['properties'] as Map<String, dynamic>;
        expect(properties.keys, contains('background'), reason: name);
        expect(properties.keys, contains('background_after_ms'), reason: name);
        expect(properties.keys, contains('timeout_ms'), reason: name);
        expect(
          spec.description,
          name == 'shell_execute'
              ? contains(
                  BackgroundCallArguments.commandWording.descriptionSuffix,
                )
              : isNot(
                  contains(
                    BackgroundCallArguments.commandWording.descriptionSuffix,
                  ),
                ),
          reason: name,
        );
      }

      // The schema projection is the same ordered tool list, and every tool
      // that does not opt into background keeps byte-identical JSON to the
      // raw tool schema. Only a background-capable tool adds the shared
      // wrapper's three keys and its description sentence.
      expect(
        registry.payloadSchemas.map((schema) => schema.name).toList(),
        registry.payloadTools.map((tool) => tool.schema.name).toList(),
      );
      for (final tool in registry.payloadTools) {
        final name = tool.schema.name;
        final projected = registry.payloadSchemas.singleWhere(
          (schema) => schema.name == name,
        );
        if (!tool.backgroundCapable) {
          expect(
            jsonEncode(projected.toJson()),
            jsonEncode(tool.schema.toJson()),
            reason: name,
          );
          continue;
        }
        final raw = tool.schema.parameters;
        final rawProperties =
            Map<String, dynamic>.from(raw['properties'] as Map);
        final properties =
            Map<String, dynamic>.from(projected.parameters['properties'] as Map);
        for (final entry in rawProperties.entries) {
          expect(properties[entry.key], entry.value, reason: '$name.${entry.key}');
        }
        expect(
          properties.keys.skip(rawProperties.length),
          [
            BackgroundCallArguments.background,
            BackgroundCallArguments.backgroundAfterMs,
            BackgroundCallArguments.timeoutMs,
          ],
          reason: name,
        );
        final suffix = tool.backgroundWording.descriptionSuffix;
        expect(
          projected.description,
          suffix.isEmpty
              ? tool.schema.description
              : '${tool.schema.description} $suffix',
          reason: name,
        );
      }

      // A delegated turn that continues the conversation after an owner turn
      // drops the full projection again on the same runner registry.
      final nextDelegatedTools = await catalog.buildTools(
        registry: registry,
        request: turnRequest(runCommand: true, requestId: 'req-delegated-2'),
      );
      registry.registerTools(nextDelegatedTools);
      expect(registry.backgroundToolsAllowed, isFalse);
      expect(registry.getSpec('background_task'), isNull);
      final decoratedShell = registry.payloadSchemas.singleWhere(
        (schema) => schema.name == 'shell_execute',
      );
      final decoratedProperties =
          decoratedShell.parameters['properties'] as Map<String, dynamic>;
      expect(decoratedProperties.keys, isNot(contains('background')));
      expect(decoratedProperties.keys, contains('timeout_ms'));
    },
  );

  test('an ordinary conversation turn still moves past the move limit', () async {
    final registry = ToolsRegistry();
    final tools = await catalog.buildTools(
      registry: registry,
      request: turnRequest(runCommand: false),
    );
    registry.registerTools(tools);

    final gate = Completer<ToolExecutionResult>();
    registry.registerTool(
      _SlowCapableTool('slow_ordinary', run: (_) => gate.future),
    );
    final callbacks = _Callbacks();

    await coordinatorFor(registry)
        .executeToolCalls(
          [
            ToolCall(
              id: 'call-slow-ordinary',
              name: 'slow_ordinary',
              arguments: const {'cmd': 'work'},
            ),
          ],
          parallel: false,
          callbacks: callbacks,
          ctx: (currentTurnStartIndex: 0, currentModelStepId: 'step-1'),
          cancellationScope: runScope(),
        )
        .timeout(const Duration(seconds: 1));

    expect(
      callbacks.results['call-slow-ordinary'],
      contains('Still running in the background as task '),
    );
    final record = persisted.backgroundTasks
        .findTasksForSession(sessionId)
        .single;
    gate.complete(ToolExecutionResult.text('done later'));
    await background.task(record.taskId)!.settled.future;
  });

  test('queued and restarted delegated turns preserve the run_command marker', () async {
    const queueSessionId = 'session-805-queue';
    state.db.execute('''
      INSERT INTO sessions (session_id, model, created_at, updated_at)
      VALUES ('$queueSessionId', 'gpt-4o', '2026-12-24', '2026-12-24')
    ''');
    final event = CanonicalToAgent.translate({
      'command': 'think',
      'payload': {
        'session_id': queueSessionId,
        'message': 'queued delegated run',
        'request_id': 'req-queued-805',
        'session_metadata': {
          runCommandTurnMetadataKey: true,
        },
      },
    }, 'local')!;

    final queue = SessionQueueCoordinator(
      getPersistedState: () => persisted,
      defaultModelForProvider: (_) => null,
    );
    queue.enqueue(
      queueSessionId,
      event,
      event.turnRequest!,
      SessionWorkState.queued,
    );
    final ordinaryEvent = CanonicalToAgent.translate({
      'command': 'think',
      'payload': {
        'session_id': queueSessionId,
        'message': 'ordinary queued message',
        'request_id': 'req-queued-ordinary',
      },
    }, 'local')!;
    queue.enqueue(
      queueSessionId,
      ordinaryEvent,
      ordinaryEvent.turnRequest!,
      SessionWorkState.queued,
    );

    // Before restart, the in-memory queue keeps the marker per turn.
    final liveFirst = queue.claimNext(queueSessionId)!;
    expect(liveFirst.request.requestId, 'req-queued-805');
    expect(liveFirst.request.metadata[runCommandTurnMetadataKey], isTrue);
    persisted.transitionWorkItemState(
      workItemId: liveFirst.workItemId!,
      fromState: SessionWorkState.running,
      toState: SessionWorkState.completed,
    );
    final liveSecond = queue.claimNext(queueSessionId)!;
    expect(liveSecond.request.requestId, 'req-queued-ordinary');
    expect(liveSecond.request.metadata[runCommandTurnMetadataKey], isNot(true));

    // Re-seed durable queued rows as they exist across a daemon restart.
    state.db.execute('''
      UPDATE session_work_items
      SET state = 'queued'
      WHERE session_id = '$queueSessionId'
    ''');

    final restoredSuspended = <String, SuspendedRun>{};
    final restoredQueue = SessionQueueCoordinator(
      getPersistedState: () => persisted,
      defaultModelForProvider: (_) => null,
    );
    await SessionRecoveryRestorer(
      getPersistedState: () => persisted,
      queueCoordinator: restoredQueue,
      canDrainQueue: (_) => false,
      suspendedEvents: restoredSuspended,
      busySessions: <String>{},
      listAwaitingSuspensions: () async => const [],
      runTurnCallback:
          ({
            required event,
            required turnRequest,
            required agentRunner,
            required isResume,
          }) async {},
      resumeSuspendedCallback: (_) async {},
    ).restorePersistedState();

    // Claiming both restored queued items must keep run_command only on the
    // delegated one.
    final first = restoredQueue.claimNext(queueSessionId)!;
    expect(first.request.requestId, 'req-queued-805');
    expect(first.request.metadata[runCommandTurnMetadataKey], isTrue);
    persisted.transitionWorkItemState(
      workItemId: first.workItemId!,
      fromState: SessionWorkState.running,
      toState: SessionWorkState.completed,
    );

    final second = restoredQueue.claimNext(queueSessionId)!;
    expect(second.request.requestId, 'req-queued-ordinary');
    expect(second.request.metadata[runCommandTurnMetadataKey], isNot(true));

    // Building tools for both restored turns on one runner registry keeps the
    // marker per turn: the restored delegated turn hides background tools,
    // and the following ordinary turn gets the full feature.
    final restoredRegistry = ToolsRegistry();
    final restoredDelegatedTools = await catalog.buildTools(
      registry: restoredRegistry,
      request: first.request,
    );
    restoredRegistry.registerTools(restoredDelegatedTools);
    expect(restoredRegistry.backgroundToolsAllowed, isFalse);
    expect(restoredRegistry.getSpec('background_task'), isNull);
    final restoredOrdinaryTools = await catalog.buildTools(
      registry: restoredRegistry,
      request: second.request,
    );
    restoredRegistry.registerTools(restoredOrdinaryTools);
    expect(restoredRegistry.backgroundToolsAllowed, isTrue);
    expect(restoredRegistry.getSpec('background_task'), isNotNull);
  });

  test(
    'ordinary turn schemas expose background, background_after_ms and timeout_ms',
    () async {
      final registry = ToolsRegistry();
      final tools = await catalog.buildTools(
        registry: registry,
        request: turnRequest(runCommand: false, requestId: 'req-ordinary-schema'),
      );
      registry.registerTools(tools);

      for (final name in [
        'shell_execute',
        'system_ask_user',
        'system_secrets',
      ]) {
        final schema = registry.payloadSchemas.singleWhere(
          (candidate) => candidate.name == name,
        );
        final properties =
            schema.parameters['properties'] as Map<String, dynamic>;
        expect(
          properties.keys,
          contains(BackgroundCallArguments.background),
          reason: '$name is missing background on an ordinary turn',
        );
        expect(
          properties.keys,
          contains(BackgroundCallArguments.backgroundAfterMs),
          reason: '$name is missing background_after_ms on an ordinary turn',
        );
        expect(
          properties.keys,
          contains(BackgroundCallArguments.timeoutMs),
          reason: '$name is missing timeout_ms on an ordinary turn',
        );
      }
    },
  );

  test(
    'delegate_task sub-runner runs its production sub-turn with an attached run scope',
    () async {
      late _CaptureSubRunner captured;
      late _Callbacks callbacks;
      final timeoutEvents = <Map<String, dynamic>>[];
      getIt.registerFactoryParam<AgentRunner, String?, void>((session, _) {
        captured = _CaptureSubRunner(sessionId, (runner) async {
          final registry = runner.registry;
          expect(registry.backgroundToolsAllowed, isFalse);
          final tool = _SlowCapableTool(
            'sub_args',
            run: (_) async {
              await Future<void>.delayed(const Duration(milliseconds: 70));
              return ToolExecutionResult.text('sub foreground result');
            },
          );
          registry.registerTool(tool);
          final properties = registry
              .getSpec('sub_args')!
              .inputSchema['properties'] as Map<String, dynamic>;
          expect(properties.keys, isNot(contains('background')));
          expect(properties.keys, isNot(contains('background_after_ms')));
          expect(properties.keys, contains('timeout_ms'));

          final coordinator = coordinatorFor(registry);
          await coordinator.executeToolCalls(
            [
              ToolCall(
                id: 'call-sub-args',
                name: 'sub_args',
                arguments: const {
                  'cmd': 'work',
                  'background': true,
                  'background_after_ms': 1000,
                  'timeout_ms': 500,
                },
              ),
            ],
            parallel: false,
            callbacks: callbacks,
            ctx: (currentTurnStartIndex: 0, currentModelStepId: 'step-sub'),
            cancellationScope: runner.cancellationScope,
          );

          final timeoutGate = Completer<ToolExecutionResult>();
          final timeoutTool = _SlowCapableTool(
            'sub_timeout',
            run: (context) {
              context.cancellationScope!.register('process', () async {
                if (!timeoutGate.isCompleted) {
                  timeoutGate.complete(
                    ToolExecutionResult.text(
                      'Command timed out.',
                      isError: true,
                      errorCode: ToolResultErrorCode.timedOut,
                    ),
                  );
                }
              });
              return timeoutGate.future;
            },
          );
          registry.registerTool(timeoutTool);
          await coordinator
              .executeToolCalls(
                [
                  ToolCall(
                    id: 'call-sub-timeout',
                    name: 'sub_timeout',
                    arguments: const {'cmd': 'hang', 'timeout_ms': 50},
                  ),
                ],
                parallel: false,
                callbacks: _Callbacks(),
                ctx: (currentTurnStartIndex: 0, currentModelStepId: 'step-timeout'),
                cancellationScope: runner.cancellationScope,
                onToolEvent:
                    ({
                      required String toolName,
                      String? input,
                      String? output,
                      dynamic media,
                      required bool isError,
                      required bool isStart,
                      String? toolRunId,
                      DateTime? startedAt,
                      DateTime? terminalAt,
                      int? runtimeMs,
                      String? errorCode,
                      Map<String, dynamic>? background,
                      bool? backgroundMove,
                      String? displayError,
                      bool? executionStarted,
                    }) async {
                      timeoutEvents.add({
                        'is_start': isStart,
                        'error_code': errorCode,
                        'background': background,
                        'background_move': backgroundMove,
                      });
                    },
              )
              .timeout(const Duration(seconds: 2));
        });
        return captured;
      });

      callbacks = _Callbacks();
      final result = await DelegateTaskTool().executeResult({
        'task': 'check background policy',
        'role': 'Worker',
      });

      expect(result.isError, isFalse);
      expect(captured.sawAttachedScope, isTrue);
      expect(captured.attachedScope, isNull);
      expect(captured.registry.backgroundToolsAllowed, isFalse);
      final argsResult = callbacks.results['call-sub-args']!;
      expect(
        argsResult,
        contains('background is not available in this turn; ignored.'),
      );
      expect(
        argsResult,
        contains('background_after_ms is not available in this turn; ignored.'),
      );
      expect(argsResult, endsWith('sub foreground result'));
      final doneEvent = timeoutEvents.singleWhere(
        (event) => event['is_start'] == false,
      );
      expect(doneEvent['error_code'], 'timed_out');
      expect(doneEvent['background'], isNull);
      final startEvent = timeoutEvents.singleWhere(
        (event) => event['is_start'] == true,
      );
      expect(startEvent['background_move'], isFalse);
      expect(persisted.backgroundTasks.findTasksForSession(sessionId), isEmpty);
    },
  );
}
