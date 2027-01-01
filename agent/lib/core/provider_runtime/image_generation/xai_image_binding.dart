import '../../../capabilities/image/image_policy.dart';
import '../provider_credential_service.dart';
import '../provider_instance_repository.dart';
import 'image_generation_binding.dart';
import 'image_generation_http.dart';

/// The only xAI image endpoint Sanad calls; the key is never sent to any other
/// host or path, and redirects are never followed.
const String xaiImageEndpoint = 'https://api.grok.com/v1/images/generations';

/// The only xAI image edit endpoint Sanad calls for a source picture; the
/// same key rules as generation: never any other host or path, redirects
/// never followed.
const String xaiImageEditEndpoint = 'https://api.grok.com/v1/images/edits';

/// The xAI REST `ImageUrl` schema documents JPEG, PNG, or WebP data URLs and
/// no service size limit (official OpenAPI and REST reference read
/// 2027-01-01), so the binding states the shared local 20 MiB input ceiling
/// as its encoded data-URL limit, as the Codex binding does.
final ImageGenerationSourcePictureLimits xaiImageSourcePictureLimits =
    ImageGenerationSourcePictureLimits(
      mimeTypes: const {'image/png', 'image/jpeg', 'image/webp'},
      maxEncodedDataUrlChars:
          ImagePolicy.base64LengthForBytes(ImagePolicy.maxInputBytes) +
          'data:image/webp;base64,'.length,
    );

/// The official xAI connection addresses accepted for image generation: the
/// template default and its legacy alias. Any other address is refused before
/// anything is sent.
const String xaiImageBaseUrl = 'https://api.grok.com/v1';
const String xaiImageLegacyBaseUrl = 'https://api.x.ai/v1';

/// Default xAI image model: the cheapest stable standard model on the official
/// pricing page read 2027-01-01 (`grok-imagine-image`, $0.02 per image). The
/// `quality` field is documented for `grok-imagine-image-2.0` only, so it is
/// not sent and quality is reported as unknown.
const String xaiImageModel = 'grok-imagine-image';

const Duration xaiImageTimeout = Duration(seconds: 300);

/// Maps our three logical sizes to the closest aspect ratio xAI offers.
String xaiImageAspectRatio(ImageGenerationSize size) => switch (size) {
  ImageGenerationSize.square => '1:1',
  ImageGenerationSize.portrait => '2:3',
  ImageGenerationSize.landscape => '3:2',
};

/// True when [baseUrl] is one of the official xAI connection addresses.
bool isXaiImageAddress(String baseUrl) =>
    isFixedImageAddress(baseUrl, xaiImageBaseUrl, xaiImageLegacyBaseUrl);

/// One-attempt xAI image binding backed by an xAI API-key connection.
///
/// The key is read at request time and only enters the `Authorization` header
/// of the single POST; it never appears in a URL, failure message, log, or
/// tool result.
class XaiImageBinding extends HttpImageGenerationBinding
    implements ImageGenerationProviderInfo {
  XaiImageBinding({
    required this.instanceId,
    required ProviderCredentialService credentials,
    required ProviderInstanceRepository instances,
    super.clientFactory,
    super.timeout = xaiImageTimeout,
    super.userAgent,
    super.maxBase64Chars,
    super.maxResponseBodyBytes,
    this.providerName = 'xAI',
  }) : _credentials = credentials,
       _instances = instances;

  final String instanceId;
  final ProviderCredentialService _credentials;
  final ProviderInstanceRepository _instances;
  @override
  final String providerName;

  @override
  Uri get endpoint => Uri.parse(xaiImageEndpoint);

  @override
  bool get acceptsSourcePicture => true;

  @override
  ImageGenerationSourcePictureLimits? get sourcePictureLimits =>
      xaiImageSourcePictureLimits;

  @override
  String get providerIdentity => 'xai:$instanceId';

  @override
  String get model => xaiImageModel;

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
    if (!isXaiImageAddress(instance?.effectiveBaseUrl ?? '')) {
      return const RefusedImageRequest(
        ImageGenerationFailure(
          kind: ImageGenerationFailureKind.invalidRequest,
          message: 'The xAI connection address cannot be used for images.',
        ),
      );
    }
    final key = _credentials.rawForResolver(instanceId)?.apiKey?.trim() ?? '';
    if (key.isEmpty) {
      return const RefusedImageRequest(
        ImageGenerationFailure(
          kind: ImageGenerationFailureKind.authentication,
          message:
              'xAI is not connected for image generation. Add an xAI API key.',
        ),
      );
    }
    return ReadyImageRequest(
      PreparedImageRequest(
        endpoint: sourcePicture == null
            ? null
            : Uri.parse(xaiImageEditEndpoint),
        headers: {
          'Authorization': 'Bearer $key',
          'Content-Type': 'application/json',
          'Accept': 'application/json',
          'User-Agent': userAgent,
        },
        // An edit does not take aspect_ratio: the documented schema says a
        // single edited image always auto-detects it from the input.
        body: sourcePicture == null
            ? {
                'model': model,
                'prompt': prompt,
                'n': 1,
                'aspect_ratio': xaiImageAspectRatio(size),
                'response_format': 'b64_json',
              }
            : {
                'model': model,
                'prompt': prompt,
                'n': 1,
                'response_format': 'b64_json',
                'image': {'url': sourcePicture.dataUri},
              },
      ),
    );
  }

  /// The synchronous REST schema documents no refusal or moderation field, so
  /// an answer without inline data is never labelled a refusal.
  @override
  ImageReplyReading readReply(Map<String, dynamic> payload) =>
      readInlineImageReply(payload, provider: 'xAI');

  @override
  ImageGenerationFailure failureForStatus(int statusCode) =>
      apiKeyImageFailureForStatus(statusCode, 'xAI');
}
