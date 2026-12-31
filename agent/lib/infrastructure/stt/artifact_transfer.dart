/// Resumable, digest-checked transfer of one pinned artifact, and the free-space
/// guard every install runs before its first byte.
///
/// Shared by the dictation model store and the Egyptian voice package store:
/// one retry loop, one `Range` resume, one hash-while-writing pipeline. Bytes
/// land in the caller's `.partial` file and only the caller activates them (a
/// rename for a dictation model, an unpack for the voice package).
library;

import 'dart:async';
import 'dart:io';

import 'package:logging/logging.dart';

import 'stt_digest.dart';
import 'stt_download_pipeline.dart';
import 'stt_free_space.dart';
import 'stt_types.dart';

/// One pinned artifact: the name its errors carry, its address, and the exact
/// byte length and SHA-256 the transfer must end at.
class ArtifactPin {
  const ArtifactPin({
    required this.name,
    required this.url,
    required this.sizeBytes,
    required this.sha256,
  });

  final String name;
  final String url;
  final int sizeBytes;
  final String sha256;
}

/// Outcome of one artifact transfer.
class ArtifactTransferResult {
  const ArtifactTransferResult({required this.bytesOnDisk, required this.digest});

  /// Bytes the artifact occupies once the transfer returned.
  final int bytesOnDisk;

  /// SHA-256 of the whole artifact, including a resumed prefix.
  final String? digest;
}

/// A server refusal that must not consume the retry budget.
class ArtifactDownloadRejected implements Exception {
  const ArtifactDownloadRejected(this.error);

  final SttException error;
}

/// Progress callback: id, bytes received, total bytes.
typedef ArtifactProgressCallback = void Function(
  String id,
  int received,
  int total,
);

/// Decides one redirect hop: returns the URI to request next, or null to refuse
/// the hop. Absent, the transfer follows redirects automatically, as dictation
/// always has.
typedef ArtifactRedirectPolicy = Uri? Function(Uri from, Uri to);

/// Transfer, digest and free-space seams of one install owner.
class ArtifactTransfer {
  ArtifactTransfer({
    required this.httpClient,
    this.freeSpaceProbe = defaultSttFreeSpace,
    this.createPipeline = IsolateWritePipeline.open,
    this.createDigest = createSttDigest,
    Logger? logger,
  }) : logger = logger ?? Logger('ArtifactTransfer');

  final HttpClient Function() httpClient;

  /// Free space of the volume an install writes to.
  ///
  /// Injected because it is the one fact `dart:io` cannot answer: a test proves
  /// the refusal deterministically instead of depending on how full the machine
  /// running it happens to be.
  final SttFreeSpaceProbe freeSpaceProbe;

  /// How one artifact's bytes reach the disk.
  final SttWritePipelineFactory createPipeline;

  /// How the artifact's SHA-256 is computed.
  final SttDigestFactory createDigest;

  final Logger logger;

  /// How many times one artifact may be requested again after a transient
  /// failure. Three retries cover a dropped connection on a 4.5-minute download
  /// without turning a dead host into a busy loop.
  static const int maxAttempts = 4;

  /// Backoff before retry `n`; it grows linearly, so the whole retry budget for
  /// one artifact stays inside ten seconds.
  static const Duration retryBackoff = Duration(seconds: 1);

  /// Redirect hops a hand-followed chain may take before it is refused.
  static const int maxRedirects = 5;

  /// Refuses an install the volume cannot hold, before a byte is written.
  ///
  /// A download that starts and then stalls on a full disk is the worst of both
  /// outcomes: the user waits minutes to learn what one probe knew immediately,
  /// and the daemon has already queued writes it cannot complete.
  Future<void> guardFreeSpace(
    String root,
    int neededBytes, {
    required String id,
  }) async {
    final free = await freeSpaceProbe(root);
    if (free == null) return;
    final required = neededBytes + kSttInstallFreeSpaceMarginBytes;
    if (free >= required) return;
    logger.warning(
      'install refused: storage_full id=$id need=$required free=$free',
    );
    throw SttException(
      'storage_full',
      'not enough free disk space to install "$id": '
          '$neededBytes bytes plus a '
          '${kSttInstallFreeSpaceMarginBytes ~/ (1024 * 1024)} MB margin is '
          'required, $free bytes are available',
    );
  }

  /// Bytes of [partial] that may be resumed from.
  ///
  /// A zero-length, oversized, or already-complete partial is not resumable and
  /// is replaced by the next attempt.
  int resumableBytes(File partial, int sizeBytes) {
    final resumable = resumableLength(partial, sizeBytes);
    if (resumable > 0) return resumable;
    if (!partial.existsSync()) return 0;
    try {
      partial.deleteSync();
    } on FileSystemException {
      // A partial that cannot be removed is overwritten from zero anyway.
    }
    return 0;
  }

  /// Resumable prefix of [partial], without touching the file.
  int resumableLength(File partial, int sizeBytes) {
    if (!partial.existsSync()) return 0;
    final length = partial.lengthSync();
    return length > 0 && length < sizeBytes ? length : 0;
  }

  /// Downloads [pin] into [partial] until the whole artifact is on disk with
  /// the pinned digest, or throws.
  ///
  /// `cancelled` keeps the partial, `checksum_mismatch` deletes it (bytes that
  /// cannot resume into a valid file are the one failure that discards them),
  /// `download_failed` ends the bounded retry budget, and `storage_full` comes
  /// from a refused write. The verified file is left at [partial] for the
  /// caller to activate.
  Future<void> download(
    ArtifactPin pin,
    File partial, {
    required String id,
    ArtifactProgressCallback? onProgress,
    void Function(SttInstallPhase phase)? onPhase,
    bool Function()? isCancelled,
    ArtifactRedirectPolicy? redirects,
    int offsetBase = 0,
    int? grandTotal,
  }) async {
    final total = grandTotal ?? pin.sizeBytes;
    var resumeFrom = resumableBytes(partial, pin.sizeBytes);
    if (resumeFrom > 0) {
      logger.info(
        'download resuming: id=$id file=${pin.name} bytes=$resumeFrom',
      );
    }
    ArtifactTransferResult? transferred;
    SttException? failure;
    for (var attempt = 1; attempt <= maxAttempts; attempt++) {
      if (isCancelled?.call() ?? false) {
        throw const SttException('cancelled', 'download cancelled');
      }
      try {
        transferred = await _transfer(
          pin,
          partial,
          resumeFrom: resumeFrom,
          id: id,
          onProgress: onProgress,
          onPhase: onPhase,
          isCancelled: isCancelled,
          redirects: redirects,
          offsetBase: offsetBase,
          grandTotal: total,
        );
        if (transferred.bytesOnDisk == pin.sizeBytes) break;
        // A body that ends early is a truncation, not a wrong file: the bytes it
        // did deliver are resumable, so they stay and the next attempt continues
        // from them.
        resumeFrom = transferred.bytesOnDisk;
        failure = SttException(
          'download_failed',
          '${pin.name}: short body '
              '(${transferred.bytesOnDisk} of ${pin.sizeBytes})',
        );
        transferred = null;
      } on ArtifactDownloadRejected catch (rejected) {
        // A refusal the server will repeat verbatim (404, 403, a range it cannot
        // satisfy) is not worth a retry budget.
        throw rejected.error;
      } on SttException catch (error) {
        if (!_isRetryable(error)) rethrow;
        failure = error;
        transferred = null;
        resumeFrom = resumableBytes(partial, pin.sizeBytes);
      }
      if (attempt == maxAttempts) break;
      logger.info(
        'download retry: id=$id file=${pin.name} '
        'attempt=${attempt + 1} bytes=$resumeFrom',
      );
      await Future<void>.delayed(retryBackoff * attempt);
    }
    final result = transferred;
    if (result == null) {
      throw failure ?? const SttException('download_failed', 'download failed');
    }
    // A cancel that arrives with the last chunk still counts: the bytes stay
    // for the next run and the artifact is not activated.
    if (isCancelled?.call() ?? false) {
      throw const SttException('cancelled', 'download cancelled');
    }
    onPhase?.call(SttInstallPhase.verifying);
    final digest = result.digest;
    if (digest == null || digest != pin.sha256) {
      await deleteQuietly(partial);
      throw SttException('checksum_mismatch', '${pin.name} checksum mismatch');
    }
  }

  /// One artifact transfer, resuming at [resumeFrom] when the server allows it.
  ///
  /// The digest is computed while the bytes are written, so no separate
  /// verification pass over the artifact is needed; a resumed prefix is re-read
  /// into the same hasher first, which is what keeps the final comparison
  /// meaningful.
  Future<ArtifactTransferResult> _transfer(
    ArtifactPin pin,
    File partial, {
    required int resumeFrom,
    required String id,
    ArtifactProgressCallback? onProgress,
    void Function(SttInstallPhase phase)? onPhase,
    bool Function()? isCancelled,
    ArtifactRedirectPolicy? redirects,
    required int offsetBase,
    required int grandTotal,
  }) async {
    final client = httpClient();
    SttWritePipeline? pipeline;
    SttDigest? hashInput;
    try {
      final response = await _open(
        client,
        Uri.parse(pin.url),
        pin: pin,
        resumeFrom: resumeFrom,
        redirects: redirects,
      );
      var start = resumeFrom;
      if (response.statusCode == HttpStatus.partialContent) {
        // The requested range is what the body carries.
      } else if (response.statusCode == HttpStatus.ok) {
        // The server ignored `Range`, or there was nothing to resume: the body
        // is the whole artifact and the partial is rewritten from zero.
        start = 0;
      } else {
        final error = SttException(
          'download_failed',
          'HTTP ${response.statusCode} for ${pin.name}',
        );
        final transient =
            response.statusCode >= 500 ||
            response.statusCode == HttpStatus.requestTimeout ||
            response.statusCode == HttpStatus.tooManyRequests;
        if (!transient) throw ArtifactDownloadRejected(error);
        throw error;
      }
      pipeline = await createPipeline(
        partial,
        start > 0 ? FileMode.append : FileMode.write,
      );
      hashInput = createDigest();
      if (start > 0) {
        // Report the resumed truth before the re-read, so a client that joins
        // here sees the real percentage instead of zero for a whole second.
        onPhase?.call(SttInstallPhase.verifying);
        onProgress?.call(id, offsetBase + start, grandTotal);
        await for (final chunk in partial.openRead(0, start)) {
          if (isCancelled?.call() ?? false) {
            throw const SttException('cancelled', 'download cancelled');
          }
          hashInput.add(chunk);
        }
        onPhase?.call(SttInstallPhase.downloading);
      }
      var onDisk = start;
      await for (final chunk in response) {
        if (isCancelled?.call() ?? false) {
          throw const SttException('cancelled', 'download cancelled');
        }
        // Backpressure, at the pipeline rather than at the chunk: the write
        // happens in another isolate, so this returns as soon as the byte
        // window has room and the socket keeps streaming while the disk
        // drains. The window (`kSttWriteWindowBytes`) is what bounds the
        // heap — the reason PR391 replaced an `IOSink.add` with an awaited
        // write in the first place, and the bound this seam keeps.
        await pipeline.add(chunk);
        onDisk += chunk.length;
        hashInput.add(chunk);
        onProgress?.call(id, offsetBase + onDisk, grandTotal);
      }
      await pipeline.drain();
      await pipeline.close();
      pipeline = null;
      return ArtifactTransferResult(
        bytesOnDisk: onDisk,
        digest: hashInput.finish(),
      );
    } on ArtifactDownloadRejected {
      rethrow;
    } on SttException {
      rethrow;
    } on SttWriteFailure catch (failure) {
      // The writer isolate reported a refused write: map it to the same typed
      // codes an in-process failure always produced.
      throw mapArtifactWriteFailure(
        failure.toFileSystemException(path: partial.path),
        pin.name,
      );
    } on FileSystemException catch (error) {
      throw mapArtifactWriteFailure(error, pin.name);
    } on Object catch (error) {
      // A dropped connection, a DNS failure, a timeout: transient by nature, so
      // the bytes already on disk stay and the next attempt resumes from them.
      throw SttException('download_failed', '${pin.name}: $error');
    } finally {
      // A cancel, a refused write, or a dropped connection never reaches
      // `finish()`, and the digest holds native memory that no Dart finalizer
      // releases: closing it here is what keeps a failed attempt from leaking a
      // context and a staging buffer per retry. It is a no-op after a finish.
      hashInput?.close();
      try {
        await pipeline?.close();
      } on Object {
        // The transfer's own failure is the one worth reporting; a close that
        // also failed changes nothing about it.
      }
      client.close(force: true);
    }
  }

  /// Opens [uri] for [pin], keeping the `Range` header on every hop.
  ///
  /// Without [redirects] the client follows redirects itself, as dictation
  /// always has. With it each hop is decided by the policy before the next
  /// request is made, and a refused hop or an exhausted hop budget is a
  /// `download_failed`.
  Future<HttpClientResponse> _open(
    HttpClient client,
    Uri uri, {
    required ArtifactPin pin,
    required int resumeFrom,
    ArtifactRedirectPolicy? redirects,
  }) async {
    var current = uri;
    for (var hops = 0; ; hops++) {
      final request = await client.getUrl(current);
      request.followRedirects = redirects == null;
      if (resumeFrom > 0) {
        request.headers.set(HttpHeaders.rangeHeader, 'bytes=$resumeFrom-');
      }
      final response = await request.close();
      final moved =
          response.statusCode >= 300 && response.statusCode < 400;
      if (redirects == null || !moved) return response;
      await response.drain<void>();
      final location = response.headers.value(HttpHeaders.locationHeader);
      final target = location == null ? null : Uri.tryParse(location);
      final next = target == null || hops >= maxRedirects
          ? null
          : redirects(current, current.resolveUri(target));
      if (next == null) {
        throw ArtifactDownloadRejected(
          SttException(
            'download_failed',
            'refused redirect for ${pin.name}',
          ),
        );
      }
      current = next;
    }
  }

  static bool _isRetryable(SttException error) => switch (error.code) {
    'cancelled' || 'checksum_mismatch' || 'storage_full' || 'not_hosted' =>
      false,
    _ => true,
  };
}

/// Maps a write failure onto the daemon's typed codes.
///
/// A full volume is `storage_full` — the daemon's existing typed local failure
/// — not a generic download error, because the remedy is different and the
/// retry budget must not be spent on it. Exposed so the mapping can be tested
/// without filling a disk, and so the same mapping can be asserted against a
/// failure that crossed the writer isolate.
SttException mapArtifactWriteFailure(FileSystemException error, String name) {
  final code = error.osError?.errorCode;
  final message = (error.osError?.message ?? error.message).toString();
  final full =
      code == 28 || // ENOSPC on macOS and Linux
      code == 112 || // ERROR_DISK_FULL on Windows
      message.toLowerCase().contains('no space left') ||
      message.toLowerCase().contains('not enough space');
  if (full) {
    return SttException('storage_full', '$name: not enough free disk space');
  }
  return SttException('download_failed', '$name: ${error.message}');
}

/// Deletes [file] when it exists, swallowing a filesystem refusal.
Future<void> deleteQuietly(File file) async {
  try {
    if (file.existsSync()) await file.delete();
  } on FileSystemException {
    // Best effort: a stale partial is retried on the next install.
  }
}
