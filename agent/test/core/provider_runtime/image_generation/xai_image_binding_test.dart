import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sanad_agent/core/provider_runtime/image_generation/image_generation_binding.dart';
import 'package:sanad_agent/core/provider_runtime/image_generation/xai_image_binding.dart';
import 'package:sanad_agent/core/provider_runtime/provider_credential_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_protocol_constants.dart';
import 'package:sanad_agent/core/provider_runtime/secret_record.dart';
import 'package:test/test.dart';

import '../../../support/image_generation_test_support.dart';
import '../../../support/memory_provider_secret_store.dart';

void main() {
  const instanceId = 'xai-image-instance-fake-1';
  const apiKey = 'xai-test-secret-image-key';
  final fixedNow = DateTime.utc(2026, 12, 31, 12);
  late ProviderInstanceRepository repo;
  late MemoryProviderSecretStore secrets;
  late ProviderCredentialService credentials;

  Map<String, String> lowerHeaders(http.BaseRequest request) => {
    for (final entry in request.headers.entries)
      entry.key.toLowerCase(): entry.value,
  };

  String xaiReply({Map<String, Object?>? first}) => jsonEncode({
    'data': [
      first ?? {'mime_type': 'image/png'},
    ],
  });

  setUp(() async {
    repo = ProviderInstanceRepository.inMemory();
    secrets = MemoryProviderSecretStore();
    credentials = ProviderCredentialService(repo, secrets);
    repo.createInstance(
      ProviderInstance(
        id: instanceId,
        templateId: 'xai',
        displayName: 'xAI Grok',
        protocol: ProviderProtocol.openaiCompatible,
        authMethod: ProviderAuthMethod.apiKey,
        baseUrl: 'https://api.grok.com/v1',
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

  XaiImageBinding binding(MockClient client) => XaiImageBinding(
    instanceId: instanceId,
    credentials: credentials,
    instances: repo,
    clientFactory: () => client,
    timeout: const Duration(seconds: 5),
    userAgent: 'SanadAgent/9.9.9-test',
  );

  test(
    'a source picture posts the documented edit body to the edits endpoint',
    () async {
      late http.Request sent;
      final client = MockClient((request) async {
        sent = request;
        return http.Response(
          xaiReply(first: {'b64_json': fakeGeneratedPngBase64}),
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
      // Shared local 20 MiB ceiling, as no service size limit is documented.
      expect(image.sourcePictureLimits!.maxEncodedDataUrlChars, 27962051);
      final outcome = await image.generateImage(
        ImageGenerationRequest(
          prompt: 'Make the background lighter',
          quality: ImageGenerationQuality.high,
          size: ImageGenerationSize.landscape,
          sourcePicture: ImageGenerationSourcePicture(
            dataUri: 'data:image/png;base64,$fakeGeneratedPngBase64',
          ),
        ),
      );
      expect(outcome, isA<ImageGenerationSuccess>());
      expect(sent.url.toString(), 'https://api.grok.com/v1/images/edits');
      expect(sent.method, 'POST');
      expect(sent.followRedirects, isFalse);
      expect(sent.maxRedirects, 0);
      expect(lowerHeaders(sent)['authorization'], 'Bearer $apiKey');
      expect(sent.body, isNot(contains(apiKey)));
      final body = jsonDecode(sent.body) as Map<String, dynamic>;
      expect(body, {
        'model': 'grok-imagine-image',
        'prompt': 'Make the background lighter',
        'n': 1,
        'response_format': 'b64_json',
        'image': {'url': 'data:image/png;base64,$fakeGeneratedPngBase64'},
      });
      final sentUrl =
          (body['image'] as Map<String, dynamic>)['url'] as String;
      expect(
        base64.decode(sentUrl.split(',').last),
        base64.decode(fakeGeneratedPngBase64),
      );
    },
  );

  test(
    'posts the fixed images endpoint with the key in the header only',
    () async {
      late http.Request sent;
      final client = MockClient((request) async {
        sent = request;
        return http.Response(
          xaiReply(
            first: {
              'b64_json': fakeGeneratedPngBase64,
              'mime_type': 'image/png',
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
      expect(sent.url.toString(), 'https://api.grok.com/v1/images/generations');
      expect(sent.url.toString(), isNot(contains(apiKey)));
      expect(sent.followRedirects, isFalse);
      expect(sent.maxRedirects, 0);
      final headers = lowerHeaders(sent);
      expect(headers['authorization'], 'Bearer $apiKey');
      expect(headers['content-type'], 'application/json');
      expect(headers['accept'], 'application/json');
      expect(headers['user-agent'], 'SanadAgent/9.9.9-test');
      final body = jsonDecode(sent.body) as Map<String, dynamic>;
      expect(body['model'], 'grok-imagine-image');
      expect(body['n'], 1);
      expect(body['prompt'], 'A red circle on a white background');
      expect(body['aspect_ratio'], '3:2');
      expect(body['response_format'], 'b64_json');
      expect(body.containsKey('quality'), isFalse);
    },
  );

  test('maps the three logical sizes to xAI aspect ratios', () async {
    final ratios = <String>[];
    final client = MockClient((request) async {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      ratios.add(body['aspect_ratio'] as String);
      return http.Response(
        xaiReply(first: {'b64_json': fakeGeneratedPngBase64}),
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

  test(
    'the legacy official address is accepted but calls the fixed endpoint',
    () async {
      repo.update(
        repo.findById(instanceId)!.copyWith(baseUrl: 'https://api.x.ai/v1'),
      );
      late http.Request sent;
      final client = MockClient((request) async {
        sent = request;
        return http.Response(
          xaiReply(first: {'b64_json': fakeGeneratedPngBase64}),
          200,
        );
      });
      final outcome = await binding(
        client,
      ).generateImage(const ImageGenerationRequest(prompt: 'A cat'));
      expect(outcome, isA<ImageGenerationSuccess>());
      expect(sent.url.toString(), 'https://api.grok.com/v1/images/generations');
    },
  );

  test('a changed connection address is refused before sending', () async {
    var requests = 0;
    final client = MockClient((request) async {
      requests++;
      return http.Response('{}', 200);
    });
    repo.update(
      repo
          .findById(instanceId)!
          .copyWith(baseUrl: 'https://proxy.example.com/v1'),
    );
    final outcome = await binding(
      client,
    ).generateImage(const ImageGenerationRequest(prompt: 'A cat'));
    expect(requests, 0);
    final failure = outcome as ImageGenerationFailure;
    expect(failure.kind, ImageGenerationFailureKind.invalidRequest);
    expect(failure.message, contains('xAI'));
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
        await XaiImageBinding(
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
      {'mime_type': 'image/png'},
      {'url': 'https://imgen.x.ai/fake-image.png', 'mime_type': 'image/png'},
    ]) {
      var requests = 0;
      final client = MockClient((request) async {
        requests++;
        return http.Response(xaiReply(first: first), 200);
      });
      final outcome = await binding(
        client,
      ).generateImage(const ImageGenerationRequest(prompt: 'A cat'));
      expect(requests, 1);
      final failure = outcome as ImageGenerationFailure;
      expect(failure.kind, ImageGenerationFailureKind.emptyData);
      expect(failure.message, contains('xAI returned no picture'));
      expect(failure.message, isNot(contains('refused')));
      if (first.containsKey('url')) {
        expect(failure.message, contains('address'));
      }
    }
  });

  test('an oversized response or image is refused as too large', () async {
    final client = MockClient(
      (request) async => http.Response(
        xaiReply(first: {'b64_json': fakeGeneratedPngBase64}),
        200,
      ),
    );
    final small = await XaiImageBinding(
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
    final bigBody = await XaiImageBinding(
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
        xaiReply(first: {'b64_json': base64.encode(utf8.encode('plain text'))}),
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
      expect(missingFailure.message, contains('xAI'));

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
      expect(rejectedFailure.message, contains('xAI'));
      expect(rejectedFailure.message, isNot(contains(apiKey)));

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
