/// Builds and starts the recognizer for one stored cloud source (746h/746i).
///
/// This is the one owner of the engine choice for a cloud take: the bound
/// wire decides the recognizer, the provider directory decides the
/// credential, and a missing connection, an unbound wire or a missing key is
/// the typed unavailable engine — never a fallback to another source. The
/// Deepgram streaming wire opens its socket here, on the press, and only
/// here; nothing connects before it.
library;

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
}) async {
  final instance = directory?.find(source.providerId);
  if (directory == null || instance == null) {
    return _startUnavailable(CloudDictationFailure.sourceNotFound(), source);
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
    );
  }
  if (binding == kDeepgramStreamingTranscription) {
    // The key comes only from the directory's secret owner, read at press
    // time; without one nothing connects and the cause is typed.
    final apiKey = directory.apiKey(source.providerId);
    if (apiKey == null) {
      return _startUnavailable(CloudDictationFailure.missingKey(), effective);
    }
    final engine = DeepgramSttEngine(
      credential: apiKey,
      model: binding.model,
      language: source.language,
      connect: deepgramConnect ?? DeepgramSttEngine.openSocket,
    );
    final modelId = cloudModelId(effective, binding: binding);
    try {
      await engine.start(
        cloudModelFiles(modelId: modelId, language: source.language),
        modelId: modelId,
      );
    } on SttException catch (error) {
      await engine.dispose();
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
  );
}

Future<SttEngine> _startCloud(CloudTranscriptionEngine engine) async {
  await engine.start(
    cloudModelFiles(modelId: engine.modelId, language: engine.language),
    modelId: engine.modelId,
  );
  return engine;
}

Future<SttEngine> _startUnavailable(
  SttException failure,
  CloudTranscriptionSource source,
) => _startCloud(
  UnavailableCloudEngine(
    failure: failure,
    modelId: cloudModelId(source),
    language: source.language,
  ),
);
