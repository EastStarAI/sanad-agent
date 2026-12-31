import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sanad_agent/core/provider_runtime/image_generation/image_generation_binding.dart';
import 'package:sanad_agent/core/provider_runtime/image_generation/openai_image_binding.dart';
import 'package:sanad_agent/core/provider_runtime/provider_credential_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_protocol_constants.dart';
import 'package:sanad_agent/core/provider_runtime/secret_record.dart';
import 'package:test/test.dart';

import '../../../support/image_generation_test_support.dart';
import '../../../support/memory_provider_secret_store.dart';

void main() {
  const instanceId = 'openai-image-instance-fake-1';
  const apiKey = 'sk-test-secret-openai-image-key';
  final fixedNow = DateTime.utc(2026, 12, 31, 12);
  late ProviderInstanceRepository repo;
  late MemoryProviderSecretStore secrets;
  late ProviderCredentialService credentials;

  Map<String, String> lowerHeaders(http.BaseRequest request) => {
    for (final entry in request.headers.entries)
      entry.key.toLowerCase(): entry.value,
  };

  setUp(() async {
    repo = ProviderInstanceRepository.inMemory();
    secrets = MemoryProviderSecretStore();
    credentials = ProviderCredentialService(repo, secrets);
    repo.createInstance(
      ProviderInstance(
        id: instanceId,
        templateId: 'openai',
        displayName: 'OpenAI',
        protocol: ProviderProtocol.openaiCompatible,
        authMethod: ProviderAuthMethod.apiKey,
        baseUrl: 'https://api.openai.com/v1',
        status: InstanceStatus.ready,
        createdAt: fixedNow,
        updatedAt: fixedNow,
      ),
    );
    await secrets.write(
      instanceId,
      SecretRecord(
        instanceId: instanceId,
        apiKey: apiKey,
        authMethod: ProviderAuthMethod.apiKey,
        status: 'configured',
      ),
    );
  });

  OpenAiImageBinding binding(MockClient client, {String? baseUrl}) =>
      OpenAiImageBinding(
        instanceId: instanceId,
        credentials: credentials,
        baseUrl: baseUrl ?? 'https://api.openai.com/v1',
        clientFactory: () => client,
        timeout: const Duration(seconds: 5),
        userAgent: 'SanadAgent/9.9.9-test',
      );

  test('posts the fixed endpoint shape with the API key in the header only', () async {
    late http.Request sent;
    final client = MockClient((request) async {
      sent = request;
      return http.Response(
        jsonEncode({
          'data': [
            {'b64_json': fakeGeneratedPngBase64},
          ],
          'quality': 'low',
          'size': '1024x1024',
        }),
        200,
        headers: const {'content-type': 'application/json'},
      );
    });
    final outcome = await binding(client).generateImage(
      const ImageGenerationRequest(
        prompt: 'A red circle on a white background',
        quality: ImageGenerationQuality.low,
        size: ImageGenerationSize.portrait,
      ),
    );
    expect(outcome, isA<ImageGenerationSuccess>());
    expect(sent.method, 'POST');
    expect(sent.url.toString(), openAiImageEndpoint);
    expect(sent.followRedirects, isFalse);
    expect(sent.maxRedirects, 0);
    final headers = lowerHeaders(sent);
    expect(headers['authorization'], 'Bearer $apiKey');
    expect(headers['content-type'], 'application/json');
    expect(headers['accept'], 'application/json');
    expect(headers['user-agent'], 'SanadAgent/9.9.9-test');
    final body = jsonDecode(sent.body) as Map<String, dynamic>;
    expect(body['model'], openAiImageModel);
    expect(body['n'], 1);
    expect(body['prompt'], 'A red circle on a white background');
    expect(body['quality'], 'low');
    expect(body['size'], '1024x1536');
  });
}
