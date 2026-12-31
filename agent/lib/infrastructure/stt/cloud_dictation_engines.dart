/// Builds and starts the recognizer for one stored cloud source (746h/746i).
///
/// This is the one owner of the engine choice for a cloud take: the bound
/// wire decides the recognizer, the provider directory decides the
/// credential, and a missing connection, an unbound wire or a missing key is
/// the typed unavailable engine — never a fallback to another source. The
/// Deepgram streaming wire opens its socket here, on the press, and only
/// here; nothing connects before it.
library;

import 'dart:async';

import 'cloud_batch_transport.dart';
import 'cloud_provider_directory.dart';
import 'cloud_transcription_bindings.dart';
import 'deepgram_stt_engine.dart';
import 'dictation_cloud.dart';
import 'groq_transcription.dart';
import 'stt_engine.dart';
import 'stt_types.dart';

/// Starts the recognizer one stored cloud [source] runs on this press.
///
/// Throws the typed cloud cause when the wire cannot open (a refused
/// Deepgram credential, an unreachable endpoint); the caller publishes it
/// and the stored choice stays exactly as it was.
Future<SttEngine> acquireCloudEngine({
  required CloudTranscriptionSource source,
  required CloudProviderDirectory? directory,
  required CloudBatchTransport Function() transport,
  DeepgramConnect? deepgramConnect,
  DictationTakeCancel? takeCancel,
}) async {
  final instance = directory?.find(source.providerId);
  if (directory == null || instance == null) {
    return _startUnavailable(
      CloudDictationFailure.sourceNotFound(),
      source,
      takeCancel,
    );
  }
  final effective = source.copyWith(
    templateId: instance.templateId,
    providerName: instance.displayName,
  );
  final binding = boundCloudTranscriptionFor(
    templateId: instance.templateId,
    mode: source.mode,
  );
  if (binding == null) {
    return _startUnavailable(
      CloudDictationFailure.unsupportedSource(source.mode),
      effective,
      takeCancel,
    );
  }
  if (binding == kGroqBatchTranscription) {
    return _startCloud(
      GroqBatchRecognizer(
        source: effective,
        directory: directory,
        transport: transport(),
        binding: binding,
      ),
      takeCancel,
    );
  }
  if (binding == kDeepgramStreamingTranscription) {
    // The key comes only from the directory's secret owner, read at press
    // time; without one nothing connects and the cause is typed.
    final apiKey = directory.apiKey(source.providerId);
    if (apiKey == null) {
      return _startUnavailable(
        CloudDictationFailure.missingKey(),
        effective,
        takeCancel,
      );
    }
    final engine = DeepgramSttEngine(
      credential: apiKey,
      model: binding.model,
      language: source.language,
      connect: deepgramConnect ?? DeepgramSttEngine.openSocket,
    );
    final modelId = cloudModelId(effective, binding: binding);
    // A cancel while the socket is still opening aborts the transport at
    // once; a socket that wins the race is closed by the engine's cancel.
    takeCancel?.arm(() => unawaited(engine.cancel()));
    try {
      await engine.start(
        cloudModelFiles(modelId: modelId, language: source.language),
        modelId: modelId,
      );
    } on SttException catch (error) {
      await engine.dispose();
      if (takeCancel?.isCancelled ?? false) {
        throw const SttException('cancelled', 'Dictation cancelled');
      }
      // The streaming engine's connect causes map onto the shared cloud
      // vocabulary; a cancel stays a cancel.
      throw switch (error.code) {
        'authentication_failed' => CloudDictationFailure.authRefused(),
        'cancelled' => error,
        _ => CloudDictationFailure.offline(),
      };
    }
    return engine;
  }
  return _startUnavailable(
    CloudDictationFailure.unsupportedSource(source.mode),
    effective,
    takeCancel,
  );
}

Future<SttEngine> _startCloud(
  CloudTranscriptionEngine engine,
  DictationTakeCancel? takeCancel,
) async {
  takeCancel?.arm(() => unawaited(engine.cancel()));
  await engine.start(
    cloudModelFiles(modelId: engine.modelId, language: engine.language),
    modelId: engine.modelId,
  );
  return engine;
}

Future<SttEngine> _startUnavailable(
  SttException failure,
  CloudTranscriptionSource source,
  DictationTakeCancel? takeCancel,
) => _startCloud(
  UnavailableCloudEngine(
    failure: failure,
    modelId: cloudModelId(source),
    language: source.language,
  ),
  takeCancel,
);
