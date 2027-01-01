import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sanad_agent/capabilities/image/image_policy.dart';
import 'package:sanad_agent/core/provider_runtime/image_generation/codex_image_binding.dart';
import 'package:sanad_agent/core/provider_runtime/image_generation/image_generation_binding.dart';
import 'package:sanad_agent/core/provider_runtime/provider_credential_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_protocol_constants.dart';
import 'package:sanad_agent/core/provider_runtime/secret_record.dart';
import 'package:test/test.dart';

import '../../../support/image_generation_test_support.dart';
import '../../../support/memory_provider_secret_store.dart';

class _FailingHttpClient implements HttpClient {
  int opens = 0;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async {
    opens++;
    throw const SocketException('synthetic connection failure');
  }

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  const instanceId = 'codex-image-instance-fake-1';
  final fixedNow = DateTime.utc(2026, 12, 31, 12);
  late ProviderInstanceRepository repo;
  late MemoryProviderSecretStore secrets;
  late ProviderCredentialService credentials;

  Map<String, String> lowerHeaders(http.BaseRequest request) => {
    for (final entry in request.headers.entries)
      entry.key.toLowerCase(): entry.value,
  };

  http.Response imageSuccess({
    String b64 = fakeGeneratedPngBase64,
    String quality = 'low',
    String size = '1024x1024',
  }) => http.Response(
    jsonEncode({
      'data': [
        {'b64_json': b64},
      ],
      'quality': quality,
      'size': size,
    }),
    200,
    headers: const {'content-type': 'application/json'},
  );

  Future<void> seedCredential({
    String? token,
    int? expiresAt,
    String? refreshToken,
    String status = 'authenticated',
  }) async {
    await credentials.writeOAuthBundle(
      instanceId,
      SecretRecord(
        instanceId: instanceId,
        accessToken: token ?? fakeCodexAccessToken(),
        refreshToken: refreshToken,
        expiresAt:
            expiresAt ??
            fixedNow.add(const Duration(hours: 1)).millisecondsSinceEpoch,
        status: status,
        authMethod: ProviderAuthMethod.deviceCode,
      ),
    );
  }

  CodexImageBinding buildBinding(
    MockClient client, {
    Duration timeout = const Duration(seconds: 5),
    int maxBase64Chars = codexImageMaxBase64Chars,
    int maxResponseBodyBytes = codexImageMaxResponseBodyBytes,
  }) => CodexImageBinding(
    instanceId: instanceId,
    credentials: credentials,
    clientFactory: () => client,
    timeout: timeout,
    userAgent: 'SanadAgent/9.9.9-test',
    now: () => fixedNow,
    maxBase64Chars: maxBase64Chars,
    maxResponseBodyBytes: maxResponseBodyBytes,
    turnIdGenerator: () => 'turn-fake-fixed-1',
  );

  setUp(() async {
    repo = ProviderInstanceRepository.inMemory();
    secrets = MemoryProviderSecretStore();
    credentials = ProviderCredentialService(repo, secrets);
    repo.createInstance(
      ProviderInstance(
        id: instanceId,
        templateId: 'openai-codex',
        displayName: 'Fake Codex',
        protocol: ProviderProtocol.openaiCompatible,
        authMethod: ProviderAuthMethod.deviceCode,
        baseUrl: 'https://chatgpt.com/backend-api/codex',
        status: InstanceStatus.ready,
        createdAt: fixedNow,
        updatedAt: fixedNow,
      ),
    );
    await seedCredential();
  });

  test('production transport ignores ambient package:http clients', () async {
    final transport = _FailingHttpClient();
    var ambientSends = 0;
    final outcome = await HttpOverrides.runZoned(
      () => http.runWithClient(
        () => CodexImageBinding(
          instanceId: instanceId,
          credentials: credentials,
          now: () => fixedNow,
        ).generateImage(const ImageGenerationRequest(prompt: 'A red circle')),
        () => MockClient((_) async {
          ambientSends++;
          return http.Response('', 503);
        }),
      ),
      createHttpClient: (_) => transport,
    );
    expect(ambientSends, 0);
    expect(transport.opens, 1);
    expect(outcome, isA<ImageGenerationFailure>());
    expect((outcome as ImageGenerationFailure).unknownOutcome, isTrue);
  });

  test('does not expose arbitrary success metadata to the tool result', () async {
    final binding = buildBinding(
      MockClient((_) async => imageSuccess(
        quality: fakeCodexAccessToken(),
        size: fakeCodexAccountId,
      )),
    );
    final outcome = await binding.generateImage(
      const ImageGenerationRequest(prompt: 'A red circle'),
    );
    expect(outcome, isA<ImageGenerationSuccess>());
    final success = outcome as ImageGenerationSuccess;
    expect(success.reportedQuality == null, isTrue);
    expect(success.reportedSize == null, isTrue);
  });

  test('sends exactly one exact POST and derives identity headers', () async {
    final requests = <http.BaseRequest>[];
    final bodies = <String>[];
    final binding = buildBinding(
      MockClient((request) async {
        requests.add(request);
        bodies.add(request.body);
        return imageSuccess(quality: 'low', size: '1024x1024');
      }),
    );

    final outcome = await binding.generateImage(
      const ImageGenerationRequest(
        prompt: 'A single red circle centred on a white background',
        quality: ImageGenerationQuality.low,
        size: ImageGenerationSize.square,
      ),
    );

    expect(outcome, isA<ImageGenerationSuccess>());
    final success = outcome as ImageGenerationSuccess;
    expect(success.statusCode, 200);
    expect(success.bytes, base64.decode(fakeGeneratedPngBase64));
    expect(success.reportedQuality, 'low');
    expect(success.reportedSize, '1024x1024');

    expect(requests, hasLength(1));
    final request = requests.single;
    expect(request.method, 'POST');
    expect(
      request.url.toString(),
      'https://chatgpt.com/backend-api/codex/images/generations',
    );
    expect(request.followRedirects, isFalse);
    expect(request.maxRedirects, 0);
    expect(request.persistentConnection, isFalse);
    expect(jsonDecode(bodies.single), {
      'prompt': 'A single red circle centred on a white background',
      'model': 'gpt-image-2',
      'n': 1,
      'quality': 'low',
      'size': '1024x1024',
      'background': 'opaque',
    });

    final headers = lowerHeaders(request);
    expect(
      headers['authorization'],
      'Bearer ${fakeCodexAccessToken()}',
    );
    expect(headers['content-type'], 'application/json');
    expect(headers['originator'], 'sanad-agent');
    expect(headers['user-agent'], 'SanadAgent/9.9.9-test');
    expect(headers['x-codex-image-turn-id'], 'turn-fake-fixed-1');
    expect(headers['chatgpt-account-id'], fakeCodexAccountId);
    expect(
      headers['x-openai-internal-codex-residency'],
      fakeCodexResidency,
    );

    final recordKeys = secrets.read(instanceId)!.toJson().keys.toSet();
    expect(
      recordKeys.any((key) => key.toLowerCase().contains('account_id')),
      isFalse,
      reason: 'account identity is derived at request time, never stored',
    );
    expect(
      recordKeys.any((key) => key.toLowerCase().contains('header')),
      isFalse,
    );
  });

  test('a source picture posts one edit request to the Codex edits path', () async {
    final requests = <http.BaseRequest>[];
    final bodies = <String>[];
    final binding = buildBinding(
      MockClient((request) async {
        requests.add(request);
        bodies.add(request.body);
        return imageSuccess(quality: 'low', size: '1024x1024');
      }),
    );

    final outcome = await binding.generateImage(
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
    expect(binding.acceptsSourcePicture, isTrue);
    expect(requests, hasLength(1));
    expect(
      requests.single.url.toString(),
      'https://chatgpt.com/backend-api/codex/images/edits',
    );
    expect(requests.single.followRedirects, isFalse);
    expect(jsonDecode(bodies.single), {
      'prompt': 'Make the background lighter',
      'model': 'gpt-image-2',
      'n': 1,
      'quality': 'low',
      'size': '1024x1024',
      'background': 'opaque',
      'images': [
        {'image_url': 'data:image/png;base64,SOURCE_PICTURE_BASE64'},
      ],
    });
    expect(
      lowerHeaders(requests.single)['authorization'],
      'Bearer ${fakeCodexAccessToken()}',
    );
    expect(bodies.single, isNot(contains(fakeCodexAccessToken())));
  });

  test('blank prompt sends nothing', () async {
    var requests = 0;
    final binding = buildBinding(
      MockClient((request) async {
        requests++;
        return imageSuccess();
      }),
    );

    final outcome = await binding.generateImage(
      const ImageGenerationRequest(
        prompt: '   ',
        quality: ImageGenerationQuality.low,
        size: ImageGenerationSize.square,
      ),
    );

    expect(outcome, isA<ImageGenerationFailure>());
    expect(
      (outcome as ImageGenerationFailure).kind,
      ImageGenerationFailureKind.invalidRequest,
    );
    expect(requests, 0);
  });

  for (final entry in {
    401: ImageGenerationFailureKind.unauthorized,
    402: ImageGenerationFailureKind.paymentRequired,
    403: ImageGenerationFailureKind.forbidden,
    429: ImageGenerationFailureKind.rateLimited,
  }.entries) {
    test('status ${entry.key} is safe and never retries', () async {
      var requests = 0;
      final binding = buildBinding(
        MockClient((request) async {
          requests++;
          return http.Response(
            '{"error":{"message":"RAW_BODY_MARKER $fakeCodexAccountId '
            '${fakeCodexAccessToken()}"}}',
            entry.key,
            headers: const {'content-type': 'application/json'},
          );
        }),
      );

      final outcome = await binding.generateImage(
        const ImageGenerationRequest(
          prompt: 'A blue square',
          quality: ImageGenerationQuality.low,
          size: ImageGenerationSize.square,
        ),
      );

      expect(outcome, isA<ImageGenerationFailure>());
      final failure = outcome as ImageGenerationFailure;
      expect(failure.kind, entry.value);
      expect(failure.statusCode, entry.key);
      expect(failure.unknownOutcome, isFalse);
      expect(requests, 1);
      expect(failure.message, isNot(contains('RAW_BODY_MARKER')));
      expect(failure.message, isNot(contains(fakeCodexAccountId)));
      expect(failure.message, isNot(contains(fakeCodexAccessToken())));
    });
  }

  test('redirects are refused and never followed', () async {
    var requests = 0;
    final binding = buildBinding(
      MockClient((request) async {
        requests++;
        return http.Response(
          'RAW_REDIRECT_BODY_MARKER',
          302,
          headers: const {'location': 'https://elsewhere.example/image'},
        );
      }),
    );

    final outcome = await binding.generateImage(
      const ImageGenerationRequest(
        prompt: 'A blue square',
        quality: ImageGenerationQuality.low,
        size: ImageGenerationSize.square,
      ),
    );

    expect(requests, 1);
    expect(outcome, isA<ImageGenerationFailure>());
    final failure = outcome as ImageGenerationFailure;
    expect(failure.kind, ImageGenerationFailureKind.redirectRefused);
    expect(failure.message, isNot(contains('RAW_REDIRECT_BODY_MARKER')));
    expect(failure.message, isNot(contains(fakeCodexAccessToken())));
  });

  test('timeout is unknown outcome and never retries', () async {
    var requests = 0;
    final pending = Completer<http.Response>();
    final binding = buildBinding(
      MockClient((request) async {
        requests++;
        return pending.future;
      }),
      timeout: const Duration(milliseconds: 25),
    );

    final outcome = await binding
        .generateImage(
          const ImageGenerationRequest(
            prompt: 'A blue square',
            quality: ImageGenerationQuality.low,
            size: ImageGenerationSize.square,
          ),
        )
        .timeout(const Duration(seconds: 2));

    expect(requests, 1);
    expect(outcome, isA<ImageGenerationFailure>());
    final failure = outcome as ImageGenerationFailure;
    expect(failure.kind, ImageGenerationFailureKind.timedOut);
    expect(failure.unknownOutcome, isTrue);
    expect(failure.message, contains('unknown, may have been generated'));
  });

  test('cancel before send sends nothing', () async {
    var requests = 0;
    final binding = buildBinding(
      MockClient((request) async {
        requests++;
        return imageSuccess();
      }),
    );

    final outcome = await binding.generateImage(
      const ImageGenerationRequest(
        prompt: 'A blue square',
        quality: ImageGenerationQuality.low,
        size: ImageGenerationSize.square,
      ),
      isCancelled: () => true,
    );

    expect(requests, 0);
    final failure = outcome as ImageGenerationFailure;
    expect(failure.kind, ImageGenerationFailureKind.cancelledBeforeSend);
    expect(failure.unknownOutcome, isFalse);
  });

  test('cancel after send aborts and reports unknown outcome', () async {
    var requests = 0;
    final started = Completer<void>();
    final gate = Completer<http.Response>();
    final cancel = Completer<void>();
    final binding = buildBinding(
      MockClient((request) async {
        requests++;
        if (!started.isCompleted) started.complete();
        return gate.future;
      }),
    );

    final outcomeFuture = binding
        .generateImage(
          const ImageGenerationRequest(
            prompt: 'A blue square',
            quality: ImageGenerationQuality.low,
            size: ImageGenerationSize.square,
          ),
          cancelSignal: cancel.future,
          onRequestSent: () {},
        )
        .timeout(const Duration(seconds: 2));
    await started.future;
    cancel.complete();
    final outcome = await outcomeFuture;

    expect(requests, 1);
    final failure = outcome as ImageGenerationFailure;
    expect(failure.kind, ImageGenerationFailureKind.cancelledAfterSend);
    expect(failure.unknownOutcome, isTrue);
    expect(failure.message, contains('unknown, may have been generated'));
  });

  test('malformed and oversized answers are safe with one POST', () async {
    final cases = <(String, http.Response, ImageGenerationFailureKind)>[
      (
        'empty data',
        http.Response('{"data":[]}', 200),
        ImageGenerationFailureKind.emptyData,
      ),
      (
        'empty base64',
        http.Response('{"data":[{"b64_json":""}]}', 200),
        ImageGenerationFailureKind.emptyData,
      ),
      (
        'broken base64',
        http.Response(
          '{"data":[{"b64_json":"%%%RAW_BASE64_MARKER%%%"}]}',
          200,
        ),
        ImageGenerationFailureKind.malformedImage,
      ),
      (
        'not an image',
        http.Response('{"data":[{"b64_json":"aGVsbG8="}]}', 200),
        ImageGenerationFailureKind.malformedImage,
      ),
      (
        'invalid json',
        http.Response('not-json RAW_JSON_MARKER', 200),
        ImageGenerationFailureKind.malformedImage,
      ),
    ];

    for (final (label, response, kind) in cases) {
      var requests = 0;
      final binding = buildBinding(
        MockClient((request) async {
          requests++;
          return response;
        }),
      );
      final outcome = await binding.generateImage(
        const ImageGenerationRequest(
          prompt: 'A blue square',
          quality: ImageGenerationQuality.low,
          size: ImageGenerationSize.square,
        ),
      );
      expect(outcome, isA<ImageGenerationFailure>(), reason: label);
      final failure = outcome as ImageGenerationFailure;
      expect(failure.kind, kind, reason: label);
      expect(requests, 1, reason: label);
      expect(failure.message, isNot(contains('RAW_')), reason: label);
      expect(
        failure.message,
        isNot(contains(fakeCodexAccessToken())),
        reason: label,
      );
    }

    var oversizedRequests = 0;
    final oversized = buildBinding(
      MockClient((request) async {
        oversizedRequests++;
        return imageSuccess();
      }),
      maxBase64Chars: 16,
    );
    final oversizedOutcome = await oversized.generateImage(
      const ImageGenerationRequest(
        prompt: 'A blue square',
        quality: ImageGenerationQuality.low,
        size: ImageGenerationSize.square,
      ),
    );
    expect(oversizedRequests, 1);
    expect(
      (oversizedOutcome as ImageGenerationFailure).kind,
      ImageGenerationFailureKind.tooLarge,
    );
    expect(
      oversizedOutcome.message,
      isNot(contains(fakeGeneratedPngBase64)),
    );
  });

  test('stops reading a chunked response at the production body cap', () async {
    final chunk = Uint8List(1024 * 1024);
    final acceptedChunks = codexImageMaxResponseBodyBytes ~/ chunk.length;
    var readPastOverflow = false;
    Stream<List<int>> body() async* {
      for (var i = 0; i <= acceptedChunks; i++) {
        yield chunk;
      }
      readPastOverflow = true;
      yield chunk;
    }

    final binding = buildBinding(
      MockClient.streaming((_, _) async => http.StreamedResponse(body(), 200)),
    );
    final outcome = await binding.generateImage(
      const ImageGenerationRequest(prompt: 'A red circle'),
    );
    expect(
      (outcome as ImageGenerationFailure).kind,
      ImageGenerationFailureKind.tooLarge,
    );
    expect(readPastOverflow, isFalse);
  });

  test('accepts exactly what the preparation accepts, no more', () async {
    for (final (length, accepted) in [
      (ImagePolicy.maxInputBytes, true),
      (ImagePolicy.maxInputBytes + 1, false),
    ]) {
      final bytes = Uint8List(length)
        ..setAll(0, base64.decode(fakeGeneratedPngBase64));
      final response = imageSuccess(b64: base64.encode(bytes));
      // Default limits: the production values, not the test helper's.
      final outcome = await CodexImageBinding(
        instanceId: instanceId,
        credentials: credentials,
        clientFactory: () => MockClient((_) async => response),
        now: () => fixedNow,
      ).generateImage(const ImageGenerationRequest(prompt: 'A red circle'));
      if (accepted) {
        expect((outcome as ImageGenerationSuccess).bytes, hasLength(length));
      } else {
        expect(
          (outcome as ImageGenerationFailure).kind,
          ImageGenerationFailureKind.tooLarge,
        );
      }
    }
  });

  test('transport failure is safe and never retries', () async {
    var requests = 0;
    final binding = buildBinding(
      MockClient((request) async {
        requests++;
        throw http.ClientException(
          'RAW_TRANSPORT_MARKER ${fakeCodexAccessToken()}',
        );
      }),
    );

    final outcome = await binding.generateImage(
      const ImageGenerationRequest(
        prompt: 'A blue square',
        quality: ImageGenerationQuality.low,
        size: ImageGenerationSize.square,
      ),
    );

    expect(requests, 1);
    final failure = outcome as ImageGenerationFailure;
    expect(failure.kind, ImageGenerationFailureKind.transportError);
    expect(failure.unknownOutcome, isTrue);
    expect(failure.message, contains('unknown, may have been generated'));
    expect(failure.message, isNot(contains('RAW_TRANSPORT_MARKER')));
    expect(failure.message, isNot(contains(fakeCodexAccessToken())));
  });

  test('expired or missing sign-in returns safe auth error before request', () async {
    var requests = 0;
    final binding = buildBinding(
      MockClient((request) async {
        requests++;
        return imageSuccess();
      }),
    );
    const request = ImageGenerationRequest(prompt: 'A blue square');

    await seedCredential(
      expiresAt: fixedNow.add(const Duration(seconds: 10)).millisecondsSinceEpoch,
      refreshToken: 'unused-synthetic-refresh-token',
    );
    final expired = await binding.generateImage(request);
    expect(expired, isA<ImageGenerationFailure>());
    expect(
      (expired as ImageGenerationFailure).kind,
      ImageGenerationFailureKind.authentication,
    );
    expect(expired.unknownOutcome, isFalse);
    expect(expired.message, contains('Sign in to ChatGPT again'));
    expect(secrets.read(instanceId)!.status, 'authenticated');

    await credentials.deleteSecret(instanceId);
    final missing = await binding.generateImage(request);
    expect(missing, isA<ImageGenerationFailure>());
    expect(
      (missing as ImageGenerationFailure).message,
      contains('Sign in to ChatGPT again'),
    );
    expect(requests, 0);
  });

  group('resolveCodexImageGenerationBinding', () {
    test('requires trial enabled and a signed-in Codex instance', () async {
      final emptyRepo = ProviderInstanceRepository.inMemory();
      final emptySecrets = MemoryProviderSecretStore();
      final emptyCreds = ProviderCredentialService(emptyRepo, emptySecrets);

      ImageGenerationBinding? resolve({
        bool trial = true,
        ProviderInstanceRepository? instances,
        ProviderCredentialService? creds,
      }) => resolveCodexImageGenerationBinding(
        trialEnabled: trial,
        instances: instances ?? emptyRepo,
        credentials: creds ?? emptyCreds,
        clientFactory: () => MockClient((_) async => imageSuccess()),
        now: () => fixedNow,
      );

      expect(resolve(trial: false), isNull);
      expect(resolve(), isNull, reason: 'no Codex instance');

      final noRecordInstance = ProviderInstance(
        id: 'codex-image-instance-fake-empty',
        templateId: 'openai-codex',
        displayName: 'Fake Empty Codex',
        protocol: ProviderProtocol.openaiCompatible,
        authMethod: ProviderAuthMethod.deviceCode,
        status: InstanceStatus.ready,
        createdAt: fixedNow,
        updatedAt: fixedNow,
      );
      emptyRepo.createInstance(noRecordInstance);
      expect(resolve(), isNull, reason: 'instance has no sign-in record');

      await emptyCreds.writeOAuthBundle(
        noRecordInstance.id,
        SecretRecord(
          instanceId: noRecordInstance.id,
          accessToken: fakeCodexAccessToken(),
          status: 'relogin_required',
          authMethod: ProviderAuthMethod.deviceCode,
        ),
      );
      expect(resolve(), isNull, reason: 'sign-in requires relogin');

      await emptyCreds.writeOAuthBundle(
        noRecordInstance.id,
        SecretRecord(
          instanceId: noRecordInstance.id,
          accessToken: fakeCodexAccessToken(),
          status: 'authenticated',
          authMethod: ProviderAuthMethod.deviceCode,
        ),
      );
      expect(resolve(trial: false), isNull);
      expect(resolve(), isA<CodexImageBinding>());
      expect(resolve(instances: repo, creds: credentials), isA<CodexImageBinding>());
    });
  });

}
