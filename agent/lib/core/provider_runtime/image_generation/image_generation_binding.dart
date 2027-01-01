import 'dart:typed_data';

/// Quality tier sent to an image-generation provider.
enum ImageGenerationQuality {
  low,
  medium,
  high;

  static ImageGenerationQuality? tryParse(Object? value) {
    final wire = value?.toString().trim().toLowerCase();
    for (final quality in ImageGenerationQuality.values) {
      if (quality.name == wire) return quality;
    }
    return null;
  }
}

/// Logical aspect selection exposed to the model; each provider maps it to its
/// own wire size.
enum ImageGenerationSize {
  square('square', '1024x1024'),
  portrait('portrait', '1024x1536'),
  landscape('landscape', '1536x1024');

  const ImageGenerationSize(this.wireName, this.wirePixelSize);

  final String wireName;
  final String wirePixelSize;

  static ImageGenerationSize? tryParse(Object? value) {
    final wire = value?.toString().trim().toLowerCase();
    for (final size in ImageGenerationSize.values) {
      if (size.wireName == wire) return size;
    }
    return null;
  }
}

/// One image-generation request: one prompt, one picture, and an optional
/// source picture for providers that accept one.
class ImageGenerationRequest {
  const ImageGenerationRequest({
    required this.prompt,
    this.quality = ImageGenerationQuality.low,
    this.size = ImageGenerationSize.square,
    this.sourcePicture,
  });

  final String prompt;
  final ImageGenerationQuality quality;
  final ImageGenerationSize size;
  final ImageGenerationSourcePicture? sourcePicture;
}

/// One prepared source picture sent with the prompt as a data URL.
class ImageGenerationSourcePicture {
  const ImageGenerationSourcePicture({required this.dataUri});

  final String dataUri;
}

/// The limits a provider states for one source picture: accepted content MIME
/// types and the longest encoded data URL it accepts.
class ImageGenerationSourcePictureLimits {
  const ImageGenerationSourcePictureLimits({
    required this.mimeTypes,
    required this.maxEncodedDataUrlChars,
    this.requestDataUrlBudget,
  });

  final Set<String> mimeTypes;
  final int maxEncodedDataUrlChars;

  /// Budget after accounting for the prompt and the provider's wire envelope.
  final int Function(String prompt, ImageGenerationSize size)?
  requestDataUrlBudget;
}

/// Closed provider-neutral failure categories for image generation.
enum ImageGenerationFailureKind {
  invalidRequest,
  authentication,
  unauthorized,
  paymentRequired,
  forbidden,
  rateLimited,
  redirectRefused,
  upstreamError,

  /// The provider documented a refusal of the subject. Only set when the
  /// provider's own answer carries that documented signal.
  contentRefused,

  /// The provider reported the image request as failed or incomplete.
  providerFailed,
  emptyData,
  malformedImage,
  tooLarge,
  timedOut,
  cancelledBeforeSend,
  cancelledAfterSend,
  transportError,
}

/// Result of one image-generation attempt. Non-idempotent: a caller must never
/// retry an outcome marked [ImageGenerationFailure.unknownOutcome].
sealed class ImageGenerationOutcome {
  const ImageGenerationOutcome();
}

final class ImageGenerationSuccess extends ImageGenerationOutcome {
  ImageGenerationSuccess({
    required Uint8List bytes,
    required this.statusCode,
    required this.reportedQuality,
    required this.reportedSize,
  }) : bytes = Uint8List.fromList(bytes);

  final Uint8List bytes;
  final int statusCode;
  final String? reportedQuality;
  final String? reportedSize;
}

final class ImageGenerationFailure extends ImageGenerationOutcome {
  const ImageGenerationFailure({
    required this.kind,
    required this.message,
    this.statusCode,
    this.unknownOutcome = false,
  });

  final ImageGenerationFailureKind kind;
  final String message;
  final int? statusCode;

  /// True when the request may have reached the service and produced a paid
  /// image; the caller must report an unknown outcome and never retry.
  final bool unknownOutcome;
}

/// Model-facing warning for sent requests that may have generated an image.
const String imageGenerationRequestSentNotice =
    'The request was already sent and may be charged. Do not call this tool '
    'again unless the user asks.';

/// Shared safe wording for post-dispatch outcomes that cannot be confirmed.
const String imageGenerationUnknownOutcomeMessage =
    'The image request outcome is unknown, may have been generated. It will not '
    'be retried automatically. $imageGenerationRequestSentNotice';

/// Safe readiness reasons reported on the Models and Providers page.
abstract final class ImageGenerationNotReadyReason {
  static const String signInRequired = 'sign_in_required';
  static const String signInExpired = 'sign_in_expired';
  static const String keyMissing = 'key_missing';
  static const String addressChanged = 'address_changed';
}

/// Provider-neutral binding for one image-generation call.
abstract interface class ImageGenerationBinding {
  /// True when the provider accepts one source picture with the prompt.
  bool get acceptsSourcePicture;

  /// The provider's stated limits for one source picture, or null when the
  /// binding does not accept one.
  ImageGenerationSourcePictureLimits? get sourcePictureLimits;

  Future<ImageGenerationOutcome> generateImage(
    ImageGenerationRequest request, {
    Future<void>? cancelSignal,
    bool Function()? isCancelled,
    void Function()? onRequestSent,
  });
}

/// Non-secret provider facts a real binding adds to the permission card and
/// binds into the approval key, so an approval for one provider never covers
/// another. A binding without this interface keeps the provider-neutral ask.
abstract interface class ImageGenerationProviderInfo {
  /// Nonsecret provider identity bound into the approval key.
  String get providerIdentity;

  /// Provider display name shown in the permission card.
  String get providerName;

  /// Wire model shown in the permission card.
  String get model;

  /// Place shown in the permission card.
  String get providerPlace;

  /// True when one call spends paid credit on the user's own API key.
  bool get isPaid;
}

/// Resolves the active image binding for the current turn, or null when the
/// trial switch is off or no signed-in instance supports image generation.
typedef ImageGenerationBindingResolver = ImageGenerationBinding? Function();
