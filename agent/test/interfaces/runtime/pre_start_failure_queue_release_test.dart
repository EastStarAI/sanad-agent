/// Task 125 (G2 defect 1): a turn that fails before the engine's typed
/// recovery must never hold the session queue.
///
/// Drives the real `SessionRunOrchestrator` admission path, the real
/// `SessionTurnExecutor`, `AgentRunner`, `LocalRuntimeOrchestrator`,
/// `RuntimeRecoveryService` and the SQLite-backed durable execution state. The
/// pre-start failure is a real one: the turn names an execution root whose
/// directory no longer exists, so runtime-context construction throws before
/// any provider call.
library;

import 'dart:async';
import 'dart:io';

import 'package:sanad_agent/capabilities/hooks/hook_settings.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_runtime_manager.dart';
import 'package:sanad_agent/capabilities/mcp/sanad_settings_store.dart';
import 'package:sanad_agent/capabilities/models/local_tool_spec.dart';
import 'package:sanad_agent/capabilities/permissions/command_authority.dart';
import 'package:sanad_agent/capabilities/permissions/permission_manager.dart';
import 'package:sanad_agent/capabilities/permissions/workspace_policy_store.dart';
import 'package:sanad_agent/capabilities/registry/tools_registry.dart';
import 'package:sanad_agent/capabilities/runtime/local_runtime_catalog.dart';
import 'package:sanad_agent/capabilities/runtime/runtime_context_builder.dart';
import 'package:sanad_agent/capabilities/runtime/workspace_path_resolver.dart';
import 'package:sanad_agent/capabilities/tools/base_tool.dart';
import 'package:sanad_agent/core/config.dart';
import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/agent_response.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/models/tool_call.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_protocol_constants.dart';
import 'package:sanad_agent/core/provider_runtime/provider_rate_limiter.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_notice.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_recovery_service.dart';
import 'package:sanad_agent/engine/adapters/llm_adapter.dart';
import 'package:sanad_agent/engine/adapters/llm_request_options.dart';
import 'package:sanad_agent/engine/agent_runner.dart';
import 'package:sanad_agent/engine/runtime/tool_background_registry.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/conversation_hooks_repository.dart';
import 'package:sanad_agent/evolution/db/message_history_identity.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/session_fork_commit_repository.dart';
import 'package:sanad_agent/evolution/db/session_message_repository.dart';
import 'package:sanad_agent/evolution/db/session_repository.dart';
import 'package:sanad_agent/evolution/models/suspended_checkpoint.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/capabilities.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/runtime/local_runtime_orchestrator.dart';
import 'package:sanad_agent/interfaces/runtime/local_workspace_runtime_service.dart';
import 'package:sanad_agent/interfaces/runtime/platform_runtime_bridge.dart';
import 'package:sanad_agent/interfaces/runtime/session_run_orchestrator.dart';
import 'package:sanad_agent/interfaces/runtime/session_turn_executor.dart';
import 'package:sanad_agent/interfaces/runtime/suspended_checkpoint_store.dart';
import 'package:sanad_agent/interfaces/runtime/suspended_resume_service.dart';
import 'package:test/test.dart';

class _RecordingAdapter implements LLMAdapter {
  int calls = 0;

  @override
  Future<AgentResponse> generateResponse(
    List<dynamic> history, {
    List<dynamic>? tools,
    String? modelOverride,
    LLMRequestOptions options = const LLMRequestOptions(),
  }) async {
    calls++;
    return AgentResponse(
      message: Message(role: MessageRole.assistant, content: 'ok'),
    );
  }

  @override
  Stream<AgentResponse> generateStream(
    List<dynamic> history, {
    List<dynamic>? tools,
    String? modelOverride,
    LLMRequestOptions options = const LLMRequestOptions(),
  }) async* {
    yield await generateResponse(history, options: options);
  }

  @override
  Future<int> getContextLimit([String? modelOverride]) async => 4096;

  @override
  Future<List<ModelOption>> getAvailableModels() async => const [];
}

class _NoopMcpRuntimeManager extends McpRuntimeManager {
  _NoopMcpRuntimeManager()
    : super(settingsStore: const SanadSettingsStore(homeDirectoryPath: '/tmp'));

  @override
  Future<List<LocalToolSpec>> listToolSpecs({String? workspacePath}) async =>
      const [];
}

class _DeleteAfterFirstValidatePathResolver extends WorkspacePathResolver {
  _DeleteAfterFirstValidatePathResolver(this.onFirstValidated);

  final void Function() onFirstValidated;
  bool _deleted = false;

  @override
  String? validateAndNormalizeExecutionRoot(String? rawExecutionRoot) {
    final result = super.validateAndNormalizeExecutionRoot(rawExecutionRoot);
    if (!_deleted) {
      _deleted = true;
      onFirstValidated();
    }
    return result;
  }
}

class _DeleteThenBuildToolsCatalog extends LocalRuntimeCatalog {
  _DeleteThenBuildToolsCatalog({
    required super.workspaceRuntimeService,
    required this.onBuildTools,
  });

  final void Function() onBuildTools;

  @override
  Future<List<BaseTool>> buildTools({
    required ToolsRegistry registry,
    required AgentTurnRequest request,
    List<String> pendingAttachmentIds = const [],
  }) {
    onBuildTools();
    return super.buildTools(
      registry: registry,
      request: request,
      pendingAttachmentIds: pendingAttachmentIds,
    );
  }
}

void main() {
  const providerId = 'inst-g2';
  const modelId = 'g2-model';

  late Directory tempDir;
  late String missingExecutionRoot;
  late AgentStateDatabase state;
  late PersistedRuntimeStateRepository runtime;
  late SessionManager sessions;
  late RuntimeRecoveryService recovery;
  late _RecordingAdapter adapter;
  late SessionRunOrchestrator orchestrator;
  late List<GatewayResponse> responses;
  late StreamSubscription<GatewayResponse> responseSub;

  setUp(() async {
    tempDir = Directory.systemTemp.createTempSync('g2_pre_start_');
    Directory('${tempDir.path}/memories').createSync(recursive: true);
    final gone = Directory('${tempDir.path}/deleted-root')..createSync();
    missingExecutionRoot = gone.path;
    gone.deleteSync();
    setSanadHomeOverride(tempDir.path);
    await getIt.reset();
    SessionManager.resetForTesting();
    getIt.allowReassignment = true;

    state = AgentStateDatabase.inMemory();
    getIt.registerSingleton<AgentStateDatabase>(state);
    runtime = PersistedRuntimeStateRepository.fromState(state);
    getIt.registerSingleton<PersistedRuntimeStateRepository>(runtime);
    final repo = ProviderInstanceRepository.fromDatabase(state.db);
    getIt.registerSingleton<ProviderInstanceRepository>(repo);
    repo.createInstance(
      ProviderInstance(
        id: providerId,
        templateId: kCustomProviderTemplateId,
        displayName: 'G2 provider',
        protocol: ProviderProtocol.openaiCompatible,
        authMethod: ProviderAuthMethod.apiKey,
        defaultModel: modelId,
        status: InstanceStatus.ready,
        createdAt: DateTime.now(),
        updatedAt: DateTime.now(),
      ),
    );
    sessions = SessionManager();
    getIt.registerSingleton<SessionManager>(sessions);
    getIt.registerSingleton<Config>(Config());
    recovery = RuntimeRecoveryService(repo, ProviderRateLimiter())
      ..attachPersistedState(runtime);
    getIt.registerSingleton<RuntimeRecoveryService>(recovery);

    final workspace = LocalWorkspaceRuntimeService(
      sanadHomePath: tempDir.path,
      currentWorkingDirectory: tempDir.path,
    );
    getIt.registerSingleton<LocalWorkspaceRuntimeService>(workspace);
    final catalog = LocalRuntimeCatalog(
      workspaceRuntimeService: workspace,
      mcpRuntimeManager: _NoopMcpRuntimeManager(),
    );
    getIt.registerSingleton<LocalRuntimeCatalog>(catalog);
    getIt.registerSingleton<LocalRuntimeOrchestrator>(
      LocalRuntimeOrchestrator(workspace, catalog),
    );

    adapter = _RecordingAdapter();
    getIt.registerFactoryParam<AgentRunner, String?, dynamic>(
      (sessionId, _) => AgentRunner(
        adapter,
        ToolsRegistry(),
        sessions,
        existingSessionId: sessionId,
      ),
    );
    orchestrator = SessionRunOrchestrator();
    getIt.registerSingleton<SessionRunOrchestrator>(orchestrator);
    responses = [];
    responseSub = orchestrator.responses.listen(responses.add);
  });

  tearDown(() async {
    await responseSub.cancel();
    await getIt.reset();
    SessionManager.resetForTesting();
    state.dispose();
    setSanadHomeOverride(null);
    if (tempDir.existsSync()) {
      try {
        tempDir.deleteSync(recursive: true);
      } catch (_) {}
    }
  });

  AgentTurnRequest request(
    String sessionId,
    String requestId, {
    String message = 'hi',
    String? executionRoot,
    Map<String, dynamic> extraMetadata = const {},
  }) => AgentTurnRequest(
    sessionId: sessionId,
    message: message,
    providerInstanceId: providerId,
    model: modelId,
    requestId: requestId,
    metadata: {'execution_root': ?executionRoot, ...extraMetadata},
  );

  GatewayEvent think(
    String sessionId,
    String requestId, {
    String message = 'hi',
    String? executionRoot,
    String platformId = 'client',
    Map<String, dynamic> extraMetadata = const {},
  }) => GatewayEvent(
    sessionId: sessionId,
    platformId: platformId,
    message: Message(role: MessageRole.user, content: message),
    runId: requestId,
    turnRequest: request(
      sessionId,
      requestId,
      message: message,
      executionRoot: executionRoot,
      extraMetadata: extraMetadata,
    ),
  );

  Future<void> createSession(String sessionId) => orchestrator.handleEvent(
    GatewayEvent(
      sessionId: sessionId,
      platformId: 'client',
      type: 'create_session',
      message: Message(role: MessageRole.user, content: ''),
      metadata: {
        'payload': {'request_id': 'create-$sessionId'},
      },
      runId: 'create-$sessionId',
      turnRequest: request(sessionId, 'create-$sessionId', message: ''),
    ),
  );

  Future<GatewayResponse> terminalFor(String runId) async {
    for (var i = 0; i < 400; i++) {
      final terminal = responses.where(
        (r) =>
            r.isComplete &&
            !r.isSessionCreated &&
            r.message.role == MessageRole.assistant &&
            r.runId == runId,
      );
      if (terminal.isNotEmpty) return terminal.last;
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    fail('no terminal response for $runId');
  }

  /// Waits for [condition] only up to a failure deadline, so a test proves an
  /// absence by its deadline instead of sleeping a fixed delay.
  Future<void> waitUntil(
    bool Function() condition, {
    Duration timeout = const Duration(milliseconds: 500),
  }) async {
    final deadline = DateTime.now().add(timeout);
    while (!condition() && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }

  /// Creates one durable queued head and a claim-blocking storage fault.
  void seedRestoredHeadWithClaimFault(String sessionId, String requestId) {
    runtime.insertWorkItem(
      SessionWorkItem(
        workItemId: 'work-$requestId',
        sessionId: sessionId,
        requestId: requestId,
        sequence: 1,
        state: SessionWorkState.queued,
        attempt: 0,
        payload: {
          'message': 'start me',
          'eventMetadata': const <String, dynamic>{},
          'runId': requestId,
        },
        createdAt: DateTime.now(),
        updatedAt: DateTime.now(),
      ),
    );
    state.db.execute('CREATE TABLE claim_fault (id INTEGER PRIMARY KEY)');
    state.db.execute('INSERT INTO claim_fault (id) VALUES (1)');
    state.db.execute('''
      CREATE TRIGGER fail_claim
      BEFORE UPDATE ON session_work_items
      WHEN (SELECT COUNT(*) FROM claim_fault) > 0
      BEGIN
        SELECT RAISE(ABORT, 'claim blocked');
      END;
    ''');
  }

  Future<({SuspendedResumeService service, SuspendedCheckpointStore store})>
  seedMissingRootSuspension({
    required String sessionId,
    required String requestId,
    required String toolCallId,
    required String workItemId,
  }) async {
    await createSession(sessionId);
    final now = DateTime.now().toUtc();
    sessions.saveSessionMetadata(sessionId, {
      ...?sessions.getSessionMetadata(sessionId),
      'execution_root': missingExecutionRoot,
      'model': modelId,
    });
    sessions.saveSuspendedCheckpoint(
      SuspendedCheckpoint(
        checkpointId: 'checkpoint-$sessionId',
        sessionId: sessionId,
        requestId: requestId,
        toolCallId: toolCallId,
        toolName: 'shell_execute',
        status: 'awaiting_permission',
        toolArguments: const {'command': 'echo never'},
        permissionPayload: const {'command': 'echo never'},
        createdAt: now,
        updatedAt: now,
      ),
    );
    runtime.insertWorkItem(
      SessionWorkItem(
        workItemId: workItemId,
        sessionId: sessionId,
        requestId: 'turn-$sessionId',
        sequence: 0,
        state: SessionWorkState.waiting,
        attempt: 0,
        continuationMetadata: {
          'owner_run_id': 'run-$sessionId',
          'owner_generation': 1,
          'currently_executing_tools': [toolCallId],
        },
        payload: const {
          'message': 'run the command',
          'eventMetadata': <String, dynamic>{},
        },
        createdAt: now,
        updatedAt: now,
      ),
    );
    await orchestrator.restorePersistedState();
    final store = SuspendedCheckpointStore(sessionManager: sessions);
    final service = SuspendedResumeService(
      checkpointStore: store,
      sessionManager: sessions,
      runtimeCatalog: getIt<LocalRuntimeCatalog>(),
      runtimeContextBuilder: const RuntimeContextBuilder(),
      workspaceRuntimeService: getIt<LocalWorkspaceRuntimeService>(),
      permissionManager: PermissionManager(
        policyStore: WorkspacePolicyStore(),
        platformRuntimeBridge: PlatformRuntimeBridge(),
        checkpointStore: store,
      ),
      persistedState: runtime,
      runtimeRecovery: recovery,
      onTerminalCommitted: (id) =>
          orchestrator.reconcilePersistedSuspendedTerminal(id),
    );
    return (service: service, store: store);
  }

  List<String> classifications(String requestId) => responses
      .where(
        (r) =>
            r.message.metadata?['canonical_event_type'] ==
                'session.message_classified' &&
            (r.message.metadata?['canonical_payload'] as Map?)?['request_id'] ==
                requestId,
      )
      .map(
        (r) =>
            (r.message.metadata!['canonical_payload'] as Map)['classification']
                as String,
      )
      .toList();

  test(
    'a pre-start failure terminalizes its own work item with a typed outcome '
    'and the next message runs instead of queuing forever',
    () async {
      const sessionId = 's-g2-pre-start';
      await createSession(sessionId);

      await orchestrator.handleEvent(
        think(sessionId, 'req-fails', executionRoot: missingExecutionRoot),
      );
      final failed = await terminalFor('req-fails');

      // A typed terminal outcome the Client and CLI can show.
      expect(failed.message.metadata?['error_code'], 'turn_failed');
      expect(failed.message.content, startsWith('Error:'));
      expect(adapter.calls, 0, reason: 'the failure happened before dispatch');

      // Durable state: the failed owner is terminal, nothing holds the queue.
      final failedItem = runtime.workItems.findByRequestId(
        sessionId,
        'req-fails',
      );
      expect(failedItem?.state, SessionWorkState.cancelled);
      expect(runtime.findActiveWorkItem(sessionId), isNull);
      expect(orchestrator.isSessionBusy(sessionId), isFalse);
      expect(
        recovery.activeNotice(sessionId),
        isNull,
        reason: 'no blocked notice advertises a Retry that cannot work',
      );

      // The next message is admitted and executed, not queued behind it.
      await orchestrator.handleEvent(think(sessionId, 'req-next'));
      final next = await terminalFor('req-next');
      expect(next.message.metadata?['error_code'], isNull);
      expect(next.message.content, contains('ok'));
      expect(classifications('req-next'), ['think']);
      expect(adapter.calls, 1);
      expect(
        runtime.workItems.findByRequestId(sessionId, 'req-next')?.state,
        SessionWorkState.completed,
      );
    },
  );

  group('conversation hooks (Task 720)', () {
    const validDocument = {
      'hooks': {
        'SessionStart': [
          {
            'hooks': [
              {'type': 'command', 'command': 'echo conversation'},
            ],
          },
        ],
      },
    };
    const replacementDocument = {
      'hooks': {
        'Stop': [
          {
            'hooks': [
              {'type': 'command', 'command': 'echo replaced'},
            ],
          },
        ],
      },
    };

    Map<String, dynamic> cliMetadata(Object? document) => {
      'run_command': true,
      CommandAuthority.payloadKey: 'owner',
      'conversation_hooks': document,
    };

    // Round 3: the document lives in its own table, never in metadata.
    ConversationHooksRepository hooksRepo() =>
        ConversationHooksRepository(state);
    Object? storedHooks(String sessionId) =>
        hooksRepo().documentFor(sessionId);

    test('an invalid admitted document fails the turn with the typed '
        'invalid_conversation_hooks refusal before any model call', () async {
      const sessionId = 's-hooks-invalid';
      await createSession(sessionId);

      await orchestrator.handleEvent(
        think(
          sessionId,
          'req-hooks-invalid',
          platformId: 'local_gateway',
          extraMetadata: cliMetadata(const {
            'hooks': {
              'SessionStart': [
                {
                  'hooks': [
                    {'type': 'prompt', 'command': 'echo x'},
                  ],
                },
              ],
            },
          }),
        ),
      );
      final failed = await terminalFor('req-hooks-invalid');

      expect(
        failed.message.metadata?['error_code'],
        'invalid_conversation_hooks',
      );
      expect(adapter.calls, 0, reason: 'no model call may run');
      expect(storedHooks(sessionId), isNull);
    });

    test('a cloud turn carrying a forged marker and owner stamp cannot '
        'set hooks', () async {
      const sessionId = 's-hooks-cloud';
      await createSession(sessionId);

      await orchestrator.handleEvent(
        think(
          sessionId,
          'req-hooks-cloud',
          platformId: 'sanad_gateway',
          extraMetadata: cliMetadata(validDocument),
        ),
      );
      final done = await terminalFor('req-hooks-cloud');

      expect(done.message.content, contains('ok'));
      expect(adapter.calls, 1);
      expect(storedHooks(sessionId), isNull);
    });

    test('hooks are stored at creation, kept without --settings, replaced '
        'with it, and cleared by an empty hooks object', () async {
      const sessionId = 's-hooks-lifecycle';
      await createSession(sessionId);

      await orchestrator.handleEvent(
        think(
          sessionId,
          'req-hooks-set',
          platformId: 'local_gateway',
          extraMetadata: cliMetadata(validDocument),
        ),
      );
      await terminalFor('req-hooks-set');
      expect(storedHooks(sessionId), validDocument);

      // A later run without --settings never changes the stored document.
      await orchestrator.handleEvent(
        think(sessionId, 'req-hooks-keep', platformId: 'local_gateway'),
      );
      await terminalFor('req-hooks-keep');
      expect(storedHooks(sessionId), validDocument);

      await orchestrator.handleEvent(
        think(
          sessionId,
          'req-hooks-replace',
          platformId: 'local_gateway',
          extraMetadata: cliMetadata(replacementDocument),
        ),
      );
      await terminalFor('req-hooks-replace');
      expect(storedHooks(sessionId), replacementDocument);

      await orchestrator.handleEvent(
        think(
          sessionId,
          'req-hooks-clear',
          platformId: 'local_gateway',
          extraMetadata: cliMetadata(const {'hooks': {}}),
        ),
      );
      await terminalFor('req-hooks-clear');
      expect(storedHooks(sessionId), isNull, reason: '{} clears the row');
    });

    test('a document planted in session metadata by a generic write never '
        'runs: the loader reads only the hooks table', () async {
      const sessionId = 's-hooks-poison';
      await createSession(sessionId);
      // Simulate a pre-upgrade Agent (or any generic metadata write) that
      // persisted an arbitrary document under the legacy metadata key.
      sessions.saveSessionMetadata(sessionId, {
        ...?sessions.getSessionMetadata(sessionId),
        conversationHooksMetadataKey: validDocument,
      });

      await orchestrator.handleEvent(
        think(sessionId, 'req-hooks-poison', platformId: 'local_gateway'),
      );
      final done = await terminalFor('req-hooks-poison');

      expect(done.message.content, contains('ok'));
      expect(storedHooks(sessionId), isNull);
      expect(
        sessions.getSessionMetadata(sessionId),
        isNot(contains('conversation_hooks_admitted_v1')),
      );
    });

    test('a settings-bearing turn on a busy conversation is refused before '
        'anything is queued or stored', () async {
      const sessionId = 's-hooks-busy';
      await createSession(sessionId);
      orchestrator.debugMarkSessionBusy(sessionId);
      try {
        await orchestrator.handleEvent(
          think(
            sessionId,
            'req-hooks-busy',
            platformId: 'local_gateway',
            extraMetadata: cliMetadata(validDocument),
          ),
        );
        final refused = await terminalFor('req-hooks-busy');
        expect(
          refused.message.metadata?['error_code'],
          'conversation_hooks_busy',
        );
      } finally {
        orchestrator.debugClearSessionBusy(sessionId);
        orchestrator.debugExitCompactionBarrier(sessionId);
      }
      expect(adapter.calls, 0);
      expect(
        runtime.workItems.findByRequestId(sessionId, 'req-hooks-busy'),
        isNull,
      );
      expect(storedHooks(sessionId), isNull);
    });

    test('a settings-bearing turn during a running manual compaction is '
        'refused before anything is written', () async {
      const sessionId = 's-hooks-compact';
      await createSession(sessionId);
      orchestrator.debugEnterCompactionBarrier(sessionId);
      try {
        await orchestrator.handleEvent(
          think(
            sessionId,
            'req-hooks-compact',
            platformId: 'local_gateway',
            extraMetadata: cliMetadata(validDocument),
          ),
        );
        final refused = await terminalFor('req-hooks-compact');
        expect(
          refused.message.metadata?['error_code'],
          'conversation_hooks_busy',
        );
      } finally {
        orchestrator.debugExitCompactionBarrier(sessionId);
      }
      expect(adapter.calls, 0);
      expect(
        runtime.workItems.findByRequestId(sessionId, 'req-hooks-compact'),
        isNull,
      );
      expect(
        SessionMessageRepository(state).getMessages(sessionId),
        isEmpty,
        reason: 'nothing is written for a refused turn',
      );
      expect(storedHooks(sessionId), isNull);
    });

    test('a compaction reserved after the first check is refused at the '
        'serialized recheck, writing nothing', () async {
      const sessionId = 's-hooks-recheck';
      await createSession(sessionId);
      // Hold the per-session chain so the Send classifies idle first, then
      // park it at the serialized admission decision while a manual
      // compaction reserves the conversation.
      final gate = Completer<void>();
      final hold = orchestrator.stopCoordinatorForTesting
          .serializeSessionOperation<void>(sessionId, () => gate.future);
      final send = orchestrator.handleEvent(
        think(
          sessionId,
          'req-hooks-recheck',
          platformId: 'local_gateway',
          extraMetadata: cliMetadata(validDocument),
        ),
      );
      await waitUntil(
        () => classifications('req-hooks-recheck').contains('think'),
        timeout: const Duration(seconds: 5),
      );
      orchestrator.debugEnterCompactionBarrier(sessionId);
      gate.complete();
      await hold;
      await send;
      orchestrator.debugExitCompactionBarrier(sessionId);

      final refused = await terminalFor('req-hooks-recheck');
      expect(
        refused.message.metadata?['error_code'],
        'conversation_hooks_busy',
      );
      expect(adapter.calls, 0);
      expect(
        runtime.workItems.findByRequestId(sessionId, 'req-hooks-recheck'),
        isNull,
      );
      expect(
        SessionMessageRepository(state).getMessages(sessionId),
        isEmpty,
        reason: 'nothing is written for a refused turn',
      );
      expect(storedHooks(sessionId), isNull);
    });

    test('a restored queued row cannot re-install hooks from its stored '
        'event metadata', () async {
      const sessionId = 's-hooks-restore';
      await createSession(sessionId);
      runtime.insertWorkItem(
        SessionWorkItem(
          workItemId: 'work-req-hooks-restore',
          sessionId: sessionId,
          requestId: 'req-hooks-restore',
          sequence: 1,
          state: SessionWorkState.queued,
          attempt: 0,
          payload: {
            'message': 'restored turn',
            'eventMetadata': {
              'payload': {
                'session_metadata': {
                  conversationHooksMetadataKey: validDocument,
                },
              },
            },
            'runId': 'req-hooks-restore',
          },
          createdAt: DateTime.now(),
          updatedAt: DateTime.now(),
        ),
      );

      await orchestrator.restorePersistedState();
      await waitUntil(() => adapter.calls >= 1);
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(adapter.calls, greaterThanOrEqualTo(1));
      expect(storedHooks(sessionId), isNull);
    });

    test('fork does not inherit installed hooks and delete removes them '
        'with the session row', () async {
      const sessionId = 's-hooks-forkdelete';
      await createSession(sessionId);
      await orchestrator.handleEvent(
        think(
          sessionId,
          'req-hooks-forkdelete',
          platformId: 'local_gateway',
          extraMetadata: cliMetadata(validDocument),
        ),
      );
      await terminalFor('req-hooks-forkdelete');
      expect(storedHooks(sessionId), validDocument);

      final messages = SessionMessageRepository(state);
      final forkCommits = SessionForkCommitRepository(
        state: state,
        sessions: SessionRepository(state, messages),
        messages: messages,
      );
      final parentMessages = messages.getMessages(sessionId);
      final lastIdentity = MessageHistoryIdentity.read(parentMessages.last);
      final forkResult = forkCommits.commitFork(
        sourceSessionId: sessionId,
        requestId: 'fork-req-hooks',
        targetMessageId: lastIdentity.messageId,
        targetTurnId: lastIdentity.turnId,
      );
      expect(forkResult.outcome, SessionForkOutcome.accepted);
      expect(
        hooksRepo().documentFor(forkResult.child!.sessionId),
        isNull,
        reason: 'a fork gets no hooks row',
      );
      expect(storedHooks(sessionId), validDocument);

      sessions.deleteSession(sessionId);
      expect(sessions.getSessionRecord(sessionId), isNull);
      expect(sessions.getSessionMetadata(sessionId), isNull);
      expect(storedHooks(sessionId), isNull);
    });
  });

  test('work queued behind a pre-start failure drains in FIFO order', () async {
    const sessionId = 's-g2-fifo';
    await createSession(sessionId);

    // Hold the session busy so the failing turn and its follow-up queue in
    // order, then release it and let the queue drain.
    orchestrator.debugMarkSessionBusy(sessionId);
    await orchestrator.handleEvent(
      think(sessionId, 'req-q-fails', executionRoot: missingExecutionRoot),
    );
    await orchestrator.handleEvent(think(sessionId, 'req-q-next'));
    await Future<void>.delayed(Duration.zero);
    expect(classifications('req-q-fails'), ['queue']);
    expect(classifications('req-q-next'), ['queue']);
    orchestrator.debugClearSessionBusy(sessionId);
    orchestrator.debugExitCompactionBarrier(sessionId);

    final failed = await terminalFor('req-q-fails');
    expect(failed.message.metadata?['error_code'], 'turn_failed');
    final next = await terminalFor('req-q-next');
    expect(next.message.content, contains('ok'));
    expect(
      runtime.workItems.findByRequestId(sessionId, 'req-q-fails')?.state,
      SessionWorkState.cancelled,
    );
    expect(
      runtime.workItems.findByRequestId(sessionId, 'req-q-next')?.state,
      SessionWorkState.completed,
    );
    expect(runtime.findActiveWorkItem(sessionId), isNull);
  });

  test('Transient claim failure preserves head and drains once without another '
      'Send', () async {
    const sessionId = 's-g3-claim';
    await createSession(sessionId);

    // Park the session busy so the next Send is durably queued.
    orchestrator.debugMarkSessionBusy(sessionId);
    await orchestrator.handleEvent(think(sessionId, 'req-queued'));
    await Future<void>.delayed(Duration.zero);
    expect(classifications('req-queued'), ['queue']);
    expect(orchestrator.getQueuedEvents(sessionId), hasLength(1));

    // Storage fault: the claim UPDATE aborts while the marker row exists.
    state.db.execute('CREATE TABLE claim_fault (id INTEGER PRIMARY KEY)');
    state.db.execute('INSERT INTO claim_fault (id) VALUES (1)');
    state.db.execute('''
        CREATE TRIGGER fail_claim
        BEFORE UPDATE ON session_work_items
        WHEN (SELECT COUNT(*) FROM claim_fault) > 0
        BEGIN
          SELECT RAISE(ABORT, 'claim blocked');
        END;
      ''');

    orchestrator.debugClearSessionBusy(sessionId);
    orchestrator.debugExitCompactionBarrier(sessionId);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(adapter.calls, 0, reason: 'a failed claim never dispatches');
    expect(
      orchestrator.getQueuedEvents(sessionId).map((event) => event.runId),
      ['req-queued'],
      reason: 'the accepted head is never dequeued on failure',
    );
    expect(
      runtime.workItems
          .findAllWorkItems(sessionId)
          .firstWhere((item) => item.requestId == 'req-queued')
          .state,
      SessionWorkState.queued,
    );

    // Fault clears: the bounded re-drive drains the same head exactly once.
    state.db.execute('DELETE FROM claim_fault');
    final terminal = await terminalFor('req-queued');
    expect(terminal.message.content, contains('ok'));
    expect(adapter.calls, 1);
    expect(orchestrator.getQueuedEvents(sessionId), isEmpty);
    expect(
      runtime.workItems
          .findAllWorkItems(sessionId)
          .firstWhere((item) => item.requestId == 'req-queued')
          .state,
      SessionWorkState.completed,
    );
  });

  test('startup claim failure re-drives the restored head once without another '
      'Send', () async {
    const sessionId = 's-startup-claim';
    const requestId = 'req-startup-claim';
    await createSession(sessionId);
    seedRestoredHeadWithClaimFault(sessionId, requestId);

    await orchestrator.restorePersistedState();
    expect(adapter.calls, 0, reason: 'a failed claim never dispatches');
    expect(
      orchestrator.getQueuedEvents(sessionId).map((event) => event.runId),
      [requestId],
      reason: 'the restored head stays in its FIFO place',
    );

    // Fault clears: the bounded re-drive drains the restored head once.
    state.db.execute('DELETE FROM claim_fault');
    final terminal = await terminalFor(requestId);
    expect(terminal.message.content, contains('ok'));
    expect(adapter.calls, 1);
    expect(orchestrator.getQueuedEvents(sessionId), isEmpty);
    expect(
      runtime.workItems.findByRequestId(sessionId, requestId)?.state,
      SessionWorkState.completed,
    );
  });

  test(
    'a retried startup claim starts no turn while a controlled restart drain '
    'is active',
    () async {
      const sessionId = 's-startup-drain';
      const requestId = 'req-startup-drain';
      await createSession(sessionId);
      seedRestoredHeadWithClaimFault(sessionId, requestId);

      await orchestrator.restorePersistedState();
      expect(adapter.calls, 0);

      // The retry window now overlaps an active restart drain.
      orchestrator.beginControlledRestartDrain();
      addTearDown(orchestrator.cancelControlledRestartDrain);
      state.db.execute('DELETE FROM claim_fault');
      await waitUntil(
        () =>
            adapter.calls > 0 ||
            runtime.workItems.findByRequestId(sessionId, requestId)?.state !=
                SessionWorkState.queued,
      );

      expect(adapter.calls, 0, reason: 'a restart drain freezes the queue');
      expect(
        runtime.workItems.findByRequestId(sessionId, requestId)?.state,
        SessionWorkState.queued,
      );

      // Ending the drain hands the retained head back to the normal drain.
      orchestrator.cancelControlledRestartDrain();
      final terminal = await terminalFor(requestId);
      expect(terminal.message.content, contains('ok'));
      expect(adapter.calls, 1);
    },
  );

  test('a pending startup claim retry does nothing after dispose', () async {
    const sessionId = 's-startup-dispose';
    const requestId = 'req-startup-dispose';
    await createSession(sessionId);
    seedRestoredHeadWithClaimFault(sessionId, requestId);

    await orchestrator.restorePersistedState();
    expect(adapter.calls, 0);

    orchestrator.dispose();
    state.db.execute('DELETE FROM claim_fault');
    await waitUntil(
      () =>
          adapter.calls > 0 ||
          runtime.workItems.findByRequestId(sessionId, requestId)?.state !=
              SessionWorkState.queued,
    );

    expect(adapter.calls, 0, reason: 'a disposed runtime starts nothing');
    expect(
      runtime.workItems.findByRequestId(sessionId, requestId)?.state,
      SessionWorkState.queued,
    );
  });

  test(
    'exhausted storage keeps the queue instead of rejecting the Send',
    () async {
      const sessionId = 's-g3-exhausted';
      await createSession(sessionId);

      orchestrator.debugMarkSessionBusy(sessionId);
      await orchestrator.handleEvent(think(sessionId, 'req-queued'));
      await Future<void>.delayed(Duration.zero);
      expect(classifications('req-queued'), ['queue']);

      state.db.execute('CREATE TABLE claim_fault (id INTEGER PRIMARY KEY)');
      state.db.execute('INSERT INTO claim_fault (id) VALUES (1)');
      state.db.execute('''
      CREATE TRIGGER fail_claim
      BEFORE UPDATE ON session_work_items
      WHEN (SELECT COUNT(*) FROM claim_fault) > 0
      BEGIN
        SELECT RAISE(ABORT, 'claim blocked');
      END;
    ''');

      orchestrator.debugClearSessionBusy(sessionId);
      orchestrator.debugExitCompactionBarrier(sessionId);
      // Let the bounded re-drive exhaust itself.
      await Future<void>.delayed(const Duration(milliseconds: 600));

      expect(adapter.calls, 0);
      expect(
        orchestrator.getQueuedEvents(sessionId).map((event) => event.runId),
        ['req-queued'],
        reason: 'an exhausted claim keeps the queue',
      );
      expect(
        runtime.workItems
            .findAllWorkItems(sessionId)
            .firstWhere((item) => item.requestId == 'req-queued')
            .state,
        SessionWorkState.queued,
      );
      expect(
        responses.where(
          (response) =>
              (response.message.metadata?['canonical_payload']
                  as Map?)?['code'] ==
              'replacement_refused',
        ),
        isEmpty,
        reason: 'the accepted Send is never rejected by a storage failure',
      );
    },
  );

  test(
    'a live background task holds the queue and its last release re-drives it',
    () async {
      const sessionId = 's-background-hold';
      await createSession(sessionId);
      final background = ToolBackgroundRegistry(
        repository: runtime.backgroundTasks,
        busySessions: orchestrator.busySessions,
      );
      final task = background.register(
        sessionId: sessionId,
        toolCall: ToolCall(
          id: 'bg-call',
          name: 'shell_execute',
          arguments: const {},
        ),
        runId: 'bg-run',
        generation: 1,
      );

      await orchestrator.handleEvent(think(sessionId, 'req-held-by-task'));
      await Future<void>.delayed(Duration.zero);
      expect(classifications('req-held-by-task'), ['queue']);
      expect(adapter.calls, 0, reason: 'the running task holds the queue');

      // The task ends: the last hold ends and re-drives the queued head.
      background.release(task);
      final terminal = await terminalFor('req-held-by-task');
      expect(terminal.message.content, contains('ok'));
      expect(adapter.calls, 1);
      expect(orchestrator.getQueuedEvents(sessionId), isEmpty);
    },
  );

  test('a failed resume stays blocked but resumable: the orchestrator records '
      'the suspended state so Retry can claim it', () async {
    final sessionId = sessions
        .createSession(modelId, providerId: providerId)
        .sessionId;
    runtime.admitWorkItem(
      workItemId: 'work-resume',
      sessionId: sessionId,
      requestId: 'req-resume',
      providerInstanceId: providerId,
      modelId: modelId,
      payload: {'message': 'resume me'},
    );
    final recorded = <String?>[];
    final executor = SessionTurnExecutor(
      emitResponse: responses.add,
      getPersistedState: () => runtime,
    );
    final resumeRequest = request(
      sessionId,
      'req-resume',
      message: 'resume me',
      executionRoot: missingExecutionRoot,
    );
    await executor.runTurn(
      event: think(
        sessionId,
        'req-resume',
        message: 'resume me',
        executionRoot: missingExecutionRoot,
      ),
      turnRequest: resumeRequest,
      agentRunner: getIt<AgentRunner>(param1: sessionId),
      workItemId: 'work-resume',
      isResume: true,
      onRecoveryRequired: (_, request, _, workItemId) =>
          recorded.add(workItemId),
      onTurnComplete: () {},
    );

    expect(
      runtime.findWorkItem('work-resume')?.state,
      SessionWorkState.blocked,
    );
    expect(
      recovery.activeNotice(sessionId)?.status,
      RuntimeNoticeStatus.blocked,
    );
    expect(recorded, [
      'work-resume',
    ], reason: 'a blocked resume must own a SuspendedRun so Retry works');
  });

  test('a suspended permission answer with a deleted root refuses before claim '
      'and the same answer succeeds once the folder returns', () async {
    const sessionId = 's-missing-answer';
    const requestId = 'req-perm-missing';
    const toolCallId = 'call-perm-missing';
    const workItemId = 'work-missing-answer';
    await createSession(sessionId);
    final now = DateTime.now().toUtc();
    sessions.saveSessionMetadata(sessionId, {
      ...?sessions.getSessionMetadata(sessionId),
      'execution_root': missingExecutionRoot,
      'model': modelId,
    });
    sessions.saveSuspendedCheckpoint(
      SuspendedCheckpoint(
        checkpointId: 'checkpoint-perm-missing',
        sessionId: sessionId,
        requestId: requestId,
        toolCallId: toolCallId,
        toolName: 'shell_execute',
        status: 'awaiting_permission',
        toolArguments: const {'command': 'echo never'},
        permissionPayload: const {'command': 'echo never'},
        createdAt: now,
        updatedAt: now,
      ),
    );
    runtime.insertWorkItem(
      SessionWorkItem(
        workItemId: workItemId,
        sessionId: sessionId,
        requestId: 'turn-missing-answer',
        sequence: 0,
        state: SessionWorkState.waiting,
        attempt: 0,
        continuationMetadata: const {
          'owner_run_id': 'run-missing-answer',
          'owner_generation': 1,
          'currently_executing_tools': [toolCallId],
        },
        payload: const {
          'message': 'run the command',
          'eventMetadata': <String, dynamic>{},
        },
        createdAt: now,
        updatedAt: now,
      ),
    );
    await orchestrator.restorePersistedState();
    expect(orchestrator.hasSuspendedEvent(sessionId), isTrue);
    final workStateBeforeAnswer = runtime.findWorkItem(workItemId)?.state;

    final checkpointStore = SuspendedCheckpointStore(sessionManager: sessions);
    final permissionManager = PermissionManager(
      policyStore: WorkspacePolicyStore(),
      platformRuntimeBridge: PlatformRuntimeBridge(),
      checkpointStore: checkpointStore,
    );
    final service = SuspendedResumeService(
      checkpointStore: checkpointStore,
      sessionManager: sessions,
      runtimeCatalog: getIt<LocalRuntimeCatalog>(),
      runtimeContextBuilder: const RuntimeContextBuilder(),
      workspaceRuntimeService: getIt<LocalWorkspaceRuntimeService>(),
      permissionManager: permissionManager,
      persistedState: runtime,
      onTerminalCommitted: (id) =>
          orchestrator.reconcilePersistedSuspendedTerminal(id),
    );
    final emitted = <GatewayResponse>[];
    final resumed = await service.resumeFromDecision(
      requestId: requestId,
      decision: const {'allowed': false},
      emitResponse: (response) async => emitted.add(response),
    );

    expect(resumed, isFalse);
    expect(emitted, isEmpty, reason: 'refusal emits no model or terminal row');
    expect(adapter.calls, 0, reason: 'no model request for the refused answer');
    expect(
      sessions.getSuspendedCheckpointByRequestId(requestId)?.status,
      'awaiting_permission',
    );
    expect(
      runtime.findWorkItem(workItemId)?.state,
      workStateBeforeAnswer,
      reason: 'the work item stays untouched when the answer is refused',
    );
    expect(workStateBeforeAnswer, isNot(SessionWorkState.cancelled));
    expect(orchestrator.isSessionBusy(sessionId), isTrue);
    expect(orchestrator.hasSuspendedEvent(sessionId), isTrue);
    expect(
      await service.folderMissingMessageForSession(sessionId),
      'Execution root directory does not exist.',
    );

    Directory(missingExecutionRoot).createSync(recursive: true);
    final retried = await service.resumeFromDecision(
      requestId: requestId,
      decision: const {'allowed': false},
      emitResponse: (response) async => emitted.add(response),
    );
    expect(retried, isTrue);
    expect(emitted, isNotEmpty);
    expect(emitted.last.isComplete, isTrue);
    expect(emitted.last.message.content, contains('ok'));
    expect(adapter.calls, 1, reason: 'the restored answer reaches the model');
    expect(sessions.getSuspendedCheckpointByRequestId(requestId), isNull);
    expect(runtime.findWorkItem(workItemId)?.state, SessionWorkState.completed);
    expect(orchestrator.hasSuspendedEvent(sessionId), isFalse);
  });

  test(
    'a suspended answer whose registered workspace folder was deleted refuses '
    'with the existing workspace text and keeps the request waiting',
    () async {
      const sessionId = 's-missing-workspace-answer';
      const requestId = 'req-workspace-missing';
      const toolCallId = 'call-workspace-missing';
      const workItemId = 'work-workspace-missing';
      await createSession(sessionId);
      final workspace = getIt<LocalWorkspaceRuntimeService>();
      final created = await workspace.createWorkspace(
        name: 'gone-workspace',
        path: missingExecutionRoot,
      );
      final workspaceId = created['id'] as String;
      Directory(missingExecutionRoot).deleteSync(recursive: true);
      final now = DateTime.now().toUtc();
      sessions.saveSessionMetadata(sessionId, {
        ...?sessions.getSessionMetadata(sessionId),
        'workspace_id': workspaceId,
        'model': modelId,
      });
      sessions.saveSuspendedCheckpoint(
        SuspendedCheckpoint(
          checkpointId: 'checkpoint-workspace-missing',
          sessionId: sessionId,
          requestId: requestId,
          toolCallId: toolCallId,
          toolName: 'shell_execute',
          status: 'awaiting_permission',
          toolArguments: const {'command': 'echo never'},
          permissionPayload: const {'command': 'echo never'},
          createdAt: now,
          updatedAt: now,
        ),
      );
      runtime.insertWorkItem(
        SessionWorkItem(
          workItemId: workItemId,
          sessionId: sessionId,
          requestId: 'turn-workspace-missing',
          sequence: 0,
          state: SessionWorkState.waiting,
          attempt: 0,
          continuationMetadata: {
            'owner_run_id': 'run-workspace-missing',
            'owner_generation': 1,
            'currently_executing_tools': [toolCallId],
          },
          payload: const {
            'message': 'run the command',
            'eventMetadata': <String, dynamic>{},
          },
          createdAt: now,
          updatedAt: now,
        ),
      );
      await orchestrator.restorePersistedState();
      final workStateBeforeAnswer = runtime.findWorkItem(workItemId)?.state;

      final checkpointStore = SuspendedCheckpointStore(
        sessionManager: sessions,
      );
      final service = SuspendedResumeService(
        checkpointStore: checkpointStore,
        sessionManager: sessions,
        runtimeCatalog: getIt<LocalRuntimeCatalog>(),
        runtimeContextBuilder: const RuntimeContextBuilder(),
        workspaceRuntimeService: workspace,
        permissionManager: PermissionManager(
          policyStore: WorkspacePolicyStore(),
          platformRuntimeBridge: PlatformRuntimeBridge(),
          checkpointStore: checkpointStore,
        ),
        persistedState: runtime,
        onTerminalCommitted: (id) =>
            orchestrator.reconcilePersistedSuspendedTerminal(id),
      );
      final emitted = <GatewayResponse>[];
      final resumed = await service.resumeFromDecision(
        requestId: requestId,
        decision: const {'allowed': false},
        emitResponse: (response) async => emitted.add(response),
      );

      expect(resumed, isFalse);
      expect(emitted, isEmpty);
      expect(adapter.calls, 0);
      expect(
        await service.folderMissingMessageForSession(sessionId),
        'Workspace folder is unavailable. Reconnect it before continuing.',
      );
      expect(
        sessions.getSuspendedCheckpointByRequestId(requestId)?.status,
        'awaiting_permission',
      );
      expect(runtime.findWorkItem(workItemId)?.state, workStateBeforeAnswer);
      expect(workStateBeforeAnswer, isNot(SessionWorkState.cancelled));
      expect(orchestrator.isSessionBusy(sessionId), isTrue);
      expect(orchestrator.hasSuspendedEvent(sessionId), isTrue);
    },
  );

  test('Stop while the folder is missing closes the waiting request and leaves '
      'the conversation usable', () async {
    const sessionId = 's-missing-stop';
    const requestId = 'req-missing-stop';
    const workItemId = 'work-missing-stop';
    final seeded = await seedMissingRootSuspension(
      sessionId: sessionId,
      requestId: requestId,
      toolCallId: 'call-missing-stop',
      workItemId: workItemId,
    );
    final emitted = <GatewayResponse>[];
    expect(
      await seeded.service.resumeFromDecision(
        requestId: requestId,
        decision: const {'allowed': false},
        emitResponse: (response) async => emitted.add(response),
      ),
      isFalse,
    );
    expect(emitted, isEmpty);
    expect(orchestrator.hasSuspendedEvent(sessionId), isTrue);

    await orchestrator.requestStop(sessionId);
    expect(orchestrator.isSessionBusy(sessionId), isFalse);
    expect(orchestrator.hasSuspendedEvent(sessionId), isFalse);
    expect(sessions.getSuspendedCheckpointByRequestId(requestId), isNull);

    Directory(missingExecutionRoot).createSync(recursive: true);
    await orchestrator.handleEvent(think(sessionId, 'req-after-stop'));
    final next = await terminalFor('req-after-stop');
    expect(next.message.content, contains('ok'));
    expect(next.message.metadata?['error_code'], isNull);
  });

  test('a refused suspended answer leaves a queued message queued', () async {
    const sessionId = 's-missing-queued';
    const requestId = 'req-missing-queued';
    const toolCallId = 'call-missing-queued';
    await createSession(sessionId);
    final now = DateTime.now().toUtc();
    sessions.saveSessionMetadata(sessionId, {
      ...?sessions.getSessionMetadata(sessionId),
      'execution_root': missingExecutionRoot,
      'model': modelId,
    });
    sessions.saveSuspendedCheckpoint(
      SuspendedCheckpoint(
        checkpointId: 'checkpoint-missing-queued',
        sessionId: sessionId,
        requestId: requestId,
        toolCallId: toolCallId,
        toolName: 'shell_execute',
        status: 'awaiting_permission',
        toolArguments: const {'command': 'echo never'},
        permissionPayload: const {'command': 'echo never'},
        createdAt: now,
        updatedAt: now,
      ),
    );
    orchestrator.debugMarkSessionBusy(sessionId);
    await orchestrator.handleEvent(think(sessionId, 'req-queued'));
    await Future<void>.delayed(Duration.zero);
    expect(classifications('req-queued'), ['queue']);
    expect(
      runtime.workItems.findByRequestId(sessionId, 'req-queued')?.state,
      SessionWorkState.queued,
    );

    final checkpointStore = SuspendedCheckpointStore(sessionManager: sessions);
    final service = SuspendedResumeService(
      checkpointStore: checkpointStore,
      sessionManager: sessions,
      runtimeCatalog: getIt<LocalRuntimeCatalog>(),
      runtimeContextBuilder: const RuntimeContextBuilder(),
      workspaceRuntimeService: getIt<LocalWorkspaceRuntimeService>(),
      permissionManager: PermissionManager(
        policyStore: WorkspacePolicyStore(),
        platformRuntimeBridge: PlatformRuntimeBridge(),
        checkpointStore: checkpointStore,
      ),
      persistedState: runtime,
    );
    expect(
      await service.resumeFromDecision(
        requestId: requestId,
        decision: const {'allowed': false},
        emitResponse: (_) async {},
      ),
      isFalse,
    );
    await Future<void>.delayed(Duration.zero);
    expect(adapter.calls, 0);
    expect(
      runtime.workItems.findByRequestId(sessionId, 'req-queued')?.state,
      SessionWorkState.queued,
    );
    expect(
      orchestrator.getQueuedEvents(sessionId).map((event) => event.runId),
      contains('req-queued'),
    );
  });

  test(
    'a refused suspended answer leaves a foreign run notice intact',
    () async {
      const sessionId = 's-missing-foreign-notice';
      const requestId = 'req-missing-foreign-notice';
      final seeded = await seedMissingRootSuspension(
        sessionId: sessionId,
        requestId: requestId,
        toolCallId: 'call-missing-foreign-notice',
        workItemId: 'work-missing-foreign-notice',
      );
      recovery.emitResuming(
        sessionId: sessionId,
        reason: 'suspended_input',
        requestId: 'foreign-request',
        runId: 'foreign-run',
        message: 'Foreign run is resuming.',
      );
      expect(recovery.activeNotice(sessionId)?.runId, 'foreign-run');

      expect(
        await seeded.service.resumeFromDecision(
          requestId: requestId,
          decision: const {'allowed': false},
          emitResponse: (_) async {},
        ),
        isFalse,
      );
      expect(recovery.activeNotice(sessionId)?.runId, 'foreign-run');
    },
  );

  test('a bridge answer returns the folder-missing refusal before claim and '
      'the same answer succeeds after the folder returns', () async {
    const sessionId = 's-missing-bridge';
    const requestId = 'req-missing-bridge';
    const workItemId = 'work-missing-bridge';
    final seeded = await seedMissingRootSuspension(
      sessionId: sessionId,
      requestId: requestId,
      toolCallId: 'call-missing-bridge',
      workItemId: workItemId,
    );
    getIt.registerSingleton<SuspendedCheckpointStore>(seeded.store);
    getIt.registerSingleton<SuspendedResumeService>(seeded.service);
    final bridge = PlatformRuntimeBridge();
    addTearDown(() => bridge.unregisterSession(sessionId));
    bridge.registerSessionHandlers(sessionId, responseEmitter: (_) async {});
    final event = CanonicalEvent(
      type: CanonicalEventTypes.toolPermissionResponse,
      sessionId: sessionId,
      payload: {
        'request_id': requestId,
        'session_id': sessionId,
        'allowed': false,
      },
    );

    final refused = await bridge.handlePermissionResponse(event);
    expect(refused.isSuccess, isFalse);
    expect(refused.outcome, 'folder_missing');
    expect(refused.errorCode, 'WORKSPACE_UNAVAILABLE');
    expect(refused.errorMessage, 'Execution root directory does not exist.');
    expect(adapter.calls, 0);
    expect(
      sessions.getSuspendedCheckpointByRequestId(requestId)?.status,
      'awaiting_permission',
    );
    expect(
      runtime.findWorkItem(workItemId)?.state,
      isNot(SessionWorkState.cancelled),
    );

    Directory(missingExecutionRoot).createSync(recursive: true);
    final accepted = await bridge.handlePermissionResponse(event);
    expect(accepted.isSuccess, isTrue, reason: accepted.errorMessage);
    await waitUntil(() => adapter.calls == 1);
    expect(adapter.calls, 1);
    expect(sessions.getSuspendedCheckpointByRequestId(requestId), isNull);
  });

  test(
    'a live pending permission, question, or secret refuses before consuming '
    'the answer and works once the folder returns',
    () async {
      const sessionId = 's-missing-live';
      await createSession(sessionId);
      sessions.saveSessionMetadata(sessionId, {
        ...?sessions.getSessionMetadata(sessionId),
        'execution_root': missingExecutionRoot,
        'model': modelId,
      });
      final store = SuspendedCheckpointStore(sessionManager: sessions);
      final service = SuspendedResumeService(
        checkpointStore: store,
        sessionManager: sessions,
        runtimeCatalog: getIt<LocalRuntimeCatalog>(),
        runtimeContextBuilder: const RuntimeContextBuilder(),
        workspaceRuntimeService: getIt<LocalWorkspaceRuntimeService>(),
        permissionManager: PermissionManager(
          policyStore: WorkspacePolicyStore(),
          platformRuntimeBridge: PlatformRuntimeBridge(),
          checkpointStore: store,
        ),
      );
      getIt.registerSingleton<SuspendedResumeService>(service);
      final bridge = PlatformRuntimeBridge();
      addTearDown(() => bridge.unregisterSession(sessionId));
      bridge.registerSessionHandlers(sessionId, responseEmitter: (_) async {});

      final permission = bridge.requestToolPermission(
        sessionId: sessionId,
        payload: {
          'request_id': 'live-permission-missing',
          'tool_name': 'shell_execute',
          'tool_input': {'command': 'echo never'},
        },
      );
      final question = bridge.requestToolPermission(
        sessionId: sessionId,
        payload: {
          'request_id': 'live-question-missing',
          'tool_name': 'system_ask_user',
          'questions': [
            {'question': 'Proceed?'},
          ],
        },
      );
      final secret = bridge.requestToolPermission(
        sessionId: sessionId,
        payload: {
          'request_id': 'live-secret-missing',
          'tool_name': 'system_request_secret',
          'reason': 'connect',
          'fields': [
            {'name': 'DEMO_TOKEN', 'label': 'Token', 'masked': true},
          ],
        },
      );
      var permissionDone = false;
      var questionDone = false;
      var secretDone = false;
      unawaited(permission.then((_) => permissionDone = true));
      unawaited(question.then((_) => questionDone = true));
      unawaited(secret.then((_) => secretDone = true));

      final permissionRefused = await bridge.handlePermissionResponse(
        CanonicalEvent(
          type: CanonicalEventTypes.toolPermissionResponse,
          sessionId: sessionId,
          payload: {
            'request_id': 'live-permission-missing',
            'session_id': sessionId,
            'allowed': false,
            'decision': 'deny',
          },
        ),
      );
      final questionRefused = await bridge.handlePermissionResponse(
        CanonicalEvent(
          type: CanonicalEventTypes.toolPermissionResponse,
          sessionId: sessionId,
          payload: {
            'request_id': 'live-question-missing',
            'session_id': sessionId,
            'answer': 'yes',
          },
        ),
      );
      final secretRefused = await bridge.handlePermissionResponse(
        CanonicalEvent(
          type: CanonicalEventTypes.toolPermissionResponse,
          sessionId: sessionId,
          payload: {
            'request_id': 'live-secret-missing',
            'session_id': sessionId,
            'allowed': false,
            'decision': 'deny',
            CommandAuthority.payloadKey: CommandAuthority.owner.value,
          },
        ),
      );
      for (final outcome in [
        permissionRefused,
        questionRefused,
        secretRefused,
      ]) {
        expect(outcome.isSuccess, isFalse);
        expect(outcome.outcome, 'folder_missing');
        expect(outcome.errorCode, 'WORKSPACE_UNAVAILABLE');
        expect(
          outcome.errorMessage,
          'Execution root directory does not exist.',
        );
      }
      await Future<void>.delayed(Duration.zero);
      expect(permissionDone, isFalse);
      expect(questionDone, isFalse);
      expect(secretDone, isFalse);

      Directory(missingExecutionRoot).createSync(recursive: true);
      final permissionAccepted = await bridge.handlePermissionResponse(
        CanonicalEvent(
          type: CanonicalEventTypes.toolPermissionResponse,
          sessionId: sessionId,
          payload: {
            'request_id': 'live-permission-missing',
            'session_id': sessionId,
            'allowed': false,
            'decision': 'deny',
          },
        ),
      );
      expect(permissionAccepted.isSuccess, isTrue);
      expect((await permission)['allowed'], isFalse);
      final questionAccepted = await bridge.handlePermissionResponse(
        CanonicalEvent(
          type: CanonicalEventTypes.toolPermissionResponse,
          sessionId: sessionId,
          payload: {
            'request_id': 'live-question-missing',
            'session_id': sessionId,
            'answer': 'yes',
          },
        ),
      );
      expect(questionAccepted.isSuccess, isTrue);
      expect((await question)['answer'], 'yes');
    },
  );

  test('a folder that vanishes between the checks or after claim still refuses '
      'typed and a post-claim setup failure closes the owning run', () async {
      const sessionA = 's-folder-between-probes';
      const requestA = 'req-folder-between-probes';
      const callA = 'call-folder-between-probes';
      const workA = 'work-folder-between-probes';
      final rootA = Directory('${tempDir.path}/between-probes-root')
        ..createSync();
      await createSession(sessionA);
      final now = DateTime.now().toUtc();
      sessions.saveSessionMetadata(sessionA, {
        ...?sessions.getSessionMetadata(sessionA),
        'execution_root': rootA.path,
        'model': modelId,
      });
      sessions.saveSuspendedCheckpoint(
        SuspendedCheckpoint(
          checkpointId: 'checkpoint-between-probes',
          sessionId: sessionA,
          requestId: requestA,
          toolCallId: callA,
          toolName: 'shell_execute',
          status: 'awaiting_permission',
          toolArguments: const {'command': 'echo never'},
          permissionPayload: const {'command': 'echo never'},
          createdAt: now,
          updatedAt: now,
        ),
      );
      runtime.insertWorkItem(
        SessionWorkItem(
          workItemId: workA,
          sessionId: sessionA,
          requestId: 'turn-folder-between-probes',
          sequence: 0,
          state: SessionWorkState.waiting,
          attempt: 0,
          continuationMetadata: const {
            'owner_run_id': 'run-folder-between-probes',
            'owner_generation': 1,
            'currently_executing_tools': [callA],
          },
          payload: const {
            'message': 'run the command',
            'eventMetadata': <String, dynamic>{},
          },
          createdAt: now,
          updatedAt: now,
        ),
      );
      await orchestrator.restorePersistedState();
      final storeA = SuspendedCheckpointStore(sessionManager: sessions);
      final serviceA = SuspendedResumeService(
        checkpointStore: storeA,
        sessionManager: sessions,
        runtimeCatalog: getIt<LocalRuntimeCatalog>(),
        runtimeContextBuilder: RuntimeContextBuilder(
          pathResolver: _DeleteAfterFirstValidatePathResolver(() {
            if (rootA.existsSync()) rootA.deleteSync(recursive: true);
          }),
        ),
        workspaceRuntimeService: getIt<LocalWorkspaceRuntimeService>(),
        permissionManager: PermissionManager(
          policyStore: WorkspacePolicyStore(),
          platformRuntimeBridge: PlatformRuntimeBridge(),
          checkpointStore: storeA,
        ),
        persistedState: runtime,
        runtimeRecovery: recovery,
        onTerminalCommitted: (id) =>
            orchestrator.reconcilePersistedSuspendedTerminal(id),
      );
      if (getIt.isRegistered<SuspendedCheckpointStore>()) {
        getIt.unregister<SuspendedCheckpointStore>();
      }
      if (getIt.isRegistered<SuspendedResumeService>()) {
        getIt.unregister<SuspendedResumeService>();
      }
      getIt.registerSingleton<SuspendedCheckpointStore>(storeA);
      getIt.registerSingleton<SuspendedResumeService>(serviceA);
      final bridge = PlatformRuntimeBridge();
      addTearDown(() {
        bridge.unregisterSession(sessionA);
        bridge.unregisterSession('s-folder-after-claim');
      });
      bridge.registerSessionHandlers(sessionA, responseEmitter: (_) async {});
      final stateBeforeA = runtime.findWorkItem(workA)?.state;
      expect(stateBeforeA, isNot(SessionWorkState.cancelled));
      final refusedA = await bridge.handlePermissionResponse(
        CanonicalEvent(
          type: CanonicalEventTypes.toolPermissionResponse,
          sessionId: sessionA,
          payload: {
            'request_id': requestA,
            'session_id': sessionA,
            'allowed': false,
            'decision': 'deny',
          },
        ),
      );
      expect(refusedA.isSuccess, isFalse);
      expect(refusedA.outcome, 'folder_missing');
      expect(refusedA.errorCode, 'WORKSPACE_UNAVAILABLE');
      expect(refusedA.errorMessage, 'Execution root directory does not exist.');
      expect(
        sessions.getSuspendedCheckpointByRequestId(requestA)?.status,
        'awaiting_permission',
      );
      expect(runtime.findWorkItem(workA)?.state, stateBeforeA);
      expect(rootA.existsSync(), isFalse);

      const sessionB = 's-folder-after-claim';
      const requestB = 'req-folder-after-claim';
      const callB = 'call-folder-after-claim';
      const workB = 'work-folder-after-claim';
    final rootB = Directory('${tempDir.path}/after-claim-root')..createSync();
      await createSession(sessionB);
      final nowB = DateTime.now().toUtc();
      sessions.saveSessionMetadata(sessionB, {
        ...?sessions.getSessionMetadata(sessionB),
        'execution_root': rootB.path,
        'model': modelId,
      });
      sessions.saveSuspendedCheckpoint(
        SuspendedCheckpoint(
          checkpointId: 'checkpoint-after-claim',
          sessionId: sessionB,
          requestId: requestB,
          toolCallId: callB,
          toolName: 'shell_execute',
          status: 'awaiting_permission',
          toolArguments: const {'command': 'echo never'},
          permissionPayload: const {'command': 'echo never'},
          createdAt: nowB,
          updatedAt: nowB,
        ),
      );
      runtime.insertWorkItem(
        SessionWorkItem(
          workItemId: workB,
          sessionId: sessionB,
          requestId: 'turn-folder-after-claim',
          sequence: 0,
          state: SessionWorkState.waiting,
          attempt: 0,
          continuationMetadata: const {
            'owner_run_id': 'run-folder-after-claim',
            'owner_generation': 1,
            'currently_executing_tools': [callB],
          },
          payload: const {
            'message': 'run the command',
            'eventMetadata': <String, dynamic>{},
          },
          createdAt: nowB,
          updatedAt: nowB,
        ),
      );
      await orchestrator.restorePersistedState();
      final storeB = SuspendedCheckpointStore(sessionManager: sessions);
      final catalogB = _DeleteThenBuildToolsCatalog(
        workspaceRuntimeService: getIt<LocalWorkspaceRuntimeService>(),
        onBuildTools: () {
          if (rootB.existsSync()) rootB.deleteSync(recursive: true);
        },
      );
      final serviceB = SuspendedResumeService(
        checkpointStore: storeB,
        sessionManager: sessions,
        runtimeCatalog: catalogB,
        runtimeContextBuilder: const RuntimeContextBuilder(),
        workspaceRuntimeService: getIt<LocalWorkspaceRuntimeService>(),
        permissionManager: PermissionManager(
          policyStore: WorkspacePolicyStore(),
          platformRuntimeBridge: PlatformRuntimeBridge(),
          checkpointStore: storeB,
        ),
        persistedState: runtime,
        runtimeRecovery: recovery,
        onTerminalCommitted: (id) =>
            orchestrator.reconcilePersistedSuspendedTerminal(id),
      );
      if (getIt.isRegistered<SuspendedCheckpointStore>()) {
        getIt.unregister<SuspendedCheckpointStore>();
      }
      if (getIt.isRegistered<SuspendedResumeService>()) {
        getIt.unregister<SuspendedResumeService>();
      }
      getIt.registerSingleton<SuspendedCheckpointStore>(storeB);
      getIt.registerSingleton<SuspendedResumeService>(serviceB);
      final emittedB = <GatewayResponse>[];
      bridge.registerSessionHandlers(
        sessionB,
        responseEmitter: (response) async => emittedB.add(response),
      );
      final refusedB = await bridge.handlePermissionResponse(
        CanonicalEvent(
          type: CanonicalEventTypes.toolPermissionResponse,
          sessionId: sessionB,
          payload: {
            'request_id': requestB,
            'session_id': sessionB,
            'allowed': false,
            'decision': 'deny',
          },
        ),
      );
      expect(refusedB.isSuccess, isFalse);
      expect(refusedB.outcome, 'folder_missing');
      expect(refusedB.errorCode, 'WORKSPACE_UNAVAILABLE');
      expect(refusedB.errorMessage, 'Execution root directory does not exist.');
      expect(adapter.calls, 0);
      expect(runtime.findWorkItem(workB)?.state, SessionWorkState.cancelled);
      expect(runtime.findActiveWorkItem(sessionB), isNull);
      expect(orchestrator.hasSuspendedEvent(sessionB), isFalse);
      expect(orchestrator.isSessionBusy(sessionB), isFalse);
      expect(
        emittedB.any(
          (response) =>
              response.message.metadata?['display_kind'] == 'failed_turn',
        ),
        isTrue,
      );
  });

  test('only the known missing-folder result refuses', () async {
    const sessionId = 's-other-root-error';
    final notDirectory = File('${tempDir.path}/not-a-directory')
      ..writeAsStringSync('x');
    await createSession(sessionId);
    sessions.saveSessionMetadata(sessionId, {
      ...?sessions.getSessionMetadata(sessionId),
      'execution_root': notDirectory.path,
      'model': modelId,
    });
    final store = SuspendedCheckpointStore(sessionManager: sessions);
    final service = SuspendedResumeService(
      checkpointStore: store,
      sessionManager: sessions,
      runtimeCatalog: getIt<LocalRuntimeCatalog>(),
      runtimeContextBuilder: const RuntimeContextBuilder(),
      workspaceRuntimeService: getIt<LocalWorkspaceRuntimeService>(),
      permissionManager: PermissionManager(
        policyStore: WorkspacePolicyStore(),
        platformRuntimeBridge: PlatformRuntimeBridge(),
        checkpointStore: store,
      ),
    );
    expect(await service.folderMissingMessageForSession(sessionId), isNull);
  });
}
