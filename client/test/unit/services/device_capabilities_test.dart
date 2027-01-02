import 'package:sanad_client/features/devices/domain/models/capability.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/domain/stores/device_capabilities_store.dart';
import 'package:sanad_client/features/conversations/domain/models/slash_command.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/fake_socket.dart';

void main() {
  test('store starts empty without hardcoded capabilities', () async {
    final socket = FakeSanadSocketService();
    socket.setConnected(true);
    final resolver = createTestResolver(cloudSocket: socket, localSocket: socket);
    final capabilities = DeviceCapabilitiesStore(resolver);

    expect(capabilities.capabilitiesByAgentId, isEmpty);
    expect(capabilities.getForAgent('agent-a'), const Capability());
    expect(capabilities.getForAgent('agent-b'), const Capability());

    capabilities.dispose();
    resolver.dispose();
    socket.dispose();
  });

  test('does not cache a correlated null response before a device is online', () async {
    final cloudSocket = FakeSanadSocketService()..setConnected(true);
    final localSocket = FakeSanadSocketService()..setConnected(true);
    final resolver = createTestResolver(
      cloudSocket: cloudSocket,
      localSocket: localSocket,
    );
    final capabilities = DeviceCapabilitiesStore(resolver);
    final remoteAgent = DeviceConfig(
      id: 'newly-paired-device',
      name: 'Remote',
      isOnline: false,
    );

    cloudSocket.autoCapabilitiesPayload = null;
    final refreshed = <String>[];
    final updates = <Map<String, Capability>>[];
    final refreshSubscription = capabilities.onRefreshed.listen(refreshed.add);
    final updateSubscription = capabilities.onUpdate.listen(updates.add);
    final beforeOnline = await capabilities.ensureFreshForAgent(remoteAgent);

    expect(beforeOnline, const Capability());
    expect(capabilities.capabilitiesByAgentId, isNot(contains(remoteAgent.id)));
    expect(refreshed, isEmpty);
    expect(updates, isEmpty);

    cloudSocket.autoCapabilitiesPayload = const {
      'supports_model_change': true,
      'supports_thinking_mode_change': true,
    };
    final afterOnline = await capabilities.ensureFreshForAgent(
      remoteAgent.copyWith(isOnline: true),
    );

    expect(afterOnline.supportsModelChange, isTrue);
    expect(afterOnline.supportsThinkingModeChange, isTrue);
    expect(capabilities.capabilitiesByAgentId, contains(remoteAgent.id));
    expect(
      cloudSocket.capturedCommands.where((command) => command['event'] == 'get_capabilities'),
      hasLength(2),
    );

    final sameCaps = await capabilities.fetchForAgent(remoteAgent.copyWith(isOnline: true));
    expect(sameCaps, afterOnline);
    expect(refreshed, [remoteAgent.id, remoteAgent.id]);
    expect(updates, [{remoteAgent.id: afterOnline}]);

    await refreshSubscription.cancel();
    await updateSubscription.cancel();
    capabilities.dispose();
    resolver.dispose();
    cloudSocket.dispose();
    localSocket.dispose();
  });

  test('stores capabilities per agent id without overwriting siblings', () async {
    final cloudSocket = FakeSanadSocketService()..setConnected(true);
    final localSocket = FakeSanadSocketService()..setConnected(true);
    final resolver = createTestResolver(
      cloudSocket: cloudSocket,
      localSocket: localSocket,
      currentDeviceId: 'device-local',
    );
    final capabilities = DeviceCapabilitiesStore(resolver);

    final localAgent = DeviceConfig(id: 'agent-local', name: 'Local', hardwareId: 'device-local', isOnline: true);
    final remoteAgent = DeviceConfig(id: 'agent-remote', name: 'Remote', hardwareId: 'device-remote', isOnline: true);

    localSocket.autoCapabilitiesPayload = const {
      'supports_stop': true,
      'thinking_stream_mode': 'delta',
    };

    final localCaps = await capabilities.ensureFreshForAgent(localAgent, force: true);

    cloudSocket.autoCapabilitiesPayload = const {
      'supports_delete_session': true,
      'thinking_stream_mode': 'snapshot',
    };

    final remoteCaps = await capabilities.ensureFreshForAgent(remoteAgent, force: true);

    expect(localCaps.thinkingStreamMode, ThinkingStreamMode.delta);
    expect(remoteCaps.thinkingStreamMode, ThinkingStreamMode.snapshot);
    expect(capabilities.getForAgent('agent-local').supportsStop, isTrue);
    expect(capabilities.getForAgent('agent-remote').supportsDeleteSession, isTrue);

    capabilities.dispose();
    resolver.dispose();
    cloudSocket.dispose();
    localSocket.dispose();
  });

  test('workspace file read capability parses strictly and participates in equality', () {
    final supported = Capability.fromJson({'workspace_file_read_v1': true});
    final versioned = Capability.fromJson({
      'workspace_file_read_v1': {'version': 1},
    });
    final absent = Capability.fromJson(const {});
    final malformed = Capability.fromJson({
      'workspace_file_read_v1': {'version': 0},
    });

    expect(supported.supportsWorkspaceFileRead, isTrue);
    expect(versioned.supportsWorkspaceFileRead, isTrue);
    expect(absent.supportsWorkspaceFileRead, isFalse);
    expect(malformed.supportsWorkspaceFileRead, isFalse);
    expect(supported, isNot(absent));
    expect(absent, malformed);
  });

  test('read aloud capability parses strictly and participates in equality', () {
    final supported = Capability.fromJson({'read_aloud': true});
    final notReady = Capability.fromJson({'read_aloud': false});
    final malformed = Capability.fromJson({'read_aloud': 'true'});
    final absent = Capability.fromJson(const {});

    // A boolean key means the Agent knows read-aloud; its value is readiness.
    expect(supported.readAloudKnown, isTrue);
    expect(supported.supportsReadAloud, isTrue);
    expect(notReady.readAloudKnown, isTrue);
    expect(notReady.supportsReadAloud, isFalse);
    expect(notReady, isNot(supported));
    expect(notReady, isNot(absent));
    expect(notReady, isNot(malformed));

    // Absent or malformed reads as an older Agent that knows nothing.
    expect(malformed.readAloudKnown, isFalse);
    expect(malformed.supportsReadAloud, isFalse);
    expect(absent.readAloudKnown, isFalse);
    expect(supported, isNot(malformed));
    expect(malformed, absent);
  });

  test('session notifications capability parses strictly and participates in equality', () {
    final supported = Capability.fromJson({'session_notifications_v1': true});
    final legacy = Capability.fromJson(const {});
    final malformed = Capability.fromJson({'session_notifications_v1': 'true'});

    expect(supported.supportsSessionNotifications, isTrue);
    expect(legacy.supportsSessionNotifications, isFalse);
    expect(malformed.supportsSessionNotifications, isFalse);
    expect(supported, isNot(legacy));
  });

  test('pending steer send-now capability parses strictly and participates in equality', () {
    final supported = Capability.fromJson({'pending_steer_send_now_v1': true});
    final absent = Capability.fromJson({'pending_steer_send_now_v1': false});
    final legacy = Capability.fromJson(const {});

    expect(supported.supportsPendingSteerSendNow, isTrue);
    expect(absent.supportsPendingSteerSendNow, isFalse);
    expect(legacy.supportsPendingSteerSendNow, isFalse);
    expect(supported, isNot(absent));
    expect(absent, legacy);
  });

  test('background tools capability parses its tool list strictly', () {
    final supported = Capability.fromJson({
      'background_tools_v1': {
        'version': 1,
        'tools': ['shell_execute'],
      },
    });
    final malformed = Capability.fromJson({
      'background_tools_v1': {'tools': 'shell_execute'},
    });
    final legacy = Capability.fromJson(const {});

    expect(supported.backgroundCapableTools, {'shell_execute'});
    expect(malformed.backgroundCapableTools, isEmpty);
    expect(legacy.backgroundCapableTools, isEmpty);
    expect(supported, isNot(legacy));
    expect(malformed, legacy);
  });

  test('background task source requires background_tools_v1.task_source at least version 1', () {
    final sourced = Capability.fromJson({
      'background_tools_v1': {'version': 1, 'tools': ['shell_execute'], 'task_source': 1},
    });
    final future = Capability.fromJson({
      'background_tools_v1': {'version': 1, 'tools': ['shell_execute'], 'task_source': 2},
    });
    final listed = Capability.fromJson({
      'background_tools_v1': {'version': 1, 'tools': ['shell_execute']},
    });
    final malformed = Capability.fromJson({
      'background_tools_v1': {'task_source': 'yes'},
    });
    final legacy = Capability.fromJson(const {});

    expect(sourced.supportsBackgroundTaskSource, isTrue);
    expect(future.supportsBackgroundTaskSource, isTrue, reason: 'higher task_source versions stay readable');
    expect(listed.supportsBackgroundTaskSource, isFalse);
    expect(malformed.supportsBackgroundTaskSource, isFalse);
    expect(legacy.supportsBackgroundTaskSource, isFalse);
    expect(sourced, isNot(listed));
    expect(
      Capability.fromJson({
        'background_tools_v1': {'version': 1, 'task_source': 0},
      }),
      legacy,
    );
  });

  test('capability equality includes list content', () {
    const first = Capability(
      supportsStop: true,
      thinkingModesList: ['fast', 'deep'],
      slashCommandsList: [SlashCommand(command: 'help', description: 'Help')],
    );
    const same = Capability(
      supportsStop: true,
      thinkingModesList: ['fast', 'deep'],
      slashCommandsList: [SlashCommand(command: 'help', description: 'Help')],
    );
    const changed = Capability(
      supportsStop: true,
      thinkingModesList: ['fast', 'balanced'],
      slashCommandsList: [SlashCommand(command: 'help', description: 'Help')],
    );

    expect(first, same);
    expect(first, isNot(changed));
  });

  test('supports_attachments alone admits with safe attachment limits', () {
    final capability = Capability.fromJson({
      'supports_attachments': true,
    });

    expect(capability.supportsAttachments, isTrue);
    expect(
      capability.attachmentMaxFileBytes,
      Capability.defaultAttachmentMaxFileBytes,
    );
    expect(
      capability.attachmentMaxFilesPerMessage,
      Capability.defaultAttachmentMaxFilesPerMessage,
    );
    expect(
      capability.attachmentMaxTotalBytesPerMessage,
      Capability.defaultAttachmentMaxTotalBytesPerMessage,
    );
  });

  test('supports_attachments false fails closed despite a rich contract', () {
    final capability = Capability.fromJson({
      'supports_attachments': false,
      'attachment_media_v1': {
        'version': 1,
        'ordered_references': true,
        'max_file_bytes': 5 * 1024 * 1024,
        'max_files_per_message': 4,
        'max_total_bytes_per_message': 20 * 1024 * 1024,
      },
    });

    expect(capability.supportsAttachments, isFalse);
    expect(capability.attachmentMaxFileBytes, 0);
    expect(capability.attachmentMaxFilesPerMessage, 0);
    expect(capability.attachmentMaxTotalBytesPerMessage, 0);
  });

  test('capability parses thinking_stream_mode from JSON', () {
    final capability = Capability.fromJson({
      'supports_stop': true,
      'thinking_stream_mode': 'snapshot',
    });

    expect(capability.supportsStop, isTrue);
    expect(capability.thinkingStreamMode, ThinkingStreamMode.snapshot);
  });

  test('capability parses model-scoped thinking source', () {
    final capability = Capability.fromJson({
      'supports_thinking_mode_change': true,
      'thinking_mode_source': 'model',
      'thinking_modes_list': ['fast', 'balanced', 'deep'],
    });

    expect(capability.usesModelThinkingControls, isTrue);
    expect(capability.thinkingModesList, isEmpty);
  });

  test('legacy capability payload keeps device thinking list', () {
    final capability = Capability.fromJson({
      'thinking_modes_list': ['fast', 'balanced', 'deep'],
    });

    expect(capability.usesModelThinkingControls, isFalse);
    expect(capability.thinkingModesList, ['fast', 'balanced', 'deep']);
  });

  test('capability parses tools v2 workspace and permission fields from JSON', () {
    final capability = Capability.fromJson({
      'supports_workspaces': true,
      'workspace_required': true,
      'workspace_scope': 'session',
      'supports_workspace_selection': true,
      'supports_local_tool_runtime': true,
      'supports_tool_permissions': true,
      'supports_tool_approvals': true,
      'permission_modes': ['default', 'full_access'],
      'permission_categories': ['workspace_write', 'network', 'shell'],
      'approval_scopes': ['once', 'command', 'session', 'workspace'],
      'local_tool_runtime_scope': 'workspace',
      'tool_protocol_version': 'tools.v2',
    });

    expect(capability.supportsWorkspaces, isTrue);
    expect(capability.workspaceRequired, isTrue);
    expect(capability.workspaceScope, WorkspaceScope.session);
    expect(capability.supportsWorkspaceSelection, isTrue);
    expect(capability.supportsLocalToolRuntime, isTrue);
    expect(capability.supportsToolPermissions, isTrue);
    expect(capability.supportsToolApprovals, isTrue);
    expect(capability.permissionModes, ['default', 'full_access']);
    expect(capability.permissionCategories, ['workspace_write', 'network', 'shell']);
    expect(capability.approvalScopes, ['once', 'command', 'session', 'workspace']);
    expect(capability.localToolRuntimeScope, LocalToolRuntimeScope.workspace);
    expect(capability.toolProtocolVersion, 'tools.v2');
  });

  test('agent_version parses from nested and flattened payloads with equality', () {
    final nested = Capability.fromJson({
      'capabilities': {'agent_version': '2.3.4'},
    });
    final flattened = Capability.fromJson({'agent_version': '2.3.4'});
    final padded = Capability.fromJson({'agent_version': ' 2.3.4 '});
    final absent = Capability.fromJson(const {});
    final blank = Capability.fromJson({'agent_version': '   '});

    expect(nested.agentVersion, '2.3.4');
    expect(flattened.agentVersion, '2.3.4');
    expect(padded.agentVersion, '2.3.4');
    expect(absent.agentVersion, isNull);
    expect(blank.agentVersion, isNull);
    expect(nested, flattened);
    expect(padded, nested);
    expect(nested, isNot(absent));
    expect(blank, absent);
  });

  group('malformed capability values are ignored, never thrown', () {
    const malformed = <Object?>[
      'full_access',
      7,
      {'value': 1},
    ];
    const listFields = <String>[
      'permission_modes',
      'permission_categories',
      'approval_scopes',
      'thinking_modes_list',
      'workplaces_list',
    ];

    Map<String, List<String>> readLists(Map<String, dynamic> json) {
      final capability = Capability.fromJson(json);
      return {
        'permission_modes': capability.permissionModes,
        'permission_categories': capability.permissionCategories,
        'approval_scopes': capability.approvalScopes,
        'thinking_modes_list': capability.thinkingModesList,
        'workplaces_list': capability.workplacesList,
      };
    }

    for (final field in listFields) {
      test('$field of a wrong type reads as an empty list', () {
        for (final value in malformed) {
          expect(readLists({field: value})[field], isEmpty);
        }
      });

      test('$field keeps valid neighbours and drops a wrong-typed entry', () {
        expect(readLists({field: ['first', 7, 'second']})[field], [
          'first',
          'second',
        ]);
      });

      test('$field sound list is unchanged', () {
        expect(readLists({field: ['first', 'second']})[field], [
          'first',
          'second',
        ]);
      });
    }

    test('malformed map fields are ignored and valid neighbours are kept', () {
      for (final field in ['appearance', 'attachment_media_v1', 'capabilities']) {
        for (final value in malformed) {
          expect(() => Capability.fromJson({field: value}), returnsNormally);
        }
      }
      final capability = Capability.fromJson({
        'appearance': 'dark',
        'dictation_unavailable_reason': 5,
        'tool_protocol_version': 2,
        'agent_version': 3,
        'supports_attachments': true,
        'attachment_media_v1': {
          'version': 1,
          'ordered_references': true,
          'max_file_bytes': 'huge',
        },
        'supports_stop': true,
      });
      expect(capability.appearance, isNull);
      expect(capability.dictationUnavailableReason, isNull);
      expect(capability.toolProtocolVersion, isNull);
      expect(capability.agentVersion, isNull);
      expect(
        capability.attachmentMaxFileBytes,
        Capability.defaultAttachmentMaxFileBytes,
      );
      expect(capability.supportsStop, isTrue);
    });

    test('a malformed capability flag is not offered, neighbours are kept', () {
      final capability = Capability.fromJson({
        'supports_stop': 'true',
        'supports_delete_session': true,
      });
      expect(capability.supportsStop, isFalse);
      expect(capability.supportsDeleteSession, isTrue);
      for (final flag in ['supports_stop', 'supports_workspaces', 'workspace_required']) {
        for (final value in malformed) {
          expect(() => Capability.fromJson({flag: value}), returnsNormally);
        }
      }
    });

    test('malformed slash command entries are dropped', () {
      expect(
        Capability.fromJson({'slash_commands_list': 'help'}).slashCommandsList,
        isEmpty,
      );
      final mixed = Capability.fromJson({
        'slash_commands_list': [
          {'command': 'help', 'description': 'Help'},
          'bad',
          {'command': 7, 'description': 'not a command'},
          {'description': 'missing command'},
          {'command': 'status', 'description': 7},
          {'command': 'legacy'},
        ],
      });
      expect(mixed.slashCommandsList, const [
        SlashCommand(command: 'help', description: 'Help'),
        SlashCommand(command: 'status', description: ''),
        SlashCommand(command: 'legacy', description: ''),
      ]);
    });
  });
}
