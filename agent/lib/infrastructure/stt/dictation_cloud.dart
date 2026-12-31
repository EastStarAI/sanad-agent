/// Common part of cloud dictation sources: one source description, one set of
/// typed sanitized failures, and the lifecycle every cloud recognizer shares.
///
/// A batch source (746h, multipart `POST /v1/audio/transcriptions`) and a
/// streaming source (746i, its own socket wire) both sit behind the existing
/// [SttEngine] seam and both reuse this file, so failure causes, log hygiene,
/// and session lifecycle stay identical beside each other.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:logging/logging.dart';

import '../../core/provider_runtime/provider_abilities.dart';
import 'stt_engine.dart';
import 'stt_model_store.dart';
import 'stt_types.dart';

/// How a cloud source carries audio to the provider.
enum CloudDictationMode {
  /// One request per closed segment.
  batch('batch'),

  /// One open stream for the whole take.
  streaming('streaming');

  const CloudDictationMode(this.wireName);

  /// Wire token of the mode (`batch`, `streaming`).
  final String wireName;

  static CloudDictationMode? tryParse(String raw) {
    final trimmed = raw.trim();
    for (final mode in CloudDictationMode.values) {
      if (mode.wireName == trimmed) return mode;
    }
    return null;
  }
}

/// Cancellation handle for the recognizer one take is still acquiring.
///
/// The press creates one handle and lends it to the acquisition; a cancel
/// (×) or a vanished channel cancels it, and the armed abort runs at once —
/// an in-flight connection is torn down instead of being waited out, and a
/// socket that wins the race is closed by the engine's own cancel. Arming
/// after the cancel invokes the abort immediately, so an engine created
/// late for an abandoned take still aborts. One handle serves every cloud
/// engine; it knows no vendor by name.
class DictationTakeCancel {
  bool _cancelled = false;
  void Function()? _abort;

  /// True once the take was cancelled.
  bool get isCancelled => _cancelled;

  /// Arms [abort] for the take being acquired; runs it at once when the take
  /// was already cancelled.
  void arm(void Function() abort) {
    if (_cancelled) {
      abort();
      return;
    }
    _abort = abort;
  }

  /// Cancels the take; the armed abort runs exactly once.
  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    final abort = _abort;
    _abort = null;
    abort?.call();
  }
}

/// Where one cloud dictation source sends audio, and in which language.
///
/// It names a provider connection (instance id, template id, display name) and
/// never holds a credential: the key is read from the secret store at request
/// time and never copied here, logged, or projected.
class CloudTranscriptionSource {
  const CloudTranscriptionSource({
    required this.providerId,
    required this.templateId,
    required this.providerName,
    required this.mode,
    required this.language,
  });

  /// Provider instance id (UUID) that owns the credential.
  final String providerId;

  /// The connection's template id (for example `groq`); chooses the bound wire.
  final String templateId;

  /// Display name of the connection, shown before the press.
  final String providerName;

  /// How audio reaches the provider.
  final CloudDictationMode mode;

  /// Explicit language of the take (`ar`, `en`, or a region form).
  final String language;

  /// Every cloud source runs at the cloud place.
  ProviderPlace get place => ProviderPlace.cloud;

  CloudTranscriptionSource copyWith({
    String? templateId,
    String? providerName,
  }) => CloudTranscriptionSource(
    providerId: providerId,
    templateId: templateId ?? this.templateId,
    providerName: providerName ?? this.providerName,
    mode: mode,
    language: language,
  );
}

/// The [SttModelFiles] a cloud recognizer is started with: no local files, only
/// the cloud model identity and language.
SttModelFiles cloudModelFiles({
  required String modelId,
  required String language,
}) => SttModelFiles(
  modelId: modelId,
  encoder: '',
  decoder: '',
  tokens: '',
  vad: '',
  language: language,
);

/// Typed, sanitized failures of a cloud dictation source.
///
/// Messages state the cause in one short sentence: never a response body, a
/// credential, audio, or transcript text.
class CloudDictationFailure {
  const CloudDictationFailure._();

  /// No credential is stored for the chosen provider connection.
  static SttException missingKey() => const SttException(
    'missing_key',
    'no API key is stored for this provider',
  );

  /// The provider refused the credential (`401`/`403`).
  static SttException authRefused() =>
      const SttException('auth_refused', 'the provider refused the API key');

  /// A rate or quota limit was reached (`429`).
  static SttException quotaExceeded() =>
      const SttException('quota_exceeded', 'the provider limit was reached');

  /// The segment exceeds the provider's accepted size (`413` or a local cap).
  static SttException audioTooLarge() => const SttException(
    'audio_too_large',
    'the audio is larger than the provider accepts',
  );

  /// The request did not answer in time.
  static SttException timeout() =>
      const SttException('timeout', 'the provider did not answer in time');

  /// The provider could not be reached at all.
  static SttException offline() =>
      const SttException('offline', 'the provider could not be reached');

  /// The provider answered with a server error.
  static SttException providerUnavailable() => const SttException(
    'provider_unavailable',
    'the provider is unavailable right now',
  );

  /// The provider refused the request for a non-auth, non-quota reason.
  static SttException requestRefused(int status) => SttException(
    'request_refused',
    'the provider refused the request (HTTP $status)',
  );

  /// The answer was not the shape the wire promises.
  static SttException unreadableResponse() => const SttException(
    'unreadable_response',
    'the provider response could not be read',
  );

  /// The chosen provider connection no longer exists.
  static SttException sourceNotFound() => const SttException(
    'source_not_found',
    'the chosen provider connection no longer exists',
  );

  /// No bound wire of this build serves the chosen provider in [mode].
  static SttException unsupportedSource(
    CloudDictationMode mode,
  ) => SttException(
    'unsupported_source',
    'this provider does not offer ${mode.wireName} transcription in this build',
  );

  /// The saved transcription source cannot be used until it is chosen again.
  static SttException sourceInvalid() => const SttException(
    'source_invalid',
    'the saved transcription source is invalid; choose a source again',
  );

  /// The saved transcription source file could not be read; nothing runs
  /// until the user chooses a source again.
  static SttException sourceUnreadable() => const SttException(
    'source_unreadable',
    'the saved transcription source could not be read; choose a source again',
  );

  /// The provider answer exceeded the transport's accepted byte bound.
  static SttException responseTooLarge() => const SttException(
    'response_too_large',
    'the provider response was larger than accepted',
  );

  /// Maps one HTTP status to its typed failure.
  static SttException fromHttpStatus(int status) => switch (status) {
    401 || 403 => authRefused(),
    413 => audioTooLarge(),
    429 => quotaExceeded(),
    >= 500 => providerUnavailable(),
    _ => requestRefused(status),
  };

  /// Maps a transport exception to its typed failure.
  static SttException fromTransportError(Object error) {
    if (error is SttException) return error;
    if (error is TimeoutException) return timeout();
    return offline();
  }
}

/// Shared lifecycle of a cloud dictation recognizer behind [SttEngine].
///
/// The base owns the event stream, the replayable ready, cancellation,
/// teardown, and the log rule: only counts and codes are logged — never audio
/// bytes, transcript text, or a credential. A subclass owns one wire and its
/// requests; a failure is published once as [SttErrorEvent] and nothing else is
/// sent afterwards. There is no fallback to another source here or above.
abstract class CloudTranscriptionEngine implements SttEngine {
  CloudTranscriptionEngine({required this.modelId, required this.language});

  /// Wire identity of the cloud model (`cloud:<template>:<model>`).
  final String modelId;

  /// Explicit language of the take.
  final String language;

  final StreamController<SttEvent> _events =
      StreamController<SttEvent>.broadcast();
  final Logger _logger = Logger('CloudDictation');

  SttReadyEvent? _ready;
  bool _started = false;
  bool _cancelled = false;
  bool _disposed = false;
  bool _failed = false;
  int _seq = 0;
  int _take = 0;
  Completer<void>? _finished;

  /// A cloud recognizer is never parked warm: each take starts it fresh and
  /// the service disposes it instead of retiring it.
  @override
  bool get warmReusable => false;

  /// Nothing to invalidate: this engine is never warm-reused.
  @override
  void invalidateWarmReuse() {}

  /// The present take number; cancel and reset start a new take so a late
  /// answer from an abandoned take can never reach the next one.
  int get take => _take;

  /// Longest wait for an already-running drain to settle.
  Duration get finishTimeout => const Duration(seconds: 120);

  @override
  Stream<SttEvent> get events => _events.stream;

  @override
  SttReadyEvent? get ready => _ready;

  /// True once a failure was published; the take is over and nothing is sent.
  bool get failed => _failed;

  /// True after cancel or dispose.
  bool get cancelled => _cancelled || _disposed;

  @override
  Future<void> start(
    SttModelFiles files, {
    required String modelId,
    int threads = 2,
    bool useGpu = true,
    String? sherpaNativeDir,
  }) async {
    if (_started || _disposed) return;
    _started = true;
    await open();
    final ready = SttReadyEvent(loadMs: 0, modelId: modelId);
    _ready = ready;
    emit(ready);
  }

  /// Prepares one session. No request may leave from here: audio only goes out
  /// after the press, and the press is the first frame.
  Future<void> open() async {}

  @override
  void acceptAudio(Uint8List pcm16) {
    if (!_started || cancelled || _failed || pcm16.isEmpty) return;
    onAudio(pcm16);
  }

  /// Consumes one chunk of 16 kHz mono PCM16 little-endian audio.
  void onAudio(Uint8List pcm16);

  @override
  Future<void> finish() async {
    if (_disposed) return;
    final pending = _finished;
    if (pending != null && !pending.isCompleted) {
      await pending.future.timeout(finishTimeout, onTimeout: () {});
      return;
    }
    final done = Completer<void>();
    _finished = done;
    unawaited(_runDrain(done));
    await done.future.timeout(finishTimeout, onTimeout: () {});
  }

  Future<void> _runDrain(Completer<void> done) async {
    try {
      await drain();
    } on SttException catch (error) {
      fail(error);
    } on Object {
      fail(const SttException('internal', 'the cloud transcriber failed'));
    }
    if (!_failed && !cancelled) {
      emit(SttDoneEvent(droppedChunks: 0));
    }
    if (!done.isCompleted) done.complete();
    if (identical(_finished, done)) _finished = null;
  }

  /// Closes the take, sends what is left, and waits for its answers.
  Future<void> drain();

  @override
  Future<void> reset() async {
    _take++;
    _cancelled = false;
    _failed = false;
    _finished = null;
    onReset();
  }

  /// Clears per-take state for the next take.
  void onReset() {}

  @override
  Future<void> cancel() async {
    _cancelled = true;
    _take++;
    final finished = _finished;
    if (finished != null && !finished.isCompleted) finished.complete();
    onCancel();
  }

  /// Abandons in-flight wire work at once (an upload is aborted); nothing else
  /// is emitted.
  void onCancel() {}

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _cancelled = true;
    final finished = _finished;
    if (finished != null && !finished.isCompleted) finished.complete();
    onCancel();
    if (!_events.isClosed) await _events.close();
  }

  /// Publishes one transcript segment. Its text never reaches a log.
  void emitFinal({
    required String text,
    required int audioMs,
    required int decodeMs,
  }) {
    if (cancelled || _failed) return;
    _seq++;
    emit(
      SttFinalEvent(
        seq: _seq,
        text: text.trim(),
        audioMs: audioMs,
        decodeMs: decodeMs,
      ),
    );
  }

  /// Publishes a typed failure; the take is unusable afterwards.
  ///
  /// Terminal: a cloud error ends the take, so the session closes at once
  /// instead of waiting for a stop that may never come.
  void fail(SttException error) {
    if (_failed || cancelled || _events.isClosed) return;
    _failed = true;
    emit(SttErrorEvent(error, terminal: true));
  }

  /// Logs a metadata line: counts, durations and codes only, never audio,
  /// transcript text, or a credential.
  void logCounts(String message) => _logger.info(message);

  void emit(SttEvent event) {
    if (!_events.isClosed) _events.add(event);
  }
}

/// A cloud source that cannot start on this build or whose connection is gone:
/// the typed cause is published when the take ends, and nothing is sent
/// anywhere — never a fallback to the internal model or another provider.
class UnavailableCloudEngine extends CloudTranscriptionEngine {
  UnavailableCloudEngine({
    required this.failure,
    required super.modelId,
    required super.language,
  });

  final SttException failure;

  @override
  void onAudio(Uint8List pcm16) {}

  @override
  Future<void> drain() async => fail(failure);
}
