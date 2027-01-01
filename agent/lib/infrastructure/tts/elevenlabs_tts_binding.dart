part of 'cloud_tts_bindings.dart';

/// ElevenLabs, official pages read 2027-01-01:
/// https://elevenlabs.io/docs/api-reference/text-to-speech/convert
/// (`POST https://api.elevenlabs.io/v1/text-to-speech/{voice_id}` with
/// `xi-api-key`, `output_format=pcm_24000` raw 24 kHz 16-bit little-endian
/// mono PCM, body `text` and `model_id`; the page states only PCM and WAV at
/// 44.1 kHz need the Pro tier or above, so `pcm_24000` is allowed on every
/// plan that can call the API), https://elevenlabs.io/docs/api-reference/voices/search
/// (`GET /v2/voices`, `page_size` at most 100, `voices[]` with `voice_id`,
/// `name`, `labels` and `verified_languages`), and
/// https://elevenlabs.io/docs/api-reference/authentication (`xi-api-key`).
/// The key check is the no-synthesis `GET /v2/voices?page_size=1` on the same
/// voices page (a key with Text to Speech and Voices Read can become ready
/// without the separate user-read permission). The offline fixtures are
/// `agent/test/tts/fixtures/elevenlabs_voices.json`; no live or paid request
/// was made.

/// Template id of the ElevenLabs voice-only connection.
const String kElevenLabsTemplateId = 'elevenlabs';
const String kElevenLabsTtsOrigin = 'https://api.elevenlabs.io';
const String kElevenLabsTtsApiKeyHeader = 'xi-api-key';
const String kElevenLabsDefaultModel = 'eleven_v4';

/// Raw 24 kHz 16-bit little-endian mono PCM, allowed on every plan that can
/// call the API; the page states only 44.1 kHz PCM/WAV needs Pro tier or above.
const String kElevenLabsTtsOutputFormat = 'pcm_24000';
const int kElevenLabsTtsMaxCharacters = 2000;
const String _elevenLabsTtsPath = '/v1/text-to-speech';
const String _elevenLabsVoicesPath = '/v2/voices';

class _ElevenLabsTtsBinding implements CloudTtsBinding {
  static const List<CloudTtsModel> _models = [
    (id: 'eleven_v4', name: 'Eleven v4'),
    (id: 'eleven_v4_turbo', name: 'Eleven v4 Turbo'),
    (id: 'eleven_v3', name: 'Eleven v3'),
    (id: 'eleven_multilingual_v2', name: 'Eleven Multilingual v2'),
    (id: 'eleven_flash_v2_5', name: 'Eleven Flash v2.5'),
  ];

  final _BoundListCache<List<CloudTtsVoice>> _cache =
      _BoundListCache<List<CloudTtsVoice>>();

  @override
  String get templateId => kElevenLabsTemplateId;

  @override
  String get origin => kElevenLabsTtsOrigin;

  @override
  int get maxCharacters => kElevenLabsTtsMaxCharacters;

  @override
  String get defaultModel => kElevenLabsDefaultModel;

  /// Account voices are chosen by id; there is no fixed default voice.
  @override
  String get defaultVoice => '';

  @override
  List<CloudTtsModel> get models => _models;

  @override
  bool get listsAccountVoices => true;

  @override
  bool offers({required String model, String? voice}) =>
      _models.any((offered) => offered.id == model) &&
      (voice == null || _cloudVoiceIdPattern.hasMatch(voice));

  @override
  CloudTtsRequestSpec request({
    required String apiKey,
    required String model,
    required String voice,
    required String text,
  }) {
    if (!_cloudVoiceIdPattern.hasMatch(voice)) {
      throw const TtsException('failed', 'voice id is not valid');
    }
    return CloudTtsRequestSpec(
      path: '$_elevenLabsTtsPath/$voice',
      query: const {'output_format': kElevenLabsTtsOutputFormat},
      headers: {
        'content-type': 'application/json',
        kElevenLabsTtsApiKeyHeader: apiKey,
      },
      body: {'text': text, 'model_id': model},
    );
  }

  @override
  CloudTtsDecoder decoder() => const _RawPcmDecoder();

  @override
  CloudTtsGetSpec keyCheckRequest({required String apiKey}) => CloudTtsGetSpec(
    path: _elevenLabsVoicesPath,
    query: const {'page_size': '1'},
    headers: {kElevenLabsTtsApiKeyHeader: apiKey},
  );

  @override
  bool get requiresCompleteHttpFrame => true;

  @override
  Future<List<CloudTtsModel>> listedModels({
    CloudTtsGet? get,
    DateTime Function()? now,
  }) async => _models;

  @override
  Future<List<CloudTtsVoice>> voices({
    String? apiKey,
    String? providerId,
    String? model,
    CloudTtsGet? get,
    DateTime Function()? now,
  }) async {
    if (apiKey == null || apiKey.isEmpty) {
      throw const TtsException('missing_key', 'The voice needs a stored key');
    }
    if (providerId == null || providerId.isEmpty) {
      throw const TtsException('failed', 'voice list has no provider');
    }
    return _cache.read(
      origin: origin,
      cacheKey: '$kElevenLabsTemplateId:$providerId',
      credential: apiKey,
      spec: CloudTtsGetSpec(
        path: _elevenLabsVoicesPath,
        query: const {'page_size': '$kCloudTtsVoiceListCap'},
        headers: {kElevenLabsTtsApiKeyHeader: apiKey},
      ),
      parse: (json) => _orderedCloudVoices(_parseElevenLabsVoices(json)),
      get: get,
      now: now,
    );
  }
}

List<CloudTtsVoice> _parseElevenLabsVoices(Object? json) {
  if (json is! Map) {
    throw const TtsException('failed', 'unreadable voice list');
  }
  final raw = json['voices'];
  if (raw is! List) {
    throw const TtsException('failed', 'unreadable voice list');
  }
  final voices = <CloudTtsVoice>[];
  for (final entry in raw) {
    if (entry is! Map) continue;
    final id = entry['voice_id'];
    if (id is! String || id.isEmpty) continue;
    final rawName = entry['name'];
    final name = rawName is String && rawName.isNotEmpty ? rawName : id;
    final tokens = <String>[];
    void addToken(Object? value) {
      if (value is! String) return;
      final token = value.trim();
      if (token.isNotEmpty && !tokens.contains(token)) tokens.add(token);
    }

    String? gender;
    final labels = entry['labels'];
    if (labels is Map) {
      addToken(labels['language']);
      addToken(labels['accent']);
      final rawGender = labels['gender'];
      if (rawGender is String && rawGender.trim().isNotEmpty) {
        gender = rawGender.trim();
      }
    }
    final verified = entry['verified_languages'];
    if (verified is List) {
      for (final item in verified) {
        if (item is! Map) continue;
        addToken(item['language']);
        addToken(item['locale']);
        addToken(item['accent']);
      }
    }
    voices.add(
      (
        id: id,
        name: name,
        languages: List<String>.unmodifiable(tokens),
        gender: gender,
      ),
    );
  }
  return voices;
}
