import 'dart:convert';
import 'dart:async';
import 'package:sanad_client/features/conversations/domain/models/message_delivery_intent.dart';
import 'package:sanad_client/features/conversations/domain/repositories/conversation_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/conversation_draft.dart';
import 'package:sanad_client/features/conversations/domain/models/recovered_draft_attachment.dart';
import 'dart:io';

import 'dart:typed_data';

import 'package:sanad_client/features/conversations/data/repositories/conversation_cache_repository.dart';
import 'package:sanad_client/features/conversations/domain/stores/conversation_cache_store.dart';
import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/domain/models/capability.dart';
import 'package:sanad_client/features/devices/domain/stores/device_capabilities_store.dart';
import 'package:sanad_client/features/conversations/domain/models/device_workspace.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/domain/models/session_route_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';
import 'package:sanad_client/features/conversations/domain/models/runtime_notice.dart';
import 'package:sanad_client/features/conversations/domain/models/slash_command_entry.dart';
import 'package:sanad_client/features/conversations/domain/models/workspace_tree_entry.dart';
import 'package:sanad_client/features/conversations/domain/models/workspace_tree_snapshot.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_state.dart';
import 'package:sanad_client/features/conversations/presentation/utils/composer_restored_preview.dart';
import 'package:sanad_client/features/conversations/data/persistence/conversation_cache_codec.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_state.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';
import 'package:sanad_client/infrastructure/local_tools/workspace_policy.dart';
import 'package:sanad_client/infrastructure/local_tools/local_tool_runtime_service.dart';
import 'package:sanad_client/infrastructure/local_tools/workspace_tool_runtime_context.dart';
import 'package:sanad_client/infrastructure/mcp/mcp_service.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/fake_device_repository.dart';
import '../../helpers/fake_conversation_repository.dart';
import '../../helpers/fake_socket.dart';
import '../../helpers/fake_device_preferences_repository.dart';

void main() {
  const workspace = DeviceWorkspace(id: 'workspace-1', name: 'desktop-agent', path: '/repo');

  late FakeSanadSocketService socket;
  late FakeDeviceRepository agentRepository;
  late FakeDeviceClientRegistry agentClientRegistry;
  late TestDeviceCubit agentCubit;
  late FakeConversationRepository conversationRepository;
  late ConversationCacheStore conversationCacheStore;
  late ConversationCacheRepository conversationCacheRepository;
  late FakeDevicePreferencesRepository preferencesRepository;
  late SessionCubit sessionCubit;
  late _TestSessionMessagesCubit messagesCubit;
  late ConversationInputCubit inputCubit;
  late DeviceConfig agent;
  late DeviceCapabilitiesStore capabilitiesStore;
  late DeviceConnectionCoordinator resolver;
  late _FakeLocalToolRuntimeService localToolRuntime;
  late WorkspaceToolRuntimeContext workspaceRuntimeContext;

  setUp(() {
    socket = FakeSanadSocketService();
    socket.setConnected(true);
    socket.autoCapabilitiesPayload = const {
      'supports_workspaces': true,
      'workspace_required': true,
      'supports_workspace_selection': true,
      'local_tool_runtime_scope': 'workspace',
      'tool_protocol_version': 'tools.v2',
    };
    agentRepository = FakeDeviceRepository();
    agentClientRegistry = FakeDeviceClientRegistry();
    agentCubit = TestDeviceCubit(
      socketService: socket,
      agentRepository: agentRepository,
      agentClientRegistry: agentClientRegistry,
    );
    conversationRepository = FakeConversationRepository();
    conversationCacheStore = ConversationCacheStore();
    conversationCacheRepository = ConversationCacheRepository(
      cache: conversationCacheStore,
      transport: conversationRepository,
    );
    preferencesRepository = FakeDevicePreferencesRepository();
    resolver = createTestResolver(cloudSocket: socket, localSocket: socket);
    capabilitiesStore = DeviceCapabilitiesStore(resolver);
    localToolRuntime = _FakeLocalToolRuntimeService();
    workspaceRuntimeContext = WorkspaceToolRuntimeContext();
    agent = DeviceConfig(id: 'agent-1', name: 'Computer', isOnline: true);
    agentRepository.seedAgents([agent], activeAgentId: agent.id);
    conversationRepository.seedSessions(agent, [
      Session(
        id: 'session-1',
        title: 'Test Session',
        deviceId: agent.id,
        createdAt: DateTime.now(),
        updatedAt: DateTime.now(),
      ),
    ]);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));
    sessionCubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
    );
    messagesCubit = _TestSessionMessagesCubit(
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      conversationRepository: conversationRepository,
      conversationCacheRepository: conversationCacheRepository,
      preferencesRepository: preferencesRepository,
      capabilitiesStore: capabilitiesStore,
      localToolRuntime: localToolRuntime,
      workspaceRuntimeContext: workspaceRuntimeContext,
    );
    inputCubit = ConversationInputCubit(
      messagesCubit: messagesCubit,
      conversationCacheRepository: conversationCacheRepository,
    );
  });

  tearDown(() async {
    await inputCubit.close();
    await messagesCubit.close();
    await sessionCubit.close();
    await agentCubit.close();
    await conversationRepository.dispose();
    conversationCacheStore.dispose();
    resolver.dispose();
    socket.dispose();
  });

  test('mirrors processing and active session state from SessionMessagesCubit', () async {
    messagesCubit.emitState(const SessionMessagesState(isProcessing: true, activeSessionId: 'session-1'));
    await Future<void>.delayed(Duration.zero);

    expect(inputCubit.state.isProcessing, isTrue);
    expect(inputCubit.state.activeSessionId, 'session-1');
  });

  test('new users default to balanced thinking mode', () async {
    await Future<void>.delayed(Duration.zero);

    expect(inputCubit.state.nextMessageThinkingMode, SessionMessagesCubit.defaultThinkingMode);
    expect(
      preferencesRepository.getLastThinkingMode(agent.id),
      SessionMessagesCubit.defaultThinkingMode,
    );
  });

  test('model-scoped thinking leaves new users on provider default', () async {
    socket.autoCapabilitiesPayload = {
      'supports_workspaces': true,
      'workspace_required': true,
      'supports_workspace_selection': true,
      'local_tool_runtime_scope': 'workspace',
      'tool_protocol_version': 'tools.v2',
      'thinking_mode_source': 'model',
      'supports_thinking_mode_change': true,
      'thinking_modes_list': <String>[],
    };
    await capabilitiesStore.ensureFreshForAgent(agent, force: true);
    await preferencesRepository.clearPreferences(agent.id);
    await messagesCubit.close();
    messagesCubit = _TestSessionMessagesCubit(
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      conversationRepository: conversationRepository,
      conversationCacheRepository: conversationCacheRepository,
      preferencesRepository: preferencesRepository,
      capabilitiesStore: capabilitiesStore,
      localToolRuntime: localToolRuntime,
      workspaceRuntimeContext: workspaceRuntimeContext,
    );
    await inputCubit.close();
    inputCubit = ConversationInputCubit(
      messagesCubit: messagesCubit,
      conversationCacheRepository: conversationCacheRepository,
    );
    await Future<void>.delayed(Duration.zero);

    expect(inputCubit.state.nextMessageThinkingMode, isNull);
    expect(preferencesRepository.getLastThinkingMode(agent.id), isNull);
  });

  test('selectThinkingMode null clears model-scoped preference', () async {
    socket.autoCapabilitiesPayload = {
      'supports_workspaces': true,
      'workspace_required': true,
      'supports_workspace_selection': true,
      'local_tool_runtime_scope': 'workspace',
      'tool_protocol_version': 'tools.v2',
      'thinking_mode_source': 'model',
      'supports_thinking_mode_change': true,
    };
    await capabilitiesStore.ensureFreshForAgent(agent, force: true);
    messagesCubit.setNextMessagePreferences(thinkingMode: 'high');
    await Future<void>.delayed(Duration.zero);
    expect(inputCubit.state.nextMessageThinkingMode, 'high');

    await inputCubit.selectThinkingMode(
      scope: CapabilityValueScope.message,
      thinkingMode: null,
    );
    await Future<void>.delayed(Duration.zero);

    expect(inputCubit.state.nextMessageThinkingMode, isNull);
    expect(preferencesRepository.getLastThinkingMode(agent.id), isNull);
  });

  test('cache workspace creation updates the composer picker immediately', () async {
    final created = await conversationCacheRepository.createWorkspace(
      agent,
      path: '/new-workspace',
      name: 'New Workspace',
    );
    await Future<void>.delayed(Duration.zero);

    expect(created, isNotNull);
    expect(
      inputCubit.state.availableWorkspaces,
      contains(
        const DeviceWorkspace(
          id: '/new-workspace',
          name: 'New Workspace',
          path: '/new-workspace',
        ),
      ),
    );
  });

  test('sendMessage trims drafts and delegates non-empty text', () async {
    messagesCubit.emitState(
      const SessionMessagesState(
        requiresWorkspace: true,
        nextMessageProviderId: 'provider-1',
        nextMessageModel: 'model-1',
      ),
    );
    await Future<void>.delayed(Duration.zero);
    await inputCubit.selectModel(
      scope: CapabilityValueScope.message,
      providerId: 'provider-1',
      model: 'model-1',
    );
    inputCubit.selectWorkspace(workspace);
    await Future<void>.delayed(Duration.zero);

    await inputCubit.sendMessage('  hello  ');
    await inputCubit.sendMessage('   ');

    expect(conversationRepository.sentMessages, ['hello']);
  });

  test('accepted send clears its captured new-conversation scope, not another draft', () async {
    messagesCubit.emitState(
      const SessionMessagesState(nextMessageProviderId: 'provider-1', nextMessageModel: 'model-1'),
    );
    await Future<void>.delayed(Duration.zero);
    await inputCubit.selectModel(scope: CapabilityValueScope.message, providerId: 'provider-1', model: 'model-1');
    inputCubit.selectWorkspace(workspace);
    await Future<void>.delayed(Duration.zero);
    const capability = Capability(
      supportsAttachments: true,
      attachmentMaxFileBytes: 5 * 1024 * 1024,
      attachmentMaxFilesPerMessage: 4,
      attachmentMaxTotalBytesPerMessage: 20 * 1024 * 1024,
    );
    inputCubit.setDraftScope(deviceId: 'agent-1', sessionId: null);
    await inputCubit.addDraftAttachment(
      name: 'submitted.png',
      bytes: Uint8List.fromList([1, 2, 3]),
      source: DraftAttachmentSource.picker,
      capability: capability,
    );
    expect(inputCubit.state.draftAttachments, hasLength(1));
    messagesCubit.onSend = () async {
      inputCubit.setDraftScope(deviceId: 'agent-1', sessionId: 'created-session');
      await inputCubit.addDraftAttachment(
        name: 'unrelated.png',
        bytes: Uint8List.fromList([4, 5, 6]),
        source: DraftAttachmentSource.picker,
        capability: capability,
      );
      return true;
    };
    await inputCubit.sendMessage('inspect');
    expect(inputCubit.state.draftAttachments.single.name, 'unrelated.png');
    inputCubit.setDraftScope(deviceId: 'agent-1', sessionId: null);
    expect(inputCubit.state.draftAttachments, isEmpty);
    inputCubit.setDraftScope(deviceId: 'agent-1', sessionId: 'created-session');
    expect(inputCubit.state.draftAttachments.single.name, 'unrelated.png');
  });

  test('failed send preserves its captured scope and an unrelated draft', () async {
    messagesCubit.emitState(
      const SessionMessagesState(nextMessageProviderId: 'provider-1', nextMessageModel: 'model-1'),
    );
    await Future<void>.delayed(Duration.zero);
    await inputCubit.selectModel(scope: CapabilityValueScope.message, providerId: 'provider-1', model: 'model-1');
    inputCubit.selectWorkspace(workspace);
    await Future<void>.delayed(Duration.zero);
    const capability = Capability(
      supportsAttachments: true,
      attachmentMaxFileBytes: 5 * 1024 * 1024,
      attachmentMaxFilesPerMessage: 4,
      attachmentMaxTotalBytesPerMessage: 20 * 1024 * 1024,
    );
    inputCubit.setDraftScope(deviceId: 'agent-1', sessionId: null);
    await inputCubit.addDraftAttachment(
      name: 'submitted.png',
      bytes: Uint8List.fromList([1, 2, 3]),
      source: DraftAttachmentSource.picker,
      capability: capability,
    );
    expect(inputCubit.state.draftAttachments, hasLength(1));
    messagesCubit.onSend = () async {
      inputCubit.setDraftScope(deviceId: 'agent-1', sessionId: 'created-session');
      await inputCubit.addDraftAttachment(
        name: 'unrelated.png',
        bytes: Uint8List.fromList([4, 5, 6]),
        source: DraftAttachmentSource.picker,
        capability: capability,
      );
      return false;
    };
    await inputCubit.sendMessage('inspect');
    // The refusal keeps everything editable in the session that now owns the
    // text, so the submitted file is not stranded in the New scope.
    expect(
      inputCubit.state.draftAttachments.map((attachment) => attachment.name),
      ['unrelated.png', 'submitted.png'],
    );
    inputCubit.setDraftScope(deviceId: 'agent-1', sessionId: null);
    expect(inputCubit.state.draftAttachments, isEmpty);
  });

  test('paste, picker, and drop share admission before send', () async {
    messagesCubit.emitState(
      const SessionMessagesState(
        requiresWorkspace: true,
        nextMessageProviderId: 'provider-1',
        nextMessageModel: 'model-1',
      ),
    );
    await Future<void>.delayed(Duration.zero);
    await inputCubit.selectModel(
      scope: CapabilityValueScope.message,
      providerId: 'provider-1',
      model: 'model-1',
    );
    inputCubit.selectWorkspace(workspace);
    await Future<void>.delayed(Duration.zero);
    const capability = Capability(
      supportsAttachments: true,
      attachmentMaxFileBytes: 5 * 1024 * 1024,
      attachmentMaxFilesPerMessage: 4,
      attachmentMaxTotalBytesPerMessage: 20 * 1024 * 1024,
    );
    for (final entry in <(String, DraftAttachmentSource)>[
      ('paste.png', DraftAttachmentSource.paste),
      ('picker.txt', DraftAttachmentSource.picker),
      ('drop.bin', DraftAttachmentSource.drop),
    ]) {
      await inputCubit.addDraftAttachment(
        name: entry.$1,
        // Distinct content per source: identical bytes are one attachment.
        bytes: Uint8List.fromList([1, 2, 3 + entry.$2.index]),
        source: entry.$2,
        capability: capability,
      );
    }

    await inputCubit.sendMessage('inspect');

    expect(conversationRepository.sentMessages, ['inspect']);
    final admitted = conversationRepository.sentAttachmentRequests.single;
    expect(admitted.map((entry) => entry['name']), [
      'paste.png',
      'picker.txt',
      'drop.bin',
    ]);
    expect(admitted.map((entry) => entry['size_bytes']), everyElement(3));
    expect(admitted.map((entry) => entry['data_base64']), [
      for (final source in [DraftAttachmentSource.paste, DraftAttachmentSource.picker, DraftAttachmentSource.drop])
        base64Encode([1, 2, 3 + source.index]),
    ]);
    expect(
      admitted.map((entry) => entry['sha256']),
      everyElement(hasLength(64)),
    );
    expect(
      inputCubit.state.draftAttachments,
      hasLength(3),
      reason: 'dispatch is not acceptance: the previews stay until the draft clears',
    );
  });

  test('failed attachment admission retains the draft and does not send', () async {
    conversationRepository.failAttachmentAdmission = true;
    messagesCubit.emitState(
      const SessionMessagesState(
        requiresWorkspace: true,
        nextMessageProviderId: 'provider-1',
        nextMessageModel: 'model-1',
      ),
    );
    await Future<void>.delayed(Duration.zero);
    await inputCubit.selectModel(
      scope: CapabilityValueScope.message,
      providerId: 'provider-1',
      model: 'model-1',
    );
    inputCubit.selectWorkspace(workspace);
    await Future<void>.delayed(Duration.zero);
    await inputCubit.addDraftAttachment(
      name: 'pixel.png',
      bytes: Uint8List.fromList(const [1, 2, 3]),
      source: DraftAttachmentSource.drop,
      capability: const Capability(
        supportsAttachments: true,
        attachmentMaxFileBytes: 5 * 1024 * 1024,
        attachmentMaxFilesPerMessage: 4,
        attachmentMaxTotalBytesPerMessage: 20 * 1024 * 1024,
      ),
    );

    await inputCubit.sendMessage('inspect');

    expect(conversationRepository.sentMessages, isEmpty);
    expect(inputCubit.state.draftAttachments, hasLength(1));
    expect(messagesCubit.state.error, contains('Attachment admission failed'));
  });

  test('message-scoped model and thinking selections are sent with the next user message', () async {
    messagesCubit.emitState(const SessionMessagesState(requiresWorkspace: true));
    await Future<void>.delayed(Duration.zero);
    inputCubit.selectWorkspace(workspace);
    await Future<void>.delayed(Duration.zero);

    await inputCubit.selectModel(
      scope: CapabilityValueScope.message,
      providerId: 'provider-1',
      model: 'gpt-4o',
    );
    await inputCubit.selectThinkingMode(scope: CapabilityValueScope.message, thinkingMode: 'precise');
    await inputCubit.sendMessage('hello');

    expect(conversationRepository.sentMessageRequests.single, {
      'device_id': agent.id,
      'session_id': 'session-1',
      'workspace_id': 'workspace-1',
      'message': 'hello',
      'context': null,
      'model': 'gpt-4o',
      'thinking_mode': 'precise',
      'intent': 'auto',
    });
  });

  test('first message creates a session with workspace_id before think', () async {
    messagesCubit.emitState(
      const SessionMessagesState(
        requiresWorkspace: true,
        nextMessageProviderId: 'provider-1',
        nextMessageModel: 'model-1',
      ),
    );
    await Future<void>.delayed(Duration.zero);
    await inputCubit.selectModel(
      scope: CapabilityValueScope.message,
      providerId: 'provider-1',
      model: 'model-1',
    );
    inputCubit.selectWorkspace(workspace);
    await Future<void>.delayed(Duration.zero);

    await inputCubit.sendMessage('hello');

    expect(conversationRepository.createdSessionRequests.single, {
      'device_id': agent.id,
      'title': 'hello',
      'title_is_placeholder': true,
      'workspace_id': 'workspace-1',
      'provider_id': 'provider-1',
      'model': 'model-1',
      'thinking_mode': SessionMessagesCubit.defaultThinkingMode,
    });
    expect(conversationRepository.sentMessageRequests.single['session_id'], 'session-1');
    expect(
      conversationRepository.loadedHistorySessionIds,
      isEmpty,
      reason: 'Fresh sessions should not trigger immediate history hydration before the first turn persists.',
    );
  });

  test('session-scoped model changes update the active session immediately', () async {
    final selectedSession = Session(
      id: 'session-1',
      title: 'Test Session',
      deviceId: agent.id,
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
    );
    await sessionCubit.selectSession(selectedSession);
    await Future<void>.delayed(Duration.zero);

    await inputCubit.selectModel(scope: CapabilityValueScope.session, model: 'gpt-4o');

    expect(conversationRepository.updatedSessionPreferences.single, {
      'device_id': agent.id,
      'session_id': 'session-1',
      'provider_id': null,
      'model': 'gpt-4o',
      'thinking_mode': null,
    });
  });

  test('mirrors next message preferences from SessionMessagesCubit', () async {
    messagesCubit.setNextMessagePreferences(model: 'gpt-4o', thinkingMode: 'balanced');
    await Future<void>.delayed(Duration.zero);

    expect(inputCubit.state.nextMessageModel, 'gpt-4o');
    expect(inputCubit.state.nextMessageThinkingMode, 'balanced');
  });

  test('mirrors runtime notice from SessionMessagesCubit', () async {
    const notice = RuntimeNotice(
      sessionId: 'session-1',
      requestId: 'req-1',
      status: 'waiting',
      reason: 'provider_rate_limit',
      title: 'NVIDIA NIM rate limit reached',
      retryAfterMs: 24000,
      requestsPerMinuteLimit: 38,
      actions: ['stop', 'continue_with_provider'],
    );

    final selectedSession = Session(
      id: 'session-1',
      title: 'Test Session',
      deviceId: agent.id,
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
    );
    await sessionCubit.selectSession(selectedSession);
    conversationRepository.setRuntimeNotice(agent, notice);
    await Future<void>.delayed(Duration.zero);

    expect(inputCubit.state.runtimeNotice, notice);
  });

  test('retryRuntimeNotice delegates to the repository', () async {
    const notice = RuntimeNotice(
      sessionId: 'session-1',
      requestId: 'req-1',
      status: 'blocked',
      reason: 'network_error',
      title: 'Connection failed',
      actions: ['retry'],
    );

    messagesCubit.emitState(const SessionMessagesState().copyWith(runtimeNotice: notice));
    await Future<void>.delayed(Duration.zero);

    await inputCubit.retryRuntimeNotice();

    expect(
      conversationRepository.retriedRuntimeNotices.single,
      {
        'device_id': agent.id,
        'session_id': 'session-1',
        'request_id': 'req-1',
        'provider_instance_id': null,
        'model_id': null,
      },
    );
  });

  test('retryRuntimeNotice uses the current UI provider/model route', () async {
    const notice = RuntimeNotice(
      sessionId: 'session-1',
      requestId: 'req-2',
      status: 'waiting',
      reason: 'provider_rate_limit',
      title: 'Rate limit reached',
      actions: ['retry'],
    );

    messagesCubit.emitState(
      const SessionMessagesState().copyWith(
        runtimeNotice: notice,
        nextMessageProviderId: 'provider-new',
        nextMessageModel: 'glm-5.2',
      ),
    );
    await Future<void>.delayed(Duration.zero);

    await inputCubit.retryRuntimeNotice();

    expect(
      conversationRepository.retriedRuntimeNotices.single,
      {
        'device_id': agent.id,
        'session_id': 'session-1',
        'request_id': 'req-2',
        'provider_instance_id': 'provider-new',
        'model_id': 'glm-5.2',
      },
    );
  });

  test('continueWithProvider delegates to the repository with an atomic provider/model route', () async {
    const notice = RuntimeNotice(
      sessionId: 'session-1',
      requestId: 'req-9',
      status: 'waiting',
      reason: 'provider_rate_limit',
      title: 'Rate limit reached',
      actions: ['continue_with_provider'],
    );

    messagesCubit.emitState(const SessionMessagesState().copyWith(runtimeNotice: notice));
    await Future<void>.delayed(Duration.zero);

    await inputCubit.continueWithProvider(
      providerInstanceId: 'provider-2',
      modelId: 'glm-5.2',
    );
    await Future<void>.delayed(Duration.zero);

    expect(
      conversationRepository.continuedRuntimeNotices.single,
      {
        'device_id': agent.id,
        'session_id': 'session-1',
        'provider_instance_id': 'provider-2',
        'request_id': 'req-9',
        'model_id': 'glm-5.2',
      },
    );
    expect(inputCubit.state.nextMessageProviderId, isNull);
    expect(inputCubit.state.nextMessageModel, isNull);
    expect(inputCubit.state.confirmedNextMessageProviderId, isNull);
    expect(inputCubit.state.confirmedNextMessageModel, isNull);
    expect(inputCubit.state.pendingNextMessageProviderId, 'provider-2');
    expect(inputCubit.state.pendingNextMessageModel, 'glm-5.2');
  });

  test('updates the visible route from the daemon-confirmed session_preferences_updated event', () async {
    final selectedSession = Session(
      id: 'session-1',
      title: 'Test Session',
      deviceId: agent.id,
      model: 'old-model',
      modelProvider: 'old-provider',
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
    );
    conversationRepository.seedSessions(agent, [selectedSession]);
    await sessionCubit.selectSession(selectedSession);
    await Future<void>.delayed(Duration.zero);

    conversationRepository.setRouteSnapshots(agent, {
      'session-1': _route(
        provider: 'new-provider',
        model: 'new-model',
        revision: 2,
      ),
    });
    await Future<void>.delayed(Duration.zero);

    expect(inputCubit.state.nextMessageProviderId, 'new-provider');
    expect(inputCubit.state.nextMessageModel, 'new-model');
    expect(inputCubit.state.confirmedNextMessageProviderId, 'new-provider');
    expect(inputCubit.state.confirmedNextMessageModel, 'new-model');
    expect(inputCubit.state.pendingNextMessageProviderId, isNull);
    expect(inputCubit.state.pendingNextMessageModel, isNull);
  });

  test(
    'repeated authoritative revision repairs a missing local provider route',
    () async {
      final selectedSession = Session(
        id: 'session-1',
        title: 'Test Session',
        deviceId: agent.id,
        model: 'model-1',
        modelProvider: 'provider-1',
        routeRevision: 2,
        createdAt: DateTime.now(),
        updatedAt: DateTime.now(),
      );
      conversationRepository.seedSessions(agent, [selectedSession]);
      await sessionCubit.selectSession(selectedSession);
      conversationRepository.setRouteSnapshots(agent, {
        'session-1': _route(
          provider: 'provider-1',
          model: 'model-1',
          revision: 2,
        ),
      });
      await Future<void>.delayed(Duration.zero);

      messagesCubit.replaceNextMessagePreferences(model: 'model-1');
      await Future<void>.delayed(Duration.zero);
      expect(inputCubit.state.nextMessageProviderId, isNull);

      conversationRepository.setRouteSnapshots(agent, {
        'session-1': _route(
          provider: 'provider-1',
          model: 'model-1',
          revision: 2,
        ),
      });
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      expect(inputCubit.state.nextMessageProviderId, 'provider-1');
      expect(inputCubit.state.nextMessageModel, 'model-1');
    },
  );

  test('restoring a provider-less draft route keeps the device route', () async {
    messagesCubit.setNextMessagePreferences(
      providerId: 'provider-go',
      model: 'glm-5.2',
      thinkingMode: 'max',
    );
    await Future<void>.delayed(Duration.zero);

    inputCubit.restoreNewConversationPreferences(
      providerId: null,
      model: 'deepseek-v4.1-flash',
      thinkingMode: 'low',
    );
    await Future<void>.delayed(Duration.zero);

    expect(inputCubit.state.nextMessageProviderId, 'provider-go');
    expect(inputCubit.state.nextMessageModel, 'glm-5.2');
    expect(inputCubit.state.nextMessageThinkingMode, 'max');

    inputCubit.restoreNewConversationPreferences(
      providerId: 'provider-other',
      model: 'model-other',
      thinkingMode: 'low',
    );
    await Future<void>.delayed(Duration.zero);

    expect(inputCubit.state.nextMessageProviderId, 'provider-other');
    expect(inputCubit.state.nextMessageModel, 'model-other');
    expect(inputCubit.state.nextMessageThinkingMode, 'low');
  });

  test('daemon rejection keeps the confirmed route instead of locking in the pending selection', () async {
    final selectedSession = Session(
      id: 'session-1',
      title: 'Test Session',
      deviceId: agent.id,
      model: 'old-model',
      modelProvider: 'old-provider',
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
    );
    conversationRepository.seedSessions(agent, [selectedSession]);
    await sessionCubit.selectSession(selectedSession);
    await Future<void>.delayed(Duration.zero);

    messagesCubit.emitState(
      messagesCubit.state.copyWith(
        activeSessionId: 'session-1',
        runtimeNotice: const RuntimeNotice(
          sessionId: 'session-1',
          requestId: 'req-reject',
          status: 'blocked',
          reason: 'provider_rate_limit',
          title: 'Waiting',
          actions: ['continue_with_provider'],
        ),
      ),
    );
    await Future<void>.delayed(Duration.zero);

    await inputCubit.continueWithProvider(
      providerInstanceId: 'candidate-provider',
      modelId: 'candidate-model',
    );
    await Future<void>.delayed(Duration.zero);
    expect(inputCubit.state.nextMessageProviderId, 'old-provider');
    expect(inputCubit.state.confirmedNextMessageProviderId, 'old-provider');
    expect(inputCubit.state.pendingNextMessageProviderId, 'candidate-provider');

    conversationRepository.setRouteSnapshots(agent, {
      'session-1': _route(
        provider: 'old-provider',
        model: 'old-model',
        revision: 2,
      ),
    });
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);

    expect(inputCubit.state.nextMessageProviderId, 'old-provider');
    expect(inputCubit.state.nextMessageModel, 'old-model');
    expect(inputCubit.state.pendingNextMessageProviderId, isNull);
    expect(inputCubit.state.pendingNextMessageModel, isNull);
  });

  test('blocks sending when a workspace is required but not selected', () async {
    messagesCubit.emitState(
      const SessionMessagesState(
        requiresWorkspace: true,
        nextMessageProviderId: 'provider-1',
        nextMessageModel: 'model-1',
      ),
    );
    await Future<void>.delayed(Duration.zero);
    await inputCubit.selectModel(
      scope: CapabilityValueScope.message,
      providerId: 'provider-1',
      model: 'model-1',
    );

    await inputCubit.sendMessage('hello');

    expect(conversationRepository.sentMessages, isEmpty);
    expect(inputCubit.state.error, contains('Select a workspace'));
  });

  test('blocks sending when provider or model selection is missing', () async {
    messagesCubit.emitState(const SessionMessagesState());
    await Future<void>.delayed(Duration.zero);

    await inputCubit.sendMessage('hello');

    expect(conversationRepository.createdSessionRequests, isEmpty);
    expect(conversationRepository.sentMessages, isEmpty);
    expect(
      inputCubit.state.error,
      ConversationInputCubit.missingProviderModelError,
    );
  });

  test('blocks sending while a permission request is pending', () async {
    final session = Session(
      id: 'session-1',
      title: 'Test Session',
      deviceId: agent.id,
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
    );
    await sessionCubit.selectSession(session);
    await Future<void>.delayed(Duration.zero);

    conversationRepository.setPendingSuspendedRequest(
      agent,
      const DeviceSuspendedRequest(
        requestId: 'permission-1',
        sessionId: 'session-1',
        toolName: 'shell_execute',
        permissionClass: 'shell_execution',
        scope: 'workspace',
        workspaceId: 'workspace-1',
        workspaceName: 'desktop-agent',
        workspacePath: '/repo',
        toolInput: {'command': 'echo hello'},
        tool: {'name': 'shell_execute'},
      ),
    );
    await Future<void>.delayed(Duration.zero);

    await inputCubit.sendMessage('hello');

    expect(conversationRepository.sentMessages, isEmpty);
    expect(inputCubit.state.error, contains('Resolve the pending clarifying question or permission request'));
  });

  test('approvePendingSuspendedRequest delegates to the repository', () async {
    final request = const DeviceSuspendedRequest(
      requestId: 'permission-1',
      sessionId: 'session-1',
      toolName: 'shell_execute',
      permissionClass: 'shell_execution',
      scope: 'workspace',
      workspaceId: 'workspace-1',
      workspaceName: 'desktop-agent',
      workspacePath: '/repo',
      toolInput: {'command': 'echo hello'},
      tool: {'name': 'shell_execute'},
    );

    await inputCubit.approvePendingSuspendedRequest(request: request, scope: 'session');

    expect(conversationRepository.permissionResponses.single, {
      'device_id': agent.id,
      'request_id': 'permission-1',
      'allow': 'true',
      'scope': 'session',
      'comment': null,
      'answer': null,
    });
  });

  test('mirrors workspace selection from SessionMessagesCubit', () async {
    messagesCubit.emitState(const SessionMessagesState(requiresWorkspace: true, availableWorkspaces: [workspace]));
    await Future<void>.delayed(Duration.zero);
    inputCubit.selectWorkspace(workspace);
    await Future<void>.delayed(Duration.zero);

    expect(inputCubit.state.requiresWorkspace, isTrue);
    expect(inputCubit.state.selectedWorkspace, workspace);
  });

  test('searchSlashCommands delegates to the active agent with the selected workspace id', () async {
    conversationRepository.slashCommandResults = const [
      SlashCommandEntry(sourceId: 'skill', command: 'review', insertText: 'review'),
    ];
    inputCubit.selectWorkspace(workspace);
    await Future<void>.delayed(Duration.zero);

    final results = await inputCubit.searchSlashCommands(query: 'rev');

    expect(results.map((entry) => entry.command), ['review']);
    expect(conversationRepository.slashCommandSearchRequests.single, {
      'device_id': agent.id,
      'query': 'rev',
      'workspace_id': workspace.id,
    });
  });

  test('browseWorkspaceTree delegates to the active agent runtime query', () async {
    conversationRepository.workspaceTreeSnapshot = const WorkspaceTreeSnapshot(
      workspaceId: '/repo',
      rootPath: '/repo',
      path: '/repo/apps',
      parentPath: '/repo',
      entries: [
        WorkspaceTreeEntry(
          name: 'sanad-client',
          path: '/repo/apps/sanad-client',
          relativePath: 'apps/sanad-client',
          isDirectory: true,
        ),
      ],
      truncated: false,
    );

    final snapshot = await inputCubit.browseWorkspaceTree(path: '/repo/apps');

    expect(snapshot.path, '/repo/apps');
    expect(snapshot.entries.single.name, 'sanad-client');
    expect(conversationRepository.browseWorkspaceTreeRequests.single, {
      'device_id': agent.id,
      'workspace_id': null,
      'path': '/repo/apps',
    });
  });

  test('selecting a workspace re-registers local tools for that workspace', () async {
    inputCubit.selectWorkspace(workspace);
    await Future<void>.delayed(Duration.zero);

    expect(localToolRuntime.broadcastRequests.single, {
      'workspace_id': 'workspace-1',
    });
  });

  test('selecting a workspace updates the local runtime workspace context', () async {
    inputCubit.selectWorkspace(workspace);
    await Future<void>.delayed(Duration.zero);

    expect(workspaceRuntimeContext.activeWorkspace, workspace);
  });

  test('setting workspace permission mode persists it locally and updates state', () async {
    final tempDir = await Directory.systemTemp.createTemp('workspace-permission-mode-');
    addTearDown(() => tempDir.delete(recursive: true));
    final tempWorkspace = DeviceWorkspace(id: 'workspace-temp', name: 'temp', path: tempDir.path);

    conversationRepository.seededWorkspacePolicies[tempDir.path] = const WorkspacePolicy(
      permissionMode: WorkspacePermissionMode.defaultMode,
    );

    // Wait for the agent to become active in agentCubit and propagate to messagesCubit
    if (agentCubit.state is! DeviceActive) {
      await agentCubit.stream.firstWhere((s) => s is DeviceActive);
    }
    for (int i = 0; i < 10; i++) {
      await Future<void>.delayed(Duration.zero);
    }

    inputCubit.selectWorkspace(tempWorkspace);

    // Wait for initial workspace policy load to complete
    if (messagesCubit.state.isLoadingPermissionMode) {
      await messagesCubit.stream.firstWhere((s) => !s.isLoadingPermissionMode);
    }
    // Yield microtasks to let any pending queue clear
    await Future<void>.delayed(Duration.zero);

    await inputCubit.setWorkspacePermissionMode(WorkspacePermissionMode.fullAccess);
    // Yield to let inputCubit process the stream event from messagesCubit
    await Future<void>.delayed(Duration.zero);

    expect(conversationRepository.setPermissionModeRequests.length, 1);
    expect(conversationRepository.setPermissionModeRequests.first['mode'], WorkspacePermissionMode.fullAccess);
    expect(inputCubit.state.permissionMode, WorkspacePermissionMode.fullAccess);
  });

  test('stop delegates to SessionMessagesCubit repository flow', () async {
    messagesCubit.emitState(const SessionMessagesState(activeSessionId: 'session-1'));
    await inputCubit.stop();

    expect(conversationRepository.stopCalls, 1);
    expect(conversationRepository.stoppedSessionIds, ['session-1']);
  });

  test('stop during waiting remains event-driven and does not clear the local notice optimistically', () async {
    final selectedSession = Session(
      id: 'session-1',
      title: 'Test Session',
      deviceId: agent.id,
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
    );
    await sessionCubit.selectSession(selectedSession);
    conversationRepository.setRuntimeNotice(
      agent,
      const RuntimeNotice(
        sessionId: 'session-1',
        requestId: 'req-stop',
        status: 'waiting',
        reason: 'provider_rate_limit',
        title: 'Waiting',
        actions: ['stop'],
      ),
    );
    await Future<void>.delayed(Duration.zero);

    await inputCubit.stop();

    expect(conversationRepository.stopCalls, 1);
    expect(inputCubit.state.runtimeNotice?.status, 'waiting');
  });

  test('persists provider, model, and thinking mode when changed', () async {
    await inputCubit.selectModel(
      scope: CapabilityValueScope.message,
      providerId: 'provider-1',
      model: 'gpt-4o',
    );
    await inputCubit.selectThinkingMode(scope: CapabilityValueScope.message, thinkingMode: 'precise');

    expect(preferencesRepository.getLastProvider(agent.id), 'provider-1');
    expect(preferencesRepository.getLastModel(agent.id), 'gpt-4o');
    expect(preferencesRepository.getLastThinkingMode(agent.id), 'precise');
  });

  test('restores provider, model, and thinking mode from preferences on agent subscription', () async {
    // 1. Save some preferences first
    await preferencesRepository.setLastProvider(agent.id, 'provider-1');
    await preferencesRepository.setLastModel(agent.id, 'claude-3-opus');
    await preferencesRepository.setLastThinkingMode(agent.id, 'deep');

    // 2. Re-subscribe to agent by re-initializing the cubit (simulating fresh start)
    final newMessagesCubit = _TestSessionMessagesCubit(
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      conversationRepository: conversationRepository,
      preferencesRepository: preferencesRepository,
      capabilitiesStore: capabilitiesStore,
      localToolRuntime: localToolRuntime,
      workspaceRuntimeContext: workspaceRuntimeContext,
    );
    final newInputCubit = ConversationInputCubit(messagesCubit: newMessagesCubit);

    // Wait for the async loading in initState of Cubit or subscriptions
    await Future<void>.delayed(Duration.zero);

    expect(newInputCubit.state.nextMessageProviderId, 'provider-1');
    expect(newInputCubit.state.nextMessageModel, 'claude-3-opus');
    expect(newInputCubit.state.nextMessageThinkingMode, 'deep');

    await newInputCubit.close();
    await newMessagesCubit.close();
  });

  test(
    'restored identity-only session keeps the persisted provider route',
    () async {
      final restoredSession = Session(
        id: 'session-restored',
        title: 'Loading...',
        deviceId: agent.id,
        createdAt: DateTime.now(),
        updatedAt: DateTime.now(),
      );
      await sessionCubit.selectSession(restoredSession);
      await preferencesRepository.setLastProvider(agent.id, 'provider-1');
      await preferencesRepository.setLastModel(agent.id, 'claude-3-opus');

      final restartedMessagesCubit = _TestSessionMessagesCubit(
        agentCubit: agentCubit,
        sessionCubit: sessionCubit,
        conversationRepository: conversationRepository,
        preferencesRepository: preferencesRepository,
        capabilitiesStore: capabilitiesStore,
        localToolRuntime: localToolRuntime,
        workspaceRuntimeContext: workspaceRuntimeContext,
      );
      final restartedInputCubit = ConversationInputCubit(
        messagesCubit: restartedMessagesCubit,
      );
      await Future<void>.delayed(Duration.zero);

      expect(restartedInputCubit.state.nextMessageProviderId, 'provider-1');
      expect(restartedInputCubit.state.nextMessageModel, 'claude-3-opus');

      await restartedInputCubit.close();
      await restartedMessagesCubit.close();
    },
  );

  test(
    'restored identity-only session adopts its stored thinking pick once the authoritative summary arrives',
    () async {
      // Client restart: the device preference holds a pick made on another
      // conversation, while this conversation stored an explicit `max`.
      await preferencesRepository.setLastProvider(agent.id, 'go-1');
      await preferencesRepository.setLastModel(agent.id, 'glm-5.2');
      await preferencesRepository.setLastThinkingMode(agent.id, 'high');
      final now = DateTime.now();
      await sessionCubit.selectSession(
        Session(id: 'session-glm', title: 'Loading...', deviceId: agent.id, createdAt: now, updatedAt: now),
      );

      final restartedMessagesCubit = _TestSessionMessagesCubit(
        agentCubit: agentCubit,
        sessionCubit: sessionCubit,
        conversationRepository: conversationRepository,
        preferencesRepository: preferencesRepository,
        capabilitiesStore: capabilitiesStore,
        localToolRuntime: localToolRuntime,
        workspaceRuntimeContext: workspaceRuntimeContext,
      );
      final restartedInputCubit = ConversationInputCubit(messagesCubit: restartedMessagesCubit);
      await Future<void>.delayed(Duration.zero);

      await sessionCubit.selectSession(
        Session(
          id: 'session-glm',
          title: 'GLM conversation',
          deviceId: agent.id,
          createdAt: now,
          updatedAt: now,
          modelProvider: 'go-1',
          model: 'glm-5.2',
          routeRevision: 3,
          thinkingMode: 'max',
        ),
      );
      await Future<void>.delayed(Duration.zero);

      expect(restartedInputCubit.state.nextMessageThinkingMode, 'max');
      // Adopting the stored pick is not a user choice: no device write.
      expect(preferencesRepository.getLastThinkingMode(agent.id), 'high');

      await restartedInputCubit.close();
      await restartedMessagesCubit.close();
    },
  );

  test('authoritative readiness repairs a provider-only route', () async {
    messagesCubit.setNextMessagePreferences(providerId: 'provider-partial');
    await Future<void>.delayed(Duration.zero);

    inputCubit.initializeProviderSelection(
      providerId: 'provider-default',
      model: 'model-default',
    );
    await Future<void>.delayed(Duration.zero);

    expect(inputCubit.state.nextMessageProviderId, 'provider-default');
    expect(inputCubit.state.nextMessageModel, 'model-default');
  });

  test('initializes an empty provider route once from authoritative readiness', () async {
    inputCubit.initializeProviderSelection(
      providerId: 'provider-default',
      model: 'model-default',
    );
    await Future<void>.delayed(Duration.zero);

    expect(inputCubit.state.nextMessageProviderId, 'provider-default');
    expect(inputCubit.state.nextMessageModel, 'model-default');
    expect(preferencesRepository.getLastProvider(agent.id), 'provider-default');
    expect(preferencesRepository.getLastModel(agent.id), 'model-default');

    inputCubit.initializeProviderSelection(
      providerId: 'provider-other',
      model: 'model-other',
    );
    await Future<void>.delayed(Duration.zero);

    expect(inputCubit.state.nextMessageProviderId, 'provider-default');
    expect(inputCubit.state.nextMessageModel, 'model-default');

    inputCubit.initializeProviderSelection(
      providerId: 'provider-reconfigured',
      model: 'model-reconfigured',
      replaceExisting: true,
    );
    await Future<void>.delayed(Duration.zero);

    expect(inputCubit.state.nextMessageProviderId, 'provider-reconfigured');
    expect(inputCubit.state.nextMessageModel, 'model-reconfigured');
    expect(
      preferencesRepository.getLastProvider(agent.id),
      'provider-reconfigured',
    );
    expect(
      preferencesRepository.getLastModel(agent.id),
      'model-reconfigured',
    );
  });

  group('draft attachment error is transient feedback (114 live defect)', () {
    const capability = Capability(
      supportsAttachments: true,
      attachmentMaxFileBytes: 5 * 1024 * 1024,
      attachmentMaxFilesPerMessage: 4,
      attachmentMaxTotalBytesPerMessage: 20 * 1024 * 1024,
    );

    Future<void> addOversized() => inputCubit.addDraftAttachment(
      name: 'huge.png',
      bytes: Uint8List(5 * 1024 * 1024 + 1),
      source: DraftAttachmentSource.picker,
      capability: capability,
    );

    Future<void> addValid([String name = 'small.png']) => inputCubit.addDraftAttachment(
      name: name,
      bytes: Uint8List.fromList(const [1, 2, 3]),
      source: DraftAttachmentSource.picker,
      capability: capability,
    );

    Future<void> readyRoute() async {
      messagesCubit.emitState(
        const SessionMessagesState(nextMessageProviderId: 'provider-1', nextMessageModel: 'model-1'),
      );
      await Future<void>.delayed(Duration.zero);
      await inputCubit.selectModel(scope: CapabilityValueScope.message, providerId: 'provider-1', model: 'model-1');
      inputCubit.selectWorkspace(workspace);
      await Future<void>.delayed(Duration.zero);
    }

    test('user repro: oversized add, remove another attachment, switch away and back, error stays gone', () async {
      inputCubit.setDraftScope(deviceId: 'agent-1', sessionId: 'session-a');
      await addValid();
      await addOversized();
      expect(inputCubit.state.attachmentError, isNotNull);

      inputCubit.removeDraftAttachment(inputCubit.state.draftAttachments.single.id);
      expect(inputCubit.state.attachmentError, isNull);

      inputCubit.setDraftScope(deviceId: 'agent-1', sessionId: 'session-b');
      inputCubit.setDraftScope(deviceId: 'agent-1', sessionId: 'session-a');
      expect(inputCubit.state.attachmentError, isNull);
    });

    test('switching sessions clears the error and never restores it from the draft cache', () async {
      inputCubit.setDraftScope(deviceId: 'agent-1', sessionId: 'session-a');
      await addValid();
      await addOversized();
      expect(inputCubit.state.attachmentError, isNotNull);

      inputCubit.setDraftScope(deviceId: 'agent-1', sessionId: 'session-b');
      expect(inputCubit.state.attachmentError, isNull);

      inputCubit.setDraftScope(deviceId: 'agent-1', sessionId: 'session-a');
      expect(inputCubit.state.attachmentError, isNull, reason: 'the error is not part of the draft');
      expect(inputCubit.state.draftAttachments, hasLength(1), reason: 'the attachments themselves are restored');
    });

    test('the next successful add clears it', () async {
      await addOversized();
      expect(inputCubit.state.attachmentError, isNotNull);
      await addValid();
      expect(inputCubit.state.attachmentError, isNull);
    });

    test('a text-only send clears it', () async {
      await readyRoute();
      inputCubit.setDraftScope(deviceId: 'agent-1', sessionId: null);
      await addOversized();
      expect(inputCubit.state.attachmentError, isNotNull);

      await inputCubit.sendMessage('hello');
      expect(conversationRepository.sentMessages, ['hello']);
      expect(inputCubit.state.attachmentError, isNull);
    });

    Future<void> lunaRoute() async {
      messagesCubit.emitState(
        const SessionMessagesState(nextMessageProviderId: 'openai-codex', nextMessageModel: 'gpt-6-luna'),
      );
      await Future<void>.delayed(Duration.zero);
      await inputCubit.selectModel(
        scope: CapabilityValueScope.message,
        providerId: 'openai-codex',
        model: 'gpt-6-luna',
      );
      inputCubit.selectWorkspace(workspace);
      await Future<void>.delayed(Duration.zero);
    }

    Future<void> addMix() async {
      for (final (name, bytes) in [
        ('My (1) [v2].pdf', const [0x25, 0x50, 0x44, 0x46]),
        ('photo114.heic', const [0, 0, 0, 0x18, 0x66, 0x74, 0x79, 0x70]),
        ('img114_blue.png', const [0x89, 0x50, 0x4E, 0x47]),
      ]) {
        await inputCubit.addDraftAttachment(
          name: name,
          bytes: Uint8List.fromList(bytes),
          source: DraftAttachmentSource.paste,
          capability: capability,
        );
      }
    }

    test('PDF+HEIC+PNG on a luna-like route is handed to the agent, never refused in the client (114 D4)', () async {
      await lunaRoute();
      inputCubit.setDraftScope(deviceId: agent.id, sessionId: null);
      await addMix();

      await inputCubit.sendMessage('describe these');

      expect(conversationRepository.sentAttachmentRequests.single.map((item) => item['name']), [
        'My (1) [v2].pdf',
        'photo114.heic',
        'img114_blue.png',
      ]);
      expect(inputCubit.state.attachmentError, isNull);
    });

    test('a failed attachment send shows a reason and keeps the draft (114 D4)', () async {
      await lunaRoute();
      inputCubit.setDraftScope(deviceId: agent.id, sessionId: 'existing-session');
      await addMix();
      conversationRepository.failAttachmentAdmission = true;

      await inputCubit.sendMessage('describe these');

      expect(conversationRepository.sentAttachmentRequests, hasLength(1));
      expect(inputCubit.state.attachmentError, isNotNull, reason: 'a refused send is never silent');
      expect(inputCubit.state.draftAttachments, hasLength(3), reason: 'the draft is kept for a retry');
    });

    test('a refused first send in a new conversation moves its attachments with the text (114 D2)', () async {
      await lunaRoute();
      inputCubit.setDraftScope(deviceId: agent.id, sessionId: null);
      await addMix();
      conversationRepository.failAttachmentAdmission = true;

      await inputCubit.sendMessage('describe these');

      final created = messagesCubit.state.activeSessionId;
      expect(created, isNotNull, reason: 'the first send created the session and moved the text there');
      // The composer follows the created session.
      inputCubit.setDraftScope(deviceId: agent.id, sessionId: created);
      expect(inputCubit.state.draftAttachments, hasLength(3), reason: 'attachments travel with the text');

      inputCubit.setDraftScope(deviceId: agent.id, sessionId: null);
      expect(
        inputCubit.state.draftAttachments,
        isEmpty,
        reason: 'nothing submitted may reappear in the next new conversation',
      );
    });

    test('the move also holds when the composer already switched to the created session (114 D2)', () async {
      await lunaRoute();
      inputCubit.setDraftScope(deviceId: agent.id, sessionId: null);
      await addMix();
      // Admission completes only after the composer followed the new session.
      final admissionGate = Completer<void>();
      conversationRepository.beforeAttachmentAdmission = () => admissionGate.future;
      conversationRepository.failAttachmentAdmission = true;
      final follow = messagesCubit.stream.listen((state) {
        final created = state.activeSessionId;
        if (created != null && !admissionGate.isCompleted) {
          inputCubit.setDraftScope(deviceId: agent.id, sessionId: created);
          admissionGate.complete();
        }
      });
      addTearDown(follow.cancel);

      await inputCubit.sendMessage('describe these');

      final created = messagesCubit.state.activeSessionId!;
      expect(inputCubit.state.draftAttachments, hasLength(3), reason: 'shown in the created session composer');
      inputCubit.setDraftScope(deviceId: agent.id, sessionId: null);
      expect(inputCubit.state.draftAttachments, isEmpty);
      inputCubit.setDraftScope(deviceId: agent.id, sessionId: created);
      expect(inputCubit.state.draftAttachments, hasLength(3));
    });

    test('pasting the same file twice keeps one attachment in the draft (114 minor)', () async {
      inputCubit.setDraftScope(deviceId: agent.id, sessionId: 'session-a');
      await addValid('img114_red.png');
      await addValid('img114_red.png');
      await addValid('renamed-copy.png');
      expect(inputCubit.state.draftAttachments, hasLength(1), reason: 'identical bytes are one attachment');

      await inputCubit.addDraftAttachment(
        name: 'other.png',
        bytes: Uint8List.fromList(const [9, 9, 9]),
        source: DraftAttachmentSource.paste,
        capability: capability,
      );
      expect(inputCubit.state.draftAttachments, hasLength(2));
    });

    test('an explicit dismiss clears it', () async {
      await addOversized();
      inputCubit.clearAttachmentError();
      expect(inputCubit.state.attachmentError, isNull);
    });
  });

  group('restored draft files', () {
    RecoveredDraftAttachment recovered({
      required String id,
      String grant = 'grant-1',
      String actor = 'owner-1',
      required int order,
    }) => RecoveredDraftAttachment(
      stopRequestId: 'stop-1',
      grantId: grant,
      actorToken: actor,
      actorKind: grant.isEmpty ? null : RecoveredAttachmentActor.owner,
      attachmentId: id,
      safeName: '$id.pdf',
      mimeType: 'application/pdf',
      kind: 'file',
      byteSize: 100,
      order: order,
    );

    Future<void> seedDraft(List<RecoveredDraftAttachment> recovered) async {
      conversationCacheStore.setSessionDraft(
        agent.id,
        'session-1',
        ConversationDraft(
          text: 'explain this file',
          workspaceId: null,
          providerId: null,
          model: null,
          thinkingMode: null,
          permissionMode: null,
          stopRecoveryOwnerTokens: const {'stop-1': 'owner-1'},
          recoveredAttachments: recovered,
          updatedAt: DateTime.utc(2026, 7, 15),
        ),
      );
      inputCubit.setDraftScope(deviceId: agent.id, sessionId: 'session-1');
      await Future<void>.delayed(Duration.zero);
    }

    Future<void> readyRoute() async {
      messagesCubit.emitState(
        const SessionMessagesState(
          nextMessageProviderId: 'provider-1',
          nextMessageModel: 'model-1',
        ),
      );
      await Future<void>.delayed(Duration.zero);
      await inputCubit.selectModel(
        scope: CapabilityValueScope.message,
        providerId: 'provider-1',
        model: 'model-1',
      );
      inputCubit.selectWorkspace(workspace);
      await Future<void>.delayed(Duration.zero);
    }

    test('projects the restored files of the selected session and removes one', () async {
      await seedDraft([
        recovered(id: 'att-1', order: 1),
        recovered(id: 'att-2', order: 2),
      ]);

      expect(inputCubit.state.recoveredAttachments, hasLength(2));

      await inputCubit.removeRecoveredDraftAttachment('att-1');

      expect(
        inputCubit.state.recoveredAttachments.map((row) => row.attachmentId),
        ['att-2'],
      );
      final draft = conversationCacheStore.sessionDraft(agent.id, 'session-1')!;
      expect(draft.recoveredAttachments.map((row) => row.attachmentId), ['att-2']);
      expect(draft.text, 'explain this file');
    });

    test('an old daemon without a correlated answer never auto-submits', () async {
      await readyRoute();
      await seedDraft([
        recovered(id: 'att-1', order: 1),
        recovered(id: 'att-2', grant: '', order: 2),
      ]);
      var dispatched = false;
      messagesCubit.onSend = () async {
        dispatched = true;
        return true;
      };

      await inputCubit.sendMessage('explain this file');

      expect(
        dispatched,
        isFalse,
        reason: 'an incomplete recovered draft must not be sent silently',
      );
      expect(
        inputCubit.state.attachmentError?.kind,
        DraftAttachmentErrorKind.recoveryNotRestored,
      );
      expect(inputCubit.state.recoveredAttachments, hasLength(2));
      expect(
        conversationCacheStore.sessionDraft(agent.id, 'session-1')!.text,
        'explain this file',
      );
    });

    test('a refused re-admission keeps the text and the restored files', () async {
      await readyRoute();
      await seedDraft([
        recovered(id: 'att-1', order: 1),
        recovered(id: 'att-2', order: 2),
      ]);
      messagesCubit.onSend = () async =>
          throw const AttachmentAdmissionException('recovery_grant_invalid');

      await inputCubit.sendMessage('explain this file');

      expect(
        inputCubit.state.attachmentError?.kind,
        DraftAttachmentErrorKind.recoveryRefused,
      );
      expect(inputCubit.state.recoveredAttachments, hasLength(2));
      expect(
        conversationCacheStore.sessionDraft(agent.id, 'session-1')?.recoveredAttachments,
        hasLength(2),
      );
      expect(
        conversationCacheStore.sessionDraft(agent.id, 'session-1')?.text,
        'explain this file',
      );
      expect(inputCubit.state.error, isNull);
    });

    test('a turn that never left is a send failure and keeps the whole draft', () async {
      await readyRoute();
      await seedDraft([recovered(id: 'att-1', order: 1)]);
      messagesCubit.onSend = () async =>
          throw const AttachmentAdmissionException('attachment_turn_not_sent');

      await inputCubit.sendMessage('explain this file');

      expect(
        inputCubit.state.attachmentError?.kind,
        DraftAttachmentErrorKind.sendFailed,
      );
      expect(inputCubit.state.recoveredAttachments, hasLength(1));
      final draft = conversationCacheStore.sessionDraft(agent.id, 'session-1')!;
      expect(draft.text, 'explain this file', reason: 'text is never lost');
      expect(draft.recoveredAttachments, hasLength(1));
      expect(draft.pendingRequestId, isNull, reason: 'no acceptance is awaited');
    });

    test('a fresh-only admission failure is a send failure that keeps the draft', () async {
      await readyRoute();
      await seedDraft(const []);
      await inputCubit.addDraftAttachment(
        name: 'fresh.png',
        bytes: Uint8List.fromList(const [1, 2, 3]),
        source: DraftAttachmentSource.picker,
        capability: const Capability(
          supportsAttachments: true,
          attachmentMaxFileBytes: 5 * 1024 * 1024,
          attachmentMaxFilesPerMessage: 4,
          attachmentMaxTotalBytesPerMessage: 20 * 1024 * 1024,
        ),
      );
      messagesCubit.onSend = () async =>
          throw const AttachmentAdmissionException('attachment_upload_failed');

      await inputCubit.sendMessage('explain this file');

      expect(
        inputCubit.state.attachmentError?.kind,
        DraftAttachmentErrorKind.sendFailed,
        reason: 'a fresh file failure must not claim a recovery outcome',
      );
      expect(inputCubit.state.draftAttachments, hasLength(1));
      final draft = conversationCacheStore.sessionDraft(agent.id, 'session-1')!;
      expect(draft.text, 'explain this file');
    });

    test('a scope switch never leaks another session restored files', () async {
      await seedDraft([recovered(id: 'att-1', order: 1)]);
      conversationCacheStore.setSessionDraft(
        agent.id,
        'session-2',
        ConversationDraft(
          text: 'second session',
          workspaceId: null,
          providerId: null,
          model: null,
          thinkingMode: null,
          permissionMode: null,
          recoveredAttachments: [recovered(id: 'att-9', order: 1)],
          updatedAt: DateTime.utc(2026, 7, 15),
        ),
      );

      inputCubit.setDraftScope(deviceId: agent.id, sessionId: 'session-2');
      expect(
        inputCubit.state.recoveredAttachments.map((row) => row.attachmentId),
        ['att-9'],
      );

      await inputCubit.removeRecoveredDraftAttachment('att-9');

      inputCubit.setDraftScope(deviceId: agent.id, sessionId: 'session-1');
      expect(
        inputCubit.state.recoveredAttachments.map((row) => row.attachmentId),
        ['att-1'],
        reason: 'removing in one session never touches another session draft',
      );
      expect(
        conversationCacheStore
            .sessionDraft(agent.id, 'session-2')!
            .recoveredAttachments,
        isEmpty,
      );
    });
  });

  group('submitted draft ownership', () {
    const capability = Capability(
      supportsAttachments: true,
      attachmentMaxFileBytes: 5 * 1024 * 1024,
      attachmentMaxFilesPerMessage: 4,
      attachmentMaxTotalBytesPerMessage: 20 * 1024 * 1024,
    );

    Future<void> addImage(String name, int seed) => inputCubit.addDraftAttachment(
      name: name,
      bytes: Uint8List.fromList([seed, seed + 1, seed + 2]),
      source: DraftAttachmentSource.picker,
      capability: capability,
    );

    Future<void> readyRoute() async {
      messagesCubit.emitState(
        const SessionMessagesState(
          nextMessageProviderId: 'provider-1',
          nextMessageModel: 'model-1',
        ),
      );
      await Future<void>.delayed(Duration.zero);
      await inputCubit.selectModel(
        scope: CapabilityValueScope.message,
        providerId: 'provider-1',
        model: 'model-1',
      );
      inputCubit.selectWorkspace(workspace);
      await Future<void>.delayed(Duration.zero);
    }

    Future<void> settle() => Future<void>.delayed(Duration.zero);

    // The panel persists the draft before dispatch; acceptance removes it.
    void seedDraft(String sessionId, {String? pendingRequestId}) {
      conversationCacheStore.setSessionDraft(
        agent.id,
        sessionId,
        ConversationDraft(
          text: 'inspect',
          workspaceId: null,
          providerId: null,
          model: null,
          thinkingMode: null,
          permissionMode: null,
          pendingRequestId: pendingRequestId,
          updatedAt: DateTime.utc(2026, 7, 15),
        ),
      );
    }

    test('dispatch keeps every submitted preview until canonical acceptance', () async {
      await readyRoute();
      inputCubit.setDraftScope(deviceId: agent.id, sessionId: 'session-1');
      await addImage('one.png', 1);
      await addImage('two.png', 2);
      expect(inputCubit.state.draftAttachments, hasLength(2));

      final gate = Completer<bool>();
      messagesCubit.onSend = () {
        seedDraft('session-1', pendingRequestId: 'req-1');
        return gate.future;
      };
      final send = inputCubit.sendMessage('inspect');
      await settle();
      expect(
        inputCubit.state.draftAttachments,
        hasLength(2),
        reason: 'nothing clears while the send is still in flight',
      );

      gate.complete(true);
      await send;
      await settle();
      expect(
        inputCubit.state.draftAttachments.map((attachment) => attachment.name),
        ['one.png', 'two.png'],
        reason: 'a request id is dispatch, not canonical acceptance',
      );

      conversationCacheStore.clearSessionDraft(agent.id, 'session-1');
      await settle();
      expect(inputCubit.state.draftAttachments, isEmpty);
    });

    test('a New-conversation send carries its previews into the created scope', () async {
      await readyRoute();
      inputCubit.setDraftScope(deviceId: agent.id, sessionId: null);
      await addImage('one.png', 1);
      await addImage('two.png', 2);

      messagesCubit.onSend = () async {
        inputCubit.setDraftScope(deviceId: agent.id, sessionId: 'created-session');
        seedDraft('created-session', pendingRequestId: 'req-new');
        return true;
      };
      await inputCubit.sendMessage('inspect');
      await settle();

      expect(
        inputCubit.state.draftAttachments.map((attachment) => attachment.name),
        ['one.png', 'two.png'],
        reason: 'the created session shows the submitted previews immediately',
      );
      inputCubit.setDraftScope(deviceId: agent.id, sessionId: null);
      expect(
        inputCubit.state.draftAttachments,
        isEmpty,
        reason: 'the New scope is not shredded into a duplicate draft',
      );
      inputCubit.setDraftScope(deviceId: agent.id, sessionId: 'created-session');
      expect(inputCubit.state.draftAttachments, hasLength(2));

      conversationCacheStore.clearSessionDraft(agent.id, 'created-session');
      await settle();
      expect(inputCubit.state.draftAttachments, isEmpty);
    });

    test('a refused New send keeps its files editable in the created scope', () async {
      await readyRoute();
      inputCubit.setDraftScope(deviceId: agent.id, sessionId: null);
      await addImage('one.png', 1);
      await addImage('two.png', 2);

      messagesCubit.onSend = () async {
        inputCubit.setDraftScope(deviceId: agent.id, sessionId: 'created-session');
        throw const AttachmentAdmissionException('recovery_hosted_mixed_unsupported');
      };
      await inputCubit.sendMessage('inspect');
      await settle();

      expect(inputCubit.state.draftAttachments, hasLength(2));
      expect(
        inputCubit.state.attachmentError?.kind,
        DraftAttachmentErrorKind.recoveryHostedMixed,
      );
    });

    test('a file added after dispatch survives late acceptance', () async {
      await readyRoute();
      inputCubit.setDraftScope(deviceId: agent.id, sessionId: 'session-1');
      await addImage('one.png', 1);
      await addImage('two.png', 2);
      messagesCubit.onSend = () async {
        seedDraft('session-1', pendingRequestId: 'req-1');
        return true;
      };
      await inputCubit.sendMessage('inspect');
      await settle();

      await addImage('later.png', 3);
      expect(inputCubit.state.draftAttachments, hasLength(3));

      conversationCacheStore.clearSessionDraft(agent.id, 'session-1');
      await settle();
      expect(
        inputCubit.state.draftAttachments.map((attachment) => attachment.name),
        ['later.png'],
        reason: 'late acceptance clears only what was actually submitted',
      );
    });

    // A real 1x1 PNG: the preview pipeline decodes actual image bytes.
    final pngBytes = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAYAAABytg0kAAAAEUlEQVR4nGP4z8DwH4QZYAwAR8oH+WdZbrcAAAAASUVORK5CYII=',
    );

    Future<void> addPng(String name) => inputCubit.addDraftAttachment(
      name: name,
      bytes: pngBytes,
      source: DraftAttachmentSource.picker,
      capability: capability,
    );

    RecoveredDraftAttachment recoveredRow(String id, int order) => RecoveredDraftAttachment(
      stopRequestId: 'stop-1',
      grantId: 'grant-1',
      actorToken: 'owner-1',
      actorKind: RecoveredAttachmentActor.owner,
      attachmentId: id,
      safeName: '$id.png',
      mimeType: 'image/png',
      kind: 'image',
      byteSize: 68,
      order: order,
    );

    void seedRecovered(
      String sessionId,
      List<RecoveredDraftAttachment> rows, {
      String? pendingRequestId,
    }) {
      conversationCacheStore.setSessionDraft(
        agent.id,
        sessionId,
        ConversationDraft(
          text: 'inspect',
          workspaceId: null,
          providerId: null,
          model: null,
          thinkingMode: null,
          permissionMode: null,
          pendingRequestId: pendingRequestId,
          stopRecoveryOwnerTokens: const {'stop-1': 'owner-1'},
          recoveredAttachments: rows,
          updatedAt: DateTime.utc(2026, 7, 15),
        ),
      );
    }

    test('a Stop recovery takes over the submitted image row and keeps its pixels', () async {
      await readyRoute();
      inputCubit.setDraftScope(deviceId: agent.id, sessionId: 'session-1');
      await addPng('shot.png');
      messagesCubit.onSend = () async {
        seedDraft('session-1', pendingRequestId: 'req-1');
        messagesCubit.lastAdmissionCallback?.call(['att-img']);
        return true;
      };
      await inputCubit.sendMessage('inspect');
      await settle();

      seedRecovered('session-1', [recoveredRow('att-img', 0)], pendingRequestId: 'req-1');
      await settle();

      expect(
        inputCubit.state.draftAttachments,
        isEmpty,
        reason: 'the recovered row owns the file; no duplicate fresh row',
      );
      expect(inputCubit.state.recoveredAttachments, hasLength(1));
      expect(inputCubit.state.restoredPreviewIds, {'att-img'});
      final preview = inputCubit.restoredPreview('att-img');
      expect(preview, isNotNull, reason: 'the same Client retained the chosen bytes');
      expect(preview!.sublist(0, 4), [0x89, 0x50, 0x4E, 0x47]);
    });

    test('a recovery that lands before the admission response still collapses to one row', () async {
      await readyRoute();
      inputCubit.setDraftScope(deviceId: agent.id, sessionId: 'session-1');
      await addPng('shot.png');
      messagesCubit.onSend = () async {
        // The Stop outcome arrives before this Client learns the daemon id.
        seedRecovered('session-1', [recoveredRow('att-img', 0)], pendingRequestId: 'req-1');
        await Future<void>.delayed(Duration.zero);
        messagesCubit.lastAdmissionCallback?.call(['att-img']);
        return true;
      };
      await inputCubit.sendMessage('inspect');
      await settle();

      expect(inputCubit.state.draftAttachments, isEmpty);
      expect(inputCubit.state.recoveredAttachments, hasLength(1));
      expect(inputCubit.state.restoredPreviewIds, {'att-img'});
    });

    test('a distinct file added after dispatch is preserved through recovery', () async {
      await readyRoute();
      inputCubit.setDraftScope(deviceId: agent.id, sessionId: 'session-1');
      await addPng('first.png');
      messagesCubit.onSend = () async {
        seedDraft('session-1', pendingRequestId: 'req-1');
        messagesCubit.lastAdmissionCallback?.call(['att-first']);
        return true;
      };
      await inputCubit.sendMessage('inspect');
      await settle();

      await addImage('later.txt', 9);
      seedRecovered('session-1', [recoveredRow('att-first', 0)], pendingRequestId: 'req-1');
      await settle();

      expect(
        inputCubit.state.draftAttachments.map((attachment) => attachment.name),
        ['later.txt'],
        reason: 'an unmapped row is a different file and must survive',
      );
      expect(inputCubit.state.recoveredAttachments, hasLength(1));
      expect(inputCubit.state.restoredPreviewIds, {'att-first'});
    });

    test('acceptance releases the restored row and its retained preview', () async {
      await readyRoute();
      inputCubit.setDraftScope(deviceId: agent.id, sessionId: 'session-1');
      await addPng('shot.png');
      messagesCubit.onSend = () async {
        seedDraft('session-1', pendingRequestId: 'req-1');
        messagesCubit.lastAdmissionCallback?.call(['att-img']);
        return true;
      };
      await inputCubit.sendMessage('inspect');
      await settle();
      seedRecovered('session-1', [recoveredRow('att-img', 0)], pendingRequestId: 'req-1');
      await settle();
      expect(inputCubit.state.restoredPreviewIds, {'att-img'});

      conversationCacheStore.clearSessionDraft(agent.id, 'session-1');
      await settle();

      expect(inputCubit.state.recoveredAttachments, isEmpty);
      expect(inputCubit.state.restoredPreviewIds, isEmpty);
      expect(inputCubit.restoredPreview('att-img'), isNull);
    });

    test('a refused send keeps the fresh row and claims no restored preview', () async {
      await readyRoute();
      inputCubit.setDraftScope(deviceId: agent.id, sessionId: 'session-1');
      await addPng('shot.png');
      messagesCubit.onSend = () async {
        seedDraft('session-1', pendingRequestId: 'req-1');
        messagesCubit.lastAdmissionCallback?.call(['att-img']);
        return false;
      };
      await inputCubit.sendMessage('inspect');
      await settle();

      expect(inputCubit.state.draftAttachments, hasLength(1));
      expect(inputCubit.state.recoveredAttachments, isEmpty);
      expect(inputCubit.state.restoredPreviewIds, isEmpty);
    });

    test('another scope never shows these pixels', () async {
      await readyRoute();
      inputCubit.setDraftScope(deviceId: agent.id, sessionId: 'session-1');
      await addPng('shot.png');
      messagesCubit.onSend = () async {
        seedDraft('session-1', pendingRequestId: 'req-1');
        messagesCubit.lastAdmissionCallback?.call(['att-img']);
        return true;
      };
      await inputCubit.sendMessage('inspect');
      await settle();
      seedRecovered('session-1', [recoveredRow('att-img', 0)], pendingRequestId: 'req-1');
      await settle();

      inputCubit.setDraftScope(deviceId: agent.id, sessionId: 'session-2');
      expect(inputCubit.state.restoredPreviewIds, isEmpty);
      expect(inputCubit.restoredPreview('att-img'), isNull);

      inputCubit.setDraftScope(deviceId: agent.id, sessionId: 'session-1');
      expect(inputCubit.state.restoredPreviewIds, {'att-img'});
      expect(inputCubit.restoredPreview('att-img'), isNotNull);
    });

    test('repeated projections keep one row and one preview', () async {
      await readyRoute();
      inputCubit.setDraftScope(deviceId: agent.id, sessionId: 'session-1');
      await addPng('shot.png');
      messagesCubit.onSend = () async {
        seedDraft('session-1', pendingRequestId: 'req-1');
        messagesCubit.lastAdmissionCallback?.call(['att-img']);
        return true;
      };
      await inputCubit.sendMessage('inspect');
      await settle();

      for (var index = 0; index < 3; index++) {
        seedRecovered('session-1', [recoveredRow('att-img', 0)], pendingRequestId: 'req-1');
        await settle();
      }

      expect(inputCubit.state.draftAttachments, isEmpty);
      expect(inputCubit.state.recoveredAttachments, hasLength(1));
      expect(inputCubit.state.restoredPreviewIds, {'att-img'});
    });

    test('two sends keep their own identity and an old projection cannot touch the next', () async {
      await readyRoute();
      inputCubit.setDraftScope(deviceId: agent.id, sessionId: 'session-1');
      await addPng('a.png');
      messagesCubit.onSend = () async {
        seedDraft('session-1', pendingRequestId: 'req-1');
        messagesCubit.lastAdmissionCallback?.call(['att-a']);
        return true;
      };
      await inputCubit.sendMessage('first');
      await settle();
      seedRecovered('session-1', [recoveredRow('att-a', 0)], pendingRequestId: 'req-1');
      await settle();
      expect(inputCubit.state.restoredPreviewIds, {'att-a'});

      conversationCacheStore.clearSessionDraft(agent.id, 'session-1');
      await settle();
      expect(inputCubit.state.recoveredAttachments, isEmpty);
      expect(inputCubit.restoredPreview('att-a'), isNull);

      await addPng('b.png');
      messagesCubit.onSend = () async {
        seedDraft('session-1', pendingRequestId: 'req-2');
        messagesCubit.lastAdmissionCallback?.call(['att-b']);
        return true;
      };
      await inputCubit.sendMessage('second');
      await settle();

      // An old draft projection for the first send must not clear the second.
      seedDraft('session-1', pendingRequestId: 'req-2');
      await settle();
      expect(inputCubit.state.draftAttachments, hasLength(1));

      conversationCacheStore.clearSessionDraft(agent.id, 'session-1');
      await settle();
      expect(inputCubit.state.draftAttachments, isEmpty);
    });

    test('another device never reads these pixels', () async {
      await readyRoute();
      inputCubit.setDraftScope(deviceId: agent.id, sessionId: 'session-1');
      await addPng('shot.png');
      messagesCubit.onSend = () async {
        seedDraft('session-1', pendingRequestId: 'req-1');
        messagesCubit.lastAdmissionCallback?.call(['att-img']);
        return true;
      };
      await inputCubit.sendMessage('inspect');
      await settle();
      seedRecovered('session-1', [recoveredRow('att-img', 0)], pendingRequestId: 'req-1');
      await settle();
      expect(inputCubit.restoredPreview('att-img'), isNotNull);

      inputCubit.setDraftScope(deviceId: 'other-agent', sessionId: 'session-1');
      expect(inputCubit.restoredPreview('att-img'), isNull);
    });

    test('a cold client keeps the labelled row and still sends with its grant', () async {
      await readyRoute();
      inputCubit.setDraftScope(deviceId: agent.id, sessionId: 'session-1');
      await addPng('shot.png');
      messagesCubit.onSend = () async {
        seedDraft('session-1', pendingRequestId: 'req-1');
        messagesCubit.lastAdmissionCallback?.call(['att-img']);
        return true;
      };
      await inputCubit.sendMessage('inspect');
      await settle();
      seedRecovered('session-1', [recoveredRow('att-img', 0)], pendingRequestId: 'req-1');
      await settle();

      // A Client restart loses every in-memory preview but not the draft.
      ComposerRestoredPreviewCache.shared.clear();
      final coldCubit = ConversationInputCubit(
        messagesCubit: messagesCubit,
        conversationCacheRepository: conversationCacheRepository,
      );
      addTearDown(coldCubit.close);
      coldCubit.setDraftScope(deviceId: agent.id, sessionId: 'session-1');
      await settle();

      expect(coldCubit.state.recoveredAttachments, hasLength(1));
      expect(coldCubit.state.restoredPreviewIds, isEmpty);
      expect(coldCubit.restoredPreview('att-img'), isNull);

      await coldCubit.sendMessage('inspect');
      expect(
        messagesCubit.lastRecoveredAttachments.map((row) => row.attachmentId),
        ['att-img'],
        reason: 'the grant still re-admits the file without any pixels',
      );
    });

    test('a thumbnail failure falls back to the chip without affecting the send', () async {
      final undecodable = await buildComposerThumbnail(Uint8List.fromList([1, 2, 3]));
      expect(undecodable, isNull);

      await readyRoute();
      inputCubit.setDraftScope(deviceId: agent.id, sessionId: 'session-1');
      await addPng('shot.png');
      messagesCubit.onSend = () async {
        seedDraft('session-1', pendingRequestId: 'req-1');
        messagesCubit.lastAdmissionCallback?.call(['att-img']);
        return true;
      };
      await inputCubit.sendMessage('inspect');
      await settle();
      seedRecovered('session-1', [recoveredRow('att-img', 0)], pendingRequestId: 'req-1');
      await settle();

      await inputCubit.removeRecoveredDraftAttachment('att-img');
      await settle();
      expect(inputCubit.restoredPreview('att-img'), isNull);
    });

    test('the persisted draft carries no pixels', () async {
      await readyRoute();
      inputCubit.setDraftScope(deviceId: agent.id, sessionId: 'session-1');
      await addPng('shot.png');
      messagesCubit.onSend = () async {
        seedDraft('session-1', pendingRequestId: 'req-1');
        messagesCubit.lastAdmissionCallback?.call(['att-img']);
        return true;
      };
      await inputCubit.sendMessage('inspect');
      await settle();
      seedRecovered('session-1', [recoveredRow('att-img', 0)], pendingRequestId: 'req-1');
      await settle();

      final encoded = const ConversationCacheCodec().encode(
        conversationCacheRepository.snapshot,
      );
      expect(encoded, isNot(contains('iVBOR')));
      expect(encoded, isNot(contains(base64Encode(pngBytes))));
    });

    test('a released wait keeps the submitted files for the retry', () async {
      await readyRoute();
      inputCubit.setDraftScope(deviceId: agent.id, sessionId: 'session-1');
      await addImage('one.png', 1);
      messagesCubit.onSend = () async {
        seedDraft('session-1', pendingRequestId: 'req-1');
        return true;
      };
      await inputCubit.sendMessage('inspect');
      await settle();

      conversationCacheStore.releasePendingRequest(agent.id, 'session-1', 'req-1');
      await settle();
      expect(
        inputCubit.state.draftAttachments,
        hasLength(1),
        reason: 'a released wait is not an acceptance; the file stays for retry',
      );
    });

    test('a send inside the known Stop projection window is paused, then the recovery takes over once and sends once', () async {
      await readyRoute();
      inputCubit.setDraftScope(deviceId: agent.id, sessionId: 'session-1');
      await addPng('shot.png');

      var sends = 0;
      var recoveredOnLastSend = -1;
      messagesCubit.onSend = () async {
        sends++;
        if (sends == 1) {
          seedDraft('session-1', pendingRequestId: 'req-1');
          messagesCubit.lastAdmissionCallback?.call(['att-img']);
          return true;
        }
        recoveredOnLastSend = messagesCubit.lastRecoveredAttachments.length;
        return true;
      };

      await inputCubit.sendMessage('inspect');
      await settle();
      expect(inputCubit.state.draftAttachments, hasLength(1));

      // The user pressed Stop: this client records the pending recovery before
      // dispatching the command, so the daemon may already own the bytes.
      conversationCacheStore.markStopRecoveryPending(
        agent.id,
        'session-1',
        'stop-1',
        ownerToken: 'owner-1',
      );
      await settle();

      await inputCubit.sendMessage('inspect');
      await settle();
      expect(
        sends,
        1,
        reason: 'the resubmission never reaches admission while the known '
            'recovery is unprojected',
      );
      expect(
        inputCubit.state.attachmentError?.kind,
        DraftAttachmentErrorKind.recoveryProjectionPending,
      );
      expect(
        inputCubit.state.draftAttachments,
        hasLength(1),
        reason: 'the paused send keeps the text and the chosen bytes',
      );

      // The delayed projection lands with the id the first admission returned.
      conversationCacheStore.prependStopRecovery(
        agent.id,
        'session-1',
        stopRequestId: 'stop-1',
        texts: const ['inspect'],
        attachments: [recoveredRow('att-img', 0)],
      );
      await settle();

      expect(sends, 1, reason: 'a projection never sends or retries by itself');
      expect(
        inputCubit.state.draftAttachments,
        isEmpty,
        reason: 'the recovered row takes over the row it already owns',
      );
      expect(inputCubit.state.recoveredAttachments.single.attachmentId, 'att-img');
      expect(
        inputCubit.restoredPreview('att-img'),
        isNotNull,
        reason: 'the untouched admission keeps the bounded retained thumbnail',
      );

      // Send is available again on the user's own action, with the grant only.
      await inputCubit.sendMessage('inspect');
      await settle();
      expect(sends, 2);
      expect(recoveredOnLastSend, 1);
      expect(
        messagesCubit.lastRecoveredAttachments.single.attachmentId,
        'att-img',
        reason: 'one recovered identity, never a second admission of the bytes',
      );
    });

    test('the pause covers only rows this composer already admitted, never a fresh file', () async {
      await readyRoute();
      inputCubit.setDraftScope(deviceId: agent.id, sessionId: 'session-1');
      await addPng('shot.png');

      var sends = 0;
      messagesCubit.onSend = () async {
        sends++;
        if (sends == 1) {
          seedDraft('session-1', pendingRequestId: 'req-1');
          messagesCubit.lastAdmissionCallback?.call(['att-img']);
          return true;
        }
        messagesCubit.lastAdmissionCallback?.call(['att-fresh']);
        return true;
      };

      await inputCubit.sendMessage('inspect');
      await settle();

      conversationCacheStore.markStopRecoveryPending(
        agent.id,
        'session-1',
        'stop-1',
        ownerToken: 'owner-1',
      );
      await settle();

      // The user drops the submitted preview and sends only a file this
      // composer never admitted: it cannot collide with the daemon's recovery.
      inputCubit.removeDraftAttachment(inputCubit.state.draftAttachments.single.id);
      await addPng('fresh.png');
      await inputCubit.sendMessage('inspect');
      await settle();

      expect(sends, 2, reason: 'a fresh row is admitted normally during the window');
      expect(
        inputCubit.state.attachmentError?.kind,
        isNot(DraftAttachmentErrorKind.recoveryProjectionPending),
      );
    });

    test('a send during the restart claim round trip waits, then sends the claimed row once', () async {
      await readyRoute();
      inputCubit.setDraftScope(deviceId: agent.id, sessionId: 'session-1');
      await addPng('shot.png');

      var sends = 0;
      messagesCubit.onSend = () async {
        sends++;
        if (sends == 1) {
          seedDraft('session-1', pendingRequestId: 'req-1');
          messagesCubit.lastAdmissionCallback?.call(['att-img']);
          return true;
        }
        return true;
      };

      await inputCubit.sendMessage('inspect');
      await settle();
      expect(sends, 1);

      // The restart outcome asked this client to claim; the claim is in flight.
      conversationCacheStore.setStopRecoveryClaim(
        agent.id,
        'session-1',
        'stop-1',
        'claim-1',
      );
      await settle();

      await inputCubit.sendMessage('inspect');
      await settle();
      expect(sends, 1);
      expect(
        inputCubit.state.attachmentError?.kind,
        DraftAttachmentErrorKind.recoveryProjectionPending,
      );

      // The daemon re-emits the claimed outcome and the client projects it.
      conversationCacheStore.prependStopRecovery(
        agent.id,
        'session-1',
        stopRequestId: 'stop-1',
        texts: const ['inspect'],
        attachments: [recoveredRow('att-img', 0)],
      );
      await settle();

      expect(inputCubit.state.draftAttachments, isEmpty);
      expect(inputCubit.state.recoveredAttachments.single.attachmentId, 'att-img');

      await inputCubit.sendMessage('inspect');
      await settle();
      expect(sends, 2);
      expect(messagesCubit.lastRecoveredAttachments.single.attachmentId, 'att-img');
    });
  });
}

SessionRouteSnapshot _route({
  required String provider,
  required String model,
  required int revision,
}) => SessionRouteSnapshot(
  sessionId: 'session-1',
  source: SessionRouteSource.recovery,
  previousProviderInstanceId: null,
  providerInstanceId: provider,
  model: model,
  reason: null,
  requestId: null,
  routeRevision: revision,
  updatedAt: DateTime(2026, 7, 15),
  eventId: null,
  previousProviderDisplayName: null,
  providerDisplayName: null,
);

class _TestSessionMessagesCubit extends SessionMessagesCubit {
  _TestSessionMessagesCubit({
    required super.agentCubit,
    required super.sessionCubit,
    required super.conversationRepository,
    super.conversationCacheRepository,
    required super.preferencesRepository,
    required super.capabilitiesStore,
    super.localToolRuntime,
    super.workspaceRuntimeContext,
  });

  Future<bool> Function()? onSend;
  List<RecoveredDraftAttachment> lastRecoveredAttachments = const [];
  void Function(List<String> attachmentIds)? lastAdmissionCallback;

  @override
  Future<bool> sendMessage(
    String text, {
    MessageDeliveryIntent intent = MessageDeliveryIntent.auto,
    List<Map<String, dynamic>> attachments = const [],
    List<RecoveredDraftAttachment> recoveredAttachments = const [],
    bool omitThinkingMode = false,
    void Function(List<String> attachmentIds)? onAttachmentIdsAdmitted,
  }) async {
    lastRecoveredAttachments = recoveredAttachments;
    lastAdmissionCallback = onAttachmentIdsAdmitted;
    if (onSend != null) return onSend!();
    return super.sendMessage(
      text,
      intent: intent,
      attachments: attachments,
      recoveredAttachments: recoveredAttachments,
      omitThinkingMode: omitThinkingMode,
      onAttachmentIdsAdmitted: onAttachmentIdsAdmitted,
    );
  }

  void emitState(SessionMessagesState state) {
    emit(state);
  }
}

class _FakeLocalToolRuntimeService extends LocalToolRuntimeService {
  final List<Map<String, String?>> broadcastRequests = [];

  _FakeLocalToolRuntimeService()
    : super(
        mcpService: McpService(),
        conversationRepository: FakeConversationRepository(),
        deviceRepository: FakeDeviceRepository(),
      );

  @override
  Future<void> broadcastAvailableTools({String? agentType, String? workspaceId, String? workspacePath}) async {
    broadcastRequests.add({
      'workspace_id': workspaceId,
    });
  }
}
