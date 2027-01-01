part of 'cloud_tts_bindings.dart';

/// Deepgram Aura, official pages read 2027-01-01:
/// <https://developers.deepgram.com/reference/text-to-speech-api>,
/// <https://developers.deepgram.com/docs/tts-models> and
/// <https://developers.deepgram.com/docs/text-to-speech>.
/// `POST https://api.deepgram.com/v1/speak` with `Authorization: Token`,
/// `encoding=linear16`, `sample_rate=24000` and `container=none` returns raw
/// 24 kHz 16-bit little-endian mono PCM; `model` carries the Aura voice id
/// (`aura-2-thalia-en`, `aura-asteria-en`, ...) and the body is `{text}` with
/// at most 2,000 characters per request. Aura supports English (en-us, en-gb,
/// en-au, en-ph, en-ie), Spanish, German, French, Dutch, Italian and Japanese
/// — no Arabic — and the language stands on each voice, so an Arabic sentence
/// is refused with `unsupported_language` before any request is sent. The key
/// check is the transcription connection's cheap `GET /v1/projects`, which
/// spends nothing. The offline fixture is
/// `agent/test/tts/fixtures/groq_orpheus.wav` for the shared WAV reader and no
/// live or paid request was made here.

/// Template ids of the two Aura families.
const String kDeepgramAura2Model = 'aura-2';
const String kDeepgramAura1Model = 'aura-1';

/// Largest text one request may carry, from the official reference.
const int kDeepgramTtsMaxCharacters = 2000;

/// The fixed speak address and the raw PCM parameters.
const String kDeepgramTtsOrigin = 'https://api.deepgram.com';
const String kDeepgramTtsPath = '/v1/speak';
const String kDeepgramTtsKeyCheckPath = '/v1/projects';
const String kDeepgramTtsApiKeyHeader = 'Authorization';
const String kDeepgramTtsEncoding = 'linear16';
const String kDeepgramTtsContainer = 'none';
const String kDeepgramDefaultVoice = 'aura-2-thalia-en';

const List<({String id, String name, String language, String gender})>
_deepgramVoices = [
  // Aura-2 English.
  (
    id: 'aura-2-thalia-en',
    name: 'thalia',
    language: 'en-us',
    gender: 'feminine',
  ),
  (
    id: 'aura-2-andromeda-en',
    name: 'andromeda',
    language: 'en-us',
    gender: 'feminine',
  ),
  (
    id: 'aura-2-helena-en',
    name: 'helena',
    language: 'en-us',
    gender: 'feminine',
  ),
  (
    id: 'aura-2-apollo-en',
    name: 'apollo',
    language: 'en-us',
    gender: 'masculine',
  ),
  (
    id: 'aura-2-arcas-en',
    name: 'arcas',
    language: 'en-us',
    gender: 'masculine',
  ),
  (
    id: 'aura-2-aries-en',
    name: 'aries',
    language: 'en-us',
    gender: 'masculine',
  ),
  (
    id: 'aura-2-amalthea-en',
    name: 'amalthea',
    language: 'en-ph',
    gender: 'feminine',
  ),
  (
    id: 'aura-2-asteria-en',
    name: 'asteria',
    language: 'en-us',
    gender: 'feminine',
  ),
  (
    id: 'aura-2-athena-en',
    name: 'athena',
    language: 'en-us',
    gender: 'feminine',
  ),
  (
    id: 'aura-2-atlas-en',
    name: 'atlas',
    language: 'en-us',
    gender: 'masculine',
  ),
  (
    id: 'aura-2-aurora-en',
    name: 'aurora',
    language: 'en-us',
    gender: 'feminine',
  ),
  (
    id: 'aura-2-callista-en',
    name: 'callista',
    language: 'en-us',
    gender: 'feminine',
  ),
  (id: 'aura-2-cora-en', name: 'cora', language: 'en-us', gender: 'feminine'),
  (
    id: 'aura-2-cordelia-en',
    name: 'cordelia',
    language: 'en-us',
    gender: 'feminine',
  ),
  (id: 'aura-2-delia-en', name: 'delia', language: 'en-us', gender: 'feminine'),
  (
    id: 'aura-2-draco-en',
    name: 'draco',
    language: 'en-gb',
    gender: 'masculine',
  ),
  (
    id: 'aura-2-electra-en',
    name: 'electra',
    language: 'en-us',
    gender: 'feminine',
  ),
  (
    id: 'aura-2-harmonia-en',
    name: 'harmonia',
    language: 'en-us',
    gender: 'feminine',
  ),
  (id: 'aura-2-hera-en', name: 'hera', language: 'en-us', gender: 'feminine'),
  (
    id: 'aura-2-hermes-en',
    name: 'hermes',
    language: 'en-us',
    gender: 'masculine',
  ),
  (
    id: 'aura-2-hyperion-en',
    name: 'hyperion',
    language: 'en-au',
    gender: 'masculine',
  ),
  (id: 'aura-2-iris-en', name: 'iris', language: 'en-us', gender: 'feminine'),
  (id: 'aura-2-janus-en', name: 'janus', language: 'en-us', gender: 'feminine'),
  (id: 'aura-2-juno-en', name: 'juno', language: 'en-us', gender: 'feminine'),
  (
    id: 'aura-2-jupiter-en',
    name: 'jupiter',
    language: 'en-us',
    gender: 'masculine',
  ),
  (id: 'aura-2-luna-en', name: 'luna', language: 'en-us', gender: 'feminine'),
  (id: 'aura-2-mars-en', name: 'mars', language: 'en-us', gender: 'masculine'),
  (
    id: 'aura-2-minerva-en',
    name: 'minerva',
    language: 'en-us',
    gender: 'feminine',
  ),
  (
    id: 'aura-2-neptune-en',
    name: 'neptune',
    language: 'en-us',
    gender: 'masculine',
  ),
  (
    id: 'aura-2-odysseus-en',
    name: 'odysseus',
    language: 'en-us',
    gender: 'masculine',
  ),
  (
    id: 'aura-2-ophelia-en',
    name: 'ophelia',
    language: 'en-us',
    gender: 'feminine',
  ),
  (
    id: 'aura-2-orion-en',
    name: 'orion',
    language: 'en-us',
    gender: 'masculine',
  ),
  (
    id: 'aura-2-orpheus-en',
    name: 'orpheus',
    language: 'en-us',
    gender: 'masculine',
  ),
  (
    id: 'aura-2-pandora-en',
    name: 'pandora',
    language: 'en-gb',
    gender: 'feminine',
  ),
  (
    id: 'aura-2-phoebe-en',
    name: 'phoebe',
    language: 'en-us',
    gender: 'feminine',
  ),
  (
    id: 'aura-2-pluto-en',
    name: 'pluto',
    language: 'en-us',
    gender: 'masculine',
  ),
  (
    id: 'aura-2-saturn-en',
    name: 'saturn',
    language: 'en-us',
    gender: 'masculine',
  ),
  (
    id: 'aura-2-selene-en',
    name: 'selene',
    language: 'en-us',
    gender: 'feminine',
  ),
  (id: 'aura-2-theia-en', name: 'theia', language: 'en-au', gender: 'feminine'),
  (id: 'aura-2-vesta-en', name: 'vesta', language: 'en-us', gender: 'feminine'),
  (id: 'aura-2-zeus-en', name: 'zeus', language: 'en-us', gender: 'masculine'),
  // Aura-2 Spanish.
  (
    id: 'aura-2-celeste-es',
    name: 'celeste',
    language: 'es-co',
    gender: 'feminine',
  ),
  (
    id: 'aura-2-estrella-es',
    name: 'estrella',
    language: 'es-mx',
    gender: 'feminine',
  ),
  (
    id: 'aura-2-nestor-es',
    name: 'nestor',
    language: 'es-es',
    gender: 'masculine',
  ),
  (
    id: 'aura-2-sirio-es',
    name: 'sirio',
    language: 'es-mx',
    gender: 'masculine',
  ),
  (
    id: 'aura-2-carina-es',
    name: 'carina',
    language: 'es-es',
    gender: 'feminine',
  ),
  (
    id: 'aura-2-alvaro-es',
    name: 'alvaro',
    language: 'es-es',
    gender: 'masculine',
  ),
  (id: 'aura-2-diana-es', name: 'diana', language: 'es-es', gender: 'feminine'),
  (
    id: 'aura-2-aquila-es',
    name: 'aquila',
    language: 'es-419',
    gender: 'masculine',
  ),
  (
    id: 'aura-2-selena-es',
    name: 'selena',
    language: 'es-419',
    gender: 'feminine',
  ),
  (
    id: 'aura-2-javier-es',
    name: 'javier',
    language: 'es-mx',
    gender: 'masculine',
  ),
  (
    id: 'aura-2-agustina-es',
    name: 'agustina',
    language: 'es-es',
    gender: 'feminine',
  ),
  (
    id: 'aura-2-antonia-es',
    name: 'antonia',
    language: 'es-ar',
    gender: 'feminine',
  ),
  (
    id: 'aura-2-gloria-es',
    name: 'gloria',
    language: 'es-co',
    gender: 'feminine',
  ),
  (
    id: 'aura-2-luciano-es',
    name: 'luciano',
    language: 'es-mx',
    gender: 'masculine',
  ),
  (
    id: 'aura-2-olivia-es',
    name: 'olivia',
    language: 'es-mx',
    gender: 'feminine',
  ),
  (
    id: 'aura-2-silvia-es',
    name: 'silvia',
    language: 'es-es',
    gender: 'feminine',
  ),
  (
    id: 'aura-2-valerio-es',
    name: 'valerio',
    language: 'es-mx',
    gender: 'masculine',
  ),
  // Aura-2 Dutch.
  (id: 'aura-2-rhea-nl', name: 'rhea', language: 'nl-nl', gender: 'feminine'),
  (
    id: 'aura-2-sander-nl',
    name: 'sander',
    language: 'nl-nl',
    gender: 'masculine',
  ),
  (
    id: 'aura-2-beatrix-nl',
    name: 'beatrix',
    language: 'nl-nl',
    gender: 'feminine',
  ),
  (
    id: 'aura-2-daphne-nl',
    name: 'daphne',
    language: 'nl-nl',
    gender: 'feminine',
  ),
  (
    id: 'aura-2-cornelia-nl',
    name: 'cornelia',
    language: 'nl-nl',
    gender: 'feminine',
  ),
  (
    id: 'aura-2-hestia-nl',
    name: 'hestia',
    language: 'nl-nl',
    gender: 'feminine',
  ),
  (id: 'aura-2-lars-nl', name: 'lars', language: 'nl-nl', gender: 'masculine'),
  (
    id: 'aura-2-roman-nl',
    name: 'roman',
    language: 'nl-nl',
    gender: 'masculine',
  ),
  (id: 'aura-2-leda-nl', name: 'leda', language: 'nl-nl', gender: 'feminine'),
  // Aura-2 French.
  (
    id: 'aura-2-agathe-fr',
    name: 'agathe',
    language: 'fr-fr',
    gender: 'feminine',
  ),
  (
    id: 'aura-2-hector-fr',
    name: 'hector',
    language: 'fr-fr',
    gender: 'masculine',
  ),
  // Aura-2 German.
  (
    id: 'aura-2-julius-de',
    name: 'julius',
    language: 'de-de',
    gender: 'masculine',
  ),
  (
    id: 'aura-2-viktoria-de',
    name: 'viktoria',
    language: 'de-de',
    gender: 'feminine',
  ),
  (id: 'aura-2-elara-de', name: 'elara', language: 'de-de', gender: 'feminine'),
  (
    id: 'aura-2-aurelia-de',
    name: 'aurelia',
    language: 'de-de',
    gender: 'feminine',
  ),
  (id: 'aura-2-lara-de', name: 'lara', language: 'de-de', gender: 'feminine'),
  (
    id: 'aura-2-fabian-de',
    name: 'fabian',
    language: 'de-de',
    gender: 'masculine',
  ),
  (id: 'aura-2-kara-de', name: 'kara', language: 'de-de', gender: 'feminine'),
  // Aura-2 Italian.
  (id: 'aura-2-livia-it', name: 'livia', language: 'it-it', gender: 'feminine'),
  (
    id: 'aura-2-dionisio-it',
    name: 'dionisio',
    language: 'it-it',
    gender: 'masculine',
  ),
  (id: 'aura-2-melia-it', name: 'melia', language: 'it-it', gender: 'feminine'),
  (id: 'aura-2-elio-it', name: 'elio', language: 'it-it', gender: 'masculine'),
  (
    id: 'aura-2-flavio-it',
    name: 'flavio',
    language: 'it-it',
    gender: 'masculine',
  ),
  (id: 'aura-2-maia-it', name: 'maia', language: 'it-it', gender: 'feminine'),
  (
    id: 'aura-2-cinzia-it',
    name: 'cinzia',
    language: 'it-it',
    gender: 'feminine',
  ),
  (
    id: 'aura-2-cesare-it',
    name: 'cesare',
    language: 'it-it',
    gender: 'masculine',
  ),
  (
    id: 'aura-2-demetra-it',
    name: 'demetra',
    language: 'it-it',
    gender: 'feminine',
  ),
  // Aura-2 Japanese.
  (
    id: 'aura-2-fujin-ja',
    name: 'fujin',
    language: 'ja-jp',
    gender: 'masculine',
  ),
  (
    id: 'aura-2-izanami-ja',
    name: 'izanami',
    language: 'ja-jp',
    gender: 'feminine',
  ),
  (id: 'aura-2-uzume-ja', name: 'uzume', language: 'ja-jp', gender: 'feminine'),
  (
    id: 'aura-2-ebisu-ja',
    name: 'ebisu',
    language: 'ja-jp',
    gender: 'masculine',
  ),
  (id: 'aura-2-ama-ja', name: 'ama', language: 'ja-jp', gender: 'feminine'),
  // Aura-1 English.
  (
    id: 'aura-asteria-en',
    name: 'asteria',
    language: 'en-us',
    gender: 'feminine',
  ),
  (id: 'aura-luna-en', name: 'luna', language: 'en-us', gender: 'feminine'),
  (id: 'aura-stella-en', name: 'stella', language: 'en-us', gender: 'feminine'),
  (id: 'aura-athena-en', name: 'athena', language: 'en-gb', gender: 'feminine'),
  (id: 'aura-hera-en', name: 'hera', language: 'en-us', gender: 'feminine'),
  (id: 'aura-orion-en', name: 'orion', language: 'en-us', gender: 'masculine'),
  (id: 'aura-arcas-en', name: 'arcas', language: 'en-us', gender: 'masculine'),
  (
    id: 'aura-perseus-en',
    name: 'perseus',
    language: 'en-us',
    gender: 'masculine',
  ),
  (id: 'aura-angus-en', name: 'angus', language: 'en-ie', gender: 'masculine'),
  (
    id: 'aura-orpheus-en',
    name: 'orpheus',
    language: 'en-us',
    gender: 'masculine',
  ),
  (
    id: 'aura-helios-en',
    name: 'helios',
    language: 'en-gb',
    gender: 'masculine',
  ),
  (id: 'aura-zeus-en', name: 'zeus', language: 'en-us', gender: 'masculine'),
];

List<String> _deepgramLanguageTokens(String locale) {
  final separator = locale.indexOf('-');
  if (separator <= 0) return [locale];
  return [locale, locale.substring(0, separator)];
}

class _DeepgramTtsBinding implements CloudTtsBinding {
  static const List<CloudTtsModel> _models = [
    (id: kDeepgramAura2Model, name: 'Aura-2'),
    (id: kDeepgramAura1Model, name: 'Aura-1'),
  ];

  static final List<CloudTtsVoice> _voices = List<CloudTtsVoice>.unmodifiable([
    for (final voice in _deepgramVoices)
      (
        id: voice.id,
        name: voice.name,
        languages: List<String>.unmodifiable(
          _deepgramLanguageTokens(voice.language),
        ),
        gender: voice.gender,
      ),
  ]);

  static final Set<String> _voiceIds = {
    for (final voice in _deepgramVoices) voice.id,
  };

  @override
  String get templateId => kDeepgramTemplateId;

  @override
  String get origin => kDeepgramTtsOrigin;

  @override
  int get maxCharacters => kDeepgramTtsMaxCharacters;

  @override
  String get defaultModel => kDeepgramAura2Model;

  @override
  String get defaultVoice => kDeepgramDefaultVoice;

  @override
  List<CloudTtsModel> get models => _models;

  @override
  bool get listsAccountVoices => false;

  @override
  bool get requiresCompleteHttpFrame => true;

  @override
  bool offers({required String model, String? voice}) {
    if (model != kDeepgramAura2Model && model != kDeepgramAura1Model) {
      return false;
    }
    if (voice == null) return true;
    if (!_voiceIds.contains(voice)) return false;
    final aura2 = voice.startsWith('aura-2-');
    return model == kDeepgramAura2Model ? aura2 : !aura2;
  }

  @override
  Future<List<CloudTtsVoice>> voices({
    String? apiKey,
    String? providerId,
    String? model,
    CloudTtsGet? get,
    DateTime Function()? now,
  }) async => model == null
      ? _voices
      : [
          for (final voice in _voices)
            if (offers(model: model, voice: voice.id)) voice,
        ];

  @override
  bool acceptsLanguage({required String voice, required String text}) =>
      _acceptsVoiceScript(voice.split('-').last, text);

  @override
  CloudTtsGetSpec keyCheckRequest({required String apiKey}) => CloudTtsGetSpec(
    path: kDeepgramTtsKeyCheckPath,
    headers: {kDeepgramTtsApiKeyHeader: 'Token $apiKey'},
  );

  @override
  CloudTtsRequestSpec request({
    required String apiKey,
    required String model,
    required String voice,
    required String text,
  }) {
    if (!offers(model: model, voice: voice)) {
      throw const TtsException(
        'failed',
        'voice is not offered by this provider',
      );
    }
    return CloudTtsRequestSpec(
      path: kDeepgramTtsPath,
      query: {
        'model': voice,
        'encoding': kDeepgramTtsEncoding,
        'sample_rate': '$kTtsSampleRate',
        'container': kDeepgramTtsContainer,
      },
      headers: {
        'content-type': 'application/json',
        kDeepgramTtsApiKeyHeader: 'Token $apiKey',
      },
      body: {'text': text},
    );
  }

  @override
  CloudTtsDecoder decoder() => const _RawPcmDecoder();
}
