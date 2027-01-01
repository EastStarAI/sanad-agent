import 'dart:convert';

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

/// Inline image data limits the whole Interactions request to 20 MB
/// (`ai.google.dev/gemini-api/docs/image-understanding`, read 2027-01-01).
/// Use the stricter decimal reading of that documented total.
const int geminiImageInlineRequestLimitBytes = 20 * 1000 * 1000;

/// Gemini documents PNG, JPEG, WebP, HEIC, and HEIF image inputs; Sanad
/// source admission prepares PNG, JPEG, and WebP only, so those are the
/// stated types here.
const ImageGenerationSourcePictureLimits _sourcePictureLimits =
    ImageGenerationSourcePictureLimits(
      mimeTypes: {'image/png', 'image/jpeg', 'image/webp'},
      maxEncodedDataUrlChars: geminiImageInlineRequestLimitBytes,
      requestDataUrlBudget: _sourcePictureBudget,
    );

// The MIME length appears in both the data URL and JSON, so it cancels out.
int _sourcePictureBudget(String prompt, ImageGenerationSize size) =>
    geminiImageInlineRequestLimitBytes +
    'data:image/png;base64,'.length -
    utf8
        .encode(
          jsonEncode(
            _interactionBody(prompt, size, const {
              'type': 'image',
              'mime_type': 'image/png',
              'data': '',
            }),
          ),
        )
        .length;

Map<String, Object?> _interactionBody(
  String prompt,
  ImageGenerationSize size,
  Map<String, Object?>? imageBlock,
) => {
  'model': geminiImageModel,
  // This single-turn call never continues server-side; opt out of retention.
  'store': false,
  'input': [
    {'type': 'text', 'text': prompt},
    ?imageBlock,
  ],
  'response_format': {
    'type': 'image',
    'aspect_ratio': geminiImageAspectRatio(size),
    'image_size': geminiImageSize,
  },
};

const Duration geminiImageTimeout = Duration(seconds: 300);

/// Maps our three logical sizes to the closest aspect ratio Gemini offers.
String geminiImageAspectRatio(ImageGenerationSize size) => switch (size) {
  ImageGenerationSize.square => '1:1',
  ImageGenerationSize.portrait => '2:3',
  ImageGenerationSize.landscape => '3:2',
};

/// True when [baseUrl] is the official Gemini connection address.
bool isGeminiImageAddress(String baseUrl) =>
    isFixedImageAddress(baseUrl, geminiImageBaseUrl);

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
  bool get acceptsSourcePicture => true;

  @override
  ImageGenerationSourcePictureLimits? get sourcePictureLimits =>
      _sourcePictureLimits;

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
    ImageGenerationSourcePicture? sourcePicture,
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
    Map<String, Object?>? imageBlock;
    if (sourcePicture != null) {
      if (sourcePicture.dataUri.length > _sourcePictureBudget(prompt, size)) {
        return const RefusedImageRequest(
          ImageGenerationFailure(
            kind: ImageGenerationFailureKind.tooLarge,
            message:
                'The source picture is too large for the selected image provider.',
          ),
        );
      }
      imageBlock = _sourceImageBlock(sourcePicture.dataUri);
      if (imageBlock == null) {
        return const RefusedImageRequest(
          ImageGenerationFailure(
            kind: ImageGenerationFailureKind.invalidRequest,
            message: 'The Gemini source picture could not be prepared.',
          ),
        );
      }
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
        body: _interactionBody(prompt, size, imageBlock),
      ),
    );
  }

  /// Splits the prepared data URL into the documented Interactions image
  /// block: base64 data without the `data:` prefix, plus its MIME type. The
  /// base64 payload is the prepared source bytes unchanged.
  Map<String, Object?>? _sourceImageBlock(String dataUri) {
    const marker = ';base64,';
    if (!dataUri.startsWith('data:')) return null;
    final markerAt = dataUri.indexOf(marker);
    if (markerAt < 0) return null;
    final mimeType = dataUri.substring('data:'.length, markerAt);
    final data = dataUri.substring(markerAt + marker.length);
    if (data.isEmpty || !_sourcePictureLimits.mimeTypes.contains(mimeType)) {
      return null;
    }
    return {'type': 'image', 'mime_type': mimeType, 'data': data};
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
  ImageGenerationFailure failureForStatus(int statusCode) =>
      apiKeyImageFailureForStatus(statusCode, 'Gemini');
}
