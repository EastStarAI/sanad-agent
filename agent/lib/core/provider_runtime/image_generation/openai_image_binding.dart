import '../provider_credential_service.dart';
import '../provider_instance_repository.dart';
import 'image_generation_binding.dart';
import 'image_generation_http.dart';

/// The only OpenAI image endpoint Sanad calls. The API key is never sent to
/// any other host or path, and redirects are never followed.
const String openAiImageEndpoint =
    'https://api.openai.com/v1/images/generations';

/// The one connection address accepted for OpenAI image generation. A
/// connection with a changed address is refused before anything is sent.
const String openAiImageBaseUrl = 'https://api.openai.com/v1';

/// Default OpenAI image model; the official image API lists it for
/// `POST /v1/images/generations`.
const String openAiImageModel = 'gpt-image-2.6-flare';
const Duration openAiImageTimeout = Duration(seconds: 300);

/// True when [baseUrl] is the single fixed OpenAI API address.
bool isOpenAiImageAddress(String baseUrl) {
  var normalized = baseUrl.trim();
  while (normalized.endsWith('/')) {
    normalized = normalized.substring(0, normalized.length - 1);
  }
  return normalized.toLowerCase() == openAiImageBaseUrl;
}

/// One-attempt OpenAI image binding backed by an OpenAI API-key connection.
///
/// The key is read at request time and only crosses into the Authorization
/// header of the single POST; it never appears in a failure message. Timeout,
/// cancel after send, transport failure, and provider errors never produce a
/// second POST.
class OpenAiImageBinding extends HttpImageGenerationBinding
    implements ImageGenerationProviderInfo {
  OpenAiImageBinding({
    required this.instanceId,
    required ProviderCredentialService credentials,
    required ProviderInstanceRepository instances,
    super.clientFactory,
    super.timeout = openAiImageTimeout,
    super.userAgent,
    super.maxBase64Chars,
    super.maxResponseBodyBytes,
    this.providerName = 'OpenAI',
  }) : _credentials = credentials,
       _instances = instances;

  final String instanceId;
  final ProviderCredentialService _credentials;
  final ProviderInstanceRepository _instances;
  @override
  final String providerName;

  @override
  Uri get endpoint => Uri.parse(openAiImageEndpoint);

  @override
  String get providerIdentity => 'openai:$instanceId';

  @override
  String get model => openAiImageModel;

  @override
  String get providerPlace => 'cloud';

  @override
  bool get isPaid => true;

  @override
  ImageRequestPreparation prepareRequest({
    required String prompt,
    required ImageGenerationQuality quality,
    required ImageGenerationSize size,
  }) {
    final instance = _instances.findById(instanceId);
    if (!isOpenAiImageAddress(instance?.effectiveBaseUrl ?? '')) {
      return const RefusedImageRequest(
        ImageGenerationFailure(
          kind: ImageGenerationFailureKind.invalidRequest,
          message: 'The OpenAI connection address cannot be used for images.',
        ),
      );
    }
    final key = _credentials.rawForResolver(instanceId)?.apiKey?.trim() ?? '';
    if (key.isEmpty) {
      return const RefusedImageRequest(
        ImageGenerationFailure(
          kind: ImageGenerationFailureKind.authentication,
          message:
              'OpenAI is not connected for image generation. Add an OpenAI '
              'API key.',
        ),
      );
    }
    return ReadyImageRequest(
      PreparedImageRequest(
        headers: {
          'Authorization': 'Bearer $key',
          'Content-Type': 'application/json',
          'Accept': 'application/json',
          'User-Agent': userAgent,
        },
        body: {
          'prompt': prompt,
          'model': model,
          'n': 1,
          'quality': quality.name,
          'size': size.wirePixelSize,
        },
      ),
    );
  }

  @override
  ImageGenerationFailure failureForStatus(int statusCode) {
    if (statusCode == 401) {
      return ImageGenerationFailure(
        kind: ImageGenerationFailureKind.unauthorized,
        message: 'OpenAI did not accept the API key for image generation.',
        statusCode: statusCode,
      );
    }
    if (statusCode == 402) {
      return ImageGenerationFailure(
        kind: ImageGenerationFailureKind.paymentRequired,
        message:
            'OpenAI image generation requires paid credit on this API key.',
        statusCode: statusCode,
      );
    }
    if (statusCode == 403) {
      return ImageGenerationFailure(
        kind: ImageGenerationFailureKind.forbidden,
        message: 'OpenAI refused image generation for this API key.',
        statusCode: statusCode,
      );
    }
    if (statusCode == 429) {
      return ImageGenerationFailure(
        kind: ImageGenerationFailureKind.rateLimited,
        message: 'OpenAI rate limited the image request.',
        statusCode: statusCode,
      );
    }
    return ImageGenerationFailure(
      kind: ImageGenerationFailureKind.upstreamError,
      message: 'OpenAI image generation failed with HTTP $statusCode.',
      statusCode: statusCode,
    );
  }
}
