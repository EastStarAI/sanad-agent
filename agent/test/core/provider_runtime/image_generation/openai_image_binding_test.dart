import 'dart:async';
import 'dart:convert';
import 'dart:io';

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

  OpenAiImageBinding binding(MockClient client) => OpenAiImageBinding(
    instanceId: instanceId,
    credentials: credentials,
    instances: repo,
    clientFactory: () => client,
    timeout: const Duration(seconds: 5),
    userAgent: 'SanadAgent/9.9.9-test',
  );

  test(
    'posts the fixed endpoint shape with the API key in the header only',
    () async {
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
        await OpenAiImageBinding(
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

  test('an oversized response or image is refused as too large', () async {
    final client = MockClient(
      (request) async => http.Response(
        jsonEncode({
          'data': [
            {'b64_json': fakeGeneratedPngBase64},
          ],
        }),
        200,
      ),
    );
    final small = await OpenAiImageBinding(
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
    final bigBody = await OpenAiImageBinding(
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

  test('a missing key or rejected key never appears in the failure', () async {
    await secrets.remove(instanceId);
    var requests = 0;
    final client = MockClient((request) async {
      requests++;
      return http.Response('{}', 401);
    });
    final missing = await binding(
      client,
    ).generateImage(const ImageGenerationRequest(prompt: 'A cat'));
    expect(requests, 0);
    final missingFailure = missing as ImageGenerationFailure;
    expect(missingFailure.kind, ImageGenerationFailureKind.authentication);
    expect(missingFailure.message, contains('OpenAI'));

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
    expect(rejectedFailure.message, isNot(contains(apiKey)));
  });

  test('a source picture posts the exact edit body to a local server', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    String? path;
    Map<String, String>? headers;
    String? body;
    server.listen((request) async {
      path = request.uri.path;
      final received = <String, String>{};
      request.headers.forEach((name, values) {
        received[name.toLowerCase()] = values.join(',');
      });
      headers = received;
      body = await utf8.decoder.bind(request).join();
      request.response
        ..headers.contentType = ContentType.json
        ..write(
          jsonEncode({
            'data': [
              {'b64_json': fakeGeneratedPngBase64},
            ],
            'quality': 'low',
            'size': '1024x1024',
          }),
        );
      await request.response.close();
    });
    final client = _LoopbackClient(server.port);
    final outcome = await OpenAiImageBinding(
      instanceId: instanceId,
      credentials: credentials,
      instances: repo,
      clientFactory: () => client,
      userAgent: 'SanadAgent/9.9.9-test',
    ).generateImage(
      const ImageGenerationRequest(
        prompt: 'Make the background lighter',
        quality: ImageGenerationQuality.low,
        size: ImageGenerationSize.square,
        sourcePicture: ImageGenerationSourcePicture(
          dataUri: 'data:image/png;base64,SOURCE_PICTURE_BASE64',
        ),
      ),
    );

    expect(outcome, isA<ImageGenerationSuccess>());
    expect(path, '/v1/images/edits');
    expect(headers!['authorization'], 'Bearer $apiKey');
    expect(headers!['content-type'], 'application/json');
    expect(headers!['accept'], 'application/json');
    expect(jsonDecode(body!), {
      'prompt': 'Make the background lighter',
      'model': openAiImageModel,
      'n': 1,
      'quality': 'low',
      'size': '1024x1024',
      'images': [
        {'image_url': 'data:image/png;base64,SOURCE_PICTURE_BASE64'},
      ],
    });
    expect(body, isNot(contains(apiKey)));
  });
}

/// Sends a fixed-address request to a loopback test server with its original
/// path, method, headers, and body, so the wire body is read over real HTTP.
class _LoopbackClient extends http.BaseClient {
  _LoopbackClient(this._port);

  final int _port;
  final http.Client _inner = http.Client();

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final bytes = await request.finalize().toBytes();
    final forwarded = http.Request(
      request.method,
      Uri.parse('http://127.0.0.1:$_port${request.url.path}'),
    )
      ..headers.addAll(request.headers)
      ..followRedirects = false
      ..maxRedirects = 0
      ..bodyBytes = bytes;
    return _inner.send(forwarded);
  }

  @override
  void close() => _inner.close();
}
