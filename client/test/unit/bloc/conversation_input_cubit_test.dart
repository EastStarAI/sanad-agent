import 'dart:convert';
import 'dart:async';
import 'package:sanad_client/features/conversations/domain/diagnostics/conversation_latency_trace.dart';
import 'package:sanad_client/features/conversations/domain/models/message_delivery_intent.dart';
import 'dart:io';

import 'dart:typed_data';

import 'package:crypto/crypto.dart';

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
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/runtime_notice.dart';
import 'package:sanad_client/features/conversations/domain/models/slash_command_entry.dart';
import 'package:sanad_client/features/conversations/domain/models/workspace_tree_entry.dart';
import 'package:sanad_client/features/conversations/domain/models/workspace_tree_snapshot.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_state.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_state.dart';
import 'package:sanad_client/features/conversations/data/repositories/view_image_media_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/recovered_draft_attachments.dart';
import 'package:sanad_client/features/conversations/domain/models/stop_draft_recovery.dart';
import 'package:sanad_client/features/conversations/presentation/utils/draft_attachment_error_text.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:flutter/widgets.dart' show Locale;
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
  late _FakeAttachmentMediaLoader attachmentLoader;
  late StreamController<({String deviceId, String sessionId})> deletedSessions;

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
    attachmentLoader = _FakeAttachmentMediaLoader();
    deletedSessions = StreamController<({String deviceId, String sessionId})>.broadcast();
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
      attachmentMediaLoaderFor: (_) => attachmentLoader,
      deletedSessions: deletedSessions.stream,
    );
  });

  tearDown(() async {
    await inputCubit.close();
    await messagesCubit.close();
    await sessionCubit.close();
    await agentCubit.close();
    await deletedSessions.close();
    await conversationRepository.dispose();
    conversationCacheStore.dispose();
    resolver.dispose();
    socket.dispose();
  });

  test('skipping a question from the panel sends the all-questions payload', () async {
    final request = DeviceSuspendedRequest.fromJson({
      'request_id': 'req-panel-question',
      'session_id': 'session-1',
      'tool_name': 'system_ask_user',
      'permission_class': 'clarification',
      'scope': 'session',
      'tool_input': {
        'questions': [
          {
            'question': 'First?',
            'options': ['A'],
          },
          {
            'question': 'Second?',
            'options': ['B'],
          },
        ],
      },
    });

    final sent = await inputCubit.skipPendingSuspendedRequest(request: request);

    expect(sent, isTrue);
    expect(conversationRepository.permissionResponses, hasLength(1));
    final response = conversationRepository.permissionResponses.single;
    expect(response['request_id'], 'req-panel-question');
    expect(response['allow'], 'true');
    expect(jsonDecode(response['answer']!), [
      {'question': 'First?', 'answer': 'user skipped this questions'},
      {'question': 'Second?', 'answer': 'user skipped this questions'},
    ]);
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
      attachmentMediaLoaderFor: (_) => attachmentLoader,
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
    expect(inputCubit.state.draftAttachments.single.name, 'unrelated.png');
    inputCubit.setDraftScope(deviceId: 'agent-1', sessionId: null);
    expect(inputCubit.state.draftAttachments.single.name, 'submitted.png');
    inputCubit.setDraftScope(deviceId: 'agent-1', sessionId: 'created-session');
    expect(inputCubit.state.draftAttachments.single.name, 'unrelated.png');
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
    expect(inputCubit.state.draftAttachments, isEmpty);
  });

  test('recovered files append in order without replacing attached files and are sent next', () async {
    const capability = Capability(
      supportsAttachments: true,
      attachmentMaxFileBytes: 5 * 1024 * 1024,
      attachmentMaxFilesPerMessage: 4,
      attachmentMaxTotalBytesPerMessage: 20 * 1024 * 1024,
    );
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
    inputCubit.setDraftScope(deviceId: agent.id, sessionId: 'session-1');
    await inputCubit.addDraftAttachment(
      name: 'mine.txt',
      bytes: Uint8List.fromList([9, 9, 9]),
      source: DraftAttachmentSource.picker,
      capability: capability,
    );
    final photoBytes = Uint8List.fromList([1, 2, 3]);
    final reportBytes = Uint8List.fromList([4, 5, 6, 7]);
    attachmentLoader.bytesByMediaId['media-photo'] = photoBytes;
    attachmentLoader.bytesByMediaId['media-report'] = reportBytes;
    attachmentLoader.bytesByMediaId['media-mine'] = Uint8List.fromList([9, 9, 9]);
    final photo = _recoveredAttachment(
      id: 'photo-1',
      name: 'photo.png',
      mimeType: 'image/png',
      kind: 'image',
      mediaId: 'media-photo',
      bytes: photoBytes,
    );
    final report = _recoveredAttachment(
      id: 'report-1',
      name: 'report.pdf',
      mimeType: 'application/pdf',
      kind: 'file',
      mediaId: 'media-report',
      bytes: reportBytes,
    );
    final mineAgain = _recoveredAttachment(
      id: 'mine-1',
      name: 'mine.txt',
      mimeType: 'text/plain',
      kind: 'file',
      mediaId: 'media-mine',
      bytes: Uint8List.fromList([9, 9, 9]),
    );

    await inputCubit.adoptRecoveredAttachments(
      RecoveredDraftAttachments(
        agentId: agent.id,
        sessionId: 'session-1',
        capability: capability,
        attachments: [mineAgain, photo, report, photo],
      ),
    );

    expect(
      inputCubit.state.draftAttachments.map((attachment) => attachment.name),
      ['mine.txt', 'photo.png', 'report.pdf'],
    );
    expect(
      inputCubit.state.draftAttachments.map((attachment) => attachment.status),
      everyElement(DraftAttachmentStatus.ready),
    );
    expect(inputCubit.state.draftAttachments.first.bytes, [9, 9, 9]);

    await inputCubit.sendMessage('send these');
    final admitted = conversationRepository.sentAttachmentRequests.single;
    expect(admitted.map((entry) => entry['name']), ['mine.txt', 'photo.png', 'report.pdf']);
    expect(admitted[1]['data_base64'], base64Encode(photoBytes));
    expect(admitted[2]['data_base64'], base64Encode(reportBytes));
  });

  test('a recovered file whose bytes are gone stays named in the composer and blocks the send', () async {
    const capability = Capability(supportsAttachments: true);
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
    inputCubit.setDraftScope(deviceId: agent.id, sessionId: 'session-1');
    final gone = _recoveredAttachment(
      id: 'gone-1',
      name: 'photo.png',
      mimeType: 'image/png',
      kind: 'image',
      mediaId: 'media-gone',
      bytes: Uint8List.fromList([1, 2, 3]),
    );

    await inputCubit.adoptRecoveredAttachments(
      RecoveredDraftAttachments(
        agentId: agent.id,
        sessionId: 'session-1',
        capability: capability,
        attachments: [gone],
      ),
    );

    final tile = inputCubit.state.draftAttachments.single;
    expect(tile.name, 'photo.png');
    expect(tile.status, DraftAttachmentStatus.failed);
    expect(tile.bytes, isEmpty);

    await inputCubit.sendMessage('hello');
    expect(conversationRepository.sentMessages, isEmpty);
    expect(conversationRepository.sentAttachmentRequests, isEmpty);

    inputCubit.removeDraftAttachment(tile.id);
    await inputCubit.sendMessage('hello');
    expect(conversationRepository.sentMessages, ['hello']);
    expect(conversationRepository.sentAttachmentRequests, isEmpty);
  });

  test('recovered policy and duplicate checks run from the descriptor before any read and name rejected files in their scope', () async {
    const capability = Capability(
      supportsAttachments: true,
      attachmentMaxFileBytes: 5 * 1024 * 1024,
      attachmentMaxFilesPerMessage: 1,
      attachmentMaxTotalBytesPerMessage: 20 * 1024 * 1024,
    );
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
    inputCubit.setDraftScope(deviceId: agent.id, sessionId: 'session-1');
    final existingBytes = Uint8List.fromList([7, 7, 7]);
    await inputCubit.addDraftAttachment(
      name: 'mine.txt',
      bytes: existingBytes,
      source: DraftAttachmentSource.picker,
      capability: capability,
    );
    inputCubit.setDraftScope(deviceId: agent.id, sessionId: 'session-2');
    final duplicate = _recoveredAttachment(
      id: 'dup-1',
      name: 'mine.txt',
      mimeType: 'text/plain',
      kind: 'file',
      mediaId: 'media-dup',
      bytes: existingBytes,
    );
    final rejectedBytes = Uint8List.fromList([8, 8]);
    attachmentLoader.bytesByMediaId['media-rejected'] = rejectedBytes;
    final rejected = _recoveredAttachment(
      id: 'rej-1',
      name: 'photo.png',
      mimeType: 'image/png',
      kind: 'image',
      mediaId: 'media-rejected',
      bytes: rejectedBytes,
    );

    await inputCubit.adoptRecoveredAttachments(
      RecoveredDraftAttachments(
        agentId: agent.id,
        sessionId: 'session-1',
        capability: capability,
        attachments: [duplicate, rejected],
      ),
    );

    expect(attachmentLoader.loadedMediaIds, isEmpty);
    expect(inputCubit.state.draftAttachments, isEmpty);
    inputCubit.setDraftScope(deviceId: agent.id, sessionId: 'session-1');
    expect(
      inputCubit.state.draftAttachments.map((attachment) => attachment.name),
      ['mine.txt', 'photo.png'],
    );
    expect(inputCubit.state.draftAttachments.last.status, DraftAttachmentStatus.failed);
    expect(inputCubit.state.draftAttachments.last.bytes, isEmpty);

    await inputCubit.adoptRecoveredAttachments(
      RecoveredDraftAttachments(
        agentId: agent.id,
        sessionId: 'session-1',
        capability: capability,
        attachments: [rejected],
      ),
    );
    expect(inputCubit.state.attachmentError?.kind, DraftAttachmentErrorKind.tooMany);
    expect(attachmentLoader.loadedMediaIds, isEmpty);
  });

  test('a recovered file load lands in the scope it started in after switching conversations', () async {
    const capability = Capability(
      supportsAttachments: true,
      attachmentMaxFileBytes: 5 * 1024 * 1024,
      attachmentMaxFilesPerMessage: 4,
      attachmentMaxTotalBytesPerMessage: 20 * 1024 * 1024,
    );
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
    inputCubit.setDraftScope(deviceId: agent.id, sessionId: 'session-1');
    final bytes = Uint8List.fromList([1, 2, 3]);
    final pending = Completer<Uint8List>();
    attachmentLoader.pendingByMediaId['media-photo'] = pending;
    final photo = _recoveredAttachment(
      id: 'photo-1',
      name: 'photo.png',
      mimeType: 'image/png',
      kind: 'image',
      mediaId: 'media-photo',
      bytes: bytes,
    );

    final adoption = inputCubit.adoptRecoveredAttachments(
      RecoveredDraftAttachments(
        agentId: agent.id,
        sessionId: 'session-1',
        capability: capability,
        attachments: [photo],
      ),
    );
    await Future<void>.delayed(Duration.zero);
    expect(attachmentLoader.loadedMediaIds, ['media-photo']);
    inputCubit.setDraftScope(deviceId: agent.id, sessionId: 'session-2');
    expect(inputCubit.state.draftAttachments, isEmpty);
    pending.complete(bytes);
    await adoption;

    expect(inputCubit.state.draftAttachments, isEmpty);
    final origin = ConversationInputCubit.draftScopeKey(deviceId: agent.id, sessionId: 'session-1');
    expect(inputCubit.scopedDraftAttachments(origin).single.status, DraftAttachmentStatus.ready);
    inputCubit.setDraftScope(deviceId: agent.id, sessionId: 'session-1');
    expect(inputCubit.state.draftAttachments.single.bytes, bytes);
  });

  test('an accepted send discards the draft and cancels a recovered load still in flight', () async {
    const capability = Capability(
      supportsAttachments: true,
      attachmentMaxFileBytes: 5 * 1024 * 1024,
      attachmentMaxFilesPerMessage: 4,
      attachmentMaxTotalBytesPerMessage: 20 * 1024 * 1024,
    );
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
    inputCubit.setDraftScope(deviceId: agent.id, sessionId: 'session-1');
    final bytes = Uint8List.fromList([1, 2, 3]);
    final pending = Completer<Uint8List>();
    attachmentLoader.pendingByMediaId['media-photo'] = pending;
    final photo = _recoveredAttachment(
      id: 'photo-1',
      name: 'photo.png',
      mimeType: 'image/png',
      kind: 'image',
      mediaId: 'media-photo',
      bytes: bytes,
    );

    final adoption = inputCubit.adoptRecoveredAttachments(
      RecoveredDraftAttachments(
        agentId: agent.id,
        sessionId: 'session-1',
        capability: capability,
        attachments: [photo],
      ),
    );
    await Future<void>.delayed(Duration.zero);
    await inputCubit.sendMessage('recovered text');

    expect(conversationRepository.sentMessages, ['recovered text']);
    expect(attachmentLoader.cancelledMediaIds, ['media-photo']);
    pending.complete(bytes);
    await adoption;
    expect(inputCubit.state.draftAttachments, isEmpty);
  });

  test('deleting the conversation cancels a recovered load still in flight', () async {
    const capability = Capability(
      supportsAttachments: true,
      attachmentMaxFileBytes: 5 * 1024 * 1024,
      attachmentMaxFilesPerMessage: 4,
      attachmentMaxTotalBytesPerMessage: 20 * 1024 * 1024,
    );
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
    inputCubit.setDraftScope(deviceId: agent.id, sessionId: 'session-1');
    final bytes = Uint8List.fromList([1, 2, 3]);
    final pending = Completer<Uint8List>();
    attachmentLoader.pendingByMediaId['media-photo'] = pending;
    final photo = _recoveredAttachment(
      id: 'photo-1',
      name: 'photo.png',
      mimeType: 'image/png',
      kind: 'image',
      mediaId: 'media-photo',
      bytes: bytes,
    );

    final adoption = inputCubit.adoptRecoveredAttachments(
      RecoveredDraftAttachments(
        agentId: agent.id,
        sessionId: 'session-1',
        capability: capability,
        attachments: [photo],
      ),
    );
    await Future<void>.delayed(Duration.zero);
    deletedSessions.add((deviceId: agent.id, sessionId: 'session-1'));
    await Future<void>.delayed(Duration.zero);

    expect(attachmentLoader.cancelledMediaIds, ['media-photo']);
    pending.complete(bytes);
    await adoption;
    expect(inputCubit.state.draftAttachments, isEmpty);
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
      'provider_id': 'provider-1',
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

  test('retryRuntimeNotice dispatches while a message is queued', () async {
    const notice = RuntimeNotice(
      sessionId: 'session-1',
      requestId: 'req-queued',
      status: 'blocked',
      reason: 'invalid_request',
      title: 'Invalid request',
      actions: ['stop', 'changeProvider', 'retry'],
    );

    messagesCubit.emitState(
      const SessionMessagesState().copyWith(
        runtimeNotice: notice,
        queuedMessages: [
          CanonicalEvent(
            id: 'queued-1',
            kind: EventKind.userMessage,
            text: 'queued message',
            timestamp: DateTime(2026, 1, 1),
          ),
        ],
      ),
    );
    await Future<void>.delayed(Duration.zero);

    await inputCubit.retryRuntimeNotice();

    expect(
      conversationRepository.retriedRuntimeNotices.single['request_id'],
      'req-queued',
      reason: 'a queued message never hides the Retry action',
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

  for (final status in ['blocked', 'waiting']) {
    test('a model and thinking level picked during a $status notice reach the next message', () async {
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
      inputCubit.selectWorkspace(workspace);
      await Future<void>.delayed(Duration.zero);

      conversationRepository.setRuntimeNotice(
        agent,
        RuntimeNotice(
          sessionId: 'session-1',
          requestId: 'req-1',
          status: status,
          reason: 'provider_unavailable',
          title: 'Provider stopped',
          actions: const ['retry'],
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(inputCubit.state.runtimeNotice, isNotNull);

      await inputCubit.selectModel(
        scope: CapabilityValueScope.session,
        providerId: 'provider-new',
        model: 'model-new',
      );
      await inputCubit.selectThinkingMode(
        scope: CapabilityValueScope.session,
        thinkingMode: 'high',
      );
      await Future<void>.delayed(Duration.zero);

      await inputCubit.sendMessage('hello');

      final sent = conversationRepository.sentMessageRequests.single;
      expect(sent['provider_id'], 'provider-new');
      expect(sent['model'], 'model-new');
      expect(sent['thinking_mode'], 'high');
    });
  }

  test('clearing the thinking level during a notice clears the shown level', () async {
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

    conversationRepository.setRuntimeNotice(
      agent,
      const RuntimeNotice(
        sessionId: 'session-1',
        requestId: 'req-1',
        status: 'blocked',
        reason: 'provider_unavailable',
        title: 'Provider stopped',
        actions: ['retry'],
      ),
    );
    await Future<void>.delayed(Duration.zero);

    await inputCubit.selectThinkingMode(
      scope: CapabilityValueScope.session,
      thinkingMode: 'high',
    );
    await Future<void>.delayed(Duration.zero);
    expect(inputCubit.state.nextMessageThinkingMode, 'high');

    await inputCubit.selectThinkingMode(
      scope: CapabilityValueScope.session,
      thinkingMode: null,
    );
    await Future<void>.delayed(Duration.zero);

    expect(inputCubit.state.nextMessageThinkingMode, isNull);
  });

  test('the notice Retry carries the route shown after a pick', () async {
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

    conversationRepository.setRuntimeNotice(
      agent,
      const RuntimeNotice(
        sessionId: 'session-1',
        requestId: 'req-1',
        status: 'blocked',
        reason: 'provider_unavailable',
        title: 'Provider stopped',
        actions: ['retry'],
      ),
    );
    await Future<void>.delayed(Duration.zero);

    await inputCubit.selectModel(
      scope: CapabilityValueScope.session,
      providerId: 'provider-new',
      model: 'model-new',
    );
    await Future<void>.delayed(Duration.zero);
    expect(inputCubit.state.nextMessageProviderId, 'provider-new');
    expect(inputCubit.state.nextMessageModel, 'model-new');

    await inputCubit.retryRuntimeNotice();

    expect(
      conversationRepository.retriedRuntimeNotices.single,
      {
        'device_id': agent.id,
        'session_id': 'session-1',
        'request_id': 'req-1',
        'provider_instance_id': 'provider-new',
        'model_id': 'model-new',
      },
    );
  });

  test('a model picked without a runtime notice still reaches the next message', () async {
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
    inputCubit.selectWorkspace(workspace);
    await Future<void>.delayed(Duration.zero);

    await inputCubit.selectModel(
      scope: CapabilityValueScope.session,
      providerId: 'provider-new',
      model: 'model-new',
    );
    await Future<void>.delayed(Duration.zero);

    await inputCubit.sendMessage('hello');

    expect(conversationRepository.sentMessageRequests.single['provider_id'], 'provider-new');
    expect(conversationRepository.sentMessageRequests.single['model'], 'model-new');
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

  test('sends normally while a permission request is pending', () async {
    final session = Session(
      id: 'session-1',
      title: 'Test Session',
      deviceId: agent.id,
      model: 'model-1',
      modelProvider: 'provider-1',
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
    );
    conversationRepository.seedSessions(agent, [session]);
    await sessionCubit.selectSession(session);
    await Future<void>.delayed(Duration.zero);
    inputCubit.selectWorkspace(workspace);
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

    expect(conversationRepository.sentMessages, ['hello']);
    expect(inputCubit.state.pendingSuspendedRequest?.requestId, 'permission-1');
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

  test(
    'submitElicitationResponse sends accept values through the response flow without storing them in state',
    () async {
      const request = DeviceSuspendedRequest(
        requestId: 'elicit-1',
        sessionId: 'session-1',
        toolName: 'mcp_elicitation',
        permissionClass: 'mcp_elicitation',
        scope: 'once',
        workspaceId: 'workspace-1',
        workspaceName: 'desktop-agent',
        workspacePath: '/repo',
        toolInput: {},
        tool: {},
      );
      const secretValue = 'dummy-secret-546';

      await inputCubit.submitElicitationResponse(
        request: request,
        content: const {'recipient': 'person@example.com', 'access_token': secretValue},
      );

      expect(conversationRepository.permissionResponses.single, {
        'device_id': agent.id,
        'request_id': 'elicit-1',
        'allow': 'true',
        'scope': 'once',
        'comment': null,
        'answer': null,
        'elicitation_action': 'accept',
        'elicitation_content': const {
          'recipient': 'person@example.com',
          'access_token': secretValue,
        },
      });
      expect(inputCubit.state.toString(), isNot(contains(secretValue)));
    },
  );

  test('respondElicitationRequest sends decline and cancel without content or state storage', () async {
    const request = DeviceSuspendedRequest(
      requestId: 'elicit-2',
      sessionId: 'session-1',
      toolName: 'mcp_elicitation',
      permissionClass: 'mcp_elicitation',
      scope: 'once',
      workspaceId: null,
      workspaceName: null,
      workspacePath: null,
      toolInput: {},
      tool: {},
    );

    for (final action in ['decline', 'cancel']) {
      await inputCubit.respondElicitationRequest(request: request, action: action);
      final recorded = conversationRepository.permissionResponses.last;
      expect(recorded['elicitation_action'], action);
      expect(recorded.containsKey('elicitation_content'), isFalse);
      expect(recorded['allow'], 'false');
    }
    expect(inputCubit.state.toString(), isNot(contains('elicitation')));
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

  test('compactSession dispatches once and exposes no compaction result', () async {
    messagesCubit.emitState(const SessionMessagesState(activeSessionId: 'session-1'));
    var dispatched = 0;
    conversationRepository.compactSessionHandler = () async {
      dispatched += 1;
    };

    await inputCubit.compactSession();

    expect(dispatched, 1);
    expect(conversationRepository.compactSessionCalls, 1);
  });

  test('compactSession lets an admission error reach the generic command feedback', () async {
    messagesCubit.emitState(const SessionMessagesState(activeSessionId: 'session-1'));
    conversationRepository.compactSessionHandler = () async => throw StateError('session_busy: Session is busy');

    await expectLater(inputCubit.compactSession(), throwsStateError);
    expect(conversationRepository.compactSessionCalls, 1);
    expect(conversationRepository.stopCalls, 0);
  });

  test('a compaction-owned waiting notice submits its own request id and generic Stop', () async {
    const notice = RuntimeNotice(
      sessionId: 'session-1',
      requestId: 'req-compaction-wait',
      status: 'waiting',
      reason: 'provider_rate_limit',
      title: 'Waiting for provider',
      actions: ['stop', 'change_provider'],
    );
    messagesCubit.emitState(
      const SessionMessagesState(activeSessionId: 'session-1').copyWith(runtimeNotice: notice),
    );
    await Future<void>.delayed(Duration.zero);

    await inputCubit.continueWithProvider(
      providerInstanceId: 'provider-2',
      modelId: 'glm-5.2',
    );
    await Future<void>.delayed(Duration.zero);

    expect(
      conversationRepository.continuedRuntimeNotices.single['request_id'],
      'req-compaction-wait',
    );

    await inputCubit.stop();

    expect(conversationRepository.stopCalls, 1);
    expect(conversationRepository.stoppedSessionIds, ['session-1']);
  });

  test('Change provider acts on the shown notice owner, never a replaced one', () async {
    const turnNotice = RuntimeNotice(
      sessionId: 'session-1',
      requestId: 'req-turn-recovery',
      status: 'waiting',
      reason: 'provider_rate_limit',
      title: 'Waiting for provider',
      actions: ['continue_with_provider'],
    );
    const compactionNotice = RuntimeNotice(
      sessionId: 'session-1',
      requestId: 'req-compaction-wait',
      status: 'waiting',
      reason: 'provider_rate_limit',
      title: 'Waiting for provider',
      actions: ['stop', 'change_provider'],
    );
    final state = const SessionMessagesState().copyWith(runtimeNotice: turnNotice);
    messagesCubit.emitState(state);
    await Future<void>.delayed(Duration.zero);
    messagesCubit.emitState(state.copyWith(runtimeNotice: compactionNotice));
    await Future<void>.delayed(Duration.zero);

    await inputCubit.continueWithProvider(providerInstanceId: 'provider-3');

    expect(
      conversationRepository.continuedRuntimeNotices.single['request_id'],
      'req-compaction-wait',
    );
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
      final error = inputCubit.state.attachmentError;
      expect(error, isNotNull, reason: 'a refused send is never silent');
      expect(error!.kind, DraftAttachmentErrorKind.sendFailed);
      expect(
        DraftAttachmentErrorText.describe(lookupAppLocalizations(const Locale('en')), error),
        'The message with attachments could not be sent. Your text and files are kept; try again.',
      );
      expect(
        inputCubit.state.draftAttachments.map((item) => item.name).toList(),
        ['My (1) [v2].pdf', 'photo114.heic', 'img114_blue.png'],
        reason: 'the draft is kept for a retry',
      );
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

  group('image upload send feedback (649)', () {
    const capability = Capability(
      supportsAttachments: true,
      attachmentMaxFileBytes: 5 * 1024 * 1024,
      attachmentMaxFilesPerMessage: 4,
      attachmentMaxTotalBytesPerMessage: 20 * 1024 * 1024,
    );

    Future<void> readyRoute() async {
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
    }

    Future<DraftAttachment> addImage([String name = 'photo.png', List<int> bytes = const [1, 2, 3]]) async {
      await inputCubit.addDraftAttachment(
        name: name,
        bytes: Uint8List.fromList(bytes),
        source: DraftAttachmentSource.picker,
        capability: capability,
      );
      return inputCubit.state.draftAttachments.last;
    }

    test('image stays visible as uploading while admission is pending and clears on success', () async {
      await readyRoute();
      inputCubit.setDraftScope(deviceId: agent.id, sessionId: 'session-1');
      final image = await addImage();
      final gate = Completer<void>();
      conversationRepository.beforeAttachmentAdmission = () => gate.future;

      final send = inputCubit.sendMessage('look at this');
      await Future<void>.delayed(Duration.zero);

      final pending = inputCubit.state.draftAttachments.single;
      expect(pending.id, image.id, reason: 'the image stays in the composer rail while uploading');
      expect(pending.status, DraftAttachmentStatus.uploading);
      expect(inputCubit.state.isSubmittingMessage, isTrue, reason: 'send state starts at submit');

      gate.complete();
      await send;

      expect(inputCubit.state.draftAttachments, isEmpty);
      expect(inputCubit.state.isSubmittingMessage, isFalse);
      expect(conversationRepository.sentAttachmentRequests, hasLength(1));
    });

    test('hosted progress callback updates the image progress', () async {
      await readyRoute();
      inputCubit.setDraftScope(deviceId: agent.id, sessionId: 'session-1');
      final image = await addImage();
      final gate = Completer<void>();
      conversationRepository.beforeAttachmentAdmission = () => gate.future;

      final send = inputCubit.sendMessage('look at this');
      await Future<void>.delayed(Duration.zero);

      final progress = conversationRepository.lastAttachmentUploadProgress;
      expect(progress, isNotNull);
      progress!(0, 0.5);
      await Future<void>.delayed(Duration.zero);
      expect(inputCubit.state.draftAttachments.single.id, image.id);
      expect(inputCubit.state.draftAttachments.single.status, DraftAttachmentStatus.uploading);
      expect(inputCubit.state.draftAttachments.single.uploadProgress, 0.5);

      gate.complete();
      await send;
      expect(inputCubit.state.draftAttachments, isEmpty);
    });

    test('new conversation keeps the uploading image in the created session scope', () async {
      await readyRoute();
      inputCubit.setDraftScope(deviceId: agent.id, sessionId: null);
      await addImage();
      final gate = Completer<void>();
      conversationRepository.beforeAttachmentAdmission = () => gate.future;

      final send = inputCubit.sendMessage('look at this');
      await Future<void>.delayed(Duration.zero);
      final created = messagesCubit.state.activeSessionId!;
      inputCubit.setDraftScope(deviceId: agent.id, sessionId: created);

      expect(inputCubit.state.draftAttachments, hasLength(1), reason: 'the image follows the new session');
      expect(inputCubit.state.draftAttachments.single.status, DraftAttachmentStatus.uploading);

      gate.complete();
      await send;
      expect(inputCubit.state.draftAttachments, isEmpty);
    });

    test('admission failure marks image failed, clears submitting, and does not auto-resend', () async {
      await readyRoute();
      inputCubit.setDraftScope(deviceId: agent.id, sessionId: 'session-1');
      await addImage();
      conversationRepository.failAttachmentAdmission = true;

      await inputCubit.sendMessage('look at this');
      await Future<void>.delayed(Duration.zero);

      expect(inputCubit.state.draftAttachments.single.status, DraftAttachmentStatus.failed);
      expect(inputCubit.state.draftAttachments.single.uploadProgress, isNull);
      expect(inputCubit.state.isSubmittingMessage, isFalse);
      expect(inputCubit.state.attachmentError?.kind, DraftAttachmentErrorKind.sendFailed);
      expect(conversationRepository.sentAttachmentRequests, hasLength(1));
      expect(conversationRepository.sentMessages, isEmpty);
      await Future<void>.delayed(Duration.zero);
      expect(conversationRepository.sentAttachmentRequests, hasLength(1), reason: 'no automatic resend');

      conversationRepository.failAttachmentAdmission = false;
      inputCubit.retryDraftAttachment(inputCubit.state.draftAttachments.single.id);
      await inputCubit.sendMessage('look at this');
      expect(conversationRepository.sentAttachmentRequests, hasLength(2));
      expect(inputCubit.state.draftAttachments, isEmpty);
    });

    test('auto-intent image send while processing keeps the uploading state and dispatches once', () async {
      await readyRoute();
      messagesCubit.emitState(
        messagesCubit.state.copyWith(
          isProcessing: true,
          nextMessageProviderId: 'provider-1',
          nextMessageModel: 'model-1',
          requiresWorkspace: true,
          selectedWorkspace: workspace,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      inputCubit.setDraftScope(deviceId: agent.id, sessionId: 'session-1');
      final image = await addImage();
      final gate = Completer<void>();
      conversationRepository.beforeAttachmentAdmission = () => gate.future;

      final send = inputCubit.sendMessage('steer this');
      await Future<void>.delayed(Duration.zero);

      expect(inputCubit.state.draftAttachments.single.id, image.id);
      expect(inputCubit.state.draftAttachments.single.status, DraftAttachmentStatus.uploading);
      expect(inputCubit.state.isSubmittingMessage, isTrue);

      gate.complete();
      await send;
      expect(conversationRepository.sentAttachmentRequests, hasLength(1));
      expect(inputCubit.state.draftAttachments, isEmpty);
      expect(inputCubit.state.isSubmittingMessage, isFalse);
    });

    test('in-flight upload follows only the session this send created, not another active session', () async {
      await readyRoute();
      inputCubit.setDraftScope(deviceId: agent.id, sessionId: null);
      await addImage();
      final createGate = Completer<void>();
      final admissionGate = Completer<void>();
      conversationRepository.beforeCreateSession = () => createGate.future;
      conversationRepository.beforeAttachmentAdmission = () => admissionGate.future;

      final send = inputCubit.sendMessage('look at this');
      await Future<void>.delayed(Duration.zero);

      // The user switches to an unrelated existing session while New-conversation
      // creation is still pending. That session must not capture the upload.
      messagesCubit.emitState(messagesCubit.state.copyWith(activeSessionId: 'session-other'));
      await Future<void>.delayed(Duration.zero);
      expect(
        inputCubit.draftScope,
        ConversationInputCubit.draftScopeKey(deviceId: agent.id, sessionId: null),
        reason: 'an unrelated active session must not become the submission target',
      );

      createGate.complete();
      await Future<void>.delayed(Duration.zero);
      final created = messagesCubit.state.activeSessionId!;
      expect(created, isNot('session-other'));
      inputCubit.setDraftScope(deviceId: agent.id, sessionId: created);
      expect(inputCubit.state.draftAttachments, hasLength(1), reason: 'the image follows the send-created session');
      inputCubit.setDraftScope(deviceId: agent.id, sessionId: 'session-other');
      expect(inputCubit.state.draftAttachments, isEmpty, reason: 'the unrelated session never receives the image');
      inputCubit.setDraftScope(deviceId: agent.id, sessionId: created);

      admissionGate.complete();
      await send;
      expect(inputCubit.state.draftAttachments, isEmpty);
      expect(inputCubit.state.isSubmittingMessage, isFalse);
    });

    test('retryDraftAttachment resets only the requested failed image', () async {
      await readyRoute();
      inputCubit.setDraftScope(deviceId: agent.id, sessionId: 'session-1');
      await addImage('first.png');
      await addImage('second.png', const [4, 5, 6]);
      conversationRepository.failAttachmentAdmission = true;

      await inputCubit.sendMessage('look at these');
      expect(
        inputCubit.state.draftAttachments.map((attachment) => attachment.status),
        everyElement(DraftAttachmentStatus.failed),
      );

      final first = inputCubit.state.draftAttachments.firstWhere((attachment) => attachment.name == 'first.png');
      final second = inputCubit.state.draftAttachments.firstWhere((attachment) => attachment.name == 'second.png');
      inputCubit.retryDraftAttachment(first.id);

      expect(
        inputCubit.state.draftAttachments.firstWhere((attachment) => attachment.id == first.id).status,
        DraftAttachmentStatus.ready,
      );
      expect(
        inputCubit.state.draftAttachments.firstWhere((attachment) => attachment.id == second.id).status,
        DraftAttachmentStatus.failed,
        reason: 'retryDraftAttachment(id) must not silently re-arm another failed image',
      );
    });

    test('admission failure marks only image attachments failed in a mixed draft', () async {
      await readyRoute();
      inputCubit.setDraftScope(deviceId: agent.id, sessionId: 'session-1');
      await addImage('photo.png');
      await inputCubit.addDraftAttachment(
        name: 'report.pdf',
        bytes: Uint8List.fromList(const [0x25, 0x50, 0x44, 0x46]),
        source: DraftAttachmentSource.picker,
        capability: capability,
      );
      conversationRepository.failAttachmentAdmission = true;

      await inputCubit.sendMessage('look at these');

      final statuses = {
        for (final attachment in inputCubit.state.draftAttachments) attachment.name: attachment.status,
      };
      expect(statuses['photo.png'], DraftAttachmentStatus.failed);
      expect(
        statuses['report.pdf'],
        DraftAttachmentStatus.ready,
        reason: 'non-image attachments keep today\'s ready state and never get the image upload-failed copy',
      );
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

RecoveredAttachment _recoveredAttachment({
  required String id,
  required String name,
  required String mimeType,
  required String kind,
  required String mediaId,
  required Uint8List bytes,
}) => RecoveredAttachment(
  id: id,
  safeName: name,
  mimeType: mimeType,
  kind: kind,
  byteSize: bytes.length,
  mediaId: mediaId,
  sha256: sha256.convert(bytes).toString(),
);

class _FakeAttachmentMediaLoader implements UserAttachmentMediaLoader {
  final Map<String, Uint8List> bytesByMediaId = {};
  final Map<String, Completer<Uint8List>> pendingByMediaId = {};
  final List<String> loadedMediaIds = [];
  final List<String> cancelledMediaIds = [];

  @override
  ViewImageMediaLoad loadAttachment({
    required UserMessageAttachment attachment,
    required String sessionId,
  }) {
    loadedMediaIds.add(attachment.mediaId);
    final pending = pendingByMediaId[attachment.mediaId];
    if (pending != null) {
      return ViewImageMediaLoad(
        bytes: pending.future,
        cancel: () => cancelledMediaIds.add(attachment.mediaId),
      );
    }
    final bytes = bytesByMediaId[attachment.mediaId];
    return ViewImageMediaLoad(
      bytes: bytes == null ? Future<Uint8List>.error(const FormatException('gone')) : Future.value(bytes),
      cancel: () {},
    );
  }
}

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

  @override
  Future<bool> sendMessage(
    String text, {
    MessageDeliveryIntent intent = MessageDeliveryIntent.auto,
    List<Map<String, dynamic>> attachments = const [],
    bool omitThinkingMode = false,
    SendLatencyStamp? sendStamp,
    void Function(int fileIndex, double progress)? onAttachmentUploadProgress,
    void Function(String sessionId)? onSessionCreated,
  }) async {
    if (onSend != null) return onSend!();
    return super.sendMessage(
      text,
      intent: intent,
      attachments: attachments,
      omitThinkingMode: omitThinkingMode,
      sendStamp: sendStamp,
      onAttachmentUploadProgress: onAttachmentUploadProgress,
      onSessionCreated: onSessionCreated,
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
