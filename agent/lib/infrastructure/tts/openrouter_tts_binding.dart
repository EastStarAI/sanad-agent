part of 'cloud_tts_bindings.dart';

/// OpenRouter, official pages read on the table date [kOpenRouterSpeechTableReadOn]:
/// <https://openrouter.ai/docs/guides/overview/multimodal/tts> (`POST
/// https://openrouter.ai/api/v1/audio/speech` with `Authorization: Bearer`,
/// `Content-Type: application/json`, body `model`, `input`, `voice`,
/// `response_format: pcm`, `stream_format: audio` and `output_delivery:
/// stream`; the answer is the raw audio byte stream),
/// <https://openrouter.ai/api/v1/audio/speech/models> (the public keyless
/// speech catalog the table below was read from), the pricing list
/// <https://openrouter.ai/api/v1/models?output_modalities=speech>,
/// <https://openrouter.ai/docs/api-reference/limits> (`GET /api/v1/key` spends
/// no credits) and <https://openrouter.ai/docs/api-reference/errors> (`401`
/// invalid credentials, `402` insufficient credits, `429` rate limited). No
/// live or paid request was made.
///
/// **Fixed table, no network catalog.** The seven models the public speech
/// list named on the table date are pinned here with their voices, as the
/// Gemini, ElevenLabs and Cartesia bindings pin theirs: five Google Gemini TTS
/// models and the two Microsoft Azure MAI-Voice 2.1 models. Another model or
/// voice, including one the list names later, is refused before any request
/// until this table is updated from the official pages.
///
/// **Raw 24 kHz mono 16-bit PCM only.** The OpenRouter guide states 24 kHz mono
/// for Gemini TTS (`wav`) and for MAI-Voice (`pcm`, 24 kHz mono), and 44.1 kHz
/// mono for HeyGen Voice; Google's speech-generation guide independently
/// documents Gemini TTS native headerless 24 kHz mono signed 16-bit PCM. The
/// guide gives no PCM sample rate for any other model, so none is pinned.
///
/// **Answer media type.** The guide distinguishes `audio/pcm` from JSON, WAV,
/// MP3 and SSE, so a successful answer of any other media type fails before a
/// byte is emitted and never reports done.

/// Template id of the OpenRouter connection (the existing chat row).
const String kOpenRouterTemplateId = 'openrouter';
const String kOpenRouterTtsOrigin = 'https://openrouter.ai';
const String kOpenRouterTtsPath = '/api/v1/audio/speech';
const String kOpenRouterKeyCheckPath = '/api/v1/key';
const String kOpenRouterDefaultModel = 'google/gemini-3.8-flash-lite-tts';
const String kOpenRouterDefaultVoice = 'Kore';
const int kOpenRouterTtsMaxCharacters = 2000;

/// The documented media type of a raw PCM answer on this wire.
const String kOpenRouterTtsAnswerContentType = 'audio/pcm';

/// The day the official pages and the public speech list were read for this
/// fixed table.
const String kOpenRouterSpeechTableReadOn = '2027-01-01';

/// The locale prefix the guide names for Azure MAI-Voice ids
/// (`<locale>-<Name>:<Model>`), whose locale sets the synthesis language.
final RegExp _openRouterVoiceLocale = RegExp(r'^([a-z]{2}-[A-Z]{2})-');

/// The seven models of the fixed table, in the public speech list order.
const List<CloudTtsModel> _openRouterModels = [
  (id: 'google/gemini-2.5-pro-tts', name: 'Google: Gemini 2.5 Pro TTS'),
  (id: 'google/gemini-2.5-flash-tts', name: 'Google: Gemini 2.5 Flash TTS'),
  (
    id: 'microsoft/mai-voice-2.1-flash',
    name: 'Microsoft AI: MAI-Voice-2.1-Flash',
  ),
  (id: 'microsoft/mai-voice-2.1', name: 'Microsoft AI: MAI-Voice-2.1'),
  (
    id: 'google/gemini-3.8-flash-lite-tts',
    name: 'Google: Gemini 3.8 Flash Lite TTS',
  ),
  (id: 'google/gemini-3.8-flash-tts', name: 'Google: Gemini 3.8 Flash TTS'),
  (
    id: 'google/gemini-3.1-flash-tts-preview',
    name: 'Google: Gemini 3.1 Flash TTS Preview',
  ),
];

/// The Azure MAI-Voice locale and voice-name pairs the catalog named on the
/// table date; an id is `<locale>-<name>:<model>`. No Arabic or Egyptian
/// locale appears among them.
const Map<String, List<String>> _openRouterMaiVoiceNames = {
  'cs-CZ': ['Grant', 'Harper'],
  'da-DK': ['Grant', 'Harper'],
  'de-DE': ['Grant', 'Harper', 'Klaus', 'Mia'],
  'en-AU': ['Isla'],
  'en-GB': ['Emily', 'Harry'],
  'en-IN': ['Dhruv', 'Priya'],
  'en-US': ['Ethan', 'Grant', 'Harper', 'Iris', 'Jasper', 'Olivia', 'Sage'],
  'es-ES': ['Marta'],
  'es-MX': ['Alejo', 'Grant', 'Harper', 'Valeria'],
  'fi-FI': ['Grant', 'Harper'],
  'fr-FR': ['Grant', 'Harper', 'Marc', 'Soleil'],
  'hi-IN': ['Arjun', 'Dhruv', 'Grant', 'Harper', 'Kavya', 'Priya'],
  'hu-HU': ['Bence', 'Grant', 'Harper', 'Levente', 'Lilla', 'Reka'],
  'id-ID': ['Grant', 'Harper'],
  'it-IT': ['Grant', 'Harper', 'Luca', 'Rosa'],
  'ko-KR': ['Grant', 'Haena', 'Harper', 'Junho'],
  'nb-NO': ['Grant', 'Harper'],
  'nl-NL': ['Grant', 'Harper', 'Sander'],
  'pl-PL': ['Grant', 'Harper'],
  'pt-BR': ['Caio', 'Grant', 'Harper', 'Luana', 'Pedro', 'Rafael'],
  'pt-PT': ['Grant', 'Harper', 'Rui'],
  'ro-RO': ['Andrei', 'Elena', 'Grant', 'Harper', 'Ioana', 'Radu'],
  'ru-RU': ['Grant', 'Harper', 'Lev', 'Masha'],
  'sv-SE': ['Grant', 'Harper'],
  'th-TH': ['Grant', 'Harper', 'Krit', 'Nattapong'],
  'tr-TR': ['Aydin', 'Elif', 'Grant', 'Harper'],
  'vi-VN': ['Grant', 'Harper'],
  'zh-CN': ['Bo', 'Grant', 'Harper', 'Lan', 'Mei', 'Wei'],
};

/// Voices of each model of the fixed table. The Gemini voices are the 30
/// prebuilt names; the two 3.8 models carry the languages Google's
/// speech-generation page states for them, and the 2.5 and 3.1 models state
/// none. The MAI-Voice voices carry the locale prefix as their language.
final Map<String, List<CloudTtsVoice>> _openRouterModelVoices = {
  for (final id in const [
    'google/gemini-3.8-flash-lite-tts',
    'google/gemini-3.8-flash-tts',
  ])
    id: _openRouterGeminiVoices(_geminiLanguages),
  for (final id in const [
    'google/gemini-2.5-pro-tts',
    'google/gemini-2.5-flash-tts',
    'google/gemini-3.1-flash-tts-preview',
  ])
    id: _openRouterGeminiVoices(const []),
  'microsoft/mai-voice-2.1': _openRouterMaiVoices('MAI-Voice-2.1'),
  'microsoft/mai-voice-2.1-flash': _openRouterMaiVoices('MAI-Voice-2.1-Flash'),
};

List<CloudTtsVoice> _openRouterGeminiVoices(List<String> languages) => [
  for (final voice in _geminiVoiceGenders.entries)
    (id: voice.key, name: voice.key, languages: languages, gender: voice.value),
];

List<CloudTtsVoice> _openRouterMaiVoices(String modelSuffix) => [
  for (final locale in _openRouterMaiVoiceNames.entries)
    for (final name in locale.value)
      _openRouterMaiVoice('${locale.key}-$name:$modelSuffix'),
];

CloudTtsVoice _openRouterMaiVoice(String id) =>
    (id: id, name: id, languages: _openRouterVoiceLanguages(id), gender: null);

/// The language tokens a voice id states: the guide names the Azure MAI-Voice
/// locale prefix as the voice's language; any other id states none.
List<String> _openRouterVoiceLanguages(String id) {
  final match = _openRouterVoiceLocale.firstMatch(id);
  if (match == null) return const [];
  final locale = match.group(1)!;
  final language = locale.substring(0, 2);
  return List<String>.unmodifiable({locale, language});
}

class _OpenRouterTtsBinding implements CloudTtsBinding {
  @override
  String get templateId => kOpenRouterTemplateId;

  @override
  String get origin => kOpenRouterTtsOrigin;

  @override
  int get maxCharacters => kOpenRouterTtsMaxCharacters;

  @override
  String get defaultModel => kOpenRouterDefaultModel;

  @override
  String get defaultVoice => kOpenRouterDefaultVoice;

  @override
  List<CloudTtsModel> get models => _openRouterModels;

  @override
  bool get listsAccountVoices => false;

  @override
  bool get requiresCompleteHttpFrame => true;

  @override
  bool offers({required String model, String? voice}) {
    final voices = _openRouterModelVoices[model];
    if (voices == null) return false;
    return voice == null || voices.any((offered) => offered.id == voice);
  }

  @override
  CloudTtsRequestSpec request({
    required String apiKey,
    required String model,
    required String voice,
    required String text,
  }) {
    final voices = _openRouterModelVoices[model];
    if (voices == null) {
      throw const TtsException('failed', 'model is not offered');
    }
    if (!voices.any((offered) => offered.id == voice)) {
      throw const TtsException('failed', 'voice is not offered by this model');
    }
    return CloudTtsRequestSpec(
      path: kOpenRouterTtsPath,
      headers: {
        'content-type': 'application/json',
        'authorization': 'Bearer $apiKey',
      },
      body: {
        'model': model,
        'input': text,
        'voice': voice,
        'response_format': 'pcm',
        'stream_format': 'audio',
        'output_delivery': 'stream',
      },
      answerContentType: kOpenRouterTtsAnswerContentType,
    );
  }

  @override
  CloudTtsDecoder decoder() => const _RawPcmDecoder();

  /// One cheap GET that spends no credits, for the shared voice-only key
  /// check. This row declares chat, so the shared verifier proves its key
  /// through its chat discovery instead and never calls this hook.
  @override
  bool acceptsLanguage({required String voice, required String text}) => true;

  @override
  CloudTtsGetSpec keyCheckRequest({required String apiKey}) => CloudTtsGetSpec(
    path: kOpenRouterKeyCheckPath,
    headers: {'authorization': 'Bearer $apiKey'},
  );

  /// The fixed voices of [model]; a model outside the table is refused
  /// without any request.
  @override
  Future<List<CloudTtsVoice>> voices({
    String? apiKey,
    String? providerId,
    String? model,
    CloudTtsGet? get,
    DateTime Function()? now,
  }) async {
    final voices = model == null ? null : _openRouterModelVoices[model];
    if (voices == null) {
      throw const TtsException('failed', 'model is not offered');
    }
    return _orderedCloudVoices(voices);
  }
}
