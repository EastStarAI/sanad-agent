import '../provider_credential_service.dart';
import '../provider_instance_repository.dart';
import 'image_generation_binding.dart';
import 'image_generation_http.dart';

/// The only Gemini image endpoint Sanad calls. As with the OpenAI binding, the
/// fixed address keeps the key off every host the user did not connect.
const String geminiImageEndpoint =
    'https://generativelanguage.googleapis.com/v1beta/interactions';

/// The one connection address accepted for Gemini image generation; it is the
/// Gemini template's official base URL. A changed address is refused before
/// anything is sent.
const String geminiImageBaseUrl =
    'https://generativelanguage.googleapis.com/v1beta/openai';

/// Default Gemini image model: the stable, cheapest and fastest standard model
/// on the official image-generation and pricing pages read 2027-01-01
/// (`gemini-3.1-flash-lite-image`, $0.0336 per 1K image). Never a preview.
const String geminiImageModel = 'gemini-3.1-flash-lite-image';

/// The image-generation REST examples pin this Api-Revision value.
const String geminiImageRevision = '2026-05-20';

/// The one image size this model supports: 1K (2K and 4K are unsupported).
const String geminiImageSize = '1K';

const Duration geminiImageTimeout = Duration(seconds: 300);

/// Maps our three logical sizes to the closest aspect ratio Gemini offers.
String geminiImageAspectRatio(ImageGenerationSize size) => switch (size) {
  ImageGenerationSize.square => '1:1',
  ImageGenerationSize.portrait => '2:3',
  ImageGenerationSize.landscape => '3:2',
};

/// True when [baseUrl] is the official Gemini connection address.
bool isGeminiImageAddress(String baseUrl) {
  var normalized = baseUrl.trim();
  while (normalized.endsWith('/')) {
    normalized = normalized.substring(0, normalized.length - 1);
  }
  return normalized.toLowerCase() == geminiImageBaseUrl;
}

/// One-attempt Gemini image binding backed by a Gemini API-key connection.
///
/// The key is read at request time and only enters the `x-goog-api-key` header
/// of the single POST; it never appears in a URL, failure message, log, or
/// tool result. Gemini has no quality wire field, so quality is not sent.
class GeminiImageBinding extends HttpImageGenerationBinding
    implements ImageGenerationProviderInfo {
  GeminiImageBinding({
    required this.instanceId,
    required ProviderCredentialService credentials,
    required ProviderInstanceRepository instances,
    super.clientFactory,
    super.timeout = geminiImageTimeout,
    super.userAgent,
    super.maxBase64Chars,
    super.maxResponseBodyBytes,
    this.providerName = 'Gemini',
  }) : _credentials = credentials,
       _instances = instances;

  final String instanceId;
  final ProviderCredentialService _credentials;
  final ProviderInstanceRepository _instances;
  @override
  final String providerName;

  @override
  Uri get endpoint => Uri.parse(geminiImageEndpoint);

  @override
  String get providerIdentity => 'gemini:$instanceId';

  @override
  String get model => geminiImageModel;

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
    if (!isGeminiImageAddress(instance?.effectiveBaseUrl ?? '')) {
      return const RefusedImageRequest(
        ImageGenerationFailure(
          kind: ImageGenerationFailureKind.invalidRequest,
          message: 'The Gemini connection address cannot be used for images.',
        ),
      );
    }
    final key = _credentials.rawForResolver(instanceId)?.apiKey?.trim() ?? '';
    if (key.isEmpty) {
      return const RefusedImageRequest(
        ImageGenerationFailure(
          kind: ImageGenerationFailureKind.authentication,
          message:
              'Gemini is not connected for image generation. Add a Gemini '
              'API key.',
        ),
      );
    }
    return ReadyImageRequest(
      PreparedImageRequest(
        headers: {
          'x-goog-api-key': key,
          'Content-Type': 'application/json',
          'Accept': 'application/json',
          'Api-Revision': geminiImageRevision,
          'User-Agent': userAgent,
        },
        body: {
          'model': model,
          // This single-turn call never continues server-side; opt out of
          // retaining the Interaction (55 days on the paid tier by default).
          'store': false,
          'input': [
            {'type': 'text', 'text': prompt},
          ],
          'response_format': {
            'type': 'image',
            'aspect_ratio': geminiImageAspectRatio(size),
            'image_size': geminiImageSize,
          },
        },
      ),
    );
  }

  @override
  ImageReplyReading readReply(Map<String, dynamic> payload) {
    final status = payload['status'];
    if (status is String && status.isNotEmpty && status != 'completed') {
      return const ImageReplyFailure(
        ImageGenerationFailure(
          kind: ImageGenerationFailureKind.providerFailed,
          message: 'Gemini reported the image request as failed or incomplete.',
          statusCode: 200,
        ),
      );
    }
    final picture = _inlinePicture(payload);
    if (picture != null) return ImageReplyPicture(picture);
    if (_hasImageAddress(payload)) {
      return returnedNoPicture('Gemini returned no picture, only an address.');
    }
    // Documented refusal evidence: a completed interaction that carries model
    // text and no picture at all.
    if (status == 'completed' && _hasText(payload)) {
      return const ImageReplyFailure(
        ImageGenerationFailure(
          kind: ImageGenerationFailureKind.contentRefused,
          message: 'Gemini refused the image request.',
          statusCode: 200,
        ),
      );
    }
    return returnedNoPicture('Gemini returned no picture.');
  }

  Iterable<Map> _modelOutputBlocks(Map<String, dynamic> payload) sync* {
    final steps = payload['steps'];
    if (steps is! List) return;
    for (final step in steps) {
      if (step is! Map || step['type'] != 'model_output') continue;
      final content = step['content'];
      if (content is! List) continue;
      for (final block in content) {
        if (block is Map) yield block;
      }
    }
  }

  String? _inlinePicture(Map<String, dynamic> payload) {
    for (final block in _modelOutputBlocks(payload)) {
      if (block['type'] != 'image') continue;
      final data = block['data'];
      if (data is String && data.trim().isNotEmpty) return data;
    }
    final outputImage = payload['output_image'];
    final data = outputImage is Map ? outputImage['data'] : null;
    return data is String && data.trim().isNotEmpty ? data : null;
  }

  bool _hasImageAddress(Map<String, dynamic> payload) {
    for (final block in _modelOutputBlocks(payload)) {
      if (block['type'] != 'image') continue;
      final uri = block['uri'];
      if (uri is String && uri.trim().isNotEmpty) return true;
    }
    final outputImage = payload['output_image'];
    final uri = outputImage is Map ? outputImage['uri'] : null;
    return uri is String && uri.trim().isNotEmpty;
  }

  bool _hasText(Map<String, dynamic> payload) {
    for (final block in _modelOutputBlocks(payload)) {
      if (block['type'] != 'text') continue;
      final text = block['text'];
      if (text is String && text.trim().isNotEmpty) return true;
    }
    final outputText = payload['output_text'];
    return outputText is String && outputText.trim().isNotEmpty;
  }

  @override
  ImageGenerationFailure failureForStatus(int statusCode) {
    if (statusCode == 401) {
      return ImageGenerationFailure(
        kind: ImageGenerationFailureKind.unauthorized,
        message: 'Gemini did not accept the API key for image generation.',
        statusCode: statusCode,
      );
    }
    if (statusCode == 402) {
      return ImageGenerationFailure(
        kind: ImageGenerationFailureKind.paymentRequired,
        message:
            'Gemini image generation requires paid credit on this API key.',
        statusCode: statusCode,
      );
    }
    if (statusCode == 403) {
      return ImageGenerationFailure(
        kind: ImageGenerationFailureKind.forbidden,
        message: 'Gemini refused image generation for this API key.',
        statusCode: statusCode,
      );
    }
    if (statusCode == 429) {
      return ImageGenerationFailure(
        kind: ImageGenerationFailureKind.rateLimited,
        message: 'Gemini rate limited the image request.',
        statusCode: statusCode,
      );
    }
    return ImageGenerationFailure(
      kind: ImageGenerationFailureKind.upstreamError,
      message: 'Gemini image generation failed with HTTP $statusCode.',
      statusCode: statusCode,
    );
  }
}
