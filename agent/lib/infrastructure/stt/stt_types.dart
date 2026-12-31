/// Local dictation (STT) types shared by the daemon's dictation runtime.
///
/// Ownership: `agent/lib/infrastructure/stt/`. Nothing here may import Flutter;
/// the recognizer is an in-process native binding, never a sidecar.
library;

import 'package:sanad_stt_sherpa/sanad_stt_sherpa.dart' show sherpaEngineAvailable;

/// How a catalog model turns audio into text.
enum SttModelMode {
  /// Batch recognizer driven by a VAD: one final transcript per speech segment.
  batchVad,

  /// Native streaming recognizer: partial transcripts while the user speaks.
  streaming,
}

/// One downloadable artifact of a catalog model.
class SttModelFile {
  const SttModelFile({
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

/// A pinned, data-only model entry. Adding a model never requires new code.
/// Which in-process runtime decodes a catalog entry.
///
/// Both run inside the daemon (no sidecar, no CLI, no local HTTP): the sherpa
/// path copies ONNX weights into RAM and keeps one arena per thread, while the
/// whisper.cpp path mmaps ggml weights and peaks far lower — the difference
/// matters on low-resource machines.
enum SttEngineKind {
  /// sherpa-onnx: ONNX encoder/decoder pair plus the silero VAD.
  sherpa,

  /// whisper.cpp through dart:ffi: one ggml file, mmap'd.
  whisperCpp,
}

/// Which in-process engines **this build** can actually run.
///
/// The sherpa engine is a swappable package: lanes that cannot resolve
/// `sherpa_onnx` (it requires the Flutter SDK) link a stand-in instead, and the
/// resulting Agent is a complete build with less capability, not a broken one.
/// Model selection, the model rows, and readiness all ask this object, so no
/// other file tests the platform or the build mode.
///
/// Streaming partials are sherpa-only today: the whisper.cpp path has no online
/// recognizer. Its batch path can still segment live with its own Silero VAD
/// when the VAD asset and shim exports resolve, so a build without sherpa is a
/// complete batch-only build with optional live silence trimming.
class SttEngineAvailability {
  const SttEngineAvailability({bool? sherpa, bool? whisperCpp})
    : sherpa = sherpa ?? sherpaEngineAvailable,
      whisperCpp = whisperCpp ?? true;

  /// The engines this build was compiled with.
  const SttEngineAvailability.build()
    : sherpa = sherpaEngineAvailable,
      whisperCpp = true;

  final bool sherpa;
  final bool whisperCpp;

  /// True when a catalog entry's engine exists in this build.
  bool supports(SttEngineKind kind) => switch (kind) {
    SttEngineKind.sherpa => sherpa,
    SttEngineKind.whisperCpp => whisperCpp,
  };

  /// True when partial transcripts exist.
  ///
  /// This is exactly [sherpa]: a build without it publishes finals only, and
  /// the Client already renders that. Whisper.cpp can still flush finals live
  /// through its optional Silero VAD without publishing partials.
  bool get streaming => sherpa;

  @override
  String toString() =>
      'SttEngineAvailability(sherpa=$sherpa, whisperCpp=$whisperCpp)';
}

/// Closed set of row badges a catalog entry may carry.
///
/// A badge is a code, not a sentence: the Client localizes it. The set is
/// closed so a new entry cannot invent a label the UI has no word for.
enum SttModelBadge {
  /// No badge: the row is neither recommended nor a speed/accuracy variant.
  none,

  /// The entry the device should pick when the user has no preference.
  recommended,

  /// The smallest or quickest option in its family.
  faster,

  /// The largest or least quantized option in its family.
  moreAccurate,

  /// A model the daemon did not ship (a `stt.model_path` override).
  custom;

  /// Wire identity of the badge.
  String get code => switch (this) {
    SttModelBadge.none => '',
    SttModelBadge.recommended => 'recommended',
    SttModelBadge.faster => 'faster',
    SttModelBadge.moreAccurate => 'more_accurate',
    SttModelBadge.custom => 'custom',
  };
}

/// Where a model runs.
///
/// `local` is the only value the daemon produces today; `cloud` exists so a
/// catalog row and every Client surface are written against a field instead of
/// an assumption, and adding a hosted model stays a catalog change.
enum SttModelLocation { local, cloud }

class SttCatalogEntry {
  const SttCatalogEntry({
    required this.id,
    required this.name,
    required this.description,
    required this.mode,
    required this.files,
    this.badge = SttModelBadge.none,
    this.speedTier = 2,
    this.language = 'ar',
    this.isDefault = false,
    this.hosted = true,
    this.engine = SttEngineKind.sherpa,
    this.hidden = false,
    this.streamingModelType = 'zipformer2',
    this.location = SttModelLocation.local,
  }) : assert(speedTier >= 1 && speedTier <= 4, 'speed tier is 1..4');

  final String id;

  /// The model's real name — a proper noun, identical in every locale.
  ///
  /// It is an identity, not copy: the daemon never translates it and the Client
  /// renders it verbatim.
  final String name;

  /// One-line description per locale, English being the fallback.
  ///
  /// This is the single exception to "the daemon ships no user-facing copy":
  /// a description belongs to the model, so it travels with the model instead
  /// of being a Client string that goes stale when the catalog grows. Every
  /// other word on the surface — badges, titles, column names — stays a code
  /// the Client localizes.
  final Map<String, String> description;

  /// The badge the row carries, if any.
  final SttModelBadge badge;

  /// Relative decoding speed, 1 (slowest) to 4 (fastest) within the catalog.
  ///
  /// It is a ranking, not a measurement in seconds: the Client draws it as
  /// bars, and a new entry only has to say where it sits.
  final int speedTier;

  /// Where the model runs. Always [SttModelLocation.local] today.
  final SttModelLocation location;

  final SttModelMode mode;
  final List<SttModelFile> files;
  final String language;
  final bool isDefault;

  /// False while the artifacts have no pinned public URL yet; such an entry is
  /// usable only through the `stt.model_path` override.
  final bool hosted;

  /// Which in-process runtime decodes this entry.
  ///
  /// The daemon keeps both behind one [SttEngine] contract, so switching an
  /// entry between engines is a catalog change, never a transport or UI one.
  final SttEngineKind engine;

  /// sherpa's `modelType` for a streaming entry.
  ///
  /// It is part of the model, not of our code: exports from 2023-06-26 onward
  /// are `zipformer2` and carry different metadata keys, and asking sherpa to
  /// parse them as `zipformer` fails with "'attention_dims' does not exist in
  /// the metadata" — the exact error that made G5 fall back to a weak model.
  final String streamingModelType;

  /// Hidden entries stay usable through `stt.model_id` but never appear in the
  /// model sheet, so the user only sees the models we actually recommend.
  final bool hidden;

  int get totalBytes => files.fold(0, (sum, file) => sum + file.sizeBytes);
}

/// Stage of one model install, reported on `stt_status.install.phase`.
///
/// Bytes stop moving between the transfer and the activation, so a bar that only
/// knows bytes reads as stuck while a resumed prefix is re-hashed or the verified
/// file is renamed. The phase is the factual answer to "what is it doing".
enum SttInstallPhase {
  /// Transferring the artifact (with `Range` resume when a partial exists).
  downloading,

  /// Re-reading a resumed prefix and comparing the pinned size and digest.
  verifying,

  /// Activating the verified file with the atomic rename.
  activating,
}

/// Why dictation is or is not usable on this device.
class SttReadiness {
  const SttReadiness.ready()
    : isSupported = true,
      isReady = true,
      reason = null;

  /// [isSupported] answers "may this device dictate at all?" (platform, config,
  /// settings). [isReady] answers "can it start right now?". They differ while
  /// the native runtime is still being downloaded or built: the mic must stay
  /// visible so the user sees progress instead of losing the button.
  const SttReadiness.unavailable(this.reason, {this.isSupported = false})
    : isReady = false;

  final bool isSupported;
  final bool isReady;
  final String? reason;
}

/// Typed dictation failures. Codes are stable; messages never contain audio or
/// transcript text.
class SttException implements Exception {
  const SttException(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => 'SttException($code): $message';
}

/// Events published by an engine session.
sealed class SttEvent {
  const SttEvent();
}

/// Recognizer is loaded and able to accept audio.
class SttReadyEvent extends SttEvent {
  const SttReadyEvent({required this.loadMs, required this.modelId});
  final int loadMs;
  final String modelId;
}

/// Mutable transcript of the still-open segment. Batch engines never emit this.
class SttPartialEvent extends SttEvent {
  const SttPartialEvent({required this.seq, required this.text});
  final int seq;
  final String text;
}

/// Terminal transcript of one segment. Published once per [seq].
class SttFinalEvent extends SttEvent {
  const SttFinalEvent({
    required this.seq,
    required this.text,
    required this.audioMs,
    required this.decodeMs,
  });

  final int seq;
  final String text;
  final int audioMs;
  final int decodeMs;
}

/// The session drained to completion; no further transcript events follow.
class SttDoneEvent extends SttEvent {
  const SttDoneEvent({required this.droppedChunks});
  final int droppedChunks;
}

/// Typed failure; a terminal failure also closes the session at its source.
class SttErrorEvent extends SttEvent {
  const SttErrorEvent(this.error, {this.terminal = false});
  final SttException error;
  final bool terminal;
}
