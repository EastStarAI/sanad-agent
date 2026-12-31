import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/devices/data/device_command_client.dart';
import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_instance_dto.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client_impl.dart';

import '../../mocks/mock_socket_service.dart';

class _RecordingCommandClient extends Fake implements DeviceCommandClient {
  _RecordingCommandClient({this.response = const {}});

  Map<String, dynamic> response;
  final List<String> commands = [];
  final List<Map<String, dynamic>> payloads = [];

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
    return Map<String, dynamic>.from(response);
  }
}

class _LegacySetupClient extends ProviderSetupClient {
  final List<String> calls = [];
  Object? updateError;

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
    DeviceConfig? agent,
  }) async {
    calls.add('update:$providerInstanceId:$defaultModel');
    if (updateError != null) throw updateError!;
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

  test('setChatDefault sends one atomic command carrying provider and model', () async {
    final commands = _RecordingCommandClient();
    final client = ProviderSetupClientImpl(
      connectionCoordinator: coordinator,
      commandClient: commands,
    );

    await client.setChatDefault(
      providerInstanceId: 'go',
      defaultModel: 'glm-5',
    );

    expect(commands.commands, ['provider.instance.set_default']);
    expect(commands.payloads.single, {
      'provider_instance_id': 'go',
      'default_model': 'glm-5',
    });
  });

  test('a refused default surfaces the Agent error code', () async {
    final commands = _RecordingCommandClient(
      response: {'error': 'chat off', 'error_code': 'chat_disabled'},
    );
    final client = ProviderSetupClientImpl(
      connectionCoordinator: coordinator,
      commandClient: commands,
    );

    await expectLater(
      client.setChatDefault(providerInstanceId: 'go', defaultModel: 'glm-5'),
      throwsA(
        isA<ProviderDefaultError>().having((e) => e.code, 'code', 'chat_disabled'),
      ),
    );
  });

  test('base setChatDefault writes the model first, then the provider', () async {
    final legacy = _LegacySetupClient();

    await legacy.setChatDefault(
      providerInstanceId: 'go',
      defaultModel: 'glm-5',
    );

    expect(legacy.calls, ['update:go:glm-5', 'default:go']);
  });

  test('base setChatDefault leaves the previous default when the model write fails', () async {
    final legacy = _LegacySetupClient()..updateError = StateError('refused');

    await expectLater(
      legacy.setChatDefault(providerInstanceId: 'go', defaultModel: 'glm-5'),
      throwsA(isA<StateError>()),
    );

    expect(legacy.calls, ['update:go:glm-5']);
  });
}
