import '../provider_credential_service.dart';
import '../provider_instance_repository.dart';
import 'image_generation_binding.dart';
import 'image_generation_http.dart';

/// The only OpenCode Zen image endpoint Sanad calls: the console's
/// OpenAI-compatible Images path on the connection's own base URL. The key is
/// never sent to any other host or path, and redirects are never followed.
const String openCodeZenImageEndpoint =
    'https://opencode.ai/inference/openai/v1/images/generations';

/// The one connection address accepted for OpenCode Zen image generation; it
/// is the opencode-zen template's official base URL. Any other address is
/// refused before anything is sent.
const String openCodeZenImageBaseUrl =
    'https://opencode.ai/inference/openai/v1';

/// Default OpenCode Zen image model: the only OpenAI Images model in the
/// console catalog read 2027-01-01 (`gpt-image-2.5-sunburst`), documented on
/// the Images API with the request and `data[].b64_json` answer used here.
/// Price: $1.00 per image plus $8/$30 per 1M input/output tokens.
const String openCodeZenImageModel = 'gpt-image-2.5-sunburst';

const Duration openCodeZenImageTimeout = Duration(seconds: 300);

/// True when [baseUrl] is the official OpenCode Zen connection address.
bool isOpenCodeZenImageAddress(String baseUrl) {
  var normalized = baseUrl.trim();
  while (normalized.endsWith('/')) {
    normalized = normalized.substring(0, normalized.length - 1);
  }
  return normalized.toLowerCase() == openCodeZenImageBaseUrl;
}

/// One-attempt OpenCode Zen image binding backed by an OpenCode Zen API-key
/// connection.
///
/// The key is read at request time and only enters the `Authorization` header
/// of the single POST; it never appears in a URL, failure message, log, or
/// tool result.
class OpenCodeZenImageBinding extends HttpImageGenerationBinding
    implements ImageGenerationProviderInfo {
  OpenCodeZenImageBinding({
    required this.instanceId,
    required ProviderCredentialService credentials,
    required ProviderInstanceRepository instances,
    super.clientFactory,
    super.timeout = openCodeZenImageTimeout,
    super.userAgent,
    super.maxBase64Chars,
    super.maxResponseBodyBytes,
    this.providerName = 'OpenCode Zen',
  }) : _credentials = credentials,
       _instances = instances;

  final String instanceId;
  final ProviderCredentialService _credentials;
  final ProviderInstanceRepository _instances;
  @override
  final String providerName;

  @override
  Uri get endpoint => Uri.parse(openCodeZenImageEndpoint);

  @override
  String get providerIdentity => 'opencode-zen:$instanceId';

  @override
  String get model => openCodeZenImageModel;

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
    if (!isOpenCodeZenImageAddress(instance?.effectiveBaseUrl ?? '')) {
      return const RefusedImageRequest(
        ImageGenerationFailure(
          kind: ImageGenerationFailureKind.invalidRequest,
          message: 'The OpenCode Zen connection address cannot be used for images.',
        ),
      );
    }
    final key = _credentials.rawForResolver(instanceId)?.apiKey?.trim() ?? '';
    if (key.isEmpty) {
      return const RefusedImageRequest(
        ImageGenerationFailure(
          kind: ImageGenerationFailureKind.authentication,
          message:
              'OpenCode Zen is not connected for image generation. Add an '
              'OpenCode Zen API key.',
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
          'size': size.wirePixelSize,
        },
      ),
    );
  }

  /// Console documents no refusal signal for OpenAI image models, so an answer
  /// without inline data is never labelled a refusal. Zen never returns an
  /// image URL; a URL-only row is still reported as an address and never
  /// downloaded.
  @override
  ImageReplyReading readReply(Map<String, dynamic> payload) {
    final data = payload['data'];
    final first = data is List && data.isNotEmpty ? data.first : null;
    final raw = first is Map ? first['b64_json'] : null;
    if (raw is String && raw.trim().isNotEmpty) return ImageReplyPicture(raw);
    final url = first is Map ? first['url'] : null;
    if (url is String && url.trim().isNotEmpty) {
      return returnedNoPicture(
        'OpenCode Zen returned no picture, only an address.',
      );
    }
    return returnedNoPicture('OpenCode Zen returned no picture.');
  }

  @override
  ImageGenerationFailure failureForStatus(int statusCode) {
    if (statusCode == 401) {
      return ImageGenerationFailure(
        kind: ImageGenerationFailureKind.unauthorized,
        message: 'OpenCode Zen did not accept the API key for image generation.',
        statusCode: statusCode,
      );
    }
    if (statusCode == 402) {
      return ImageGenerationFailure(
        kind: ImageGenerationFailureKind.paymentRequired,
        message:
            'OpenCode Zen image generation requires paid credit on this API '
            'key.',
        statusCode: statusCode,
      );
    }
    if (statusCode == 403) {
      return ImageGenerationFailure(
        kind: ImageGenerationFailureKind.forbidden,
        message: 'OpenCode Zen refused image generation for this API key.',
        statusCode: statusCode,
      );
    }
    if (statusCode == 429) {
      return ImageGenerationFailure(
        kind: ImageGenerationFailureKind.rateLimited,
        message: 'OpenCode Zen rate limited the image request.',
        statusCode: statusCode,
      );
    }
    return ImageGenerationFailure(
      kind: ImageGenerationFailureKind.upstreamError,
      message: 'OpenCode Zen image generation failed with HTTP $statusCode.',
      statusCode: statusCode,
    );
  }
}
