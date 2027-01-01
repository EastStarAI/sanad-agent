import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

import '../../../capabilities/image/image_policy.dart';
import '../../constants.dart';
import 'image_generation_binding.dart';

/// The largest base64 picture payload the shared preparation accepts: a
/// picture as large as the shared preparation accepts, which then brings it
/// under the stored limit.
const int imageGenerationMaxBase64Chars =
    (ImagePolicy.maxInputBytes + 2) ~/ 3 * 4;

/// Default response cap: the largest accepted base64 payload plus its JSON
/// envelope; anything larger is rejected as too large without decoding.
const int imageGenerationMaxResponseBodyBytes =
    imageGenerationMaxBase64Chars + 65536;

/// Check a configured connection address against the binding's fixed allowlist.
bool isFixedImageAddress(String baseUrl, String official, [String? legacy]) {
  final normalized = baseUrl
      .trim()
      .replaceFirst(RegExp(r'/+$'), '')
      .toLowerCase();
  return normalized == official || normalized == legacy;
}

/// Classify an API-key provider error without consuming untrusted error text.
ImageGenerationFailure apiKeyImageFailureForStatus(
  int statusCode,
  String provider,
) {
  final (kind, message) = switch (statusCode) {
    401 => (
      ImageGenerationFailureKind.unauthorized,
      '$provider did not accept the API key for image generation.',
    ),
    402 => (
      ImageGenerationFailureKind.paymentRequired,
      '$provider image generation requires paid credit on this API key.',
    ),
    403 => (
      ImageGenerationFailureKind.forbidden,
      '$provider refused image generation for this API key.',
    ),
    429 => (
      ImageGenerationFailureKind.rateLimited,
      '$provider rate limited the image request.',
    ),
    _ => (
      ImageGenerationFailureKind.upstreamError,
      '$provider image generation failed with HTTP $statusCode.',
    ),
  };
  return ImageGenerationFailure(
    kind: kind,
    message: message,
    statusCode: statusCode,
  );
}

/// Headers and body prepared for one image request attempt. [endpoint]
/// overrides the binding's fixed address for an edit request.
class PreparedImageRequest {
  const PreparedImageRequest({
    required this.headers,
    required this.body,
    this.endpoint,
  });

  final Map<String, String> headers;
  final Map<String, Object?> body;
  final Uri? endpoint;
}

/// Outcome of preparing one attempt before anything is sent.
sealed class ImageRequestPreparation {
  const ImageRequestPreparation();
}

/// Reading of a decoded 200 body: either the inline base64 picture or a
/// classified failure. Bindings whose reply can document a refusal or a
/// reported failed status classify it here.
sealed class ImageReplyReading {
  const ImageReplyReading();
}

final class ImageReplyPicture extends ImageReplyReading {
  const ImageReplyPicture(this.base64);

  final String base64;
}

final class ImageReplyFailure extends ImageReplyReading {
  const ImageReplyFailure(this.failure);

  final ImageGenerationFailure failure;
}

final class ReadyImageRequest extends ImageRequestPreparation {
  const ReadyImageRequest(this.request);

  final PreparedImageRequest request;
}

final class RefusedImageRequest extends ImageRequestPreparation {
  const RefusedImageRequest(this.failure);

  final ImageGenerationFailure failure;
}

/// Shared single-attempt HTTP flow for image-generation provider bindings.
///
/// A binding decides its own endpoint, credential, body and failure copy.
/// Everything else is shared: blank and cancel checks before sending, one POST
/// without redirects, bounded body read, base64 decode under the shared image
/// limit, and unknown-outcome reporting for requests that were already sent.
abstract class HttpImageGenerationBinding implements ImageGenerationBinding {
  HttpImageGenerationBinding({
    http.Client Function()? clientFactory,
    Duration timeout = const Duration(seconds: 300),
    String? userAgent,
    int? maxBase64Chars,
    int? maxResponseBodyBytes,
  }) : _clientFactory = clientFactory ?? IOClient.new,
       _timeout = timeout,
       _userAgent = userAgent ?? 'SanadAgent/${loadAgentVersion()}',
       _maxBase64Chars = maxBase64Chars ?? imageGenerationMaxBase64Chars,
       _maxResponseBodyBytes =
           maxResponseBodyBytes ?? imageGenerationMaxResponseBodyBytes;

  final http.Client Function() _clientFactory;
  final Duration _timeout;
  final String _userAgent;
  final int _maxBase64Chars;
  final int _maxResponseBodyBytes;

  /// The only endpoint the single POST may be sent to.
  Uri get endpoint;

  /// No API-key binding accepts a source picture until its provider does.
  @override
  bool get acceptsSourcePicture => false;

  @override
  ImageGenerationSourcePictureLimits? get sourcePictureLimits => null;

  String get userAgent => _userAgent;

  /// Provider-specific copy and category for a non-200, non-redirect reply.
  ImageGenerationFailure failureForStatus(int statusCode);

  /// Prepares one attempt, or returns a safe failure when nothing may be sent.
  ImageRequestPreparation prepareRequest({
    required String prompt,
    required ImageGenerationQuality quality,
    required ImageGenerationSize size,
    ImageGenerationSourcePicture? sourcePicture,
  });

  /// Reads a decoded 200 body into the inline base64 picture or a classified
  /// failure. The default reads `data[0].b64_json`, and any other shape is a
  /// reply without a picture. A binding whose wire documents a refusal or a
  /// failed status overrides this.
  ImageReplyReading readReply(Map<String, dynamic> payload) =>
      readInlineImageReply(payload);

  /// Read one inline image. An address is only reported, never fetched.
  ImageReplyReading readInlineImageReply(
    Map<String, dynamic> payload, {
    String? provider,
  }) {
    final data = payload['data'];
    final first = data is List && data.isNotEmpty ? data.first : null;
    final raw = first is Map ? first['b64_json'] : null;
    if (raw is String && raw.trim().isNotEmpty) return ImageReplyPicture(raw);
    if (provider == null) {
      return returnedNoPicture('The image service returned no image data.');
    }
    final url = first is Map ? first['url'] : null;
    return returnedNoPicture(
      url is String && url.trim().isNotEmpty
          ? '$provider returned no picture, only an address.'
          : '$provider returned no picture.',
    );
  }

  /// A 200 reply that carried no inline picture, never labelled a refusal.
  ImageReplyFailure returnedNoPicture(String message) => ImageReplyFailure(
    ImageGenerationFailure(
      kind: ImageGenerationFailureKind.emptyData,
      message: message,
      statusCode: 200,
    ),
  );

  @override
  Future<ImageGenerationOutcome> generateImage(
    ImageGenerationRequest request, {
    Future<void>? cancelSignal,
    bool Function()? isCancelled,
    void Function()? onRequestSent,
  }) async {
    final prompt = request.prompt.trim();
    if (prompt.isEmpty) {
      return const ImageGenerationFailure(
        kind: ImageGenerationFailureKind.invalidRequest,
        message: 'Image prompt cannot be blank.',
      );
    }
    if (isCancelled?.call() == true) {
      return const ImageGenerationFailure(
        kind: ImageGenerationFailureKind.cancelledBeforeSend,
        message: 'Image generation was cancelled before a request was sent.',
      );
    }
    if (request.sourcePicture != null && !acceptsSourcePicture) {
      return const ImageGenerationFailure(
        kind: ImageGenerationFailureKind.invalidRequest,
        message: 'The selected image provider does not accept a source picture.',
      );
    }

    // The client is opened and the credential is read at the last moment: a
    // sign-out or selection change before this synchronous sequence wins and
    // sends nothing.
    final client = _clientFactory();
    final http.Request imageRequest;
    try {
      final preparation = prepareRequest(
        prompt: prompt,
        quality: request.quality,
        size: request.size,
        sourcePicture: request.sourcePicture,
      );
      if (preparation is RefusedImageRequest) {
        client.close();
        return preparation.failure;
      }
      final ready = preparation as ReadyImageRequest;
      final wireRequest = http.Request(
        'POST',
        ready.request.endpoint ?? endpoint,
      )
        ..followRedirects = false
        ..maxRedirects = 0
        ..persistentConnection = false;
      wireRequest.headers.addAll(ready.request.headers);
      wireRequest.body = jsonEncode(ready.request.body);
      imageRequest = wireRequest;
    } catch (_) {
      client.close();
      return const ImageGenerationFailure(
        kind: ImageGenerationFailureKind.invalidRequest,
        message: 'The image request could not be prepared.',
      );
    }

    // Durable attempt marker before the single POST: a crash, cancel, or
    // timeout after this point is unknown and must never be replayed.
    if (onRequestSent != null) {
      try {
        onRequestSent();
      } catch (_) {
        client.close();
        return const ImageGenerationFailure(
          kind: ImageGenerationFailureKind.invalidRequest,
          message: 'The image request could not be started safely.',
        );
      }
    }

    try {
      return await _sendOnce(
        client: client,
        request: imageRequest,
        cancelSignal: cancelSignal,
      );
    } finally {
      client.close();
    }
  }

  Future<ImageGenerationOutcome> _sendOnce({
    required http.Client client,
    required http.Request request,
    required Future<void>? cancelSignal,
  }) async {
    final operation = () async {
      final response = await client.send(request);
      if (response.statusCode >= 300 && response.statusCode < 400) {
        await _discardResponse(response);
        return ImageGenerationFailure(
          kind: ImageGenerationFailureKind.redirectRefused,
          message:
              'The image service returned a redirect. The request was not '
              'followed.',
          statusCode: response.statusCode,
        );
      }
      if (response.statusCode != 200) {
        await _discardResponse(response);
        return failureForStatus(response.statusCode);
      }
      final body = await _readBoundedBody(response, _maxResponseBodyBytes);
      if (body.tooLarge) {
        return ImageGenerationFailure(
          kind: ImageGenerationFailureKind.tooLarge,
          message:
              'The image service response exceeded the 20 MiB image limit.',
          statusCode: 200,
        );
      }
      return _interpretSuccess(response, body.bytes!);
    }();

    ImageGenerationFailure unknown(ImageGenerationFailureKind kind) =>
        ImageGenerationFailure(
          kind: kind,
          message: imageGenerationUnknownOutcomeMessage,
          unknownOutcome: true,
        );
    return Future.any<ImageGenerationOutcome>([
      operation.catchError(
        (Object _) => unknown(ImageGenerationFailureKind.transportError),
      ),
      if (cancelSignal != null)
        cancelSignal.then(
          (_) => unknown(ImageGenerationFailureKind.cancelledAfterSend),
        ),
    ]).timeout(
      _timeout,
      onTimeout: () => unknown(ImageGenerationFailureKind.timedOut),
    );
  }

  Future<_BodyRead> _readBoundedBody(
    http.StreamedResponse response,
    int maxBytes,
  ) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in response.stream) {
      if (builder.length + chunk.length > maxBytes) {
        return const _BodyRead.tooLarge();
      }
      builder.add(chunk);
    }
    return _BodyRead.ok(builder.takeBytes());
  }

  Future<void> _discardResponse(http.StreamedResponse response) async {
    try {
      final subscription = response.stream.listen((_) {}, onError: (_) {});
      await subscription.cancel();
    } catch (_) {
      // A response we will not read cannot change the safe failure result.
    }
  }

  ImageGenerationOutcome _interpretSuccess(
    http.StreamedResponse response,
    Uint8List body,
  ) {
    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(body));
    } catch (_) {
      return const ImageGenerationFailure(
        kind: ImageGenerationFailureKind.malformedImage,
        message: 'The image service returned an unreadable response.',
        statusCode: 200,
      );
    }
    if (decoded is! Map) {
      return const ImageGenerationFailure(
        kind: ImageGenerationFailureKind.malformedImage,
        message: 'The image service returned an unreadable response.',
        statusCode: 200,
      );
    }
    final payload = Map<String, dynamic>.from(decoded);
    final reading = readReply(payload);
    if (reading is ImageReplyFailure) return reading.failure;
    final base64Text = (reading as ImageReplyPicture).base64.trim();
    if (base64Text.length > _maxBase64Chars) {
      return const ImageGenerationFailure(
        kind: ImageGenerationFailureKind.tooLarge,
        message: 'The generated image exceeded the 20 MiB image limit.',
        statusCode: 200,
      );
    }
    final Uint8List bytes;
    try {
      bytes = base64.decode(base64.normalize(base64Text));
    } catch (_) {
      return const ImageGenerationFailure(
        kind: ImageGenerationFailureKind.malformedImage,
        message: 'The image service returned an unreadable image.',
        statusCode: 200,
      );
    }
    if (bytes.isEmpty) {
      return const ImageGenerationFailure(
        kind: ImageGenerationFailureKind.emptyData,
        message: 'The image service returned no image data.',
        statusCode: 200,
      );
    }
    if (!ImagePolicy.isInputWithinLimit(bytes.length)) {
      return const ImageGenerationFailure(
        kind: ImageGenerationFailureKind.tooLarge,
        message: 'The generated image exceeded the 20 MiB image limit.',
        statusCode: 200,
      );
    }
    final mime = ImagePolicy.sniffMimeType(bytes);
    if (mime == null ||
        !const {'image/png', 'image/jpeg', 'image/webp'}.contains(mime)) {
      return const ImageGenerationFailure(
        kind: ImageGenerationFailureKind.malformedImage,
        message: 'The image service returned data that is not an image.',
        statusCode: 200,
      );
    }
    // Only known wire values may cross from the raw reply into tool history.
    final quality = payload['quality'];
    final size = payload['size'];
    return ImageGenerationSuccess(
      bytes: bytes,
      statusCode: response.statusCode,
      reportedQuality: const {'low', 'medium', 'high'}.contains(quality)
          ? quality as String
          : null,
      reportedSize:
          ImageGenerationSize.values.any((s) => s.wirePixelSize == size)
          ? size as String
          : null,
    );
  }
}

class _BodyRead {
  const _BodyRead.ok(this.bytes) : tooLarge = false;
  const _BodyRead.tooLarge() : bytes = null, tooLarge = true;

  final Uint8List? bytes;
  final bool tooLarge;
}
