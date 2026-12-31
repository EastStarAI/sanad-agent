import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';

import '../../../capabilities/image/image_policy.dart';
import '../../constants.dart';
import '../credential_redirect_client.dart';
import '../provider_credential_service.dart';
import '../provider_instance_repository.dart';
import '../provider_protocol_constants.dart';
import '../secret_record.dart';
import 'codex_image_headers.dart';
import 'image_generation_binding.dart';

/// The only Codex image endpoint Sanad calls. The bearer token is never sent
/// to any other host or path, and redirects are never followed.
const String codexImageEndpoint =
    'https://chatgpt.com/backend-api/codex/images/generations';
const String codexImageModel = 'gpt-image-2';
const String codexImageBackground = 'opaque';
const Duration codexImageTimeout = Duration(seconds: 300);
const String codexImageRefreshEndpoint =
    'https://auth.openai.com/oauth/token';
const String codexImageOAuthClientId = 'app_EMoamEEZ73f0CkXaXp7hrann';
const Duration codexImageRefreshTimeout = Duration(seconds: 30);

/// Default response cap: enough JSON envelope for the largest accepted base64
/// image payload; anything larger is rejected as too large without decoding.
const int codexImageMaxResponseBodyBytes = ImagePolicy.maxBase64Chars + 65536;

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
    int maxBase64Chars = ImagePolicy.maxBase64Chars,
    int maxResponseBodyBytes = codexImageMaxResponseBodyBytes,
    String Function()? turnIdGenerator,
  }) : _credentials = credentials,
       _clientFactory = clientFactory ?? http.Client.new,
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
    final stopwatch = Stopwatch()..start();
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

    final tokenResult = await _resolveAccessToken(isCancelled: isCancelled);
    if (tokenResult.failure != null) return tokenResult.failure!;
    if (isCancelled?.call() == true) {
      return const ImageGenerationFailure(
        kind: ImageGenerationFailureKind.cancelledBeforeSend,
        message: 'Image generation was cancelled before a request was sent.',
      );
    }

    final client = _clientFactory();
    http.Request buildRequest() {
      final wireRequest = http.Request('POST', Uri.parse(codexImageEndpoint))
        ..followRedirects = false
        ..maxRedirects = 0;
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
        stopwatch: stopwatch,
      );
    } finally {
      client.close();
    }
  }

  Future<ImageGenerationOutcome> _sendOnce({
    required http.Client client,
    required http.Request request,
    required Future<void>? cancelSignal,
    required Stopwatch stopwatch,
  }) async {
    final operation =
        () async {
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
              message:
                  'The image service response exceeded the 4 MiB image limit.',
              statusCode: 200,
            );
          }
          return _interpretSuccess(
            response,
            body.bytes!,
            stopwatch.elapsed,
          );
        }();

    final raced = await Future.any<_SendOutcome>([
      operation
          .then<_SendOutcome>(_SendOutcome.value)
          .catchError((Object _) => const _SendOutcome.transportError()),
      if (cancelSignal != null)
        cancelSignal.then<_SendOutcome>(
          (_) => const _SendOutcome.cancelledAfterSend(),
        ),
    ]).timeout(
      timeout,
      onTimeout: () => const _SendOutcome.timedOut(),
    );

    switch (raced.kind) {
      case _SendOutcomeKind.value:
        return raced.outcome!;
      case _SendOutcomeKind.cancelledAfterSend:
        client.close();
        return const ImageGenerationFailure(
          kind: ImageGenerationFailureKind.cancelledAfterSend,
          message: imageGenerationUnknownOutcomeMessage,
          unknownOutcome: true,
        );
      case _SendOutcomeKind.timedOut:
        client.close();
        return const ImageGenerationFailure(
          kind: ImageGenerationFailureKind.timedOut,
          message: imageGenerationUnknownOutcomeMessage,
          unknownOutcome: true,
        );
      case _SendOutcomeKind.transportError:
        return const ImageGenerationFailure(
          kind: ImageGenerationFailureKind.transportError,
          message:
              'The image request failed before a response was received. Its '
              'outcome is unknown, may have been generated.',
          unknownOutcome: true,
        );
    }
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
    Duration elapsed,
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
        message: 'The generated image exceeded the 4 MiB image limit.',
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
    if (bytes.length > ImagePolicy.maxInputBytes ||
        !ImagePolicy.isBase64WithinLimitForBytes(bytes.length)) {
      return const ImageGenerationFailure(
        kind: ImageGenerationFailureKind.tooLarge,
        message: 'The generated image exceeded the 4 MiB image limit.',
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
    String? stringField(String key) {
      final value = payload[key];
      final text = value is String ? value.trim() : '';
      return text.isEmpty ? null : text;
    }

    final turnRequestId = response.headers['x-codex-imagegen-request-id']
        ?.trim();
    return ImageGenerationSuccess(
      bytes: bytes,
      statusCode: response.statusCode,
      reportedQuality: stringField('quality'),
      reportedSize: stringField('size'),
      requestId:
          turnRequestId == null || turnRequestId.isEmpty
              ? null
              : turnRequestId,
      elapsed: elapsed,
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

  Future<_TokenResult> _resolveAccessToken({
    bool Function()? isCancelled,
  }) async {
    var record = _credentials.rawForResolver(instanceId);
    if (record == null ||
        record.status == 'relogin_required' ||
        (record.accessToken?.trim() ?? '').isEmpty) {
      return const _TokenResult.failure(
        ImageGenerationFailure(
          kind: ImageGenerationFailureKind.authentication,
          message: 'ChatGPT is not signed in for image generation.',
        ),
      );
    }
    if (!_isExpired(record)) {
      return _TokenResult.token(record.accessToken!.trim());
    }
    final refreshToken = record.refreshToken?.trim() ?? '';
    if (refreshToken.isEmpty) {
      await _markReloginRequired(record);
      return const _TokenResult.failure(
        ImageGenerationFailure(
          kind: ImageGenerationFailureKind.authentication,
          message: 'ChatGPT session expired. Sign in to ChatGPT again.',
        ),
      );
    }
    if (isCancelled?.call() == true) {
      return const _TokenResult.failure(
        ImageGenerationFailure(
          kind: ImageGenerationFailureKind.cancelledBeforeSend,
          message: 'Image generation was cancelled before a request was sent.',
        ),
      );
    }
    final refreshed = await _refreshRecord(record, refreshToken);
    if (refreshed == null) {
      return const _TokenResult.failure(
        ImageGenerationFailure(
          kind: ImageGenerationFailureKind.authentication,
          message:
              'The ChatGPT session could not be refreshed. Sign in to ChatGPT '
              'again.',
        ),
      );
    }
    return _TokenResult.token(refreshed.accessToken!.trim());
  }

  bool _isExpired(SecretRecord record) {
    final expiresAt = record.expiresAt;
    if (expiresAt == null) return false;
    return _now().millisecondsSinceEpoch >= expiresAt - 60000;
  }

  Future<SecretRecord?> _refreshRecord(
    SecretRecord record,
    String refreshToken,
  ) async {
    final client = CredentialRedirectClient.wrap(_clientFactory());
    try {
      final response = await client
          .post(
            Uri.parse(codexImageRefreshEndpoint),
            headers: const {
              'Content-Type': 'application/x-www-form-urlencoded',
            },
            body: {
              'grant_type': 'refresh_token',
              'refresh_token': refreshToken,
              'client_id': codexImageOAuthClientId,
            },
          )
          .timeout(codexImageRefreshTimeout);
      if (response.statusCode != 200) {
        await _markReloginRequired(record);
        return null;
      }
      final decoded = jsonDecode(response.body);
      if (decoded is! Map) {
        await _markReloginRequired(record);
        return null;
      }
      final accessToken = decoded['access_token'];
      if (accessToken is! String || accessToken.trim().isEmpty) {
        await _markReloginRequired(record);
        return null;
      }
      final expiresIn = decoded['expires_in'];
      final newRefresh = decoded['refresh_token'];
      final updated = record.copyWith(
        accessToken: accessToken.trim(),
        refreshToken:
            newRefresh is String && newRefresh.trim().isNotEmpty
                ? newRefresh.trim()
                : record.refreshToken,
        expiresAt:
            expiresIn is num
                ? _now()
                      .add(Duration(seconds: expiresIn.toInt()))
                      .millisecondsSinceEpoch
                : null,
        lastRefreshAt: _now().millisecondsSinceEpoch,
        status: 'authenticated',
      );
      await _credentials.writeOAuthBundle(instanceId, updated);
      return updated;
    } catch (_) {
      await _markReloginRequired(record);
      return null;
    } finally {
      client.close();
    }
  }

  Future<void> _markReloginRequired(SecretRecord record) async {
    try {
      await _credentials.writeOAuthBundle(
        instanceId,
        record.copyWith(status: 'relogin_required'),
      );
    } catch (_) {
      // The safe auth failure is returned regardless of persistence outcome.
    }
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

enum _SendOutcomeKind { value, cancelledAfterSend, timedOut, transportError }

class _SendOutcome {
  const _SendOutcome.value(this.outcome)
    : kind = _SendOutcomeKind.value;
  const _SendOutcome.cancelledAfterSend()
    : kind = _SendOutcomeKind.cancelledAfterSend,
      outcome = null;
  const _SendOutcome.timedOut()
    : kind = _SendOutcomeKind.timedOut,
      outcome = null;
  const _SendOutcome.transportError()
    : kind = _SendOutcomeKind.transportError,
      outcome = null;

  final _SendOutcomeKind kind;
  final ImageGenerationOutcome? outcome;
}
