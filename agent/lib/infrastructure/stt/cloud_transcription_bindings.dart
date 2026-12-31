/// The cloud provider templates this build binds to a dictation wire.
///
/// Only a bound slice is offered (746h): the Groq batch wire. A custom or
/// OpenAI batch connection stays unselectable until its own wire ships.
library;

import 'dictation_cloud.dart';

/// One provider template bound to one dictation wire.
class CloudTranscriptionBinding {
  const CloudTranscriptionBinding({
    required this.templateId,
    required this.mode,
    required this.baseUrl,
    required this.model,
    required this.maxSegmentBytes,
  });

  /// Template id of the provider connection this wire serves.
  final String templateId;

  /// How audio reaches the provider.
  final CloudDictationMode mode;

  /// Base URL of the wire (the endpoint path is owned by the adapter).
  final String baseUrl;

  /// Transcription model id sent on the wire.
  final String model;

  /// Largest PCM16 payload of one request, so a closed segment stays under the
  /// provider's file-size bound once its WAV header is added.
  final int maxSegmentBytes;
}

/// Template id of the Groq slice.
const String kGroqTemplateId = 'groq';

/// Largest accepted audio file (pinned evidence: 25 MB free tier, 100 MB dev
/// tier; the lower bound is enforced because both tiers accept it).
const int kGroqMaxFileBytes = 25 * 1024 * 1024;

/// Bytes of the RIFF/WAVE header a PCM16 segment is wrapped in.
const int kWavHeaderBytes = 44;

/// The Groq batch slice (746h): multipart `POST /v1/audio/transcriptions`.
const CloudTranscriptionBinding kGroqBatchTranscription =
    CloudTranscriptionBinding(
      templateId: kGroqTemplateId,
      mode: CloudDictationMode.batch,
      baseUrl: 'https://api.groq.com/openai/v1',
      model: 'whisper-large-v3-turbo',
      maxSegmentBytes: kGroqMaxFileBytes - kWavHeaderBytes,
    );

/// Every wire this build binds, in one place.
const List<CloudTranscriptionBinding> kBoundCloudTranscriptions = [
  kGroqBatchTranscription,
];

/// Wire identity of a cloud recognizer (`cloud:<template>:<model>`), used as
/// the ready/session model id and in logs. It never carries a credential.
String cloudModelId(
  CloudTranscriptionSource source, {
  CloudTranscriptionBinding? binding,
}) {
  final resolved =
      binding ??
      boundCloudTranscriptionFor(
        templateId: source.templateId,
        mode: source.mode,
      );
  return resolved == null
      ? 'cloud:${source.templateId}'
      : 'cloud:${source.templateId}:${resolved.model}';
}

/// The bound wire for [templateId] in [mode], or null when this build binds
/// none.
CloudTranscriptionBinding? boundCloudTranscriptionFor({
  required String templateId,
  required CloudDictationMode mode,
}) {
  for (final binding in kBoundCloudTranscriptions) {
    if (binding.templateId == templateId && binding.mode == mode) {
      return binding;
    }
  }
  return null;
}
