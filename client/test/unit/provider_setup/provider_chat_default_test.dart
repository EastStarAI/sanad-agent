import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/devices/data/device_command_client.dart';
import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_instance_dto.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client_impl.dart';

import '../../mocks/mock_socket_service.dart';

/// A command fake that speaks like the Agent on the other end of the socket.
///
/// With [supportsAtomic] false it is the pre-change (legacy) Agent: its
/// readiness payload carries no atomic-default advertisement and its
/// `set_default` handler ignores `default_model`, committing only the
/// provider default. [mutations] records every write the legacy handler
/// would have committed, so a test can prove the production client sent none.
class _AgentCommandFake extends Fake implements DeviceCommandClient {
  _AgentCommandFake({this.supportsAtomic = true, this.refuseCode});

  final bool supportsAtomic;
  final String? refuseCode;
  final List<String> commands = [];
  final List<Map<String, dynamic>> payloads = [];
  final List<String> mutations = [];

  @override
  Future<Map<String, dynamic>> request({
    required DeviceConfig device,
    required String command,
    required String expectedEvent,
    Set<String>? acceptedEvents,
    Map<String, dynamic> payload = const {},
    Duration timeout = const Duration(seconds: 10),
    bool Function(Map<String, dynamic> payload)? payloadMatches,
  }) async {
    commands.add(command);
    payloads.add(Map<String, dynamic>.from(payload));
    switch (command) {
      case 'provider.setup_status':
        return {
          'has_provider': true,
          'runtime_ready': true,
          if (supportsAtomic) 'supports_atomic_chat_default': true,
        };
      case 'provider.instance.set_default':
        final refused = refuseCode;
        mutations.add('set_default:${payload['provider_instance_id']}');
        if (refused != null) {
          return {'error': 'refused', 'error_code': refused};
        }
        // The legacy handler echoes no model: it never saw the field.
        return {
          'is_default': true,
          if (supportsAtomic) 'default_model': payload['default_model'],
        };
      default:
        return const {};
    }
  }
}

class _LegacySetupClient extends ProviderSetupClient {
  final List<String> calls = [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);

  @override
  Future<ProviderInstanceDto> updateInstance({
    required String providerInstanceId,
    String? displayName,
    String? defaultModel,
    String? baseUrl,
    String? protocol,
    int? requestsPerMinute,
    bool? allowAutoFailover,
    Map<String, bool>? abilities,
    DeviceConfig? agent,
  }) async {
    calls.add('update:$providerInstanceId:$defaultModel');
    return ProviderInstanceDto.fromJson({
      'id': providerInstanceId,
      'template_id': 'opencode-go',
      'display_name': 'OpenCode Go',
      'protocol': 'openai_compatible',
      'auth_method': 'api_key',
      'default_model': defaultModel,
      'status': 'ready',
      'is_default': true,
      'config_revision': 1,
      'credential_revision': 1,
    });
  }

  @override
  Future<void> setInstanceDefault({
    required String providerInstanceId,
    DeviceConfig? agent,
  }) async {
    calls.add('default:$providerInstanceId');
  }
}

void main() {
  late FakeSanadSocketService local;
  late FakeSanadSocketService cloud;
  late DeviceConnectionCoordinator coordinator;

  setUp(() {
    local = FakeSanadSocketService()..setConnected(true);
    cloud = FakeSanadSocketService()..setConnected(true);
    coordinator = DeviceConnectionCoordinator(
      cloudSocketService: cloud,
      localSocketService: local,
      currentDeviceId: 'this-hardware',
    );
  });

  tearDown(() {
    coordinator.dispose();
    local.dispose();
    cloud.dispose();
  });

  ProviderSetupClientImpl clientFor(_AgentCommandFake fake) => ProviderSetupClientImpl(
    connectionCoordinator: coordinator,
    commandClient: fake,
  );

  test('supported Agent: probe first, then one atomic command', () async {
    final fake = _AgentCommandFake();
    final client = clientFor(fake);

    await client.setChatDefault(
      providerInstanceId: 'go',
      defaultModel: 'glm-5',
    );

    expect(fake.commands, [
      'provider.setup_status',
      'provider.instance.set_default',
    ]);
    expect(fake.payloads.last, {
      'provider_instance_id': 'go',
      'default_model': 'glm-5',
    });
    expect(fake.mutations, ['set_default:go']);
  });

  test('legacy Agent: nothing is written and the reason is typed', () async {
    final fake = _AgentCommandFake(supportsAtomic: false);
    final client = clientFor(fake);

    await expectLater(
      client.setChatDefault(providerInstanceId: 'go', defaultModel: 'glm-5'),
      throwsA(
        isA<ProviderDefaultError>().having(
          (e) => e.code,
          'code',
          'atomic_chat_default_unsupported',
        ),
      ),
    );

    // Support was detected before any mutating request: the only command
    // sent is the read-only readiness probe, and the legacy handler's
    // mutation log stays empty, so the previous pair survives untouched.
    expect(fake.commands, ['provider.setup_status']);
    expect(fake.mutations, isEmpty);
  });

  test('a refused default surfaces the Agent error code', () async {
    final fake = _AgentCommandFake(refuseCode: 'chat_disabled');
    final client = clientFor(fake);

    await expectLater(
      client.setChatDefault(providerInstanceId: 'go', defaultModel: 'glm-5'),
      throwsA(
        isA<ProviderDefaultError>().having((e) => e.code, 'code', 'chat_disabled'),
      ),
    );
  });

  test('base setChatDefault writes nothing and refuses as unsupported', () async {
    final legacy = _LegacySetupClient();

    await expectLater(
      legacy.setChatDefault(providerInstanceId: 'go', defaultModel: 'glm-5'),
      throwsA(
        isA<ProviderDefaultError>().having(
          (e) => e.code,
          'code',
          'atomic_chat_default_unsupported',
        ),
      ),
    );

    expect(legacy.calls, isEmpty);
  });
}
