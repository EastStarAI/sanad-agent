/// The cloud voice provider bindings this build offers to read-aloud.
///
/// One binding is everything the engine needs from a provider: fixed address,
/// key header, request, how sound comes back, a default model and a default
/// voice, the models and voices it offers, and the largest text one request
/// carries. The user chooses provider, then model, then voice; the stored
/// choice names all three. A further provider is one more binding here, never
/// a new engine.
///
/// Gemini speech generation, official pages read 2027-01-01:
/// https://ai.google.dev/gemini-api/docs/speech-generation (API `v1beta`,
/// `POST /v1beta/interactions` with `stream: true` returns headerless
/// `audio/l16` 24 kHz mono 16-bit little-endian PCM in `step.delta` events;
/// the language table lists Egyptian Arabic for both `gemini-3.8-flash-tts`
/// and `gemini-3.8-flash-lite-tts`; its prebuilt voice table states no
/// gender), and
/// https://ai.google.dev/gemini-api/docs/models/gemini-3.8-flash-lite-tts
/// (8,192 input tokens; the Flash TTS page is the same).
library;

import 'tts_engine.dart';

/// One model a binding offers.
typedef CloudTtsModel = ({String id, String name});

/// One voice a binding offers. [gender] stays null unless the official page
/// states it.
typedef CloudTtsVoice = ({
  String id,
  String name,
  List<String> languages,
  String? gender,
});

/// One provider bound to the cloud read-aloud engine.
class CloudTtsBinding {
  const CloudTtsBinding({
    required this.templateId,
    required this.endpoint,
    required this.apiKeyHeader,
    required this.maxCharacters,
    required this.defaultModel,
    required this.defaultVoice,
    required this.models,
    required this.voices,
    required this.request,
    required this.audioOf,
  });

  /// Template id of the stored connection this binding serves.
  final String templateId;

  /// Fixed address of the wire; never taken from a stored connection.
  final String endpoint;

  /// Header that carries the key; the key never enters the URL.
  final String apiKeyHeader;

  /// Largest text one request may carry, in UTF-16 code units.
  final int maxCharacters;

  /// Model used when a choice names none.
  final String defaultModel;

  /// Voice id used when a choice names none.
  final String defaultVoice;

  /// Models this provider offers.
  final List<CloudTtsModel> models;

  /// Voices this provider offers.
  final List<CloudTtsVoice> voices;

  /// Request body for one sentence in [model] with voice id [voice].
  final Map<String, dynamic> Function(String model, String voice, String text)
  request;

  /// Base64 PCM of one stream event, or null when it carries no sound; throws
  /// [TtsException] when the provider refuses the sentence.
  final String? Function(Map<String, dynamic> event) audioOf;
}

/// Template id of the Gemini connection.
const String kGeminiTemplateId = 'gemini';
const String kGeminiFlashLiteTtsModel = 'gemini-3.8-flash-lite-tts';
const String kGeminiFlashTtsModel = 'gemini-3.8-flash-tts';
const String kGeminiDefaultVoice = 'Kore';
const String kGeminiTtsEndpoint =
    'https://generativelanguage.googleapis.com/v1beta/interactions';
const String kGeminiTtsApiKeyHeader = 'x-goog-api-key';

/// Largest text one Gemini request carries: the sentence bound the read-aloud
/// owner already enforces, far below the 8,192-token input limit.
const int kGeminiTtsMaxCharacters = 2000;

/// Languages the Gemini TTS language table lists for both 3.8 models; the
/// page states them per model, not per voice.
const List<String> _geminiLanguages = ['ar-EG', 'ar', 'en'];

/// The 30 prebuilt Gemini voices named on the speech-generation page.
const List<String> _geminiVoiceNames = [
  'Zephyr',
  'Puck',
  'Charon',
  'Kore',
  'Fenrir',
  'Leda',
  'Orus',
  'Aoede',
  'Callirrhoe',
  'Autonoe',
  'Enceladus',
  'Iapetus',
  'Umbriel',
  'Algieba',
  'Despina',
  'Erinome',
  'Algenib',
  'Rasalgethi',
  'Laomedeia',
  'Achernar',
  'Alnilam',
  'Schedar',
  'Gacrux',
  'Pulcherrima',
  'Achird',
  'Zubenelgenubi',
  'Vindemiatrix',
  'Sadachbia',
  'Sadaltager',
  'Sulafat',
];

/// The Gemini binding: both 3.8 TTS models and the 30 prebuilt voices.
final CloudTtsBinding kGeminiTts = CloudTtsBinding(
  templateId: kGeminiTemplateId,
  endpoint: kGeminiTtsEndpoint,
  apiKeyHeader: kGeminiTtsApiKeyHeader,
  maxCharacters: kGeminiTtsMaxCharacters,
  defaultModel: kGeminiFlashLiteTtsModel,
  defaultVoice: kGeminiDefaultVoice,
  models: const [
    (id: kGeminiFlashLiteTtsModel, name: 'Gemini 3.8 Flash-Lite TTS'),
    (id: kGeminiFlashTtsModel, name: 'Gemini 3.8 Flash TTS'),
  ],
  voices: [
    for (final name in _geminiVoiceNames)
      (id: name, name: name, languages: _geminiLanguages, gender: null),
  ],
  request: _geminiRequest,
  audioOf: decodeGeminiTtsAudio,
);

Map<String, dynamic> _geminiRequest(String model, String voice, String text) =>
    {
      'model': model,
      'input': [
        {
          'type': 'user_input',
          'content': [
            {'type': 'text', 'text': text},
          ],
        },
      ],
      'response_format': {
        'type': 'audio',
        'mime_type': 'audio/l16',
        'sample_rate': kTtsSampleRate,
      },
      'generation_config': {
        'speech_config': [
          {'voice': voice},
        ],
      },
      'stream': true,
    };

/// One Gemini stream event: a `step.delta` with an `audio` delta carries
/// base64 PCM; an `error` event is the provider refusing the sentence.
String? decodeGeminiTtsAudio(Map<String, dynamic> event) {
  if (event['event_type'] == 'error') {
    throw const TtsException('failed', 'voice provider refused the sentence');
  }
  final delta = event['delta'];
  if (event['event_type'] != 'step.delta' || delta is! Map) return null;
  if (delta['type'] != 'audio') return null;
  final data = delta['data'];
  return data is String && data.isNotEmpty ? data : null;
}

/// The binding offering [model] and, if supplied, [voice] for [templateId].
CloudTtsBinding? boundCloudTtsBinding({
  required String templateId,
  required String model,
  String? voice,
}) {
  if (kGeminiTts.templateId != templateId ||
      (voice != null && !kGeminiTts.voices.any((entry) => entry.id == voice))) {
    return null;
  }
  for (final offered in kGeminiTts.models) {
    if (offered.id == model) return kGeminiTts;
  }
  return null;
}
