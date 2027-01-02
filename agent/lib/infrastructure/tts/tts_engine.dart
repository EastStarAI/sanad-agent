/// Read-aloud (TTS) engine boundary owned by `agent/lib/infrastructure/tts/`.
///
/// An engine turns text into 24 kHz mono 16-bit little-endian PCM. Nothing
/// here imports Flutter or plays audio through the speakers; the caller owns
/// the output.
library;

import 'dart:typed_data';

/// One Egyptian voice; the id is the helper protocol's voice number.
enum TtsVoice {
  male(0),
  female(1);

  const TtsVoice(this.id);

  final int id;
}

/// A typed read-aloud failure. [code] is stable and safe to branch on.
class TtsException implements Exception {
  const TtsException(
    this.code,
    this.message, {
    this.providerTemplate,
    this.httpStatus,
    this.providerCode,
  });

  final String code;
  final String message;

  /// Safe diagnostics of a provider refusal, for one log line: the provider
  /// template, the HTTP status, and the provider's error code only when it
  /// matched `^[a-z0-9_]{1,64}$`. Never provider text, spoken text or a key.
  final String? providerTemplate;
  final int? httpStatus;
  final String? providerCode;

  @override
  String toString() => 'TtsException($code): $message';
}

/// The small surface every read-aloud engine exposes.
abstract interface class TtsEngine {
  /// Voices this engine can speak with.
  List<TtsVoice> get voices;

  /// Speaks [text] and emits PCM chunks (16-bit LE mono at [kTtsSampleRate]).
  ///
  /// [id] identifies this utterance for [cancel]. Errors arrive on the stream
  /// as [TtsException] (a missing helper is `not_installed`), never thrown
  /// synchronously, so a missing install is a state the caller can show.
  Stream<Uint8List> speak(
    String text, {
    required String id,
    TtsVoice voice = TtsVoice.male,
    double speed = 1.0,
  });

  /// Stops the utterance named [id]; an unknown id is a no-op.
  Future<void> cancel(String id);

  /// Stops the engine and waits for every process it started to exit.
  Future<void> close();
}

/// Sample rate of every chunk [TtsEngine.speak] emits.
const int kTtsSampleRate = 24000;
