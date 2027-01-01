import '../../../capabilities/image/image_policy.dart';
import '../provider_credential_service.dart';
import '../provider_instance_repository.dart';
import 'image_generation_binding.dart';
import 'image_generation_http.dart';

/// The only OpenRouter image endpoint Sanad calls; the dedicated Image API
/// documented at `POST /api/v1/images`. The key is never sent to any other
/// host or path, and redirects are never followed.
const String openRouterImageEndpoint = 'https://openrouter.ai/api/v1/images';

/// The one connection address accepted for OpenRouter image generation; it is
/// the OpenRouter template's official base URL. Any other address is refused
/// before anything is sent.
const String openRouterImageBaseUrl = 'https://openrouter.ai/api/v1';

/// Default OpenRouter image model: the documented example on the official
/// Image Generation page read 2027-01-01 (`openai/gpt-image-2`). Its endpoint
/// supports every field sent here (quality, aspect_ratio, n, inline
/// base64) at the standard OpenAI Images token price ($0.00003 per output
/// image token, about $0.13 for a high-quality image on the page example).
const String openRouterImageModel = 'openai/gpt-image-2';

/// The Image API page documents reference images as base64 `data:image/...`
/// URLs without enumerating MIME types, and the model catalog advertises no
/// per-reference size limit for `openai/gpt-image-2` (official page and
/// `GET /api/v1/images/models` read 2027-01-01). The binding therefore
/// states the shared local admission formats and the shared local 20 MiB
/// ceiling, as the Codex binding does; the provider may still reject a
/// picture outside its own limits.
final ImageGenerationSourcePictureLimits openRouterImageSourcePictureLimits =
    ImageGenerationSourcePictureLimits(
      mimeTypes: const {'image/png', 'image/jpeg', 'image/webp'},
      maxEncodedDataUrlChars:
          ImagePolicy.base64LengthForBytes(ImagePolicy.maxInputBytes) +
          'data:image/webp;base64,'.length,
    );

const Duration openRouterImageTimeout = Duration(seconds: 300);

/// Maps our three logical sizes to the closest aspect ratio OpenRouter offers.
String openRouterImageAspectRatio(ImageGenerationSize size) => switch (size) {
  ImageGenerationSize.square => '1:1',
  ImageGenerationSize.portrait => '2:3',
  ImageGenerationSize.landscape => '3:2',
};

/// True when [baseUrl] is the official OpenRouter connection address.
bool isOpenRouterImageAddress(String baseUrl) =>
    isFixedImageAddress(baseUrl, openRouterImageBaseUrl);

/// One-attempt OpenRouter image binding backed by an OpenRouter API-key
/// connection.
///
/// The key is read at request time and only enters the `Authorization` header
/// of the single POST; it never appears in a URL, failure message, log, or
/// tool result.
class OpenRouterImageBinding extends HttpImageGenerationBinding
    implements ImageGenerationProviderInfo {
  OpenRouterImageBinding({
    required this.instanceId,
    required ProviderCredentialService credentials,
    required ProviderInstanceRepository instances,
    super.clientFactory,
    super.timeout = openRouterImageTimeout,
    super.userAgent,
    super.maxBase64Chars,
    super.maxResponseBodyBytes,
    this.providerName = 'OpenRouter',
  }) : _credentials = credentials,
       _instances = instances;

  final String instanceId;
  final ProviderCredentialService _credentials;
  final ProviderInstanceRepository _instances;
  @override
  final String providerName;

  @override
  Uri get endpoint => Uri.parse(openRouterImageEndpoint);

  @override
  bool get acceptsSourcePicture => true;

  @override
  ImageGenerationSourcePictureLimits? get sourcePictureLimits =>
      openRouterImageSourcePictureLimits;

  @override
  String get providerIdentity => 'openrouter:$instanceId';

  @override
  String get model => openRouterImageModel;

  @override
  String get providerPlace => 'cloud';

  @override
  bool get isPaid => true;

  @override
  ImageRequestPreparation prepareRequest({
    required String prompt,
    required ImageGenerationQuality quality,
    required ImageGenerationSize size,
    ImageGenerationSourcePicture? sourcePicture,
  }) {
    final instance = _instances.findById(instanceId);
    if (!isOpenRouterImageAddress(instance?.effectiveBaseUrl ?? '')) {
      return const RefusedImageRequest(
        ImageGenerationFailure(
          kind: ImageGenerationFailureKind.invalidRequest,
          message:
              'The OpenRouter connection address cannot be used for images.',
        ),
      );
    }
    final key = _credentials.rawForResolver(instanceId)?.apiKey?.trim() ?? '';
    if (key.isEmpty) {
      return const RefusedImageRequest(
        ImageGenerationFailure(
          kind: ImageGenerationFailureKind.authentication,
          message:
              'OpenRouter is not connected for image generation. Add an '
              'OpenRouter API key.',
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
          'model': model,
          'prompt': prompt,
          'n': 1,
          'quality': quality.name,
          'aspect_ratio': openRouterImageAspectRatio(size),
          'response_format': 'b64_json',
          if (sourcePicture != null)
            'input_references': [
              {
                'type': 'image_url',
                'image_url': {'url': sourcePicture.dataUri},
              },
            ],
        },
      ),
    );
  }

  /// OpenRouter documents no refusal signal on a successful answer, so an
  /// answer without inline data is never labelled a refusal. A URL-only row
  /// is a picture address and is never downloaded.
  @override
  ImageReplyReading readReply(Map<String, dynamic> payload) =>
      readInlineImageReply(payload, provider: 'OpenRouter');

  @override
  ImageGenerationFailure failureForStatus(int statusCode) =>
      apiKeyImageFailureForStatus(statusCode, 'OpenRouter');
}
