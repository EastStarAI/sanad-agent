part of 'cloud_tts_bindings.dart';

/// OpenRouter, official pages read 2027-01-01:
/// <https://openrouter.ai/docs/guides/overview/multimodal/tts> (`POST
/// https://openrouter.ai/api/v1/audio/speech` with `Authorization: Bearer`,
/// `Content-Type: application/json`, body `model`, `input`, `voice`,
/// `response_format` and `stream_format`; the answer is a raw audio byte
/// stream; response formats mp3, pcm, wav, opus and flac), the public keyless
/// speech catalog `GET https://openrouter.ai/api/v1/audio/speech/models`
/// (`data[]` with `output_modalities[].type: "speech"`,
/// `supported_parameters.response_format.values` and
/// `supported_parameters.voice.values`, plus per-endpoint values),
/// <https://openrouter.ai/docs/api-reference/limits> (`GET /api/v1/key`,
/// "any API key", spends no credits) and
/// <https://openrouter.ai/docs/api-reference/errors> (`401` invalid
/// credentials, `402` insufficient credits, `429` rate limited).
///
/// Raw 24 kHz mono 16-bit PCM only. The page states 24 kHz mono for Gemini TTS
/// (`wav` at 24 kHz mono) and Azure MAI-Voice (`pcm`, 24 kHz mono), 44.1 kHz
/// mono for HeyGen Voice, and no sample rate for any other model, so only the
/// Gemini TTS and MAI-Voice families are offered; every other model is hidden
/// even when the catalog lists `pcm` for it. A model whose catalog entry lists
/// no `pcm`, or names no voice, is likewise hidden. The offline fixture is
/// `agent/test/tts/fixtures/openrouter_speech_models.json`; no live or paid
/// request was made.

/// Template id of the OpenRouter connection (the existing chat row).
const String kOpenRouterTemplateId = 'openrouter';
const String kOpenRouterTtsOrigin = 'https://openrouter.ai';
const String kOpenRouterTtsPath = '/api/v1/audio/speech';
const String kOpenRouterSpeechModelsPath = '/api/v1/audio/speech/models';
const String kOpenRouterKeyCheckPath = '/api/v1/key';
const String kOpenRouterDefaultModel = 'google/gemini-3.8-flash-lite-tts';
const String kOpenRouterDefaultVoice = 'Kore';
const int kOpenRouterTtsMaxCharacters = 2000;

/// Small cap on the offered model list, so one catalog can never become a
/// long choose-list.
const int kOpenRouterTtsModelCap = 8;

/// The model families the official page states give raw 24 kHz mono PCM.
final RegExp _openRouterPcm24kModel = RegExp(
  r'^(google/gemini-[A-Za-z0-9._-]*tts[A-Za-z0-9._-]*'
  r'|microsoft/mai-voice-2[A-Za-z0-9._-]*)$',
);

/// One OpenRouter voice id: the page states ids such as `Kore`,
/// `en-US-Harper:MAI-Voice-2.1` and `qwen-audio-3.1-tts-flash-naseem_ar` —
/// letters, digits, `_`, `.`, `:` and `-`, never a path, query or space.
final RegExp _openRouterVoiceId = RegExp(r'^[A-Za-z0-9_.:-]{1,64}$');

/// The locale prefix the page states for Azure MAI-Voice ids
/// (`<locale>-<Name>:<Model>`), whose locale sets the synthesis language.
final RegExp _openRouterVoiceLocale = RegExp(r'^([a-z]{2}-[A-Z]{2})-');

class _OpenRouterTtsBinding implements CloudTtsBinding {
  /// The models the official page and the public speech list name today
  /// (2027-01-01), within [kOpenRouterTtsModelCap]; [listedModels] reads the
  /// live list.
  static const List<CloudTtsModel> _models = [
    (
      id: 'google/gemini-3.8-flash-lite-tts',
      name: 'Google: Gemini 3.8 Flash Lite TTS',
    ),
    (id: 'google/gemini-3.8-flash-tts', name: 'Google: Gemini 3.8 Flash TTS'),
    (id: 'google/gemini-2.5-flash-tts', name: 'Google: Gemini 2.5 Flash TTS'),
    (id: 'google/gemini-2.5-pro-tts', name: 'Google: Gemini 2.5 Pro TTS'),
    (
      id: 'google/gemini-3.1-flash-tts-preview',
      name: 'Google: Gemini 3.1 Flash TTS Preview',
    ),
    (id: 'microsoft/mai-voice-2.1', name: 'Microsoft AI: MAI-Voice-2.1'),
    (
      id: 'microsoft/mai-voice-2.1-flash',
      name: 'Microsoft AI: MAI-Voice-2.1-Flash',
    ),
  ];

  /// The public speech catalog is one keyless list, so it is cached once per
  /// process, not per connection or credential.
  final _BoundListCache<List<_OpenRouterSpeechModel>> _catalogCache =
      _BoundListCache<List<_OpenRouterSpeechModel>>();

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
  List<CloudTtsModel> get models => _models;

  /// The model and voice are proven against the public speech list before the
  /// paid POST; this synchronous check covers the page-stated family and the
  /// id shape.
  @override
  bool get listsAccountVoices => true;

  @override
  bool get requiresCompleteHttpFrame => true;

  @override
  bool offers({required String model, String? voice}) =>
      _openRouterPcm24kModel.hasMatch(model) &&
      (voice == null || _openRouterVoiceId.hasMatch(voice));

  @override
  CloudTtsRequestSpec request({
    required String apiKey,
    required String model,
    required String voice,
    required String text,
  }) {
    if (!_openRouterPcm24kModel.hasMatch(model)) {
      throw const TtsException('failed', 'model is not offered');
    }
    if (!_openRouterVoiceId.hasMatch(voice)) {
      throw const TtsException('failed', 'voice id is not valid');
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
    );
  }

  @override
  CloudTtsDecoder decoder() => const _RawPcmDecoder();

  @override
  CloudTtsGetSpec keyCheckRequest({required String apiKey}) => CloudTtsGetSpec(
    path: kOpenRouterKeyCheckPath,
    headers: {'authorization': 'Bearer $apiKey'},
  );

  @override
  Future<List<CloudTtsModel>> listedModels({
    CloudTtsGet? get,
    DateTime Function()? now,
  }) async {
    final catalog = await _catalog(get: get, now: now);
    final offered = <CloudTtsModel>[];
    for (final model in catalog) {
      if (offered.length >= kOpenRouterTtsModelCap) break;
      if (!_offeredModel(model)) continue;
      offered.add((id: model.id, name: model.name));
    }
    return List<CloudTtsModel>.unmodifiable(offered);
  }

  @override
  Future<List<CloudTtsVoice>> voices({
    String? apiKey,
    String? providerId,
    String? model,
    CloudTtsGet? get,
    DateTime Function()? now,
  }) async {
    if (model == null || !_openRouterPcm24kModel.hasMatch(model)) {
      throw const TtsException('failed', 'model is not offered');
    }
    final catalog = await _catalog(get: get, now: now);
    for (final entry in catalog) {
      if (entry.id != model) continue;
      if (!_offeredModel(entry)) break;
      return _orderedCloudVoices([
        for (final id in entry.voices)
          (
            id: id,
            name: id,
            languages: _openRouterVoiceLanguages(id),
            gender: null,
          ),
      ]);
    }
    throw const TtsException('failed', 'model is not offered');
  }

  /// One bounded cached GET of the public speech catalog; no credential
  /// travels with it.
  Future<List<_OpenRouterSpeechModel>> _catalog({
    CloudTtsGet? get,
    DateTime Function()? now,
  }) => _catalogCache.read(
    origin: origin,
    cacheKey: '$kOpenRouterTemplateId:models',
    spec: const CloudTtsGetSpec(
      path: kOpenRouterSpeechModelsPath,
      headers: {},
    ),
    parse: _parseOpenRouterSpeechModels,
    get: get,
    now: now,
  );

  bool _offeredModel(_OpenRouterSpeechModel model) =>
      _openRouterPcm24kModel.hasMatch(model.id) &&
      model.formats.contains('pcm') &&
      model.voices.isNotEmpty;
}

/// One entry of the public speech models list, with only the speech output
/// members this binding reads.
class _OpenRouterSpeechModel {
  const _OpenRouterSpeechModel({
    required this.id,
    required this.name,
    required this.formats,
    required this.voices,
  });

  final String id;
  final String name;
  final List<String> formats;
  final List<String> voices;
}

List<_OpenRouterSpeechModel> _parseOpenRouterSpeechModels(Object? json) {
  const unreadable = TtsException('failed', 'unreadable voice list');
  if (json is! Map) throw unreadable;
  final raw = json['data'];
  if (raw is! List) throw unreadable;
  final models = <_OpenRouterSpeechModel>[];
  for (final entry in raw) {
    if (entry is! Map) continue;
    final id = entry['id'];
    if (id is! String || id.isEmpty) continue;
    final rawName = entry['name'];
    final name = rawName is String && rawName.isNotEmpty ? rawName : id;
    final outputs = entry['output_modalities'];
    if (outputs is! List) continue;
    for (final output in outputs) {
      if (output is! Map || output['type'] != 'speech') continue;
      final params = output['supported_parameters'];
      if (params is! Map) continue;
      models.add(
        _OpenRouterSpeechModel(
          id: id,
          name: name,
          formats: _openRouterEnumValues(params['response_format']),
          voices: _openRouterModelVoices(entry, params),
        ),
      );
      break;
    }
  }
  return List<_OpenRouterSpeechModel>.unmodifiable(models);
}

/// The advertised voice ids of one model: the merged model-level list, or,
/// when the model-level parameter is not an enum (the page states a single
/// endpoint without a published list makes it `unknown`), the union of the
/// per-endpoint lists in endpoint order.
List<String> _openRouterModelVoices(Map entry, Map params) {
  final own = _openRouterEnumValues(params['voice']);
  if (own.isNotEmpty) return own;
  final merged = <String>[];
  final endpoints = entry['endpoints'];
  if (endpoints is! List) return const [];
  for (final endpoint in endpoints) {
    if (endpoint is! Map) continue;
    final outputs = endpoint['output_modalities'];
    if (outputs is! List) continue;
    for (final output in outputs) {
      if (output is! Map || output['type'] != 'speech') continue;
      final parameters = output['supported_parameters'];
      if (parameters is! Map) continue;
      for (final voice in _openRouterEnumValues(parameters['voice'])) {
        if (!merged.contains(voice)) merged.add(voice);
      }
    }
  }
  return List<String>.unmodifiable(merged);
}

List<String> _openRouterEnumValues(Object? parameter) {
  if (parameter is! Map) return const [];
  if (parameter['type'] != 'enum') return const [];
  final values = parameter['values'];
  if (values is! List) return const [];
  return List<String>.unmodifiable(values.whereType<String>());
}

/// The language tokens a voice id states: the page names the Azure MAI-Voice
/// locale prefix (`<locale>-<Name>:<Model>`) as the voice's language; any
/// other id states none.
List<String> _openRouterVoiceLanguages(String id) {
  final match = _openRouterVoiceLocale.firstMatch(id);
  if (match == null) return const [];
  final locale = match.group(1)!;
  final language = locale.substring(0, 2);
  return List<String>.unmodifiable({locale, language});
}
