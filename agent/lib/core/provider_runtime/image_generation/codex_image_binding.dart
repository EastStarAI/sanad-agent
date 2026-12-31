import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:uuid/uuid.dart';

import '../../../capabilities/image/image_policy.dart';
import '../../constants.dart';
import '../provider_credential_service.dart';
import '../provider_instance_repository.dart';
import '../provider_protocol_constants.dart';
import 'codex_image_headers.dart';
import 'image_generation_binding.dart';

/// The only Codex image endpoint Sanad calls. The bearer token is never sent
/// to any other host or path, and redirects are never followed.
const String codexImageEndpoint =
    'https://chatgpt.com/backend-api/codex/images/generations';
const String codexImageModel = 'gpt-image-2';
const String codexImageBackground = 'opaque';
const Duration codexImageTimeout = Duration(seconds: 300);

/// The service's picture may be as large as the shared preparation accepts,
/// which then brings it under the stored limit.
const int codexImageMaxBase64Chars =
    (ImagePolicy.maxInputBytes + 2) ~/ 3 * 4;

/// Default response cap: the largest accepted base64 payload plus its JSON
/// envelope; anything larger is rejected as too large without decoding.
const int codexImageMaxResponseBodyBytes = codexImageMaxBase64Chars + 65536;

/// One-attempt Codex image binding backed by the signed-in ChatGPT credential.
///
/// Every request derives its identity headers from the access token JWT at
/// request time. The attempt is marked through [onRequestSent] immediately
/// before the single POST; timeout, cancel after send, transport failure, and
/// provider errors never produce a second POST.
class CodexImageBinding implements ImageGenerationBinding {
  CodexImageBinding({
    required this.instanceId,
    required ProviderCredentialService credentials,
    http.Client Function()? clientFactory,
    this.timeout = codexImageTimeout,
    String? userAgent,
    DateTime Function()? now,
    int maxBase64Chars = codexImageMaxBase64Chars,
    int maxResponseBodyBytes = codexImageMaxResponseBodyBytes,
    String Function()? turnIdGenerator,
  }) : _credentials = credentials,
       // Do not inherit a zone's package:http client or retry decorators.
       _clientFactory = clientFactory ?? IOClient.new,
       _userAgent = userAgent ?? 'SanadAgent/${loadAgentVersion()}',
       _now = now ?? DateTime.now,
       _maxBase64Chars = maxBase64Chars,
       _maxResponseBodyBytes = maxResponseBodyBytes,
       _turnIdGenerator = turnIdGenerator ?? (() => const Uuid().v4());

  final String instanceId;
  final ProviderCredentialService _credentials;
  final http.Client Function() _clientFactory;
  final Duration timeout;
  final String _userAgent;
  final DateTime Function() _now;
  final int _maxBase64Chars;
  final int _maxResponseBodyBytes;
  final String Function() _turnIdGenerator;

  @override
  Future<ImageGenerationOutcome> generateImage(
    ImageGenerationRequest request, {
    Future<void>? cancelSignal,
    bool Function()? isCancelled,
    void Function()? onRequestSent,
  }) async {
    final prompt = request.prompt.trim();
    if (prompt.isEmpty) {
      return const ImageGenerationFailure(
        kind: ImageGenerationFailureKind.invalidRequest,
        message: 'Image prompt cannot be blank.',
      );
    }
    if (isCancelled?.call() == true) {
      return const ImageGenerationFailure(
        kind: ImageGenerationFailureKind.cancelledBeforeSend,
        message: 'Image generation was cancelled before a request was sent.',
      );
    }

    final tokenResult = _accessTokenOrFailure();
    if (tokenResult.failure != null) return tokenResult.failure!;

    // The client is opened and the credential is read at the last moment: a
    // sign-out before this synchronous sequence wins and sends nothing.
    final client = _clientFactory();
    http.Request buildRequest() {
      final wireRequest = http.Request('POST', Uri.parse(codexImageEndpoint))
        ..followRedirects = false
        ..maxRedirects = 0
        ..persistentConnection = false;
      wireRequest.headers.addAll(
        buildCodexImageHeaders(
          accessToken: tokenResult.token!,
          turnId: _turnIdGenerator(),
          userAgent: _userAgent,
        ),
      );
      wireRequest.body = jsonEncode({
        'prompt': prompt,
        'model': codexImageModel,
        'n': 1,
        'quality': request.quality.name,
        'size': request.size.wirePixelSize,
        'background': codexImageBackground,
      });
      return wireRequest;
    }

    final http.Request imageRequest;
    try {
      imageRequest = buildRequest();
    } catch (_) {
      client.close();
      return const ImageGenerationFailure(
        kind: ImageGenerationFailureKind.invalidRequest,
        message: 'The image request could not be prepared.',
      );
    }

    // Durable attempt marker before the single POST: a crash, cancel, or
    // timeout after this point is unknown and must never be replayed.
    if (onRequestSent != null) {
      try {
        onRequestSent();
      } catch (_) {
        client.close();
        return const ImageGenerationFailure(
          kind: ImageGenerationFailureKind.invalidRequest,
          message: 'The image request could not be started safely.',
        );
      }
    }

    try {
      return await _sendOnce(
        client: client,
        request: imageRequest,
        cancelSignal: cancelSignal,
      );
    } finally {
      client.close();
    }
  }

  Future<ImageGenerationOutcome> _sendOnce({
    required http.Client client,
    required http.Request request,
    required Future<void>? cancelSignal,
  }) async {
    final operation = () async {
      final response = await client.send(request);
      if (response.statusCode >= 300 && response.statusCode < 400) {
        await _discardResponse(response);
        return ImageGenerationFailure(
          kind: ImageGenerationFailureKind.redirectRefused,
          message:
              'The image service returned a redirect. The request was not '
              'followed.',
          statusCode: response.statusCode,
        );
      }
      if (response.statusCode != 200) {
        await _discardResponse(response);
        return _failureForStatus(response.statusCode);
      }
      final body = await _readBoundedBody(response, _maxResponseBodyBytes);
      if (body.tooLarge) {
        return ImageGenerationFailure(
          kind: ImageGenerationFailureKind.tooLarge,
          message: 'The image service response exceeded the 20 MiB image limit.',
          statusCode: 200,
        );
      }
      return _interpretSuccess(response, body.bytes!);
    }();

    ImageGenerationFailure unknown(ImageGenerationFailureKind kind) =>
        ImageGenerationFailure(
          kind: kind,
          message: imageGenerationUnknownOutcomeMessage,
          unknownOutcome: true,
        );
    return Future.any<ImageGenerationOutcome>([
      operation.catchError(
        (Object _) => unknown(ImageGenerationFailureKind.transportError),
      ),
      if (cancelSignal != null)
        cancelSignal.then(
          (_) => unknown(ImageGenerationFailureKind.cancelledAfterSend),
        ),
    ]).timeout(
      timeout,
      onTimeout: () => unknown(ImageGenerationFailureKind.timedOut),
    );
  }

  Future<_BodyRead> _readBoundedBody(
    http.StreamedResponse response,
    int maxBytes,
  ) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in response.stream) {
      if (builder.length + chunk.length > maxBytes) {
        return const _BodyRead.tooLarge();
      }
      builder.add(chunk);
    }
    return _BodyRead.ok(builder.takeBytes());
  }

  Future<void> _discardResponse(http.StreamedResponse response) async {
    try {
      final subscription = response.stream.listen((_) {}, onError: (_) {});
      await subscription.cancel();
    } catch (_) {
      // A response we will not read cannot change the safe failure result.
    }
  }

  ImageGenerationOutcome _interpretSuccess(
    http.StreamedResponse response,
    Uint8List body,
  ) {
    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(body));
    } catch (_) {
      return const ImageGenerationFailure(
        kind: ImageGenerationFailureKind.malformedImage,
        message: 'The image service returned an unreadable response.',
        statusCode: 200,
      );
    }
    if (decoded is! Map) {
      return const ImageGenerationFailure(
        kind: ImageGenerationFailureKind.malformedImage,
        message: 'The image service returned an unreadable response.',
        statusCode: 200,
      );
    }
    final payload = Map<String, dynamic>.from(decoded);
    final data = payload['data'];
    if (data is! List || data.isEmpty) {
      return const ImageGenerationFailure(
        kind: ImageGenerationFailureKind.emptyData,
        message: 'The image service returned no image data.',
        statusCode: 200,
      );
    }
    final first = data.first;
    final rawBase64 = first is Map ? first['b64_json'] : null;
    if (rawBase64 is! String || rawBase64.trim().isEmpty) {
      return const ImageGenerationFailure(
        kind: ImageGenerationFailureKind.emptyData,
        message: 'The image service returned no image data.',
        statusCode: 200,
      );
    }
    final base64Text = rawBase64.trim();
    if (base64Text.length > _maxBase64Chars) {
      return const ImageGenerationFailure(
        kind: ImageGenerationFailureKind.tooLarge,
        message: 'The generated image exceeded the 20 MiB image limit.',
        statusCode: 200,
      );
    }
    final Uint8List bytes;
    try {
      bytes = base64.decode(base64.normalize(base64Text));
    } catch (_) {
      return const ImageGenerationFailure(
        kind: ImageGenerationFailureKind.malformedImage,
        message: 'The image service returned an unreadable image.',
        statusCode: 200,
      );
    }
    if (bytes.isEmpty) {
      return const ImageGenerationFailure(
        kind: ImageGenerationFailureKind.emptyData,
        message: 'The image service returned no image data.',
        statusCode: 200,
      );
    }
    if (!ImagePolicy.isInputWithinLimit(bytes.length)) {
      return const ImageGenerationFailure(
        kind: ImageGenerationFailureKind.tooLarge,
        message: 'The generated image exceeded the 20 MiB image limit.',
        statusCode: 200,
      );
    }
    final mime = ImagePolicy.sniffMimeType(bytes);
    if (mime == null ||
        !const {'image/png', 'image/jpeg', 'image/webp'}.contains(mime)) {
      return const ImageGenerationFailure(
        kind: ImageGenerationFailureKind.malformedImage,
        message: 'The image service returned data that is not an image.',
        statusCode: 200,
      );
    }
    // Only known wire values may cross from the raw reply into tool history.
    final quality = payload['quality'];
    final size = payload['size'];
    return ImageGenerationSuccess(
      bytes: bytes,
      statusCode: response.statusCode,
      reportedQuality: const {'low', 'medium', 'high'}.contains(quality)
          ? quality as String
          : null,
      reportedSize:
          ImageGenerationSize.values.any((s) => s.wirePixelSize == size)
          ? size as String
          : null,
    );
  }

  ImageGenerationFailure _failureForStatus(int statusCode) {
    if (statusCode == 401) {
      return ImageGenerationFailure(
        kind: ImageGenerationFailureKind.unauthorized,
        message:
            'ChatGPT did not accept the image-generation sign-in. Sign in to '
            'ChatGPT again.',
        statusCode: statusCode,
      );
    }
    if (statusCode == 402) {
      return ImageGenerationFailure(
        kind: ImageGenerationFailureKind.paymentRequired,
        message: 'Image generation is not available for this ChatGPT plan.',
        statusCode: statusCode,
      );
    }
    if (statusCode == 403) {
      return ImageGenerationFailure(
        kind: ImageGenerationFailureKind.forbidden,
        message: 'ChatGPT refused image generation for this account.',
        statusCode: statusCode,
      );
    }
    if (statusCode == 429) {
      return ImageGenerationFailure(
        kind: ImageGenerationFailureKind.rateLimited,
        message: 'Image generation is rate limited. Try again later.',
        statusCode: statusCode,
      );
    }
    return ImageGenerationFailure(
      kind: ImageGenerationFailureKind.upstreamError,
      message: 'Image generation failed with HTTP $statusCode.',
      statusCode: statusCode,
    );
  }

  _TokenResult _accessTokenOrFailure() {
    final record = _credentials.rawForResolver(instanceId);
    final token = record?.accessToken?.trim() ?? '';
    final expiresAt = record?.expiresAt;
    final expired =
        expiresAt != null &&
        _now().millisecondsSinceEpoch >= expiresAt - 60000;
    if (record == null ||
        record.status == 'relogin_required' ||
        token.isEmpty ||
        expired) {
      return const _TokenResult.failure(
        ImageGenerationFailure(
          kind: ImageGenerationFailureKind.authentication,
          message:
              'ChatGPT is not signed in for image generation. Sign in to '
              'ChatGPT again.',
        ),
      );
    }
    return _TokenResult.token(token);
  }
}

/// Resolves the Codex image binding only when the trial switch is enabled and a
/// signed-in Codex instance exists. Old Homes or instances without sign-in
/// resolve null and leave the catalog unchanged.
ImageGenerationBinding? resolveCodexImageGenerationBinding({
  required bool trialEnabled,
  required ProviderInstanceRepository instances,
  required ProviderCredentialService credentials,
  http.Client Function()? clientFactory,
  Duration timeout = codexImageTimeout,
  String? userAgent,
  DateTime Function()? now,
}) {
  if (!trialEnabled) return null;
  for (final instance in instances.findByTemplate('openai-codex')) {
    if (!ProviderAuthMethod.isAccountMethod(instance.authMethod)) continue;
    final record = credentials.rawForResolver(instance.id);
    if (record == null || !record.isOAuth) continue;
    if (record.status == 'relogin_required') continue;
    if ((record.accessToken?.trim() ?? '').isEmpty) continue;
    return CodexImageBinding(
      instanceId: instance.id,
      credentials: credentials,
      clientFactory: clientFactory,
      timeout: timeout,
      userAgent: userAgent,
      now: now,
    );
  }
  return null;
}

class _TokenResult {
  const _TokenResult._(this.token, this.failure);
  const _TokenResult.token(String token) : this._(token, null);
  const _TokenResult.failure(ImageGenerationFailure failure)
    : this._(null, failure);

  final String? token;
  final ImageGenerationFailure? failure;
}

class _BodyRead {
  const _BodyRead.ok(this.bytes) : tooLarge = false;
  const _BodyRead.tooLarge() : bytes = null, tooLarge = true;

  final Uint8List? bytes;
  final bool tooLarge;
}
