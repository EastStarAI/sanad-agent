/// Task 1384: the production provider directory reports a credential known
/// invalid from local state only, with no network call.
library;

import 'package:sanad_agent/core/provider_runtime/provider_instance.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_protocol_constants.dart';
import 'package:sanad_agent/core/provider_runtime/secret_record.dart';
import 'package:sanad_agent/infrastructure/stt/cloud_provider_directory.dart';
import 'package:test/test.dart';

import '../support/memory_provider_secret_store.dart';

ProviderInstance _instance(String id, {String status = InstanceStatus.ready}) =>
    ProviderInstance(
      id: id,
      templateId: 'gemini',
      displayName: 'Gemini',
      protocol: ProviderProtocol.openaiCompatible,
      authMethod: ProviderAuthMethod.apiKey,
      status: status,
      createdAt: DateTime.utc(2027, 1, 1),
      updatedAt: DateTime.utc(2027, 1, 1),
    );

void main() {
  late ProviderInstanceRepository instances;
  late MemoryProviderSecretStore secrets;
  late ProviderRuntimeCloudDirectory directory;

  setUp(() {
    instances = ProviderInstanceRepository.inMemory();
    secrets = MemoryProviderSecretStore();
    instances.createInstance(_instance('conn-1'));
    directory = ProviderRuntimeCloudDirectory(instances, secrets);
  });

  test('a stored key with a healthy sign-in is usable', () async {
    await secrets.write(
      'conn-1',
      const SecretRecord(
        instanceId: 'conn-1',
        apiKey: 'test-key',
        authMethod: ProviderAuthMethod.apiKey,
      ),
    );
    expect(directory.apiKey('conn-1'), 'test-key');
    expect(directory.signInInvalid('conn-1'), isFalse);
  });

  test('a relogin-required or expired sign-in is known invalid', () async {
    await secrets.write(
      'conn-1',
      const SecretRecord(
        instanceId: 'conn-1',
        apiKey: 'test-key',
        status: 'relogin_required',
        authMethod: ProviderAuthMethod.apiKey,
      ),
    );
    expect(directory.signInInvalid('conn-1'), isTrue);

    await secrets.write(
      'conn-1',
      SecretRecord(
        instanceId: 'conn-1',
        accessToken: 'token',
        expiresAt: DateTime.utc(2020).millisecondsSinceEpoch,
        authMethod: ProviderAuthMethod.deviceCode,
      ),
    );
    expect(directory.signInInvalid('conn-1'), isTrue);
  });

  test('a connection the runtime marked needs_auth is known invalid', () async {
    instances.update(_instance('conn-1', status: InstanceStatus.needsAuth));
    expect(directory.signInInvalid('conn-1'), isTrue);
  });
}
