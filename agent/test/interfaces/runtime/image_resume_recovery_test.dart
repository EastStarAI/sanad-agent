/// Card 702: a restored image-only turn must not strand its session.
///
/// Drives the real `SessionRunOrchestrator` admission, startup restorer,
/// queue coordinator, turn executor, `AgentRunner` and a file-backed
/// `AgentStateDatabase`. The seeds reproduce the owner's stored shape: a
/// `resuming` work item whose payload message is empty and whose only
/// attachment ids live inside the stored command payload.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:sanad_agent/capabilities/registry/tools_registry.dart';
import 'package:sanad_agent/capabilities/runtime/local_runtime_catalog.dart';
import 'package:sanad_agent/capabilities/tools/base_tool.dart';
import 'package:sanad_agent/core/config.dart';
import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/agent_response.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/models/user_attachment.dart';
import 'package:sanad_agent/core/models/tool_call.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_protocol_constants.dart';
import 'package:sanad_agent/core/provider_runtime/provider_rate_limiter.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_recovery_service.dart';
import 'package:sanad_agent/engine/adapters/llm_adapter.dart';
import 'package:sanad_agent/engine/adapters/llm_request_options.dart';
import 'package:sanad_agent/engine/agent_runner.dart';
import 'package:sanad_agent/engine/runtime/work_notification_attribution.dart';
import 'package:sanad_agent/evolution/attachments/attachment_store.dart';
import 'package:sanad_agent/evolution/cron_scheduler.dart';
import 'package:sanad_agent/evolution/db/scheduled_task_run_repository.dart';
import 'package:sanad_agent/evolution/scheduling/schedule_model.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/capabilities.dart';
import 'package:sanad_agent/interfaces/runtime/local_runtime_orchestrator.dart';
import 'package:sanad_agent/interfaces/runtime/local_workspace_runtime_service.dart';
import 'package:sanad_agent/interfaces/runtime/session_run_orchestrator.dart';
import 'package:test/test.dart';

const _png1x1Base64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8Xw8AAwMCAO+ip1sAAAAASUVORK5CYII=';

class _RecordingAdapter implements LLMAdapter {
  int calls = 0;
  final List<String> historyTexts = [];

  @override
  Future<AgentResponse> generateResponse(
    List<dynamic> history, {
    List<dynamic>? tools,
    String? modelOverride,
    LLMRequestOptions options = const LLMRequestOptions(),
  }) async {
    calls++;
    historyTexts.add(
      history
          .map(
            (m) => m is Message
                ? '${m.role.name}:${m.content}:${m.toolCallId}:'
                      '${m.attachments.map((a) => a.id).join(',')}'
                : '$m',
          )
          .join('\n'),
    );
    return AgentResponse(
      message: Message(role: MessageRole.assistant, content: 'ok-$calls'),
    );
  }

  @override
  Stream<AgentResponse> generateStream(
    List<dynamic> history, {
    List<dynamic>? tools,
    String? modelOverride,
    LLMRequestOptions options = const LLMRequestOptions(),
  }) async* {
    yield await generateResponse(
      history,
      tools: tools,
      modelOverride: modelOverride,
      options: options,
    );
  }

  @override
  Future<int> getContextLimit([String? modelOverride]) async => 4096;

  @override
  Future<List<ModelOption>> getAvailableModels() async => const [];
}

class _CapturingCatalog extends LocalRuntimeCatalog {
  _CapturingCatalog({required super.workspaceRuntimeService});

  final List<List<String>> pendingAttachmentBatches = [];

  @override
  Future<List<BaseTool>> buildTools({
    required ToolsRegistry registry,
    required AgentTurnRequest request,
    List<String> pendingAttachmentIds = const [],
  }) {
    pendingAttachmentBatches.add(List<String>.from(pendingAttachmentIds));
    return super.buildTools(
      registry: registry,
      request: request,
      pendingAttachmentIds: pendingAttachmentIds,
    );
  }
}

void main() {
  const providerId = 'inst-1099';
  const modelId = 'm1099-model';

  late Directory tempDir;
  late AgentStateDatabase state;
  late PersistedRuntimeStateRepository runtime;
  late SessionManager sessions;
  late RuntimeRecoveryService recovery;
  late _RecordingAdapter adapter;
  late _CapturingCatalog catalog;
  late SessionRunOrchestrator orchestrator;
  late List<GatewayResponse> responses;
  late StreamSubscription<GatewayResponse> responseSub;

  Future<void> boot() async {
    await getIt.reset();
    SessionManager.resetForTesting();
    getIt.allowReassignment = true;

    state = AgentStateDatabase.atPath(tempDir.path);
    getIt.registerSingleton<AgentStateDatabase>(state);
    runtime = PersistedRuntimeStateRepository.fromState(state);
    getIt.registerSingleton<PersistedRuntimeStateRepository>(runtime);
    final repo = ProviderInstanceRepository.fromDatabase(state.db);
    getIt.registerSingleton<ProviderInstanceRepository>(repo);
    repo.createInstance(
      ProviderInstance(
        id: providerId,
        templateId: kCustomProviderTemplateId,
        displayName: '1099 provider',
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
    final attachmentStore = AttachmentStore(state, stateHome: tempDir.path);
    await attachmentStore.initialize();
    getIt.registerSingleton<AttachmentStore>(attachmentStore);
    recovery = RuntimeRecoveryService(repo, ProviderRateLimiter())
      ..attachPersistedState(runtime);
    getIt.registerSingleton<RuntimeRecoveryService>(recovery);

    final workspace = LocalWorkspaceRuntimeService(
      sanadHomePath: tempDir.path,
      currentWorkingDirectory: tempDir.path,
    );
    getIt.registerSingleton<LocalWorkspaceRuntimeService>(workspace);
    catalog = _CapturingCatalog(workspaceRuntimeService: workspace);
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
  }

  setUp(() async {
    tempDir = Directory.systemTemp.createTempSync('image_resume_1099_');
    Directory('${tempDir.path}/memories').createSync(recursive: true);
    setSanadHomeOverride(tempDir.path);
    await boot();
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

  AgentTurnRequest request(String sessionId, String requestId, String msg) =>
      AgentTurnRequest(
        sessionId: sessionId,
        message: msg,
        providerInstanceId: providerId,
        model: modelId,
        requestId: requestId,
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
      turnRequest: request(sessionId, 'create-$sessionId', ''),
    ),
  );

  Future<void> waitUntil(
    bool Function() condition, {
    Duration timeout = const Duration(seconds: 4),
    String reason = 'condition not met',
  }) async {
    final deadline = DateTime.now().add(timeout);
    while (!condition() && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(condition(), isTrue, reason: reason);
  }

  GatewayResponse? terminalFor(String runId) {
    final matches = responses.where(
      (r) =>
          r.isComplete &&
          !r.isSessionCreated &&
          r.message.role == MessageRole.assistant &&
          r.runId == runId,
    );
    return matches.isEmpty ? null : matches.last;
  }

  List<String> terminalRunOrder() => responses
      .where(
        (r) =>
            r.isComplete &&
            !r.isSessionCreated &&
            r.message.role == MessageRole.assistant,
      )
      .map((r) => r.runId ?? '')
      .toList(growable: false);

  /// Writes one staged image row plus its payload file, the durable shape a
  /// live admission leaves behind.
  void seedStagedImage({
    required String sessionId,
    required String requestId,
    required String attachmentId,
    String status = 'staged',
    String? messageId,
  }) {
    final bytes = Uint8List.fromList(base64Decode(_png1x1Base64));
    final dir = Directory('${tempDir.path}/attachments/$attachmentId')
      ..createSync(recursive: true);
    File('${dir.path}/payload').writeAsBytesSync(bytes);
    state.db.execute(
      '''
      INSERT INTO user_attachments (
        attachment_id, media_id, session_id, admission_id, message_id,
        status, safe_name, mime_type, byte_size, sha256, kind,
        relative_path, created_at
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
      ''',
      [
        attachmentId,
        'media-$attachmentId',
        sessionId,
        requestId,
        messageId,
        status,
        'image.png',
        'image/png',
        bytes.length,
        sha256.convert(bytes).toString(),
        'image',
        '$attachmentId/payload',
        DateTime.now().toUtc().toIso8601String(),
      ],
    );
  }

  void seedWorkItem({
    required String workItemId,
    required String sessionId,
    required String requestId,
    required int sequence,
    required SessionWorkState workState,
    required Map<String, dynamic> payload,
    Map<String, dynamic> continuationMetadata = const {},
  }) {
    final now = DateTime.now().toUtc();
    runtime.insertWorkItem(
      SessionWorkItem(
        workItemId: workItemId,
        sessionId: sessionId,
        requestId: requestId,
        sequence: sequence,
        state: workState,
        attempt: 0,
        payload: payload,
        continuationMetadata: continuationMetadata,
        createdAt: now,
        updatedAt: now,
      ),
    );
  }

  /// History of the owner's interrupted turn: image root, one tool call,
  /// its durable tool result — the model was next when the daemon stopped.
  void seedInterruptedImageHistory(
    String sessionId, {
    required String requestId,
    required String attachmentId,
  }) {
    final pngBytes = Uint8List.fromList(base64Decode(_png1x1Base64));
    sessions.saveSessionHistory(sessionId, [
      Message(
        role: MessageRole.user,
        content: '',
        attachments: [
          UserAttachment(
            id: attachmentId,
            safeName: 'image.png',
            mimeType: 'image/png',
            sizeBytes: pngBytes.length,
            sha256: sha256.convert(pngBytes).toString(),
            kind: UserAttachmentKind.image,
            agentLocalReference: '$attachmentId/payload',
            mediaId: 'media-$attachmentId',
          ),
        ],
        metadata: {'request_id': requestId},
      ),
      Message(
        role: MessageRole.assistant,
        toolCalls: [
          ToolCall(
            id: 'call-1099',
            name: 'shell_execute',
            arguments: const {'command': 'echo hi'},
          ),
        ],
      ),
      Message(
        role: MessageRole.tool,
        toolCallId: 'call-1099',
        content: 'tool-result-1099',
        metadata: const {'tool_call_id': 'call-1099', 'is_error': false},
      ),
    ]);
  }

  Map<String, dynamic> imageResumeMetadata(
    String runId, {
    int resumeHistoryLength = 3,
  }) => {
    'owner_run_id': runId,
    'owner_generation': 1,
    'checkpoint_kind': AgentRunner.checkpointKindAfterToolResult,
    'currently_executing_tools': const <String>[],
    'resume_history_length': resumeHistoryLength,
  };

  test(
    'a queued message with text and an image keeps its image after restart',
    () async {
      const sessionId = 's-1099-queued-image';
      const requestId = 'req-1099-queued';
      const attachmentId = 'att-queued-1099';
      await createSession(sessionId);
      seedStagedImage(
        sessionId: sessionId,
        requestId: requestId,
        attachmentId: attachmentId,
      );
      seedWorkItem(
        workItemId: 'work-1099-queued',
        sessionId: sessionId,
        requestId: requestId,
        sequence: 1,
        workState: SessionWorkState.queued,
        payload: {
          'message': 'describe this image',
          'eventMetadata': {
            'command': 'think',
            'payload': {
              'attachment_ids': [attachmentId],
              'request_id': requestId,
            },
          },
          'runId': requestId,
        },
      );

      await orchestrator.restorePersistedState();

      await waitUntil(
        () => terminalFor(requestId) != null,
        reason: 'the restored queued turn must run',
      );
      expect(terminalFor(requestId)!.message.content, contains('ok-'));
      expect(
        catalog.pendingAttachmentBatches.expand((batch) => batch),
        contains(attachmentId),
        reason: 'the image admitted with the queued text reaches execution',
      );
      expect(
        runtime.workItems.findByRequestId(sessionId, requestId)?.state,
        SessionWorkState.completed,
      );
    },
  );

  test(
    'the owner shape recovers by itself: resuming image turn continues after '
    'its last tool result, then both queued messages run once in order',
    () async {
      const sessionId = 's-1099-owner';
      const requestId = 'req-image-1099';
      const runId = 'run-image-1099';
      const attachmentId = 'att-root-1099';
      await createSession(sessionId);
      seedInterruptedImageHistory(
        sessionId,
        requestId: requestId,
        attachmentId: attachmentId,
      );
      final rootRow = state.db.select(
        'SELECT message_id FROM messages WHERE session_id = ? '
        'AND request_id = ? ORDER BY id ASC LIMIT 1',
        [sessionId, requestId],
      );
      seedStagedImage(
        sessionId: sessionId,
        requestId: requestId,
        attachmentId: attachmentId,
        status: 'attached',
        messageId: rootRow.single['message_id'] as String,
      );
      seedWorkItem(
        workItemId: 'work-image-1099',
        sessionId: sessionId,
        requestId: requestId,
        sequence: 0,
        workState: SessionWorkState.resuming,
        payload: {
          'message': '',
          'eventMetadata': {
            'command': 'think',
            'payload': {
              'attachment_ids': [attachmentId],
            },
          },
          'runId': runId,
        },
        continuationMetadata: imageResumeMetadata(runId),
      );
      runtime.upsertNotice(
        sessionId: sessionId,
        requestId: requestId,
        status: 'resuming',
        reason: 'unknown',
        title: 'Resuming',
        message: 'Interrupted turn is resuming.',
        runId: runId,
      );
      seedWorkItem(
        workItemId: 'work-q1-1099',
        sessionId: sessionId,
        requestId: 'req-q1-1099',
        sequence: 1,
        workState: SessionWorkState.queued,
        payload: {
          'message': 'first follow-up',
          'eventMetadata': const <String, dynamic>{},
          'runId': 'req-q1-1099',
        },
      );
      seedWorkItem(
        workItemId: 'work-q2-1099',
        sessionId: sessionId,
        requestId: 'req-q2-1099',
        sequence: 2,
        workState: SessionWorkState.queued,
        payload: {
          'message': 'second follow-up',
          'eventMetadata': const <String, dynamic>{},
          'runId': 'req-q2-1099',
        },
      );

      await orchestrator.restorePersistedState();

      await waitUntil(
        () =>
            terminalFor(runId) != null &&
            terminalFor('req-q1-1099') != null &&
            terminalFor('req-q2-1099') != null,
        reason: 'resumed turn and both queued messages must run',
      );
      expect(adapter.calls, 3, reason: 'each turn reaches the model once');
      expect(
        adapter.historyTexts.first,
        contains('tool-result-1099'),
        reason: 'the interrupted turn continues after its last tool result',
      );
      expect(
        adapter.historyTexts.first,
        contains(attachmentId),
        reason: 'the image itself rides in the request sent to the model',
      );
      expect(terminalRunOrder(), [
        runId,
        'req-q1-1099',
        'req-q2-1099',
      ], reason: 'strict FIFO order, once each');
      for (final req in [requestId, 'req-q1-1099', 'req-q2-1099']) {
        expect(
          runtime.workItems.findByRequestId(sessionId, req)?.state,
          SessionWorkState.completed,
        );
      }
      expect(runtime.findActiveWorkItem(sessionId), isNull);
      expect(orchestrator.isSessionBusy(sessionId), isFalse);
      final roots = sessions
          .getMessages(sessionId)
          .where((m) => m.role == MessageRole.user)
          .toList();
      expect(
        roots.where((m) => m.metadata?['request_id'] == requestId),
        hasLength(1),
        reason: 'the image root is not committed a second time',
      );
    },
  );

  test('a restored turn with nothing to send closes like a failed turn and the '
      'queue goes on', () async {
    const sessionId = 's-1099-empty';
    const requestId = 'req-empty-1099';
    const runId = 'run-empty-1099';
    await createSession(sessionId);
    sessions.saveSessionHistory(sessionId, [
      Message(
        role: MessageRole.user,
        content: 'run the tool',
        metadata: const {'request_id': requestId},
      ),
      Message(
        role: MessageRole.assistant,
        toolCalls: [
          ToolCall(
            id: 'call-empty-1099',
            name: 'shell_execute',
            arguments: const {'command': 'echo hi'},
          ),
        ],
      ),
      Message(
        role: MessageRole.tool,
        toolCallId: 'call-empty-1099',
        content: 'done',
        metadata: const {'tool_call_id': 'call-empty-1099', 'is_error': false},
      ),
    ]);
    seedWorkItem(
      workItemId: 'work-empty-1099',
      sessionId: sessionId,
      requestId: requestId,
      sequence: 0,
      workState: SessionWorkState.resuming,
      payload: const {
        'message': '',
        'eventMetadata': <String, dynamic>{
          'command': 'think',
          'payload': <String, dynamic>{},
        },
        'runId': runId,
      },
      continuationMetadata: imageResumeMetadata(runId),
    );
    seedWorkItem(
      workItemId: 'work-after-empty-1099',
      sessionId: sessionId,
      requestId: 'req-after-1099',
      sequence: 1,
      workState: SessionWorkState.queued,
      payload: const {
        'message': 'after the empty turn',
        'eventMetadata': <String, dynamic>{},
        'runId': 'req-after-1099',
      },
    );

    await orchestrator.restorePersistedState();

    await waitUntil(
      () => terminalFor(runId) != null && terminalFor('req-after-1099') != null,
      reason: 'the empty turn must fail visibly and release the queue',
    );
      final failed = terminalFor(runId)!;
      expect(failed.message.metadata?['display_kind'], 'failed_turn');
      expect(failed.message.content, contains('could not run'));
      expect(
        failed.message.metadata?['actions'],
        contains('retry'),
        reason: 'the failed card carries Retry like any failed turn',
      );
      // The same durable row a later Client connection reads from history.
      final durableFailed = sessions
          .getMessages(sessionId)
          .where(
            (m) =>
                m.role == MessageRole.assistant &&
                m.metadata?['display_kind'] == 'failed_turn' &&
                m.metadata?['request_id'] == requestId,
          )
          .toList();
      expect(
        durableFailed,
        hasLength(1),
        reason: 'a durable failed_turn row survives reconnect',
      );
      expect(durableFailed.single.metadata?['actions'], contains('retry'));
    expect(
      runtime.workItems.findByRequestId(sessionId, requestId)?.state,
      SessionWorkState.cancelled,
      reason: 'the work item is closed, never left resuming',
    );
    expect(terminalFor('req-after-1099')!.message.content, contains('ok-'));
    expect(adapter.calls, 1, reason: 'only the queued message runs');
    expect(runtime.findActiveWorkItem(sessionId), isNull);
    expect(orchestrator.isSessionBusy(sessionId), isFalse);
  });

  test(
    'a background wake stores machine continuation and attribution at '
    'admission, and both a stored wake and a legacy wake row survive restart',
    () async {
      const sessionId = 's-1099-wake';
      await createSession(sessionId);
      sessions.saveSessionHistory(sessionId, [
        Message(role: MessageRole.user, content: 'hi'),
        Message(role: MessageRole.assistant, content: 'hello'),
        Message(
          role: MessageRole.user,
          content: 'background result ready',
          metadata: const {'message_id': 'background:task-1099'},
        ),
      ]);

      await orchestrator.startBackgroundWake(
        sessionId,
        'background-wake:task-1099',
        WorkNotificationAttribution.scheduled(
          scheduleId: 'sched-1099',
          scheduleRunId: 'sched-run-1099',
        ),
      );

      await waitUntil(
        () =>
            runtime.workItems
                .findByRequestId(sessionId, 'background-wake:task-1099')
                ?.state ==
            SessionWorkState.completed,
        reason: 'the wake turn must complete',
      );
      final stored = runtime.workItems.findByRequestId(
        sessionId,
        'background-wake:task-1099',
      )!;
      expect(stored.payload['machine_continuation'], isTrue);
      final storedAttribution =
          stored.payload[workNotificationAttributionMetadataKey] as Map?;
      expect(storedAttribution?['schedule_run_id'], 'sched-run-1099');
      expect(storedAttribution?['origin'], 'scheduled');

      // Restart read-back: one wake row in the new stored shape and one in
      // the legacy shape (no stored markers, wake request id only), each on
      // its own session behind a durable tool result.
      const storedSession = 's-1099-wake-stored';
      const legacySession = 's-1099-wake-legacy';
      for (final (sid, wakeReq, run, withMarkers) in [
        (storedSession, 'background-wake:task-stored', 'run-wake-stored', true),
        (
          legacySession,
          'background-wake:task-legacy',
          'run-wake-legacy',
          false,
        ),
      ]) {
        await createSession(sid);
        sessions.saveSessionHistory(sid, [
          Message(
            role: MessageRole.user,
            content: 'background result ready',
            metadata: {'message_id': 'background:${wakeReq.substring(16)}'},
          ),
        ]);
        seedWorkItem(
          workItemId: 'work-$run',
          sessionId: sid,
          requestId: wakeReq,
          sequence: 0,
          workState: SessionWorkState.resuming,
          payload: {
            'message': '',
            'eventMetadata': const <String, dynamic>{
              'command': 'think',
              'payload': <String, dynamic>{},
            },
            'runId': run,
            if (withMarkers) 'machine_continuation': true,
            if (withMarkers)
              workNotificationAttributionMetadataKey: const {
                'origin': 'scheduled',
                'schedule_run_id': 'sched-run-1099',
              },
          },
          continuationMetadata: imageResumeMetadata(
            run,
            resumeHistoryLength: 1,
          ),
        );
      }
      final callsBeforeRestart = adapter.calls;

      await orchestrator.restorePersistedState();

      await waitUntil(
        () =>
            adapter.calls >= callsBeforeRestart + 2 &&
            terminalFor('run-wake-stored') != null &&
            terminalFor('run-wake-legacy') != null,
        reason: 'both restored wakes must run',
      );
      for (final run in ['run-wake-stored', 'run-wake-legacy']) {
        expect(
          terminalFor(run)!.message.metadata?['error_code'],
          isNull,
          reason: '$run completes as a wake, not an empty-turn failure',
        );
        expect(terminalFor(run)!.message.content, contains('ok-'));
      }
    },
  );

  for (final (toolName, expectedResult) in const [
    ('shell_execute', 'interrupted before completion'),
    ('generate_image', 'unknown, may have been generated'),
  ]) {
    test(
      'a restored scheduled wake repairs an interrupted $toolName without replay',
      () async {
        const sessionId = 's-1099-wake-midtool';
        const turnRequestId = 'req-wake-midtool';
        const wakeRequestId = 'background-wake:task-wake-midtool';
        const runId = 'run-wake-midtool';
        await createSession(sessionId);
        sessions.saveSessionHistory(sessionId, [
          Message(
            role: MessageRole.user,
            content: 'summarize the file',
            metadata: const {'request_id': turnRequestId},
          ),
          Message(
            role: MessageRole.user,
            content: 'background result ready',
            metadata: const {'message_id': 'background:task-wake-midtool'},
          ),
          Message(
            role: MessageRole.assistant,
            toolCalls: [
              ToolCall(
                id: 'call-wake-midtool',
                name: toolName,
                arguments: toolName == 'generate_image'
                    ? const {'prompt': 'A red circle'}
                    : const {'command': 'echo should-not-run-twice'},
              ),
            ],
          ),
        ]);
        seedWorkItem(
          workItemId: 'work-wake-midtool',
          sessionId: sessionId,
          requestId: wakeRequestId,
          sequence: 0,
          workState: SessionWorkState.resuming,
          payload: {
            'message': '',
            'eventMetadata': const <String, dynamic>{
              'command': 'think',
              'payload': <String, dynamic>{},
            },
            'runId': runId,
            'machine_continuation': true,
            workNotificationAttributionMetadataKey: const {
              'origin': 'scheduled',
              'schedule_id': 'sched-midtool',
              'schedule_run_id': 'sched-run-midtool',
            },
          },
          continuationMetadata: {
            'owner_run_id': runId,
            'owner_generation': 1,
            'checkpoint_kind': AgentRunner.checkpointKindInitialModelRequest,
            'resume_history_length': 2,
            'currentTurnStartIndex': 1,
            'currently_executing_tools': const ['call-wake-midtool'],
            'tool_replay_safety': const {'call-wake-midtool': false},
          },
        );

        await orchestrator.restorePersistedState();

        await waitUntil(
          () => terminalFor(runId) != null,
          reason: 'the restored wake must finish',
        );
        expect(adapter.calls, 1);
        expect(terminalFor(runId)!.message.metadata?['error_code'], isNull);
        expect(
          adapter.historyTexts.first,
          contains(expectedResult),
          reason:
              'the unpaired tool call gets the same unknown-outcome repair as '
              'a normal resumed turn, so nothing runs twice',
        );
        expect(
          runtime.workItems.findByRequestId(sessionId, wakeRequestId)?.state,
          SessionWorkState.completed,
        );
      },
    );
  }

  test('CronScheduler startup keeps a scheduled run open while its wake work '
      'item is active', () async {
    // Reboot this test's runtime over the same harness wiring but with a
    // CronScheduler bound to the same persisted state.
    final session = sessions.createSession(modelId);
    final scheduler = CronScheduler(
      sessionManager: sessions,
      persistedState: runtime,
    );
    addTearDown(scheduler.dispose);
    final schedule = scheduler.createSchedule(
      task: 'wake keeps run open',
      sessionId: session.sessionId,
      definition: ScheduleDefinition(
        kind: ScheduleKind.daily,
        zone: 'local',
        atTime: '09:00',
      ),
    );
    final runId = scheduler.runRecorder.startRun(
      scheduleId: schedule.id,
      runAt: DateTime.now().toUtc(),
      trigger: ScheduledTaskRunTrigger.scheduled,
    );
    scheduler.runRecorder.attachUserMessage(
      runId,
      sessionId: session.sessionId,
      messageId: 'msg-1099-cron',
    );
    // The wake turn paused on a tool approval: its assistant tool-call row
    // already sits behind the background entry, and the wake work item is
    // the session's active owner.
    sessions.saveSessionHistory(session.sessionId, [
      Message(
        role: MessageRole.user,
        content: 'background result ready',
        metadata: const {'message_id': 'background:task-cron-1099'},
      ),
      Message(
        role: MessageRole.assistant,
        toolCalls: [
          ToolCall(
            id: 'call-cron-1099',
            name: 'shell_execute',
            arguments: const {'command': 'echo hi'},
          ),
        ],
      ),
    ]);
    seedWorkItem(
      workItemId: 'work-cron-wake-1099',
      sessionId: session.sessionId,
      requestId: 'background-wake:task-cron-1099',
      sequence: 0,
      workState: SessionWorkState.waiting,
      payload: {
        'message': '',
        'eventMetadata': const <String, dynamic>{},
        'machine_continuation': true,
        workNotificationAttributionMetadataKey: {
          'origin': 'scheduled',
          'schedule_id': schedule.id,
          'schedule_run_id': runId,
        },
      },
    );

    await scheduler.initialize();

    final run = sessions.db.scheduledTaskRuns.getRun(runId)!;
    expect(
      run.status,
      ScheduledTaskRunStatus.running,
      reason: 'an active wake work item keeps its scheduled run open',
    );
  });
}
