import '../provider_credential_service.dart';
import '../provider_instance_repository.dart';
import 'image_generation_binding.dart';
import 'image_generation_http.dart';

/// The only xAI image endpoint Sanad calls; the key is never sent to any other
/// host or path, and redirects are never followed.
const String xaiImageEndpoint = 'https://api.grok.com/v1/images/generations';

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
bool isXaiImageAddress(String baseUrl) {
  var normalized = baseUrl.trim();
  while (normalized.endsWith('/')) {
    normalized = normalized.substring(0, normalized.length - 1);
  }
  final lower = normalized.toLowerCase();
  return lower == xaiImageBaseUrl || lower == xaiImageLegacyBaseUrl;
}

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
          'aspect_ratio': xaiImageAspectRatio(size),
          'response_format': 'b64_json',
        },
      ),
    );
  }

  /// The synchronous REST schema documents no refusal or moderation field, so
  /// an answer without inline data is never labelled a refusal.
  @override
  ImageReplyReading readReply(Map<String, dynamic> payload) {
    final data = payload['data'];
    final first = data is List && data.isNotEmpty ? data.first : null;
    final raw = first is Map ? first['b64_json'] : null;
    if (raw is String && raw.trim().isNotEmpty) return ImageReplyPicture(raw);
    final url = first is Map ? first['url'] : null;
    if (url is String && url.trim().isNotEmpty) {
      return returnedNoPicture('xAI returned no picture, only an address.');
    }
    return returnedNoPicture('xAI returned no picture.');
  }

  @override
  ImageGenerationFailure failureForStatus(int statusCode) {
    if (statusCode == 401) {
      return ImageGenerationFailure(
        kind: ImageGenerationFailureKind.unauthorized,
        message: 'xAI did not accept the API key for image generation.',
        statusCode: statusCode,
      );
    }
    if (statusCode == 402) {
      return ImageGenerationFailure(
        kind: ImageGenerationFailureKind.paymentRequired,
        message: 'xAI image generation requires paid credit on this API key.',
        statusCode: statusCode,
      );
    }
    if (statusCode == 403) {
      return ImageGenerationFailure(
        kind: ImageGenerationFailureKind.forbidden,
        message: 'xAI refused image generation for this API key.',
        statusCode: statusCode,
      );
    }
    if (statusCode == 429) {
      return ImageGenerationFailure(
        kind: ImageGenerationFailureKind.rateLimited,
        message: 'xAI rate limited the image request.',
        statusCode: statusCode,
      );
    }
    return ImageGenerationFailure(
      kind: ImageGenerationFailureKind.upstreamError,
      message: 'xAI image generation failed with HTTP $statusCode.',
      statusCode: statusCode,
    );
  }
}
