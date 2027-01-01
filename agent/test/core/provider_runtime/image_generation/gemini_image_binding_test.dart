import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sanad_agent/core/provider_runtime/image_generation/gemini_image_binding.dart';
import 'package:sanad_agent/core/provider_runtime/image_generation/image_generation_binding.dart';
import 'package:sanad_agent/core/provider_runtime/provider_credential_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_protocol_constants.dart';
import 'package:sanad_agent/core/provider_runtime/secret_record.dart';
import 'package:test/test.dart';

import '../../../support/image_generation_test_support.dart';
import '../../../support/memory_provider_secret_store.dart';

void main() {
  const instanceId = 'gemini-image-instance-fake-1';
  const apiKey = 'AIza-test-secret-gemini-image-key';
  final fixedNow = DateTime.utc(2026, 12, 31, 12);
  late ProviderInstanceRepository repo;
  late MemoryProviderSecretStore secrets;
  late ProviderCredentialService credentials;

  Map<String, String> lowerHeaders(http.BaseRequest request) => {
    for (final entry in request.headers.entries)
      entry.key.toLowerCase(): entry.value,
  };

  Map<String, Object?> textBlock([String text = 'Here is your picture.']) => {
    'type': 'text',
    'text': text,
  };

  Map<String, Object?> imageBlock(String base64) => {
    'type': 'image',
    'data': base64,
    'mime_type': 'image/png',
  };

  Map<String, Object?> imageAddressBlock() => {
    'type': 'image',
    'uri': 'https://generativelanguage.googleapis.com/v1beta/files/fake-file',
    'mime_type': 'image/png',
  };

  String geminiReply({
    String status = 'completed',
    List<Map<String, Object?>> content = const [],
  }) => jsonEncode({
    'id': 'v1_interaction_fake',
    'object': 'interaction',
    'status': status,
    'steps': [
      {'type': 'model_output', 'content': content},
    ],
  });

  setUp(() async {
    repo = ProviderInstanceRepository.inMemory();
    secrets = MemoryProviderSecretStore();
    credentials = ProviderCredentialService(repo, secrets);
    repo.createInstance(
      ProviderInstance(
        id: instanceId,
        templateId: 'gemini',
        displayName: 'Google Gemini',
        protocol: ProviderProtocol.openaiCompatible,
        authMethod: ProviderAuthMethod.apiKey,
        baseUrl: 'https://generativelanguage.googleapis.com/v1beta/openai',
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

  GeminiImageBinding binding(MockClient client) => GeminiImageBinding(
    instanceId: instanceId,
    credentials: credentials,
    instances: repo,
    clientFactory: () => client,
    timeout: const Duration(seconds: 5),
    userAgent: 'SanadAgent/9.9.9-test',
  );

  test(
    'posts the fixed interactions endpoint with the key in the header only',
    () async {
      late http.Request sent;
      final client = MockClient((request) async {
        sent = request;
        return http.Response(
          geminiReply(
            content: [textBlock(), imageBlock(fakeGeneratedPngBase64)],
          ),
          200,
          headers: const {'content-type': 'application/json'},
        );
      });
      final outcome = await binding(client).generateImage(
        const ImageGenerationRequest(
          prompt: 'A red circle on a white background',
          quality: ImageGenerationQuality.medium,
          size: ImageGenerationSize.portrait,
        ),
      );
      expect(outcome, isA<ImageGenerationSuccess>());
      expect(sent.method, 'POST');
      expect(
        sent.url.toString(),
        'https://generativelanguage.googleapis.com/v1beta/interactions',
      );
      expect(sent.url.toString(), isNot(contains(apiKey)));
      expect(sent.followRedirects, isFalse);
      expect(sent.maxRedirects, 0);
      final headers = lowerHeaders(sent);
      expect(headers['x-goog-api-key'], apiKey);
      expect(headers.containsKey('authorization'), isFalse);
      expect(headers['content-type'], 'application/json');
      expect(headers['accept'], 'application/json');
      expect(headers['user-agent'], 'SanadAgent/9.9.9-test');
      expect(headers['api-revision'], '2026-05-20');
      final body = jsonDecode(sent.body) as Map<String, dynamic>;
      expect(body['model'], 'gemini-3.1-flash-lite-image');
      expect(body['store'], isFalse);
      expect(body.containsKey('quality'), isFalse);
      expect(body['input'], [
        {'type': 'text', 'text': 'A red circle on a white background'},
      ]);
      expect(body['response_format'], {
        'type': 'image',
        'aspect_ratio': '2:3',
        'image_size': '1K',
      });
    },
  );

  test('a source picture is sent as a documented image input block', () async {
    late http.Request sent;
    final client = MockClient((request) async {
      sent = request;
      return http.Response(
        geminiReply(content: [imageBlock(fakeGeneratedPngBase64)]),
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
    const prompt = 'Make the background lighter "✨"';
    const size = ImageGenerationSize.square;
    const prefix = 'data:image/png;base64,';
    final outcome = await image.generateImage(
      ImageGenerationRequest(
        prompt: prompt,
        size: size,
        sourcePicture: ImageGenerationSourcePicture(
          dataUri: 'data:image/png;base64,$fakeGeneratedPngBase64',
        ),
      ),
    );
    expect(outcome, isA<ImageGenerationSuccess>());
    expect(sent.url.toString(), geminiImageEndpoint);
    expect(sent.body, isNot(contains(apiKey)));
    final body = jsonDecode(sent.body) as Map<String, dynamic>;
    expect(body['model'], 'gemini-3.1-flash-lite-image');
    expect(body['input'], [
      {'type': 'text', 'text': prompt},
      {
        'type': 'image',
        'mime_type': 'image/png',
        'data': fakeGeneratedPngBase64,
      },
    ]);
    final sentData =
        ((body['input'] as List).last as Map<String, dynamic>)['data']
            as String;
    expect(base64.decode(sentData), base64.decode(fakeGeneratedPngBase64));
    final budget = image.sourcePictureLimits!.requestDataUrlBudget!(
      prompt,
      size,
    );
    expect(
      sent.bodyBytes.length + budget - prefix.length - sentData.length,
      20000000,
    );
    expect(body['response_format'], {
      'type': 'image',
      'aspect_ratio': '1:1',
      'image_size': '1K',
    });
  });

  test(
    'maps the three logical sizes to Gemini aspect ratios and keeps 1K',
    () async {
      final ratios = <String>[];
      final client = MockClient((request) async {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        ratios.add(
          (body['response_format'] as Map<String, dynamic>)['aspect_ratio']
              as String,
        );
        return http.Response(
          geminiReply(content: [imageBlock(fakeGeneratedPngBase64)]),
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
          .copyWith(baseUrl: 'https://proxy.example.com/v1beta/openai'),
    );
    final outcome = await binding(
      client,
    ).generateImage(const ImageGenerationRequest(prompt: 'A cat'));
    expect(requests, 0);
    final failure = outcome as ImageGenerationFailure;
    expect(failure.kind, ImageGenerationFailureKind.invalidRequest);
    expect(failure.message, contains('Gemini'));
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
        await GeminiImageBinding(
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

  test(
    'a completed interaction with text and no picture is a subject refusal',
    () async {
      final client = MockClient(
        (request) async => http.Response(
          geminiReply(content: [textBlock('RAW_PROVIDER_REFUSAL_TEXT')]),
          200,
        ),
      );
      final outcome = await binding(
        client,
      ).generateImage(const ImageGenerationRequest(prompt: 'A cat'));
      final failure = outcome as ImageGenerationFailure;
      expect(failure.kind, ImageGenerationFailureKind.contentRefused);
      expect(failure.message, contains('Gemini'));
      expect(failure.message, contains('refused'));
      expect(failure.message, isNot(contains('RAW_PROVIDER_REFUSAL_TEXT')));
      expect(failure.message, isNot(contains('may have been')));
    },
  );

  test(
    'a completed interaction without text or picture returned no picture',
    () async {
      final client = MockClient(
        (request) async => http.Response(geminiReply(content: const []), 200),
      );
      final outcome = await binding(
        client,
      ).generateImage(const ImageGenerationRequest(prompt: 'A cat'));
      final failure = outcome as ImageGenerationFailure;
      expect(failure.kind, ImageGenerationFailureKind.emptyData);
      expect(failure.message, contains('returned no picture'));
      expect(failure.message, isNot(contains('refused')));
    },
  );

  test(
    'a failed or incomplete status is reported as a provider fault',
    () async {
      for (final status in ['failed', 'incomplete', 'cancelled']) {
        final client = MockClient(
          (request) async => http.Response(
            geminiReply(
              status: status,
              content: [textBlock('RAW_PROVIDER_FAULT_TEXT')],
            ),
            200,
          ),
        );
        final outcome = await binding(
          client,
        ).generateImage(const ImageGenerationRequest(prompt: 'A cat'));
        final failure = outcome as ImageGenerationFailure;
        expect(failure.kind, ImageGenerationFailureKind.providerFailed);
        expect(failure.message, contains('Gemini'));
        expect(failure.message, contains('failed or incomplete'));
        expect(failure.message, isNot(contains('refused')));
        expect(failure.message, isNot(contains('RAW_PROVIDER_FAULT_TEXT')));
      }
    },
  );

  test(
    'a picture address instead of data is no picture, never downloaded',
    () async {
      var requests = 0;
      final client = MockClient((request) async {
        requests++;
        return http.Response(
          geminiReply(content: [textBlock(), imageAddressBlock()]),
          200,
        );
      });
      final outcome = await binding(
        client,
      ).generateImage(const ImageGenerationRequest(prompt: 'A cat'));
      expect(requests, 1);
      final failure = outcome as ImageGenerationFailure;
      expect(failure.kind, ImageGenerationFailureKind.emptyData);
      expect(failure.message, contains('returned no picture'));
      expect(failure.message, contains('address'));
      expect(failure.message, isNot(contains('refused')));
    },
  );

  test('an oversized response or image is refused as too large', () async {
    final client = MockClient(
      (request) async => http.Response(
        geminiReply(content: [imageBlock(fakeGeneratedPngBase64)]),
        200,
      ),
    );
    final small = await GeminiImageBinding(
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
    final bigBody = await GeminiImageBinding(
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
        geminiReply(
          content: [imageBlock(base64.encode(utf8.encode('plain text')))],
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
      expect(missingFailure.message, contains('Gemini'));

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
      expect(rejectedFailure.message, contains('Gemini'));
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
