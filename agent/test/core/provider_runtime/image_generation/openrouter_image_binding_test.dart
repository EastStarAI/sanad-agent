import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sanad_agent/core/provider_runtime/image_generation/image_generation_binding.dart';
import 'package:sanad_agent/core/provider_runtime/image_generation/openrouter_image_binding.dart';
import 'package:sanad_agent/core/provider_runtime/provider_credential_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_protocol_constants.dart';
import 'package:sanad_agent/core/provider_runtime/secret_record.dart';
import 'package:test/test.dart';

import '../../../support/image_generation_test_support.dart';
import '../../../support/memory_provider_secret_store.dart';

void main() {
  const instanceId = 'openrouter-image-instance-fake-1';
  const apiKey = 'sk-or-test-secret-image-key';
  final fixedNow = DateTime.utc(2026, 12, 31, 12);
  late ProviderInstanceRepository repo;
  late MemoryProviderSecretStore secrets;
  late ProviderCredentialService credentials;

  Map<String, String> lowerHeaders(http.BaseRequest request) => {
    for (final entry in request.headers.entries)
      entry.key.toLowerCase(): entry.value,
  };

  String openRouterReply({Map<String, Object?>? first}) => jsonEncode({
    'created': 1796921949,
    'data': [
      first ?? {'media_type': 'image/png'},
    ],
  });

  setUp(() async {
    repo = ProviderInstanceRepository.inMemory();
    secrets = MemoryProviderSecretStore();
    credentials = ProviderCredentialService(repo, secrets);
    repo.createInstance(
      ProviderInstance(
        id: instanceId,
        templateId: 'openrouter',
        displayName: 'OpenRouter',
        protocol: ProviderProtocol.openaiCompatible,
        authMethod: ProviderAuthMethod.apiKey,
        baseUrl: 'https://openrouter.ai/api/v1',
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

  OpenRouterImageBinding binding(MockClient client) => OpenRouterImageBinding(
    instanceId: instanceId,
    credentials: credentials,
    instances: repo,
    clientFactory: () => client,
    timeout: const Duration(seconds: 5),
    userAgent: 'SanadAgent/9.9.9-test',
  );

  test(
    'posts the fixed images endpoint with the key in the header only',
    () async {
      late http.Request sent;
      final client = MockClient((request) async {
        sent = request;
        return http.Response(
          openRouterReply(
            first: {
              'b64_json': fakeGeneratedPngBase64,
              'media_type': 'image/png',
            },
          ),
          200,
          headers: const {'content-type': 'application/json'},
        );
      });
      final outcome = await binding(client).generateImage(
        const ImageGenerationRequest(
          prompt: 'A red circle on a white background',
          quality: ImageGenerationQuality.high,
          size: ImageGenerationSize.landscape,
        ),
      );
      expect(outcome, isA<ImageGenerationSuccess>());
      expect(sent.method, 'POST');
      expect(sent.url.toString(), 'https://openrouter.ai/api/v1/images');
      expect(sent.url.toString(), isNot(contains(apiKey)));
      expect(sent.followRedirects, isFalse);
      expect(sent.maxRedirects, 0);
      final headers = lowerHeaders(sent);
      expect(headers['authorization'], 'Bearer $apiKey');
      expect(headers['content-type'], 'application/json');
      expect(headers['accept'], 'application/json');
      expect(headers['user-agent'], 'SanadAgent/9.9.9-test');
      final body = jsonDecode(sent.body) as Map<String, dynamic>;
      expect(body['model'], 'openai/gpt-image-2');
      expect(body['n'], 1);
      expect(body['prompt'], 'A red circle on a white background');
      expect(body['quality'], 'high');
      expect(body['aspect_ratio'], '3:2');
      expect(body['response_format'], 'b64_json');
    },
  );

  test(
    'a source picture posts the documented input_references body',
    () async {
      late http.Request sent;
      final client = MockClient((request) async {
        sent = request;
        return http.Response(
          openRouterReply(
            first: {
              'b64_json': fakeGeneratedPngBase64,
              'media_type': 'image/png',
            },
          ),
          200,
          headers: const {'content-type': 'application/json'},
        );
      });
      final image = binding(client);
      expect(image.acceptsSourcePicture, isTrue);
      expect(image.sourcePictureLimits!.mimeTypes, {
        'image/png',
        'image/jpeg',
        'image/webp',
      });
      // Shared local 20 MiB ceiling, as the model catalog advertises no
      // per-reference size limit for this model.
      expect(image.sourcePictureLimits!.maxEncodedDataUrlChars, 27962051);
      final outcome = await image.generateImage(
        ImageGenerationRequest(
          prompt: 'Make the background lighter',
          quality: ImageGenerationQuality.low,
          size: ImageGenerationSize.square,
          sourcePicture: ImageGenerationSourcePicture(
            dataUri: 'data:image/png;base64,$fakeGeneratedPngBase64',
          ),
        ),
      );
      expect(outcome, isA<ImageGenerationSuccess>());
      expect(sent.url.toString(), openRouterImageEndpoint);
      expect(sent.body, isNot(contains(apiKey)));
      final body = jsonDecode(sent.body) as Map<String, dynamic>;
      expect(body, {
        'model': 'openai/gpt-image-2',
        'prompt': 'Make the background lighter',
        'n': 1,
        'quality': 'low',
        'aspect_ratio': '1:1',
        'response_format': 'b64_json',
        'input_references': [
          {
            'type': 'image_url',
            'image_url': {
              'url': 'data:image/png;base64,$fakeGeneratedPngBase64',
            },
          },
        ],
      });
      final sentUrl =
          (((body['input_references'] as List).single
                  as Map<String, dynamic>)['image_url']
              as Map<String, dynamic>)['url']
          as String;
      expect(
        base64.decode(sentUrl.split(',').last),
        base64.decode(fakeGeneratedPngBase64),
      );
    },
  );

  test('maps the three logical sizes to OpenRouter aspect ratios', () async {
    final ratios = <String>[];
    final client = MockClient((request) async {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      ratios.add(body['aspect_ratio'] as String);
      return http.Response(
        openRouterReply(first: {'b64_json': fakeGeneratedPngBase64}),
        200,
      );
    });
    for (final size in ImageGenerationSize.values) {
      final outcome = await binding(
        client,
      ).generateImage(ImageGenerationRequest(prompt: 'A cat', size: size));
      expect(outcome, isA<ImageGenerationSuccess>());
    }
    expect(ratios, ['1:1', '2:3', '3:2']);
  });

  test('a changed connection address is refused before sending', () async {
    var requests = 0;
    final client = MockClient((request) async {
      requests++;
      return http.Response('{}', 200);
    });
    repo.update(
      repo
          .findById(instanceId)!
          .copyWith(baseUrl: 'https://proxy.example.com/api/v1'),
    );
    final outcome = await binding(
      client,
    ).generateImage(const ImageGenerationRequest(prompt: 'A cat'));
    expect(requests, 0);
    final failure = outcome as ImageGenerationFailure;
    expect(failure.kind, ImageGenerationFailureKind.invalidRequest);
    expect(failure.message, contains('OpenRouter'));
    expect(failure.message, isNot(contains(apiKey)));
  });

  test('redirects are refused and never followed', () async {
    var requests = 0;
    final client = MockClient((request) async {
      requests++;
      return http.Response(
        'RAW_REDIRECT_BODY_MARKER',
        302,
        headers: const {'location': 'https://elsewhere.example/image'},
      );
    });
    final outcome = await binding(
      client,
    ).generateImage(const ImageGenerationRequest(prompt: 'A cat'));
    expect(requests, 1);
    final failure = outcome as ImageGenerationFailure;
    expect(failure.kind, ImageGenerationFailureKind.redirectRefused);
    expect(failure.message, isNot(contains('RAW_REDIRECT_BODY_MARKER')));
  });

  test('timeout is unknown outcome and sends one request only', () async {
    var requests = 0;
    final pending = Completer<http.Response>();
    final client = MockClient((request) async {
      requests++;
      return pending.future;
    });
    final outcome =
        await OpenRouterImageBinding(
              instanceId: instanceId,
              credentials: credentials,
              instances: repo,
              clientFactory: () => client,
              timeout: const Duration(milliseconds: 25),
            )
            .generateImage(const ImageGenerationRequest(prompt: 'A cat'))
            .timeout(const Duration(seconds: 2));
    expect(requests, 1);
    final failure = outcome as ImageGenerationFailure;
    expect(failure.kind, ImageGenerationFailureKind.timedOut);
    expect(failure.unknownOutcome, isTrue);
    expect(failure.message, contains('unknown, may have been generated'));
  });

  test('an answer without inline data is returned no picture', () async {
    for (final first in [
      {'media_type': 'image/png'},
      {'url': 'https://openrouter.ai/fake-image.png', 'media_type': 'image/png'},
    ]) {
      var requests = 0;
      final client = MockClient((request) async {
        requests++;
        return http.Response(openRouterReply(first: first), 200);
      });
      final outcome = await binding(
        client,
      ).generateImage(const ImageGenerationRequest(prompt: 'A cat'));
      expect(requests, 1);
      final failure = outcome as ImageGenerationFailure;
      expect(failure.kind, ImageGenerationFailureKind.emptyData);
      expect(failure.message, contains('OpenRouter returned no picture'));
      expect(failure.message, isNot(contains('refused')));
      if (first.containsKey('url')) {
        expect(failure.message, contains('address'));
      }
    }
  });

  test('an oversized response or image is refused as too large', () async {
    final client = MockClient(
      (request) async => http.Response(
        openRouterReply(first: {'b64_json': fakeGeneratedPngBase64}),
        200,
      ),
    );
    final small = await OpenRouterImageBinding(
      instanceId: instanceId,
      credentials: credentials,
      instances: repo,
      clientFactory: () => client,
      maxBase64Chars: 8,
    ).generateImage(const ImageGenerationRequest(prompt: 'A cat'));
    expect(
      (small as ImageGenerationFailure).kind,
      ImageGenerationFailureKind.tooLarge,
    );
    final bigBody = await OpenRouterImageBinding(
      instanceId: instanceId,
      credentials: credentials,
      instances: repo,
      clientFactory: () => client,
      maxResponseBodyBytes: 16,
    ).generateImage(const ImageGenerationRequest(prompt: 'A cat'));
    expect(
      (bigBody as ImageGenerationFailure).kind,
      ImageGenerationFailureKind.tooLarge,
    );
  });

  test('non-image bytes are refused as the wrong type', () async {
    final client = MockClient(
      (request) async => http.Response(
        openRouterReply(
          first: {'b64_json': base64.encode(utf8.encode('plain text'))},
        ),
        200,
      ),
    );
    final outcome = await binding(
      client,
    ).generateImage(const ImageGenerationRequest(prompt: 'A cat'));
    final failure = outcome as ImageGenerationFailure;
    expect(failure.kind, ImageGenerationFailureKind.malformedImage);
    expect(failure.message, contains('not an image'));
  });

  test(
    'a missing key or a key echoed in an error body never appears in the failure',
    () async {
      await secrets.remove(instanceId);
      var requests = 0;
      final client = MockClient((request) async {
        requests++;
        return http.Response(
          jsonEncode({
            'error': {'message': 'Incorrect API key provided: $apiKey'},
          }),
          401,
        );
      });
      final missing = await binding(
        client,
      ).generateImage(const ImageGenerationRequest(prompt: 'A cat'));
      expect(requests, 0);
      final missingFailure = missing as ImageGenerationFailure;
      expect(missingFailure.kind, ImageGenerationFailureKind.authentication);
      expect(missingFailure.message, contains('OpenRouter'));

      await secrets.write(
        instanceId,
        SecretRecord(
          instanceId: instanceId,
          apiKey: apiKey,
          authMethod: ProviderAuthMethod.apiKey,
          status: 'configured',
        ),
      );
      final rejected = await binding(
        client,
      ).generateImage(const ImageGenerationRequest(prompt: 'A cat'));
      expect(requests, 1);
      final rejectedFailure = rejected as ImageGenerationFailure;
      expect(rejectedFailure.kind, ImageGenerationFailureKind.unauthorized);
      expect(rejectedFailure.message, contains('OpenRouter'));
      expect(rejectedFailure.message, isNot(contains(apiKey)));

      final forbidden = await binding(
        MockClient(
          (request) async => http.Response(
            jsonEncode({
              'error': {
                'message': 'Key limit exceeded: $apiKey',
                'metadata': {'limit_source': 'openrouter_key_limit'},
              },
            }),
            403,
          ),
        ),
      ).generateImage(const ImageGenerationRequest(prompt: 'A cat'));
      final forbiddenFailure = forbidden as ImageGenerationFailure;
      expect(forbiddenFailure.kind, ImageGenerationFailureKind.forbidden);
      expect(forbiddenFailure.message, contains('OpenRouter'));
      expect(forbiddenFailure.message, isNot(contains(apiKey)));

      final garbage = MockClient(
        (request) async => http.Response('not json, key $apiKey', 200),
      );
      final unreadable = await binding(
        garbage,
      ).generateImage(const ImageGenerationRequest(prompt: 'A cat'));
      expect(
        (unreadable as ImageGenerationFailure).kind,
        ImageGenerationFailureKind.malformedImage,
      );
      expect(unreadable.message, isNot(contains(apiKey)));
    },
  );
}
