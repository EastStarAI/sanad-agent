import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';

import '../provider_credential_service.dart';
import '../provider_instance_repository.dart';
import '../provider_protocol_constants.dart';
import 'codex_image_headers.dart';
import 'image_generation_binding.dart';
import 'image_generation_http.dart';

/// The only Codex image endpoint Sanad calls. The bearer token is never sent
/// to any other host or path, and redirects are never followed.
const String codexImageEndpoint =
    'https://chatgpt.com/backend-api/codex/images/generations';
const String codexImageModel = 'gpt-image-2';
const String codexImageBackground = 'opaque';
const Duration codexImageTimeout = Duration(seconds: 300);

/// The service's picture may be as large as the shared preparation accepts,
/// which then brings it under the stored limit.
const int codexImageMaxBase64Chars = imageGenerationMaxBase64Chars;

/// Default response cap: the largest accepted base64 payload plus its JSON
/// envelope; anything larger is rejected as too large without decoding.
const int codexImageMaxResponseBodyBytes = imageGenerationMaxResponseBodyBytes;

/// One-attempt Codex image binding backed by the signed-in ChatGPT credential.
///
/// Every request derives its identity headers from the access token JWT at
/// request time. The attempt is marked through [onRequestSent] immediately
/// before the single POST; timeout, cancel after send, transport failure, and
/// provider errors never produce a second POST.
class CodexImageBinding extends HttpImageGenerationBinding
    implements ImageGenerationProviderInfo {
  CodexImageBinding({
    required this.instanceId,
    required ProviderCredentialService credentials,
    super.clientFactory,
    super.timeout = codexImageTimeout,
    super.userAgent,
    DateTime Function()? now,
    super.maxBase64Chars = codexImageMaxBase64Chars,
    super.maxResponseBodyBytes = codexImageMaxResponseBodyBytes,
    String Function()? turnIdGenerator,
    this.providerName = 'ChatGPT',
  }) : _credentials = credentials,
       _now = now ?? DateTime.now,
       _turnIdGenerator = turnIdGenerator ?? _defaultTurnId;

  final String instanceId;
  final ProviderCredentialService _credentials;
  final DateTime Function() _now;
  final String Function() _turnIdGenerator;
  @override
  final String providerName;

  @override
  Uri get endpoint => Uri.parse(codexImageEndpoint);

  @override
  String get providerIdentity => 'openai-codex:$instanceId';

  @override
  String get model => codexImageModel;

  @override
  String get providerPlace => 'cloud';

  @override
  bool get isPaid => false;

  @override
  ImageRequestPreparation prepareRequest({
    required String prompt,
    required ImageGenerationQuality quality,
    required ImageGenerationSize size,
  }) {
    final tokenResult = _accessTokenOrFailure();
    if (tokenResult.failure != null) {
      return RefusedImageRequest(tokenResult.failure!);
    }
    return ReadyImageRequest(
      PreparedImageRequest(
        headers: buildCodexImageHeaders(
          accessToken: tokenResult.token!,
          turnId: _turnIdGenerator(),
          userAgent: userAgent,
        ),
        body: {
          'prompt': prompt,
          'model': model,
          'n': 1,
          'quality': quality.name,
          'size': size.wirePixelSize,
          'background': codexImageBackground,
        },
      ),
    );
  }

  @override
  ImageGenerationFailure failureForStatus(int statusCode) {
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
        message: 'ChatGPT rate limited the image request.',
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

String _defaultTurnId() => const Uuid().v4();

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
      providerName: instance.displayName,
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
