import 'dart:io';

import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/capabilities.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/capabilities_loader.dart';
import 'package:sanad_agent/interfaces/runtime/local_workspace_runtime_service.dart';
import 'package:test/test.dart';

/// Capability loading only needs the slash-command catalog, and this test is
/// about the advertised Agent version rather than workspace discovery.
class _EmptyWorkspaceRuntimeService extends LocalWorkspaceRuntimeService {
  _EmptyWorkspaceRuntimeService({required super.sanadHomePath});

  @override
  Future<List<Map<String, dynamic>>> searchSlashCommands({
    String? query,
    String? workspaceId,
  }) async => const [];
}

void main() {
  test('AgentCapabilities defaults advertise model-scoped thinking source', () {
    final capabilities = AgentCapabilities(displayName: 'Sanad Agent');

    expect(capabilities.thinkingModeSource, 'model');
    expect(capabilities.thinkingModes, isEmpty);
    expect(
      capabilities.toJson()['capabilities']['thinking_mode_source'],
      'model',
    );
    expect(
      capabilities.toJson()['capabilities']['thinking_modes_list'],
      isEmpty,
    );
  });

  test('AgentCapabilities advertises pending_steer_send_now_v1', () {
    final capabilities = AgentCapabilities(displayName: 'Sanad Agent');

    expect(
      capabilities.toJson()['capabilities']['pending_steer_send_now_v1'],
      isTrue,
    );
  });

  test('AgentCapabilities advertises session_notifications_v1', () {
    final capabilities = AgentCapabilities(displayName: 'Sanad Agent');

    expect(
      capabilities.toJson()['capabilities']['session_notifications_v1'],
      isTrue,
    );
  });

  test('AgentCapabilities advertises conversation_hooks_v1', () {
    final capabilities = AgentCapabilities(displayName: 'Sanad Agent');

    expect(
      capabilities.toJson()['capabilities']['conversation_hooks_v1'],
      isTrue,
    );
  });

  test('AgentCapabilities serializes agent_version inside nested capabilities', () {
    final capabilities = AgentCapabilities(
      displayName: 'Sanad Agent',
      agentVersion: '1.2.3',
    );

    final payload = capabilities.toJson();

    expect(payload['capabilities']['agent_version'], '1.2.3');
    expect(payload.containsKey('agent_version'), isFalse);
    expect(payload['bridge_version'], '1.0.0');
  });

  test('AgentCapabilities omits agent_version when not reported', () {
    final payload = AgentCapabilities(displayName: 'Sanad Agent').toJson();

    expect(payload['capabilities'].containsKey('agent_version'), isFalse);
  });

  test('loadSanadCapabilities advertises the running Agent version', () async {
    final tempDir = Directory.systemTemp.createTempSync(
      'sanad-capabilities-test',
    );
    addTearDown(() async {
      if (getIt.isRegistered<LocalWorkspaceRuntimeService>()) {
        await getIt.unregister<LocalWorkspaceRuntimeService>();
      }
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });
    if (getIt.isRegistered<LocalWorkspaceRuntimeService>()) {
      await getIt.unregister<LocalWorkspaceRuntimeService>();
    }
    getIt.registerSingleton<LocalWorkspaceRuntimeService>(
      _EmptyWorkspaceRuntimeService(sanadHomePath: tempDir.path),
    );

    final capabilities = await loadSanadCapabilities();

    expect(
      capabilities.toJson()['capabilities']['agent_version'],
      loadAgentVersion(),
    );
  });
}
