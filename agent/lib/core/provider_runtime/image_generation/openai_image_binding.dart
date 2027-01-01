import '../provider_credential_service.dart';
import '../provider_instance_repository.dart';
import 'image_generation_binding.dart';
import 'image_generation_http.dart';

/// The only OpenAI image endpoint Sanad calls. The API key is never sent to
/// any other host or path, and redirects are never followed.
const String openAiImageEndpoint =
    'https://api.openai.com/v1/images/generations';

/// The only OpenAI image edit endpoint Sanad calls (`POST /images/edits`,
/// JSON body with `images: [{image_url: data URL}]`; official reference read
/// 2027-01-01). The key is never sent to any other host or path.
const String openAiImageEditEndpoint =
    'https://api.openai.com/v1/images/edits';

/// The one connection address accepted for OpenAI image generation. A
/// connection with a changed address is refused before anything is sent.
const String openAiImageBaseUrl = 'https://api.openai.com/v1';

/// Default OpenAI image model; the official image API lists it for
/// `POST /v1/images/generations` and the edit reference lists it for
/// `POST /v1/images/edits`.
const String openAiImageModel = 'gpt-image-2.6-flare';

/// The official edit reference's `image_url` maximum length in characters.
const int openAiImageEditMaxImageUrlChars = 20971520;

/// OpenAI accepts PNG, JPEG, or WebP input and caps `image_url` at 20,971,520
/// characters (`developers.openai.com/api/reference/resources/images/methods/edit`,
/// read 2027-01-01).
const ImageGenerationSourcePictureLimits openAiImageSourcePictureLimits =
    ImageGenerationSourcePictureLimits(
      mimeTypes: {'image/png', 'image/jpeg', 'image/webp'},
      maxEncodedDataUrlChars: openAiImageEditMaxImageUrlChars,
    );
const Duration openAiImageTimeout = Duration(seconds: 300);

/// True when [baseUrl] is the single fixed OpenAI API address.
bool isOpenAiImageAddress(String baseUrl) =>
    isFixedImageAddress(baseUrl, openAiImageBaseUrl);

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
  bool get acceptsSourcePicture => true;

  @override
  ImageGenerationSourcePictureLimits? get sourcePictureLimits =>
      openAiImageSourcePictureLimits;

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
    ImageGenerationSourcePicture? sourcePicture,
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
        endpoint:
            sourcePicture == null
                ? null
                : Uri.parse(openAiImageEditEndpoint),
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
          if (sourcePicture != null)
            'images': [
              {'image_url': sourcePicture.dataUri},
            ],
        },
      ),
    );
  }

  @override
  ImageGenerationFailure failureForStatus(int statusCode) =>
      apiKeyImageFailureForStatus(statusCode, 'OpenAI');
}
