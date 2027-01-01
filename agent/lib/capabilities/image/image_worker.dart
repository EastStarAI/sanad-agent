import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import '../../core/models/tool_execution_result.dart';
import 'image_policy.dart';

/// Thrown when an image preparation or processing operation was cancelled.
///
/// Cancellation is deliberately not a policy failure: callers propagate it and
/// must never emit a late prepared result or dispatch an HTTP request.
final class ImageProcessingCancelled implements Exception {
  const ImageProcessingCancelled();

  @override
  String toString() => 'Image processing cancelled.';
}

/// Cancellation token shared by the request preparation context and the image
/// worker FIFO/isolate path.
final class ImageProcessingCancellation {
  bool _cancelled = false;
  final List<void Function()> _listeners = [];

  bool get isCancelled => _cancelled;

  void addListener(void Function() listener) {
    if (_cancelled) {
      listener();
      return;
    }
    _listeners.add(listener);
  }

  void removeListener(void Function() listener) {
    _listeners.remove(listener);
  }

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    final listeners = List<void Function()>.of(_listeners);
    _listeners.clear();
    for (final listener in listeners) {
      listener();
    }
  }
}

typedef ImageIsolateSpawner =
    Future<Isolate> Function(
      void Function(List<Object>) entryPoint,
      List<Object> message,
    );

class ImageWorker {
  ImageWorker({
    Duration timeout = ImagePolicy.processingTimeout,
    ImageIsolateSpawner? spawn,
  }) : _timeout = timeout,
       _spawn = spawn;

  final Duration _timeout;
  final ImageIsolateSpawner? _spawn;
  static final _semaphore = _AsyncSemaphore(ImagePolicy.maxConcurrency);

  Future<ImagePolicyResult> process(
    Uint8List bytes, {
    required ToolImageDetail detail,
    ImageProcessingCancellation? cancellation,
    String? sourceMimeType,
  }) => _validated(
    bytes,
    detail: detail,
    cancellation: cancellation,
    sourceMimeType: sourceMimeType,
  );

  /// Validates format, frame count, dimensions, and safe decoding while
  /// keeping the original bytes; the prompt wire-size ceiling does not apply.
  Future<ImagePolicyResult> verify(
    Uint8List bytes, {
    ImageProcessingCancellation? cancellation,
    String? sourceMimeType,
  }) => _validated(
    bytes,
    detail: null,
    cancellation: cancellation,
    sourceMimeType: sourceMimeType,
  );

  Future<ImagePolicyResult> _validated(
    Uint8List bytes, {
    required ToolImageDetail? detail,
    ImageProcessingCancellation? cancellation,
    String? sourceMimeType,
  }) async {
    if (cancellation?.isCancelled == true) {
      throw const ImageProcessingCancelled();
    }
    if (bytes.isEmpty) {
      return const ImagePolicyFailure(
        code: ToolResultErrorCode.unsupportedFormat,
        message: 'Image data is empty.',
      );
    }
    if (!ImagePolicy.isInputWithinLimit(bytes.length)) {
      return const ImagePolicyFailure(
        code: ToolResultErrorCode.tooLarge,
        message: 'Image exceeds the 20 MiB input limit.',
      );
    }
    final mimeType = sourceMimeType ?? ImagePolicy.sniffMimeType(bytes);
    if (mimeType == null) {
      return const ImagePolicyFailure(
        code: ToolResultErrorCode.unsupportedFormat,
        message:
            'Image format is unsupported or does not match valid magic bytes.',
      );
    }

    return _semaphore.withPermit(
      () => _runKillable(
        bytes,
        detail: detail,
        mimeType: mimeType,
        cancellation: cancellation,
      ),
      cancellation: cancellation,
    );
  }

  Future<ImagePolicyResult> _runKillable(
    Uint8List bytes, {
    required ToolImageDetail? detail,
    required String mimeType,
    ImageProcessingCancellation? cancellation,
  }) async {
    if (cancellation?.isCancelled == true) {
      throw const ImageProcessingCancelled();
    }
    final receivePort = ReceivePort();
    Isolate? isolate;
    Timer? timer;
    var cancelled = false;
    var spawnResolved = false;
    final completer = Completer<ImagePolicyResult>();
    void onCancel() {
      cancelled = true;
      // While spawn is pending there is no isolate handle yet and no listener
      // on the result completer; let the awaited spawn path kill and throw.
      if (!spawnResolved) return;
      isolate?.kill(priority: Isolate.immediate);
      timer?.cancel();
      if (!completer.isCompleted) {
        completer.completeError(const ImageProcessingCancelled());
      }
    }

    cancellation?.addListener(onCancel);
    try {
      final message = <Object>[
        receivePort.sendPort,
        TransferableTypedData.fromList([bytes]),
        detail?.index ?? -1,
        mimeType,
      ];
      final spawn = _spawn;
      final spawned = await (spawn != null
          ? spawn(_processImageInIsolate, message)
          : Isolate.spawn<List<Object>>(
              _processImageInIsolate,
              message,
              errorsAreFatal: true,
            ));
      isolate = spawned;
      spawnResolved = true;
      if (cancelled || cancellation?.isCancelled == true) {
        throw const ImageProcessingCancelled();
      } else {
        timer = Timer(_timeout, () {
          isolate?.kill(priority: Isolate.immediate);
          if (!completer.isCompleted) {
            completer.complete(
              const ImagePolicyFailure(
                code: ToolResultErrorCode.timedOut,
                message: 'Image processing timed out after 15 seconds.',
              ),
            );
          }
        });
        receivePort.listen((message) {
          if (!completer.isCompleted) {
            completer.complete(_resultFromMessage(message));
          }
        });
      }
      return await completer.future;
    } on ImageProcessingCancelled {
      rethrow;
    } catch (_) {
      if (cancelled || cancellation?.isCancelled == true) {
        throw const ImageProcessingCancelled();
      }
      return const ImagePolicyFailure(
        code: ToolResultErrorCode.processingFailed,
        message: 'Image processing failed.',
      );
    } finally {
      timer?.cancel();
      cancellation?.removeListener(onCancel);
      isolate?.kill(priority: Isolate.immediate);
      receivePort.close();
    }
  }

  ImagePolicyResult _resultFromMessage(Object? message) {
    if (message is! Map) {
      return const ImagePolicyFailure(
        code: ToolResultErrorCode.processingFailed,
        message: 'Image processing failed.',
      );
    }
    final map = Map<String, Object?>.from(message);
    if (map['ok'] != true) {
      final codeName = map['code']?.toString();
      return ImagePolicyFailure(
        code: ToolResultErrorCode.values.firstWhere(
          (value) => value.name == codeName,
          orElse: () => ToolResultErrorCode.processingFailed,
        ),
        message: map['message']?.toString() ?? 'Image processing failed.',
      );
    }
    final data = map['bytes'];
    if (data is! TransferableTypedData) {
      return const ImagePolicyFailure(
        code: ToolResultErrorCode.processingFailed,
        message: 'Image processing failed.',
      );
    }
    return ImagePolicySuccess(
      bytes: data.materialize().asUint8List(),
      mimeType: map['mimeType']! as String,
      width: map['width']! as int,
      height: map['height']! as int,
    );
  }
}

void _processImageInIsolate(List<Object> input) {
  final sendPort = input[0] as SendPort;
  try {
    final bytes = (input[1] as TransferableTypedData)
        .materialize()
        .asUint8List();
    final detailIndex = input[2] as int;
    final detail = detailIndex < 0 ? null : ToolImageDetail.values[detailIndex];
    final sourceMime = input[3] as String;
    final decoder = switch (sourceMime) {
      'image/png' => img.PngDecoder(),
      'image/jpeg' => img.JpegDecoder(),
      'image/webp' => img.WebPDecoder(),
      _ => null,
    };
    final info = decoder?.startDecode(bytes);
    if (decoder == null || info == null || info.numFrames != 1) {
      _sendFailure(
        sendPort,
        ToolResultErrorCode.unsupportedFormat,
        info != null && info.numFrames != 1
            ? 'Animated or multi-frame images are unsupported.'
            : 'Image data is corrupt or unsupported.',
      );
      return;
    }
    final width = info.width;
    final height = info.height;
    if (width <= 0 || height <= 0) {
      _sendFailure(
        sendPort,
        ToolResultErrorCode.unsupportedFormat,
        'Image dimensions are invalid.',
      );
      return;
    }
    if (!ImagePolicy.areDimensionsWithinLimits(width, height)) {
      _sendFailure(
        sendPort,
        ToolResultErrorCode.tooLarge,
        'Image dimensions exceed the safe processing limit.',
      );
      return;
    }
    final decoded = decoder.decodeFrame(0);
    if (decoded == null) {
      _sendFailure(
        sendPort,
        ToolResultErrorCode.processingFailed,
        'Image data could not be decoded.',
      );
      return;
    }

    final sourceBase64Length = ImagePolicy.base64LengthForBytes(bytes.length);
    if (detail == null) {
      _sendSuccess(sendPort, bytes, sourceMime, width, height);
      return;
    }
    if (detail == ToolImageDetail.original) {
      if (!ImagePolicy.isBase64WithinLimitForBytes(bytes.length)) {
        _sendFailure(
          sendPort,
          ToolResultErrorCode.tooLarge,
          'Original image exceeds the 4 MiB encoded payload limit.',
        );
        return;
      }
      _sendSuccess(sendPort, bytes, sourceMime, width, height);
      return;
    }

    final targetEdge = ImagePolicy.detailMaxEdge(detail);
    final longestEdge = width > height ? width : height;
    if (longestEdge <= targetEdge &&
        sourceBase64Length <= ImagePolicy.maxBase64Chars) {
      _sendSuccess(sendPort, bytes, sourceMime, width, height);
      return;
    }

    var normalized = decoded;
    if (longestEdge > targetEdge) {
      final scale = targetEdge / longestEdge;
      normalized = img.copyResize(
        decoded,
        width: (width * scale).round().clamp(1, targetEdge),
        height: (height * scale).round().clamp(1, targetEdge),
        interpolation: img.Interpolation.average,
      );
    }
    final hasTransparentPixel =
        normalized.hasAlpha &&
        normalized.any((pixel) => pixel.aNormalized < 1.0);
    final outputMime = hasTransparentPixel ? 'image/png' : 'image/jpeg';
    final outputBytes = hasTransparentPixel
        ? img.encodePng(normalized, level: ImagePolicy.pngCompression)
        : img.encodeJpg(normalized, quality: ImagePolicy.jpegQuality);
    if (!ImagePolicy.isBase64WithinLimitForBytes(outputBytes.length)) {
      _sendFailure(
        sendPort,
        ToolResultErrorCode.tooLarge,
        'Normalized image exceeds the 4 MiB encoded payload limit.',
      );
      return;
    }
    _sendSuccess(
      sendPort,
      outputBytes,
      outputMime,
      normalized.width,
      normalized.height,
    );
  } catch (_) {
    _sendFailure(
      sendPort,
      ToolResultErrorCode.processingFailed,
      'Image processing failed.',
    );
  }
}

void _sendSuccess(
  SendPort sendPort,
  Uint8List bytes,
  String mimeType,
  int width,
  int height,
) {
  sendPort.send({
    'ok': true,
    'bytes': TransferableTypedData.fromList([bytes]),
    'mimeType': mimeType,
    'width': width,
    'height': height,
  });
}

void _sendFailure(SendPort sendPort, ToolResultErrorCode code, String message) {
  sendPort.send({'ok': false, 'code': code.name, 'message': message});
}

final class _Waiter {
  _Waiter(this.cancellation);
  final ImageProcessingCancellation? cancellation;
  final completer = Completer<bool>();
  void Function()? cancelListener;
}

final class _AsyncSemaphore {
  _AsyncSemaphore(this._available);

  int _available;
  final List<_Waiter> _waiters = [];

  Future<T> withPermit<T>(
    Future<T> Function() operation, {
    ImageProcessingCancellation? cancellation,
  }) async {
    final acquired = await _acquire(cancellation);
    if (!acquired || cancellation?.isCancelled == true) {
      if (acquired) _release();
      throw const ImageProcessingCancelled();
    }
    try {
      return await operation();
    } finally {
      _release();
    }
  }

  Future<bool> _acquire(ImageProcessingCancellation? cancellation) {
    if (cancellation?.isCancelled == true) return Future.value(false);
    if (_available > 0) {
      _available--;
      return Future.value(true);
    }
    final waiter = _Waiter(cancellation);
    _waiters.add(waiter);
    if (cancellation != null) {
      void listener() {
        if (_waiters.remove(waiter) && !waiter.completer.isCompleted) {
          waiter.completer.complete(false);
        }
      }

      waiter.cancelListener = listener;
      cancellation.addListener(listener);
    }
    return waiter.completer.future;
  }

  void _release() {
    if (_waiters.isNotEmpty) {
      final waiter = _waiters.removeAt(0);
      final cancellation = waiter.cancellation;
      final listener = waiter.cancelListener;
      if (cancellation != null && listener != null) {
        cancellation.removeListener(listener);
      }
      if (!waiter.completer.isCompleted) {
        waiter.completer.complete(true);
      }
    } else {
      _available++;
    }
  }
}
